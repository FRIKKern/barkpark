defmodule BarkparkWeb.Studio.ArrayPressKeepsSubfieldTest do
  @moduledoc """
  task-470dffb5a894e79d (#29412 review, F2). B saves r1's note; before A's
  page hears it, A presses Remove (or Add) on the rows. The press writes
  A's whole list, and a keyed row's plain subfield was written as A's form
  held it: r1's note went back to A's old value, with no word. A row's
  subfield the press left as A's form was drawn with is now the store's.

  B's broadcast is held back until A's press is read (`Broadcast`'s
  deferred queue), so A's socket has not heard B's save.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  setup %{conn: conn}, do: setup_doc(conn)

  @row %{
    "type" => "composite",
    "name" => "row",
    "title" => "Row",
    "fields" => [
      %{"name" => "rt", "title" => "rt", "type" => "richText"},
      %{"name" => "note", "title" => "Note", "type" => "string"}
    ]
  }

  defp schema(c, of) do
    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => of}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )
  end

  defp row(key, note \\ nil),
    do: %{
      "_type" => "row",
      "_key" => key,
      "rt" => [block("b" <> key, key)],
      "note" => note || "n" <> key
    }

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  defp b_saves_unheard(c, rows) do
    Broadcast.claim_deferred_queue()
    {:ok, _} = Barkpark.Repo.transaction(fn -> store(c, rows) end)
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

  defp op(a, action, extra),
    do:
      EditorPost.press(
        a,
        "array_op",
        Map.merge(
          %{"action" => action, "field" => "rows", "path" => "doc[rows]", "member" => "row"},
          extra
        )
      )

  # The stored rows: {key, note}; a row A added is :new.
  defp notes(c, known \\ ~w(r1 r2 r3)) do
    for r <- stored(c)["rows"] || [],
        do: {if(r["_key"] in known, do: r["_key"], else: :new), r["note"]}
  end

  defp run(c, surface, of, b_rows, press),
    do: run(c, surface, of, [row("r1"), row("r2"), row("r3")], b_rows, press)

  defp run(c, surface, of, a_rows, b_rows, press) do
    schema(c, of)
    store(c, a_rows)
    a = tab(c, surface)
    b_saves_unheard(c, b_rows)
    press.(a)
    Broadcast.flush_deferred_broadcasts()
    _ = render(a)
    notes(c)
  end

  for surface <- [:desk, :studio], {of_name, of} <- [{"of map", @row}, {"of list", [@row]}] do
    @surface surface
    @of of

    test "#{surface} #{of_name}: B edits r1's note unheard; A removes r2: B's note kept", c do
      got =
        run(
          c,
          @surface,
          @of,
          [row("r1", "B1"), row("r2"), row("r3")],
          &op(&1, "remove_row", %{"index" => "1"})
        )

      # Before: [{"r1", "nr1"}, {"r3", "nr3"}], B's note gone.
      assert got == [{"r1", "B1"}, {"r3", "nr3"}]
    end

    test "#{surface} #{of_name}: B edits r3's note unheard; A adds a row: B's note kept", c do
      got =
        run(c, @surface, @of, [row("r1"), row("r2"), row("r3", "B3")], &op(&1, "add_row", %{}))

      assert [{"r1", "nr1"}, {"r2", "nr2"}, {"r3", "B3"}, {:new, _}] = got
    end

    # task-72cac7feaa8d1da5: A's draw of r1 has no note, so A's press
    # carries none; B's note on r1 was dropped.
    test "#{surface} #{of_name}: B adds a note to r1 unheard; A removes r2: B's note kept", c do
      got =
        run(
          c,
          @surface,
          @of,
          [Map.delete(row("r1"), "note"), row("r2"), row("r3")],
          [row("r1", "B1"), row("r2"), row("r3")],
          &op(&1, "remove_row", %{"index" => "1"})
        )

      assert got == [{"r1", "B1"}, {"r3", "nr3"}]
    end

    test "#{surface} #{of_name} control: nobody else saves; A removes r2", c do
      got =
        run(
          c,
          @surface,
          @of,
          [row("r1"), row("r2"), row("r3")],
          &op(&1, "remove_row", %{"index" => "1"})
        )

      assert got == [{"r1", "nr1"}, {"r3", "nr3"}]
    end
  end
end
