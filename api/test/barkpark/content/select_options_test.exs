defmodule Barkpark.Content.SelectOptionsTest do
  use ExUnit.Case, async: true

  alias Barkpark.Content.SchemaDefinition.Field
  alias Barkpark.Content.SelectOptions

  describe "radio?/1" do
    test "radio?/1 reads Sanity's options.layout radio" do
      select = %{
        "type" => "select",
        "options" => %{"list" => ["a", "b"], "layout" => "radio"}
      }

      number = %{
        "type" => "number",
        "options" => %{"list" => [1, 2, 3], "layout" => "radio"}
      }

      assert SelectOptions.radio?(select)
      assert SelectOptions.radio?(number)
      assert SelectOptions.radio?(%{type: "integer", options: %{layout: "radio"}})
      assert SelectOptions.radio?(%Field{type: "select", raw: select})
      assert SelectOptions.radio?(%Field{type: "number", raw: number})
    end

    test "the field-level layout radio still counts" do
      assert SelectOptions.radio?(%{"type" => "select", "options" => ["a"], "layout" => "radio"})
      assert SelectOptions.radio?(%{type: "select", layout: "radio"})
      assert SelectOptions.radio?(%Field{type: "select", raw: %{"layout" => "radio"}})
    end

    test "anything else is not a radio group" do
      refute SelectOptions.radio?(%{"type" => "select", "options" => ["a", "b"]})
      refute SelectOptions.radio?(%{"type" => "select", "options" => %{"layout" => "dropdown"}})
      refute SelectOptions.radio?(%Field{type: "select", raw: nil})
      refute SelectOptions.radio?(nil)
    end
  end
end
