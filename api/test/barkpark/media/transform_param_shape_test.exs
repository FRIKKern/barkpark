defmodule Barkpark.Media.TransformParamShapeTest do
  use ExUnit.Case, async: true

  alias Barkpark.Media.Transform

  test "a map value for w is an invalid param, not a raise" do
    assert {:error, {:invalid_param, "w", _}} = Transform.parse(%{"w" => %{"x" => "1"}})
  end

  test "a map value for crop is an invalid param, not a raise" do
    assert {:error, {:invalid_param, "crop", _}} = Transform.parse(%{"crop" => %{"a" => "b"}})
  end

  test "a list value is an invalid param" do
    assert {:error, {:invalid_param, "dpr", _}} = Transform.parse(%{"dpr" => ["2"]})
  end

  test "a plain w still parses" do
    assert {:ok, %{w: 200}} = Transform.parse(%{"w" => "200"})
  end

  test "an unknown param with a map value is left alone" do
    assert {:ok, %{w: 200}} = Transform.parse(%{"w" => "200", "other" => %{"a" => "b"}})
  end
end
