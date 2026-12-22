defmodule BarkparkWeb.Studio.RowsDrawnAsJsonTest do
  @moduledoc """
  A list row whose kind has no input of its own is drawn in a one-line text box,
  a list or an object as its JSON. It stays as it is stored when another field
  is saved. The save read that JSON as the row's new words: a rich text became
  its own JSON, once more at each save, and grew without end.
  """
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.ObjectRichText
  import Phoenix.LiveViewTest

  alias Barkpark.Content
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  @block %{
    "_type" => "block",
    "_key" => "w",
    "style" => "normal",
    "markDefs" => [],
    "children" => [
      %{"_type" => "span", "_key" => "s", "text" => "\"a\" <b> & æ\nnext", "marks" => []}
    ]
  }
  @picture %{"_type" => "pic", "_key" => "p", "caption" => "Picture"}
  @rich %{"type" => "richText"}

  # Each kind of list: its `of`, and its rows as they are stored.
  @kinds [
    {"rich texts", @rich, [[@block, @picture], [@picture], []]},
    {"named rich texts", [Map.put(@rich, "name", "story")], [[@block, @picture], [@picture]]},
    {"rich texts as HTML", @rich, ["<p>one\ntwo</p>", "<p>three</p>", ""]},
    {"blocks", @rich, [@block, @picture]},
    {"strings", %{"type" => "string"}, [%{"en" => "Hi", "n" => 1}, ["a", "b"], "plain"]},
    {"texts", %{"type" => "text"}, [%{"en" => "Hi", "more" => %{"a" => nil}}, "two lines"]},
    {"numbers", %{"type" => "number"}, [%{"value" => 2.5}, 1]},
    {"addresses", %{"type" => "url"}, [%{"href" => "https://example.com/b"}, "https://a.test"]}
  ]

  setup do
    was = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, was) end)
  end

  # The list at the top, in an object, in a list and in a list's object.
  defp open(conn, view, of, rows) do
    c = setup_doc(conn)
    list = &%{"name" => &1, "title" => &1, "type" => "arrayOf", "of" => &2}
    object = &%{"name" => &1, "title" => &1, "type" => "composite", "fields" => &2}
    inner = list.("inner", of)

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{"name" => "note", "title" => "Note", "type" => "string"},
      list.("rows", of),
      object.("object", [inner]),
      list.("lists", %{"type" => "arrayOf", "of" => of}),
      list.("objects", object.("item", [inner]))
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )

    content = %{
      "note" => "a",
      "rows" => rows,
      "object" => %{"inner" => rows},
      "lists" => [rows],
      "objects" => [%{"_key" => "o", "_type" => "item", "inner" => rows}]
    }

    attrs = %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => content}
    {:ok, _} = Content.upsert_document(c.type, attrs, "production")

    path =
      if view == :desk,
        do: "#{c.root}/_desk/#{c.type};#{c.id}",
        else: "#{c.root}/#{c.type}/#{c.id}"

    {:ok, page, _html} = live(c.conn, path, on_error: :warn)
    render_async(page, 5_000)
    assert eventually(fn -> has_element?(page, "#editor-form") end)
    {c, page, stored(c)}
  end

  defp type_in(page, doc), do: page |> form("#editor-form") |> render_change(%{"doc" => doc})

  # Another field saved three times changes nothing else.
  defp only_notes_change(c, page, was) do
    for note <- ["b", "c", "d"] do
      type_in(page, %{"note" => note})
      assert stored(c) == %{was | "note" => note}
    end
  end

  for view <- [:desk, :classic], writes <- [false, true] do
    @view view
    @writes writes

    for {kind, of, rows} <- @kinds do
      @of of
      @rows rows

      test "#{view}, canonical writes #{writes}: a list of #{kind} stays as stored", %{conn: conn} do
        Application.put_env(:barkpark, :canonical_shape_writes, @writes)
        {c, page, was} = open(conn, @view, @of, @rows)
        assert was["rows"] == @rows
        only_notes_change(c, page, was)
      end
    end

    # A one-line box holds no line break, so a browser posts the HTML without it.
    test "#{view}, canonical writes #{writes}: HTML posted without its line break is untouched",
         %{conn: conn} do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      {c, page, was} = open(conn, @view, @rich, ["<p>one\ntwo</p>"])
      type_in(page, %{"note" => "b", "rows" => %{"0" => "<p>onetwo</p>"}})
      assert stored(c) == %{was | "note" => "b"}
    end

    test "#{view}, canonical writes #{writes}: typing in such a row is an edit of it alone",
         %{conn: conn} do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)

      for {kind, words} <- [{"strings", & &1}, {"rich texts", &typed/1}] do
        {_, of, [_, other | _] = rows} = List.keyfind(@kinds, kind, 0)
        {c, page, was} = open(conn, @view, of, rows)

        type_in(page, %{"rows" => %{"0" => "typed"}})
        [row | rest] = stored(c)["rows"]
        assert words.(row) == "typed"
        assert hd(rest) == other
        assert Map.delete(stored(c), "rows") == Map.delete(was, "rows")
        only_notes_change(c, page, stored(c))
      end
    end

    test "#{view}, canonical writes #{writes}: the rows left after a Remove stay as stored",
         %{conn: conn} do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)

      # With canonical writes, a Remove makes blocks of the HTML rows left.
      kinds = if @writes, do: List.keydelete(@kinds, "rich texts as HTML", 0), else: @kinds

      for {kind, of, [_first | rest] = rows} <- kinds do
        {c, page, was} = open(conn, @view, of, rows)

        EditorPost.press(page, "array_op", %{
          "action" => "remove_row",
          "field" => "rows",
          "path" => "doc[rows]",
          "index" => "0"
        })

        assert eventually(fn -> stored(c)["rows"] == rest end), inspect({kind, stored(c)["rows"]})
        only_notes_change(c, page, %{was | "rows" => rest})
      end
    end
  end

  defp typed([%{"_type" => "block", "children" => spans}]), do: Enum.map_join(spans, & &1["text"])
  defp typed(html), do: html
end
