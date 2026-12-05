defmodule Barkpark.Media.TransformBoundsTest do
  @moduledoc """
  `min-w`, `max-w`, `min-h` and `max-h`, as `@sanity/image-url` sends them,
  clamp the planned size, and a clamped URL shares the cache key of the size it
  was clamped to. Pure layer, no libvips.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Media.Transform

  defp plan!(params) do
    {:ok, plan} = Transform.parse(params)
    plan
  end

  test "max-w caps a larger w" do
    assert plan!(%{"w" => "3000", "max-w" => "1200"}).w == 1200
  end

  test "min-w raises a smaller w" do
    assert plan!(%{"w" => "50", "min-w" => "200"}).w == 200
  end

  test "min-h and max-h clamp h" do
    assert plan!(%{"h" => "40", "min-h" => "80"}).h == 80
    assert plan!(%{"h" => "900", "max-h" => "600"}).h == 600
  end

  test "the clamp applies after dpr" do
    assert plan!(%{"w" => "800", "dpr" => "2", "max-w" => "1200"}).w == 1200
  end

  test "a w inside its bounds is left alone" do
    assert plan!(%{"w" => "500", "min-w" => "100", "max-w" => "1200"}).w == 500
  end

  test "a bound with no w or h beside it changes nothing" do
    assert plan!(%{"max-w" => "1200"}).w == nil
  end

  test "a bound that is not a positive integer is refused" do
    assert {:error, {:invalid_param, "max-h", _}} = Transform.parse(%{"max-h" => "abc"})
    assert {:error, {:invalid_param, "min-w", _}} = Transform.parse(%{"min-w" => "0"})
  end

  test "the bounds are transform parameters" do
    assert Transform.requested?(%{"max-w" => "1200"})
  end

  test "w=3000&max-w=1200 has the cache key of w=1200" do
    assert Transform.canonical(plan!(%{"w" => "3000", "max-w" => "1200"})) ==
             Transform.canonical(plan!(%{"w" => "1200"}))
  end
end
