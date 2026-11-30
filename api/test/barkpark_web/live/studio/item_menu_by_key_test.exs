defmodule BarkparkWeb.Studio.ItemMenuByKeyTest do
  @moduledoc """
  task-5511cbc0ab5e6011, the siblings of task-76af545f9570d19e and
  task-d6daa074e9d0c257 (#29442). The desk item menu's Duplicate, Add item
  before and Add item after, and the drag handle's drop, went by the
  click's index. A press sent before A's page drew B's insert or removal,
  which A's socket had heard, acted on the keyed row now at that index: a
  neighbour was copied, the new item went next to another row, the wrong
  row moved. They name the row by `_key` now, as Remove and the moves do.

  Each press is the one A's page drew, read before B's save: the menu
  item's params, or the drop `bp-desk-array-menu.js` builds from the
  handle and the rows it drew.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  setup %{conn: conn} = ctx do
    c = setup_doc(conn)

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [%{"name" => "note", "title" => "Note", "type" => "string"}]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{
        "name" => "rows",
        "title" => "Rows",
        "type" => "arrayOf",
        "of" => if(ctx[:shape] == :map, do: row, else: [row])
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp row(key), do: %{"_type" => "row", "_key" => key, "note" => "n" <> key}

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => "T0",
          "content" => %{"rows" => Enum.map(rows, &if(is_binary(&1), do: row(&1), else: &1))}
        },
        "production"
      )
  end

  defp tab(c) do
    {:ok, view, _html} = live(c.conn, "#{c.root}/_desk/#{c.type};#{c.id}", on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp notes(c), do: for(r <- stored(c)["rows"] || [], do: r["note"])
  defp form_notes(a), do: for(r <- form(a)["rows"] || [], do: r["note"])

  defp html(a), do: a |> render() |> LazyHTML.from_fragment()

  # The menu items `item` (`data-desk-item-action`) for `doc[rows]`, in row
  # order: the params each sends.
  defp controls(a, item) do
    a
    |> html()
    |> LazyHTML.query(~s([data-desk-item-action="#{item}"][phx-value-path="doc[rows]"]))
    |> Enum.map(fn node ->
      for attr <- ~w(action field path index key place open),
          [v] <- [LazyHTML.attribute(node, "phx-value-" <> attr)],
          into: %{},
          do: {attr, v}
    end)
  end

  # The drop bp-desk-array-menu.js sends for a drag of row `from` to `to`,
  # as the page drew them: the handle's move attributes, and the key of the
  # row the item lands next to.
  defp drop(a, from, to) do
    doc = html(a)
    handles = doc |> LazyHTML.query(~s([data-desk-item-handle][data-move-path="doc[rows]"]))
    rows = doc |> LazyHTML.query(~s(li[data-row-key]))
    h = Enum.at(handles, from)
    attr = fn node, name -> List.first(LazyHTML.attribute(node, name)) end

    %{
      "action" => "move_row",
      "field" => attr.(h, "data-move-field"),
      "path" => attr.(h, "data-move-path"),
      "index" => to_string(from),
      "to" => to_string(to),
      "key" => attr.(h, "data-move-key"),
      "to_key" => attr.(Enum.at(rows, to), "data-row-key")
    }
    |> Map.reject(fn {_k, v} -> is_nil(v) end)
  end

  defp press(a, params), do: EditorPost.press(a, "array_op", params)

  # A's page draws `rows`; B saves `b_rows` and A's socket hears it; A's
  # page still sends the press it drew.
  defp after_b(c, a, b_rows) do
    store(c, b_rows)
    want = for r <- b_rows, do: if(is_binary(r), do: "n" <> r, else: r["note"])
    assert eventually(fn -> form_notes(a) == want end)
  end

  # The desk draws an array of one composite member (`of` a map) as items
  # with this menu and handle; a list of members, and the old Studio, keep
  # their rows (Remove and the moves: `RemoveRowByKeyTest`).
  for shape <- [:map] do
    @tag shape: shape
    test "#{shape}-of: B inserts r4 at the top; A's Duplicate on r2 copies r2", c do
      store(c, ~w(r1 r2 r3))
      a = tab(c)
      clicked = Enum.at(controls(a, "duplicate"), 1)
      after_b(c, a, ~w(r4 r1 r2 r3))
      press(a, clicked)
      # Before: r1 was copied, the row at index 1 now.
      assert eventually(fn -> notes(c) == ~w(nr4 nr1 nr2 nr2 nr3) end), inspect(notes(c))
    end

    @tag shape: shape
    test "#{shape}-of: B removes r1; A's Duplicate on r3 copies r3", c do
      store(c, ~w(r1 r2 r3))
      a = tab(c)
      clicked = Enum.at(controls(a, "duplicate"), 2)
      after_b(c, a, ~w(r2 r3))
      press(a, clicked)
      # Before: index 2 is past the end, nothing copied.
      assert eventually(fn -> notes(c) == ~w(nr2 nr3 nr3) end), inspect(notes(c))
    end

    @tag shape: shape
    test "#{shape}-of: B inserts r4 at the top; A's Add item before r2 adds it before r2", c do
      store(c, ~w(r1 r2 r3))
      a = tab(c)
      clicked = Enum.at(controls(a, "add-before"), 1)
      after_b(c, a, ~w(r4 r1 r2 r3))
      press(a, clicked)
      # Before: the new item went before r1.
      assert eventually(fn -> length(notes(c)) == 5 end)
      assert Enum.map(stored(c)["rows"], & &1["_key"]) |> Enum.take(2) == ~w(r4 r1)
      assert Enum.at(notes(c), 3) == "nr2", inspect(notes(c))
    end

    @tag shape: shape
    test "#{shape}-of: B inserts r4 at the top; A's Add item after r2 adds it after r2", c do
      store(c, ~w(r1 r2 r3))
      a = tab(c)
      clicked = Enum.at(controls(a, "add-after"), 1)
      after_b(c, a, ~w(r4 r1 r2 r3))
      press(a, clicked)
      # Before: the new item went after r1.
      assert eventually(fn -> length(notes(c)) == 5 end)
      keys = Enum.map(stored(c)["rows"], & &1["_key"])
      assert Enum.take(keys, 3) == ~w(r4 r1 r2) and Enum.at(keys, 4) == "r3", inspect(keys)
    end

    @tag shape: shape
    test "#{shape}-of: B inserts r4 at the top; A drags r1 below r3: r1 lands below r3", c do
      store(c, ~w(r1 r2 r3))
      a = tab(c)
      pressed = drop(a, 0, 2)
      after_b(c, a, ~w(r4 r1 r2 r3))
      press(a, pressed)
      # Before: r4 moved to index 2 (r1 r2 r4 r3).
      assert eventually(fn -> notes(c) == ~w(nr4 nr2 nr3 nr1) end), inspect(notes(c))
    end

    @tag shape: shape
    test "#{shape}-of: B inserts r4 at the top; A drags r3 above r2: r3 lands above r2", c do
      store(c, ~w(r1 r2 r3))
      a = tab(c)
      pressed = drop(a, 2, 1)
      after_b(c, a, ~w(r4 r1 r2 r3))
      press(a, pressed)
      # Before: r2 moved above r1 (r4 r2 r1 r3).
      assert eventually(fn -> notes(c) == ~w(nr4 nr1 nr3 nr2) end), inspect(notes(c))
    end

    @tag shape: shape
    test "#{shape}-of control: nobody else saves; Duplicate, Add item after and a drag act on the row pressed",
         c do
      store(c, ~w(r1 r2 r3))
      a = tab(c)
      press(a, Enum.at(controls(a, "duplicate"), 0))
      assert eventually(fn -> notes(c) == ~w(nr1 nr1 nr2 nr3) end), inspect(notes(c))
      press(a, Enum.at(controls(a, "add-after"), 3))
      assert eventually(fn -> length(notes(c)) == 5 end)
      assert Enum.take(notes(c), 4) == ~w(nr1 nr1 nr2 nr3)
      press(a, drop(a, 2, 0))

      assert eventually(fn -> Enum.take(notes(c), 4) == ~w(nr2 nr1 nr1 nr3) end),
             inspect(notes(c))

      # Each press names its row by `_key`.
      assert Enum.at(controls(a, "duplicate"), 0)["key"] == "r2"
      assert Enum.at(controls(a, "add-before"), 0)["key"] == "r2"
      assert %{"key" => "r2", "place" => "after"} = Enum.at(controls(a, "add-after"), 0)
      assert %{"key" => "r2", "to_key" => _} = drop(a, 0, 1)
    end
  end

  # Rows with no `_key` name no one row: the index, as before.
  @tag shape: :map
  test "keyless rows: Duplicate goes by the index, as before", c do
    store(c, [%{"_type" => "row", "note" => "a"}, %{"_type" => "row", "note" => "b"}])
    a = tab(c)
    clicked = Enum.at(controls(a, "duplicate"), 1)
    refute Map.has_key?(clicked, "key")
    press(a, clicked)
    assert eventually(fn -> notes(c) == ~w(a b b) end), inspect(notes(c))
  end
end
