defmodule BarkparkWeb.Studio.ArrayOpUnreadableIndexTest do
  @moduledoc """
  A Remove press whose row index is missing or not a whole number ("x",
  "1abc") names no row. It used to be read as row 0 (or "1abc" as row 1),
  so a stale press removed a row the editor never chose. The list now stays
  as it is: in the document form (`array_op`) and in the rich text object
  dialog (`object-dialog-array-op`).
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.Handlers.ObjectBlocks
  alias BarkparkWeb.Studio.StudioLive.Shared

  @moduletag :studio_live

  @row %{
    "type" => "composite",
    "name" => "row",
    "title" => "Row",
    "fields" => [%{"name" => "note", "title" => "Note", "type" => "string"}]
  }

  @unreadable [
    {"no index", %{}},
    {"index x", %{"index" => "x"}},
    {"index 1abc", %{"index" => "1abc"}}
  ]

  defp row(key), do: %{"_type" => "row", "_key" => key, "note" => "n" <> key}

  test "parse_idx reads a whole number and nothing else" do
    assert Shared.parse_idx("2") == 2
    assert Shared.parse_idx(2) == 2
    assert Shared.parse_idx("x") == nil
    assert Shared.parse_idx("1abc") == nil
    assert Shared.parse_idx(nil) == nil
  end

  describe "the document form" do
    setup %{conn: conn}, do: setup_doc(conn)

    defp open_rows(c) do
      fields = [
        %{"name" => "title", "title" => "Title", "type" => "string"},
        %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => [@row]}
      ]

      {:ok, _} =
        Content.upsert_schema(
          %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
          "production"
        )

      {:ok, _} =
        Content.upsert_document(
          c.type,
          %{
            "doc_id" => "drafts." <> c.id,
            "title" => "T0",
            "content" => %{"rows" => Enum.map(~w(r1 r2 r3), &row/1)}
          },
          "production"
        )

      {:ok, view, _html} = live(c.conn, "#{c.root}/#{c.type}/#{c.id}", on_error: :warn)
      render_async(view, 5_000)
      assert eventually(fn -> has_element?(view, "#editor-form") end)
      view
    end

    defp op(view, action, extra) do
      EditorPost.press(
        view,
        "array_op",
        Map.merge(%{"action" => action, "field" => "rows", "path" => "doc[rows]"}, extra)
      )
    end

    defp keys(c), do: for(r <- stored(c)["rows"] || [], do: r["_key"])

    for {name, extra} <- @unreadable do
      @extra extra

      test "remove_row with #{name} and no key leaves all three rows", c do
        view = open_rows(c)
        op(view, "remove_row", @extra)
        # A readable press after it: the list is written, and shows the first did nothing.
        op(view, "move_up", %{"index" => "1"})
        assert eventually(fn -> keys(c) == ~w(r2 r1 r3) end), inspect(keys(c))
      end
    end
  end

  describe "the rich text object dialog" do
    defp dialog_socket(rows) do
      dialog = %{
        value: %{"items" => rows},
        member_raw: %{
          "fields" => [
            %{"name" => "items", "title" => "Items", "type" => "arrayOf", "of" => [@row]}
          ]
        }
      }

      %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, object_dialog: dialog}}
    end

    defp dialog_keys(socket),
      do: Enum.map(socket.assigns.object_dialog.value["items"], & &1["_key"])

    for {name, extra} <- @unreadable do
      @extra extra

      test "remove_row with #{name} leaves all three rows" do
        socket = dialog_socket(Enum.map(~w(r1 r2 r3), &row/1))
        params = Map.merge(%{"action" => "remove_row", "path" => "doc[__object].items"}, @extra)
        {:noreply, socket} = ObjectBlocks.array_op(params, socket)
        assert dialog_keys(socket) == ~w(r1 r2 r3)
      end
    end

    test "control: remove_row with index 1 removes the second row" do
      socket = dialog_socket(Enum.map(~w(r1 r2 r3), &row/1))
      params = %{"action" => "remove_row", "path" => "doc[__object].items", "index" => "1"}
      {:noreply, socket} = ObjectBlocks.array_op(params, socket)
      assert dialog_keys(socket) == ~w(r1 r3)
    end
  end
end
