defmodule Barkpark.StructureRefListsTest do
  @moduledoc """
  task-1d6a6fb3ddcfdebc (#23158) — desk lists that Sanity builds in code from a
  document's content:

    * `refList`: the documents a document's reference array points at, in
      array order, with the array's separators as dividers (Sanity's
      `client.fetch(menu.items[])` → `S.list().items(...)`);
    * `child` on a documentTypeList: opening a row shows a list filtered on
      values read from that document (`{"$doc": path}`), at least ids starting
      with any of its references (`startsWithAny`).
  """
  use Barkpark.DataCase, async: false

  alias Barkpark.Content
  alias Barkpark.Structure
  alias BarkparkWeb.Studio.PaneBuilder

  @dataset "ref-lists-#{System.unique_integer([:positive])}"

  defp schema!(name, fields) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => name, "title" => name, "visibility" => "public", "fields" => fields},
        @dataset
      )
  end

  defp doc!(type, id, title, content \\ %{}, publish? \\ true) do
    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => id, "title" => title, "content" => content},
        @dataset
      )

    if publish?, do: {:ok, _} = Content.publish_document(id, type, @dataset)
  end

  defp ref(id), do: %{"_type" => "reference", "_ref" => id, "_key" => "k-" <> id}
  defp refs(ids), do: Enum.map(ids, &ref/1)

  @title [%{"field" => "title", "direction" => "asc"}]

  setup do
    schema!("article", [%{"name" => "title", "type" => "string"}])
    schema!("page", [%{"name" => "title", "type" => "string"}])

    schema!("menu", [
      %{"name" => "title", "type" => "string"},
      %{"name" => "entries", "type" => "array"}
    ])

    schema!("series", [
      %{"name" => "title", "type" => "string"},
      %{"name" => "editions", "type" => "array"}
    ])

    schema!("edition", [%{"name" => "title", "type" => "string"}])

    doc!("article", "a-1", "Alpha")
    doc!("article", "a-2", "Beta")
    doc!("page", "pg-1", "Page One")
    doc!("article", "a-draft", "Draft only", %{}, false)

    doc!("menu", "menu", "Meny", %{
      "entries" => [
        ref("a-2"),
        %{"_type" => "divider", "_key" => "d1", "title" => "Sider"},
        ref("pg-1"),
        ref("a-1"),
        %{"_type" => "separator", "_key" => "d2"},
        ref("a-draft"),
        ref("gone")
      ]
    })

    doc!("edition", "ed-1", "Ed 1")
    doc!("edition", "ed-1-pocket", "Ed 1 pocket")
    doc!("edition", "ed-2", "Ed 2")
    doc!("edition", "ed-3", "Ed 3")
    doc!("series", "s-1", "Serie 1", %{"editions" => refs(["ed-1", "ed-3"])})
    doc!("series", "s-empty", "Tom serie", %{"editions" => []})
    doc!("series", "s-big", "Stor serie", %{"editions" => refs(for i <- 1..17, do: "x-#{i}")})

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "deskStructure",
          "title" => "Desk",
          "singleton" => true,
          "visibility" => "private",
          "fields" => [%{"name" => "items", "title" => "Items", "type" => "array"}]
        },
        @dataset
      )

    items = [
      %{
        "kind" => "refList",
        "id" => "meny",
        "title" => "Meny",
        "type" => "menu",
        "documentId" => "menu",
        "field" => "content.entries"
      },
      %{
        "kind" => "documentTypeList",
        "id" => "serier",
        "title" => "Serier",
        "type" => "series",
        "orderings" => @title,
        "child" => %{
          "type" => "edition",
          "title" => "Utgaver",
          "filter" => %{"_id" => %{"startsWithAny" => %{"$doc" => "content.editions[]._ref"}}},
          "orderings" => @title
        }
      }
    ]

    {:ok, _} =
      Content.create_document(
        "deskStructure",
        %{"doc_id" => "deskStructure", "title" => "Desk", "content" => %{"items" => items}},
        @dataset
      )

    {:ok, _} = Content.publish_document("deskStructure", "deskStructure", @dataset)
    :ok
  end

  defp desk_node(id, opts \\ []),
    do: Enum.find(Structure.build(@dataset, opts).items, &(&1.id == id))

  defp last_pane(path) do
    {panes, editor} = PaneBuilder.build(@dataset, path)
    {List.last(panes), editor}
  end

  defp shape(items) do
    Enum.map(items, fn
      %{type: :divider} = d -> {:divider, d[:title] || d[:label]}
      %{type: :doc} = i -> i.title
      i -> {i.type, i.title}
    end)
  end

  describe "[0] refList — the documents a reference array points at" do
    test "the desk node lists them in array order, with the separators" do
      node = desk_node("meny")
      assert node.type == :list
      assert node.error == nil

      assert Enum.map(node.items, &{&1.type, &1.title}) == [
               {:document, "Beta"},
               {:divider, "Sider"},
               {:document, "Page One"},
               {:document, "Alpha"},
               {:divider, nil},
               {:document, "Draft only"},
               {:list, "gone"}
             ]

      [beta | _] = node.items
      assert {beta.type_name, beta.doc_id} == {"article", "a-2"}
      assert Enum.find(node.items, &(&1.title == "Page One")).type_name == "page"
      assert List.last(node.items).error =~ "gone"
    end

    test "the Studio pane shows the same rows, and a row opens its document" do
      {pane, nil} = last_pane(["meny"])

      assert shape(pane.items) == [
               {:item, "Beta"},
               {:divider, "Sider"},
               {:item, "Page One"},
               {:item, "Alpha"},
               {:divider, nil},
               {:item, "Draft only"},
               {:item, "gone"}
             ]

      {_pane, editor} = last_pane(["meny", "pg-1"])
      assert editor.type == "page"
      assert Content.published_id(editor.doc.doc_id) == "pg-1"
    end

    test "the Studio defers the read until the node opens" do
      node = desk_node("meny", defer_group_by: true)
      assert node.items == []
      assert length(Structure.expand(node, @dataset, []).items) == 7
    end
  end

  describe "[1] child — a list filtered on values read from the opened document" do
    test "opening a row lists the ids starting with any of its references" do
      {pane, nil} = last_pane(["serier", "s-1"])
      refute pane[:filter_error], inspect(pane[:filter_error])
      # The opened document on top, then its children.
      assert shape(pane.items) == [
               "Serie 1",
               {:divider, "Utgaver (3)"},
               "Ed 1",
               "Ed 1 pocket",
               "Ed 3"
             ]

      assert pane.title == "Serie 1"
    end

    test "the top row opens the document, a child row opens the child" do
      {_pane, editor} = last_pane(["serier", "s-1", "s-1"])
      assert {editor.type, Content.published_id(editor.doc.doc_id)} == {"series", "s-1"}

      {_pane, editor} = last_pane(["serier", "s-1", "ed-1-pocket"])
      assert {editor.type, Content.published_id(editor.doc.doc_id)} == {"edition", "ed-1-pocket"}
    end

    test "a document with no references lists no children" do
      {pane, nil} = last_pane(["serier", "s-empty"])
      refute pane[:filter_error]
      assert shape(pane.items) == ["Tom serie", {:divider, "Utgaver (0)"}]
    end

    test "more references than one filter can match names the limit" do
      {pane, nil} = last_pane(["serier", "s-big"])
      assert pane.filter_error =~ "17"
      assert pane.filter_error =~ "16"
    end

    test "the desk node carries the child and reports a bad child filter" do
      assert %{"type" => "edition"} = desk_node("serier").doc_child
      assert desk_node("serier").error == nil

      bad = %{
        "kind" => "documentTypeList",
        "id" => "bad",
        "type" => "series",
        "child" => %{"type" => "edition", "filter" => %{"_id" => %{"nope" => %{"$doc" => "_id"}}}}
      }

      {:ok, desk} = Content.get_document("deskStructure", "deskStructure", @dataset)
      desk = put_in(desk.content["items"], [bad])
      [node] = Structure.build(@dataset, desk_doc: desk).items |> Enum.filter(&(&1.id == "bad"))
      assert node.error =~ "nope"
    end
  end
end
