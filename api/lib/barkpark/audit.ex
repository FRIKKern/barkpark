defmodule Barkpark.Audit do
  @moduledoc """
  The tenant-wide, append-only, tamper-evident audit event bus.

  `emit/1` is the ONLY write path. There is no update or delete: the table is
  immutable at the DB layer (a `BEFORE UPDATE/DELETE` trigger) and rows form a
  per-workspace sha256 hash chain (`hash = sha256(prev_hash <> canonical(row))`,
  see `Barkpark.Audit.Chain`). Silent tampering with history is therefore
  detectable via `verify_chain/1`.

  ## Why synchronous, not fire-and-forget

  Emit runs a single advisory-locked insert, atomic with the audited change
  when called inside the caller's transaction (the content mutate path). This
  is deliberate: a hash chain must be serialized to be correct, and an audit
  row must not be lost on a crash between request-return and a background
  write. The cost is one indexed insert under a per-workspace advisory lock —
  negligible latency, and it can never drift from the change it records.

  A mutate batch buffers its rows and appends them in one insert at commit
  (`defer_emits/0`, `flush_deferred!/0`), so it holds the lock only for that
  final append. The rows are still written inside the batch's transaction.
  """
  import Ecto.Query, warn: false

  alias Barkpark.{ProcessQueue, Repo}
  alias Barkpark.Audit.{Chain, Event}

  # Advisory-lock key prefix, folded into the hash so audit-chain locks never
  # collide with other advisory locks (e.g. the per-task locks) in the system.
  @lock_prefix "barkpark.audit.chain:"
  @nil_ws_key "\x00global"

  @doc """
  Append one event to the audit log. Accepts a map with:

    * `:category` (required) — one of `Barkpark.Audit.Event.categories/0`
    * `:action` (required) — the per-category verb
    * `:subject`, `:actor_type`, `:actor_id`, `:workspace_id`, `:project_id`,
      `:metadata` (all optional; `metadata` defaults to `%{}`)
    * `:occurred_at` (optional; stamped to now when absent)

  Serializes on a per-workspace advisory lock, chains the sha256 hash off the
  workspace's last row, and inserts. Returns `{:ok, %Event{}}` or
  `{:error, term}`.

  ## WHAT A FAILED EMIT ACTUALLY DOES INSIDE YOUR TRANSACTION, said plainly

  This doc used to say emit was "safe to call inside an enclosing
  `Repo.transaction` — it opens a savepoint, so a failed emit rolls back only
  itself". That was false, and it was load-bearing: `Content.Broadcast` cited
  it to justify logging-and-continuing on an audit error.

  Ecto opens NO savepoint for a nested `Repo.transaction`. The `Repo.transaction`
  below JOINS the caller's transaction, and the `Repo.rollback/1` on the insert
  error arm dooms the WHOLE thing — the caller's own writes included. The
  `mode: :savepoint` that would change that is never passed here, and adding it
  is not a drive-by (measured 2026-08-19: passing it on this call alone did not
  change the outcome under the test sandbox).

  Stated negatively, because that is the part a caller must plan around: a
  failed emit ABORTS the enclosing transaction. It does not roll back only
  itself, the caller's `{:error, changeset}` arrives on an already-doomed
  connection, and no `rescue` at the call site can undo that. This is
  reachable, not theoretical — `unique_index(:audit_events, [:hash])` exists
  precisely to reject a replayed or forked chain, and a changeset drift (a
  renamed category, a new required field) reaches the same arm.

  The behaviour is deliberate and is NOT a bug to fix: an audit row that cannot
  be written should take the unaudited change down with it. Callers that must
  survive a failed emit have to emit OUTSIDE their transaction, not hope for a
  savepoint. `audit_savepoint_claim_test.exs` pins today's behaviour and is
  written to RED if a future change ever makes the old sentence true.

  Distinct claim, do not confuse the two: the append-only guarantee in this
  module's `@moduledoc` (the `BEFORE UPDATE/DELETE` trigger) is TRUE and
  enforced — trigger `audit_events_no_update_delete` from migration
  `20260705120000_create_audit_events.exs`, guarded by
  `api/test/barkpark/audit_test.exs` ("UPDATE is rejected at the DB layer" /
  "DELETE is rejected at the DB layer"), which red when the trigger is dropped.
  """
  # @canonical capability:audit-emit aka:audit,trail,tamper,security-log
  @spec emit(map()) :: {:ok, Event.t()} | {:error, term()}
  def emit(attrs) when is_map(attrs) do
    fields = normalize(attrs)

    if deferring?() and Repo.in_transaction?(),
      do: buffer(fields),
      else: emit_now(fields)
  end

  defp emit_now(fields) do
    result =
      Repo.transaction(fn ->
        lock_chain(fields.workspace_id)
        prev = last_hash(fields.workspace_id)
        hash = Chain.hash(fields, prev)

        attrs =
          fields
          |> Map.put(:prev_hash, prev)
          |> Map.put(:hash, hash)

        case Repo.insert(Event.insert_changeset(attrs)) do
          {:ok, event} -> event
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    with {:ok, %Event{} = event} <- result do
      Repo.after_commit(fn -> safe_bridge(event) end)
    end

    result
  end

  # ── Deferred emits: one append per batch ───────────────────────────────
  #
  # A mutate batch used to append each row the moment it was written, which
  # took the workspace's chain lock at the batch's FIRST write and held it to
  # commit. Every batch into one workspace therefore ran one at a time, however
  # many writers there were (measured on guerrilla: about 3.5 documents a
  # second for a createOrReplace plus publish batch, flat under concurrency).
  #
  # Inside `defer_emits/0` … `flush_deferred!/0` an emit only VALIDATES its row
  # and buffers it in the process dictionary. `flush_deferred!/0`, the batch's
  # last statement before commit, takes the chain locks, reads each chain's
  # tail, hashes the buffered rows onto it in buffer order and writes them in
  # ONE insert. The lock is held from that insert to commit, not for the whole
  # batch. The chain is the same chain: each row's `prev_hash` is the row before
  # it, so `verify_chain/1` checks it exactly as before.
  #
  # Two things change, both deliberately. A buffered row's `id` and `hash` are
  # unknown until the flush, so `emit/1` answers `{:ok, %Event{id: nil,
  # hash: nil}}` for it. And two batches into one workspace now append in COMMIT
  # order, so a row's `occurred_at` can be earlier than the row before it in the
  # chain. The chain orders by `id`; nothing reads `occurred_at` as an order.
  @deferred_key :barkpark_audit_deferred
  @append_chunk 1_000
  @flushed_key :barkpark_audit_flushed

  @doc """
  Start buffering this process's `emit/1` calls made inside a transaction.

  Returns `:owner` when this call started the buffer, and `:nested` when an
  enclosing caller already owns it. Only the owner calls `flush_deferred!/0`
  and `finish_deferred/1`; a nested caller leaves the buffer alone, so an inner
  batch can never flush or drop rows an outer batch has buffered.
  """
  @spec defer_emits() :: :owner | :nested
  def defer_emits do
    if deferring?() do
      :nested
    else
      Process.put(@deferred_key, [])
      ProcessQueue.drop(@flushed_key)
      :owner
    end
  end

  @doc "True while this process buffers its emits (see `defer_emits/0`)."
  @spec deferring?() :: boolean()
  def deferring?, do: is_list(Process.get(@deferred_key))

  @doc """
  Append every buffered row to its chain in one insert. MUST be called inside
  the transaction the rows belong to, as its last statement: the chain locks
  it takes are held to commit. Stops buffering, so an emit after the flush
  appends directly. Raises when the insert fails, which rolls the transaction
  back with it, the same outcome a failed `emit/1` has always had.
  """
  @spec flush_deferred!() :: [Event.t()]
  def flush_deferred! do
    buffered = Process.delete(@deferred_key) || []

    events =
      case Enum.reverse(buffered) do
        [] -> []
        rows -> append_batch!(rows)
      end

    # Held until `finish_deferred/1`, after the commit and the batch's
    # post-commit hooks. A `ProcessQueue` keeps them out of the process
    # dictionary meanwhile (gh-36594).
    ProcessQueue.drop(@flushed_key)
    Enum.each(events, &ProcessQueue.push(@flushed_key, &1))
    events
  end

  @doc """
  End a deferred scope. `:committed` hands the flushed rows to the audit
  webhook bridge (post-commit, like `emit/1`); `:rolled_back` drops them. Both
  clear the buffer.
  """
  @spec finish_deferred(:committed | :rolled_back) :: :ok
  def finish_deferred(outcome) do
    Process.delete(@deferred_key)
    events = ProcessQueue.take(@flushed_key)

    if outcome == :committed and events != [] do
      Repo.after_commit(fn ->
        # A batch runs its per-event subscription queries off the request.
        if Application.get_env(:barkpark, :audit_dispatch_async, true) do
          Task.Supervisor.start_child(Barkpark.TaskSupervisor, fn ->
            Enum.each(events, &safe_bridge/1)
          end)
        else
          Enum.each(events, &safe_bridge/1)
        end
      end)
    end

    :ok
  end

  defp buffer(fields) do
    changeset = Event.insert_changeset(Map.put(fields, :hash, "deferred"))

    if changeset.valid? do
      Process.put(@deferred_key, [fields | Process.get(@deferred_key)])

      {:ok, %{Ecto.Changeset.apply_changes(changeset) | hash: nil}}
    else
      {:error, changeset}
    end
  end

  defp append_batch!(rows) do
    prepared =
      Enum.map(rows, fn fields ->
        entry =
          fields
          |> Map.merge(%{prev_hash: nil, hash: "pending"})
          |> Event.insert_changeset()
          |> Ecto.Changeset.apply_action!(:insert)
          |> Map.from_struct()
          |> Map.drop([:__meta__, :id])

        {fields.workspace_id, Chain.canonical(fields), entry}
      end)

    # Only the chaining needs the lock: the changesets and canonical bytes
    # above are built before it, so a big batch holds the lock for the hashing
    # and the insert, not for its validation.
    prepared
    |> Enum.map(&elem(&1, 0))
    |> lock_chains!()

    {entries, _tails} =
      Enum.map_reduce(prepared, %{}, fn {ws, canonical, entry}, tails ->
        prev = Map.get_lazy(tails, ws, fn -> last_hash(ws) end)
        hash = Chain.link(canonical, prev)
        {%{entry | prev_hash: prev, hash: hash}, Map.put(tails, ws, hash)}
      end)

    # Multi-row INSERTs in buffer order: Postgres takes `nextval` for each
    # VALUES row in order, so ids ascend in buffer order and the chain reads
    # back in the order it was hashed. Chunked because one statement carries at
    # most 65,535 parameters (11 per row), and a dataset delete buffers a row
    # per document.
    entries
    |> Enum.chunk_every(@append_chunk)
    |> Enum.flat_map(fn chunk -> elem(Repo.insert_all(Event, chunk, returning: true), 1) end)
    |> Enum.sort_by(& &1.id)
  end

  @doc """
  Best-effort `emit/1` for a caller whose own change has ALREADY happened and
  must never be failed by an audit hiccup (a login, logout, lockout, session
  mint, webhook CRUD). The emit result is discarded and any raise, throw or
  exit is swallowed; always returns `:ok`. Nothing is logged.

  Swallowing here does NOT make a failed emit survivable inside a transaction:
  called within an open `Repo.transaction`, a failed emit still dooms it (see
  `emit/1`). Call it after the audited change has committed.

  A caller that must log the failure, count it, or return something other than
  `:ok` keeps its own wrapper (`Access`, `Accounts.NotificationWithhold`,
  `Content.Broadcast`).

  `emit_fun` exists only so a test can drive the throw and exit arms, which a
  real `emit/1` cannot be made to produce on demand; callers never pass it.
  """
  @spec emit_best_effort(map(), (map() -> term())) :: :ok
  def emit_best_effort(attrs, emit_fun \\ &emit/1) do
    emit_fun.(attrs)
    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  defp safe_bridge(%Event{id: id} = event) do
    # A SQL savepoint rollback can remove this row without clearing the
    # process-local callback queue when the outer transaction commits.
    if Repo.exists?(from e in Event, where: e.id == ^id) do
      Barkpark.Webhooks.Dispatcher.dispatch_audit_async(event)
    end
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  @doc """
  Verify the hash chain for `workspace_id` (pass `nil` for the global/no-tenant
  chain). Returns `:ok` or `{:error, {:broken_at, id}}`.
  """
  @spec verify_chain(String.t() | nil) :: :ok | {:error, {:broken_at, term()}}
  def verify_chain(workspace_id) do
    query =
      from e in Event,
        where:
          fragment("? IS NOT DISTINCT FROM ?", e.workspace_id, type(^workspace_id, Ecto.UUID)),
        order_by: [asc: e.id]

    # Bundle merges verify in their write transaction. Stream the chain to keep
    # memory bounded during large restores.
    rows = if Repo.in_transaction?(), do: Repo.stream(query), else: Repo.all(query)
    Chain.verify(rows)
  end

  @doc "The most recent audit events across all workspaces (admin activity view)."
  @spec recent(non_neg_integer()) :: [Event.t()]
  def recent(limit \\ 20) do
    Repo.all(from e in Event, order_by: [desc: e.id], limit: ^limit)
  end

  @doc "Recent audit events attributed to an organization (via metadata), newest first."
  @spec recent_for_org(binary(), non_neg_integer()) :: [Event.t()]
  def recent_for_org(org_id, limit \\ 20) when is_binary(org_id) do
    Repo.all(
      from e in Event,
        where: fragment("?->>'organization_id' = ?", e.metadata, ^org_id),
        order_by: [desc: e.id],
        limit: ^limit
    )
  end

  @doc "List events for a workspace, newest first (a simple read surface)."
  @spec list_for_workspace(String.t() | nil, keyword()) :: [Event.t()]
  def list_for_workspace(workspace_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, 100)

    Repo.all(
      from e in Event,
        where:
          fragment("? IS NOT DISTINCT FROM ?", e.workspace_id, type(^workspace_id, Ecto.UUID)),
        order_by: [desc: e.id],
        limit: ^limit
    )
  end

  # ── internals ──────────────────────────────────────────────────────────

  @doc """
  Take the workspace's audit-chain advisory lock (`emit/1` takes it too).

  MUST be called inside an open transaction; it is held to commit/rollback and
  is re-entrant within that transaction. Exposed so a caller that takes another
  advisory lock AND may emit in the same transaction can take this one FIRST,
  keeping one global lock order (`DedupWall.lock_publish_scope!/3` does).

  ONE ORDER FOR SHARED ROWS: take this lock BEFORE writing a row another
  writer of the same workspace may also write — a dataset
  (`Tenancy.create_dataset/2`), a schema (`Content.upsert_schema/3`), the
  workspace row itself (`Tenancy.establish_default_workspace!/0`, the test
  fixture `vacate_default_seat!/0`). A writer that holds such a row and then
  emits, against one that holds audit(ws) and then writes the same row, is a
  40P01 (`audit_lock_order_test.exs` pins both). Under the test sandbox every
  test is one transaction, so an emit early in a test holds audit(ws) to its
  end: a later shared-row write in that test meets the other order.

  The one exception is FOR KEY SHARE on `workspaces(ws)`: any writer that
  inserts a row referencing it takes that lock (the FK check) and emits
  afterwards, so it comes BEFORE audit(ws) and cannot be reordered. A
  transaction holding audit(ws) must therefore never take a row lock on
  `workspaces(ws)` that conflicts with KEY SHARE — a key-modifying UPDATE
  (`id`, `slug`) or FOR UPDATE. `lib/` has no such write (no workspace rename);
  a test that renamed the shared Default after auditing did, and deadlocked the
  async suite (task-8051eddcd3c9f30f).
  """
  @spec lock_chain!(String.t() | nil) :: :ok
  def lock_chain!(workspace_id) do
    lock_chain(workspace_id)
    :ok
  end

  @doc "Try to take the transaction's audit-chain lock without waiting."
  @spec try_lock_chain(String.t() | nil) :: boolean()
  def try_lock_chain(workspace_id) do
    %{rows: [[locked?]]} =
      Repo.query!("SELECT pg_try_advisory_xact_lock($1::bigint)", [lock_key(workspace_id)])

    locked?
  end

  @doc """
  Lock several audit chains inside an open transaction. Take the shared
  global and Default key first when needed, then take other workspace keys
  in ascending order.
  """
  @spec lock_chains!([String.t() | nil]) :: :ok
  def lock_chains!([]), do: :ok
  def lock_chains!([workspace_id]), do: lock_chain!(workspace_id)

  def lock_chains!(workspace_ids) do
    global_key = lock_key(nil)

    workspace_ids
    |> Enum.map(fn
      nil -> global_key
      workspace_id -> lock_key(workspace_id)
    end)
    |> Enum.uniq()
    |> Enum.sort_by(&{&1 != global_key, &1})
    |> Enum.each(&advisory_lock/1)
  end

  # Transaction-scoped advisory lock keyed on the workspace, so concurrent
  # emits for the SAME workspace serialize on the chain tail (and the empty
  # first-row case is safe) while different workspaces never contend.
  defp lock_chain(workspace_id), do: workspace_id |> lock_key() |> advisory_lock()

  # crc32 → 0..2^32-1, which fits a bigint (the single-arg lock form); the
  # two-int4 form would overflow for keys above 2^31.
  defp lock_key(workspace_id), do: :erlang.crc32(@lock_prefix <> lock_scope(workspace_id))

  defp advisory_lock(key), do: Repo.query!("SELECT pg_advisory_xact_lock($1::bigint)", [key])

  # The global (nil-workspace) chain and the seeded Default's chain share ONE
  # lock (task-962637a90e406961). They are separate hash chains — `last_hash/1`
  # still reads each on its own — but nil-workspace rows are the Default's
  # back-compat surface, and writers touch both in one transaction: a
  # workspace-less draft publishing into the Default, a mutate batch over a
  # legacy row and a Default row. With two locks, each such transaction took
  # them in whatever order its writes came, and two of them in opposite orders
  # deadlocked (40P01, advisory 2301988177 = the global chain against the
  # Default's). One lock has no order to get wrong. It costs nothing between
  # workspaces: every other workspace keeps its own lock.
  #
  # No seated Default (a fresh database, a vacated seat) keeps the global key.
  defp lock_scope(nil) do
    case Barkpark.Tenancy.get_default_workspace() do
      %{id: id} when is_binary(id) -> id
      _ -> @nil_ws_key
    end
  end

  defp lock_scope(workspace_id), do: workspace_id

  defp last_hash(workspace_id) do
    Repo.one(
      from e in Event,
        where:
          fragment("? IS NOT DISTINCT FROM ?", e.workspace_id, type(^workspace_id, Ecto.UUID)),
        order_by: [desc: e.id],
        limit: 1,
        select: e.hash
    ) || Chain.genesis()
  end

  defp normalize(attrs) do
    %{
      category: fetch_s(attrs, :category),
      action: fetch_s(attrs, :action),
      subject: fetch_s(attrs, :subject),
      actor_type: fetch_s(attrs, :actor_type),
      actor_id: fetch_s(attrs, :actor_id),
      workspace_id: fetch_s(attrs, :workspace_id),
      project_id: fetch_s(attrs, :project_id),
      metadata: get(attrs, :metadata) || %{},
      occurred_at: get(attrs, :occurred_at) || DateTime.utc_now()
    }
  end

  defp get(attrs, key), do: Map.get(attrs, key, Map.get(attrs, to_string(key)))

  defp fetch_s(attrs, key) do
    case get(attrs, key) do
      nil -> nil
      v when is_binary(v) -> v
      v -> to_string(v)
    end
  end
end
