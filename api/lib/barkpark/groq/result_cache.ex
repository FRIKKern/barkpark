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

  The reader takes a generation before it reads: this process's incarnation,
  its workspace's counter and the all-workspaces counter. Every invalidation
  moves a counter first and drops entries second. The reader stores its
  result only while the generation is unchanged, and checks it again after
  storing (dropping its own entry if it moved), so a result read before a
  commit is never left behind after the commit's invalidation. A restarted
  cache has a new incarnation, so a read begun before the restart stores
  nothing.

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

  Readers write their own entries (no message to this process), so nothing
  queues behind a slow cache.

  `config :barkpark, :groq_result_cache, false` turns it off; `config/test.exs`
  does, because fixtures write without announcements and an entry must not
  outlive its sandbox.

  Every lookup emits `[:barkpark, :groq, :result_cache]` with `%{count: 1}`
  and `%{result: :hit | :miss | :bypass}`.
  """

  use GenServer

  alias Barkpark.Content.{Broadcast, DraftId, SchemaChanges}

  # {hash, ws, dataset, deps, seq, expires_at, bytes, out}
  @entries :barkpark_groq_result_cache
  # {dep, ws, hash, seq}
  @index :barkpark_groq_result_cache_deps
  # {seq, hash}
  @order :barkpark_groq_result_cache_order
  # incarnation, generations, counters and watched scopes
  @meta :barkpark_groq_result_cache_meta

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

    if enabled?() and running?() and is_binary(workspace_id) and is_binary(dataset) and
         not grant_scoped?(scope_opts) and Keyword.get(opts, :now) == nil and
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

    case safe(fn -> :ets.lookup(@entries, hash) end) do
      [{^hash, _ws, _ds, _deps, _seq, expires_at, _bytes, out}] when expires_at > now ->
        {:ok, out}

      _ ->
        :miss
    end
  end

  @doc """
  Called before the read: subscribes to the workspace's and dataset's topics
  and returns the generation the read starts from, or nil when the cache is
  not reachable (then nothing is stored).
  """
  @spec begin(key()) :: term() | nil
  def begin({_hash, ws, dataset}) do
    if watch(ws, dataset), do: generation(ws)
  end

  @doc """
  Stores `out` (`result_json` as a binary) under `key` with its readable sync
  tags as dependencies, unless an invalidation came since `generation`.
  """
  @spec put(key(), term(), map(), [String.t()]) :: :ok
  def put(_key, nil, _out, _tags), do: :ok

  def put({hash, ws, dataset}, generation, %{result_json: json} = out, tags) do
    json = IO.iodata_to_binary(json)
    bytes = byte_size(json) + :erlang.external_size(Map.delete(out, :result_json))

    if bytes <= config(:max_entry_bytes, 1_048_576) do
      entry = {hash, ws, dataset, deps(dataset, tags), bytes, %{out | result_json: json}}
      safe(fn -> store(entry, generation) end)
    end

    :ok
  end

  @doc """
  Drops the entries a broadcast message makes stale, in the calling process.
  `Barkpark.Content.Broadcast` calls it before every broadcast, so the entries
  are gone before the write returns. Other messages are ignored.
  """
  @spec invalidate(term()) :: :ok
  def invalidate({:document_changed, %{doc_id: doc_id} = msg}) when is_binary(doc_id) do
    if running?() do
      safe(fn ->
        ws = Map.get(msg, :workspace_id)

        if is_binary(ws) do
          if :ets.member(@meta, {:gen, ws}), do: bump({:gen, ws})
        else
          bump(:gen_all)
        end

        drop_deps(document_deps(msg), if(is_binary(ws), do: ws, else: :_))
      end)
    end

    :ok
  end

  def invalidate(:schema_catalog_changed) do
    if running?(), do: safe(&drop_all/0)
    :ok
  end

  def invalidate(_msg), do: :ok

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
  def size, do: safe(fn -> :ets.info(@order, :size) end) || 0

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

  defp document_deps(%{doc_id: doc_id} = msg) do
    type = Map.get(msg, :type)
    base = [:all, {:doc, DraftId.published_id(doc_id)}]
    if is_binary(type), do: [{:type, type} | base], else: base
  end

  # Check, write, check again: an invalidation that moved the generation
  # before the second check either saw no entry (first check fails) or finds
  # it by its dependencies, or the second check drops it.
  defp store({hash, ws, dataset, deps, bytes, out}, generation) do
    if :ets.member(@meta, {:watched, ws, dataset}) and generation(ws) == generation do
      seq = :ets.update_counter(@meta, :seq, 1, {:seq, 0})
      expires_at = System.monotonic_time(:millisecond) + config(:ttl_ms, 60_000)

      if :ets.insert_new(@entries, {hash, ws, dataset, deps, seq, expires_at, bytes, out}) do
        :ets.insert(@order, {seq, hash})
        Enum.each(deps, &:ets.insert(@index, {&1, ws, hash, seq}))
        :ets.update_counter(@meta, :bytes, bytes, {:bytes, 0})
        :ets.update_counter(@meta, {:live, ws, dataset}, 1, {{:live, ws, dataset}, 0})

        if generation(ws) == generation and own?(hash, seq),
          do: shrink(),
          else: drop_own(hash, ws, deps, seq)
      end
    end
  end

  defp own?(hash, seq), do: match?([{_, _, _, _, ^seq, _, _, _}], :ets.lookup(@entries, hash))

  defp drop_own(hash, ws, deps, seq) do
    if own?(hash, seq), do: remove(hash)
    # Rows the winner of a race left behind are ours to clear, by seq.
    :ets.delete(@order, seq)
    Enum.each(deps, &:ets.delete_object(@index, {&1, ws, hash, seq}))
  end

  # `:ets.take/2` gives the entry to one process only, so counters stay right.
  defp remove(hash) do
    case :ets.take(@entries, hash) do
      [{^hash, ws, dataset, deps, seq, _expires_at, bytes, _out}] ->
        :ets.delete(@order, seq)
        Enum.each(deps, &:ets.delete_object(@index, {&1, ws, hash, seq}))
        :ets.update_counter(@meta, :bytes, -bytes, {:bytes, 0})
        :ets.update_counter(@meta, {:live, ws, dataset}, -1, {{:live, ws, dataset}, 0})

      [] ->
        :ok
    end
  end

  defp drop_deps(deps, ws) do
    for dep <- deps, [hash] <- :ets.match(@index, {dep, ws, :"$1", :_}), uniq: true do
      remove(hash)
    end
  end

  # Oldest first, until both bounds hold.
  defp shrink do
    over? =
      :ets.info(@order, :size) > config(:max_entries, 2_000) or
        lookup(:bytes, 0) > config(:max_bytes, 67_108_864)

    with true <- over?,
         seq when is_integer(seq) <- :ets.first(@order),
         [{^seq, hash}] <- :ets.take(@order, seq) do
      remove(hash)
      shrink()
    else
      _ -> :ok
    end
  end

  defp drop_all do
    bump(:gen_all)
    for [hash] <- :ets.match(@entries, {:"$1", :_, :_, :_, :_, :_, :_, :_}), do: remove(hash)
    :ok
  end

  # Every value is new for the life of the node, so a counter dropped by
  # pruning and made again can never repeat a value a reader holds.
  defp bump(key), do: :ets.insert(@meta, {key, :erlang.unique_integer([:monotonic])})

  defp running?, do: :ets.whereis(@entries) != :undefined

  defp watch(ws, dataset) do
    case safe(fn -> :ets.member(@meta, {:watched, ws, dataset}) end) do
      true -> true
      _ -> call({:watch, ws, dataset}) == :ok
    end
  end

  defp generation(ws) do
    case {lookup(:incarnation, nil), lookup({:gen, ws}, nil)} do
      {nil, _} -> nil
      {_, nil} -> nil
      {incarnation, gen} -> {incarnation, gen, lookup(:gen_all, 0)}
    end
  end

  defp lookup(key, default) do
    case safe(fn -> :ets.lookup(@meta, key) end) do
      [{_, value}] -> value
      _ -> default
    end
  end

  defp call(msg) do
    GenServer.call(__MODULE__, msg)
  catch
    :exit, _ -> :error
  end

  defp safe(fun) do
    fun.()
  rescue
    ArgumentError -> nil
  end

  defp config(key, default) do
    :barkpark
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(key, default)
  end

  # ── GenServer ────────────────────────────────────────────────────────────

  @impl true
  def init(_opts) do
    :ets.new(@entries, [:named_table, :public, :set, read_concurrency: true])
    :ets.new(@index, [:named_table, :public, :bag, write_concurrency: true])
    :ets.new(@order, [:named_table, :public, :ordered_set])
    :ets.new(@meta, [:named_table, :public, :set, read_concurrency: true])
    :ets.insert(@meta, {:incarnation, make_ref()})
    bump(:gen_all)
    schedule_prune()
    {:ok, %{topics: MapSet.new()}}
  end

  @impl true
  def handle_call({:watch, ws, dataset}, _from, state) do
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
    bump({:gen, ws})
    :ets.insert(@meta, {{:watched, ws, dataset}, true})
    {:reply, :ok, %{state | topics: topics}}
  end

  def handle_call(:clear, _from, state) do
    drop_all()
    {:reply, :ok, prune_scopes(state)}
  end

  def handle_call(:prune, _from, state), do: {:reply, :ok, prune(state)}
  def handle_call(:sync, _from, state), do: {:reply, :ok, state}

  def handle_call(:stats, _from, state) do
    stats = %{
      entries: :ets.info(@order, :size),
      watched: length(:ets.match(@meta, {{:watched, :_, :_}, :_})),
      generations: length(:ets.match(@meta, {{:gen, :_}, :_})),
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
    invalidate(msg)
    {:noreply, state}
  end

  # A schema write, or anything else on these topics: a miss, never a wrong answer.
  def handle_info(_msg, state) do
    drop_all()
    {:noreply, state}
  end

  defp prune(state) do
    now = System.monotonic_time(:millisecond)

    for [hash, expires_at] <- :ets.match(@entries, {:"$1", :_, :_, :_, :_, :"$2", :_, :_}),
        expires_at <= now,
        do: remove(hash)

    prune_scopes(state)
  end

  # A scope with no entry loses its subscription and its counter. Its
  # generation moves first, so a read that began under the old subscription
  # stores nothing; the next read subscribes again.
  defp prune_scopes(state) do
    for [ws, dataset] <- :ets.match(@meta, {{:watched, :"$1", :"$2"}, :_}),
        lookup({:live, ws, dataset}, 0) <= 0 do
      :ets.delete(@meta, {:watched, ws, dataset})
      bump({:gen, ws})
      :ets.delete(@meta, {:live, ws, dataset})
    end

    watched = :ets.match(@meta, {{:watched, :"$1", :"$2"}, :_})
    watched_ws = MapSet.new(watched, fn [ws, _] -> ws end)

    for [ws] <- :ets.match(@meta, {{:gen, :"$1"}, :_}),
        not MapSet.member?(watched_ws, ws),
        do: :ets.delete(@meta, {:gen, ws})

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
