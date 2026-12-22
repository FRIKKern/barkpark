defmodule BarkparkWeb.MutateController do
  use BarkparkWeb, :controller

  alias Barkpark.{Content, Idempotency, Repo}
  alias Barkpark.Content.{Errors, Warnings, WriteScope}
  alias Barkpark.Tenancy.Quota
  alias BarkparkWeb.ErrorEnvelope
  alias BarkparkWeb.Plugs.Idempotency, as: IdempotencyPlug
  alias BarkparkWeb.Plugs.RequireWithinQuota

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  action_fallback BarkparkWeb.FallbackController
  plug BarkparkWeb.Plugs.DocumentContract

  def review(conn, %{"dataset" => dataset, "type" => type, "id" => id} = params)
      when is_binary(id) and is_binary(type) do
    with {:ok, opts, _} <- resolve_write_scope(conn),
         {:ok, review} <-
           Content.PublishApproval.review(
             id,
             type,
             dataset,
             [review_create: params["create"], source: :api] ++
               reader_review_gate(conn, type, dataset, opts) ++ opts
           ) do
      conn |> put_resp_header("cache-control", "no-store") |> json(review)
    else
      {:error, reason} -> respond_with_error(conn, reason)
    end
  end

  def review(conn, _params), do: respond_with_error(conn, :malformed)

  def mutate(conn, %{"dataset" => dataset, "mutations" => mutations}) when is_list(mutations) do
    with {:ok, dry_run} <- dry_run_flag(conn.params["dryRun"]),
         {:ok, visibility} <- visibility_flag(conn.params["visibility"]),
         {:ok, restore} <- restore_flag(conn.params["restore"]),
         {:ok, mutations} <- apply_if_match_header(conn, mutations),
         mutations = auto_array_keys(mutations, conn.params["autoGenerateArrayKeys"]),
         {:ok, scope, resolved} <- resolve_write_scope(conn) do
      workspace_id = scope[:workspace_id]
      needed = RequireWithinQuota.mutation_demand(mutations)

      opts =
        [
          source: :api,
          api_shape_checks: true,
          contract_version: BarkparkWeb.Plugs.DocumentContract.representation(conn),
          dry_run: dry_run,
          visibility: visibility,
          restore: restore,
          if_match: if_match_header(conn)
        ] ++
          exact_ids(conn) ++
          scope ++ [in_transaction: fn -> finish_batch(workspace_id, needed, dry_run) end]

      # The advisory channel (authoring-excellence D5): the publish wall queues
      # non-blocking warnings ([{code, severity, message}]) while the batch
      # applies; they ride the SUCCESS envelope only. Reset before the batch so
      # a prior request on a reused test process can never leak entries in.
      Warnings.reset()
      warn_unknown_keys(conn.body_params)
      warn_unknown_mutation_keys(mutations)

      case reader_checked(conn, mutations, dataset, opts) do
        {:ok, {tx_id, results}} ->
          results = drop_documents(results, conn.params["returnDocuments"])
          body = %{transactionId: tx_id, results: results}
          body = if dry_run, do: Map.put(body, :dryRun, true), else: body

          # The INFER half of the unscoped-write ruling NAMES the workspace it
          # chose. Present ONLY when the scope was inferred — a request that
          # said where it goes gets a byte-identical body.
          body = if resolved, do: Map.put(body, :resolvedScope, resolved), else: body

          body =
            case Warnings.drain() do
              [] -> body
              warnings -> Map.put(body, :warnings, warnings)
            end

          json(conn, body)

        {:error, {:halted, reason}} ->
          # Lifecycle-hook veto (per plan §0 Q4): a plugin's before_* hook
          # returned {:halt, reason}. Route through the CANONICAL envelope (409)
          # so the bp CLI + SDK can key on error.code and read request_id — was a
          # bare %{error: "halted", reason: reason} that carried neither and
          # broke every machine consumer. The reason becomes error.message.
          respond_with_error(conn, {:halted, reason})

        {:error, {:quota_gate, reason}} ->
          respond_with_quota_error(conn, workspace_id, reason)

        {:error, reason} ->
          respond_with_error(conn, reason)
      end
    else
      {:error, reason} -> respond_with_error(conn, reason)
    end
  end

  def mutate(conn, _params) do
    respond_with_error(conn, :malformed)
  end

  defp finish_batch(workspace_id, needed, dry_run) do
    case Quota.check_after_mutation(workspace_id, needed) do
      :ok when not dry_run -> Idempotency.mark_committed()
      :ok -> :ok
      {:error, reason} -> Repo.rollback({:quota_gate, reason})
    end
  end

  defp respond_with_quota_error(conn, workspace_id, reason) do
    # The failed batch has released its locks. Record the quota refusal in
    # its own transaction so it survives the rollback.
    case reason do
      {:quota_exceeded, quota} -> Quota.emit_quota_exceeded(workspace_id, quota)
      _ -> :ok
    end

    conn
    |> IdempotencyPlug.release_on_send()
    |> respond_with_error(reason)
  end

  # The Sanity-shaped route (`/v<apiVersion>/data/mutate`, which carries
  # `api_version`) writes exactly the ids it names, as Sanity does
  # (`Content.Mutations`' exact-id section). `/v1` keeps its semantics.
  defp exact_ids(%Plug.Conn{path_params: %{"api_version" => _}}), do: [exact_ids: true]
  defp exact_ids(_conn), do: []

  # A READ seat reached here through RequireWritePermission's reader arm: the
  # whole batch must be writes its schemas open to readers, checked before
  # anything is written (task-97702b326b8bfd6d). Everyone else is unchanged.
  defp reader_checked(conn, mutations, dataset, opts) do
    if conn.assigns[BarkparkWeb.Plugs.RequireWritePermission.reader_assign()] == true do
      with :ok <- Barkpark.Content.ReaderWrites.check_batch(mutations, dataset, opts),
           do: Content.apply_mutations(mutations, dataset, opts)
    else
      Content.apply_mutations(mutations, dataset, opts)
    end
  end

  # A READ seat may ask for a review only of a draft it may publish
  # (task-1226ac306d786211): the same judgment the Studio's publish makes,
  # passed into the review so it judges the very rows the review signs.
  defp reader_review_gate(conn, type, dataset, opts) do
    if conn.assigns[BarkparkWeb.Plugs.RequireWritePermission.reader_assign()] == true do
      [
        authorize_review: fn draft, published ->
          Barkpark.Content.ReaderWrites.check_review(type, draft, published, dataset, opts)
        end
      ]
    else
      []
    end
  end

  # `dryRun` — body field or query param (Phoenix merges both into params).
  # The batch runs every gate and write, then rolls back (Content.Mutations):
  # 200 with the would-be results, nothing persisted. Anything but a boolean
  # is refused, so a mistyped flag can never fall through to a real write.
  defp dry_run_flag(nil), do: {:ok, false}
  defp dry_run_flag(flag) when flag in [true, "true"], do: {:ok, true}
  defp dry_run_flag(flag) when flag in [false, "false"], do: {:ok, false}
  defp dry_run_flag(other), do: {:error, {:invalid_dry_run, other}}

  # `returnDocuments` (@sanity/client's flag), body field or query param. When
  # false each result is only its id and operation, so a large batch does not
  # answer with every rendered document. Anything else keeps the default.
  @omit_document_flags [false, "false"]

  defp drop_documents(results, flag) when flag in @omit_document_flags,
    do: Enum.map(results, &Map.drop(&1, [:document, "document"]))

  defp drop_documents(results, _flag), do: results

  @doc false
  def replay_body(%{params: %{"returnDocuments" => flag}}, body)
      when flag in @omit_document_flags do
    # A receipt from before returnDocuments was honored can still contain documents.
    with {:ok, %{"results" => results} = response} when is_list(results) <- Jason.decode(body),
         filtered when filtered != results <- drop_documents(results, flag) do
      Jason.encode!(%{response | "results" => filtered})
    else
      _ -> body
    end
  end

  def replay_body(_conn, body), do: body

  # `restore` (task-419052f535f92f4b), body field or query param, off by
  # default. `bp import` sends it so a created document is written as it was
  # exported: the writer adds no schema initial values, layout scaffold or
  # derived title. Anything but a boolean is refused, as for `dryRun`.
  defp restore_flag(nil), do: {:ok, false}
  defp restore_flag(flag) when flag in [true, "true"], do: {:ok, true}
  defp restore_flag(flag) when flag in [false, "false"], do: {:ok, false}
  defp restore_flag(other), do: {:error, {:invalid_restore, other}}

  # `visibility` (task-6e2552cdeb223fa2), Sanity's name for it. `sync`, the
  # default, answers once the batch has committed AND its published documents'
  # graph edges are written. `async` answers once the batch has committed; the
  # edges are written right after, outside the request. Webhook selection runs
  # outside the request in both.
  defp visibility_flag(nil), do: {:ok, :sync}
  defp visibility_flag("sync"), do: {:ok, :sync}
  defp visibility_flag(v) when v in ["async", "deferred"], do: {:ok, :async}
  defp visibility_flag(other), do: {:error, {:invalid_visibility, other}}

  # `autoGenerateArrayKeys` (@sanity/client's flag), body field or query param.
  # When true, every keyless object in an array of a created document or of a
  # patch's set/setIfMissing/insert/append/prepend value gets a random `_key`.
  # A key the client sent stays; a scalar item is never keyed.
  @keyed_doc_verbs ~w(create createOrReplace createIfNotExists)
  @keyed_patch_ops ~w(set setIfMissing insert append prepend)

  defp auto_array_keys(mutations, flag) when flag in [true, "true"],
    do: Enum.map(mutations, &key_mutation/1)

  defp auto_array_keys(mutations, _flag), do: mutations

  defp key_mutation(%{} = mutation) do
    Map.new(mutation, fn
      {verb, %{} = doc} when verb in @keyed_doc_verbs ->
        {verb, key_arrays(doc)}

      {"patch", %{} = patch} ->
        {"patch",
         Map.new(patch, fn
           {op, value} when op in @keyed_patch_ops -> {op, key_arrays(value)}
           pair -> pair
         end)}

      pair ->
        pair
    end)
  end

  defp key_mutation(other), do: other

  defp key_arrays(list) when is_list(list), do: Enum.map(list, &key_item/1)
  defp key_arrays(%{} = map), do: Map.new(map, fn {k, v} -> {k, key_arrays(v)} end)
  defp key_arrays(value), do: value

  defp key_item(%{} = item), do: item |> key_arrays() |> Map.put_new_lazy("_key", &random_key/0)
  defp key_item(value), do: key_arrays(value)

  defp random_key, do: :crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower)

  # A top-level body key the door does not read used to vanish without a
  # trace — that is how `dryRun` wrote for real before the door honoured it
  # (task-778e3617070bce11). Named in a non-fatal warning, never refused: a
  # 400 here could break clients that send harmless extras.
  # `transactionId`: @sanity/client sends its own; Barkpark mints the id.
  # `returnIds`: @sanity/client sends it; every result carries its id anyway.
  @known_body_keys ~w(mutations dryRun visibility restore transactionId autoGenerateArrayKeys
                       returnDocuments returnIds)

  defp warn_unknown_keys(%{} = body) do
    case body |> Map.keys() |> Enum.reject(&(&1 in @known_body_keys)) |> Enum.sort() do
      [] ->
        :ok

      unknown ->
        Warnings.put(
          "mutate.unknown_key",
          "ignored unknown top-level key(s): #{Enum.join(unknown, ", ")} — " <>
            "the body reads only #{Enum.join(@known_body_keys, ", ")}"
        )
    end
  end

  defp warn_unknown_keys(_), do: :ok

  # The same for a key INSIDE a mutation (task-b59e4d73521e07a7). A batch of
  # `{"createOrReplace": doc, "publish": true}` sent to a server that did not
  # yet read `publish` wrote 1,100 drafts and answered success: the flag was
  # dropped without a trace. A mutation's keys are its verbs (`publish` is
  # also the flag); anything else is named here, per mutation, and the batch
  # still applies, as for the top-level keys.
  defp warn_unknown_mutation_keys(mutations) when is_list(mutations) do
    known = Barkpark.Content.Mutations.mutation_verbs()

    unknown =
      for {%{} = mutation, i} <- Enum.with_index(mutations),
          keys = mutation |> Map.keys() |> Enum.reject(&(&1 in known)) |> Enum.sort(),
          keys != [],
          do: "mutations[#{i}]: #{Enum.join(keys, ", ")}"

    if unknown != [] do
      Warnings.put(
        "mutate.unknown_mutation_key",
        "ignored unknown key(s) inside a mutation: #{Enum.join(unknown, "; ")} — " <>
          "a mutation reads only #{Enum.join(known, ", ")}"
      )
    end

    :ok
  end

  defp warn_unknown_mutation_keys(_mutations), do: :ok

  # Tenancy scope opts come from BarkparkWeb.ScopeHelpers.scope_opts/1, the
  # shared seam over the conn assigns set by ResolveWorkspace / ResolveProject
  # (scoped routes) or AssignDefaultScope (flat back-compat routes). The same
  # WHERE workspace_id gate, applied on the WRITE side: new rows are STAMPED
  # with this scope via Content.put_scope_attrs/2.

  # ── The unscoped-WRITE ruling at the door (task-6fa023cdabdc5f6a) ───────────
  #
  # Ratified on main 2026-09-05: INFER-WHEN-UNAMBIGUOUS, REFUSE-WHEN-AMBIGUOUS,
  # never log-only. `Content.WriteScope` enforces it for every writer; this door
  # exists because of a SECOND way to arrive unscoped that the seam cannot see.
  #
  # `pipeline :api` runs `DeriveWorkspaceFromToken` then `AssignDefaultScope`.
  # When the path carries no `/w/:workspace_slug` AND the token carries no
  # `workspace_id`, the derivation no-ops and `AssignDefaultScope` stamps the
  # seeded Default — so `scope_opts/1` hands the write a real workspace id that
  # NOBODY CHOSE. That is the silent misattribution the ruling retires, and by
  # the time it reaches `WriteScope` it is indistinguishable from a request that
  # genuinely meant Default. Only here, with the conn, is the difference legible.
  #
  # So: when nothing about the REQUEST named a workspace, replace the guess with
  # the ruling's answer — the one workspace the credential can mean (stamped AND
  # named back in `resolvedScope`), or a typed 422 that names the door to use.
  # `:project_id` is dropped with it: the Default Project belongs to the Default
  # Workspace, and `WriteScope` resolves the inferred workspace's OWN default
  # project instead (pairing workspace A with Default's project stamps a
  # cross-tenant `project_id` — see `AssignDefaultScope`'s moduledoc).
  #
  # A request that DID name a workspace (a scoped route, or a workspace-bound
  # token) returns here unchanged, and `resolved` is nil so its response body is
  # byte-identical to before.
  defp resolve_write_scope(conn) do
    opts = scope_opts(conn)

    if request_named_a_workspace?(conn) do
      {:ok, opts, nil}
    else
      case WriteScope.infer_write_workspace(Keyword.get(opts, :caller_context)) do
        {:ok, workspace} ->
          opts =
            opts
            |> Keyword.delete(:project_id)
            |> Keyword.put(:workspace_id, workspace.id)

          {:ok, opts, %{workspaceId: workspace.id, workspaceSlug: workspace.slug}}

        {:error, :workspace_scope_required} ->
          {:error, {:workspace_scope_required, writable_workspace_slugs(opts)}}
      end
    end
  end

  # The two ways a request can name its own tenant: the scoped route's path
  # slug, or a token bound to one workspace. Nothing else assigned
  # `:current_workspace` on this pipeline.
  defp request_named_a_workspace?(conn) do
    is_binary(conn.path_params["workspace_slug"]) or
      match?(%{workspace_id: ws} when is_binary(ws), conn.assigns[:api_token])
  end

  # The slugs the refusal offers the caller — empty for a platform token, which
  # is itself the answer ("this credential is bound to no workspace").
  defp writable_workspace_slugs(opts) do
    case Keyword.get(opts, :caller_context) do
      %Barkpark.Content.CallerContext{principal_type: :user, user_id: uid}
      when is_binary(uid) ->
        slugs(Barkpark.Tenancy.list_workspaces_for(%Barkpark.Accounts.User{id: uid}))

      %Barkpark.Content.CallerContext{principal_type: :api_token, token_id: tid}
      when is_binary(tid) ->
        slugs(Barkpark.Tenancy.list_workspaces_for(tid))

      _ ->
        []
    end
  end

  defp slugs(workspaces), do: Enum.map(workspaces, & &1.slug)

  defp respond_with_error(conn, reason) do
    env = Errors.to_envelope({:error, reason}, conn)
    body = render_error_body(conn, env)

    conn
    |> put_status(env.status)
    |> json(%{error: body})
  end

  defp render_error_body(conn, env) do
    base = Map.delete(env, :status)
    version = Map.get(conn.assigns, :error_envelope_version, :v1)

    if version == :v2 and validation_failed?(env) do
      base
      |> Map.delete(:details)
      |> Map.merge(ErrorEnvelope.serialize_v2(Map.get(env, :details, %{})))
    else
      base
    end
  end

  defp validation_failed?(%{code: "validation_failed", details: %{}}), do: true
  defp validation_failed?(_), do: false

  # Single-op batch: the one HTTP If-Match ETag unambiguously targets the one
  # document, so inject it as that op's ifMatch (a per-op ifMatch/ifRevisionID in
  # the body still wins — Map.put_new never overwrites it). A whole document
  # is left alone: the key would stand among its fields. Its guard travels as
  # `opts[:if_match]` (`Content.WriteGuard.rev/4`).
  @whole_document_verbs ~w(create createOrReplace createIfNotExists replace)

  defp apply_if_match_header(conn, [mutation] = _mutations) do
    case if_match_header(conn) do
      nil -> {:ok, [mutation]}
      rev -> {:ok, [inject_if_match(mutation, rev)]}
    end
  end

  # Multi-op batch: a single HTTP If-Match ETag cannot sensibly gate N different
  # documents. The old code silently DROPPED the header here (fell through to a
  # no-op catch-all), so a caller's optimistic-lock intent evaporated and every
  # op applied last-write-wins with no 412 → lost update. Fail CLOSED with a 400
  # that steers the caller to the per-op ifRevisionID/ifMatch mechanism
  # (Content.Mutations.if_rev/1), which fences each document unambiguously and
  # works for any batch size. When no If-Match header is present the batch is
  # accepted unchanged (per-op fences, if any, still apply downstream).
  defp apply_if_match_header(conn, mutations) when is_list(mutations) do
    case if_match_header(conn) do
      nil -> {:ok, mutations}
      _rev -> {:error, :unsupported_if_match_for_batch}
    end
  end

  defp if_match_header(conn) do
    case get_req_header(conn, "if-match") do
      [value | _] when is_binary(value) and value != "" -> unquote_etag(value)
      _ -> nil
    end
  end

  defp inject_if_match(mutation, rev) when is_map(mutation) do
    Enum.into(mutation, %{}, fn
      {op, _} = pair when op in @whole_document_verbs -> pair
      {op, %{} = payload} -> {op, Map.put_new(payload, "ifMatch", rev)}
      pair -> pair
    end)
  end

  defp inject_if_match(mutation, _rev), do: mutation

  defp unquote_etag(value) do
    value
    |> String.trim()
    |> String.trim_leading("W/")
    |> String.trim()
    |> String.trim("\"")
  end
end
