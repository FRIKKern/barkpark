defmodule Barkpark.TestTimingsFormatter do
  @moduledoc """
  Per-file test time, written as TSV, without serialising the suite
  (gh-36528 item 1).

  ## Why

  `scripts/elixir-test-partition.sh` packs the test files into the CI Test cells
  by measured weight. The weights used to come from the `--trace` module headers
  that `mix test --slowest 50` prints. In Elixir 1.18 `--slowest` turns on
  `--trace`, and `--trace` sets `max_cases: 1`: every async module ran alone,
  about 173 s per cell. This formatter measures the same thing with the suite
  running at its normal concurrency.

  ## On or off

  `test_helper.exs` adds it only when `BARKPARK_TEST_TIMINGS` names a file.
  Unset, the process is never started and costs nothing.

      BARKPARK_TEST_TIMINGS=/tmp/timings.tsv mix test

  ## What it writes

  One line per module, at `:module_finished`, flushed as it goes (a run that
  dies half way leaves the modules it finished):

      <file relative to the cwd>\\t<share seconds>\\t<wall seconds>

  * **wall**: time from `:module_started` to `:module_finished`. It includes
    `setup_all`, which the sum of test times does not. That matters:
    `pds_elixir_census_test.exs` spends nearly all of its 342 s in `setup_all`,
    and a sum of test times would price it near zero.
  * **share**: the module's part of the cell's wall clock. Between two events,
    the elapsed time is split evenly across the modules running then. A module
    that runs alone (every `async: false` module) gets its whole wall time; an
    async module that ran beside seven others gets about an eighth. The shares
    of one run add up to the time any module was running, so the sum of a
    cell's shares is what the partitioner balances. Wall time would count an
    async module's overlap with its neighbours once per neighbour.

  The weights script reads columns 1 and 2
  (`elixir-test-partition.sh --weights-from-timings`). Column 3 is for people.

  Events arrive by `cast`, so a stamp is taken when this process reads the
  event, not when the runner sent it. This process does nothing else, so the
  lag is the length of its mailbox, which stays short.
  """

  use GenServer

  @env "BARKPARK_TEST_TIMINGS"

  @doc "The environment variable that turns the formatter on."
  def env, do: @env

  @doc """
  True when `#{@env}` names a file. `test_helper.exs` adds the formatter only
  then.
  """
  def enabled?, do: System.get_env(@env, "") != ""

  # ExUnit starts a formatter with its own config as `opts`. The formatter's
  # test passes `:path`, `:cwd` and `:now` instead of the environment and the
  # clock.
  @impl GenServer
  def init(opts) do
    path = Keyword.get(opts, :path) || System.get_env(@env, "")
    path != "" || raise ArgumentError, "#{@env} is not set and no :path was given"
    File.mkdir_p!(Path.dirname(path))
    io = File.open!(path, [:write, :binary])

    {:ok,
     %{
       io: io,
       cwd: Keyword.get(opts, :cwd) || File.cwd!(),
       now: Keyword.get(opts, :now, fn -> System.monotonic_time(:microsecond) end),
       timings: new()
     }}
  end

  @impl GenServer
  def handle_cast({event, test_module}, state)
      when event in [:module_started, :module_finished] do
    {timings, line} = step(state.timings, {event, test_module}, state.now.())

    if line do
      IO.binwrite(state.io, format(line, state.cwd))
    end

    {:noreply, %{state | timings: timings}}
  end

  def handle_cast({:suite_finished, _times}, state) do
    :ok = File.close(state.io)
    {:noreply, %{state | io: nil}}
  end

  def handle_cast(_event, state), do: {:noreply, state}

  @impl GenServer
  def terminate(_reason, %{io: io}) when io != nil, do: File.close(io)
  def terminate(_reason, _state), do: :ok

  @doc "An empty clock: nothing running, no time seen."
  def new, do: %{last: nil, running: %{}}

  @doc """
  One event at time `now` (microseconds, monotonic). Returns the new state and,
  at `:module_finished`, `{file, share_us, wall_us}`. Pure, so the arithmetic is
  testable without a run.

  A module is keyed by name and parameters: a parameterized module runs once
  per parameter set, possibly side by side.
  """
  def step(state, {event, %{name: name, file: file} = test_module}, now) do
    key = {name, Map.get(test_module, :parameters, %{})}
    running = advance(state, now)

    case event do
      :module_started ->
        {%{last: now, running: Map.put(running, key, {file, now, 0.0})}, nil}

      :module_finished ->
        case Map.pop(running, key) do
          {{file, started, share}, rest} ->
            {%{last: now, running: rest}, {file, share, now - started}}

          # A finish with no start: the formatter was added mid-run. Nothing to
          # measure, and nothing to invent.
          {nil, rest} ->
            {%{last: now, running: rest}, nil}
        end
    end
  end

  # Split the time since the last event evenly across the modules running in it.
  defp advance(%{last: nil, running: running}, _now), do: running
  defp advance(%{running: running}, _now) when running == %{}, do: running

  defp advance(%{last: last, running: running}, now) do
    slice = (now - last) / map_size(running)

    Map.new(running, fn {key, {file, started, share}} -> {key, {file, started, share + slice}} end)
  end

  @doc "A finished module as one TSV line, seconds to the millisecond."
  def format({file, share_us, wall_us}, cwd) do
    [Path.relative_to(file, cwd), ?\t, seconds(share_us), ?\t, seconds(wall_us), ?\n]
  end

  defp seconds(us), do: :erlang.float_to_binary(us / 1_000_000, decimals: 3)
end
