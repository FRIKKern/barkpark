defmodule BarkparkWeb.Studio.NestedCodelistValueTest do
  @moduledoc """
  task-ab428bfe4bb189f9: a codelist inside an object field over a stored
  value that is not a code (a number, an object, a list).

  Only a top-level field's value was made a string before `CodelistField`
  drew it (`Plugins.Adapter`); an object's subfield came raw. The combobox of
  a long flat list put the raw value in its `value` attribute: an object
  raised `Protocol.UndefinedError` there, so the old Studio could not open
  the document and the desk's process died. A list was drawn as its codes
  run together ("A1B2") and posted back as that string on the next edit.

  The tests open the document in each Studio, post the form as the browser
  does with an edit to `notes`, and read the store.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Codelists
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.PaperFieldBlock

  @dataset "production"

  @values [number: 7, object: %{"o" => 1}, list: ["A1", "B2"]]
  # An object field per variant: the select (2 codes), the combobox (a flat
  # list over 100) and the tree (a parent over 100 codes).
  @objects ~w(meta metalong metatree)

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    flat = "onixedit:nc-flat-#{n}"
    long = "onixedit:nc-long-#{n}"
    tree = "onixedit:nc-tree-#{n}"

    {:ok, _} =
      Codelists.register("onixedit", flat, %{
        issue: "1",
        name: "Flat",
        values: [
          %{code: "A1", translations: [%{language: "eng", label: "A one"}]},
          %{code: "B2", translations: [%{language: "eng", label: "B two"}]}
        ]
      })

    {:ok, _} =
      Codelists.register("onixedit", long, %{
        issue: "1",
        name: "Long",
        values:
          for(
            i <- 1..120,
            do: %{code: "L#{i}", translations: [%{language: "eng", label: "Long #{i}"}]}
          )
      })

    {:ok, _} =
      Codelists.register("onixedit", tree, %{
        issue: "1",
        name: "Tree",
        values: [
          %{
            code: "FB",
            translations: [%{language: "eng", label: "Fiction"}],
            children:
              for(
                i <- 1..101,
                do: %{code: "FB#{i}", translations: [%{language: "eng", label: "F#{i}"}]}
              )
          }
        ]
      })

    object = fn name, list_id ->
      %{
        "name" => name,
        "title" => name,
        "type" => "composite",
        "fields" => [
          %{"name" => "code", "title" => "Code", "type" => "codelist", "codelistId" => list_id},
          %{"name" => "label", "title" => "Label", "type" => "string"}
        ]
      }
    end

    type = "nc_book_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Nested codes",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            object.("meta", flat),
            object.("metalong", long),
            object.("metatree", tree),
            %{
              "name" => "codes",
              "title" => "Codes",
              "type" => "arrayOf",
              "of" => %{"name" => "c", "type" => "codelist", "codelistId" => long}
            },
            %{"name" => "notes", "type" => "string"}
          ]
        },
        @dataset
      )

    docs =
      for {kind, value} <- @values, into: %{} do
        id = "nc-#{kind}-#{n}"
        content = Map.new(@objects, &{&1, %{"code" => value, "label" => "x"}})

        {:ok, _} =
          Content.create_document(
            type,
            %{"doc_id" => id, "title" => "Book", "content" => content},
            @dataset
          )

        {kind, id}
      end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "nested-code-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "nested-code", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok, conn: conn, root: root, type: type, docs: docs}
  end

  defp address(c, surface, {:id, id}), do: address(%{c | docs: %{id => id}}, surface, id)
  defp address(c, :studio, kind), do: "#{c.root}/#{c.type}/#{c.docs[kind]}"
  defp address(c, :desk, kind), do: "#{c.root}/_desk/#{c.type};#{c.docs[kind]}"

  defp open(c, surface, kind) do
    {:ok, view, _} = live(c.conn, address(c, surface, kind))
    if surface == :desk, do: render_async(view, 5_000)
    assert has_element?(view, "#editor-form")
    view
  end

  defp stored(c, kind) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.docs[kind], @dataset)
    doc.content || %{}
  end

  for surface <- [:studio, :desk], {kind, value} <- @values do
    test "#{surface}, a stored #{kind} in an object's codelist: the document opens, and an edit to another field keeps it",
         c do
      view = open(c, unquote(surface), unquote(kind))

      view
      |> form("#editor-form", %{"doc" => %{"notes" => "typed"}})
      |> render_change(%{"_target" => ["doc", "notes"]})

      assert Process.alive?(view.pid)
      assert stored(c, unquote(kind))["notes"] == "typed"

      for name <- @objects do
        assert stored(c, unquote(kind))[name] == %{
                 "code" => unquote(Macro.escape(value)),
                 "label" => "x"
               },
               name
      end
    end
  end

  for surface <- [:studio, :desk] do
    test "#{surface}: a pick in an object's combobox or select over a stored object still writes",
         c do
      view = open(c, unquote(surface), :object)

      assert has_element?(
               view,
               ~s(input[name="doc[metalong].code"][data-codelist-kept="true"][value=""])
             )

      view
      |> form("#editor-form", %{"doc[metalong].code" => "L7"})
      |> render_change(%{"_target" => ["doc[metalong].code"]})

      assert stored(c, :object)["metalong"] == %{"code" => "L7", "label" => "x"}

      view
      |> form("#editor-form", %{"doc[meta].code" => "B2"})
      |> render_change(%{"_target" => ["doc[meta].code"]})

      assert stored(c, :object)["meta"] == %{"code" => "B2", "label" => "x"}
      assert stored(c, :object)["metatree"] == %{"code" => %{"o" => 1}, "label" => "x"}
    end
  end

  # Review r3 of #27482: a pick, then another editor writes a number there,
  # then an edit elsewhere. The page now draws the code kept and posts "" for
  # it; the earlier pick must not let that "" through. Main keeps the 7.
  for surface <- [:studio, :desk] do
    test "#{surface}: a pick, then another editor's 7, then an edit elsewhere keeps the 7", c do
      id = "nc-remote-#{System.unique_integer([:positive])}"
      obj = fn code -> %{"code" => code, "label" => "x"} end
      content = Map.new(@objects, &{&1, obj.("L3")}) |> Map.put("notes", "0")

      {:ok, _} =
        Content.create_document(
          c.type,
          %{"doc_id" => id, "title" => "Book", "content" => content},
          @dataset
        )

      c = %{c | docs: %{id => id}}
      view = open(c, unquote(surface), id)

      view
      |> form("#editor-form", %{"doc[metalong].code" => "L9"})
      |> render_change(%{"_target" => ["doc[metalong].code"]})

      assert stored(c, id)["metalong"] == obj.("L9")

      {:ok, _} =
        Content.upsert_document(
          c.type,
          %{
            "doc_id" => "drafts." <> id,
            "title" => "Book",
            "content" => Map.merge(content, %{"metalong" => obj.(7)})
          },
          @dataset
        )

      render(view)

      view
      |> form("#editor-form", %{"doc" => %{"notes" => "typed"}})
      |> render_change(%{"_target" => ["doc", "notes"]})

      assert stored(c, id)["notes"] == "typed"
      assert stored(c, id)["metalong"] == obj.(7)
    end
  end

  # Review of #27482: only an object's codelist is drawn kept. An array's row
  # (`doc[codes][0]`) and a paper block's composite (`code`) have no save that
  # drops an untouched "", so a kept row would be written as "". They are
  # drawn as on main, and keep a number as main does.
  for surface <- [:studio, :desk] do
    test "#{surface}: an array of codelists over a stored number keeps it when another field is edited",
         c do
      id = "nc-rows-#{System.unique_integer([:positive])}"

      {:ok, _} =
        Content.create_document(
          c.type,
          %{"doc_id" => id, "title" => "Book", "content" => %{"codes" => [7, "L7"]}},
          @dataset
        )

      view = open(c, unquote(surface), {:id, id})

      view
      |> form("#editor-form", %{"doc" => %{"notes" => "typed"}})
      |> render_change(%{"_target" => ["doc", "notes"]})

      {doc, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
      assert doc.content["notes"] == "typed"
      assert doc.content["codes"] == [7, "L7"]
    end
  end

  test "a paper composite block over a stored number posts it back as main did" do
    # A paper block reads core's lists.
    long = "core:nc-paper-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Codelists.register("core", long, %{
        issue: "1",
        name: "Long",
        values:
          for(
            i <- 1..120,
            do: %{code: "L#{i}", translations: [%{language: "eng", label: "Long #{i}"}]}
          )
      })

    block = %{
      "id" => "c-meta",
      "type" => "composite",
      "fields" => [
        %{"name" => "code", "title" => "Code", "type" => "codelist", "codelistId" => long},
        %{"name" => "label", "title" => "Label", "type" => "string"}
      ],
      "value" => %{"code" => 7, "label" => "x"}
    }

    html =
      render_component(PaperFieldBlock, %{
        id: "paper-fb-c-meta",
        block: block,
        if_rev: 1
      })

    assert html =~ ~r/<input[^>]*name="code"[^>]*value="7"/
    refute html =~ "data-codelist-kept"

    # The form as the browser posts it, with `label` edited.
    params = %{"code" => "7", "label" => "y", "_target" => ["label"]}
    socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}}}

    {:ok, socket} =
      PaperFieldBlock.update(%{id: "paper-fb-c-meta", block: block, if_rev: 1}, socket)

    PaperFieldBlock.handle_event("inner-change", params, socket)

    assert_receive {:paper_op, %{"patch" => %{"value" => %{"code" => "7", "label" => "y"}}}}
  end

  # Review of #27482, round 2: a Portable Text custom block's dialog names its
  # fields `doc[__object].…`, and its save (`ObjectBlocks`) keeps a posted
  # value over a stored one. Its codelist is drawn as on main, so a stored
  # number survives an edit to another of the block's fields and Save.
  for surface <- [:studio, :desk] do
    test "#{surface}: a codelist in a Portable Text block's dialog keeps a stored number on another field's edit and Save",
         c do
      n = System.unique_integer([:positive])
      long = "onixedit:nc-pt-#{n}"

      for ns <- ["onixedit", "core"] do
        {:ok, _} =
          Codelists.register(ns, long, %{
            issue: "1",
            name: "Long",
            values:
              for(
                i <- 1..120,
                do: %{code: "L#{i}", translations: [%{language: "eng", label: "Long #{i}"}]}
              )
          })
      end

      block_type = "nc_blk_#{n}"
      type = "nc_pt_#{n}"

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => block_type,
            "kind" => "object",
            "title" => "Coded block",
            "fields" => [
              %{"name" => "label", "type" => "string"},
              %{"name" => "code", "title" => "Code", "type" => "codelist", "codelistId" => long}
            ]
          },
          @dataset
        )

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => type,
            "title" => "PT codes",
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "type" => "string"},
              %{"name" => "body", "type" => "richText"}
            ]
          },
          @dataset
        )

      para = %{
        "_key" => "p1",
        "_type" => "block",
        "style" => "normal",
        "markDefs" => [],
        "children" => [%{"_key" => "p1s", "_type" => "span", "text" => "Hello", "marks" => []}]
      }

      block = %{"_key" => "k1", "_type" => block_type, "label" => "x", "code" => 7}
      id = "nc-pt-#{n}"

      {:ok, _} =
        Content.create_document(
          type,
          %{"doc_id" => id, "title" => "T", "content" => %{"body" => [para, block]}},
          @dataset
        )

      path =
        case unquote(surface) do
          :studio -> "#{c.root}/#{type}/#{id}"
          :desk -> "#{c.root}/_desk/#{type};#{id}"
        end

      {:ok, view, _} = live(c.conn, path)
      if unquote(surface) == :desk, do: render_async(view, 5_000)

      BarkparkWeb.EditorPost.push(view, "pt-block-open", %{"field" => "body", "key" => "k1"})
      assert has_element?(view, "#bp-object-dialog-form-k1")

      view
      |> form("#bp-object-dialog-form-k1", %{"doc[__object].label" => "y"})
      |> render_change(%{"_target" => ["doc[__object].label"]})

      view
      |> form("#bp-object-dialog-form-k1", %{"doc[__object].label" => "y"})
      |> render_submit()

      {doc, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)
      saved = Enum.find(doc.content["body"], &(&1["_key"] == "k1"))
      assert saved["label"] == "y"
      assert saved["code"] == 7
    end
  end

  # task-06f9fe167ea290dc: the same dialog over a list short enough for a
  # select. It had no pick for a number and posted "", so an edit to `label`
  # and Save wrote "" over it.
  for surface <- [:studio, :desk], value <- [7, 9] do
    test "#{surface}: a short codelist in a Portable Text block's dialog keeps a stored #{value} on another field's edit and Save",
         c do
      n = System.unique_integer([:positive])
      list = "onixedit:nc-pts-#{n}"

      for ns <- ["onixedit", "core"] do
        {:ok, _} = Codelists.register(ns, list, %{issue: "1", name: "Short", values: sevens()})
      end

      {block_type, type, id} = {"nc_sblk_#{n}", "nc_spt_#{n}", "nc-spt-#{n}"}

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => block_type,
            "kind" => "object",
            "title" => "Coded block",
            "fields" => [
              %{"name" => "label", "type" => "string"},
              %{"name" => "code", "title" => "Code", "type" => "codelist", "codelistId" => list}
            ]
          },
          @dataset
        )

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => type,
            "title" => "PT codes",
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "type" => "string"},
              %{"name" => "body", "type" => "richText"}
            ]
          },
          @dataset
        )

      para = %{
        "_key" => "p1",
        "_type" => "block",
        "style" => "normal",
        "markDefs" => [],
        "children" => [%{"_key" => "p1s", "_type" => "span", "text" => "Hello", "marks" => []}]
      }

      block = %{"_key" => "k1", "_type" => block_type, "label" => "x", "code" => unquote(value)}

      {:ok, _} =
        Content.create_document(
          type,
          %{"doc_id" => id, "title" => "T", "content" => %{"body" => [para, block]}},
          @dataset
        )

      view = open(%{c | type: type}, unquote(surface), {:id, id})
      BarkparkWeb.EditorPost.push(view, "pt-block-open", %{"field" => "body", "key" => "k1"})

      view
      |> form("#bp-object-dialog-form-k1", %{"doc[__object].label" => "y"})
      |> render_change(%{"_target" => ["doc[__object].label"]})

      view |> form("#bp-object-dialog-form-k1") |> render_submit()

      {doc, _, _} = Content.fetch_doc_with_draft(type, id, @dataset)

      assert %{"label" => "y", "code" => unquote(value)} =
               Enum.find(doc.content["body"], &(&1["_key"] == "k1"))
    end
  end

  # A paper block writes what its form posts, so an edit to `label` stores the
  # number as its text ("7"), as over a long list. It posted "" before.
  test "a paper composite block's short codelist over a stored number posts the number's text" do
    list = "core:nc-paper-short-#{System.unique_integer([:positive])}"
    {:ok, _} = Codelists.register("core", list, %{issue: "1", name: "Short", values: sevens()})

    for value <- [7, 9] do
      block = %{
        "id" => "c-meta",
        "type" => "composite",
        "fields" => [
          %{"name" => "code", "title" => "Code", "type" => "codelist", "codelistId" => list}
        ],
        "value" => %{"code" => value}
      }

      html = render_component(PaperFieldBlock, %{id: "paper-fb-c-meta", block: block, if_rev: 1})

      assert html
             |> LazyHTML.from_fragment()
             |> LazyHTML.query(~s(select[name="code"] option[selected]))
             |> LazyHTML.attribute("value") == [to_string(value)]
    end
  end

  defp sevens,
    do: for(i <- 7..8, do: %{code: "#{i}", translations: [%{language: "eng", label: "No #{i}"}]})
end
