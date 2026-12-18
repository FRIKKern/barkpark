defmodule Barkpark.Media.RenderSlots do
  @moduledoc """
  How many first-request image renders run at once on this node.

  A transform or preset that is not cached yet decodes the original through
  libvips (`Barkpark.Media.Renditions`). Each render takes CPU and can take
  hundreds of MB for a large original, and nothing capped how many ran
  together: a page of new crop URLs, or a crawler walking `w=` values, could
  start one render per request.

  `run/1` takes a slot, runs the render in the calling process and gives the
  slot back in an `after`. When every slot is held the caller waits in a
  first-in, first-out queue for up to `:wait_ms`; past that it gets
  `{:error, :render_busy}`, which the media routes answer as 503 with a
  `Retry-After` of `retry_after_s/0` seconds. This GenServer monitors every
  holder and every waiter, so a caller that crashes or is killed frees its slot
  (or its place in the queue) on the `:DOWN`, without running its `after`.

  A cached rendition never comes here: `Renditions` checks the cache first.

  Configuration (`config :barkpark, Barkpark.Media.RenderSlots, ...`; where
  that names no value, the environment variable in brackets, read at call
  time):

    * `:max_concurrent` (`BARKPARK_MEDIA_RENDER_CONCURRENCY`) — renders at
      once. Default: the number of schedulers. A value of 0 or less turns the
      cap off.
    * `:wait_ms` (`BARKPARK_MEDIA_RENDER_WAIT_MS`) — how long a caller waits
      for a slot. Default 5000. 0 answers busy at once.
    * `:retry_after_s` — the `Retry-After` the 503 carries. Default 5.

  When this process is not running, `run/1` renders without a slot.
  """

  use GenServer
  require Logger

  @default_wait_ms 5_000
  @default_retry_after_s 5

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Run `fun` holding a render slot. Returns `fun`'s result, or
  `{:error, :render_busy}` when no slot freed within `:wait_ms`.
  """
  @spec run((-> result)) :: result | {:error, :render_busy} when result: term()
  def run(fun) when is_function(fun, 0) do
    case acquire() do
      {:ok, slot} ->
        try do
          fun.()
        after
          release(slot)
        end

      {:error, :busy} ->
        {:error, :render_busy}
    end
  end

  @doc """
  Take a slot for the calling process: `{:ok, slot}` or `{:error, :busy}`.
  Give it back with `release/1`; `run/1` does both.
  """
  @spec acquire() :: {:ok, reference() | :unlimited} | {:error, :busy}
  def acquire do
    case limit() do
      n when n > 0 -> GenServer.call(__MODULE__, {:acquire, self(), wait_ms()}, :infinity)
      _ -> {:ok, :unlimited}
    end
  catch
    :exit, reason ->
      Logger.warning("media render slots unavailable (#{inspect(reason)}); rendering unguarded")
      {:ok, :unlimited}
  end

  @doc "Give a slot back. Idempotent."
  @spec release(reference() | :unlimited) :: :ok
  def release(:unlimited), do: :ok

  def release(slot) when is_reference(slot) do
    GenServer.call(__MODULE__, {:release, slot})
  catch
    :exit, _reason -> :ok
  end

  @doc "`%{held: n, waiting: n}` now."
  @spec stats() :: %{held: non_neg_integer(), waiting: non_neg_integer()}
  def stats, do: GenServer.call(__MODULE__, :stats)

  @doc "The slot limit in effect (see the moduledoc)."
  @spec limit() :: integer()
  def limit do
    case setting(:max_concurrent, System.get_env("BARKPARK_MEDIA_RENDER_CONCURRENCY")) do
      n when is_integer(n) -> n
      _ -> System.schedulers_online()
    end
  end

  @doc "The `Retry-After` seconds a busy answer carries."
  @spec retry_after_s() :: pos_integer()
  def retry_after_s do
    case config()[:retry_after_s] do
      n when is_integer(n) and n > 0 -> n
      _ -> @default_retry_after_s
    end
  end

  defp wait_ms do
    case setting(:wait_ms, System.get_env("BARKPARK_MEDIA_RENDER_WAIT_MS")) do
      n when is_integer(n) and n >= 0 -> n
      _ -> @default_wait_ms
    end
  end

  defp config, do: Application.get_env(:barkpark, __MODULE__, [])

  # App config first; else the environment variable's integer value (read at
  # the call site, so the env census sees the literal name); else nil.
  defp setting(key, raw) do
    with nil <- config()[key],
         raw when is_binary(raw) <- raw,
         {n, ""} <- Integer.parse(String.trim(raw)) do
      n
    else
      n when is_integer(n) -> n
      _ -> nil
    end
  end

  # ── server ───────────────────────────────────────────────────────────────
  #
  # `holders` maps each slot (the holder's monitor ref) to its pid. `waiters`
  # is a FIFO of `{monitor_ref, from, timer, deadline}`, the deadline in
  # monotonic ms. A waiter that gets a slot keeps its monitor ref as the slot,
  # so it is monitored without a gap.

  @impl true
  def init(_opts), do: {:ok, %{holders: %{}, waiters: :queue.new()}}

  @impl true
  def handle_call({:acquire, pid, wait}, from, state) do
    cond do
      :queue.is_empty(state.waiters) and map_size(state.holders) < limit() ->
        ref = Process.monitor(pid)
        {:reply, {:ok, ref}, put_in(state.holders[ref], pid)}

      wait <= 0 ->
        {:reply, {:error, :busy}, state}

      true ->
        ref = Process.monitor(pid)
        timer = Process.send_after(self(), {:expire, ref}, wait)
        deadline = System.monotonic_time(:millisecond) + wait
        waiter = {ref, from, timer, deadline}
        # A raised limit can leave a slot free behind a queue: grant in order.
        {:noreply, grant(%{state | waiters: :queue.in(waiter, state.waiters)})}
    end
  end

  def handle_call({:release, ref}, _from, state) do
    case Map.pop(state.holders, ref) do
      {nil, _holders} ->
        {:reply, :ok, state}

      {_pid, holders} ->
        Process.demonitor(ref, [:flush])
        {:reply, :ok, grant(%{state | holders: holders})}
    end
  end

  def handle_call(:stats, _from, state) do
    {:reply, %{held: map_size(state.holders), waiting: :queue.len(state.waiters)}, state}
  end

  @impl true
  def handle_info({:expire, ref}, state) do
    case take_waiter(state, ref) do
      {nil, state} ->
        {:noreply, state}

      {{^ref, from, _timer, _deadline}, state} ->
        Process.demonitor(ref, [:flush])
        GenServer.reply(from, {:error, :busy})
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.pop(state.holders, ref) do
      {nil, _holders} ->
        {_waiter, state} = take_waiter(state, ref)
        {:noreply, state}

      {_pid, holders} ->
        {:noreply, grant(%{state | holders: holders})}
    end
  end

  # Hand free slots to the queue's head, in arrival order. A waiter whose time
  # is up never gets one, even when its `{:expire, ref}` is still in this
  # mailbox behind the release that freed the slot: its timer has fired
  # (`cancel_timer/1` answers `false`) or its deadline has passed. It is
  # answered busy here, and the late `:expire` finds nothing to do.
  defp grant(state) do
    with true <- map_size(state.holders) < limit(),
         {{:value, {ref, from, timer, deadline}}, waiters} <- :queue.out(state.waiters) do
      state = %{state | waiters: waiters}

      if Process.cancel_timer(timer) != false and
           System.monotonic_time(:millisecond) <= deadline do
        GenServer.reply(from, {:ok, ref})
        grant(%{state | holders: Map.put(state.holders, ref, pid_of(from))})
      else
        Process.demonitor(ref, [:flush])
        GenServer.reply(from, {:error, :busy})
        grant(state)
      end
    else
      _ -> state
    end
  end

  defp pid_of({pid, _tag}), do: pid

  defp take_waiter(state, ref) do
    case Enum.split_with(:queue.to_list(state.waiters), &match?({^ref, _, _, _}, &1)) do
      {[], _rest} ->
        {nil, state}

      {[{^ref, _from, timer, _deadline} = waiter], rest} ->
        Process.cancel_timer(timer)
        {waiter, %{state | waiters: :queue.from_list(rest)}}
    end
  end
end
