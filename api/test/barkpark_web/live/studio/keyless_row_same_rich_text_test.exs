defmodule BarkparkWeb.Studio.KeylessRowSameRichTextTest do
  @moduledoc """
  task-0a49ab89a2f9b949 (#29386 reviews, F3same, F3empty). After A's own
  move, B removed the keyless row A's page drew at that index, so another
  row came to sit there. When both rows draw the same rich text (equal, or
  both empty), the owner entries cannot tell them apart, and A's stale
  note was written over the row now there, with no word.

  Each keyless row's value as drawn rides the post (`_bp_row_drew[]`,
  `Handlers.RowDrew`): a row the page drew as another row is not written,
  and A's words are shown in the lost banner.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  setup %{conn: conn} do
    c = setup_doc(conn)

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [
        %{"name" => "rt", "title" => "rt", "type" => "richText"},
        %{"name" => "note", "title" => "Note", "type" => "string"},
        %{"name" => "done", "title" => "Done", "type" => "boolean"}
      ]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => [row]}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "G1", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp row(key, texts, note) do
    blocks = for {t, j} <- Enum.with_index(texts), do: block("b#{key}#{j}", t)
    r = %{"_type" => "row", "rt" => blocks, "note" => note}
    if key, do: Map.put(r, "_key", key), else: r
  end

  defp store(c, content) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => content},
        "production"
      )
  end

  # On error :warn: an array of localized text draws one id per language for
  # every row (task-0619faf87a2a931e), which LiveViewTest refuses.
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

  defp rows(content),
    do: Enum.map(content["rows"] || [], &{&1["_key"], words(&1["rt"]), &1["note"], &1["done"]})

  # B's save, and A's socket taking it (A's page keeps its first draw).
  defp b_saves(c, a, content) do
    store(c, content)

    assert eventually(fn -> rows(form(a)) == rows(content) end),
           "A's socket did not take B's save"
  end

  # The editor form's inputs as the page draws them, by name.
  defp drawn(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(
      ~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["], #editor-form select[name^="doc["])
    )
    |> Enum.reject(fn node ->
      LazyHTML.attribute(node, "type") in [["checkbox"], ["radio"]] and
        LazyHTML.attribute(node, "checked") == []
    end)
    |> Enum.map(fn node ->
      [name] = LazyHTML.attribute(node, "name")

      value =
        case LazyHTML.tag(node) do
          ["textarea"] ->
            LazyHTML.text(node)

          ["select"] ->
            node
            |> LazyHTML.query("option[selected]")
            |> Enum.flat_map(&LazyHTML.attribute(&1, "value"))
            |> List.first() || ""

          _ ->
            List.first(LazyHTML.attribute(node, "value")) || ""
        end

      {name, value}
    end)
    |> Map.new()
  end

  defp owners(view) do
    ~r/name="_bp_rt_owner\[\]" value="([^"]*)"/
    |> Regex.scan(render(view))
    |> Enum.map(fn [_, v] -> String.replace(v, "&quot;", "\"") end)
  end

  # A's post of a draw (`drawn/1`, `owners/1`), with A's edits
  # (`[{name, value}]`).
  defp a_posts(view, {inputs, owners, row_drew}, edits, how, seen) do
    # The first edit is the input the change came from.
    [{target, _} | _] = edits

    params =
      inputs
      |> Map.merge(Map.new(edits))
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(%{"_target" => [target], "_bp_rt_owner" => owners})
      |> then(&if(row_drew == [], do: &1, else: Map.put(&1, "_bp_row_drew", row_drew)))
      |> then(&if(seen == [], do: &1, else: Map.put(&1, "_bp_rt_seen", seen)))

    EditorPost.hook(view, how, params)
  end

  defp draw(view), do: {drawn(view), owners(view), row_drew(view)}

  defp row_drew(view) do
    ~r/name="_bp_row_drew\[\]" value="([^"]*)"/
    |> Regex.scan(render(view))
    |> Enum.map(fn [_, v] -> v end)
  end

  defp lost(a),
    do:
      for(
        {{:lost, name}, _} <- :sys.get_state(a.pid).socket.assigns[:editor_rt_clash] || %{},
        do: name
      )

  defp rown(key, text, note, done), do: Map.put(row(key, [text], note), "done", done)

  # every bp:rt-remote push A got so far: the last seq per name
  defp seqs(a, acc \\ %{}) do
    %{proxy: {ref, _topic, _}} = a

    receive do
      {^ref, {:push_event, "bp:rt-remote", %{values: vals}}} ->
        seqs(a, Enum.reduce(vals, acc, fn {n, v}, m -> Map.put(m, n, v.seq) end))
    after
      700 -> acc
    end
  end

  defp seenl(m), do: for({n, s} <- m, do: "#{n}|#{s}")

  defp move_up(a, index) do
    EditorPost.press(a, "array_op", %{
      "action" => "move_up",
      "field" => "rows",
      "path" => "doc[rows]",
      "index" => to_string(index)
    })
  end

  for surface <- [:desk, :studio],
      how <- ["autosave", "save"],
      {tx, rt} <- [{"same", "same"}, {"empty", nil}] do
    @surface surface
    @how how
    @rt rt

    test "#{surface} #{how}: rows of #{tx} rich text; after A's own move, a stale post of Q is not written over P",
         c do
      p = r(@rt, "p")
      store(c, %{"rows" => [p, r(@rt, "q"), rown("r2", "three", "n3", true)]})
      a = tab(c, @surface)
      m = seqs(a)
      move_up(a, 1)
      assert eventually(fn -> rows(stored(c)) |> hd() |> elem(2) == "q" end)
      m = seqs(a, m)
      d = draw(a)
      b_saves(c, a, %{"rows" => [p, rown("r2", "three", "n3", true)]})
      a_posts(a, d, [{"doc[rows][0].note", "q A"}], @how, seenl(m))

      assert eventually(fn -> lost(a) == ["doc[rows][0].note"] end), "lost #{inspect(lost(a))}"
      assert [{nil, _, "p", true}, {"r2", ["three"], "n3", true}] = rows(stored(c))
    end

    # Controls: no false drop.
    # The real Save: LiveView flushes the autosave, then the Save goes out,
    # both on the stale draw (#29425 review, R2).
    test "#{surface} #{how}: rows of #{tx} rich text; after A's own move, the stale note autosaved then Saved is not written over P",
         c do
      p = r(@rt, "p")
      store(c, %{"rows" => [p, r(@rt, "q"), rown("r2", "three", "n3", true)]})
      a = tab(c, @surface)
      m = seqs(a)
      move_up(a, 1)
      assert eventually(fn -> rows(stored(c)) |> hd() |> elem(2) == "q" end)
      m = seqs(a, m)
      d = draw(a)
      b_saves(c, a, %{"rows" => [p, rown("r2", "three", "n3", true)]})
      a_posts(a, d, [{"doc[rows][0].note", "q A"}], "autosave", seenl(m))
      a_posts(a, d, [{"doc[rows][0].note", "q A"}], "save", seenl(m))

      assert eventually(fn -> lost(a) == ["doc[rows][0].note"] end), "lost #{inspect(lost(a))}"
      assert [{nil, _, "p", true}, {"r2", ["three"], "n3", true}] = rows(stored(c))
    end

    # Two rows alike; A types twice in row 0, the second post sent before the
    # first one's patch reached the page: its draw at 0 is row 1's now
    # (#29425 review, R1, Z1).
    test "#{surface} #{how}: two rows of #{tx} rich text alike; A's second keystroke post on the first draw is written",
         c do
      store(c, %{"rows" => [r(@rt, ""), r(@rt, ""), rown("r2", "three", "n3", true)]})
      a = tab(c, @surface)
      m = seqs(a)
      d = draw(a)
      a_posts(a, d, [{"doc[rows][0].note", "x"}], "autosave", seenl(m))
      a_posts(a, d, [{"doc[rows][0].note", "xy"}], @how, seenl(m))

      assert eventually(fn -> match?([{nil, _, "xy", true} | _], rows(stored(c))) end),
             "stored #{inspect(rows(stored(c)))}"

      assert lost(a) == []
    end

    # A's edit makes P equal Q; the next post carries the old draw (Z2).
    test "#{surface} #{how}: rows of #{tx} rich text; A's edit makes P equal Q, its next post on the old draw is written",
         c do
      store(c, %{"rows" => [r(@rt, "a"), r(@rt, "ab"), rown("r2", "three", "n3", true)]})
      a = tab(c, @surface)
      m = seqs(a)
      d = draw(a)
      a_posts(a, d, [{"doc[rows][0].note", "ab"}], "autosave", seenl(m))
      a_posts(a, d, [{"doc[rows][0].note", "abc"}], @how, seenl(m))

      assert eventually(fn -> match?([{nil, _, "abc", true} | _], rows(stored(c))) end),
             "stored #{inspect(rows(stored(c)))}"

      assert lost(a) == []
    end

    test "#{surface} #{how}: rows of #{tx} rich text; A's own move, nobody else saves: A's note is written",
         c do
      store(c, %{"rows" => [r(@rt, "p"), r(@rt, "q"), rown("r2", "three", "n3", true)]})
      a = tab(c, @surface)
      m = seqs(a)
      move_up(a, 1)
      assert eventually(fn -> rows(stored(c)) |> hd() |> elem(2) == "q" end)
      m = seqs(a, m)
      a_posts(a, draw(a), [{"doc[rows][0].note", "q A"}], @how, seenl(m))

      assert eventually(fn -> rows(stored(c)) |> hd() |> elem(2) == "q A" end)
      assert lost(a) == []
    end

    test "#{surface} #{how}: rows of #{tx} rich text; B removes R after A's row; A's note in Q is written",
         c do
      store(c, %{"rows" => [r(@rt, "p"), r(@rt, "q"), r(@rt, "z")]})
      a = tab(c, @surface)
      m = seqs(a)
      d = draw(a)
      b_saves(c, a, %{"rows" => [r(@rt, "p"), r(@rt, "q")]})
      a_posts(a, d, [{"doc[rows][1].note", "q A"}], @how, seenl(m))

      assert eventually(fn -> Enum.map(rows(stored(c)), &elem(&1, 2)) == ["p", "q A"] end),
             "stored #{inspect(rows(stored(c)))}"

      assert lost(a) == []
    end

    # B's note edit in P, beside A's note in Q: A's note is written and
    # nothing is read as lost. P's note: the next test.
    test "#{surface} #{how}: rows of #{tx} rich text; B edits P's note and removes R; A's note in Q is written",
         c do
      store(c, %{"rows" => [r(@rt, "p"), r(@rt, "q"), r(@rt, "z")]})
      a = tab(c, @surface)
      m = seqs(a)
      d = draw(a)
      b_saves(c, a, %{"rows" => [r(@rt, "p B"), r(@rt, "q")]})
      a_posts(a, d, [{"doc[rows][1].note", "q A"}], @how, seenl(m))

      assert eventually(fn -> match?([_, {nil, _, "q A", true}], rows(stored(c))) end),
             "stored #{inspect(rows(stored(c)))}"

      assert lost(a) == []
    end

    # task-8b04763e8a5a4696. The same, with the page's numbers (`_bp_seen`,
    # as bp-array-focus.js posts them): A's stale post carries P's untouched
    # "p", numbered from before B's save, so it is held and B's "p B" stays.
    # Before #30544 it was written over "p B" with no word.
    test "#{surface} #{how}: rows of #{tx} rich text; B edits P's note and removes R; A's stale post keeps B's note in P",
         c do
      store(c, %{"rows" => [r(@rt, "p"), r(@rt, "q"), r(@rt, "z")]})
      a = tab(c, @surface)
      seen = born_seen(a)
      m = seqs(a)
      d = with_seen(draw(a), seen)
      b_saves(c, a, %{"rows" => [r(@rt, "p B"), r(@rt, "q")]})
      a_posts(a, d, [{"doc[rows][1].note", "q A"}], @how, seenl(m))

      assert eventually(fn -> match?([_, {nil, _, "q A", true}], rows(stored(c))) end),
             "stored #{inspect(rows(stored(c)))}"

      assert [{nil, _, "p B", true}, _] = rows(stored(c))
    end
  end

  # task-b4a4696c218170da (#29390 review). B reverses the keyless rows
  # inside A's debounce; A's post, typed on its first draw, never writes
  # over the text of another row now at that index.
  for surface <- [:desk, :studio], how <- ["autosave", "save"], at <- ["rt", "note"] do
    @surface surface
    @how how
    @at at

    test "#{surface} #{how}: B reverses keyless rows; A's stale #{at} post in row 0 writes over no other row",
         c do
      one = rown(nil, "one", "n1", true)
      two = rown(nil, "two", "n2", true)
      three = rown(nil, "three", "n3", true)
      store(c, %{"rows" => [one, two, three]})
      a = tab(c, @surface)
      seen = born_seen(a)
      m = seqs(a)
      d = with_seen(draw(a), seen)
      b_saves(c, a, %{"rows" => [three, two, one]})

      edit = if @at == "rt", do: "<p>one A</p>", else: "n1 A"
      a_posts(a, d, [{"doc[rows][0].#{@at}", edit}], @how, seenl(m))
      render(a)
      Process.sleep(300)

      stored = rows(stored(c))
      others = Enum.reject(stored, fn {_, _, note, _} -> note in ["n1", "n1 A"] end)

      assert Enum.sort(others) == [{nil, ["three"], "n3", true}, {nil, ["two"], "n2", true}],
             "stored #{inspect(stored)}"

      assert length(stored) == 3, "stored #{inspect(stored)}"
    end
  end

  # task-a2790da828c791de (#29385 review, KEYLESS). B swaps two keyless
  # rows; A's post, typed on its first draw, edits row 0's rich text. The
  # rich text was held by its owner entry while the notes were written by
  # index, so a stored row carried one row's rich text and the other's note.
  for surface <- [:desk, :studio], how <- ["autosave", "save"], heard <- [:heard, :unheard] do
    @surface surface
    @how how
    @heard heard

    test "#{surface} #{how} #{heard}: B swaps keyless rows; A's stale rich text post leaves no stored row mixed",
         c do
      store(c, %{"rows" => [rown(nil, "one", "n1", true), rown(nil, "two", "n2", false)]})
      a = tab(c, @surface)
      seen = born_seen(a)
      m = seqs(a)
      d = with_seen(draw(a), seen)
      swapped = %{"rows" => [rown(nil, "two", "n2", false), rown(nil, "one", "n1", true)]}

      if @heard == :heard do
        b_saves(c, a, swapped)
      else
        Barkpark.Content.Broadcast.claim_deferred_queue()
        {:ok, _} = Barkpark.Repo.transaction(fn -> store(c, swapped) end)
      end

      a_posts(a, d, [{"doc[rows][0].rt", "<p>one A</p>"}], @how, seenl(m))
      if @heard == :unheard, do: Barkpark.Content.Broadcast.flush_deferred_broadcasts()
      render(a)
      Process.sleep(300)

      stored = rows(stored(c))

      for {_, rt, note, done} <- stored do
        assert {rt, note, done} in [
                 {["one"], "n1", true},
                 {["one A"], "n1", true},
                 {["two"], "n2", false}
               ],
               "a stored row mixes two rows: #{inspect(stored)}"
      end
    end
  end

  # The page's `_bp_seen` after its birth push (`RowConfirmedDigestTest`).
  defp born_seen(a) do
    assert_push_event(a, "bp:form-born", %{seqs: seqs, oks: oks}, 3_000)
    seqs |> Map.put("v", 2) |> Map.put("ok", oks) |> Jason.encode!()
  end

  defp with_seen({inputs, owners, row_drew}, seen),
    do: {Map.put(inputs, "_bp_seen", seen), owners, row_drew}

  defp r(nil, note), do: Map.put(row(nil, [], note), "done", true)
  defp r(text, note), do: rown(nil, text, note, true)
end
