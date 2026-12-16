defmodule BarkparkWeb.Components.ArrayFieldPresencePathTest do
  @moduledoc """
  task-e7fd258b84c87fee: the desk's presence (`bp-desk-presence.js`) names a
  focused Add item by its array's `data-array-path`. A typed array (several
  member types) drew none, so its Add item was named by its first row's
  input. Its fieldset now carries its path, as the desk's rows do
  (`__desk_presence_field.test.mjs` has the browser half).
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Barkpark.Content.SchemaDefinition.Field
  alias BarkparkWeb.Components.Fields.ArrayField

  defp blocks do
    %Field{
      name: "blocks",
      type: "arrayOf",
      of_types: %{
        "hero" => %Field{
          name: "hero",
          type: "composite",
          fields: [%Field{name: "title", type: "string"}]
        }
      }
    }
  end

  defp array_paths(html) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("fieldset[data-typed-array]")
    |> LazyHTML.attribute("data-array-path")
  end

  test "a typed array's fieldset carries its path, around its rows and Add item" do
    html =
      render_component(&ArrayField.array_field/1, %{
        field: blocks(),
        path: "doc[blocks]",
        value: [%{"_type" => "hero", "_key" => "k1", "title" => "Big"}]
      })

    assert array_paths(html) == ["doc[blocks]"]

    add =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(fieldset[data-array-path="doc[blocks]"] summary.bp-array-btn-add))

    assert Enum.count(add) == 1
  end

  test "a typed array with no path draws no empty one" do
    html = render_component(&ArrayField.array_field/1, %{field: blocks(), value: []})
    assert array_paths(html) == []
  end
end
