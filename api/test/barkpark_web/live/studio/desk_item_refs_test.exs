defmodule BarkparkWeb.Studio.DeskItemRefsTest do
  @moduledoc """
  An object array declared with a list of members (Sanity's shape,
  `"of" => [%{"type" => "object", "name" => "link", "fields" => [...]}]`)
  shows its items' reference targets by title, as the single-map form does:
  `ItemRefs.ids/2` finds the ids, and the typed list's item preview reads
  the desk's titles (`ref_titles`) instead of the raw target id.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BarkparkWeb.Components.Fields.ArrayField
  alias BarkparkWeb.Studio.Desk.ItemRefs
  alias BarkparkWeb.Studio.Plugins.Adapter

  defp link(name) do
    %{
      "type" => "object",
      "name" => name,
      "fields" => [
        %{"name" => "label", "type" => "string"},
        %{"name" => "target", "type" => "reference"}
      ],
      "preview" => %{"title" => "label", "subtitle" => "target"}
    }
  end

  defp raw(of), do: %{"name" => "links", "type" => "arrayOf", "of" => of}
  defp schema(of), do: %{fields: [raw(of)]}

  test "ids/2 reads the target's published id for a list of one object member" do
    form = %{
      "links" => [
        %{"_key" => "a", "_type" => "link", "target" => %{"_ref" => "drafts.post-1"}},
        %{"_key" => "b", "target" => "post-2"}
      ]
    }

    assert ItemRefs.ids(form, schema([link("link")])) == ["post-1", "post-2"]
  end

  test "ids/2 reads only the row whose _type names a member with a reference" do
    note = %{
      "type" => "object",
      "name" => "note",
      "fields" => [%{"name" => "target", "type" => "string"}]
    }

    form = %{
      "links" => [
        %{"_key" => "a", "_type" => "link", "target" => %{"_ref" => "post-1"}},
        %{"_key" => "b", "_type" => "note", "target" => "post-2"},
        %{"_key" => "c", "_type" => "other", "target" => %{"_ref" => "post-3"}}
      ]
    }

    assert ItemRefs.ids(form, schema([link("link"), note])) == ["post-1"]
  end

  test "ids/2 still reads the single-map form" do
    form = %{"links" => [%{"_key" => "a", "target" => %{"_ref" => "post-1"}}]}

    assert ItemRefs.ids(form, schema(link("link"))) == ["post-1"]
  end

  test "the item preview of a list-of array shows the target's title, not its id" do
    html =
      render_component(&ArrayField.array_field/1, %{
        field: Adapter.field_struct(raw([link("link")])),
        value: [
          %{
            "_key" => "a",
            "_type" => "link",
            "label" => "Read more",
            "target" => %{"_ref" => "drafts.post-1"}
          }
        ],
        ref_titles: %{"post-1" => "Fixture post 01"}
      })

    subtitles =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(".bp-array-item-subtitle")
      |> Enum.map(&LazyHTML.text/1)
      |> Enum.map(&String.trim/1)

    assert subtitles == ["Fixture post 01"]
  end
end
