defmodule BarkparkWeb.TasksController.OverrideGateCensusTest do
  @moduledoc """
  Every task override is in `OverrideGate`'s table (gh-36513).

  An override that the table does not list reaches the task gates without the
  admin check, which is the hole gh-36513 closed. This census reads the source,
  so a new override fails here until it is listed:

    * the WIRE side: every `"…_override"` or `"merge_gated"` / `"merge-gated"`
      string the tasks controller and its helper modules read;
    * the DOMAIN side: every `:…_override` or `:merge_gated` option key a
      `Barkpark.Tasks` module reads from its opts.

  Both lists must be covered by `OverrideGate.fields/0`. The reverse holds too:
  every listed field is still read somewhere, so the table cannot keep a name
  that no longer means anything.
  """

  use ExUnit.Case, async: true

  alias Barkpark.{RawFile, RawPath}
  alias BarkparkWeb.TasksController.OverrideGate

  @api Path.expand("../../../", __DIR__)
  @wire_globs [
    "lib/barkpark_web/controllers/tasks_controller.ex",
    "lib/barkpark_web/controllers/tasks_controller/*.ex"
  ]
  @domain_globs ["lib/barkpark/tasks.ex", "lib/barkpark/tasks/**/*.ex"]

  # The gate module itself names every field; it is the table, not a reader.
  @gate_file "lib/barkpark_web/controllers/tasks_controller/override_gate.ex"

  defp read(globs) do
    globs
    |> Enum.flat_map(&RawPath.wildcard(Path.join(@api, &1)))
    |> Enum.reject(&String.ends_with?(&1, @gate_file))
    |> Enum.map(&{Path.relative_to(&1, @api), RawFile.read!(&1)})
  end

  defp gated, do: OverrideGate.fields() |> Map.values() |> List.flatten() |> MapSet.new()

  # The stamp reads the override under two spellings; the table names one.
  defp canonical("merge-gated"), do: "merge_gated"
  defp canonical(field), do: field

  defp wire_fields do
    for {path, src} <- read(@wire_globs),
        [_, field] <- Regex.scan(~r/"([a-z_]+_override|merge[_-]gated)"/, src),
        do: {canonical(field), path}
  end

  defp domain_keys do
    for {path, src} <- read(@domain_globs),
        [_, key] <-
          Regex.scan(
            ~r/Keyword\.(?:get|fetch|fetch!|has_key\?|get_lazy)\(\s*opts,\s*:([a-z_]+_override|merge_gated)\b/,
            src
          ),
        do: {key, path}
  end

  test "the census reads something on both sides" do
    assert length(wire_fields()) >= 8, "the wire scan found #{length(wire_fields())} fields"
    assert length(domain_keys()) >= 7, "the domain scan found #{length(domain_keys())} keys"
  end

  test "every override field the tasks controller reads is gated" do
    missing = for {field, path} <- wire_fields(), field not in gated(), do: "#{field} (#{path})"

    assert missing == [],
           "these override fields reach a task route without the admin check. Add each to " <>
             "OverrideGate's @fields under its route, and call OverrideGate.check/3 there:\n" <>
             Enum.join(Enum.uniq(missing), "\n")
  end

  test "every override option a Barkpark.Tasks module reads is gated" do
    missing = for {key, path} <- domain_keys(), key not in gated(), do: "#{key} (#{path})"

    assert missing == [],
           "these override options are read by the task domain but are not in " <>
             "OverrideGate's @fields. Gate the wire field that feeds each one:\n" <>
             Enum.join(Enum.uniq(missing), "\n")
  end

  test "every gated field is still read by the controller" do
    read = wire_fields() |> Enum.map(&elem(&1, 0)) |> MapSet.new()
    stale = gated() |> MapSet.difference(read) |> Enum.sort()

    assert stale == [], "OverrideGate lists fields no tasks route reads: #{inspect(stale)}"
  end

  test "every gated route calls the gate and refuses with it" do
    src = RawFile.read!(Path.join(@api, "lib/barkpark_web/controllers/tasks_controller.ex"))

    for route <- Map.keys(OverrideGate.fields()) do
      assert src =~ "OverrideGate.check(conn, :#{route}, params)",
             "the #{route} action does not call OverrideGate.check/3"

      assert src =~ "OverrideGate.refuse(conn, :#{route}, sent)",
             "the #{route} action does not answer a refused override with OverrideGate.refuse/3"
    end
  end
end
