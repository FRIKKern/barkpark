defmodule BarkparkWeb.Plugs.Idempotency do
  @moduledoc """
  Server-side Idempotency-Key dedup — CLAIM-FIRST.

  When a mutating request (`POST`/`PUT`/`PATCH`/`DELETE`) carries an
  `Idempotency-Key` header, the key row for the actor, scope, method, path and key
  is atomically CLAIMED before the handler runs (`Idempotency.claim/2`). This
  closes the concurrency gap: the mutation transaction rolls back if a
  retry has reclaimed its lease.

    * winner (`{:claimed, claim}`)   → handler runs; response cached in `register_before_send`
    * completed row exists  → replayed (a route may filter its cached success body)
    * concurrent pending    → 409 `idempotency_key_in_use`, handler never runs

  First-time responses with status < 500 are cached, except a transactional
  quota refusal. A quota rollback, 5xx or crashed request releases the
  claim so a retry can re-claim, unless the write already
  committed (`Barkpark.Idempotency`, "A write that committed and then answered
  a fault"): then the 5xx is cached and replayed, and it and every replay carry
  `Idempotency-Committed: true`. Tokens keep their original key format. An
  account needs `RequireBearerOrSessionToken` admission and a scoped write
  grant before it can claim or replay a response.

  Every mount binds the key to the request the action will read (the chat
  send in ChatController and the router's `:idempotent` and `:scoped_mutate`
  pipelines spell it `bind_request: true`; it is also the default), so the same
  key sent for another request is refused 422 `idempotency_key_reused` instead
  of replaying an answer to a request the client did not make:

    * the claim's scope gains a SHA-256 of the params the action reads: query
      string and body together, minus the path params (`conn.params` merges
      all three, and a value in the query string must not escape the binding);
    * the hashed path is the routed path: `path_info` joined (no trailing or
      doubled slash) with each UUID segment in its cast, lower-case form, so
      every spelling that reaches one session reaches one key.

  `init/1` refuses `bind_request: false`. An unbound mount stored the bare
  `:scope` string (`"mutation"`), and such a row now gets 422 like any other
  row of another scope (task-a87c7261c1aa63c2).
  """

  import Plug.Conn
  require Logger

  alias Barkpark.Content.Errors
  alias Barkpark.Idempotency
  alias BarkparkWeb.{DocumentOpsController, MutateController}
  alias BarkparkWeb.Plugs.DocumentContract
  alias BarkparkWeb.Plugs.RequireWritePermission

  @methods ~w(POST PUT PATCH DELETE)
  @committed_header "idempotency-committed"

  def init(opts) do
    if Keyword.get(opts, :bind_request, true) != true,
      do:
        raise(ArgumentError, "BarkparkWeb.Plugs.Idempotency: every mount sets bind_request: true")

    Keyword.put_new(opts, :scope, "mutation")
  end

  @doc """
  The claim scope for a request-bound mount: `scope` plus a SHA-256 of `params`.
  Map keys are sorted before hashing, so the key order a client happens to send
  does not change the fingerprint. Maps are tagged, so a map and a list of
  pairs never hash alike.
  """
  @spec bound_scope(String.t(), term()) :: String.t()
  defdelegate bound_scope(scope, params), to: Idempotency

  @doc """
  The path a request-bound mount hashes: `path_info` joined, with each segment
  that casts as a UUID in its cast (lower-case) form.
  """
  @spec bound_path([String.t()]) :: String.t()
  def bound_path(path_info) when is_list(path_info) do
    "/" <>
      Enum.map_join(path_info, "/", fn segment ->
        case Ecto.UUID.cast(segment) do
          {:ok, uuid} -> uuid
          :error -> segment
        end
      end)
  end

  def call(conn, opts) do
    with true <- conn.method in @methods,
         [raw_key | _] <- get_req_header(conn, "idempotency-key"),
         true <- is_binary(raw_key) and raw_key != "" do
      conn =
        if route(conn) in [
             {MutateController, :mutate},
             {DocumentOpsController, :apply_op},
             {DocumentOpsController, :apply_field_ops}
           ],
           do: DocumentContract.call(conn, []),
           else: conn

      cond do
        conn.halted ->
          conn

        match?({DocumentOpsController, _}, route(conn)) and
            (is_map_key(conn.params, "requestId") or is_map_key(conn.params, "save")) ->
          conn |> BarkparkWeb.DocumentSaveController.malformed() |> halt()

        true ->
          handle(conn, raw_key, opts)
      end
    else
      _ -> conn
    end
  end

  @doc "Release the pending claim when sending a refusal for a rolled-back mutation."
  def release_on_send(conn), do: put_private(conn, :idempotency_release_on_send, true)

  defp handle(conn, raw_key, opts) do
    case actor(conn) do
      nil ->
        unauthorized(conn)

      actor ->
        {scope, path} = claim_identity(conn, opts)
        hash = Idempotency.hash_key(raw_key, actor, conn.method, path)

        case Idempotency.claim(hash, scope) do
          {:claimed, claim} -> hold_and_register_complete(conn, claim)
          {:replay, cached} -> replay(conn, cached)
          :in_progress -> refuse(conn, :idempotency_key_in_use)
          :mismatch -> refuse(conn, :idempotency_key_reused)
        end
    end
  end

  defp actor(%{assigns: %{api_token: %{id: id}}}) when is_binary(id), do: id

  defp actor(conn) do
    with user_id when is_binary(user_id) <- conn.private[:verified_account_id],
         true <- RequireWritePermission.granted?(conn),
         %{id: workspace_id} when is_binary(workspace_id) <- conn.assigns[:current_workspace],
         %{id: project_id, workspace_id: ^workspace_id} when is_binary(project_id) <-
           conn.assigns[:current_project] do
      dataset =
        case conn.params["dataset"] do
          name when is_binary(name) -> name
          _ -> Barkpark.Content.paper_default_dataset()
        end

      {:user, user_id, workspace_id, project_id, dataset}
    else
      _ -> nil
    end
  end

  defp claim_identity(conn, opts) do
    params = Map.drop(conn.params, Map.keys(conn.path_params))
    # Keep the original 0.1 fingerprint. A different contract on the same key
    # must neither replay private metadata nor execute the write a second time.
    params = if conn.assigns[:contract_version] == :v0_2, do: ["0.2", params], else: params
    {bound_scope(Keyword.fetch!(opts, :scope), params), bound_path(conn.path_info)}
  end

  defp unauthorized(conn) do
    BarkparkWeb.ErrorResponse.emit(conn, {:error, :unauthorized})
  end

  # The handler NEVER runs on either refusal. `:idempotency_key_in_use` (409): a
  # concurrent request holds a fresh claim on this key, so the client retries
  # (Stripe-style). `:idempotency_key_reused` (422): the key was first used with
  # a different request, so replaying that answer would describe another one.
  defp refuse(conn, reason) do
    env = Errors.to_envelope({:error, reason}, conn)

    conn
    |> put_status(env.status)
    |> Phoenix.Controller.json(%{error: Map.delete(env, :status)})
    |> halt()
  end

  # XSS.SendResp is a false positive. The replay uses server-generated bytes
  # with their cached content type. The mutate filter only removes fields from
  # that cached JSON response.
  # sobelow_skip ["XSS.SendResp"]
  defp replay(conn, cached) do
    body = replay_body(conn, cached)
    conn = merge_resp_headers(conn, Map.to_list(cached.headers))
    conn = if body == cached.body, do: conn, else: delete_resp_header(conn, "content-length")

    conn
    |> put_resp_header("idempotency-replay", "true")
    |> send_resp(cached.status, body)
    |> halt()
  end

  defp replay_body(conn, cached) when cached.status in 200..299 do
    if route(conn) == {MutateController, :mutate},
      do: MutateController.replay_body(conn, cached.body),
      else: cached.body
  end

  defp replay_body(_conn, cached), do: cached.body

  defp route(%{private: %{phoenix_controller: controller, phoenix_action: action}}),
    do: {controller, action}

  # Phoenix sets the controller private fields after the router pipeline runs.
  defp route(%{private: %{phoenix_router: router}} = conn) do
    path = Enum.map(conn.path_info, &URI.decode/1)

    case Phoenix.Router.route_info(router, conn.method, path, conn.host) do
      %{plug: controller, plug_opts: action} -> {controller, action}
      _ -> nil
    end
  end

  defp route(_conn), do: nil

  # We hold the claim. On the way out: cache the response (status < 500), or
  # release the reservation (5xx / no response) so a retry can re-claim. The
  # claim row is the dedup anchor — it already blocks concurrent duplicates — so
  # a failed cache write is surfaced to telemetry, never swallowed into a silent
  # dedup gap.
  # The claim is held for this request so the write's transaction can
  # mark it committed; before_send forgets it on every send.
  defp hold_and_register_complete(conn, claim) do
    Idempotency.hold(claim, crash_receipt(conn))
    register_complete(conn, claim)
  end

  defp crash_receipt(%{private: %{verified_account_id: _}} = conn) do
    error =
      Errors.to_envelope({:error, "The write committed but its response is unavailable."}, conn)

    %{
      status: 500,
      body: Jason.encode!(%{error: Map.delete(error, :status)}),
      headers: %{@committed_header => "true", "content-type" => "application/json"}
    }
  end

  defp crash_receipt(_conn), do: nil

  defp register_complete(conn, claim) do
    register_before_send(conn, fn sent ->
      Idempotency.forget_held_key()

      cond do
        sent.private[:idempotency_release_on_send] ->
          safe_release(claim)
          sent

        is_nil(sent.status) ->
          settle_fault(claim, sent)

        sent.state != :set ->
          refuse_bodyless_send(claim, sent)
          sent

        sent.status < 500 ->
          body = IO.iodata_to_binary(sent.resp_body || "")
          headers = receipt_headers(sent)
          cache_response(claim, sent.status, body, headers)
          sent

        true ->
          settle_fault(claim, sent)
      end
    end)
  end

  # Plug deletes one occurrence at a time. Strip every cookie from the receipt
  # while leaving the original response intact.
  defp receipt_headers(%{private: %{verified_account_id: _}} = sent) do
    case get_resp_header(sent, "set-cookie") do
      [] -> sent.resp_headers
      _ -> sent |> delete_resp_header("set-cookie") |> receipt_headers()
    end
  end

  defp receipt_headers(sent), do: sent.resp_headers || []

  # A 5xx (or no answer): released so the retry runs, unless the write
  # committed, in which case the answer is recorded and replayed. A recorded
  # fault says so: `Idempotency-Committed: true` on this answer AND on every
  # replay (the header is stored with it), so a client knows the write landed
  # even though the answer is an error (task-dbee0d3a56ab4459).
  defp settle_fault(claim, sent) do
    body = IO.iodata_to_binary(sent.resp_body || "")
    headers = [{@committed_header, "true"} | receipt_headers(sent)]

    case Idempotency.settle_fault(claim, sent.status, body, headers) do
      :recorded -> put_resp_header(sent, @committed_header, "true")
      :released -> sent
    end
  rescue
    error ->
      emit_store_error(claim.key_hash, error)
      sent
  end

  # THE `:set` ALLOWLIST — an idempotency receipt is only meaningful when the
  # response body is a single term at before-send time.
  #
  # Plug runs `register_before_send/2` callbacks for FOUR distinct send shapes
  # and stamps a DIFFERENT `conn.state` on each (`deps/plug/lib/plug/conn.ex`):
  #
  #   * `send_resp/3`       → `:set`         — `resp_body` is the body. CACHEABLE.
  #   * `send_file/3..5`    → `:set_file`    — `resp_body` NIL'd first (:495)
  #   * `send_chunked/2`    → `:set_chunked` — `resp_body` NIL'd first (:525)
  #   * `upgrade_adapter/3` → `:set_upgrade` — status 101, no body (:1474)
  #
  # Under any of the last three the cache write below would store `""` against a
  # live key and REPLAY AN EMPTY 200 for the whole lifetime of that key — the
  # client's retry would receive a successful-looking empty response and never
  # learn the mutation's real result.
  #
  # An ALLOWLIST on `:set`, not a denylist of the three: `:set_upgrade` did not
  # exist in older Plug, and the next shape Plug adds would inherit the bug
  # silently. `BarkparkWeb.Plugs.ResponseWarnings` fences its own before_send
  # hook on exactly this predicate, for exactly this reason.
  #
  # NO SUCH ROUTE EXISTS TODAY: every Idempotency mount (the mutate pipelines
  # and the chat send) answers JSON with send_resp, and every `send_chunked/2`
  # in the tree is a GET/SSE action. This
  # is a TRIPWIRE for the first streaming or file-sending mutate route: it
  # releases the claim (so the key is never wedged), reports, and then RAISES —
  # a loud 500 in test beats a silently poisoned key in prod. Idempotency is a
  # safety guarantee; degrading it quietly on a mutating route is the worse
  # outcome.
  defp refuse_bodyless_send(claim, sent) do
    safe_release(claim)

    message =
      "Idempotency refused to cache a #{inspect(sent.state)} response for #{claim.key_hash}: " <>
        "an Idempotency-Key request answered with send_chunked/send_file/upgrade has no " <>
        "single response body, so caching it would replay an EMPTY #{sent.status} for the " <>
        "lifetime of the key. The claim was released. Either do not mount " <>
        "BarkparkWeb.Plugs.Idempotency on this route, or answer it with send_resp/3."

    :telemetry.execute(
      [:barkpark, :idempotency, :store_error],
      %{count: 1},
      %{key_hash: claim.key_hash, reason: {:uncacheable_response_state, sent.state}}
    )

    Logger.error(message)

    raise message
  end

  defp cache_response(claim, status, body, headers) do
    case Idempotency.complete(claim, status, body, headers) do
      {n, _} when n >= 1 ->
        :ok

      {0, _} ->
        # The claim was swept, reclaimed or already finalized by a retry.
        emit_store_error(claim.key_hash, :reservation_missing)
    end
  rescue
    error ->
      emit_store_error(claim.key_hash, error)
  end

  defp safe_release(claim) do
    Idempotency.release(claim)
  rescue
    error -> emit_store_error(claim.key_hash, error)
  end

  defp emit_store_error(hash, reason) do
    :telemetry.execute(
      [:barkpark, :idempotency, :store_error],
      %{count: 1},
      %{key_hash: hash, reason: reason}
    )

    Logger.warning("Idempotency store failed for #{hash}: #{inspect(reason)}")
    :ok
  end
end
