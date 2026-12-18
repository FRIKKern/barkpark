defmodule Barkpark.Groq.ResultCache do
  @moduledoc """
  Keeps GROQ results between document writes, keyed by what was asked and
  invalidated by the sync tags the result carries (gh-23088).

  ## Key

  A SHA-256 of everything that can change the answer: dataset, perspective,
  the whole `scope_opts` (workspace, project, caller context, preview ids),
  identity, project, `resultSourceMap` mode, the query text and its params.
  Two callers share an entry only when all of these are equal, so an entry
  never crosses a tenant, a perspective, an auth scope or a param set.

  ## Invalidation

  A stored result remembers its readable sync tags as dependencies: `_all`,
  `type:<type>` and `doc:<published id>`. Every create, patch, publish,
  unpublish, discard and delete is announced after commit by
  `Barkpark.Content.Broadcast`, which calls `invalidate/1` IN THE WRITING
  PROCESS before it broadcasts: the entries of that workspace that depend on
  `_all`, on the document's type or on the document are gone before the write
  returns, so a read after a committed write never sees the old answer. A
  shared-layer document (no workspace) clears them in every workspace; a
  schema write (`Barkpark.Content.SchemaChanges`) clears everything.

  This process also listens on the document-list and schema topics of every
  workspace and dataset it has served, for writes on other nodes. Any other
  message on those topics clears everything.

  ## A write during a read

  The reader takes a generation before it reads: this incarnation, its
  workspace's counter and the all-workspaces counter. Every invalidation
  moves a counter first and drops entries by tag second. The reader hands
  its result to this process, which indexes it, adds it as a pending entry
  (never served), checks the generation and only then publishes it. A write
  that moved the generation before that check drops it; one that moved it
  after finds it by its tags. So a result read before a commit is never
  served after the commit's invalidation.

  Stores, pruning and unsubscribing all run in this process, one at a time,
  so a store can never land between a scope's empty check and its
  unsubscribe. Lookups and a writer's own invalidation stay in the caller's
  process, straight against the tables: the writer takes the entry, and this
  process settles its index rows and counters, sweeping up after a writer
  killed in between on every prune and before any eviction.

  The tables belong to one incarnation of this process
  (`Barkpark.Groq.ResultCache.Tables`): a restart makes new ones, and
  anything still holding the old ones touches nothing.

  ## What is never cached

    * A read with no workspace id in `scope_opts` (internal callers, flat
      routes).
    * A grant-scoped read, or any caller holding grants: whether a grant
      still reads depends on its grantor's live authority
      (`Content.Scope`), which no announcement covers.
    * A query that calls `now()` or `dateTime::now()` (found in the parsed
      tree), or that ran with a fixed `:now`.
    * A result that read media files or view counts (asset documents,
      `_views7d`): those change without a document announcement.
    * A result over `:max_entry_bytes`.

  ## Bounds

  `config :barkpark, Barkpark.Groq.ResultCache, ...`:

    * `:max_entries` — 2_000; the oldest entry goes first.
    * `:max_bytes` — 67_108_864, the stored results together.
    * `:max_entry_bytes` — 1_048_576, one stored result.
    * `:ttl_ms` — 60_000, for a write that announces nothing (raw SQL, a seed).
    * `:prune_ms` — 60_000: how often expired entries go, and with them the
      subscriptions and counters of every workspace and dataset that holds no
      entry. `clear/0` drops those too.
    * `:max_queue` — 1_000: past this many waiting messages a result is not
      handed over (a miss next time, never a slow reader).

  `config :barkpark, :groq_result_cache, false` turns it off; `config/test.exs`
  does, because fixtures write without announcements and an entry must not
  outlive its sandbox.

  Every lookup emits `[:barkpark, :groq, :result_cache]` with `%{count: 1}`
  and `%{result: :hit | :miss | :bypass}`.
  """

  use GenServer

  alias Barkpark.Content.{Broadcast, SchemaChanges}
  alias Barkpark.Groq.ResultCache.Tables

  @type key :: {binary(), String.t(), String.t()}
  @type dep :: :all | {:type, String.t()} | {:doc, String.t()}

  # ── Reader side ──────────────────────────────────────────────────────────

  @doc "Whether the cache is on (`config :barkpark, :groq_result_cache`, default true)."
  @spec enabled?() :: boolean()
  def enabled?, do: Application.get_env(:barkpark, :groq_result_cache, true) == true

  @doc """
  The cache key for a parsed query, or nil when it must not be cached. `opts`
  are `Barkpark.Groq.query/3`'s.
  """
  @spec key(String.t(), map(), term(), keyword()) :: key() | nil
  def key(query, params, tree, opts) do
    scope_opts = Keyword.get(opts, :scope_opts, [])
    workspace_id = Keyword.get(scope_opts, :workspace_id)
    dataset = Keyword.get(opts, :dataset)

    if enabled?() and Tables.current() != nil and is_binary(workspace_id) and
         is_binary(dataset) and not grant_scoped?(scope_opts) and Keyword.get(opts, :now) == nil and
         not calls_now?(tree) do
      parts = {
        dataset,
        Keyword.get(opts, :perspective, :published),
        scope_opts,
        Keyword.get(opts, :identity),
        Keyword.get(opts, :project_id),
        Keyword.get(opts, :source_map),
        query,
        params
      }

      hash = :crypto.hash(:sha256, :erlang.term_to_binary(parts, [:deterministic]))
      {hash, workspace_id, dataset}
    end
  end

  defp grant_scoped?(scope_opts) do
    Keyword.get(scope_opts, :grant_scoped, false) == true or
      match?(%{grants: [_ | _]}, Keyword.get(scope_opts, :caller_context))
  end

  @doc false
  # Whether the parsed tree calls `now()` in any namespace.
  @spec calls_now?(term()) :: boolean()
  def calls_now?({:func, _namespace, "now", _args}), do: true
  def calls_now?(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> calls_now?()
  def calls_now?(list) when is_list(list), do: Enum.any?(list, &calls_now?/1)
  def calls_now?(%{} = map), do: map |> Map.values() |> calls_now?()
  def calls_now?(_other), do: false

  @doc "The stored result for `key`, or `:miss`."
  @spec get(key()) :: {:ok, map()} | :miss
  def get({hash, _ws, _dataset}) do
    now = System.monotonic_time(:millisecond)
    with_tables(&Tables.fetch(&1, hash, now)) || :miss
  end

  @doc """
  Called before the read: subscribes to the workspace's and dataset's topics
  and returns the generation the read starts from, or nil when the cache is
  not reachable (then nothing is stored).
  """
  @spec begin(key()) :: term() | nil
  def begin({_hash, ws, dataset}) do
    watched? = with_tables(&:ets.member(&1.meta, {:watched, ws, dataset}))

    if watched? == true or call({:watch, ws, dataset}) == :ok,
      do: with_tables(&Tables.generation(&1, ws))
  end

  @doc """
  Hands `out` (`result_json` as a binary) to the cache process, to store under
  `key` with its readable sync tags as dependencies unless an invalidation
  came since `generation`. Never waits; a busy cache drops it.
  """
  @spec put(key(), term(), map(), [String.t()]) :: :ok
  def put(_key, nil, _out, _tags), do: :ok

  def put({hash, ws, dataset}, generation, %{result_json: json} = out, tags) do
    json = IO.iodata_to_binary(json)
    bytes = byte_size(json) + :erlang.external_size(Map.delete(out, :result_json))

    with true <- bytes <= config(:max_entry_bytes, 1_048_576),
         pid when is_pid(pid) <- Process.whereis(__MODULE__),
         {:message_queue_len, waiting} <- Process.info(pid, :message_queue_len),
         true <- waiting < config(:max_queue, 1_000) do
      entry = {hash, ws, dataset, deps(dataset, tags), bytes, %{out | result_json: json}}
      GenServer.cast(pid, {:put, entry, generation})
    end

    :ok
  end

  @doc """
  Drops the entries a broadcast message makes stale, in the calling process.
  `Barkpark.Content.Broadcast` calls it before every broadcast, so the entries
  are gone before the write returns. Other messages are ignored.
  """
  @spec invalidate(term()) :: :ok
  def invalidate(msg) do
    with_tables(&Tables.invalidate(&1, msg))
    :ok
  end

  @doc "Emits the lookup telemetry."
  @spec emit(:hit | :miss | :bypass) :: :ok
  def emit(result),
    do: :telemetry.execute([:barkpark, :groq, :result_cache], %{count: 1}, %{result: result})

  @doc "Drops every entry, subscription and counter."
  @spec clear() :: :ok
  def clear, do: call(:clear)

  @doc "Drops expired entries, then the scopes that hold none."
  @spec prune() :: :ok
  def prune, do: call(:prune)

  @doc "Waits until every message sent to the cache so far is handled."
  @spec sync() :: :ok
  def sync, do: call(:sync)

  @doc "How many results are stored."
  @spec size() :: non_neg_integer()
  def size, do: with_tables(&:ets.info(&1.entries, :size)) || 0

  @doc "Entries, watched scopes, generation counters and subscribed topics."
  @spec stats() :: map()
  def stats do
    case call(:stats) do
      %{} = stats -> stats
      _ -> %{entries: 0, watched: 0, generations: 0, topics: 0}
    end
  end

  @doc false
  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  # Readable tags of this dataset as dependencies; the opaque twins repeat them.
  defp deps(dataset, tags) do
    prefix = "bp:ds:#{dataset}:"

    tags
    |> Enum.flat_map(fn tag ->
      if String.starts_with?(tag, prefix) do
        case binary_part(tag, byte_size(prefix), byte_size(tag) - byte_size(prefix)) do
          "_all" -> [:all]
          "type:" <> type -> [{:type, type}]
          "doc:" <> id -> [{:doc, id}]
          _ -> []
        end
      else
        []
      end
    end)
    |> Enum.uniq()
  end

  # The live tables, or nil. Tables of a dead incarnation raise ArgumentError
  # on every operation: a no-op here.
  defp with_tables(fun) do
    case Tables.current() do
      nil -> nil
      tables -> fun.(tables)
    end
  rescue
    ArgumentError -> nil
  end

  defp call(msg) do
    GenServer.call(__MODULE__, msg)
  catch
    :exit, _ -> :error
  end

  defp config(key, default) do
    :barkpark
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(key, default)
  end

  # ── GenServer ────────────────────────────────────────────────────────────

  @impl true
  def init(_opts) do
    tables = Tables.new()
    schedule_prune()
    {:ok, %{tables: tables, topics: MapSet.new()}}
  end

  @impl true
  def handle_cast({:put, entry, generation}, %{tables: tables} = state) do
    ttl = config(:ttl_ms, 60_000)

    if Tables.store(tables, entry, generation, ttl, config(:pending_hook, nil)) == :stored do
      Tables.shrink(tables, config(:max_entries, 2_000), config(:max_bytes, 67_108_864))
    end

    {:noreply, state}
  end

  # A writer took an entry in its own process; settle what it left.
  def handle_cast({:release, seq, hash}, state) do
    Tables.release(state.tables, seq, hash)
    {:noreply, state}
  end

  @impl true
  def handle_call({:watch, ws, dataset}, _from, %{tables: tables} = state) do
    topics =
      ws
      |> topics(dataset)
      |> Enum.reduce(state.topics, fn topic, acc ->
        if MapSet.member?(acc, topic) do
          acc
        else
          :ok = Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)
          MapSet.put(acc, topic)
        end
      end)

    # A reader that took the generation before this subscription stores nothing.
    Tables.bump(tables, {:gen, ws})
    :ets.insert(tables.meta, {{:watched, ws, dataset}, true})
    {:reply, :ok, %{state | topics: topics}}
  end

  def handle_call(:clear, _from, state) do
    Tables.drop_all(state.tables)
    Tables.reconcile(state.tables)
    {:reply, :ok, prune_scopes(state)}
  end

  def handle_call(:prune, _from, state), do: {:reply, :ok, prune(state)}
  def handle_call(:sync, _from, state), do: {:reply, :ok, state}

  def handle_call(:stats, _from, %{tables: tables} = state) do
    stats = %{
      entries: :ets.info(tables.entries, :size),
      watched: length(:ets.match(tables.meta, {{:watched, :_, :_}, :_})),
      generations: length(:ets.match(tables.meta, {{:gen, :_}, :_})),
      topics: MapSet.size(state.topics)
    }

    {:reply, stats, state}
  end

  @impl true
  def handle_info(:prune, state) do
    schedule_prune()
    {:noreply, prune(state)}
  end

  def handle_info({:document_changed, _msg} = msg, state) do
    Tables.invalidate(state.tables, msg)
    {:noreply, state}
  end

  # A schema write, or anything else on these topics: a miss, never a wrong answer.
  def handle_info(_msg, state) do
    Tables.drop_all(state.tables)
    {:noreply, state}
  end

  defp prune(state) do
    Tables.drop_expired(state.tables, System.monotonic_time(:millisecond))
    Tables.reconcile(state.tables)
    prune_scopes(state)
  end

  # A scope with no entry loses its subscription and its counter. Its
  # generation moves first, so a read that began under the old subscription
  # stores nothing; the next read subscribes again. Stores run in this process
  # too, so none lands between the empty check and the unsubscribe.
  defp prune_scopes(%{tables: tables} = state) do
    for [ws, dataset] <- :ets.match(tables.meta, {{:watched, :"$1", :"$2"}, :_}),
        Tables.lookup(tables, {:live, ws, dataset}, 0) <= 0 do
      :ets.delete(tables.meta, {:watched, ws, dataset})
      Tables.bump(tables, {:gen, ws})
      :ets.delete(tables.meta, {:live, ws, dataset})
    end

    watched = :ets.match(tables.meta, {{:watched, :"$1", :"$2"}, :_})
    watched_ws = MapSet.new(watched, fn [ws, _] -> ws end)

    for [ws] <- :ets.match(tables.meta, {{:gen, :"$1"}, :_}),
        not MapSet.member?(watched_ws, ws),
        do: :ets.delete(tables.meta, {:gen, ws})

    needed = MapSet.new(Enum.flat_map(watched, fn [ws, dataset] -> topics(ws, dataset) end))

    for topic <- MapSet.difference(state.topics, needed),
        do: Phoenix.PubSub.unsubscribe(Barkpark.PubSub, topic)

    %{state | topics: MapSet.intersection(state.topics, needed)}
  end

  defp topics(ws, dataset) do
    [
      Broadcast.workspace_list_topic(dataset, ws),
      Broadcast.global_list_topic(dataset) | SchemaChanges.topics(ws)
    ]
  end

  defp schedule_prune, do: Process.send_after(self(), :prune, config(:prune_ms, 60_000))
end
