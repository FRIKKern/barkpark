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

  import Barkpark.TenancyFixtures

  alias Barkpark.Content
  alias Barkpark.Structure
  alias Barkpark.Structure.DocValues
  alias BarkparkWeb.Studio.PaneBuilder
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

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
    # R1: a title and a reference array the anonymous viewer may not read.
    schema!("secret", [%{"name" => "title", "type" => "string", "visibility" => "private"}])

    schema!("vault", [
      %{"name" => "title", "type" => "string"},
      %{"name" => "editions", "type" => "array", "visibility" => "private"}
    ])

    schema!("hiddenMenu", [
      %{"name" => "title", "type" => "string"},
      %{"name" => "entries", "type" => "array", "visibility" => "private"}
    ])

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
    doc!("secret", "sec-1", "Top Secret Title")
    doc!("menu", "menu-secret", "Meny", %{"entries" => [ref("a-1"), ref("sec-1")]})
    doc!("vault", "v-1", "Hvelv 1", %{"editions" => refs(["ed-1"])})

    doc!("hiddenMenu", "menu-hidden", "Skjult", %{
      "entries" => [
        %{"_type" => "divider", "_key" => "d", "title" => "Private section"},
        ref("a-1")
      ]
    })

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
      },
      %{
        "kind" => "refList",
        "id" => "hemmelig",
        "title" => "Hemmelig",
        "type" => "menu",
        "documentId" => "menu-secret",
        "field" => "content.entries"
      },
      %{
        "kind" => "refList",
        "id" => "skjult",
        "title" => "Skjult",
        "type" => "hiddenMenu",
        "documentId" => "menu-hidden",
        "field" => "content.entries"
      },
      %{
        "kind" => "documentTypeList",
        "id" => "hvelv",
        "title" => "Hvelv",
        "type" => "vault",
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

  describe "[2] R1 — reads stay inside the caller's scope and the viewer's projection" do
    defp ref_item(doc_id, type \\ "menu"),
      do: %{
        "kind" => "refList",
        "id" => "r",
        "title" => "R",
        "type" => type,
        "documentId" => doc_id,
        "field" => "content.entries"
      }

    defp scoped_doc!(type, id, title, content, scope) do
      {:ok, _} =
        Content.create_document(
          type,
          %{"doc_id" => id, "title" => title, "content" => content},
          @dataset,
          scope
        )

      {:ok, _} = Content.publish_document(id, type, @dataset, scope)
    end

    defp desk_with(items),
      do: %Content.Document{
        doc_id: "deskStructure",
        type: "deskStructure",
        title: "Desk",
        content: %{"items" => items}
      }

    defp node_titles(node), do: Enum.map(node.items, & &1.title)

    test "a source or target in another project is not read, eager or deferred" do
      ws = create_workspace!()
      [pa, pb] = [create_project!(ws), create_project!(ws)]
      a = [workspace_id: ws.id, project_id: pa.id]
      b = [workspace_id: ws.id, project_id: pb.id]

      {:ok, _} =
        Content.upsert_schema(
          %{"name" => "article", "title" => "article", "visibility" => "public", "fields" => []},
          @dataset,
          b
        )

      scoped_doc!("article", "b-art", "Project B article", %{}, b)

      scoped_doc!(
        "menu",
        "menu-b",
        "B",
        %{"entries" => [%{"_type" => "divider", "title" => "B section"}, ref("b-art")]},
        b
      )

      # Each project's own public menu schema: its source passes the type gate.
      for scope <- [a, b] do
        {:ok, _} =
          Content.upsert_schema(
            %{"name" => "menu", "title" => "menu", "visibility" => "public", "fields" => []},
            @dataset,
            scope
          )
      end

      scoped_doc!("menu", "menu-a", "A", %{"entries" => [ref("b-art")]}, a)

      desk = desk_with([ref_item("menu-b"), Map.put(ref_item("menu-a"), "id", "ra")])
      [other, own] = Structure.build(@dataset, [desk_doc: desk] ++ a).items |> Enum.take(2)

      # The other project's menu: not found, no separator title, no row.
      assert other.error =~ "not found"
      assert other.items == []

      # Our menu's reference into the other project: its title never shows.
      refute "Project B article" in node_titles(own)
      assert [%{type: :list, error: err}] = own.items
      assert err =~ "b-art"

      # Deferred: the same answer once the Studio opens it.
      [deferred | _] =
        Structure.build(@dataset, [desk_doc: desk, defer_group_by: true] ++ a).items

      opened = Structure.expand(deferred, @dataset, a)
      assert opened.error =~ "not found"
      refute "B section" in node_titles(opened)

      # Read from project B, the same declaration lists it.
      [mine | _] = Structure.build(@dataset, [desk_doc: desk] ++ b).items
      assert node_titles(mine) == ["B section", "Project B article"]
    end

    test "a source the viewer's projection drops lists nothing" do
      node = desk_node("meny", defer_group_by: true)
      hide_menus = fn type, docs -> if type == "menu", do: [], else: docs end
      opened = Structure.expand(node, @dataset, group_projection: hide_menus)
      assert opened.error =~ "not found"
      assert opened.items == []
    end

    test "a source field the viewer may not read lists nothing, separators included" do
      viewer = Content.CallerContext.anonymous()
      {pane, nil} = last_pane_as(["skjult"], viewer)
      refute Enum.any?(pane.items, &((&1[:title] || &1[:label]) == "Private section"))
      assert pane.items == []
    end

    test "a target's restricted title is redacted on the refList row" do
      viewer = Content.CallerContext.anonymous()
      {pane, nil} = last_pane_as(["hemmelig"], viewer)
      titles = Enum.map(pane.items, & &1.title)
      assert "Alpha" in titles
      refute "Top Secret Title" in titles

      node = desk_node("hemmelig", defer_group_by: true)

      opened =
        Structure.expand(node, @dataset, ViewerClamp.projection_scope([], @dataset, viewer))

      refute "Top Secret Title" in node_titles(opened)
      assert Enum.find(opened.items, &(&1.doc_id == "sec-1")).title == "sec-1"

      # A writer still reads it.
      assert "Top Secret Title" in node_titles(Structure.expand(node, @dataset, []))
    end

    test "a private source type lists nothing to an anonymous caller, eager or deferred" do
      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "vaultMenu",
            "title" => "vaultMenu",
            "visibility" => "private",
            "fields" => [
              %{"name" => "title", "type" => "string"},
              %{"name" => "entries", "type" => "array"}
            ]
          },
          @dataset
        )

      doc!("article", "vault-art", "Vault article")

      doc!("vaultMenu", "vault", "Vault", %{
        "entries" => [%{"_type" => "divider", "title" => "Vault section"}, ref("vault-art")]
      })

      desk = desk_with([ref_item("vault", "vaultMenu")])
      anon = [caller_context: Content.CallerContext.anonymous()]

      [eager | _] = Structure.build(@dataset, [desk_doc: desk] ++ anon).items
      assert eager.error =~ "not found"
      assert eager.items == []

      [deferred | _] = Structure.build(@dataset, desk_doc: desk, defer_group_by: true).items
      opened = Structure.expand(deferred, @dataset, anon)
      assert opened.error =~ "not found"
      assert opened.items == []
      refute "Vault section" in node_titles(opened)

      # A signed-in member passes the gate and reads it.
      member = [
        caller_context: %Content.CallerContext{
          principal_type: :user,
          user_id: Ecto.UUID.generate(),
          roles: []
        }
      ]

      assert node_titles(Structure.expand(deferred, @dataset, member)) ==
               ["Vault section", "Vault article"]
    end

    test "a child filter reads the opened document as the viewer may" do
      {pane, nil} = last_pane(["hvelv", "v-1"])
      assert shape(pane.items) == ["Hvelv 1", {:divider, "Utgaver (2)"}, "Ed 1", "Ed 1 pocket"]

      {pane, nil} = last_pane_as(["hvelv", "v-1"], Content.CallerContext.anonymous())
      refute pane[:filter_error]
      assert shape(pane.items) == ["Hvelv 1", {:divider, "Utgaver (0)"}]
    end
  end

  describe "[3] R1 — a $doc value is data, never an operator" do
    defp doc(content), do: %{doc_id: "d", title: "t", content: content}

    test "a document-supplied map is refused where a value goes" do
      filter = %{"status" => %{"$doc" => "content.pick"}}
      assert {:error, reason} = DocValues.resolve_filter(filter, doc(%{"pick" => %{"$ne" => 1}}))
      assert reason =~ "content.pick"
      assert reason =~ "object"

      assert {:ok, %{"status" => "x"}} = DocValues.resolve_filter(filter, doc(%{"pick" => "x"}))
    end

    test "a list of objects or nested lists is refused" do
      filter = %{"_id" => %{"startsWithAny" => %{"$doc" => "content.editions"}}}
      editions = refs(["ed-1"])
      assert {:error, reason} = DocValues.resolve_filter(filter, doc(%{"editions" => editions}))
      assert reason =~ "a list holding an object"

      assert {:error, reason} = DocValues.resolve_filter(filter, doc(%{"editions" => [["ed-1"]]}))
      assert reason =~ "a list holding a list"
    end

    test "a prefix that is not a non-empty string is an error, not dropped" do
      filter = %{"_id" => %{"startsWithAny" => %{"$doc" => "content.editions[]._ref"}}}

      assert {:error, reason} =
               DocValues.resolve_filter(
                 filter,
                 doc(%{"editions" => [%{"_ref" => "ed-1"}, %{"_ref" => 7}]})
               )

      assert reason =~ "startsWithAny"
      assert reason =~ "7"

      assert {:error, _} =
               DocValues.resolve_filter(%{"_id" => %{"startsWithAny" => ["ed-", ""]}}, doc(%{}))

      assert {:ok, %{"$or" => [%{"_id" => %{"startsWith" => "ed-1"}}]}} =
               DocValues.resolve_filter(filter, doc(%{"editions" => refs(["ed-1"])}))
    end
  end

  defp last_pane_as(path, viewer) do
    {panes, editor} = PaneBuilder.build(@dataset, path, desk_viewer: viewer)
    {List.last(panes), editor}
  end
end
