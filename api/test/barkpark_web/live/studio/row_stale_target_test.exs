defmodule BarkparkWeb.Studio.RowStaleTargetTest do
  @moduledoc """
  task-816d114eeff198ad: the stale rule (task-727f65fc259d0c7b) put back a
  field other than the post's target whose posted value a revision once
  held, and drew the stored value into the page. A row string was never the
  target: the target of a row post is its array field (`TextRejoin.units/4`
  names only an object's text subfield), so A's own row, posted while B's
  write to it was on its way, was read as stale whenever a revision held
  A's words (A had typed them before). The page was drawn B's value over
  A's words, focused, with no banner.

  Seen in a two-tab browser on ad1bd46f6f by rev-29476, on a document whose
  revisions held "n1 A": A's input showed "nB" and A's words were gone.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  import BarkparkWeb.RowRejoinPage
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live
  @n0 "doc[rows][0].note"
  @n1 "doc[rows][1].note"

  setup %{conn: conn} = ctx, do: setup_rows(conn, ctx[:shape])

  defp drawn_seen(view) do
    [value] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(input[name="_bp_seen"]))
      |> LazyHTML.attribute("value")

    Jason.decode!(value)
  end

  # `onBorn`: an input showing the pushed value takes its number.
  defp born(view, seen, inputs) do
    assert_push_event(view, "bp:form-born", %{values: values, seqs: seqs}, 3_000)

    Enum.reduce(seqs, Map.put(seen, "v", 2), fn {name, seq}, seen ->
      if is_nil(inputs[name]) or inputs[name] == values[name],
        do: Map.put(seen, name, seq),
        else: seen
    end)
  end

  defp a_posts(view, inputs, seen, words, at) do
    params =
      inputs
      |> Map.put(at, words)
      |> Map.merge(%{"_target" => [at], "_bp_seen" => Jason.encode!(seen)})

    EditorPost.hook(view, "autosave", params)
  end

  # Every `bp:form-remote-values` push that drew `name` (`draw: true`).
  defp draws(view, name, acc \\ []) do
    %{proxy: {ref, _topic, _}} = view

    receive do
      {^ref, {:push_event, "bp:form-remote-values", %{values: %{^name => %{draw: true} = v}}}} ->
        draws(view, name, [v | acc])

      {^ref, {:push_event, "bp:form-remote-values", _}} ->
        draws(view, name, acc)
    after
      300 -> Enum.reverse(acc)
    end
  end

  for shape <- [:list, :map], surface <- [:desk, :studio] do
    @surface surface

    @tag shape: shape
    test "#{shape}-of #{surface}: A's row post on words a revision held, B's write on its way: held, A's words not drawn over",
         c do
      # A typed these words once before: a revision holds "n1 A".
      store(c, [row("r1", "n1 A")])
      store(c, [row("r1", "n1")])

      a = tab(c, @surface)
      inputs = drawn(a)
      seen = born(a, drawn_seen(a), inputs)

      # B writes A's row; A's page has not taken the push when it posts.
      store(c, [row("r1", "nB")])

      assert eventually(fn ->
               render(a) && Enum.map(assigns(a).editor_form["rows"], & &1["note"]) == ["nB"]
             end)

      a_posts(a, inputs, seen, "n1 A", @n0)
      render(a)

      assert notes(c) == [{"r1", "nB"}]
      assert draws(a, @n0) == [], "A's own row was drawn B's value over A's words"
      assert held?(a), "A's words are not held under the banner"
    end

    # Only the row the post is a change of is its target: another row the
    # page still shows from before B's write is stale, as before.
    @tag shape: shape
    test "#{shape}-of #{surface}: A types in r0 while r1 shows a value from before B's write: r1 is drawn B's, r0 written",
         c do
      store(c, [row("r0", "n0"), row("r1", "n1")])

      a = tab(c, @surface)
      inputs = drawn(a)
      seen = born(a, drawn_seen(a), inputs)

      store(c, [row("r0", "n0"), row("r1", "nB")])

      assert eventually(fn ->
               render(a) && Enum.map(assigns(a).editor_form["rows"], & &1["note"]) == ["n0", "nB"]
             end)

      a_posts(a, inputs, seen, "n0 A", @n0)
      render(a)

      assert eventually(fn -> notes(c) == [{"r0", "n0 A"}, {"r1", "nB"}] end)
      assert [%{value: "nB", was: "n1"}] = draws(a, @n1)
      refute held?(a)
    end
  end
end
