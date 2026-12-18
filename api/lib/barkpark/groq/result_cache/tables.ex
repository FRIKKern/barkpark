defmodule Barkpark.Groq.ResultCache.Tables do
  @moduledoc """
  The ETS side of `Barkpark.Groq.ResultCache` (gh-23088): one incarnation's
  tables and every operation on them.

  The tables are unnamed and owned by the cache process. Each start makes new
  ones and publishes them in `:persistent_term`; when the process dies its
  tables die with it. A caller still holding the old handle gets
  `ArgumentError` on every operation (the callers treat that as a no-op), so
  nothing begun before a restart can touch or miscount the new tables.

  Only the cache process stores, shrinks and prunes. Readers read here
  directly; writers drop entries here directly (`invalidate/2`), in their own
  process, before their write returns.

  A writer only takes the entry row; the cache process does the rest
  (`release/3`): the order row is the entry's receipt, holding everything its
  index rows and counters need. A writer killed right after its take leaves
  that receipt behind, and the next prune or shrink (`reconcile/1`) finds it
  and releases it, so no index row, byte or scope count outlives its entry.
  """

  alias Barkpark.Content.DraftId

  @term {Barkpark.Groq.ResultCache, :tables}

  # entries: {hash, ws, dataset, deps, seq, expires_at, bytes, out, generation, ready}
  # index:   {dep, ws, hash, seq}
  # order:   {seq, hash, ws, dataset, deps, bytes}, the receipt release/3 settles
  # meta:    generations, counters, watched scopes
  @enforce_keys [:entries, :index, :order, :meta, :incarnation]
  defstruct @enforce_keys

  @type t :: %__MODULE__{}

  @doc "Makes this incarnation's tables and publishes them. Call from the owner."
  @spec new() :: t()
  def new do
    tables = %__MODULE__{
      entries: :ets.new(:groq_result_cache, [:public, :set, read_concurrency: true]),
      index: :ets.new(:groq_result_cache_deps, [:public, :bag, write_concurrency: true]),
      order: :ets.new(:groq_result_cache_order, [:public, :ordered_set]),
      meta: :ets.new(:groq_result_cache_meta, [:public, :set, read_concurrency: true]),
      incarnation: make_ref()
    }

    bump(tables, :gen_all)
    :persistent_term.put(@term, tables)
    tables
  end

  @doc "The live incarnation's tables, or nil when the cache is not running."
  @spec current() :: t() | nil
  def current do
    case :persistent_term.get(@term, nil) do
      %__MODULE__{entries: entries} = tables ->
        if :ets.info(entries, :owner) != :undefined, do: tables

      _ ->
        nil
    end
  end

  @doc "A published entry's result. A pending entry is never served."
  @spec fetch(t(), binary(), integer()) :: {:ok, map()} | :miss
  def fetch(tables, hash, now) do
    case :ets.lookup(tables.entries, hash) do
      [{^hash, _ws, _ds, _deps, _seq, expires_at, _bytes, out, _gen, true}]
      when expires_at > now ->
        {:ok, out}

      _ ->
        :miss
    end
  end

  @doc """
  Stores an entry read under `generation`. Runs in the cache process only.

  Index, counters and a PENDING entry first; then the generation is checked
  and only then is the entry published. A writer that moved the generation
  before the check makes the check fail; a writer that moved it after finds
  the entry by its tags. Either way a stale entry is never served.
  `pending` (a test seam, or nil) runs while the entry is pending.
  """
  @spec store(t(), tuple(), term(), non_neg_integer(), (binary() -> any()) | nil) ::
          :stored | :dropped | nil
  def store(tables, {hash, ws, dataset, deps, bytes, out}, generation, ttl_ms, pending) do
    if :ets.member(tables.meta, {:watched, ws, dataset}) and generation(tables, ws) == generation do
      remove(tables, hash)
      seq = :ets.update_counter(tables.meta, :seq, 1, {:seq, 0})
      expires_at = System.monotonic_time(:millisecond) + ttl_ms

      Enum.each(deps, &:ets.insert(tables.index, {&1, ws, hash, seq}))
      :ets.insert(tables.order, {seq, hash, ws, dataset, deps, bytes})
      :ets.update_counter(tables.meta, :bytes, bytes, {:bytes, 0})
      count(tables, ws, dataset, 1)

      :ets.insert(
        tables.entries,
        {hash, ws, dataset, deps, seq, expires_at, bytes, out, generation, false}
      )

      if pending, do: pending.(hash)

      if generation(tables, ws) == generation and
           :ets.update_element(tables.entries, hash, {10, true}) do
        :stored
      else
        remove(tables, hash)
        :dropped
      end
    end
  end

  @doc """
  Drops the entries a broadcast message makes stale. Moves the generation
  first, then drops by tag.
  """
  @spec invalidate(t(), term()) :: :ok
  def invalidate(tables, {:document_changed, %{doc_id: doc_id} = msg}) when is_binary(doc_id) do
    ws = Map.get(msg, :workspace_id)

    if is_binary(ws) do
      if :ets.member(tables.meta, {:gen, ws}), do: bump(tables, {:gen, ws})
    else
      bump(tables, :gen_all)
    end

    type = Map.get(msg, :type)
    deps = [:all, {:doc, DraftId.published_id(doc_id)}]
    deps = if is_binary(type), do: [{:type, type} | deps], else: deps
    scope = if is_binary(ws), do: ws, else: :_

    hashes =
      for dep <- deps,
          [hash] <- :ets.match(tables.index, {dep, scope, :"$1", :_}),
          uniq: true,
          do: hash

    Enum.each(hashes, &remove(tables, &1))
  end

  def invalidate(tables, :schema_catalog_changed), do: drop_all(tables)
  def invalidate(_tables, _msg), do: :ok

  @doc "Drops everything stored."
  @spec drop_all(t()) :: :ok
  def drop_all(tables) do
    bump(tables, :gen_all)

    for [hash] <- :ets.match(tables.entries, {:"$1", :_, :_, :_, :_, :_, :_, :_, :_, :_}),
        do: remove(tables, hash)

    :ok
  end

  @doc "Drops the entries whose time is up."
  @spec drop_expired(t(), integer()) :: :ok
  def drop_expired(tables, now) do
    for [hash, expires_at] <-
          :ets.match(tables.entries, {:"$1", :_, :_, :_, :_, :"$2", :_, :_, :_, :_}),
        expires_at <= now,
        do: remove(tables, hash)

    :ok
  end

  @doc """
  Oldest first, until both bounds hold. Cache process only. Settles orphaned
  receipts first, so a killed writer's bytes never evict a live entry.
  """
  @spec shrink(t(), pos_integer(), pos_integer()) :: :ok
  def shrink(tables, max_entries, max_bytes) do
    if over?(tables, max_entries, max_bytes), do: reconcile(tables)
    evict(tables, max_entries, max_bytes)
  end

  defp evict(tables, max_entries, max_bytes) do
    with true <- over?(tables, max_entries, max_bytes),
         seq when is_integer(seq) <- :ets.first(tables.order),
         [{^seq, hash, _, _, _, _}] <- :ets.lookup(tables.order, seq) do
      remove(tables, hash)
      release(tables, seq, hash)
      evict(tables, max_entries, max_bytes)
    else
      _ -> :ok
    end
  end

  defp over?(tables, max_entries, max_bytes),
    do: :ets.info(tables.order, :size) > max_entries or lookup(tables, :bytes, 0) > max_bytes

  @doc """
  Drops one entry. The take is instant and gives the row to one process only;
  its index rows and counters are settled by the cache process (`release/3`):
  at once when this is the cache process, by a message otherwise.
  """
  @spec remove(t(), binary()) :: :ok
  def remove(tables, hash) do
    case :ets.take(tables.entries, hash) do
      [{^hash, _ws, _dataset, _deps, seq, _expires_at, _bytes, _out, _gen, _ready}] ->
        case :ets.info(tables.entries, :owner) do
          owner when owner == self() -> release(tables, seq, hash)
          owner when is_pid(owner) -> GenServer.cast(owner, {:release, seq, hash})
          _ -> :ok
        end

        :ok

      [] ->
        :ok
    end
  end

  @doc """
  Settles the receipt `{seq, hash}` once its entry is gone: index rows, bytes
  and the scope count. Cache process only. A receipt whose entry is still
  there, or one already settled, is left alone, so a late or repeated message
  does nothing.
  """
  @spec release(t(), integer(), binary()) :: :ok
  def release(tables, seq, hash) do
    with [{^seq, ^hash, ws, dataset, deps, bytes}] <- :ets.lookup(tables.order, seq),
         false <- live?(tables, hash, seq) do
      :ets.delete(tables.order, seq)
      Enum.each(deps, &:ets.delete_object(tables.index, {&1, ws, hash, seq}))
      :ets.update_counter(tables.meta, :bytes, -bytes, {:bytes, 0})
      count(tables, ws, dataset, -1)
    end

    :ok
  end

  @doc "Settles every receipt whose entry is gone. Cache process only."
  @spec reconcile(t()) :: :ok
  def reconcile(tables) do
    for [seq, hash] <- :ets.match(tables.order, {:"$1", :"$2", :_, :_, :_, :_}),
        not live?(tables, hash, seq),
        do: release(tables, seq, hash)

    :ok
  end

  # Writers only take entries, so an entry gone here stays gone.
  defp live?(tables, hash, seq) do
    match?([{^hash, _, _, _, ^seq, _, _, _, _, _}], :ets.lookup(tables.entries, hash))
  end

  @doc "The generation a read starts from, or nil when its workspace is not watched."
  @spec generation(t(), String.t()) :: term() | nil
  def generation(tables, ws) do
    case lookup(tables, {:gen, ws}, nil) do
      nil -> nil
      gen -> {tables.incarnation, gen, lookup(tables, :gen_all, 0)}
    end
  end

  @doc """
  Moves a counter. Every value is new for the life of the node, so a counter
  dropped by pruning and made again can never repeat a value a reader holds.
  """
  @spec bump(t(), term()) :: true
  def bump(tables, key),
    do: :ets.insert(tables.meta, {key, :erlang.unique_integer([:monotonic])})

  @doc false
  def lookup(tables, key, default) do
    case :ets.lookup(tables.meta, key) do
      [{_, value}] -> value
      _ -> default
    end
  end

  defp count(tables, ws, dataset, by),
    do: :ets.update_counter(tables.meta, {:live, ws, dataset}, by, {{:live, ws, dataset}, 0})
end
