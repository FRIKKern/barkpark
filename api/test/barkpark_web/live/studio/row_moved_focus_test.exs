defmodule BarkparkWeb.Studio.RowMovedFocusTest do
  @moduledoc """
  task-7fbf731712a3ab96. A's caret rests in r1, the document's only row. B
  puts r0 in front of it and saves. A types X. A's X lands in A's row r1,
  and B's r0 keeps B's words.

  The page matches elements by id. A row's text input was named by the
  row's index, so after B's insert A's focused input, with A's words, sat
  in B's new row r0 (`__row_moved_focus.test.mjs` shows it with the morphdom
  LiveView ships). The push of B's save then set B's words under A's caret,
  and A's X went into B's row. Its id now names the row's key, so the input
  moves with its row. A row string's push names its row too (`key`), so the
  page sets only that row's input, also when it reads the push before the
  patch that moves the rows.

  A's page is modelled as the browser runs it: after a patch, the focused
  input is the element with the id it had, keeping its value; a push sets
  it while it shows exactly `was`, and only for its own row's key
  (bp-array-focus.js `takeFocused`); `_bp_seen` as `recordSeen` writes it.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText, only: [eventually: 1]
  import BarkparkWeb.RowRejoinPage
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  setup %{conn: conn}, do: setup_rows(conn, :list)

  # The note inputs as the page draws them: id => %{name, value, key}.
  defp note_inputs(view) do
    html = view |> render() |> LazyHTML.from_fragment()

    for li <- LazyHTML.query(html, "#editor-form li[data-row-key]"),
        [key] = LazyHTML.attribute(li, "data-row-key"),
        input <- LazyHTML.query(li, ~s(input[name$=".note"])),
        into: %{} do
      [id] = LazyHTML.attribute(input, "id")
      [name] = LazyHTML.attribute(input, "name")
      {id, %{name: name, value: List.first(LazyHTML.attribute(input, "value")), key: key}}
    end
  end

  defp seen(view) do
    [value] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(input[name="_bp_seen"]))
      |> LazyHTML.attribute("value")

    Jason.decode!(value)
  end

  # A's page after its load: A's caret rests in the input of row `key`.
  defp opened(c, surface, key) do
    a = tab(c, surface)
    assert_push_event(a, "bp:form-born", %{seqs: seqs}, 3_000)
    seen = Enum.reduce(seqs, Map.put(seen(a), "v", 2), fn {n, s}, acc -> Map.put(acc, n, s) end)
    {id, el} = Enum.find(note_inputs(a), fn {_id, el} -> el.key == key end)
    {a, %{id: id, name: el.name, value: el.value, key: key, seen: seen}}
  end

  # The patch: the focused element is the one with its id, its value kept.
  defp patched(a, focus) do
    case note_inputs(a)[focus.id] do
      %{} = el -> %{focus | name: el.name, key: el.key}
      nil -> flunk("the patch removed A's focused input #{focus.id}")
    end
  end

  # Each `bp:form-remote-values` since: `takeFocused` then `recordSeen`.
  defp pushes(a, focus) do
    %{proxy: {ref, _topic, _}} = a

    receive do
      {^ref, {:push_event, "bp:form-remote-values", %{values: values} = p}} ->
        focus =
          case values[focus.name] do
            %{value: v, was: w} = change when is_binary(v) and w == focus.value ->
              if is_binary(change[:key]) and change[:key] != focus.key,
                do: focus,
                else: %{focus | value: v}

            _ ->
              focus
          end

        drawn = drawn(a)

        seen =
          Enum.reduce(p[:seqs] || %{}, focus.seen, fn {name, [was_seq, now]}, seen ->
            shown = if name == focus.name, do: focus.value, else: drawn[name]

            cond do
              shown == values[name].value -> Map.put(seen, name, now)
              Map.has_key?(seen, name) -> seen
              true -> Map.put(seen, name, was_seq)
            end
          end)

        pushes(a, %{focus | seen: seen})

      {^ref, {:push_event, _, _}} ->
        pushes(a, focus)
    after
      300 -> focus
    end
  end

  # B puts r0 in front of r1 and saves; A's page hears it.
  defp b_inserts(c, a) do
    store(c, [row("r0", "n0"), row("r1", "n1")])

    assert eventually(fn ->
             render(a)
             Enum.map(assigns(a).editor_form["rows"] || [], & &1["_key"]) == ["r0", "r1"]
           end)
  end

  # A's next key, posted as the form reads it.
  defp types(a, focus, text) do
    params =
      a
      |> drawn()
      |> Map.put(focus.name, focus.value <> text)
      |> Map.merge(%{"_target" => [focus.name], "_bp_seen" => Jason.encode!(focus.seen)})

    EditorPost.hook(a, "autosave", params)
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: the patch then the push: A's X lands in A's row, B's row keeps its words",
         c do
      store(c, [row("r1", "n1")])
      {a, focus} = opened(c, @surface, "r1")
      b_inserts(c, a)
      focus = a |> patched(focus) |> then(&pushes(a, &1))
      assert focus.key == "r1", "A's caret went into B's row #{focus.key}"
      types(a, focus, "X")
      assert eventually(fn -> notes(c) == [{"r0", "n0"}, {"r1", "n1X"}] end), inspect(notes(c))
    end

    test "#{surface}: the push read before the patch: A's input keeps A's words", c do
      store(c, [row("r1", "n1")])
      {a, focus} = opened(c, @surface, "r1")
      b_inserts(c, a)
      focus = a |> pushes(focus) |> then(&patched(a, &1))
      assert focus.value == "n1", "B's words were set in A's input"
      types(a, focus, "X")
      assert eventually(fn -> notes(c) == [{"r0", "n0"}, {"r1", "n1X"}] end), inspect(notes(c))
    end
  end

  # A page drawn before this has its row strings under index ids, and its
  # rich text under key ids (`data-bp-rt-ids="key"`). Its rejoin after the
  # deploy keeps the index ids, so the page keeps its inputs and what was
  # typed while the socket was down.
  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: a page drawn with index row ids rejoins with them; one drawn by key keeps key ids",
         c do
      store(c, [row("r1", "n1")])
      a = tab(c, @surface)

      ids_attr = fn v ->
        v
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#editor-form")
        |> LazyHTML.attribute("data-bp-rt-ids")
      end

      assert ids_attr.(a) == ["languages"]
      [keyed] = Map.keys(note_inputs(a))
      refute keyed =~ "rows-0-"

      old = rejoined(c, @surface, put_in(join_params(a), ["_bp_form", "ids"], "key"))
      assert Map.keys(note_inputs(old)) == ["f-doc-rows-0-row-note"]
      assert ids_attr.(old) == ["key"]

      again = rejoined(c, @surface, put_in(join_params(a), ["_bp_form", "ids"], "rows"))
      assert Map.keys(note_inputs(again)) == [keyed]
    end
  end
end
