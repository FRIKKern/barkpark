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

  The list grew when it holds more rows than the page posted, keyed rows
  counted: B's keyed row put in front of keyless rows alike (R1 review,
  P1 #1). A post with more draws than `RowDrew`'s bound still tells a grown
  list (P1 #2). Each test reads A's title too, so a save that wrote nothing
  cannot pass (P2 #1). Keyless rows under a keyed row B moved are read
  against that row's rows now (R2 review, P1).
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

  @section %{
    "type" => "composite",
    "name" => "section",
    "title" => "Section",
    "fields" => [
      %{"name" => "name", "title" => "Name", "type" => "string"},
      %{"name" => "items", "title" => "Items", "type" => "arrayOf", "of" => @row}
    ]
  }

  defp schema(c) do
    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => @row},
      %{"name" => "more", "title" => "More", "type" => "arrayOf", "of" => @row},
      %{"name" => "sections", "title" => "Sections", "type" => "arrayOf", "of" => @section}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )
  end

  defp store(c, rows, more \\ [], sections \\ []) do
    content =
      [{"rows", rows}, {"more", more}, {"sections", sections}]
      |> Enum.reject(fn {name, v} -> name != "rows" and v == [] end)
      |> Map.new()

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => content},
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

  # The page's post as drawn, with `edits` put in: every `doc[…]` input and
  # each keyless row's draw (`_bp_row_drew[]`). The first edit is the target.
  defp page_post(view, {_name, _value} = edit), do: page_post(view, [edit])

  defp page_post(view, [{name, _value} | _] = edits) do
    doc = view |> render() |> LazyHTML.from_fragment()
    attr = fn node, a -> List.first(LazyHTML.attribute(node, a)) || "" end

    inputs =
      doc
      |> LazyHTML.query(
        ~s(#editor-form input[name^="doc["], #editor-form input[name="_bp_row_drew[]"])
      )
      |> Enum.map(&{attr.(&1, "name"), attr.(&1, "value")})

    (inputs ++ edits)
    |> Enum.map_join("&", fn {k, v} -> URI.encode_www_form(k) <> "=" <> URI.encode_www_form(v) end)
    |> Plug.Conn.Query.decode()
    |> Map.put("_target", name)
  end

  defp notes(c), do: Enum.map(stored(c)["rows"] || [], & &1["note"])

  defp title(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    doc.title
  end

  # The stored notes are `want` and A's title edit was written with them.
  defp saved?(c, want), do: notes(c) == want and title(c) == "T1"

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

      assert eventually(fn -> saved?(c, want) end),
             "stored #{inspect({title(c), notes(c)})}"
    end

    test "#{surface} #{how}: a keyed list after B's insert at #{pos} holds each key once", c do
      stale_post(c, @surface, @how, true, @pos, {"doc[title]", "T1"})

      keys = List.insert_at(~w(k0 k1 k2), @pos, "k9")

      assert eventually(fn ->
               Enum.map(stored(c)["rows"] || [], & &1["_key"]) == keys and
                 saved?(c, List.insert_at(~w(a b b), @pos, "n"))
             end),
             "stored #{inspect({title(c), stored(c)["rows"]})}"
    end
  end

  # Keyless [a, a, b, b]: B puts keyed K in front. The keyless rows are as
  # many as A's page drew, but the list grew by one row.
  for surface <- [:studio, :desk], how <- ["autosave", "save"] do
    @surface surface
    @how how

    test "#{surface} #{how}: a stale post after B's keyed row in front of keyless rows alike stores no row twice",
         c do
      schema(c)
      store(c, rows(~w(a a b b), false))
      a = tab(c, @surface)
      params = page_post(a, {"doc[title]", "T1"})

      store(c, [%{"_type" => "row", "_key" => "K", "note" => "K"} | rows(~w(a a b b), false)])
      assert eventually(fn -> length(form(a)["rows"] || []) == 5 end), "A did not take B's save"

      a_posts(a, @how, params)

      assert eventually(fn ->
               saved?(c, ~w(K a a b b)) and
                 Enum.map(stored(c)["rows"], & &1["_key"]) == ["K", nil, nil, nil, nil]
             end),
             "stored #{inspect({title(c), stored(c)["rows"]})}"
    end
  end

  # A sibling list of 498 rows: the post carries 501 draws, over the bound,
  # and none of them is read.
  test "a stale shorter post with more draws than the bound stores no row twice", c do
    schema(c)
    more = rows(List.duplicate("m", 498), false)
    store(c, rows(~w(a b b), false), more)
    a = tab(c, :studio)
    params = page_post(a, {"doc[title]", "T1"})
    assert length(params["_bp_row_drew"]) == 501

    store(c, rows(~w(a n b b), false), more)
    assert eventually(fn -> length(form(a)["rows"] || []) == 4 end), "A did not take B's save"

    a_posts(a, "autosave", params)

    assert eventually(fn -> saved?(c, ~w(a n b b)) end),
           "stored #{inspect({title(c), notes(c)})}"

    assert length(stored(c)["more"]) == 498
  end

  # A post whose list gives two rows one `_key`, past the page's own
  # inputs (acceptance 1): the stored list holds the key once.
  for how <- ["autosave", "save"] do
    @how how

    test "#{how}: a post that gives two rows one _key stores the key once", c do
      schema(c)
      store(c, rows(~w(a b), true))
      a = tab(c, :studio)

      row = fn note -> %{"_key" => "k0", "_type" => "row", "note" => note} end

      a_posts(a, @how, %{
        "_target" => ["doc", "title"],
        "doc" => %{"title" => "T1", "rows" => %{"0" => row.("first"), "1" => row.("second")}}
      })

      assert eventually(fn -> title(c) == "T1" end), "stored #{inspect(title(c))}"
      k0 = for %{"_key" => "k0"} = r <- stored(c)["rows"] || [], do: r["note"]
      assert k0 == ["first"], "stored #{inspect(stored(c)["rows"])}"
    end
  end

  test "A's note in a row before B's insert is written there", c do
    stale_post(c, :studio, "autosave", false, 2, [
      {"doc[rows][0].note", "E"},
      {"doc[title]", "T1"}
    ])

    assert eventually(fn -> saved?(c, ~w(E b n b)) end),
           "stored #{inspect({title(c), notes(c)})}"
  end

  test "A's note in a row B's insert moved is not written over B's row: it is shown", c do
    a =
      stale_post(c, :studio, "autosave", false, 1, [
        {"doc[rows][1].note", "E1"},
        {"doc[title]", "T1"}
      ])

    assert eventually(fn -> saved?(c, ~w(a n b b)) end),
           "stored #{inspect({title(c), notes(c)})}"

    assert eventually(fn -> render(a) =~ "E1" and render(a) =~ "moved or removed" end)
  end

  # Two rows alike: the post can't tell them apart, and A's words go to the
  # form's row of that draw. B's row stands, and no row is stored twice.
  test "A's note in one of two rows alike after B's insert goes into one of them", c do
    stale_post(c, :studio, "autosave", false, 1, [
      {"doc[rows][2].note", "E2"},
      {"doc[title]", "T1"}
    ])

    assert eventually(fn -> saved?(c, ~w(a n E2 b)) end),
           "stored #{inspect({title(c), notes(c)})}"
  end

  # Keyed section P1 holds keyless items [a, b, b]. B puts keyed P0 in front
  # of it and n into its items. A's post names P1 at 0: its items go to P1
  # at 1, and are read against P1's items there, not P0's (R2 review, P1).
  defp section(key, items),
    do: %{"_type" => "section", "_key" => key, "name" => key, "items" => rows(items, false)}

  defp items(c, key) do
    stored(c)["sections"]
    |> List.wrap()
    |> Enum.find(%{}, &(&1["_key"] == key))
    |> Map.get("items", [])
    |> Enum.map(& &1["note"])
  end

  for over_cap? <- [false, true], how <- ["autosave", "save"] do
    @over_cap over_cap?
    @how how

    test "#{how}#{if over_cap?, do: " over the bound", else: ""}: a stale post after B moved the keyed section and grew its items stores no item twice",
         c do
      schema(c)
      more = if @over_cap, do: rows(List.duplicate("m", 498), false), else: []
      store(c, rows([], false), more, [section("P1", ~w(a b b))])
      a = tab(c, :studio)
      params = page_post(a, {"doc[title]", "T1"})
      assert length(params["_bp_row_drew"]) == if(@over_cap, do: 501, else: 3)

      store(c, rows([], false), more, [section("P0", []), section("P1", ~w(a n b b))])

      assert eventually(fn -> length(form(a)["sections"] || []) == 2 end),
             "A did not take B's save"

      a_posts(a, @how, params)

      assert eventually(fn -> items(c, "P1") == ~w(a n b b) and title(c) == "T1" end),
             "stored #{inspect({title(c), stored(c)["sections"]})}"

      assert Enum.map(stored(c)["sections"], & &1["_key"]) == ~w(P0 P1)
    end
  end
end
