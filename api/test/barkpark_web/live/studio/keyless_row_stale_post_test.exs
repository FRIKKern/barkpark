defmodule BarkparkWeb.Studio.KeylessRowStalePostTest do
  @moduledoc """
  task-0cd4d5e4c1985a3e (#29349 r2 review, N2). A keyless row goes by its
  index. After A's own move, or A's own removal and undo, B removed a
  keyless row, so another row came to sit at that index. A post A's page
  built before it took B's save named the old rows by index: A's note
  typed in Q was written over P, with no banner.

  Such a row's leaves are not written into the row now there, and A's
  words are shown in the lost banner (`Handlers.KeylessRowDraw`). Each post
  is the page's own: the inputs the editor form draws, with A's edit put
  in.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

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
  defp a_posts(view, {inputs, owners}, edits, how \\ "autosave", seen \\ []) do
    # The first edit is the input the change came from.
    [{target, _} | _] = edits

    params =
      inputs
      |> Map.merge(Map.new(edits))
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(%{"_target" => [target], "_bp_rt_owner" => owners})
      |> then(&if(seen == [], do: &1, else: Map.put(&1, "_bp_rt_seen", seen)))

    EditorPost.hook(view, how, params)
  end

  defp draw(view), do: {drawn(view), owners(view)}

  defp lost(a),
    do:
      for(
        {{:lost, name}, _} <- :sys.get_state(a.pid).socket.assigns[:editor_rt_clash] || %{},
        do: name
      )

  defp held(a), do: Map.keys(:sys.get_state(a.pid).socket.assigns[:editor_rt_held] || %{})

  defp rown(key, text, note, done), do: Map.put(row(key, [text], note), "done", done)

  defp removes(a, index) do
    EditorPost.press(a, "array_op", %{
      "action" => "remove_row",
      "field" => "rows",
      "path" => "doc[rows]",
      "index" => to_string(index)
    })
  end

  # Every bp:rt-remote push A got so far: the last seq per name. Done when
  # each row's rich text has one and the newest number the server gave is
  # here; red when they do not come in 700 ms, since a post on fewer numbers
  # than the page was sent is read another way.
  defp seqs(a, acc \\ %{}, left \\ 70) do
    acc = pushed(a, acc)
    missing = missing(a, acc)

    cond do
      missing == [] ->
        acc

      left == 0 ->
        flunk("bp:rt-remote did not bring A #{Enum.join(missing, ", ")} in 700 ms")

      true ->
        Process.sleep(10)
        seqs(a, acc, left - 1)
    end
  end

  defp pushed(a, acc) do
    %{proxy: {ref, _topic, _}} = a

    receive do
      {^ref, {:push_event, "bp:rt-remote", %{values: vals}}} ->
        pushed(a, Enum.reduce(vals, acc, fn {n, v}, m -> Map.put(m, n, v.seq) end))
    after
      0 -> acc
    end
  end

  defp missing(a, acc) do
    assigns = :sys.get_state(a.pid).socket.assigns
    newest = assigns[:editor_rt_seq]
    rows = Enum.with_index(assigns.editor_form["rows"])
    names = for {_, i} <- rows, n = "doc[rows][#{i}].rt", not is_map_key(acc, n), do: n

    if newest in Map.values(acc), do: names, else: names ++ ["number #{inspect(newest)}"]
  end

  defp seenl(m), do: for({n, s} <- m, do: "#{n}|#{s}")

  defp undo(c, a) do
    mark = %{
      PostIdentity.key() => PostIdentity.value("production", c.type, c.id)
    }

    render_hook(a, "desk-undo", Map.put(mark, "redo", false))
  end

  defp move_up(a, index) do
    EditorPost.press(a, "array_op", %{
      "action" => "move_up",
      "field" => "rows",
      "path" => "doc[rows]",
      "index" => to_string(index)
    })
  end

  for surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @surface surface
    @how how

    # The browser's post (#29386 review, T4 rt): A's move remounts the
    # moved rows' editors, and a remounted wrapper has no `_bp_rt_seen[]`
    # until a value is pushed to it, so the post names only the keyed row's.
    test "#{surface} #{how}: after A's own move, a stale post of Q is not written over P (seen: browser)",
         c do
      p = rown(nil, "pee", "p", true)
      store(c, %{"rows" => [p, rown(nil, "queue", "q", true), rown("r2", "three", "n3", true)]})
      a = tab(c, @surface)
      m = seqs(a)
      move_up(a, 1)
      assert eventually(fn -> rows(stored(c)) |> hd() |> elem(2) == "q" end)
      m = seqs(a, m)
      m = Map.take(m, ["doc[rows][2].rt"])
      d = draw(a)
      b_saves(c, a, %{"rows" => [p, rown("r2", "three", "n3", true)]})
      a_posts(a, d, [{"doc[rows][0].note", "q A"}], @how, seenl(m))

      assert eventually(fn -> lost(a) == ["doc[rows][0].note"] end), "lost #{inspect(lost(a))}"
      assert rows(stored(c)) == [{nil, ["pee"], "p", true}, {"r2", ["three"], "n3", true}]
    end
  end

  # A row only edited by B is not a row moved there (#29386 review, F5):
  # P stays row 0, its rich text B's; A's note in P is written. A row that
  # did move there (F5b: R now at Q's index) is still not written over.
  for surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @surface surface
    @how how

    for {tag, b_rows, stored} <- [
          {"B edits P's rich text and removes R", [{"pee B", "p"}, {"queue", "q"}],
           [{nil, ["pee B"], "p A", true}, {nil, ["queue"], "q", true}]},
          {"B edits P's rich text and removes Q, so R comes to Q's index",
           [{"pee B", "p"}, {"zed", "z"}],
           [{nil, ["pee B"], "p A", true}, {nil, ["zed"], "z", true}]}
        ] do
      @b_rows b_rows
      @stored stored

      test "#{surface} #{how}: F5 #{tag}; A's stale note in P, still row 0: written, nothing lost",
           c do
        store(c, %{
          "rows" => [
            rown(nil, "pee", "p", true),
            rown(nil, "queue", "q", true),
            rown(nil, "zed", "z", true)
          ]
        })

        a = tab(c, @surface)
        m = seqs(a)
        d = draw(a)
        b_saves(c, a, %{"rows" => for({rt, note} <- @b_rows, do: rown(nil, rt, note, true))})
        a_posts(a, d, [{"doc[rows][0].note", "p A"}], @how, seenl(m))

        assert eventually(fn -> rows(stored(c)) == @stored end), inspect(rows(stored(c)))
        assert lost(a) == []
      end
    end

    test "#{surface} #{how}: F5b B removes Q, so R comes to Q's index; A's stale note in Q: not written over R",
         c do
      store(c, %{
        "rows" => [
          rown(nil, "pee", "p", true),
          rown(nil, "queue", "q", true),
          rown(nil, "zed", "z", true)
        ]
      })

      a = tab(c, @surface)
      m = seqs(a)
      d = draw(a)
      b_saves(c, a, %{"rows" => [rown(nil, "pee", "p", true), rown(nil, "zed", "z", true)]})
      a_posts(a, d, [{"doc[rows][1].note", "q A"}], @how, seenl(m))

      assert eventually(fn -> lost(a) == ["doc[rows][1].note"] end), "lost #{inspect(lost(a))}"
      assert rows(stored(c)) == [{nil, ["pee"], "p", true}, {nil, ["zed"], "z", true}]
    end
  end

  # The desk's undo (`desk-undo`). P's rich text the post carries is held,
  # the store kept, as a moved list's rich text is (`KeylessShift`), even
  # when A did not type in it.
  for {what, edit, lost, held} <- [
        {"note", {"doc[rows][0].note", "p A"}, ["doc[rows][0].note"], ["doc[rows][0].rt"]},
        {"rich text", {"doc[rows][0].rt", "<p>pee A</p>"}, [], ["doc[rows][0].rt"]}
      ],
      how <- ["autosave", "save"] do
    @edit edit
    @lost lost
    @held held
    @how how

    test "desk #{how}: after A's own removal and undo, a stale post of P's #{what} is not written over Q",
         c do
      q = rown(nil, "queue", "q", true)
      store(c, %{"rows" => [rown(nil, "pee", "p", true), q, rown("r2", "three", "n3", true)]})
      a = tab(c, :desk)
      m = seqs(a)
      removes(a, 0)
      assert eventually(fn -> length(stored(c)["rows"]) == 2 end)
      undo(c, a)
      assert eventually(fn -> length(stored(c)["rows"]) == 3 end)
      m = seqs(a, m)
      d = draw(a)
      b_saves(c, a, %{"rows" => [q, rown("r2", "three", "n3", true)]})
      a_posts(a, d, [@edit], @how, seenl(m))

      assert eventually(fn -> {lost(a), held(a)} == {@lost, @held} end),
             "lost #{inspect(lost(a))}, held #{inspect(held(a))}"

      assert rows(stored(c)) == [{nil, ["queue"], "q", true}, {"r2", ["three"], "n3", true}]
    end
  end

  # A Save after typing follows the flushed autosave: the same stale draw
  # goes out twice (#29386 r2 review, T4as; task-ae0d404a69599b8f). The
  # autosave is dropped to the banner; the Save must not then write it.
  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: after A's own move, the stale Q autosaved then Saved is not written over P (seen: browser)",
         c do
      p = rown(nil, "pee", "p", true)
      store(c, %{"rows" => [p, rown(nil, "queue", "q", true), rown("r2", "three", "n3", true)]})
      a = tab(c, @surface)
      m = seqs(a)
      move_up(a, 1)
      assert eventually(fn -> rows(stored(c)) |> hd() |> elem(2) == "q" end)
      m = seqs(a, m)
      m = Map.take(m, ["doc[rows][2].rt"])
      d = draw(a)
      b_saves(c, a, %{"rows" => [p, rown("r2", "three", "n3", true)]})
      a_posts(a, d, [{"doc[rows][0].note", "q A"}], "autosave", seenl(m))
      assert eventually(fn -> lost(a) == ["doc[rows][0].note"] end), "lost #{inspect(lost(a))}"
      a_posts(a, d, [{"doc[rows][0].note", "q A"}], "save", seenl(m))

      assert rows(stored(c)) == [{nil, ["pee"], "p", true}, {"r2", ["three"], "n3", true}]
      assert lost(a) == ["doc[rows][0].note"]
    end
  end

  test "desk: after A's own removal and undo, the stale P autosaved then Saved is not written over Q (T3)",
       c do
    q = rown(nil, "queue", "q", true)
    store(c, %{"rows" => [rown(nil, "pee", "p", true), q, rown("r2", "three", "n3", true)]})
    a = tab(c, :desk)
    m = seqs(a)
    removes(a, 0)
    assert eventually(fn -> length(stored(c)["rows"]) == 2 end)
    undo(c, a)
    assert eventually(fn -> length(stored(c)["rows"]) == 3 end)
    m = seqs(a, m)
    d = draw(a)
    b_saves(c, a, %{"rows" => [q, rown("r2", "three", "n3", true)]})
    a_posts(a, d, [{"doc[rows][0].note", "p A"}], "autosave", seenl(m))
    assert eventually(fn -> lost(a) == ["doc[rows][0].note"] end), "lost #{inspect(lost(a))}"
    a_posts(a, d, [{"doc[rows][0].note", "p A"}], "save", seenl(m))

    assert rows(stored(c)) == [{nil, ["queue"], "q", true}, {"r2", ["three"], "n3", true}]
    assert lost(a) == ["doc[rows][0].note"]
  end

  test "a keyless row's note still writes by index when no row moved (desk, autosave)", c do
    store(c, %{"rows" => [rown(nil, "pee", "p", true), rown(nil, "queue", "q", true)]})
    a = tab(c, :desk)
    d = draw(a)
    a_posts(a, d, [{"doc[rows][1].note", "q A"}])

    assert eventually(fn ->
             rows(stored(c)) == [{nil, ["pee"], "p", true}, {nil, ["queue"], "q A", true}]
           end),
           "stored #{inspect(rows(stored(c)))}"

    assert lost(a) == []
  end
end
