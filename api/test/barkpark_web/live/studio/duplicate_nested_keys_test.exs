defmodule BarkparkWeb.Studio.DuplicateNestedKeysTest do
  @moduledoc """
  task-26571dd8ab2894be (#31729 review): Duplicate on a list row gave the
  copy a fresh `_key` but kept the `_key`s of the rows inside it, so two
  sections each held an item `i1`. Code that names a nested row by its
  innermost `_key` (pushes, focus, rejoin) could take one for the other.

  Now every keyed row inside the copy gets a fresh `_key` too: a nested
  list, a list in an object, and a rich text's blocks, spans and markDefs,
  with each span's `marks` following its markDef.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText, only: [eventually: 1, setup_doc: 1]
  import BarkparkWeb.RowRejoinPage, only: [tab: 2, assigns: 1]
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.Handlers.ArrayItems

  @moduletag :studio_live

  setup %{conn: conn} do
    c = setup_doc(conn)
    sub = %{"type" => "composite", "name" => "sub", "title" => "Sub", "fields" => [label()]}

    item = %{
      "type" => "composite",
      "name" => "item",
      "title" => "Item",
      "fields" => [
        label(),
        %{"name" => "rt", "title" => "Text", "type" => "richText"},
        %{"name" => "subs", "title" => "Subs", "type" => "arrayOf", "of" => sub}
      ]
    }

    section = %{
      "type" => "composite",
      "name" => "section",
      "title" => "Section",
      "fields" => [
        %{"name" => "heading", "title" => "Heading", "type" => "string"},
        %{"name" => "items", "title" => "Items", "type" => "arrayOf", "of" => item},
        %{
          "name" => "meta",
          "title" => "Meta",
          "type" => "composite",
          "fields" => [%{"name" => "notes", "title" => "Notes", "type" => "arrayOf", "of" => sub}]
        }
      ]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{"name" => "sections", "title" => "Sections", "type" => "arrayOf", "of" => section}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Nested", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp label, do: %{"name" => "label", "title" => "Label", "type" => "string"}

  # A paragraph with a link (a markDef) and a bold span.
  defp para(k) do
    %{
      "_type" => "block",
      "_key" => k,
      "style" => "normal",
      "markDefs" => [%{"_type" => "link", "_key" => k <> "L", "href" => "https://example.com"}],
      "children" => [
        %{"_type" => "span", "_key" => k <> "a", "text" => "see ", "marks" => ["strong"]},
        %{"_type" => "span", "_key" => k <> "b", "text" => "here", "marks" => [k <> "L", "em"]}
      ]
    }
  end

  defp sub(k), do: %{"_type" => "sub", "_key" => k, "label" => "l" <> k}

  defp item(k),
    do: %{
      "_type" => "item",
      "_key" => k,
      "label" => "l" <> k,
      "rt" => [para(k <> "p")],
      "subs" => [sub(k <> "x")]
    }

  defp s1,
    do: %{
      "_type" => "section",
      "_key" => "s1",
      "heading" => "hs1",
      "items" => [item("i1"), item("i2")],
      "meta" => %{"notes" => [sub("n1")]}
    }

  defp store(c, sections) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"sections" => sections}},
        "production"
      )
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    doc.content["sections"]
  end

  # Every `_key` in a value, at any depth.
  defp keys(%{} = m),
    do: Enum.flat_map(m, fn {k, v} -> if(k == "_key", do: [v], else: keys(v)) end)

  defp keys(l) when is_list(l), do: Enum.flat_map(l, &keys/1)
  defp keys(_), do: []

  # The value with every `_key` blanked and each mark that names a markDef
  # put as its index there: the copy is the original but for its keys.
  defp shape(%{"markDefs" => defs, "children" => spans} = block) when is_list(defs) do
    at = defs |> Enum.with_index() |> Map.new(fn {d, i} -> {d["_key"], "def#{i}"} end)

    spans =
      Enum.map(
        spans,
        &Map.update(&1, "marks", [], fn ms -> Enum.map(ms, fn m -> Map.get(at, m, m) end) end)
      )

    block
    |> Map.put("children", spans)
    |> Map.delete("_key")
    |> Map.new(fn {k, v} -> {k, shape(v)} end)
  end

  defp shape(%{} = m), do: m |> Map.delete("_key") |> Map.new(fn {k, v} -> {k, shape(v)} end)
  defp shape(l) when is_list(l), do: Enum.map(l, &shape/1)
  defp shape(v), do: v

  defp duplicate(a, index) do
    assert render(a) =~ ~s(phx-value-path="doc[sections]")

    EditorPost.press(a, "array_op", %{
      "action" => "duplicate_row",
      "path" => "doc[sections]",
      "field" => "sections",
      "index" => to_string(index)
    })
  end

  for surface <- [:desk, :studio] do
    test "#{surface}: Duplicate on a section gives every row inside the copy a fresh _key", c do
      store(c, [s1(), %{"_type" => "section", "_key" => "s2", "heading" => "hs2", "items" => []}])
      a = tab(c, unquote(surface))

      duplicate(a, 0)

      assert eventually(fn -> length(assigns(a).editor_form["sections"] || []) == 3 end)
      [orig, copy, _s2] = sections = assigns(a).editor_form["sections"]

      assert MapSet.disjoint?(MapSet.new(keys(orig)), MapSet.new(keys(copy))),
             "shared keys: #{inspect(MapSet.intersection(MapSet.new(keys(orig)), MapSet.new(keys(copy))))}"

      all = keys(sections)

      assert length(all) == length(Enum.uniq(all)),
             "a _key twice in the field: #{inspect(all -- Enum.uniq(all))}"

      assert shape(copy) == shape(orig)

      assert eventually(fn -> (stored(c) || []) |> length() == 3 end)
      saved = keys(stored(c))
      assert length(saved) == length(Enum.uniq(saved))
    end
  end

  test "apply_op duplicate_row re-keys every keyed row in the copy, marks following their markDefs" do
    [orig, copy] = ArrayItems.apply_op("duplicate_row", [s1()], 0, %{}, %{}, true)
    assert orig == s1()
    assert MapSet.disjoint?(MapSet.new(keys(orig)), MapSet.new(keys(copy)))
    assert length(keys(copy)) == length(keys(orig))
    assert shape(copy) == shape(orig)

    [%{"rt" => [block]} | _] = copy["items"]
    [link] = block["markDefs"]
    assert [%{"marks" => ["strong"]}, %{"marks" => [mark, "em"]}] = block["children"]
    assert mark == link["_key"]

    # A list of strings, and a row with no `_key`, are copied as they are.
    assert ArrayItems.apply_op("duplicate_row", ["a"], 0, %{}, %{}, false) == ["a", "a"]

    assert ArrayItems.apply_op("duplicate_row", [%{"x" => 1}], 0, %{}, %{}, false) == [
             %{"x" => 1},
             %{"x" => 1}
           ]
  end
end
