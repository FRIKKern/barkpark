defmodule BarkparkWeb.Studio.ArrayOpUnreadableIndexTest do
  @moduledoc """
  A Remove or a move whose row index is missing or not a whole number
  ("x", "1abc") acts on no row. `Shared.parse_idx/1` read such an index as
  row 0 (or "1abc" as row 1), so a stale press removed a row nobody chose:
  in the document's form when the press sent no `_key`, and in a rich text
  block's dialog (`object-dialog-array-op`), which sends none.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  @dataset "production"

  setup %{conn: conn}, do: setup_doc(conn)

  @row %{
    "type" => "composite",
    "name" => "row",
    "title" => "Row",
    "fields" => [%{"name" => "note", "title" => "Note", "type" => "string"}]
  }

  @rows Enum.map(~w(r1 r2 r3), &%{"_type" => "row", "_key" => &1, "note" => "n" <> &1})

  @unreadable [
    {"no index", %{}},
    {"index x", %{"index" => "x"}},
    {"index 1abc", %{"index" => "1abc"}}
  ]

  defp keys(rows), do: Enum.map(rows || [], & &1["_key"])

  defp tab(c) do
    {:ok, view, _html} = live(c.conn, "#{c.root}/#{c.type}/#{c.id}", on_error: :warn)
    render_async(view, 5_000)
    view
  end

  # The document's form: a list of three keyed rows.
  defp form_doc(c) do
    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => @row}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        @dataset
      )

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => @rows}},
        @dataset
      )

    view = tab(c)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp remove(view, extra),
    do:
      EditorPost.press(
        view,
        "array_op",
        Map.merge(%{"action" => "remove_row", "field" => "rows", "path" => "doc[rows]"}, extra)
      )

  # A rich text block whose dialog holds a list of three keyed rows.
  defp dialog(c) do
    n = System.unique_integer([:positive])
    block_type = "unread_blk_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => block_type,
          "kind" => "object",
          "title" => "Rows block",
          "fields" => [
            %{"name" => "label", "type" => "string"},
            %{"name" => "items", "title" => "Items", "type" => "arrayOf", "of" => @row}
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "Rows block doc",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "body", "type" => "richText"}
          ]
        },
        @dataset
      )

    rows_block = %{"_key" => "k1", "_type" => block_type, "label" => "x", "items" => @rows}

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => "T0",
          "content" => %{"body" => [block("p1", "Hello"), rows_block]}
        },
        @dataset
      )

    view = tab(c)
    BarkparkWeb.EditorPost.push(view, "pt-block-open", %{"field" => "body", "key" => "k1"})
    assert has_element?(view, "#bp-object-dialog-form-k1")
    view
  end

  defp dialog_op(view, extra) do
    params = Map.merge(%{"action" => "remove_row", "path" => "doc[__object][items]"}, extra)

    BarkparkWeb.EditorPost.press(view, "object-dialog-array-op", params)
    keys(:sys.get_state(view.pid).socket.assigns.object_dialog.value["items"])
  end

  for {name, extra} <- @unreadable do
    @extra extra

    test "the document's form: remove_row with #{name} and no key leaves all three rows", c do
      view = form_doc(c)
      remove(view, @extra)
      _ = render(view)
      assert keys(stored(c)["rows"]) == ~w(r1 r2 r3)
    end

    test "a block's dialog: remove_row with #{name} leaves all three rows", c do
      assert c |> dialog() |> dialog_op(@extra) == ~w(r1 r2 r3)
    end
  end

  # Controls: a readable index still removes its row.
  test "the document's form: remove_row with index 1 removes r2", c do
    view = form_doc(c)
    remove(view, %{"index" => "1"})
    assert eventually(fn -> keys(stored(c)["rows"]) == ~w(r1 r3) end)
  end

  test "a block's dialog: remove_row with index 1 removes r2", c do
    assert c |> dialog() |> dialog_op(%{"index" => "1"}) == ~w(r1 r3)
  end
end
