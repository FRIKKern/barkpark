defmodule Barkpark.Content.EventLog do
  @moduledoc """
  Read-side domain queries over the `mutation_events` backlog that the SSE
  listen stream (`BarkparkWeb.ListenController`) needs.

  Owns two reads the controller used to build inline, so the web layer keeps
  ONLY transport (cursor paging over HTTP, chunking) and never touches `Repo`
  or the schemas directly:

    * `replay_since/4` — the keyset-paginated Last-Event-ID replay stream.
    * `document_present?/2` — the delete-vs-owner-ACL tombstone discriminator.
    * `log_id/0` — which event log this is, for the welcome frame (#27410).

  Both queries are intentionally distinct from `Barkpark.Content.Analytics`'
  scope helpers: replay filters on the DENORMALISED `mutation_events.workspace_id`
  (never an INNER JOIN to `documents`) so delete tombstones survive, and the
  presence check is deliberately scope-free (it asks only whether the row still
  physically exists). See the per-function docs.
  """

  import Ecto.Query

  alias Barkpark.Repo
  alias Barkpark.Content.{Document, DocumentAccess, MutationEvent}

  # Keyset page size for the Last-Event-ID replay. The backlog grows without
  # bound, so replay is fetched one bounded batch at a time (below) instead of a
  # single unbounded Repo.all — a small resume cursor no longer loads the whole
  # history onto the heap. Overridable per call via `replay_since(.., batch: N)`
  # (tests drive a tiny batch to exercise the pagination loop across boundaries).
  @replay_batch 500

  @doc """
  Return a lazy Stream of mutation_events for dataset with id > since, oldest
  first, through a fixed replay cutoff. An unsettled cutoff leaves the cursor
  unchanged (empty stream). The SSE controller waits for a safe cutoff before
  sending the welcome and passes it as `:through`. Keyset pagination keeps
  one batch on the heap. Pass `batch: N` to override the page size.

  With a non-nil `workspace_id`, only events whose own denormalised
  `mutation_events.workspace_id` matches are returned — the SSE stream is the
  hard tenant boundary for real-time changes, mirroring the query-layer WHERE
  workspace_id filter. The filter is row-local, so paging never widens the
  tenant boundary.

  The filter reads `mutation_events.workspace_id` (stamped from
  `doc.workspace_id` by `save_event/5` on every write) rather than INNER-JOINing
  the owning `documents` row. A join would silently DROP every delete tombstone:
  a delete's `documents` row is GONE by the time we replay, so the join matches
  nothing and the tenant-scoped listener never learns the doc was deleted (its
  cache serves the deleted doc forever). The event's own denormalised column
  survives the delete and is the correct tenant discriminator here.

  Three workspace values, three DIFFERENT filters — the middle one is the point:

    * a binary id  → `workspace_id == <id>` (the hard tenant boundary).
    * `:shared_only` → `workspace_id IS NULL`. This is the empty-scope sentinel
      `BarkparkWeb.ScopeHelpers.scope_opts/1` emits when a REQUEST resolved no
      workspace (task-3e2a70930c6df723); it means "the shared/global layer",
      never "every tenant". Mirrors `Content.Scope.scope_to_workspace/3`'s own
      `:shared_only` arm, so the SSE replay leg lands on the same answer as
      every other request-driven read.
    * `nil` → unfiltered (back-compat). Reachable ONLY from an internal caller
      that deliberately wants the global read: `ListenController.listen/2` now
      derives its filter from `scope_opts/1`, so an unresolved REQUEST produces
      `:shared_only` and can no longer reach this arm. It used to — that was the
      cross-tenant replay (a nil-workspace subscriber resumed and received every
      co-dataset tenant's mutation events, document payload included).
  """
  def replay_since(dataset, since, workspace_id \\ nil, opts \\ [])

  def replay_since(dataset, since, nil, opts) when is_integer(since) do
    batch = Keyword.get(opts, :batch, @replay_batch)

    # `type != "listener"` mirrors the `Sync.Outbox` egress exclusion (#5626,
    # PDF-D18): Personal Dev Fleet listener presence is per-machine truth and
    # must never resurface through the Last-Event-ID replay to an SSE consumer.
    from(e in MutationEvent,
      where: e.dataset == ^dataset and e.type != "listener",
      order_by: e.id,
      limit: ^batch
    )
    |> keyset_stream(since, batch, opts)
  end

  # The empty-scope sentinel: the SHARED layer (`workspace_id IS NULL`) only —
  # NOT every tenant. Ordered before the binary clause purely for readability;
  # the two are disjoint. `type != "listener"` is carried here too, so the
  # eventId-70357 egress exclusion holds on all THREE legs.
  def replay_since(dataset, since, :shared_only, opts) when is_integer(since) do
    batch = Keyword.get(opts, :batch, @replay_batch)

    from(e in MutationEvent,
      where: e.dataset == ^dataset and is_nil(e.workspace_id) and e.type != "listener",
      order_by: e.id,
      limit: ^batch
    )
    |> keyset_stream(since, batch, opts)
  end

  def replay_since(dataset, since, workspace_id, opts)
      when is_integer(since) and is_binary(workspace_id) do
    batch = Keyword.get(opts, :batch, @replay_batch)

    # `type != "listener"` — same egress exclusion as the nil-workspace leg
    # above (#5626, PDF-D18): listener presence never resurfaces through replay.
    from(e in MutationEvent,
      where: e.dataset == ^dataset and e.workspace_id == ^workspace_id and e.type != "listener",
      order_by: e.id,
      limit: ^batch
    )
    |> narrow_project(Keyword.get(opts, :project_id))
    |> keyset_stream(since, batch, opts)
  end

  def replay_since(_dataset, _since, _workspace_id, _opts), do: []

  @doc """
  The newest `mutation_events.id` visible to a stream with this exact scope
  through the cutoff, or `nil` when empty or unsettled. A fresh listener's
  welcome frame carries this id so a client that disconnects before
  any live event arrives still has a Last-Event-ID to resume from on
  reconnect, instead of nothing (and therefore no replay at all).

  Both this query and `replay_since/4` apply the same workspace scope,
  project narrowing, listener exclusion, and shared document policy so a
  client can resume from this cursor.
  """
  def head_event_id(dataset, workspace_id \\ nil, opts \\ [])

  def head_event_id(dataset, nil, opts) do
    from(e in MutationEvent, where: e.dataset == ^dataset and e.type != "listener")
    |> DocumentAccess.scope_generic()
    |> scoped_head(opts)
  end

  def head_event_id(dataset, :shared_only, opts) do
    from(e in MutationEvent,
      where: e.dataset == ^dataset and is_nil(e.workspace_id) and e.type != "listener"
    )
    |> DocumentAccess.scope_generic()
    |> scoped_head(opts)
  end

  def head_event_id(dataset, workspace_id, opts) when is_binary(workspace_id) do
    from(e in MutationEvent,
      where: e.dataset == ^dataset and e.workspace_id == ^workspace_id and e.type != "listener"
    )
    |> narrow_project(Keyword.get(opts, :project_id))
    |> DocumentAccess.scope_generic()
    |> scoped_head(opts)
  end

  def head_event_id(_dataset, _workspace_id, _opts), do: nil

  defp scoped_head(query, opts) do
    case Keyword.get_lazy(opts, :through, fn -> replay_cutoff(2_000) end) do
      :busy -> nil
      high -> query |> where([e], e.id <= ^high) |> Repo.aggregate(:max, :id)
    end
  end

  @doc """
  The id of this database's event log, as a string UUID (#27410): what a
  listen stream's welcome frame carries as `eventLogId`.

  Every reconnect to the same database reads the same id. Another log reads
  another one: another instance or a reset database has its own row, and a
  dump restored into another database was made under another cluster
  (`system_identifier`) or database oid, so its first read here replaces the
  id. Both, because the oid alone repeats: the first database made in a fresh
  cluster is 16384 in every cluster, so a dump restored onto a new server
  would keep the id. The id is random, made here, and never derived from a
  secret or a credential.

  One read on the usual path. The write runs only when the row is missing or
  was made in another database; two connections racing to make it both read
  the winner's id (the upsert updates only a row made elsewhere).
  """
  def log_id do
    case read_log_identity() do
      {id, origin, origin} -> id
      {_id, _stored, origin} -> claim_log_id(origin)
      {origin} -> claim_log_id(origin)
    end
  end

  # The database this connection is in, as {system_identifier, database_oid}.
  defp read_log_identity do
    %{rows: [row]} =
      Repo.query!("""
      SELECT i.log_id, i.system_identifier, i.database_oid,
             c.system_identifier, d.oid::bigint
      FROM pg_database d
      CROSS JOIN pg_control_system() c
      LEFT JOIN event_log_identity i ON i.singleton
      WHERE d.datname = current_database()
      """)

    case row do
      [nil, nil, nil, sys, oid] ->
        {{sys, oid}}

      [id, stored_sys, stored_oid, sys, oid] ->
        {Ecto.UUID.load!(id), {stored_sys, stored_oid}, {sys, oid}}
    end
  end

  defp claim_log_id({sys, oid} = origin) do
    Repo.query!(
      """
      INSERT INTO event_log_identity AS t
        (singleton, log_id, system_identifier, database_oid, inserted_at, updated_at)
      VALUES (true, $1, $2, $3, now(), now())
      ON CONFLICT (singleton) DO UPDATE
        SET log_id = EXCLUDED.log_id, system_identifier = EXCLUDED.system_identifier,
            database_oid = EXCLUDED.database_oid, updated_at = EXCLUDED.updated_at
        WHERE (t.system_identifier, t.database_oid)
              IS DISTINCT FROM (EXCLUDED.system_identifier, EXCLUDED.database_oid)
      """,
      [Ecto.UUID.dump!(Ecto.UUID.generate()), sys, oid]
    )

    {id, ^origin, ^origin} = read_log_identity()
    id
  end

  @doc """
  One page of the changed-since cursor (`GET /v1/data/changes/:dataset`,
  barkpark#36447): the events after `since`, in feed order, at most `limit` of
  them. With `events: true`, return every write. Otherwise collapse to the
  last event per document: `(project, dataset leaf, type, doc_id)`, not
  `doc_id` alone.

  Same row filter as `replay_since/4` on its two request arms (the
  denormalised `workspace_id`, so delete tombstones survive; `type !=
  "listener"`; `opts[:project_id]` narrowing; `DocumentAccess.scope_generic/1`).
  A `nil` workspace is refused (`[]`): only an internal caller could send it
  and this read has none.

  ## Why the feed is gap-free

  A position is `{xact_id, id}`: the id of the transaction that wrote the
  event (`pg_current_xact_id()`, the column default), then the event id. The
  feed is ordered by that pair and only returns SETTLED events: those whose
  transaction is older than the snapshot's `xmin`, the oldest transaction
  still running anywhere in the cluster. Every transaction older than `xmin`
  has committed or rolled back, and every transaction that commits later has
  an id at or above it. So once a position is returned, no event can ever
  appear before it, and paging by `position > since` neither skips nor
  repeats one, however writes interleave with the pages. Ordering by `id`
  alone cannot promise that: ids are taken at insert, not at commit.

  The price is latency, never loss: a long-running write transaction anywhere
  on the server holds back everything newer than it until it ends. Events
  written before the column existed have a NULL `xact_id`, sort as `'0'`, and
  all committed long ago.

  ## A read inside a writing transaction

  The read is meant to run on its own (the GET controller is the only
  caller). Run inside a transaction that has written, the reader's own events
  are NOT settled: its xid is at or above `xmin`, so they wait until it
  commits, like anyone else's. That is safe, and it is what production does.

  The one exception is the SQL sandbox (`Barkpark.Repo`'s pool is
  `Ecto.Adapters.SQL.Sandbox`, test only). There every test runs inside one
  transaction that never commits, so its own events would never settle and
  the feed could not be tested. Under the sandbox only, the reader's own
  transaction counts as settled (`pg_current_xact_id_if_assigned()`). That
  can hand out a position ahead of the reader's own commit, which is
  harmless where nothing ever commits, and is why the arm is never in the
  production query (`own_xact_settles?/0`).

  Returns `%{events: [{event, position}], cursor: position, has_more: bool}`.
  `cursor` is the position of the last event SCANNED (visible to the caller or
  not), or `since` when the page is empty, so the next page starts after
  everything this one looked at. `has_more` counts settled events only.
  """
  def changes_page(dataset, since, workspace_id, opts \\ [])

  def changes_page(dataset, {since_xact, since_id} = since, workspace_id, opts)
      when is_integer(since_xact) and is_integer(since_id) and
             (is_binary(workspace_id) or workspace_id == :shared_only) do
    limit = Keyword.fetch!(opts, :limit)

    rows =
      from(e in MutationEvent,
        where: e.dataset == ^dataset and e.type != "listener",
        where:
          fragment(
            "(COALESCE(?, '0'::xid8), ?) > (?::xid8, ?)",
            field(e, :xact_id),
            e.id,
            ^since_xact,
            ^since_id
          ),
        order_by: [asc: fragment("COALESCE(?, '0'::xid8)", field(e, :xact_id)), asc: e.id],
        limit: ^(limit + 1),
        select: {e, fragment("COALESCE(?, '0'::xid8)", field(e, :xact_id))}
      )
      |> where_settled(own_xact_settles?())
      |> narrow_workspace(workspace_id)
      |> narrow_project(Keyword.get(opts, :project_id))
      |> DocumentAccess.scope_generic()
      |> Repo.all()
      |> Enum.map(fn {e, xact} -> {e, {xact, e.id}} end)

    page = Enum.take(rows, limit)

    # A document is unique by (doc_id, type, dataset leaf), and a flat feed
    # spans every project of the workspace, so the collapse key carries all of
    # them: the same id in two projects, or with two types, is two documents.
    # The page is in feed order, so the last write per key wins.
    events =
      if Keyword.get(opts, :events, false) do
        page
      else
        page
        |> Enum.reduce(%{}, fn {e, _pos} = entry, acc ->
          Map.put(acc, {e.project_id, e.dataset_id, e.type, e.doc_id}, entry)
        end)
        |> Map.values()
        |> Enum.sort_by(fn {_e, pos} -> pos end)
      end

    %{
      events: events,
      cursor: if(page == [], do: since, else: page |> List.last() |> elem(1)),
      has_more: length(rows) > limit
    }
  end

  def changes_page(_dataset, since, _workspace_id, _opts),
    do: %{events: [], cursor: since, has_more: false}

  # Only settled events: see "A read inside a writing transaction" above. The
  # second clause, the reader's own transaction, is for the SQL sandbox only.
  # Outside it the query has no such arm, so a caller inside a writing
  # transaction cannot be handed a position its own commit could land behind.
  defp where_settled(query, false) do
    where(
      query,
      [e],
      fragment(
        "(? IS NULL OR ? < pg_snapshot_xmin(pg_current_snapshot()))",
        field(e, :xact_id),
        field(e, :xact_id)
      )
    )
  end

  defp where_settled(query, true) do
    where(
      query,
      [e],
      fragment(
        "(? IS NULL OR ? < pg_snapshot_xmin(pg_current_snapshot()) OR ? = pg_current_xact_id_if_assigned())",
        field(e, :xact_id),
        field(e, :xact_id),
        field(e, :xact_id)
      )
    )
  end

  defp own_xact_settles? do
    Keyword.get(Application.get_env(:barkpark, Barkpark.Repo, []), :pool) ==
      Ecto.Adapters.SQL.Sandbox
  end

  defp narrow_workspace(query, :shared_only), do: where(query, [e], is_nil(e.workspace_id))

  defp narrow_workspace(query, ws) when is_binary(ws),
    do: where(query, [e], e.workspace_id == ^ws)

  # `opts[:project_id]` narrows the replay to one project (owner ruling #50:
  # a listen stream opened on a project URL). Absent keeps the workspace-wide
  # replay.
  defp narrow_project(query, project_id) when is_binary(project_id),
    do: where(query, [e], e.project_id == ^project_id)

  defp narrow_project(query, _), do: query

  @doc """
  An inclusive upper bound for integer listen cursors, or `:busy` if a
  transaction could still commit a lower id. Wait at most `wait_ms` for it.

  Read the high id FIRST. With bigserial's CACHE 1, a later nextval cannot
  land below it. Every earlier nextval holds RowExclusiveLock on the sequence
  until its transaction ends. Sample those holders after the read, then read
  the events in a fresh snapshot after they finish. Only wait for the original
  holders, so steady writes cannot starve replay. No writer is blocked.

  Filtering on xact_id < xmin alone would not protect integer cursors: an
  older transaction can allocate a higher sequence id than a newer one.
  """
  def replay_cutoff(wait_ms) do
    high = Repo.aggregate(MutationEvent, :max, :id) || 0
    deadline = System.monotonic_time(:millisecond) + wait_ms
    await_writers(sequence_writers(), high, deadline, 10)
  end

  defp sequence_writers do
    # Sandbox tests read their own uncommitted fixtures. Other sandbox
    # transactions never commit and must not block that read. Unboxed tests
    # and autocommit readers have no assigned xid and use the real barrier.
    %{rows: rows} =
      Repo.query!(
        """
        SELECT virtualtransaction FROM pg_locks
        WHERE locktype = 'relation' AND relation = 'mutation_events_id_seq'::regclass
          AND database = (SELECT oid FROM pg_database WHERE datname = current_database())
          AND mode = 'RowExclusiveLock' AND granted AND pid IS DISTINCT FROM pg_backend_pid()
          AND NOT ($1 AND pg_current_xact_id_if_assigned() IS NOT NULL)
        """,
        [own_xact_settles?()]
      )

    MapSet.new(rows)
  end

  defp await_writers(writers, high, deadline, delay) do
    remaining = deadline - System.monotonic_time(:millisecond)

    cond do
      MapSet.size(writers) == 0 ->
        high

      remaining <= 0 ->
        :busy

      true ->
        Process.sleep(min(delay, remaining))

        await_writers(
          MapSet.intersection(writers, sequence_writers()),
          high,
          deadline,
          min(delay * 2, 100)
        )
    end
  end

  # Drive the ordered, `limit`-bounded `base_query` as a keyset cursor: each step
  # fetches one batch with `id > cursor`, emits it, and advances the cursor to
  # the batch's last id; a batch shorter than `batch` is the tail, so we stop.
  # Emitting batches lazily (Stream.unfold → flat_map) keeps at most one batch of
  # structs on the heap regardless of how far back the resume cursor points.
  defp keyset_stream(base_query, since, batch, opts) do
    cutoff = Keyword.get_lazy(opts, :through, fn -> replay_cutoff(0) end)
    through = if cutoff == :busy, do: since, else: cutoff
    base_query = base_query |> DocumentAccess.scope_generic() |> where([e], e.id <= ^through)

    Stream.unfold(since, fn
      nil ->
        nil

      cursor ->
        case Repo.all(where(base_query, [e], e.id > ^cursor)) do
          [] -> nil
          rows -> {rows, if(length(rows) < batch, do: nil, else: List.last(rows).id)}
        end
    end)
    |> Stream.flat_map(& &1)
  end

  @doc """
  True when a `documents` row for `doc_id` in `dataset` still physically exists.

  Deliberately scope-free: the listen path uses this only to distinguish an
  owner-row ACL denial (row present, filtered out for ownership) from a genuine
  delete (row gone), so it must ask about raw row existence, NOT a scoped read.
  """
  def document_present?(doc_id, dataset) do
    Repo.exists?(from(d in Document, where: d.doc_id == ^doc_id and d.dataset == ^dataset))
  end

  @doc """
  Whether the document an event describes still exists: the same `doc_id`
  and `type` in the event's own workspace, project and dataset leaf (`nil`
  workspace or project: the shared layer or a project-less row). Never
  answered by a same-named document of another tenant, project or type. The
  changes cursor's `deleted` flag reads it (barkpark#36447).
  """
  def event_document_present?(%MutationEvent{} = e) do
    from(d in Document,
      where: d.doc_id == ^e.doc_id and d.dataset == ^e.dataset and d.type == ^e.type
    )
    |> match_column(:workspace_id, e.workspace_id)
    |> match_column(:project_id, e.project_id)
    |> then(fn q -> if e.dataset_id, do: match_column(q, :dataset_id, e.dataset_id), else: q end)
    |> Repo.exists?()
  end

  defp match_column(query, field, nil), do: where(query, [d], is_nil(field(d, ^field)))
  defp match_column(query, field, value), do: where(query, [d], field(d, ^field) == ^value)
end
