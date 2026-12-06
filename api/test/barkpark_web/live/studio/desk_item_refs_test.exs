defmodule BarkparkWeb.Studio.DeskItemRefsTest do
  @moduledoc """
  An object array declared with a list of members (Sanity's shape,
  `"of" => [%{"type" => "object", "name" => "link", "fields" => [...]}]`)
  gives its items' reference ids, as the single-map form does, so the item
  previews show the target's title, not its id.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.Desk.ItemRefs

  defp link(name) do
    %{
      "type" => "object",
      "name" => name,
      "fields" => [
        %{"name" => "label", "type" => "string"},
        %{"name" => "target", "type" => "reference"}
      ]
    }
  end

  defp schema(of), do: %{fields: [%{"name" => "links", "type" => "array", "of" => of}]}

  test "a one-member list reads every row's reference" do
    form = %{
      "links" => [
        %{"_key" => "a", "_type" => "link", "target" => %{"_ref" => "drafts.post-1"}},
        %{"_key" => "b", "target" => "post-2"}
      ]
    }

    assert ItemRefs.ids(form, schema([link("link")])) == ["post-1", "post-2"]
  end

  test "a two-member list reads only the row whose _type names a member with a reference" do
    plain = %{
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

    assert ItemRefs.ids(form, schema([link("link"), plain])) == ["post-1"]
  end

  test "the single-map form still reads its references" do
    form = %{"links" => [%{"_key" => "a", "target" => %{"_ref" => "post-1"}}]}

    assert ItemRefs.ids(form, schema(link("link"))) == ["post-1"]
  end
end
