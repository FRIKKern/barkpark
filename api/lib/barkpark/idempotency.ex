defmodule Barkpark.Idempotency do
  @moduledoc """
  Idempotency-Key dedup store. Backs P1-k (mutation dedup) and P1-d
  (webhook delivery dedup). Postgres-only; rows expire after `ttl_seconds`
  and are removed by `sweep/1`.

  ## Claim-first concurrency guarantee

  Dedup is CLAIM-FIRST: `claim/2` reserves the `key_hash` row via
  `INSERT ... ON CONFLICT DO NOTHING` BEFORE the handler runs, so two in-flight
  requests carrying the same key cannot both commit a mutation through the
  transaction hook. Exactly one wins the insert (`{:claimed, claim}`); the loser gets
  `{:replay, cached}` if the winner already completed, or `:in_progress`
  (→ 409) while the winner is still executing. The completed response is
  written by `complete/4` from `register_before_send`; a 5xx or crashed request
  is released by `release/1` so a retry can re-claim.

  Because the pending row is the anchor — inserted independently of, and before,
  the body store — a failed `complete/4` cannot silently disable dedup: the
  reservation still blocks concurrent duplicates. A store failure is surfaced to
  telemetry (`[:barkpark, :idempotency, :store_error]`), never swallowed.

  ## Crash / stale-pending reclaim

  A reservation whose request dies before `complete/4`/`release/1` runs would
  otherwise wedge the key until the 24h sweep. `claim/2` reclaims a pending row
  older than `pending_ttl_seconds` (default 60s). The exact microsecond
  `inserted_at` returned by the insert or reclaim identifies the owner.
  Reclaim advances it. A writer that lost its claim rolls back, and its
  response callback cannot change the replacement claim.

  ## A write that committed and then answered a fault

  A 5xx releases the claim so the retry runs, because most 5xx come before
  any write. But a write can COMMIT and still answer a fault: a connection
  lost at commit (503), or a raise after the transaction returned (500).
  Releasing then lets the retry run the write a second time
  (task-717c91a6e9b6758b). So the plug holds its claim in the request
  process (`hold/2`), and the mutate door hands `mark_committed/0` to the
  batch as its `:in_transaction` hook, which the batch runs as the last
  statement inside its own transaction: the row becomes `"committed"`
  if and only if the write committed. `release/1` deletes only `"pending"`
  rows, so a committed row survives the 5xx, which is then recorded and
  replayed (`settle_fault/4`). A committed row with no recorded answer (the
  process died before before_send) is never reclaimed. Account writes store
  a fallback fault in the write transaction. Once the pending lease expires,
  the first retry finalizes that receipt before replaying it. A late response
  cannot replace a finalized receipt.
  Token writes without a fallback answer `:in_progress` until swept.

  Limits, by design:

    * The held key lives in the request process's dictionary. A write run in
      ANOTHER process (a Task, a GenServer call) does not see it,
      `mark_committed/0` is a no-op there, and a 5xx after that write
      releases the key as before.
    * Only the mutate door marks today: `Content` knows nothing about
      this module, and an in-process `Content.apply_mutations/3` with no hook
      marks nothing, whatever key is held. The other doors behind the plug
      (document and field ops, disconnect, the chat send) release on 5xx as
      before.
    * Dry runs and batches that roll back never mark: the mark is skipped
      for a dry run and rolls back with any refused batch.
    * The held key belongs to one request. Bandit serves a keep-alive
      connection's requests in one process, so the endpoint forgets it when a
      request starts and the plug forgets it in before_send.
  """

  import Ecto.Query
  require Logger
  alias Barkpark.Repo
  alias Barkpark.Repo.IdempotencyStore
  alias Barkpark.Repo.IdempotencyStore.Key

  @default_ttl_seconds 86_400
  @default_pending_ttl_seconds 60
  # Upper bound on rows one `sweep_batch/1` statement removes.
  @default_sweep_batch_limit 5_000

  @held_key :barkpark_idempotency_held_key

  @doc "Hold the claim and optional crash receipt for this request's transaction."
  @spec hold(%Key{}, nil | %{status: integer(), body: binary(), headers: map()}) :: :ok
  def hold(%Key{} = claim, fallback \\ nil) do
    Process.put(@held_key, {claim, fallback})
    :ok
  end

  @doc "Forget the held key. Run at every request start and in the plug's before_send."
  @spec forget_held_key() :: :ok
  def forget_held_key do
    Process.delete(@held_key)
    :ok
  end

  @doc """
  The hash this request process claimed, or nil. The chat send leases its turn
  under it, so a resend meets the first lease (task-3c949e2977c56597).
  """
  def held_key do
    case Process.get(@held_key) do
      {claim, _} -> claim.key_hash
      nil -> nil
    end
  end

  @doc """
  Mark the held key's pending row `"committed"`. Call it as the LAST statement
  inside the write's own transaction, so the mark commits or rolls back with
  the write. `:none` when this process holds no key (no Idempotency-Key, or a
  write running in another process). A lost claim aborts the transaction.
  """
  @spec mark_committed() :: :marked | :none
  def mark_committed do
    case Process.get(@held_key) do
      nil ->
        :none

      {claim, fallback} ->
        case Repo.update_all(owned(claim, ["pending"]), set: committed_fields(fallback)) do
          {1, _} ->
            :telemetry.execute([:barkpark, :idempotency, :marked_committed], %{count: 1}, %{
              key_hash: claim.key_hash
            })

            :marked

          {0, _} ->
            Repo.rollback(:idempotency_key_in_use)
        end
    end
  end

  defp committed_fields(nil), do: [state: "committed"]

  defp committed_fields(%{status: status, body: body, headers: headers}) do
    [state: "committed", status_code: status, response_body: body, response_headers: headers]
  end

  @doc """
  Settle a claim whose request answered 5xx (or nothing): a committed row
  records that answer, to be replayed; a pending row is released, so the retry
  runs. Returns `:recorded` when a committed row took the answer, else
  `:released`. With no answer (`status` nil) a committed row is left as it
  is: never released, never reclaimed.
  """
  def settle_fault(claim, status, body, headers) do
    if is_integer(status) and
         match?({1, _}, finalize(claim, ["committed"], status, body, headers)) do
      :recorded
    else
      release(claim)
      :released
    end
  end

  @doc """
  A verified account owns its keys across login sessions, within the resolved
  tenant and dataset. Encode the tuple without delimiters, in a namespace
  distinct from the original token hashes, which remain valid across deploys.
  """
  def hash_key(raw_key, {:user, user_id, workspace_id, project_id, dataset}, method, path)
      when is_binary(user_id) and is_binary(workspace_id) and is_binary(project_id) and
             is_binary(dataset) do
    {:user, user_id, workspace_id, project_id, dataset, method, path, raw_key}
    |> :erlang.term_to_binary(minor_version: 2)
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  def hash_key(raw_key, token_id, method, path) do
    material = "#{raw_key}|#{token_id}|#{method}|#{path}"
    :crypto.hash(:sha256, material) |> Base.encode16(case: :lower)
  end

  @doc "Bind a claim to canonical parameters, distinguishing objects from lists of pairs."
  @spec bound_scope(String.t(), term()) :: String.t()
  def bound_scope(scope, params) when is_binary(scope) do
    digest =
      params
      |> canonical()
      |> Jason.encode!()
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)

    scope <> ":" <> digest
  end

  defp canonical(%{__struct__: _} = struct), do: struct |> Map.from_struct() |> canonical()

  defp canonical(%{} = map) do
    pairs = Enum.map(map, fn {key, value} -> [to_string(key), canonical(value)] end)
    %{"m" => Enum.sort(pairs)}
  end

  defp canonical(list) when is_list(list), do: Enum.map(list, &canonical/1)
  defp canonical(other), do: other

  @doc """
  Claim an idempotency row whose payload identity is carried by `scope`.

  Unlike `claim/2`, this transaction-bound variant never reclaims a pending
  row: its caller inserts the claim, performs the mutation, and completes the
  row in one database transaction. A rollback removes all three together.
  Reusing the same key with a different scope fails closed.
  """
  def claim_exact(hash, scope) when is_binary(hash) and is_binary(scope) do
    IdempotencyStore.claim_exact(hash, scope)
  end

  @doc """
  Complete one exact pending claim with a JSON receipt.

  The scope and pending-state predicates are load-bearing: completing a row
  claimed for another payload, or overwriting an existing replay, is refused.
  """
  def complete_exact(hash, scope, receipt)
      when is_binary(hash) and is_binary(scope) and is_map(receipt) do
    IdempotencyStore.complete_exact(hash, scope, receipt)
  end

  @doc """
  Reads one recent completed exact-operation receipt inside the caller's
  transaction and within an explicit scope-prefix allowlist.
  """
  defdelegate lookup_completed_exact(hash, allowed_scope_prefixes, max_age_seconds),
    to: IdempotencyStore

  defdelegate lookup_completed_exact(hash, allowed_scope_prefixes, max_age_seconds, now),
    to: IdempotencyStore

  @doc """
  Look up a COMPLETED cached response. A pending reservation (no response yet)
  returns `:miss` — there is nothing to replay.
  """
  def lookup(hash) when is_binary(hash) do
    case Repo.get(Key, hash) do
      %Key{state: "completed"} = row ->
        {:ok,
         %{
           status: row.status_code,
           body: row.response_body,
           headers: row.response_headers || %{}
         }}

      _ ->
        :miss
    end
  end

  @doc """
  Claim-first reservation. Atomically insert a pending row for `hash`.

  Returns:

    * `{:claimed, claim}` — pass the returned claim to `hold/2` and then to
      `complete/4` (success/4xx) or `release/1` (5xx/abort).
    * `{:replay, cached}` — a completed row already exists; replay it.
    * `:in_progress` — a FRESH pending row is held by a concurrent request;
      caller returns 409 `idempotency_key_in_use`. Never re-executes.
    * `:mismatch` — the row was claimed under a different `scope`. A mount
      that binds the request into its scope gets this when one key is
      reused for a different request; caller returns 422
      `idempotency_key_reused`. Never re-executes and never replays.

  A stale pending row (crashed reservation older than `pending_ttl_seconds`) is
  reclaimed in place and returns a new claim, but only under its own scope.
  """
  def claim(hash, scope) when is_binary(hash) and is_binary(scope) do
    claim(hash, scope, DateTime.utc_now(), 0)
  end

  # Bound retries when a sweep, reclaim or response callback changed the row.
  defp claim(_hash, _scope, _now, attempt) when attempt >= 3, do: :in_progress

  defp claim(hash, scope, now, attempt) do
    row = %{key_hash: hash, scope: scope, state: "pending", inserted_at: now}

    case Repo.insert_all(Key, [row],
           on_conflict: :nothing,
           conflict_target: :key_hash,
           returning: true
         ) do
      {1, [claim]} -> {:claimed, claim}
      {0, _} -> resolve_conflict(hash, scope, now, attempt)
    end
  end

  defp resolve_conflict(hash, scope, now, attempt) do
    case Repo.get(Key, hash) do
      nil ->
        # Swept between our failed insert and this read — retry the whole claim.
        claim(hash, scope, DateTime.utc_now(), attempt + 1)

      # One key, two scopes: a request-bound mount saw the key reused for another
      # request.
      %Key{scope: other} when other != scope ->
        :mismatch

      row ->
        resolve_row(row, now, attempt)
    end
  end

  defp resolve_row(%Key{state: "completed"} = row, _now, _attempt), do: replay(row)

  defp resolve_row(%Key{state: "committed", status_code: status} = row, now, attempt)
       when is_integer(status) do
    if stale?(row.inserted_at, now) do
      # Only replay the fallback if it won the race with the response callback.
      case Repo.update_all(owned(row, ["committed"]), set: [state: "completed", inserted_at: now]) do
        {1, _} -> replay(row)
        {0, _} -> retry_conflict(row, attempt)
      end
    else
      :in_progress
    end
  end

  defp resolve_row(%Key{state: "pending"} = row, now, attempt) do
    if stale?(row.inserted_at, now) do
      # Match the exact stale lease we read. Only one reclaimer can advance it.
      query = from(k in owned(row, ["pending"]), select: k)

      case Repo.update_all(query, set: [inserted_at: now]) do
        {1, [claim]} -> {:claimed, claim}
        {0, _} -> retry_conflict(row, attempt)
      end
    else
      :in_progress
    end
  end

  defp resolve_row(_row, _now, _attempt), do: :in_progress

  defp retry_conflict(row, attempt),
    do: claim(row.key_hash, row.scope, DateTime.utc_now(), attempt + 1)

  defp owned(%Key{} = claim, states) do
    from(k in Key,
      where:
        k.key_hash == ^claim.key_hash and k.scope == ^claim.scope and
          k.inserted_at == ^claim.inserted_at and k.state in ^states
    )
  end

  defp replay(row) do
    {:replay,
     %{status: row.status_code, body: row.response_body, headers: row.response_headers || %{}}}
  end

  @doc "Cache a response only while the caller owns an unfinished claim."
  def complete(claim, status, body, headers) when is_integer(status) and is_binary(body) do
    finalize(claim, ["pending", "committed"], status, body, headers)
  end

  defp finalize(claim, states, status, body, headers) do
    query = owned(claim, states)

    Repo.update_all(query,
      set: [
        state: "completed",
        status_code: status,
        response_body: body,
        response_headers: headers_to_map(headers),
        inserted_at: DateTime.utc_now()
      ]
    )
  end

  @doc """
  Release a pending reservation without caching a response (5xx or aborted
  request) so a retry can re-claim the key. Only deletes rows still `pending` —
  a concurrently-completed row is left intact.
  """
  def release(claim), do: Repo.delete_all(owned(claim, ["pending"]))

  @doc """
  Legacy direct-store of a completed response (used by tests and any caller that
  already has the full response). Upserts a completed row; kept for the
  store/lookup round-trip contract.
  """
  def store(hash, scope, status, body, headers)
      when is_binary(hash) and is_binary(scope) and is_integer(status) and is_binary(body) do
    %Key{}
    |> Ecto.Changeset.change(%{
      key_hash: hash,
      scope: scope,
      state: "completed",
      status_code: status,
      response_body: body,
      response_headers: headers_to_map(headers),
      inserted_at: DateTime.utc_now()
    })
    |> Repo.insert!(
      on_conflict:
        {:replace,
         [:scope, :state, :status_code, :response_body, :response_headers, :inserted_at]},
      conflict_target: :key_hash
    )
  end

  def sweep(now \\ DateTime.utc_now()) do
    cutoff = DateTime.add(now, -ttl_seconds(), :second)

    {n, _} =
      from(k in Key, where: k.inserted_at < ^cutoff)
      |> Repo.delete_all()

    n
  end

  @doc """
  ONE BOUNDED PASS of `sweep/1` — deletes at most `sweep_batch_limit` expired
  rows, OLDEST first, and returns how many it removed.

  `sweep/1` is a single unbounded DELETE. That is fine for a table that is
  swept regularly; it is not fine for the first pass over a table that has
  never been swept at all, which is exactly the state this store was in
  (`Barkpark.Idempotency.Sweeper` explains why). The subquery picks the oldest
  `limit` expired keys by primary key and the outer DELETE removes just those,
  so one statement is bounded no matter how deep the backlog is. Returning 0
  means "nothing left past the TTL" and is the loop's terminator.
  """
  @spec sweep_batch(DateTime.t()) :: non_neg_integer()
  def sweep_batch(now \\ DateTime.utc_now()) do
    cutoff = DateTime.add(now, -ttl_seconds(), :second)

    victims =
      from(k in Key,
        where: k.inserted_at < ^cutoff,
        order_by: [asc: k.inserted_at],
        limit: ^sweep_batch_limit(),
        select: k.key_hash
      )

    {n, _} =
      from(k in Key, where: k.key_hash in subquery(victims))
      |> Repo.delete_all()

    n
  end

  defp stale?(nil, _now), do: true

  defp stale?(%DateTime{} = ts, now) do
    DateTime.compare(now, ts) == :gt and DateTime.diff(now, ts, :second) >= pending_ttl_seconds()
  end

  defp ttl_seconds do
    Application.get_env(:barkpark, :idempotency, [])
    |> Keyword.get(:ttl_seconds, @default_ttl_seconds)
  end

  defp pending_ttl_seconds do
    Application.get_env(:barkpark, :idempotency, [])
    |> Keyword.get(:pending_ttl_seconds, @default_pending_ttl_seconds)
  end

  defp sweep_batch_limit do
    Application.get_env(:barkpark, :idempotency, [])
    |> Keyword.get(:sweep_batch_limit, @default_sweep_batch_limit)
  end

  defp headers_to_map(list) when is_list(list), do: Map.new(list)
  defp headers_to_map(%{} = m), do: m
  defp headers_to_map(_), do: %{}
end
