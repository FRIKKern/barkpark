defmodule BarkparkWeb.Studio.RowOrderStalePostTest do
  @moduledoc """
  task-e60262c0548ddcce. A types in a row's rich text; B moves the rows. A's
  post leaves the page before B's move reaches it, so it carries the rows in
  the old order, and A's socket reads it before it is told of B's save. In
  headless Chrome the save wrote A's old order over B's move, with no banner,
  in 5 of 10 races with B's move inside A's debounce (desk and Studio).

  The save is read under the document's lock against what the store holds
  (`Forms.ObjectRebase`). A post that kept the rows in the order its form was
  drawn with did not move them: the store's order stands, and A's words go
  into A's row by its `_key`.

  B's broadcast is held back until A's post is read (`Broadcast`'s deferred
  queue), so A's socket reads the post before it hears of B's save, as in the
  browser.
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

  defp row(key, text, note),
    do: %{
      "_type" => "row",
      "_key" => key,
      "rt" => [block("b#{key}#{text}", text)],
      "note" => note
    }

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  # B's save, its broadcast held until `release/0`.
  defp b_saves_unheard(c, rows) do
    Broadcast.claim_deferred_queue()
    {:ok, _} = Barkpark.Repo.transaction(fn -> store(c, rows) end)
  end

  defp release, do: Broadcast.flush_deferred_broadcasts()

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

  defp stored_title(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    doc.title
  end

  defp rows(content),
    do: Enum.map(content["rows"] || [], &{&1["_key"], words(&1["rt"]), &1["note"]})

  # The page's post as drawn, with `edit` put in: the inputs outside the rich
  # text wrappers as drawn, and each wrapper's own input and owner entry
  # under the wrapper's `data-pt-subfield` (`bp-rt-rename.js`), with the
  # number of the newest push the page took. `typed`: the words A's editors
  # hold, by their row's `_key` (an ignored editor's input is not redrawn).
  defp page_post(view, last, {name, value}, typed \\ %{}) do
    doc = view |> render() |> LazyHTML.from_fragment()
    attr = fn node, a -> List.first(LazyHTML.attribute(node, a)) || "" end

    outside =
      doc
      |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
      |> Enum.reject(&String.starts_with?(attr.(&1, "id"), "bp-rt-hidden-"))
      |> Enum.map(fn node ->
        value =
          if LazyHTML.tag(node) == ["textarea"],
            do: LazyHTML.text(node),
            else: attr.(node, "value")

        {attr.(node, "name"), value}
      end)

    wraps =
      for w <- LazyHTML.query(doc, "#editor-form [data-pt-subfield]") do
        sub = attr.(w, "data-pt-subfield")
        [hidden] = Enum.to_list(LazyHTML.query(w, ~s(input[id^="bp-rt-hidden-"])))
        was = attr.(hidden, "name")

        owner =
          for o <- LazyHTML.query(w, ~s(input[name="_bp_rt_owner[]"])) do
            case Jason.decode!(attr.(o, "value")) do
              [^was | rest] -> Jason.encode!([sub | rest])
              other -> Jason.encode!(other)
            end
          end

        key = with([o | _] <- owner, [_, k | _] <- Jason.decode!(o), do: k, else: (_ -> nil))
        {sub, Map.get(typed, key, attr.(hidden, "value")), owner}
      end

    (outside ++ for({sub, v, _} <- wraps, do: {sub, v}) ++ [{name, value}])
    |> Enum.map_join("&", fn {k, v} -> URI.encode_www_form(k) <> "=" <> URI.encode_www_form(v) end)
    |> Plug.Conn.Query.decode()
    |> Map.merge(%{
      "_target" => name,
      "_bp_rt_owner" => Enum.flat_map(wraps, &elem(&1, 2)),
      "_bp_rt_seen" => for({sub, _, _} <- wraps, do: "#{sub}|#{last}")
    })
  end

  defp newest(view, acc \\ 0) do
    %{proxy: {ref, _topic, _}} = view

    receive do
      {^ref, {:push_event, "bp:rt-remote", %{values: values}}} ->
        newest(
          view,
          values |> Map.values() |> Enum.map(& &1.seq) |> Enum.max(fn -> acc end) |> max(acc)
        )

      {^ref, {:push_event, _ev, _payload}} ->
        newest(view, acc)
    after
      200 -> acc
    end
  end

  defp a_posts(view, "autosave", params), do: EditorPost.change(view, params)
  defp a_posts(view, "save", params), do: EditorPost.submit(view, params)

  for shape <- [:map, :list], surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @shape shape
    @surface surface
    @how how
    @tg "#{shape}-of #{surface} #{how}"

    test "#{@tg}: A's post from before B's move, read before A hears of it, keeps B's order", c do
      schema(c, if(@shape == :map, do: @row, else: [@row]))
      store(c, [row("r1", "one", "n1"), row("r2", "three", "n3")])
      a = tab(c, @surface)
      last = newest(a)
      params = page_post(a, last, {"doc[rows][0].rt", "<p>one A</p>"})

      b_saves_unheard(c, [row("r2", "three", "n3"), row("r1", "one", "n1")])
      a_posts(a, @how, params)
      release()

      assert eventually(fn ->
               rows(stored(c)) == [{"r2", ["three"], "n3"}, {"r1", ["one A"], "n1"}]
             end),
             "stored #{inspect(rows(stored(c)))}"

      # A's page takes B's save, and A's next edit keeps both.
      assert eventually(fn -> rows(form(a)) |> Enum.map(&elem(&1, 0)) == ["r2", "r1"] end),
             "A's form #{inspect(rows(form(a)))}"

      a_posts(
        a,
        @how,
        page_post(a, newest(a, last), {"doc[title]", "T1"}, %{"r1" => "<p>one A</p>"})
      )

      assert eventually(fn ->
               stored_title(c) == "T1" and
                 rows(stored(c)) == [{"r2", ["three"], "n3"}, {"r1", ["one A"], "n1"}]
             end),
             "stored #{inspect({stored_title(c), rows(stored(c))})}"
    end
  end

  test "A's own move from a post still moves the rows (desk, autosave)", c do
    schema(c, @row)
    store(c, [row("r1", "one", "n1"), row("r2", "three", "n3")])
    a = tab(c, :desk)

    EditorPost.press(a, "array_op", %{
      "action" => "move_down",
      "field" => "rows",
      "index" => "0",
      "path" => "doc[rows]"
    })

    assert eventually(fn ->
             rows(stored(c)) == [{"r2", ["three"], "n3"}, {"r1", ["one"], "n1"}]
           end),
           "stored #{inspect(rows(stored(c)))}"
  end

  # B's save changed more than the order. Two moves: the store's order
  # stands. A move with an insert or a removal: the post's rows are not the
  # store's, so they are written as posted, as on main: B's new row is
  # dropped and B's removed row comes back, and the order is the post's. This
  # pins that until task-1ced2d751f4038fb keeps B's insert and removal.
  for {label, theirs, expect} <- [
        {"moved two rows: the store's order", ["r3", "r2", "r1"], ["r3", "r2", "r1"]},
        {"moved and removed a row: written as posted (task-1ced2d751f4038fb)", ["r3", "r1"],
         ["r1", "r2", "r3"]},
        {"moved and inserted a row: written as posted (task-1ced2d751f4038fb)",
         ["r4", "r2", "r1", "r3"], ["r1", "r2", "r3"]}
      ],
      surface <- [:desk, :studio] do
    @theirs theirs
    @expect expect
    @surface surface

    test "#{surface}: a stale post when B #{label}", c do
      schema(c, @row)
      text = %{"r1" => "one", "r2" => "two", "r3" => "three", "r4" => "four"}
      store(c, for(k <- ["r1", "r2", "r3"], do: row(k, text[k], "n" <> k)))
      a = tab(c, @surface)
      params = page_post(a, newest(a), {"doc[rows][0].rt", "<p>one A</p>"})

      b_saves_unheard(c, for(k <- @theirs, do: row(k, text[k], "n" <> k)))
      a_posts(a, "autosave", params)
      release()

      want = for k <- @expect, do: {k, [if(k == "r1", do: "one A", else: text[k])], "n" <> k}

      assert eventually(fn -> rows(stored(c)) == want end),
             "stored #{inspect(rows(stored(c)))}"
    end
  end
end
