defmodule Barkpark.Content.SelectOptionsTest do
  use ExUnit.Case, async: true

  alias Barkpark.Content.SchemaDefinition.Field
  alias Barkpark.Content.SelectOptions

  @select %{"type" => "select", "options" => %{"list" => ["a", "b"], "layout" => "radio"}}
  @number %{"type" => "number", "options" => %{"list" => [1, 2], "layout" => "radio"}}

  test "radio?/1 reads Sanity's options.layout radio" do
    assert SelectOptions.radio?(@select)
    assert SelectOptions.radio?(@number)
    assert SelectOptions.radio?(%{type: "integer", options: %{layout: "radio"}})
    assert SelectOptions.radio?(%Field{type: "select", raw: @select})
    assert SelectOptions.radio?(%Field{type: "number", options: %{"layout" => "radio"}})
  end

  test "radio?/1 still reads layout radio on the field" do
    assert SelectOptions.radio?(%{"type" => "select", "options" => ["a"], "layout" => "radio"})
    assert SelectOptions.radio?(%Field{type: "select", raw: %{"layout" => "radio"}})
  end

  test "radio?/1 is false for a dropdown" do
    refute SelectOptions.radio?(%{"type" => "select", "options" => ["a", "b"]})
    refute SelectOptions.radio?(%{"type" => "select", "options" => %{"layout" => "dropdown"}})
    refute SelectOptions.radio?(%Field{type: "select", raw: nil})
  end

  test "list/1 reads a bare list or the list inside an options map" do
    assert SelectOptions.list(["a"]) == ["a"]
    assert SelectOptions.list(%{"list" => ["a"], "layout" => "radio"}) == ["a"]
    assert SelectOptions.list(%{list: [1]}) == [1]
    assert SelectOptions.list(%{"layout" => "radio"}) == []
    assert SelectOptions.list(nil) == []
  end

  test "normalize/1 and values/1 read Sanity's options map like a bare list" do
    sanity = %{"list" => [%{"value" => "a", "title" => "A"}], "layout" => "radio"}

    assert SelectOptions.normalize(sanity) == [%{value: "a", label: "A"}]
    assert SelectOptions.values(sanity) == ["a"]
    assert SelectOptions.normalize(%{list: ["b"]}) == [%{value: "b", label: "b"}]
    assert SelectOptions.normalize(%{"layout" => "radio"}) == []
  end

  test "normalize/1 reads a bare list as before" do
    assert SelectOptions.normalize([%{"value" => "a", "title" => "A"}]) == [
             %{value: "a", label: "A"}
           ]

    assert SelectOptions.normalize(["x", 2]) == [
             %{value: "x", label: "x"},
             %{value: "2", label: "2"}
           ]

    assert SelectOptions.values(["x"]) == ["x"]
    assert SelectOptions.normalize(nil) == []
  end
end
