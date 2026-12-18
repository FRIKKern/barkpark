defmodule Barkpark.Groq.ResultCache do
  @moduledoc """
  Keeps GROQ results between document writes, keyed by what was asked and
  invalidated by the sync tags the result carries (gh-23088).

  ## Key

  A SHA-256 of everything that can change the answer: dataset, perspective,
  the whole `scope_opts` (workspace, project, caller context with its grants,
  preview ids), identity, project, `resultSourceMap` mode, the query text and
  its params. Two callers share an entry only when all of these are equal, so
  an entry never crosses a tenant, a perspective, an auth scope or a param set.

  ## Invalidation

  A stored result remembers its readable sync tags as dependencies:
  `_all`, `type:<type>` and `doc:<published id>`. This process listens on the
  document-list topics of every workspace and dataset it has served
  (`Barkpark.Content.Broadcast`), the topics every create, patch, publish,
  unpublish, discard and delete announces on after commit. A
  `{:document_changed, msg}` drops the entries of that workspace that depend
  on the dataset's `_all`, on the document's type or on the document; a
  shared-layer document (no workspace) drops them in every workspace. A
  schema write (`Barkpark.Content.SchemaChanges`) or any other message on
  those topics drops everything.

  ## A write during a read

  The reader subscribes before it reads and takes the workspace's generation;
  every announcement moves it. Entries are written by this process only, which
  stores one only while its generation is unchanged, so a result read before
  a commit cannot be stored after the commit's announcement.

  ## What is never cached

    * A read with no workspace id in `scope_opts` (internal callers, flat
      routes).
    * A query that names `now()`, or that ran with a fixed `:now`.
    * A result that read media files or view counts (asset documents,
      `_views7d`): those change without a document announcement.
    * A result over `:max_entry_bytes`.

  ## Bounds

  `config :barkpark, Barkpark.Groq.ResultCache, ...`:

    * `:max_entries` — 2_000; the oldest entry goes first.
    * `:max_bytes` — 67_108_864, the stored results together.
    * `:max_entry_bytes` — 1_048_576, one stored result.
    * `:ttl_ms` — 60_000, for a write that announces nothing (raw SQL, a seed).

  `config :barkpark, :groq_result_cache, false` turns it off; `config/test.exs`
  does, because fixtures write without announcements and an entry must not
  outlive its sandbox.

  Every lookup emits `[:barkpark, :groq, :result_cache]` with `%{count: 1}`
  and `%{result: :hit | :miss | :bypass}`.
  """

  use GenServer

  alias Barkpark.Content.{Broadcast, DraftId, SchemaChanges}

  @entries :barkpark_groq_result_cache
  @index :barkpark_groq_result_cache_deps
  @order :barkpark_groq_result_cache_order
  @meta :barkpark_groq_result_cache_meta

  @now_call ~r/\bnow\s*\(/

  @type dep :: :all | {:type, String.t()} | {:doc, String.t()}

  # ── Reader side ──────────────────────────────────────────────────────────

  @doc "Whether the cache is on (`config :barkpark, :groq_result_cache`, default true)."
  @spec enabled?() :: boolean()
  def enabled?, do: Application.get_env(:barkpark, :groq_result_cache, true) == true

  @doc """
  The cache key for a query, or nil when it must not be cached. `opts` are
  `Barkpark.Groq.query/3`'s.
  """
  @spec key(String.t(), map(), keyword()) :: {binary(), String.t(), String.t()} | nil
  def key(query, params, opts) do
    scope_opts = Keyword.get(opts, :scope_opts, [])
    workspace_id = Keyword.get(scope_opts, :workspace_id)
    dataset = Keyword.get(opts, :dataset)

    if enabled?() and running?() and is_binary(workspace_id) and is_binary(dataset) and
         Keyword.get(opts, :now) == nil and not Regex.match?(@now_call, query) do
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

  @doc "The stored result for `key`, or `:miss`."
  @spec get({binary(), String.t(), String.t()}) :: {:ok, map()} | :miss
  def get({hash, _ws, _dataset}) do
    now = System.monotonic_time(:millisecond)

    case safe(fn -> :ets.lookup(@entries, hash) end) do
      [{^hash, _ws, _deps, _seq, expires_at, _bytes, out}] when expires_at > now -> {:ok, out}
      _ -> :miss
    end
  end

  @doc """
  Called before the read: subscribes to the workspace's and dataset's topics
  and returns the generation the read starts from, or nil when the cache is
  not reachable (then nothing is stored).
  """
  @spec begin({binary(), String.t(), String.t()}) :: term() | nil
  def begin({_hash, ws, dataset}) do
    if watch(ws, dataset), do: generation(ws)
  end

  @doc """
  Stores `out` (`result_json` as a binary) under `key` with its readable sync
  tags as dependencies, unless a write was announced since `generation`.
  """
  @spec put({binary(), String.t(), String.t()}, term(), map(), [String.t()]) :: :ok
  def put(_key, nil, _out, _tags), do: :ok

  def put({hash, ws, dataset}, generation, %{result_json: json} = out, tags) do
    json = IO.iodata_to_binary(json)
    bytes = byte_size(json) + :erlang.external_size(Map.delete(out, :result_json))

    if bytes <= config(:max_entry_bytes, 1_048_576) do
      deps = deps(dataset, tags)

      GenServer.cast(
        __MODULE__,
        {:put, hash, ws, generation, deps, bytes, %{out | result_json: json}}
      )
    end

    :ok
  end

  @doc "Emits the lookup telemetry."
  @spec emit(:hit | :miss | :bypass) :: :ok
  def emit(result),
    do: :telemetry.execute([:barkpark, :groq, :result_cache], %{count: 1}, %{result: result})

  @doc "Drops every entry."
  @spec clear() :: :ok
  def clear, do: call(:clear)

  @doc "Waits until every message sent to the cache so far is handled."
  @spec sync() :: :ok
  def sync, do: call(:sync)

  @doc "How many results are stored."
  @spec size() :: non_neg_integer()
  def size, do: safe(fn -> :ets.info(@order, :size) end) || 0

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

  defp running?, do: :ets.whereis(@entries) != :undefined

  defp watch(ws, dataset) do
    case safe(fn -> :ets.member(@meta, {:watched, ws, dataset}) end) do
      true -> true
      _ -> call({:watch, ws, dataset}) == :ok
    end
  end

  defp generation(ws) do
    {lookup_gen({:gen, ws}), lookup_gen(:gen_all)}
  end

  defp lookup_gen(key) do
    case safe(fn -> :ets.lookup(@meta, key) end) do
      [{_, n}] -> n
      _ -> 0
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
    :ets.new(@entries, [:named_table, :protected, :set, read_concurrency: true])
    :ets.new(@index, [:named_table, :protected, :bag])
    :ets.new(@order, [:named_table, :protected, :ordered_set])
    :ets.new(@meta, [:named_table, :protected, :set, read_concurrency: true])
    {:ok, %{topics: MapSet.new(), seq: 0, bytes: 0}}
  end

  @impl true
  def handle_call({:watch, ws, dataset}, _from, state) do
    topics =
      [
        Broadcast.workspace_list_topic(dataset, ws),
        Broadcast.global_list_topic(dataset) | SchemaChanges.topics(ws)
      ]
      |> Enum.reduce(state.topics, fn topic, acc ->
        if MapSet.member?(acc, topic) do
          acc
        else
          :ok = Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)
          MapSet.put(acc, topic)
        end
      end)

    :ets.insert(@meta, {{:watched, ws, dataset}, true})
    {:reply, :ok, %{state | topics: topics}}
  end

  def handle_call(:clear, _from, state), do: {:reply, :ok, drop_all(state)}
  def handle_call(:sync, _from, state), do: {:reply, :ok, state}

  @impl true
  def handle_cast({:put, hash, ws, generation, deps, bytes, out}, state) do
    if generation(ws) == generation do
      state = state |> delete(hash) |> insert(hash, ws, deps, bytes, out)
      {:noreply, shrink(state)}
    else
      {:noreply, state}
    end
  end

  @impl true
  def handle_info({:document_changed, %{type: type, doc_id: doc_id} = msg}, state)
      when is_binary(doc_id) do
    ws = Map.get(msg, :workspace_id)
    ws = if is_binary(ws), do: ws, else: :_
    bump(if ws == :_, do: :gen_all, else: {:gen, ws})

    deps =
      [:all, {:doc, DraftId.published_id(doc_id)}] ++
        if(is_binary(type), do: [{:type, type}], else: [])

    hashes =
      for dep <- deps,
          [hash] <- :ets.match(@index, {dep, ws, :"$1"}),
          uniq: true,
          do: hash

    {:noreply, Enum.reduce(hashes, state, &delete(&2, &1))}
  end

  # A schema write, or anything else on these topics: a miss, never a wrong answer.
  def handle_info(_msg, state), do: {:noreply, drop_all(state)}

  defp insert(state, hash, ws, deps, bytes, out) do
    seq = state.seq + 1
    expires_at = System.monotonic_time(:millisecond) + config(:ttl_ms, 60_000)
    :ets.insert(@entries, {hash, ws, deps, seq, expires_at, bytes, out})
    :ets.insert(@order, {seq, hash})
    Enum.each(deps, &:ets.insert(@index, {&1, ws, hash}))
    %{state | seq: seq, bytes: state.bytes + bytes}
  end

  defp delete(state, hash) do
    case :ets.lookup(@entries, hash) do
      [{^hash, ws, deps, seq, _expires_at, bytes, _out}] ->
        :ets.delete(@entries, hash)
        :ets.delete(@order, seq)
        Enum.each(deps, &:ets.delete_object(@index, {&1, ws, hash}))
        %{state | bytes: state.bytes - bytes}

      [] ->
        state
    end
  end

  # Oldest first, until both bounds hold.
  defp shrink(state) do
    over? =
      :ets.info(@order, :size) > config(:max_entries, 2_000) or
        state.bytes > config(:max_bytes, 67_108_864)

    case over? && :ets.first(@order) do
      seq when is_integer(seq) ->
        [{^seq, hash}] = :ets.lookup(@order, seq)
        state |> delete(hash) |> shrink()

      _ ->
        state
    end
  end

  defp drop_all(state) do
    :ets.delete_all_objects(@entries)
    :ets.delete_all_objects(@index)
    :ets.delete_all_objects(@order)
    bump(:gen_all)
    %{state | bytes: 0}
  end

  defp bump(key), do: :ets.update_counter(@meta, key, 1, {key, 0})
end
