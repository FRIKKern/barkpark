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
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowConfirmed
  alias BarkparkWeb.Studio.StudioLive.RejoinForm

  @moduletag :studio_live
  @n0 "doc[rows][0].note"
  @n1 "doc[rows][1].note"

  setup %{conn: conn} = ctx do
    c = setup_doc(conn)

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [%{"name" => "note", "title" => "Note", "type" => "string"}]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{
        "name" => "rows",
        "title" => "Rows",
        "type" => "arrayOf",
        "of" => if(ctx[:shape] == :map, do: row, else: [row])
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp row(key, note), do: %{"_type" => "row", "_key" => key, "note" => note}

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  defp notes(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    Enum.map(doc.content["rows"], &{&1["_key"], &1["note"]})
  end

  defp doc_path(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  defp doc_path(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"
  defp list_path(c, :desk), do: "#{c.root}/_desk/#{c.type}"
  defp list_path(c, :studio), do: "#{c.root}/#{c.type}"

  defp tab(c, surface) do
    {:ok, view, _html} = live(c.conn, doc_path(c, surface), on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp form_node(view), do: view |> render() |> LazyHTML.from_fragment()

  # The editor form's inputs as the page draws them, by name.
  defp drawn(view) do
    view
    |> form_node()
    |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
    |> Map.new(fn node ->
      [name] = LazyHTML.attribute(node, "name")
      {name, List.first(LazyHTML.attribute(node, "value")) || LazyHTML.text(node)}
    end)
  end

  defp join_params(a) do
    form = a |> form_node() |> LazyHTML.query("#editor-form")
    [doc] = LazyHTML.attribute(form, "phx-value-_bp_doc")
    [gen] = LazyHTML.attribute(form, "data-bp-form-gen")
    %{"_mounts" => 1, "_bp_form" => %{"doc" => doc, "gen" => gen}}
  end

  # A new socket as a rejoin's first patch reads it (`RejoinFormGenTest`).
  defp rejoined(c, surface, params) do
    {:ok, view, _} = live(c.conn, list_path(c, surface), on_error: :warn)

    flags =
      %{editor_rejoined?: true, editor_rejoin_form: RejoinForm.from_params(params)}
      |> Map.merge(if surface == :desk, do: %{desk_rejoin?: true}, else: %{})

    :sys.replace_state(view.pid, fn state ->
      update_in(state.socket.assigns, &Map.merge(&1, flags))
    end)

    render_patch(view, doc_path(c, surface))
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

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

  # `onConfirmed`: every digest pushed since is taken.
  defp confirmed(view, seen) do
    %{proxy: {ref, _topic, _}} = view

    receive do
      {^ref, {:push_event, "bp:form-confirmed", %{oks: oks}}} ->
        confirmed(view, Enum.reduce(Map.keys(oks), seen, &take_ok(&2, &1, oks)))
    after
      300 -> seen
    end
  end

  defp a_posts(view, inputs, seen, words, at) do
    params =
      inputs
      |> Map.put(at, words)
      |> Map.merge(%{"_target" => [at], "_bp_seen" => Jason.encode!(seen)})

    EditorPost.hook(view, "autosave", params)
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns
  defp held?(view), do: assigns(view)[:editor_text_paused] == ["rows"]

  # A's live page, born, after A autosaved `words` in the row at `at`.
  defp autosaved(c, surface, rows, at, words) do
    store(c, rows)
    a = tab(c, surface)
    inputs = drawn(a)
    seen = born(a, drawn_seen(a), inputs)
    a_posts(a, inputs, seen, words, at)
    assert eventually(fn -> words in Enum.map(notes(c), &elem(&1, 1)) end)
    {a, Map.put(inputs, at, words), confirmed(a, seen)}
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

  for shape <- [:list, :map], surface <- [:desk, :studio] do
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
