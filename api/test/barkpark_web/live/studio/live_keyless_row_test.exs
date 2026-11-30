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
end
