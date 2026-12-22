defmodule BarkparkWeb.Studio.RowsDrawnAsJson.Halt do
  @moduledoc false
  # A before_save hook that refuses a document with "FAIL" in it.
  def lifecycle_hooks, do: %{before_save: [&__MODULE__.halt/1]}

  def halt(%{doc: doc}) do
    if inspect(doc, limit: :infinity, printable_limit: :infinity) =~ "FAIL",
      do: {:halt, "forced by the test"},
      else: :ok
  end

  def halt(_), do: :ok
end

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
  alias Barkpark.Content.Forms.TextBoxRows
  alias Barkpark.Content.PortableText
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

  @slug %{"_type" => "slug", "current" => "hello", "_key" => "k"}
  @file_row %{"url" => "/a.pdf", "size" => 2.5, "more" => [nil, %{"a" => "b"}]}

  # Each kind of list that is drawn in text boxes: its `of`, its rows as they
  # are stored.
  @kinds [
    {"rich texts", @rich, [[@block, @picture], [@picture], []]},
    {"blocks", @rich, [@block, @picture]},
    {"rich texts as HTML", @rich, ["<p>one\ntwo</p>", "<p>three</p>", ""]},
    {"slugs", %{"type" => "slug"}, [@slug, %{"_type" => "slug", "current" => "b"}]},
    {"files", %{"type" => "file"}, [@file_row, %{"url" => "/b.pdf"}]}
  ]

  test "a list of choices is not drawn in text boxes" do
    choices = %{"type" => "select", "options" => ["a", "b"]}
    list = &%{"name" => "list", "type" => "arrayOf", "of" => &1}
    refute TextBoxRows.in?(%{"type" => "composite", "fields" => [list.(choices)]})
    assert TextBoxRows.in?(%{"type" => "composite", "fields" => [list.(%{"type" => "slug"})]})
  end

  test "after a save, only the lists drawn in text boxes are taken from what was stored" do
    slugs = %{"name" => "slugs", "type" => "arrayOf", "of" => %{"type" => "slug"}}
    text = %{"name" => "text", "type" => "string"}
    deep = %{"name" => "deep", "type" => "composite", "fields" => [text, slugs]}
    row = %{"name" => "row", "type" => "composite", "fields" => [text, slugs, deep]}
    schema = %{fields: [%{"name" => "rows", "type" => "arrayOf", "of" => row}]}

    row = fn key, text, slugs ->
      own = %{"text" => text, "slugs" => slugs}
      Map.merge(own, %{"_type" => "row", "_key" => key, "deep" => own})
    end

    rows = fn form, stored ->
      form = TextBoxRows.as_stored(%{"rows" => form}, %{"rows" => stored}, schema)
      form["rows"]
    end

    form = [row.("a", "form a", ["1"]), row.("b", "form b", ["2"])]
    stored = [row.("b", "stored b", ["B"]), row.("a", "stored a", ["A"])]
    assert rows.(form, stored) == [row.("a", "form a", ["A"]), row.("b", "form b", ["B"])]

    # A row that is not stored, and rows no key tells apart after one was added.
    assert rows.(form, [hd(stored)]) == [row.("a", "form a", ["1"]), row.("b", "form b", ["B"])]
    bare = &Enum.map(&1, fn row -> Map.delete(row, "_key") end)
    assert rows.(bare.(form), bare.([hd(stored) | stored])) == bare.(form)
  end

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
      list.("rows", of),
      object.("object", [inner]),
      list.("lists", %{"type" => "arrayOf", "of" => of}),
      list.("objects", object.("item", [inner]))
    ]

    content = %{
      "note" => "a",
      "rows" => rows,
      "object" => %{"inner" => rows},
      "lists" => [rows],
      "objects" => [%{"_key" => "o", "_type" => "item", "inner" => rows}]
    }

    open_page(c, view, fields, content)
  end

  # The list in an object and in a row, beside a rich text, a text field that
  # holds an object, and a part the type does not name.
  defp open_beside(conn, view, of, rows) do
    subs = [
      %{"name" => "words", "title" => "Words", "type" => "richText"},
      %{"name" => "inner", "title" => "inner", "type" => "arrayOf", "of" => of},
      %{"name" => "undrawn", "title" => "Undrawn", "type" => "string"}
    ]

    object = &%{"name" => &1, "title" => &1, "type" => "composite", "fields" => subs}
    list = &%{"name" => &1, "title" => &1, "type" => "arrayOf", "of" => &2}

    fields = [
      object.("box"),
      list.("items", object.("item")),
      list.("tags", %{"type" => "string"})
    ]

    content = Map.merge(beside("old", rows), %{"note" => "a", "tags" => ["t1", "t2"]})
    open_page(setup_doc(conn), view, fields, content)
  end

  defp beside(word, rows) do
    # The other editor's words have one more custom block.
    own = if word == "new", do: [%{"_type" => "pic", "_key" => "n", "caption" => "New"}], else: []

    object = %{
      "words" => [block("k", word), @picture | own],
      "inner" => rows,
      "undrawn" => %{"by" => word},
      "unnamed" => word
    }

    %{"box" => object, "items" => [Map.merge(object, %{"_key" => "o", "_type" => "item"})]}
  end

  defp stored_object(content, "items"), do: hd(content["items"])
  defp stored_object(content, name), do: content[name]
  defp without_inner(content, name), do: content |> stored_object(name) |> Map.delete("inner")

  # What a browser posts of the rich texts after another editor's save, when no
  # one is typing in them here. The server pushes the new words, and
  # `bp-rt-remote.js` puts them into the editor and into the input the form posts
  # (`show`), with the number of the push. LiveViewTest runs no script, and an
  # ignored element keeps the words it was first drawn with. A post with those
  # old words and no number is another case, and not tested here.
  defp pushed_words(page, %{"box" => %{"words" => words}}) do
    html = PortableText.to_html(words)

    assert_push_event(
      page,
      "bp:rt-remote",
      %{
        values: %{
          "doc[box].words" => %{html: ^html, seq: box},
          "doc[items][0].words" => %{html: ^html, seq: row}
        }
      },
      2_000
    )

    %{
      "doc[box].words" => html,
      "doc[items][0].words" => html,
      "_bp_rt_seen" => ["doc[box].words|#{box}", "doc[items][0].words|#{row}"]
    }
  end

  defp save_other(c, was, change) do
    attrs = %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => Map.merge(was, change)}
    {:ok, _} = Content.upsert_document(c.type, attrs, "production")
  end

  defp open_page(c, view, fields, content) do
    text = &%{"name" => &1, "title" => &1, "type" => "string"}
    fields = [text.("title"), text.("note") | fields]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )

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

  # The same, saying which input the change was in.
  defp change(page, fields, target, more \\ %{}),
    do: page |> form("#editor-form", fields) |> render_change(Map.put(more, "_target", target))

  # The row's text box, and what it shows.
  defp box(page, at \\ "doc[rows][0]") do
    page
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s(#editor-form input[type="text"][name="#{at}"]))
    |> LazyHTML.attribute("value")
  end

  defp boxes(page, at), do: for(i <- 0..1, do: page |> box("#{at}[#{i}]") |> hd())
  defp in_box(row), do: if(is_binary(row), do: row, else: Jason.encode!(row))

  defp old_boxes(a, b), do: %{"0" => in_box(a), "1" => in_box(b)}

  defp row_text(%{"current" => text}), do: text
  defp row_text(row), do: if(is_binary(row), do: row, else: hd(words(row)))

  # What is stored is what the page's form holds: else the next post of the
  # form is an edit no one made.
  defp stored_and_held(c, page) do
    now = stored(c)
    assert Map.take(form(page), Map.keys(now)) == now
    now
  end

  # Another field saved three times changes nothing else.
  defp only_notes_change(c, page, was) do
    for note <- ["b", "c", "d"] do
      type_in(page, %{"note" => note})
      assert stored_and_held(c, page) == %{was | "note" => note}
    end
  end

  defp press(page, action, field \\ "rows") do
    EditorPost.press(page, "array_op", %{
      "action" => action,
      "field" => field,
      "path" => "doc[#{field}]",
      "index" => "0"
    })
  end

  for view <- [:desk, :classic], writes <- [false, true] do
    @view view
    @writes writes
    @on "#{view}, canonical writes #{writes}"

    for {kind, of, [first | _] = rows} <- @kinds do
      @of of
      @rows rows
      @first first

      # A refused save stored nothing, so each box shows what it did: what was
      # typed in one, and the stored row in the other.
      test "#{@on}: a word in a list of #{kind}, refused, drawn again and saved", %{conn: conn} do
        Application.put_env(:barkpark, :canonical_shape_writes, @writes)
        prior = Barkpark.PluginEnv.capture()
        on_exit(fn -> Barkpark.PluginEnv.restore(prior) end)

        for {at, name, path} <- [
              {"doc[rows]", "rows", ["rows"]},
              {"doc[object].inner", "object", ["object", "inner"]}
            ] do
          {c, page, was} = open(conn, @view, @of, @rows)
          [_, other | _] = @rows
          Barkpark.PluginEnv.put!([BarkparkWeb.Studio.RowsDrawnAsJson.Halt])

          target = if name == "rows", do: ["doc", "rows", "0"], else: ["#{at}[0]"]
          change(page, %{at => %{"0" => "FAIL"}}, target)
          assert stored(c) == was
          assert boxes(page, at) == ["FAIL", in_box(other)]

          for note <- ["b", "c"] do
            change(page, %{"doc[note]" => note}, ["doc", "note"])
            assert stored(c) == %{was | "note" => note}
            assert boxes(page, at) == ["FAIL", in_box(other)]
          end

          Barkpark.PluginEnv.restore(prior)
          page |> form("#editor-form") |> render_submit()
          now = stored_and_held(c, page)
          assert [row | rest] = get_in(now, path)
          assert row_text(row) == "FAIL"

          # With canonical writes, the row beside becomes blocks (ruling #44).
          if @writes and is_binary(other),
            do: assert([[%{"children" => [%{"text" => "three"}]}], ""] = rest),
            else: assert(rest == tl(@rows))

          assert Map.drop(now, [name, "note"]) == Map.drop(was, [name, "note"])
          only_notes_change(c, page, now)
        end
      end

      test "#{@on}: a list of #{kind} stays as stored", %{conn: conn} do
        Application.put_env(:barkpark, :canonical_shape_writes, @writes)
        {c, page, was} = open(conn, @view, @of, @rows)
        assert was["rows"] == @rows

        for at <- ["doc[rows][0]", "doc[object].inner[0]", "doc[lists][0][0]"] do
          assert box(page, at) == [in_box(@first)]
        end

        only_notes_change(c, page, was)
      end
    end

    for {kind, typed} <- [
          {"rich texts", nil},
          {"slugs", %{@slug | "current" => "typed"}},
          {"files", "typed"}
        ] do
      @kind kind
      @typed typed

      test "#{@on}: words typed in one of the #{kind}, and that row emptied", %{conn: conn} do
        Application.put_env(:barkpark, :canonical_shape_writes, @writes)
        {_, of, [_ | rest] = rows} = List.keyfind(@kinds, @kind, 0)
        {c, page, was} = open(conn, @view, of, rows)
        assert [_] = box(page)

        type_in(page, %{"rows" => %{"0" => "typed"}})
        now = stored_and_held(c, page)
        assert [row | ^rest] = now["rows"]
        if @typed, do: assert(row == @typed), else: assert(words(row) == ["typed"])
        assert Map.delete(now, "rows") == Map.delete(was, "rows")
        only_notes_change(c, page, now)

        type_in(page, %{"rows" => %{"0" => ""}})
        now = stored_and_held(c, page)
        assert now["rows"] == ["" | rest]
        only_notes_change(c, page, now)
      end
    end

    # The rows the page drew before are read as words then, and only once: the
    # form holds what was stored, not another reading of the same post.
    test "#{@on}: a row in front from another editor, and this page's old rows", %{conn: conn} do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)

      for {_kind, of, [a, b | _]} <- @kinds do
        {c, page, was} = open(conn, @view, of, [a, b])
        save_other(c, was, %{"rows" => [b, a, b]})
        assert eventually(fn -> form(page)["rows"] == [b, a, b] end)

        change(page, %{"doc[note]" => "b", "doc[rows]" => old_boxes(a, b)}, ["doc", "note"])
        only_notes_change(c, page, stored_and_held(c, page))
      end
    end

    # The object beside the list is what the other editor wrote, also a part the
    # page does not draw (an object in a text field) and one the type does not
    # name. A press on another list writes the whole form.
    test "#{@on}: another editor's object with such a list, this page's old rows, and a press",
         %{conn: conn} do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)

      for {_kind, of, [a, b | _]} <- @kinds, {name, at} <- [{"box", ""}, {"items", "[0]"}] do
        {c, page, old} = open_beside(conn, @view, of, [a, b])
        theirs = beside("new", [b, a, b])
        save_other(c, old, theirs)
        assert eventually(fn -> stored_object(form(page), name)["inner"] == [b, a, b] end)

        fields = %{"doc[note]" => "b", "doc[#{name}]#{at}.inner" => old_boxes(a, b)}
        change(page, fields, ["doc", "note"], pushed_words(page, theirs))
        assert stored(c)["note"] == "b"
        inner = &(&1 |> stored_object(name) |> Map.fetch!("inner"))
        kept = inner.(stored(c))
        assert inner.(form(page)) == kept

        press(page, "remove_row", "tags")
        now = stored(c)
        assert now["tags"] == ["t2"]
        assert inner.(now) == kept
        assert without_inner(now, name) == without_inner(theirs, name)
      end
    end

    # With canonical writes, an edit of the list makes slugs of them (ruling #43).
    test "#{@on}: slugs stored as plain text", %{conn: conn} do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      {c, page, was} = open(conn, @view, %{"type" => "slug"}, ["hello", "b"])
      only_notes_change(c, page, was)

      type_in(page, %{"rows" => %{"1" => "typed"}})
      now = stored_and_held(c, page)
      slugs = for text <- ["hello", "typed"], do: %{"_type" => "slug", "current" => text}
      assert now["rows"] == if(@writes, do: slugs, else: ["hello", "typed"])
      only_notes_change(c, page, now)
    end

    # A one-line box holds no line break, so a browser posts the HTML without it.
    test "#{@on}: HTML posted without its line break is untouched", %{conn: conn} do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      {c, page, was} = open(conn, @view, @rich, ["<p>one\ntwo</p>", "b"])
      type_in(page, %{"note" => "b", "rows" => %{"0" => "<p>onetwo</p>", "1" => "b"}})
      assert stored_and_held(c, page) == %{was | "note" => "b"}

      type_in(page, %{"rows" => %{"0" => "<p>onetwo</p>", "1" => ""}})
      now = stored_and_held(c, page)

      # With canonical writes, an edit of the list makes blocks of the row beside
      # (ruling #44), with the line break.
      if @writes,
        do: assert([[%{"children" => [%{"text" => "one\ntwo"}]}], ""] = now["rows"]),
        else: assert(now["rows"] == ["<p>one\ntwo</p>", ""])

      only_notes_change(c, page, now)
    end

    test "#{@on}: a row that holds a line break alone can be emptied", %{conn: conn} do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      {c, page, was} = open(conn, @view, @rich, ["\n"])
      type_in(page, %{"rows" => %{"0" => ""}})
      assert stored_and_held(c, page) == %{was | "rows" => [""]}
    end

    test "#{@on}: two HTML rows that differ in a line break change places", %{conn: conn} do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      rows = ["<p>one\ntwo</p>", "<p>onetwo</p>"]
      {c, page, _was} = open(conn, @view, @rich, rows)
      press(page, "move_down")
      now = stored_and_held(c, page)

      # With canonical writes, an HTML row that moved becomes blocks (ruling #44).
      if @writes,
        do: assert([["onetwo"], [_other]] = Enum.map(now["rows"], &words/1)),
        else: assert(now["rows"] == Enum.reverse(rows))

      refute match?([same, same], now["rows"])
    end

    test "#{@on}: the rows left after a Remove stay as stored", %{conn: conn} do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      # With canonical writes, the HTML rows left become blocks (ruling #44).
      kinds = if @writes, do: List.keydelete(@kinds, "rich texts as HTML", 0), else: @kinds

      for {kind, of, [_first | rest] = rows} <- kinds do
        {c, page, was} = open(conn, @view, of, rows)
        press(page, "remove_row")
        assert eventually(fn -> stored(c)["rows"] == rest end), inspect({kind, stored(c)["rows"]})
        only_notes_change(c, page, %{was | "rows" => rest})
      end
    end
  end
end
