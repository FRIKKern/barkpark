defmodule BarkparkWeb.Studio.KeylessRowStaleShorterPostTest do
  @moduledoc """
  task-31d1e52f7d9ad65c. A's page drew three rows. B inserts a row, and
  A's socket takes B's save; A's page posts its old, shorter list before it
  redraws. The save's fold writes a keyless row by its index into the
  form's rows (`Fields.fold_dot_paths/2`). With two rows alike the page's
  draws (`RowDrew`) proved no move, so A's old rows were written over the
  rows from B's insert on: B's row was written over, and the row the post
  did not reach kept its copy. The list's last row was stored twice.

  A list that holds more keyless rows than the page drew grew under the
  page: a posted row whose draw is not the form's row there is not written
  into it (`RowDrew.over/2`). A row with a `_key` goes to the row of its key,
  and no key is ever stored twice.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content

  @moduletag :studio_live

  setup %{conn: conn}, do: setup_doc(conn)

  @row %{
    "type" => "composite",
    "name" => "row",
    "title" => "Row",
    "fields" => [%{"name" => "note", "title" => "Note", "type" => "string"}]
  }

  defp schema(c) do
    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => @row}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )
  end

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  # Keyless rows; keyed ones get `_key` "k<i>" from their place in `notes`.
  defp rows(notes, keyed?) do
    for {note, i} <- Enum.with_index(notes) do
      row = %{"_type" => "row", "note" => note}
      if keyed?, do: Map.put(row, "_key", "k#{i}"), else: row
    end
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

  # The page's post as drawn, with `edit` put in: every `doc[…]` input and
  # each keyless row's draw (`_bp_row_drew[]`).
  defp page_post(view, {name, value}) do
    doc = view |> render() |> LazyHTML.from_fragment()
    attr = fn node, a -> List.first(LazyHTML.attribute(node, a)) || "" end

    inputs =
      doc
      |> LazyHTML.query(
        ~s(#editor-form input[name^="doc["], #editor-form input[name="_bp_row_drew[]"])
      )
      |> Enum.map(&{attr.(&1, "name"), attr.(&1, "value")})

    (inputs ++ [{name, value}])
    |> Enum.map_join("&", fn {k, v} -> URI.encode_www_form(k) <> "=" <> URI.encode_www_form(v) end)
    |> Plug.Conn.Query.decode()
    |> Map.put("_target", name)
  end

  defp notes(c), do: Enum.map(stored(c)["rows"] || [], & &1["note"])

  defp a_posts(view, "autosave", params), do: BarkparkWeb.EditorPost.change(view, params)
  defp a_posts(view, "save", params), do: BarkparkWeb.EditorPost.submit(view, params)

  # A's page drew [a, b, b]; B puts n in at `pos`, and A's socket takes it.
  defp stale_post(c, surface, how, keyed?, pos, edit) do
    schema(c)
    store(c, rows(~w(a b b), keyed?))
    a = tab(c, surface)
    params = page_post(a, edit)

    theirs = List.insert_at(rows(~w(a b b), keyed?), pos, %{"_type" => "row", "note" => "n"})
    theirs = if keyed?, do: List.update_at(theirs, pos, &Map.put(&1, "_key", "k9")), else: theirs
    store(c, theirs)
    assert eventually(fn -> length(form(a)["rows"] || []) == 4 end), "A did not take B's save"

    a_posts(a, how, params)
    a
  end

  for surface <- [:studio, :desk], how <- ["autosave", "save"], pos <- [0, 1, 2] do
    @surface surface
    @how how
    @pos pos

    test "#{surface} #{how}: a stale shorter post after B's insert at #{pos} stores no row twice",
         c do
      stale_post(c, @surface, @how, false, @pos, {"doc[title]", "T1"})
      want = List.insert_at(~w(a b b), @pos, "n")

      assert eventually(fn -> notes(c) == want end),
             "stored #{inspect(notes(c))}"
    end

    test "#{surface} #{how}: a keyed list after B's insert at #{pos} holds each key once", c do
      stale_post(c, @surface, @how, true, @pos, {"doc[title]", "T1"})

      keys = List.insert_at(~w(k0 k1 k2), @pos, "k9")

      assert eventually(fn ->
               Enum.map(stored(c)["rows"] || [], & &1["_key"]) == keys and
                 notes(c) == List.insert_at(~w(a b b), @pos, "n")
             end),
             "stored #{inspect(stored(c)["rows"])}"
    end
  end

  test "A's note in a row before B's insert is written there", c do
    stale_post(c, :studio, "autosave", false, 2, {"doc[rows][0].note", "E"})

    assert eventually(fn -> notes(c) == ~w(E b n b) end), "stored #{inspect(notes(c))}"
  end

  test "A's note in a row B's insert moved is not written over B's row: it is shown", c do
    a = stale_post(c, :studio, "autosave", false, 1, {"doc[rows][1].note", "E1"})

    assert eventually(fn -> notes(c) == ~w(a n b b) end), "stored #{inspect(notes(c))}"
    assert eventually(fn -> render(a) =~ "E1" and render(a) =~ "moved or removed" end)
  end

  # Two rows alike: the post can't tell them apart, and A's words go to the
  # form's row of that draw. B's row stands, and no row is stored twice.
  test "A's note in one of two rows alike after B's insert goes into one of them", c do
    stale_post(c, :studio, "autosave", false, 1, {"doc[rows][2].note", "E2"})

    assert eventually(fn -> notes(c) == ~w(a n E2 b) end), "stored #{inspect(notes(c))}"
  end
end
