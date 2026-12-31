defmodule BarkparkWeb.Studio.RowConfirmedDigestTest do
  @moduledoc """
  task-cdaec859d77b6f38 and task-56414a7170c86c14: B puts a row in front of
  A's, or takes one out, and B's change leaves A's row as it was. A's next
  post in its row was held with a banner until a Save:

    * after a socket rejoin (the new socket cannot read the old socket's
      number for the row);
    * on a live socket, once A had autosaved in the row (the number is the
      birth one, and A's own autosave never moved it).

  A row string's `ok` digest is bound to its row (`RowConfirmed`) and read
  when the store holds the row elsewhere. B also writing A's row is still
  held, as is B writing it back to a value A's page was confirmed earlier.

  The page is modelled as bp-array-focus.js keeps `_bp_seen`: the form's
  drawn value, then `onBorn` (an input showing the pushed value takes its
  number and digest, one showing other text keeps its own or reports 0),
  then `onConfirmed` (every digest is taken).
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  import BarkparkWeb.RowRejoinPage
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowConfirmed

  @moduletag :studio_live
  @n0 "doc[rows][0].note"
  @n1 "doc[rows][1].note"

  setup %{conn: conn} = ctx, do: setup_rows(conn, ctx[:shape])

  defp form_node(view), do: view |> render() |> LazyHTML.from_fragment()

  # `_bp_seen` as the form draws it (`RemoteValues.seen_value/1`).
  defp drawn_seen(view) do
    [value] =
      view
      |> form_node()
      |> LazyHTML.query(~s(input[name="_bp_seen"]))
      |> LazyHTML.attribute("value")

    Jason.decode!(value)
  end

  # `onBorn`: a field showing the pushed value (or none drawn) takes its
  # number and digest; one showing other text keeps its own, or reports 0.
  defp born(view, seen, inputs) do
    assert_push_event(view, "bp:form-born", %{values: values, seqs: seqs, oks: oks}, 3_000)

    Enum.reduce(seqs, Map.put(seen, "v", 2), fn {name, seq}, seen ->
      shown = Map.get(inputs, name)

      cond do
        is_nil(shown) or shown == values[name] ->
          seen |> Map.put(name, seq) |> take_ok(name, oks)

        Map.has_key?(seen, name) ->
          seen

        true ->
          Map.put(seen, name, 0)
      end
    end)
  end

  defp take_ok(seen, name, oks) do
    case oks[name] do
      ok when is_binary(ok) -> Map.update(seen, "ok", %{name => ok}, &Map.put(&1, name, ok))
      _ -> seen
    end
  end

  # `onConfirmed`: every digest pushed since is taken. After a held post
  # none is due, so that wait is the full one.
  defp confirmed(view, seen, wait \\ 300) do
    %{proxy: {ref, _topic, _}} = view

    receive do
      {^ref, {:push_event, "bp:form-confirmed", %{oks: oks}}} ->
        confirmed(view, take_oks(seen, oks), wait)
    after
      wait -> seen
    end
  end

  # The same after an autosave that landed: it sends the digest of the input
  # at `at` (`RowConfirmed.confirm/4`) with its reply, and is red without it.
  defp confirmed_at(view, seen, at) do
    %{proxy: {ref, _topic, _}} = view

    assert_receive {^ref, {:push_event, "bp:form-confirmed", %{oks: %{^at => _} = oks}}},
                   300,
                   "A's autosave confirmed no digest of #{at}: no test"

    confirmed(view, take_oks(seen, oks), 0)
  end

  defp take_oks(seen, oks), do: Enum.reduce(Map.keys(oks), seen, &take_ok(&2, &1, oks))

  # `onRemoteValues` for the input `focused` A types in: `takeFocused` sets
  # it to the pushed value when it still shows `was`, and `recordSeen` takes
  # the number and digest of a value the input shows.
  defp remote_taken(view, inputs, seen, focused) do
    assert_push_event(view, "bp:form-remote-values", %{values: values} = push, 3_000)
    seqs = push[:seqs] || %{}

    inputs =
      case values[focused] do
        %{value: value, was: was} when is_binary(value) ->
          if inputs[focused] == was, do: Map.put(inputs, focused, value), else: inputs

        _ ->
          inputs
      end

    seen =
      Enum.reduce(seqs, seen, fn {name, [_was, now]}, seen ->
        if inputs[name] == values[name].value,
          do: seen |> Map.put(name, now) |> take_ok(name, push[:oks] || %{}),
          else: seen
      end)

    {inputs, seen}
  end

  defp a_posts(view, inputs, seen, words, at) do
    params =
      inputs
      |> Map.put(at, words)
      |> Map.merge(%{"_target" => [at], "_bp_seen" => Jason.encode!(seen)})

    EditorPost.hook(view, "autosave", params)
  end

  # A's live page, born, after A autosaved `words` in the row at `at`.
  defp autosaved(c, surface, rows, at, words) do
    store(c, rows)
    a = tab(c, surface)
    inputs = drawn(a)
    seen = born(a, drawn_seen(a), inputs)
    a_posts(a, inputs, seen, words, at)
    assert eventually(fn -> words in Enum.map(notes(c), &elem(&1, 1)) end)
    {a, Map.put(inputs, at, words), confirmed_at(a, seen, at)}
  end

  # A's page born on [r1 "n1"], its socket dirty as after a save of `key`
  # that did not land (`Fields.settle_unsaved/2`): the form as `edit` makes
  # it, `key` unsaved (as `DeskCleanRemoteSaveTest`'s control sets it).
  defp dirty_on(c, surface, key, edit) do
    store(c, [row("r1", "n1")])
    a = tab(c, surface)
    inputs = drawn(a)
    seen = born(a, drawn_seen(a), inputs)

    :sys.replace_state(a.pid, fn state ->
      s = state.socket

      assigns =
        Map.merge(s.assigns, %{
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new([key]),
          editor_form: edit.(s.assigns.editor_form)
        })

      %{state | socket: %{s | assigns: assigns}}
    end)

    {a, inputs, seen}
  end

  # B's write through the store; A's socket hears it.
  defp b_writes(c, a, rows) do
    store(c, rows)

    assert eventually(fn ->
             render(a) && length(assigns(a).editor_form["rows"]) == length(rows)
           end)
  end

  test "a row string's digest is bound to its row: the same text in another row is not it" do
    refute RowConfirmed.digest("r1", "note", "n1") == RowConfirmed.digest("r0", "note", "n1")
    refute RowConfirmed.digest("r1", "note", "n1") == RowConfirmed.digest("r1", "other", "n1")
  end

  # The one test on a map-of array too: `RowPath` reads a row's place there.
  for {shape, surface} <- [{:list, :desk}, {:list, :studio}, {:map, :desk}] do
    @surface surface

    # P6d after an autosave: B wrote A's row. Held, as before.
    @tag shape: shape
    test "#{shape}-of #{surface} live: A autosaved, B puts a row in front and writes A's row: held, B's note kept",
         c do
      {a, inputs, seen} = autosaved(c, @surface, [row("r1", "n1")], @n0, "n1 A")
      b_writes(c, a, [row("r0", "n0"), row("r1", "nB")])

      a_posts(a, inputs, seen, "n1 AB", @n0)

      assert notes(c) == [{"r0", "n0"}, {"r1", "nB"}]
      assert held?(a)
    end
  end

  for {shape, surface} <- [{:list, :desk}, {:list, :studio}] do
    @surface surface

    # task-56414a7170c86c14, P6e.
    @tag shape: shape
    test "#{shape}-of #{surface} live: A autosaved in its row, B puts a row in front: A's next post lands in A's row, no hold",
         c do
      {a, inputs, seen} = autosaved(c, @surface, [row("r1", "n1")], @n0, "n1 A")
      b_writes(c, a, [row("r0", "n0"), row("r1", "n1 A")])

      a_posts(a, inputs, seen, "n1 AB", @n0)

      # On main: held with a banner until a Save, r1 kept "n1 A".
      assert eventually(fn -> notes(c) == [{"r0", "n0"}, {"r1", "n1 AB"}] end)
      refute held?(a)
    end

    # task-56414a7170c86c14, P6g.
    @tag shape: shape
    test "#{shape}-of #{surface} live: A autosaved in its row, B takes out the row in front: no hold",
         c do
      {a, inputs, seen} =
        autosaved(c, @surface, [row("r0", "n0"), row("r1", "n1")], @n1, "n1 A")

      b_writes(c, a, [row("r1", "n1 A")])

      a_posts(a, inputs, seen, "n1 AB", @n1)

      assert eventually(fn -> notes(c) == [{"r1", "n1 AB"}] end)
      refute held?(a)
    end

    # task-31ff92f48c200868 (Z4): B writes A's row at the same index while A
    # types, no move. Seen in a two-tab browser on a1373bee82: A's focused
    # input kept "n1 A" (the diff's value="nB" is not put in a focused
    # input, and no remote-values push came), A's `_bp_seen` kept its
    # numbers and the digest of "n1 A", and A's next key wrote "n1 AX" over
    # B's "nB" with no hold and no banner.
    @tag shape: shape
    test "#{shape}-of #{surface} live: A autosaved, B writes A's row at the same index: held, B's note kept",
         c do
      {a, inputs, seen} = autosaved(c, @surface, [row("r1", "n1")], @n0, "n1 A")
      store(c, [row("r1", "nB")])

      assert eventually(fn ->
               render(a) && Enum.map(assigns(a).editor_form["rows"], & &1["note"]) == ["nB"]
             end)

      a_posts(a, inputs, seen, "n1 AX", @n0)

      assert notes(c) == [{"r1", "nB"}]
      assert held?(a)
    end

    # The same write, with the page as the browser runs it: the push sets
    # A's focused input to B's "nB" (`takeFocused`), and A's next key is
    # typed on it. Written, no hold: as the title, where A's focused input
    # shows B's value and the next key goes on top of it.
    @tag shape: shape
    test "#{shape}-of #{surface} live: A autosaved, B writes A's row at the same index: the push shows nB, A types on it, written",
         c do
      {a, inputs, seen} = autosaved(c, @surface, [row("r1", "n1")], @n0, "n1 A")
      store(c, [row("r1", "nB")])

      {inputs, seen} = remote_taken(a, inputs, seen, @n0)
      assert inputs[@n0] == "nB", "no push set A's focused row input to B's value"

      a_posts(a, inputs, seen, "nBX", @n0)

      assert eventually(fn -> notes(c) == [{"r1", "nBX"}] end)
      refute held?(a)
    end

    # task-976a2908795ae677 (V2): A's form is dirty on the server (a save of
    # A's row did not land), B writes A's row. B's frame raises the banner;
    # on main A's next post, typed on the old value, wrote "n1 AX" over "nB",
    # said "Saved" and cleared the banner. Held now, as a post typed on a
    # value the store no longer holds is on the live socket.
    @tag shape: shape
    test "#{shape}-of #{surface} dirty: A's row save did not land, B writes A's row: A's next post is held, the banner stays, B's kept",
         c do
      {a, inputs, seen} =
        dirty_on(c, @surface, "rows", fn form ->
          Map.update!(form, "rows", fn rows -> Enum.map(rows, &Map.put(&1, "note", "n1 A")) end)
        end)

      store(c, [row("r1", "nB")])

      assert eventually(fn -> assigns(a).doc_conflict == true end),
             "B's frame raised no banner: no test"

      a_posts(a, Map.put(inputs, @n0, "n1 A"), seen, "n1 AX", @n0)

      assert notes(c) == [{"r1", "nB"}]
      assert held?(a)
      assert assigns(a).doc_conflict == true
    end

    # The form dirty on the title only; A types in its row in the page,
    # unsent, and B writes the row: as on a clean form (#29520).
    @tag shape: shape
    test "#{shape}-of #{surface} dirty title: B writes A's row, A's unsent words in it: A's post is held, B's kept",
         c do
      {a, inputs, seen} = dirty_on(c, @surface, "title", &Map.put(&1, "title", "T0 A"))

      store(c, [row("r1", "nB")])

      assert eventually(fn ->
               render(a) && Enum.map(assigns(a).editor_form["rows"], & &1["note"]) == ["nB"]
             end),
             "the dirty form did not take B's row: no test"

      a_posts(a, Map.put(inputs, @n0, "n1 A"), seen, "n1 AX", @n0)

      assert notes(c) == [{"r1", "nB"}]
      assert held?(a)
    end

    # ABA: B writes A's row back to "n1", the value A's page was confirmed
    # at birth, before A's own "n1 A". The page's digest is of "n1 A", the
    # newest it was confirmed: held. On main the birth number read "n1" as
    # what the page drew, and "n1 AB" was written over B's "n1".
    @tag shape: shape
    test "#{shape}-of #{surface} live ABA: B writes A's row back to a value A was confirmed earlier: held, B's kept",
         c do
      {a, inputs, seen} = autosaved(c, @surface, [row("r1", "n1")], @n0, "n1 A")
      b_writes(c, a, [row("r0", "n0"), row("r1", "n1")])

      a_posts(a, inputs, seen, "n1 AB", @n0)

      assert notes(c) == [{"r0", "n0"}, {"r1", "n1"}]
      assert held?(a)
    end

    # ABA onto the newest: B wrote A's row and then back to "n1 A", the
    # value A's page shows and was confirmed. The store holds what A typed
    # on, so nothing of B's is lost: written.
    @tag shape: shape
    test "#{shape}-of #{surface} live ABA: B writes A's row and back to the value A's page shows: written",
         c do
      {a, inputs, seen} = autosaved(c, @surface, [row("r1", "n1")], @n0, "n1 A")
      b_writes(c, a, [row("r0", "n0"), row("r1", "nB")])
      b_writes(c, a, [row("r0", "n0"), row("r1", "n1 A")])

      a_posts(a, inputs, seen, "n1 AB", @n0)

      assert eventually(fn -> notes(c) == [{"r0", "n0"}, {"r1", "n1 AB"}] end)
      refute held?(a)
    end

    # task-cdaec859d77b6f38: a rejoin where B only put a row in front.
    @tag shape: shape
    test "#{shape}-of #{surface} rejoin: B only puts a row in front: A's next key is written in A's row, no hold",
         c do
      {a2, inputs, seen} = rejoin_after(c, @surface, [row("r0", "n0"), row("r1", "n1")])

      a_posts(a2, inputs, seen, "n1 A", @n0)

      # On the #29476 head: held with a banner, r1 kept "n1".
      assert eventually(fn -> notes(c) == [{"r0", "n0"}, {"r1", "n1 A"}] end)
      refute held?(a2)
    end

    @tag shape: shape
    test "#{shape}-of #{surface} rejoin: B puts a row in front and writes A's row: held, B's note kept",
         c do
      {a2, inputs, seen} = rejoin_after(c, @surface, [row("r0", "n0"), row("r1", "nB")])

      a_posts(a2, inputs, seen, "n1 A", @n0)

      assert notes(c) == [{"r0", "n0"}, {"r1", "nB"}]
      assert held?(a2)
    end

    # B's new row carries A's row's text: the page's digest at index 0 is
    # A's row's, and is read only for A's row (by `_key`).
    @tag shape: shape
    test "#{shape}-of #{surface} rejoin: B's row in front carries A's text: A's words reach only A's row",
         c do
      {a2, inputs, seen} = rejoin_after(c, @surface, [row("r0", "n1"), row("r1", "n1")])

      a_posts(a2, inputs, seen, "n1 A", @n0)

      assert eventually(fn -> notes(c) == [{"r0", "n1"}, {"r1", "n1 A"}] end)
      refute held?(a2)
    end

    # #29501 r1 review, Z2: a held post confirmed nothing to the page. On
    # da1c3f04fe the split had put B's "nB" back in the post, the page took
    # its digest, and after a second rejoin "n1 AA" was written over "nB".
    @tag shape: shape
    test "#{shape}-of #{surface} rejoin: B wrote A's row, A's post is held; after a second rejoin still held, B's kept",
         c do
      a3 =
        rejoin_twice(c, @surface, [row("r1", "n1"), row("r2", "n2")], [
          row("r1", "nB"),
          row("r2", "n2")
        ])

      assert notes(c) == [{"r1", "nB"}, {"r2", "n2"}]
      assert held?(a3)
    end
  end

  for shape <- [:list, :map], surface <- [:desk, :studio] do
    @surface surface

    # Z3: the last test above, with B's row put in front of A's (a moved hold).
    @tag shape: shape
    test "#{shape}-of #{surface} rejoin: B puts a row in front and writes A's row, held; after a second rejoin still held",
         c do
      a3 = rejoin_twice(c, @surface, [row("r1", "n1")], [row("r0", "n0"), row("r1", "nB")])

      assert notes(c) == [{"r0", "n0"}, {"r1", "nB"}]
      assert held?(a3)
    end
  end

  # A's page born on `before` (A's row r1 at index 0); the socket drops,
  # B's `rows` land, the page rejoins and posts "n1 A" (held: B wrote r1).
  # It takes every digest pushed, drops again, rejoins and posts "n1 AA".
  defp rejoin_twice(c, surface, before, rows) do
    store(c, before)
    a = tab(c, surface)
    inputs = drawn(a)
    join = join_params(a)
    seen = born(a, drawn_seen(a), inputs)
    GenServer.stop(a.pid, :normal)
    store(c, rows)

    inputs = Map.put(inputs, @n0, "n1 A")
    a2 = rejoined(c, surface, join)
    join2 = join_params(a2)
    seen = born(a2, seen, inputs)
    a_posts(a2, inputs, seen, "n1 A", @n0)
    assert held?(a2), "the first rejoin post was not held: no test"
    seen = confirmed(a2, seen)
    GenServer.stop(a2.pid, :normal)

    inputs = Map.put(inputs, @n0, "n1 AA")
    a3 = rejoined(c, surface, join2)
    a_posts(a3, inputs, born(a3, seen, inputs), "n1 AA", @n0)
    a3
  end

  # A's page born on [r1 "n1"]; the socket drops, B's `rows` land, and the
  # page rejoins with A's words typed in its row while away.
  defp rejoin_after(c, surface, rows) do
    store(c, [row("r1", "n1")])
    a = tab(c, surface)
    inputs = drawn(a)
    join = join_params(a)
    seen = born(a, drawn_seen(a), inputs)
    GenServer.stop(a.pid, :normal)
    store(c, rows)

    a2 = rejoined(c, surface, join)
    {a2, inputs, born(a2, seen, Map.put(inputs, @n0, "n1 A"))}
  end
end
