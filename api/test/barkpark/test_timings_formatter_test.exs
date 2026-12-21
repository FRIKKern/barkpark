defmodule Barkpark.TestTimingsFormatterTest do
  @moduledoc """
  gh-36528 item 1: `Barkpark.TestTimingsFormatter` gives each test file its
  share of the cell's wall clock, so the CI Test cells can drop `--slowest 50`
  (which serialises the suite) and still feed the partitioner.

  The `step/3` tests drive the arithmetic with a hand-set clock. The process
  test runs the formatter as ExUnit would, with a file of its own.
  """
  use ExUnit.Case, async: true

  alias Barkpark.TestTimingsFormatter, as: F

  defp mod(name, file, params \\ %{}), do: %{name: name, file: file, parameters: params}

  defp run(events) do
    Enum.reduce(events, {F.new(), []}, fn {event, now}, {state, lines} ->
      {state, line} = F.step(state, event, now)
      {state, if(line, do: lines ++ [line], else: lines)}
    end)
    |> elem(1)
  end

  test "a module alone gets its whole wall time, setup_all included" do
    a = mod(A, "/r/test/a_test.exs")

    assert run([{{:module_started, a}, 1_000}, {{:module_finished, a}, 5_001_000}]) ==
             [{"/r/test/a_test.exs", 5_000_000.0, 5_000_000}]
  end

  test "overlapping modules split the time they share; the shares add up to the busy time" do
    a = mod(A, "/r/a_test.exs")
    b = mod(B, "/r/b_test.exs")

    # a alone 0..2, a and b 2..6, b alone 6..7 (seconds, written in µs)
    lines =
      run([
        {{:module_started, a}, 0},
        {{:module_started, b}, 2_000_000},
        {{:module_finished, a}, 6_000_000},
        {{:module_finished, b}, 7_000_000}
      ])

    assert lines == [
             {"/r/a_test.exs", 4_000_000.0, 6_000_000},
             {"/r/b_test.exs", 3_000_000.0, 5_000_000}
           ]

    assert lines |> Enum.map(&elem(&1, 1)) |> Enum.sum() == 7_000_000.0
  end

  test "idle time between modules belongs to nobody" do
    a = mod(A, "/r/a_test.exs")
    b = mod(B, "/r/b_test.exs")

    assert run([
             {{:module_started, a}, 0},
             {{:module_finished, a}, 1_000_000},
             {{:module_started, b}, 9_000_000},
             {{:module_finished, b}, 10_000_000}
           ]) == [
             {"/r/a_test.exs", 1_000_000.0, 1_000_000},
             {"/r/b_test.exs", 1_000_000.0, 1_000_000}
           ]
  end

  test "two parameter sets of one module are two runs, each with its own line" do
    p1 = mod(P, "/r/p_test.exs", %{x: 1})
    p2 = mod(P, "/r/p_test.exs", %{x: 2})

    assert run([
             {{:module_started, p1}, 0},
             {{:module_started, p2}, 0},
             {{:module_finished, p1}, 2_000_000},
             {{:module_finished, p2}, 2_000_000}
           ]) == [
             {"/r/p_test.exs", 1_000_000.0, 2_000_000},
             {"/r/p_test.exs", 1_000_000.0, 2_000_000}
           ]
  end

  test "a finish with no start writes nothing" do
    assert run([{{:module_finished, mod(A, "/r/a_test.exs")}, 5}]) == []
  end

  test "a line is the cwd-relative path, then share and wall in seconds" do
    assert IO.iodata_to_binary(
             F.format({"/r/api/test/a_test.exs", 1_234_567.8, 2_000_000}, "/r/api")
           ) ==
             "test/a_test.exs\t1.235\t2.000\n"
  end

  @tag :tmp_dir
  test "the process writes one line per finished module and closes at suite end", %{tmp_dir: dir} do
    path = Path.join([dir, "sub", "timings.tsv"])
    clock = :counters.new(1, [])
    now = fn -> :counters.get(clock, 1) end
    {:ok, pid} = GenServer.start_link(F, path: path, cwd: "/r/api", now: now)

    a = mod(A, "/r/api/test/a_test.exs")
    GenServer.cast(pid, {:module_started, a})
    GenServer.cast(pid, {:test_finished, %{}})
    :sys.get_state(pid)
    :counters.put(clock, 1, 1_500_000)
    GenServer.cast(pid, {:module_finished, a})
    GenServer.cast(pid, {:suite_finished, %{}})
    :sys.get_state(pid)

    assert File.read!(path) == "test/a_test.exs\t1.500\t1.500\n"
    GenServer.stop(pid)
  end

  test "it is on only when the environment variable names a file" do
    assert F.env() == "BARKPARK_TEST_TIMINGS"
    assert F.enabled?() == (System.get_env("BARKPARK_TEST_TIMINGS", "") != "")
  end
end
