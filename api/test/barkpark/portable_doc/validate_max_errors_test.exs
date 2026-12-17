defmodule Barkpark.PortableDoc.ValidateMaxErrorsTest do
  @moduledoc """
  The error limit: `validate/2` lists at most `max_errors/0` (1000) errors, the
  first found, and past it `more:` counts the ones left out, as
  `@portable-doc/validate` does with `MAX_ERRORS`. The golden pack states the
  limit as `maxErrors` beside `maxValueDepth` in `limits/value-too-deep.json`.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Validate
  alias Mix.Tasks.Barkpark.PortableDoc.GenPdParity.Pack

  @fixture Path.join(Pack.dir(), "limits/value-too-deep.json")

  # `n` sibling arrays at level 1001, one past the value-depth limit: the doc
  # is level 1, blocks 2, the chart 3, series 4, the item 5, x 6, and 994
  # wrappers put the list that holds the siblings at level 1000.
  defp siblings_past(n) do
    x = Enum.reduce(1..994, List.duplicate([], n), fn _, inner -> [inner] end)

    %{
      "packs" => ["data-viz"],
      "blocks" => [
        %{"type" => "chart", "kind" => "line", "series" => [%{"label" => "s", "x" => x}]}
      ]
    }
  end

  defp sibling(i), do: "/blocks/0/series/0/x" <> String.duplicate("/0", 994) <> "/#{i}"

  test "the pack states the error limit beside the value-depth limit" do
    fixture = @fixture |> File.read!() |> Jason.decode!()
    assert Validate.max_errors() == 1000
    assert fixture["maxErrors"] == Validate.max_errors()
    assert fixture["maxValueDepth"] == Validate.max_value_depth()
  end

  test "100,000 too_deep siblings list the first 1000 and more: 99000" do
    assert {:error, errors, more: 99_000} = Validate.validate(siblings_past(100_000))
    assert length(errors) == 1000
    assert Enum.all?(errors, &(&1.code == :too_deep))
    assert hd(errors).path == sibling(0)
    assert List.last(errors).path == sibling(999)
  end

  test "exactly 1000 errors are all listed, with no more" do
    assert {:error, errors} = Validate.validate(siblings_past(1000))
    assert length(errors) == 1000
    assert List.last(errors).path == sibling(999)
  end

  test "1001 errors list 1000 and more: 1" do
    assert {:error, errors, more: 1} = Validate.validate(siblings_past(1001))
    assert length(errors) == 1000
    refute Enum.any?(errors, &(&1.path == sibling(1000)))
  end
end
