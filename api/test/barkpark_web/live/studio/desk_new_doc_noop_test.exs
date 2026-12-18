defmodule BarkparkWeb.Studio.DeskNewDocNoopTest do
  @moduledoc """
  #26972, after J18 on the desk (`Desk.NewDoc`, #26970): a new document is
  stored by its first real change, and by nothing else. Every write press
  on the new-document URL needs a change before it stores a row: the object
  dialog's Save with nothing touched, an image cleared that held no image,
  a Remove or a move on a list with no row there, Generate on a slug with
  no title to make it from, and a block opened with the body as it was
  drawn. Each stored-row
  check reads the rows back from the database.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.PortableText
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost

  @dataset "production"
  @uuid "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
  @quote "c0ffee00nd02"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    object = "ndquote#{n}"
    type = "nd_noop_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => object,
          "kind" => "object",
          "title" => "Quote",
          "fields" => [%{"name" => "quote", "type" => "text"}]
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "New doc articles",
          "visibility" => "public",
          "initial_values" => %{"body" => body(object)},
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "slug",
              "title" => "Slug",
              "type" => "slug",
              "options" => %{"source" => "title"}
            },
            %{"name" => "cover", "title" => "Cover", "type" => "image"},
            %{
              "name" => "tags",
              "title" => "Tags",
              "type" => "array",
              "of" => [%{"type" => "string"}]
            },
            %{
              "name" => "links",
              "title" => "Links",
              "type" => "array",
              "of" => [
                %{
                  "type" => "object",
                  "name" => "link",
                  "fields" => [%{"name" => "label", "type" => "string"}]
                }
              ]
            },
            %{
              "name" => "body",
              "title" => "Body",
              "type" => "richText",
              "blocks" => %{"of" => [%{"name" => object}]}
            }
          ]
        },
        @dataset
      )

    raw = "nd-noop-token-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Auth.create_token(raw, "nd-noop", @dataset, ~w(read write admin), ws.id)
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     type: type,
     object: object}
  end

  # A paragraph and a quote block: the body every new document starts with.
  defp body(object) do
    [
      %{
        "_key" => "c0ffee00nd01",
        "_type" => "block",
        "style" => "normal",
        "markDefs" => [],
        "children" => [
          %{"_key" => "c0ffee00nd01s0", "_type" => "span", "text" => "Opening", "marks" => []}
        ]
      },
      %{"_key" => @quote, "_type" => object, "quote" => "Said at the start"}
    ]
  end

  defp settle(view), do: render_async(view, 5_000)

  defp poll(view, fun, tries \\ 50) do
    settle(view)

    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && poll(view, fun, tries - 1)
    end
  end

  defp editing?(view), do: has_element?(view, "[data-pane-editing] #editor-form")

  defp rows(type),
    do: Repo.all(from d in Content.Document, where: d.type == ^type, select: d.doc_id)

  defp dialog(view), do: :sys.get_state(view.pid).socket.assigns[:object_dialog]

  # The list's Create new, then the new document open in the editor.
  defp new_doc(c) do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type}")
    settle(view)
    params = %{"type" => c.type, "template" => c.type, "desk-pane" => "1"}
    render_click(view, "new-document", params)
    landed = assert_patch(view, 2_000)
    assert poll(view, fn -> editing?(view) end), "the new document never opened in the editor"
    [id] = Regex.run(~r/;(#{@uuid}),/, landed, capture: :all_but_first)
    assert rows(c.type) == []
    {view, id}
  end

  defp open_quote(view) do
    EditorPost.press(view, "pt-block-open", %{"field" => "body", "key" => @quote})
    assert %{kind: :block, key: @quote} = dialog(view)
  end

  describe "a press that changes nothing stores nothing" do
    test "the object dialog's Save with nothing touched", c do
      {view, id} = new_doc(c)
      open_quote(view)

      # The dialog's form as it was drawn, posted by its Save button.
      EditorPost.press(view, "object-dialog-save", %{
        "doc[__object].quote" => "Said at the start"
      })

      settle(view)
      assert rows(c.type) == [], "stored #{inspect(rows(c.type))}"
      assert dialog(view) == nil
      assert {nil, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)

      # The bare Save, with no form fields at all.
      open_quote(view)
      EditorPost.press(view, "object-dialog-save")
      settle(view)
      assert rows(c.type) == [], "stored #{inspect(rows(c.type))}"
    end

    test "clearing the image field that holds no image", c do
      {view, id} = new_doc(c)

      # The picker's clear empties its hidden input; the form posts it.
      EditorPost.change(view, %{
        "doc" => %{"cover" => ""},
        "_bp_drawn" => %{"cover" => ""},
        "_target" => ["doc", "cover"]
      })

      settle(view)
      assert rows(c.type) == [], "stored #{inspect(rows(c.type))}"

      # The old picker's Clear, by name, as it was pressed before #28174.
      EditorPost.press(view, "clear-image", %{"field" => "cover"})
      settle(view)
      assert rows(c.type) == [], "stored #{inspect(rows(c.type))}"
      assert {nil, _, _} = Content.fetch_doc_with_draft(c.type, id, @dataset)
    end

    test "Remove and Move up on a list with no row there", c do
      {view, _id} = new_doc(c)

      for action <- ~w(remove_row move_up move_down) do
        EditorPost.press(view, "array_op", %{
          "action" => action,
          "path" => "doc[tags]",
          "index" => "0"
        })

        settle(view)
        assert rows(c.type) == [], "#{action} stored #{inspect(rows(c.type))}"
      end
    end

    test "Generate on a slug with no title to make it from", c do
      {view, _id} = new_doc(c)
      EditorPost.press(view, "slug-generate", %{"field" => "slug"})
      settle(view)
      assert rows(c.type) == [], "stored #{inspect(rows(c.type))}"
    end

    test "opening a block with the body as it was drawn", c do
      {view, _id} = new_doc(c)

      EditorPost.press(view, "pt-block-open", %{
        "field" => "body",
        "key" => @quote,
        "html" => PortableText.to_html(body(c.object))
      })

      settle(view)
      assert %{key: @quote} = dialog(view)
      assert rows(c.type) == [], "stored #{inspect(rows(c.type))}"
    end
  end

  describe "a real change still stores the new document" do
    test "Add item on a list of objects stores one row with the new item", c do
      {view, id} = new_doc(c)

      EditorPost.press(view, "array_op", %{
        "action" => "add_row",
        "path" => "doc[links]",
        "member" => "link"
      })

      settle(view)
      assert rows(c.type) == ["drafts." <> id]
      {:ok, stored} = Content.get_document("drafts." <> id, c.type, @dataset)
      assert [%{"_type" => "link"}] = stored.content["links"]
    end

    test "a Save of the object dialog with an edit stores one row with it", c do
      {view, id} = new_doc(c)
      open_quote(view)

      EditorPost.press(view, "object-dialog-save", %{
        "doc[__object].quote" => "Said anew",
        "_target" => ["doc[__object].quote"]
      })

      settle(view)
      assert rows(c.type) == ["drafts." <> id]
      {:ok, stored} = Content.get_document("drafts." <> id, c.type, @dataset)

      assert %{"quote" => "Said anew"} =
               Enum.find(stored.content["body"], &(&1["_key"] == @quote))
    end
  end
end
