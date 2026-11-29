defmodule BarkparkWeb.Studio.RowFollowNumbersTest do
  @moduledoc """
  task-fce4b6031c92c857 (and task-848d80ae74a5661b). B saves `r3.note`
  before A's tab hears of it; A's autosave of `r1` keeps B's note and the
  buffer follows it (`MergedRows`). LiveView leaves a focused input alone,
  so with A's caret in r3's note the page still showed `nr3`: its next post
  wrote `nr3` over B's, and typing there wrote A's words over B's, with no
  banner.

  The follow is now pushed to the page as `bp:form-remote-values`, with
  numbers. bp-array-focus.js sets a focused input that still shows `was`
  to the new value (`takeFocused`), and reports the new number only from a
  field that shows it (`recordSeen`). A post typed on the old value, its
  number older than the follow's, is held.

  Each post is the page's own: its drawn inputs, the caret input as the
  page holds it, and `_bp_seen` as `onBorn` and `recordSeen` leave it
  (`page/3`).
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live
  @r3 "doc[rows][2].note"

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

    store(c, [row("r1"), row("r2"), row("r3")])
    c
  end

  defp row(key, note \\ nil), do: %{"_type" => "row", "_key" => key, "note" => note || "n" <> key}

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  defp b_saves_unheard(c, rows) do
    Broadcast.claim_deferred_queue()
    {:ok, _} = Barkpark.Repo.transaction(fn -> store(c, rows) end)
  end

  defp notes(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    Enum.map(doc.content["rows"], &{&1["_key"], &1["note"]})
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

  defp drawn(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
    |> Map.new(fn node ->
      [name] = LazyHTML.attribute(node, "name")
      {name, List.first(LazyHTML.attribute(node, "value")) || LazyHTML.text(node)}
    end)
  end

  # The page at mount: its inputs and `_bp_seen` after `onBorn`, with the
  # `ok` digest of each input showing its pushed value.
  defp page(a) do
    inputs = drawn(a)
    assert_push_event(a, "bp:form-born", %{values: values, seqs: seqs, oks: oks}, 3_000)
    shown = for {name, _} <- seqs, Map.get(inputs, name) == values[name], do: name

    seen =
      for name <- shown, into: %{"v" => 2}, do: {name, seqs[name]}

    %{inputs: inputs, seen: take_oks(seen, shown, oks), caret: nil}
  end

  defp take_oks(seen, names, oks) do
    oks = for name <- names, is_binary(oks[name]), into: %{}, do: {name, oks[name]}
    if oks == %{}, do: seen, else: Map.update(seen, "ok", oks, &Map.merge(&1, oks))
  end

  # A key in an input; the input with the caret is `caret`.
  defp type(page, name, words),
    do: %{page | inputs: Map.put(page.inputs, name, words), caret: name}

  # After A's post: the patch redraws every input but the focused one, then
  # `onRemoteValues` (takeFocused, recordSeen) reads the push, if any.
  defp after_post(page, a) do
    shown = drawn(a)

    inputs =
      Map.new(page.inputs, fn {n, v} -> {n, if(n == page.caret, do: v, else: shown[n] || v)} end)

    remote(%{page | inputs: Map.merge(shown, inputs)}, a)
  end

  defp remote(page, %{proxy: {ref, _topic, _}} = a) do
    receive do
      {^ref, {:push_event, "bp:form-remote-values", %{values: values} = payload}} ->
        remote(take(page, values, payload[:seqs] || %{}, payload[:oks] || %{}), a)
    after
      0 -> page
    end
  end

  defp take(page, values, seqs, oks) do
    inputs =
      case page.caret && values[page.caret] do
        %{value: value, was: was} when is_binary(value) ->
          if page.inputs[page.caret] == was,
            do: Map.put(page.inputs, page.caret, value),
            else: page.inputs

        _ ->
          page.inputs
      end

    seen =
      Enum.reduce(seqs, page.seen, fn {name, [was_seq, seq]}, seen ->
        cond do
          inputs[name] == values[name].value -> Map.put(seen, name, seq)
          Map.has_key?(seen, name) -> seen
          true -> Map.put(seen, name, was_seq)
        end
      end)

    # `recordSeen` takes a digest only with the value it was sent beside.
    taken = for {name, _} <- seqs, inputs[name] == values[name].value, do: name
    %{page | inputs: inputs, seen: take_oks(seen, taken, oks)}
  end

  # The post as the page sends it; `meanwhile` is what A does on the page
  # before its reply lands (the caret moved, a key not yet sent).
  defp sends(page, a, how \\ "autosave", meanwhile \\ & &1) do
    params =
      page.inputs
      |> Map.put("_target", [page.caret])
      |> Map.put("_bp_seen", Jason.encode!(page.seen))

    EditorPost.hook(a, how, params)
    page |> meanwhile.() |> after_post(a)
  end

  defp to_r3(page), do: %{page | caret: @r3}

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns
  defp held?(view), do: assigns(view)[:editor_text_paused] == ["rows"]

  defp settle(a) do
    Broadcast.flush_deferred_broadcasts()
    _ = render(a)
  end

  for shape <- [:list, :map], surface <- [:desk, :studio] do
    @surface surface

    @tag shape: shape
    test "#{shape}-of #{surface}: the caret rests in r3's note, untyped: the page takes B3, and B's note is kept",
         c do
      a = tab(c, @surface)
      p = page(a)
      b_saves_unheard(c, [row("r1"), row("r2"), row("r3", "B3")])

      # A's caret moves to r3's note while the post of r1 is on its way.
      p = p |> type("doc[rows][0].note", "A1") |> sends(a, "autosave", &to_r3/1)
      # On main: no push, and the focused input still shows nr3.
      assert p.inputs[@r3] == "B3"

      p |> type("doc[rows][0].note", "A12") |> sends(a, "autosave", &to_r3/1)
      settle(a)
      assert notes(c) == [{"r1", "A12"}, {"r2", "nr2"}, {"r3", "B3"}]
      refute held?(a)
    end

    @tag shape: shape
    test "#{shape}-of #{surface}: A types in r3's note before the follow reaches it: held, B's note kept; a Save writes A's",
         c do
      a = tab(c, @surface)
      p = page(a)
      b_saves_unheard(c, [row("r1"), row("r2"), row("r3", "B3")])

      # A's key in r3, typed on nr3 while the post of r1 is on its way: the
      # push finds the input changed and leaves it.
      p = p |> type("doc[rows][0].note", "A1") |> sends(a, "autosave", &type(&1, @r3, "nr3X"))
      assert p.inputs[@r3] == "nr3X"
      p = sends(p, a)
      settle(a)

      assert notes(c) == [{"r1", "A1"}, {"r2", "nr2"}, {"r3", "B3"}]
      assert held?(a)
      assert render(a) =~ "doc-conflict-banner"

      p |> type(@r3, "nr3XY") |> sends(a, "save")
      assert eventually(fn -> notes(c) == [{"r1", "A1"}, {"r2", "nr2"}, {"r3", "nr3XY"}] end)
    end
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: the page shows B3 and A types on it: written, no banner", c do
      a = tab(c, @surface)
      p = page(a)
      b_saves_unheard(c, [row("r1"), row("r2"), row("r3", "B3")])

      p = p |> type("doc[rows][0].note", "A1") |> sends(a)
      assert p.inputs[@r3] == "B3"

      p |> type(@r3, "B3X") |> sends(a)
      settle(a)
      assert notes(c) == [{"r1", "A1"}, {"r2", "nr2"}, {"r3", "B3X"}]
      refute held?(a)
    end

    # task-56414a7170c86c14 beside #29490: the follow's digest is bound to
    # r3 (`RowConfirmed`), so a post in r3 after B put a row in front reads
    # it: B3 is what the page took there.
    test "#{surface}: the page took B3, then B puts a row in front: A's key in r3 is written there",
         c do
      a = tab(c, @surface)
      p = page(a)
      b_saves_unheard(c, [row("r1"), row("r2"), row("r3", "B3")])

      p = p |> type("doc[rows][0].note", "A1") |> sends(a, "autosave", &to_r3/1)
      assert p.inputs[@r3] == "B3"
      settle(a)

      # A's socket hears B's row in front; A's key is on its way from the
      # page as drawn before it.
      store(c, [row("r0"), row("r1", "A1"), row("r2"), row("r3", "B3")])
      settle(a)
      assert eventually(fn -> render(a) && length(assigns(a).editor_form["rows"]) == 4 end)
      p |> type(@r3, "B3X") |> sends(a)
      settle(a)

      assert notes(c) == [{"r0", "nr0"}, {"r1", "A1"}, {"r2", "nr2"}, {"r3", "B3X"}]
      refute held?(a)
    end

    test "#{surface}: the page shows B3 and A sets nr3 back in one post: A's nr3 written", c do
      a = tab(c, @surface)
      p = page(a)
      b_saves_unheard(c, [row("r1"), row("r2"), row("r3", "B3")])

      p = p |> type("doc[rows][0].note", "A1") |> sends(a)
      p |> type(@r3, "nr3") |> sends(a)
      settle(a)
      assert notes(c) == [{"r1", "A1"}, {"r2", "nr2"}, {"r3", "nr3"}]
      refute held?(a)
    end
  end
end
