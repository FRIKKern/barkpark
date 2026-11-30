defmodule BarkparkWeb.Studio.RowNoNumberMovedTest do
  @moduledoc """
  task-6682fbe815b55cfc (P1n, #29476 review): A added a row during the old
  socket's life, so the page has no number for its input and no digest for
  it. The socket drops; B removes the row in front of A's and writes A's
  row's note. After the rejoin A's next post, from A's old index, was
  written over B's note with no banner: `RemoteValues.row_untaken?/4`
  counted only a page that reports a number.

  The store holds A's row at another index than the page posted it at, and
  nothing the page sent says what it was shown there: held, as a spare
  banner, never A's words over B's.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  import BarkparkWeb.RowRejoinPage
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live
  @n1 "doc[rows][1].note"

  setup %{conn: conn}, do: setup_rows(conn, :list)

  # `_bp_seen` as the page reports it: the old socket's birth numbers, with
  # none for `drop`; then the new socket's (`onBorn`) where the input shows
  # the pushed value.
  defp old_seen(view, inputs, drop) do
    assert_push_event(view, "bp:form-born", %{values: values, seqs: seqs}, 3_000)

    seqs
    |> Map.new(fn {name, seq} -> {name, if(inputs[name] == values[name], do: seq, else: 0)} end)
    |> Map.drop(drop)
  end

  defp new_seen(view, old, inputs) do
    assert_push_event(view, "bp:form-born", %{values: values, seqs: seqs}, 3_000)

    seqs
    |> Enum.reduce(old, fn {name, seq}, acc ->
      cond do
        is_nil(inputs[name]) or inputs[name] == values[name] -> Map.put(acc, name, seq)
        Map.has_key?(acc, name) -> acc
        true -> Map.put(acc, name, 0)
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

    test "#{surface} rejoin: B removes the row in front of A's numberless row and writes its note: held, B's kept",
         c do
      a2 =
        rejoin_post(
          c,
          @surface,
          [row("r0", "n0"), row("r1", "n1")],
          [row("r1", "nB")],
          @n1,
          "n1 A",
          [@n1]
        )

      assert notes(c) == [{"r1", "nB"}], "A's words went over B's note"
      assert held?(a2), "A's post was not held"
    end

    # The same with a number for A's row (`row_untaken?`'s own case): held,
    # as before.
    test "#{surface} rejoin: B removes the row in front of A's numbered row and writes its note: held, B's kept",
         c do
      a2 =
        rejoin_post(
          c,
          @surface,
          [row("r0", "n0"), row("r1", "n1")],
          [row("r1", "nB")],
          @n1,
          "n1 A",
          []
        )

      assert notes(c) == [{"r1", "nB"}]
      assert held?(a2)
    end
  end
end
