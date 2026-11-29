defmodule BarkparkWeb.Studio.RemoveRowByKeyTest do
  @moduledoc """
  task-76af545f9570d19e (#29412 review, F1). A clicks Remove on a keyed
  row before A's page draws B's insert or removal, which A's socket has
  heard. The press carried the old index: after B's insert at the top,
  the row now at that index was removed in place of A's; after B's
  removal, the index was past the end and nothing was removed, with no
  word. Remove now names its row by `_key` too.

  Each press is the one A's page drew: the index and key on the Remove
  control of the row A clicks, read from the page before B's save.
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
      "fields" => [
        %{"name" => "rt", "title" => "rt", "type" => "richText"},
        %{"name" => "note", "title" => "Note", "type" => "string"}
      ]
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

  defp row(key),
    do: %{"_type" => "row", "_key" => key, "rt" => [block("b" <> key, key)], "note" => "n" <> key}

  defp store(c, keys) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{
          "doc_id" => "drafts." <> c.id,
          "title" => "T0",
          "content" => %{"rows" => Enum.map(keys, &row/1)}
        },
        "production"
      )
  end

  defp tab(c, surface) do
    path =
      case surface do
        :desk -> "#{c.root}/_desk/#{c.type};#{c.id}"
        :studio -> "#{c.root}/#{c.type}/#{c.id}"
      end

    {:ok, view, _html} = live(c.conn, path, on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp keys(c), do: for(r <- stored(c)["rows"] || [], do: r["_key"])
  defp form_keys(a), do: for(r <- form(a)["rows"] || [], do: r["_key"])

  # The page's Remove controls for `doc[rows]`, in row order: the params
  # each sends.
  defp removes(a), do: controls(a, "remove_row")

  defp controls(a, action) do
    a
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s([phx-value-action="#{action}"][phx-value-path="doc[rows]"]))
    |> Enum.map(fn node ->
      for attr <- ~w(action field path index key),
          [v] <- [LazyHTML.attribute(node, "phx-value-" <> attr)],
          into: %{},
          do: {attr, v}
    end)
  end

  defp press(a, params), do: EditorPost.press(a, "array_op", params)

  # A's page draws r1 r2 r3; B saves `b_keys` and A's socket hears it; A's
  # page still sends the press it drew for row `at`.
  defp run(c, surface, b_keys, at) do
    store(c, ~w(r1 r2 r3))
    a = tab(c, surface)
    drawn = removes(a)
    assert length(drawn) == 3, "the page draws a Remove per row: #{inspect(drawn)}"
    clicked = Enum.at(drawn, at)

    if b_keys do
      store(c, b_keys)
      assert eventually(fn -> form_keys(a) == b_keys end)
    end

    press(a, clicked)
    assert eventually(fn -> keys(c) != (b_keys || ~w(r1 r2 r3)) end)
    {a, clicked}
  end

  for shape <- [:list, :map], surface <- [:desk, :studio] do
    @surface surface

    @tag shape: shape
    test "#{shape}-of #{surface}: B inserts r4 at the top; A's Remove on r3 removes r3", c do
      {_a, clicked} = run(c, @surface, ~w(r4 r1 r2 r3), 2)
      assert clicked["key"] == "r3", "the Remove control names its row: #{inspect(clicked)}"
      # Before: r4 r1 r3, r2 removed in r3's place.
      assert keys(c) == ~w(r4 r1 r2)
    end

    @tag shape: shape
    test "#{shape}-of #{surface}: B removes r1; A's Remove on r3 removes r3", c do
      run(c, @surface, ~w(r2 r3), 2)
      # Before: r2 r3, nothing removed (the old index past the end).
      assert keys(c) == ~w(r2)
    end

    @tag shape: shape
    test "#{shape}-of #{surface} control: nobody else saves; A's Remove on r2 removes r2", c do
      run(c, @surface, nil, 1)
      assert keys(c) == ~w(r1 r3)
    end

    @tag shape: shape
    test "#{shape}-of #{surface} control: B removed r3 already; A's Remove on r3 removes nothing more",
         c do
      store(c, ~w(r1 r2 r3))
      a = tab(c, @surface)
      clicked = Enum.at(removes(a), 2)
      store(c, ~w(r1 r2))
      assert eventually(fn -> form_keys(a) == ~w(r1 r2) end)
      press(a, clicked)
      _ = render(a)
      assert keys(c) == ~w(r1 r2)
      assert form_keys(a) == ~w(r1 r2)
    end
  end

  # task-d6daa074e9d0c257: a move goes by the click's index the same way.
  # The ▲/▼ controls are drawn for a list of members; one member as a map
  # reorders by drag.
  for surface <- [:desk, :studio] do
    @surface surface
    @tag shape: :list
    test "list-of #{surface}: B inserts r4 at the top; A's move up on r3 moves r3", c do
      store(c, ~w(r1 r2 r3))
      a = tab(c, @surface)
      clicked = Enum.at(controls(a, "move_up"), 2)
      assert clicked["key"] == "r3", "the move control names its row: #{inspect(clicked)}"
      store(c, ~w(r4 r1 r2 r3))
      assert eventually(fn -> form_keys(a) == ~w(r4 r1 r2 r3) end)
      press(a, clicked)
      # Before: r4 r2 r1 r3, r2 moved up in r3's place.
      assert eventually(fn -> keys(c) == ~w(r4 r1 r3 r2) end), inspect(keys(c))
    end

    @tag shape: :list
    test "list-of #{surface}: B removes r1; A's move down on r1's neighbour r2 moves r2", c do
      store(c, ~w(r1 r2 r3))
      a = tab(c, @surface)
      clicked = Enum.at(controls(a, "move_down"), 1)
      store(c, ~w(r2 r3))
      assert eventually(fn -> form_keys(a) == ~w(r2 r3) end)
      press(a, clicked)
      # Before: r2 r3, nothing moved (index 1 is the last row now).
      assert eventually(fn -> keys(c) == ~w(r3 r2) end), inspect(keys(c))
    end

    @tag shape: :list
    test "list-of #{surface} control: nobody else saves; A's move up on r2 moves r2", c do
      store(c, ~w(r1 r2 r3))
      a = tab(c, @surface)
      press(a, Enum.at(controls(a, "move_up"), 1))
      assert eventually(fn -> keys(c) == ~w(r2 r1 r3) end), inspect(keys(c))
    end
  end
end
