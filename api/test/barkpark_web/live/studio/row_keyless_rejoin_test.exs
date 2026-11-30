defmodule BarkparkWeb.Studio.RowKeylessRejoinTest do
  @moduledoc """
  task-42658760bbb1641b (#29838 review). The rejoin rule for row strings
  (`TextRejoin.rows/3`) finds A's row by its `_key`. A row with no `_key`,
  or a `_key` two rows share, names no one row, so it was not read: after a
  rejoin, A's post into it was written over B's newer words with no banner.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  import BarkparkWeb.RowRejoinPage
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live
  @n0 "doc[rows][0].note"

  setup %{conn: conn}, do: setup_rows(conn, :list)

  defp keyless(note), do: %{"_type" => "row", "note" => note}

  # B's words kept, and A told: held under the banner.
  defp kept_and_told?(c, a2, rows) do
    notes = c |> doc_rows() |> Enum.map(& &1["note"])
    notes == rows and assigns(a2)[:doc_conflict] == true
  end

  defp doc_rows(c) do
    {doc, _, _} = Barkpark.Content.fetch_doc_with_draft(c.type, c.id, "production")
    doc.content["rows"]
  end

  # `_bp_seen` as the page reports it (bp-array-focus.js): the `ok`
  # digests drawn with the form, then the old socket's birth numbers, each
  # with its digest where the input shows the value (`onBorn`, `takeOk`),
  # with none for `drop`; then the new socket's.
  defp old_seen(view, inputs, drop) do
    drawn = drawn_oks(view)
    assert_push_event(view, "bp:form-born", %{values: values, seqs: seqs, oks: oks}, 3_000)

    seen =
      Map.new(seqs, fn {name, seq} ->
        {name, if(inputs[name] == values[name], do: seq, else: 0)}
      end)

    taken = Map.merge(drawn, Map.take(oks, for({n, v} <- values, inputs[n] == v, do: n)))
    seen |> Map.drop(drop) |> Map.put("ok", Map.drop(taken, drop))
  end

  defp drawn_oks(view) do
    [raw] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(#editor-form input[name="_bp_seen"]))
      |> LazyHTML.attribute("value")

    Map.get(Jason.decode!(raw), "ok", %{})
  end

  defp new_seen(view, old, inputs) do
    assert_push_event(view, "bp:form-born", %{values: values, seqs: seqs, oks: oks}, 3_000)

    seqs
    |> Enum.reduce(old, fn {name, seq}, acc ->
      cond do
        is_nil(inputs[name]) or inputs[name] == values[name] ->
          acc
          |> Map.put(name, seq)
          |> then(&if(oks[name], do: put_in(&1, ["ok", name], oks[name]), else: &1))

        Map.has_key?(acc, name) ->
          acc

        true ->
          Map.put(acc, name, 0)
      end
    end)
    |> Map.put("v", 2)
    |> Jason.encode!()
  end

  defp a_posts(view, inputs, seen, words, at) do
    params =
      inputs
      |> Map.put(at, words)
      |> Map.merge(%{"_target" => [at], "_bp_seen" => seen})

    EditorPost.hook(view, "autosave", params)
  end

  # A's page on `rows`, with no number for `drop`; the socket drops, B
  # writes `b_rows`, A rejoins and posts `words` at `at`.
  defp rejoin_post(c, surface, rows, b_rows, at, words, drop) do
    store(c, rows)
    a = tab(c, surface)
    inputs = drawn(a)
    old = old_seen(a, inputs, drop)
    join = join_params(a)
    GenServer.stop(a.pid, :normal)
    store(c, b_rows)
    a2 = rejoined(c, surface, join)
    seen = new_seen(a2, old, Map.put(inputs, at, words))
    a_posts(a2, inputs, seen, words, at)
    render(a2)
    a2
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface} rejoin: B writes a keyless row's note, A posts its old words there: B's kept, A told",
         c do
      a2 = rejoin_post(c, @surface, [keyless("n1")], [keyless("nB")], @n0, "n1 A", [])

      assert kept_and_told?(c, a2, ["nB"]),
             "store #{inspect(doc_rows(c))}, banner #{inspect(assigns(a2)[:doc_conflict])}"
    end

    test "#{surface} rejoin: B writes a row whose _key another row shares, A posts its old words there: B's kept, A told",
         c do
      a2 =
        rejoin_post(
          c,
          @surface,
          [row("k", "n1"), row("k", "n2")],
          [row("k", "nB"), row("k", "n2")],
          @n0,
          "n1 A",
          []
        )

      assert kept_and_told?(c, a2, ["nB", "n2"]),
             "store #{inspect(doc_rows(c))}, banner #{inspect(assigns(a2)[:doc_conflict])}"
    end

    # Control: B wrote nothing there. A's words are written, no banner.
    test "#{surface} rejoin: a keyless row B did not write: A's words are written", c do
      a2 = rejoin_post(c, @surface, [keyless("n1")], [keyless("n1")], @n0, "n1 A", [])

      assert eventually(fn -> Enum.map(doc_rows(c), & &1["note"]) == ["n1 A"] end)
      refute assigns(a2)[:doc_conflict]
      # The page is told the store holds its words: a later rejoin reads it.
      ok = BarkparkWeb.Studio.StudioLive.Handlers.PlainRowText.digest("note", "n1 A")
      assert_push_event(a2, "bp:form-confirmed", %{oks: %{@n0 => ^ok}}, 3_000)
    end
  end
end
