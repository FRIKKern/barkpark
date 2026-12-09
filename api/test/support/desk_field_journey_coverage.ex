defmodule BarkparkWeb.Studio.DeskFieldJourneyCoverage do
  @moduledoc false

  import ExUnit.Assertions
  import ExUnit.Callbacks, only: [on_exit: 1]

  def start(required) do
    expected = for surface <- [:desk, :studio], journey <- required, do: {surface, journey}
    {:ok, runs} = Agent.start(fn -> MapSet.new() end)

    # Module teardown runs even when the standalone guard test is filtered out.
    on_exit(fn ->
      ran = Agent.get(runs, & &1)
      Agent.stop(runs)
      missing = Enum.reject(expected, &MapSet.member?(ran, &1))

      assert missing == [], "Required surface and journey pairs did not run: #{inspect(missing)}"
    end)

    {:ok, journey_runs: runs}
  end

  def record(%{journey_runs: runs, surface: surface, journey: journey}) do
    Agent.update(runs, &MapSet.put(&1, {surface, journey}))
  end

  def assert_no_skip_tags(module) do
    for %{name: name, tags: %{surface: _, journey: _} = tags} <- module.__ex_unit__().tests do
      refute Map.has_key?(tags, :skip), "#{name} is tagged skip"
      refute Map.has_key?(tags, :desk_editor_red), "#{name} is tagged desk_editor_red"
    end
  end
end
