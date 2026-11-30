defmodule BarkparkWeb.Studio.LiveKeylessRowTest do
  @moduledoc """
  task-f05ca7af500ceee6 (#30024 review). On a live socket, no rejoin, B
  writes the string of a row that names no one row: one with no `_key`, or
  a `_key` another row shares. A's page did not take B's value (A types in
  that row, or A's row save did not land). A keyed row's post typed on the
  old value is held (`RemoteValues.row_lagging?/4`); this one was written
  over B's words with no banner. It is pushed and numbered now as a keyed
  row's is, and held the same way (`PlainRowText`).

  The page is modelled as bp-array-focus.js keeps `_bp_seen`, as in
  `RowConfirmedDigestTest`: the form's drawn value, then `onBorn`, then the
  remote-values push (`takeFocused` sets a focused input still showing the
  old value; an input showing the pushed value takes its number).
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  import BarkparkWeb.RowRejoinPage
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live
  @n0 "doc[rows][0].note"
  @n1 "doc[rows][1].note"

  setup %{conn: conn}, do: setup_rows(conn, :list)

  defp keyless(note), do: %{"_type" => "row", "note" => note}

  # The two shapes of a row that names no one row: [r0, r1] and B's write
  # of r0's note.
  defp rows(:keyless, n0, n1), do: [keyless(n0), keyless(n1)]
  defp rows(:shared, n0, n1), do: [row("k", n0), row("k", n1)]

  defp doc_notes(c) do
    {doc, _, _} = Barkpark.Content.fetch_doc_with_draft(c.type, c.id, "production")
    Enum.map(doc.content["rows"], & &1["note"])
  end

  defp drawn_seen(view) do
    [value] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(input[name="_bp_seen"]))
      |> LazyHTML.attribute("value")

    Jason.decode!(value)
  end

  defp born(view, seen, inputs) do
    assert_push_event(view, "bp:form-born", %{values: values, seqs: seqs, oks: oks}, 3_000)

    Enum.reduce(seqs, Map.put(seen, "v", 2), fn {name, seq}, seen ->
      shown = Map.get(inputs, name)

      cond do
        is_nil(shown) or shown == values[name] -> seen |> Map.put(name, seq) |> take_ok(name, oks)
        Map.has_key?(seen, name) -> seen
        true -> Map.put(seen, name, 0)
      end
    end)
  end

  defp take_ok(seen, name, oks) do
    case oks[name] do
      ok when is_binary(ok) -> Map.update(seen, "ok", %{name => ok}, &Map.put(&1, name, ok))
      _ -> seen
    end
  end

  # The remote-values push, as the page takes it: the focused input A types
  # in is set when it still shows `was`; every other input shows the
  # pushed value (LiveView patches an input that is not focused). Each
  # input showing the pushed value takes its number and digest. No push:
  # the page is as it was.
  defp remote_taken(view, inputs, seen, focused) do
    %{proxy: {ref, _topic, _}} = view

    receive do
      {^ref, {:push_event, "bp:form-remote-values", %{values: values} = push}} ->
        inputs =
          Enum.reduce(values, inputs, fn
            {^focused, %{value: v, was: was}}, acc ->
              if acc[focused] == was, do: Map.put(acc, focused, v), else: acc

            {name, %{value: v}}, acc ->
              Map.put(acc, name, v)
          end)

        seen =
          Enum.reduce(push[:seqs] || %{}, seen, fn {name, [_was, now]}, seen ->
            if inputs[name] == values[name].value,
              do: seen |> Map.put(name, now) |> take_ok(name, push[:oks] || %{}),
              else: seen
          end)

        {inputs, seen}
    after
      500 -> {inputs, seen}
    end
  end

  defp a_posts(view, inputs, seen, words, at) do
    params =
      inputs
      |> Map.put(at, words)
      |> Map.merge(%{"_target" => [at], "_bp_seen" => Jason.encode!(seen)})

    EditorPost.hook(view, "autosave", params)
    render(view)
  end

  # A's live page, born on `rows`.
  defp live_page(c, surface, rows) do
    store(c, rows)
    a = tab(c, surface)
    inputs = drawn(a)
    {a, inputs, born(a, drawn_seen(a), inputs)}
  end

  # B's write through the store; A's socket takes it.
  defp b_writes(c, a, rows) do
    store(c, rows)
    want = Enum.map(rows, & &1["note"])

    assert eventually(fn ->
             render(a) && Enum.map(assigns(a).editor_form["rows"], & &1["note"]) == want
           end)
  end

  defp told?(a), do: assigns(a)[:doc_conflict] == true

  for surface <- [:desk, :studio], kind <- [:keyless, :shared] do
    @surface surface
    @kind kind

    test "#{surface} #{kind} live: A types in r0, B writes r0's note: A's post is held, B's kept",
         c do
      {a, inputs, seen} = live_page(c, @surface, rows(@kind, "n1", "n2"))
      # A's unsent words in r0: the push finds A's input not showing "n1".
      inputs = Map.put(inputs, @n0, "n1 A")
      b_writes(c, a, rows(@kind, "nB", "n2"))
      {inputs, seen} = remote_taken(a, inputs, seen, @n0)

      a_posts(a, inputs, seen, "n1 AX", @n0)

      # On main: "n1 AX" written over "nB", no banner.
      assert doc_notes(c) == ["nB", "n2"]
      assert told?(a)
    end

    test "#{surface} #{kind} live: A autosaved in r0 and typed on, B writes r0's note: A's next post is held, B's kept",
         c do
      {a, inputs, seen} = live_page(c, @surface, rows(@kind, "n1", "n2"))
      a_posts(a, inputs, seen, "n1 A", @n0)
      assert eventually(fn -> doc_notes(c) == ["n1 A", "n2"] end)
      # A typed on, unsent: the push finds A's input not showing "n1 A".
      inputs = Map.put(inputs, @n0, "n1 A+")
      b_writes(c, a, rows(@kind, "nB", "n2"))
      {inputs, seen} = remote_taken(a, inputs, seen, @n0)

      a_posts(a, inputs, seen, "n1 AX", @n0)

      assert doc_notes(c) == ["nB", "n2"]
      assert told?(a)
    end

    test "#{surface} #{kind} dirty: A's r0 save did not land, B writes r0's note: A's next post is held, B's kept",
         c do
      {a, inputs, seen} = live_page(c, @surface, rows(@kind, "n1", "n2"))

      :sys.replace_state(a.pid, fn state ->
        s = state.socket
        form = put_in(s.assigns.editor_form, ["rows", Access.at(0), "note"], "n1 A")

        assigns =
          Map.merge(s.assigns, %{
            editor_dirty: true,
            editor_unsaved_keys: MapSet.new(["rows"]),
            editor_form: form
          })

        %{state | socket: %{s | assigns: assigns}}
      end)

      store(c, rows(@kind, "nB", "n2"))
      assert eventually(fn -> told?(a) end), "B's frame raised no banner: no test"
      inputs = Map.put(inputs, @n0, "n1 A")
      {inputs, seen} = remote_taken(a, inputs, seen, @n0)

      a_posts(a, inputs, seen, "n1 AX", @n0)

      assert doc_notes(c) == ["nB", "n2"]
      assert told?(a)
    end

    # Controls: A's page took B's value, or B wrote another row.
    test "#{surface} #{kind} live control: B writes r0's note, A's page shows it and A types on it: written",
         c do
      {a, inputs, seen} = live_page(c, @surface, rows(@kind, "n1", "n2"))
      b_writes(c, a, rows(@kind, "nB", "n2"))
      # A's input showed B's value (the push, or LiveView's patch).
      inputs = Map.put(inputs, @n0, "nB")
      {inputs, seen} = remote_taken(a, inputs, seen, @n0)

      a_posts(a, inputs, seen, "nBX", @n0)

      assert eventually(fn -> doc_notes(c) == ["nBX", "n2"] end), inspect(doc_notes(c))
      refute told?(a)
    end

    test "#{surface} #{kind} live control: B writes r1's note, A types in r0: both kept, no banner",
         c do
      {a, inputs, seen} = live_page(c, @surface, rows(@kind, "n1", "n2"))
      b_writes(c, a, rows(@kind, "n1", "nB"))
      {inputs, seen} = remote_taken(a, Map.put(inputs, @n1, "nB"), seen, @n0)

      a_posts(a, inputs, seen, "n1 A", @n0)

      assert eventually(fn -> doc_notes(c) == ["n1 A", "nB"] end), inspect(doc_notes(c))
      refute told?(a)
    end
  end

  # task-f8b0e61c798e9f49 (#30544 review, Q6). Keyless rows are paired by
  # index, so B's change was noted against A's row at that index although
  # A's dirty form held another row count: n1, which no one changed, went.
  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface} dirty: A's unsaved row in front, B writes r1: n1 survives, B's change is noted at no index",
         c do
      {a, inputs, seen} = live_page(c, @surface, rows(:keyless, "n1", "n2"))
      dirty(a, &[keyless("A-new") | &1])

      store(c, rows(:keyless, "n1", "nB"))
      assert eventually(fn -> told?(a) end), "B's frame raised no banner: no test"
      assert noted(a) == []

      {_, seen} = remote_taken(a, inputs, seen, nil)
      page = Map.merge(shift(inputs), %{"doc[rows][0]._type" => "row", @n0 => "A-new"})
      a_posts(a, page, seen, "A-new!", @n0)

      # On main: ["A-new!", "nB", "n2"]; A's banner held "n1".
      assert eventually(fn -> Enum.take(doc_notes(c), 2) == ["A-new!", "n1"] end),
             inspect(doc_notes(c))
    end

    test "#{surface} dirty: A typed in r1, B adds a row in front: B's change is noted at no index",
         c do
      {a, _inputs, _seen} = live_page(c, @surface, rows(:keyless, "n1", "n2"))
      dirty(a, &List.update_at(&1, 1, fn r -> Map.put(r, "note", "n2 A") end))

      store(c, [keyless("nB") | rows(:keyless, "n1", "n2")])
      assert eventually(fn -> told?(a) end), "B's frame raised no banner: no test"

      # On main: r0 noted n1 -> nB, r1 noted n2 -> n1.
      assert noted(a) == []
    end

    # task-8527909c476dd3ef (#30698 review, Q8). A row B appends shifts no
    # row before it: B's change to r0 is still noted, as with equal counts.
    test "#{surface} dirty: A typed in r0, B edits r0 and appends a row: r0 is noted, A's post is held, B's r0 kept",
         c do
      {a, inputs, seen} = live_page(c, @surface, rows(:keyless, "n1", "n2"))
      dirty(a, &List.update_at(&1, 0, fn r -> Map.put(r, "note", "n1 A") end))

      store(c, rows(:keyless, "nB", "n2") ++ [keyless("n3")])
      assert eventually(fn -> told?(a) end), "B's frame raised no banner: no test"
      assert noted(a) == [["rows", 0, "note"]]

      {_, seen} = remote_taken(a, inputs, seen, nil)
      a_posts(a, Map.put(inputs, @n0, "n1 A"), seen, "n1 AX", @n0)

      # On #30698: ["n1 AX", "n2"], B's r0 gone and the banner cleared.
      assert hd(doc_notes(c)) == "nB", inspect(doc_notes(c))
      assert told?(a)
    end

    # task-83c93b7f1abd27eb (#30935 review, Q11). One save of B's puts a row
    # in front and edits the row it pushed down: neither row is found again
    # unchanged, yet the shift starts at r0.
    test "#{surface} dirty: A typed in r0, one B save puts a row in front and edits the row it pushed down: noted at no index",
         c do
      {a, _inputs, _seen} = live_page(c, @surface, rows(:keyless, "n1", "n2"))
      dirty(a, &List.update_at(&1, 0, fn r -> Map.put(r, "note", "n1 A") end))

      store(c, [keyless("nX"), keyless("n1 B"), keyless("n2")])

      # Noted nowhere, but not silent: A is told of B's frame.
      assert eventually(fn -> told?(a) end), "B's frame raised no clash banner"
      assert render(a) =~ "Updated by another user"

      # On #30935: r0 noted n1 -> nX, B's new row against A's r0.
      assert noted(a) == []
    end

    # #31242 review, Q12 and Q10b: B edits r0 and drops a row in one save.
    # Places 0 and 1 tie, and under each B changed or dropped A's r0: r0 is
    # noted against B's r0, and A's post is held, as on main.
    for {name, base, theirs} <- [
          {"Q12: B edits r0 and drops the last row", ["n1", "n2"], ["nB"]},
          {"Q10b: B edits r0 and drops the middle row", ["n1", "n2", "n3"], ["nB", "n3"]}
        ] do
      @base base
      @theirs theirs

      test "#{surface} dirty: A typed in r0, #{name}: r0 is noted, A's post is held, B's r0 kept",
           c do
        {a, inputs, seen} = live_page(c, @surface, Enum.map(@base, &keyless/1))
        dirty(a, &List.update_at(&1, 0, fn r -> Map.put(r, "note", "n1 A") end))

        store(c, Enum.map(@theirs, &keyless/1))
        assert eventually(fn -> told?(a) end), "B's frame raised no clash banner"
        assert noted(a) == [["rows", 0, "note"]]

        {_, seen} = remote_taken(a, inputs, seen, nil)
        a_posts(a, Map.put(drawn(a), @n0, "n1 A"), seen, "n1 AX", @n0)

        # On f34fd00d92: nothing noted, A's post saved "n1 AX" over B's nB.
        assert hd(doc_notes(c)) == "nB", inspect(doc_notes(c))
        assert told?(a)
      end
    end

    # Two places change as many rows: B edited r0 and added a copy of the
    # last row, at r2 or at r3. Both pair r0 by index, so r0 is noted; no
    # row from r2 on is. A is told.
    test "#{surface} dirty: A typed in r0, B edits r0 and adds a copy of the last row: a tie after r0, r0 noted, banner shown",
         c do
      {a, _inputs, _seen} =
        live_page(c, @surface, [keyless("n1"), keyless("n2"), keyless("n3")])

      dirty(a, &List.update_at(&1, 0, fn r -> Map.put(r, "note", "n1 A") end))

      store(c, [keyless("nB"), keyless("n2"), keyless("n3"), keyless("n3")])

      assert eventually(fn -> told?(a) end), "B's frame raised no clash banner"
      assert noted(a) == [["rows", 0, "note"]]
    end

    # The shift starts at B's row in front, though B also changed a row
    # after it: no index is noted.
    test "#{surface} dirty: A typed in r1, B adds a row in front and edits the last: noted at no index",
         c do
      {a, _inputs, _seen} = live_page(c, @surface, rows(:keyless, "n1", "n2"))
      dirty(a, &List.update_at(&1, 1, fn r -> Map.put(r, "note", "n2 A") end))

      store(c, [keyless("nF") | rows(:keyless, "n1", "nB")])
      assert eventually(fn -> told?(a) end), "B's frame raised no banner: no test"

      assert noted(a) == []
    end
  end

  defp dirty(a, rows_fun) do
    :sys.replace_state(a.pid, fn state ->
      s = state.socket
      form = update_in(s.assigns.editor_form, ["rows"], rows_fun)

      assigns =
        Map.merge(s.assigns, %{
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["rows"]),
          editor_form: form
        })

      %{state | socket: %{s | assigns: assigns}}
    end)
  end

  # The row strings this socket remembered as another editor's write.
  defp noted(a) do
    {_doc, history} = assigns(a)[:editor_remote_history] || {nil, %{}}

    for {[_, _, _] = path, entries} <- history,
        Enum.any?(entries, &match?({_, _, :push}, &1)),
        do: path
  end

  # A's page after the row A added in front: each row input one place on.
  defp shift(inputs) do
    Map.new(inputs, fn {name, v} ->
      case Regex.run(~r/^doc\[rows\]\[(\d+)\](.*)$/, name) do
        [_, i, rest] -> {"doc[rows][#{String.to_integer(i) + 1}]#{rest}", v}
        _ -> {name, v}
      end
    end)
  end
end
