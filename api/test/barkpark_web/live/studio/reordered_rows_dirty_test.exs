defmodule BarkparkWeb.Studio.ReorderedRowsDirtyTest do
  @moduledoc """
  task-f9073c4c560099a3 (review of #30543, probe P8). A's save of a change in
  a keyed list did not land, so the list is one of A's unsaved fields. B moves
  a row and saves. A's form kept A's list in the old order
  (`Lifecycle.keep_unsaved_fields`; `RemovedRows.drop/add` change which rows,
  never their order), and A's next post wrote the old order back: B's move
  was lost, with no hold and no banner.

  Now, when A kept the base's order, A's list takes theirs' order, and A's
  words stay in A's rows. A list A reordered itself keeps A's order; if B
  moved rows too, the list clashes and the banner names it.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText, only: [eventually: 1]
  import BarkparkWeb.RowRejoinPage
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.RemovedRows

  @moduletag :studio_live
  @n0 "doc[rows][0].note"

  setup %{conn: conn} = ctx, do: setup_rows(conn, ctx[:shape] || :list)

  # The `_bp_seen` the page holds once it took its born numbers
  # (`bp-array-focus.js` onBorn).
  defp seen(view) do
    assert_push_event(view, "bp:form-born", %{seqs: seqs}, 3_000)
    Map.put(seqs, "v", 2)
  end

  defp post(view, inputs, seen, at, words) do
    params =
      inputs
      |> Map.put(at, words)
      |> Map.merge(%{"_target" => [at], "_bp_seen" => Jason.encode!(seen)})

    EditorPost.hook(view, "autosave", params)
  end

  defp form_rows(a),
    do: for(r <- assigns(a).editor_form["rows"] || [], do: {r["_key"], r["note"]})

  defp form_keys(a), do: Enum.map(form_rows(a), &elem(&1, 0))

  # A's form holds `rows` (A's unsaved list): A's save did not land.
  defp dirty_rows(a, rows) do
    :sys.replace_state(a.pid, fn st ->
      update_in(st.socket.assigns, fn as ->
        Map.merge(as, %{
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["rows"]),
          save_status: "Save failed",
          editor_form: Map.put(as.editor_form, "rows", rows)
        })
      end)
    end)
  end

  for shape <- [:list, :map], surface <- [:desk, :studio] do
    @surface surface

    @tag shape: shape
    test "P8 #{shape} #{surface}: B moves r2 to the top, A dirty in r1: A's next post keeps B's order",
         c do
      store(c, [row("r1", "n1"), row("r2", "n2"), row("r3", "n3")])
      a = tab(c, @surface)
      inputs = drawn(a) |> Map.put(@n0, "n1 A")
      s = seen(a)
      dirty_rows(a, [row("r1", "n1 A"), row("r2", "n2"), row("r3", "n3")])

      store(c, [row("r2", "n2"), row("r1", "n1"), row("r3", "n3")])

      assert eventually(fn -> render(a) && form_keys(a) == ["r2", "r1", "r3"] end),
             "A's form #{inspect(form_rows(a))}"

      assert {"r1", "n1 A"} in form_rows(a)

      post(a, inputs, s, @n0, "n1 AX")
      render(a)

      # B's order, A's words, and nothing held.
      assert eventually(fn -> notes(c) == [{"r2", "n2"}, {"r1", "n1 AX"}, {"r3", "n3"}] end),
             "stored #{inspect(notes(c))}"

      refute held?(a)
    end

    # A move and an add in one save, through A's stale post (rev-29478's leg,
    # task-8174ce427cd803b3).
    @tag shape: shape
    test "P8c #{shape} #{surface}: B moves r1 to the end and adds r9, A types in r3: B's order",
         c do
      store(c, [row("r1", "n1"), row("r2", "n2"), row("r3", "n3")])
      a = tab(c, @surface)
      inputs = drawn(a) |> Map.put("doc[rows][2].note", "n3 A")
      s = seen(a)
      dirty_rows(a, [row("r1", "n1"), row("r2", "n2"), row("r3", "n3 A")])

      store(c, [row("r2", "n2"), row("r9", "n9 B"), row("r3", "n3"), row("r1", "n1")])

      assert eventually(fn -> render(a) && form_keys(a) == ["r2", "r9", "r3", "r1"] end),
             "A's form #{inspect(form_rows(a))}"

      post(a, inputs, s, "doc[rows][2].note", "n3 AX")
      render(a)

      assert eventually(fn ->
               notes(c) == [{"r2", "n2"}, {"r9", "n9 B"}, {"r3", "n3 AX"}, {"r1", "n1"}]
             end),
             "stored #{inspect(notes(c))}"
    end

    @tag shape: shape
    test "P8b #{shape} #{surface}: B reverses the list and edits r3, A dirty in r1", c do
      store(c, [row("r1", "n1"), row("r2", "n2"), row("r3", "n3")])
      a = tab(c, @surface)
      _ = seen(a)
      dirty_rows(a, [row("r1", "n1 A"), row("r2", "n2"), row("r3", "n3")])

      store(c, [row("r3", "n3 B"), row("r2", "n2"), row("r1", "n1")])

      assert eventually(fn -> render(a) && form_keys(a) == ["r3", "r2", "r1"] end),
             "A's form #{inspect(form_rows(a))}"

      assert {"r1", "n1 A"} in form_rows(a)
    end

    @tag shape: shape
    test "control #{shape} #{surface}: a list A reordered itself keeps A's order", c do
      store(c, [row("r1", "n1"), row("r2", "n2"), row("r3", "n3")])
      a = tab(c, @surface)
      _ = seen(a)
      dirty_rows(a, [row("r3", "n3"), row("r1", "n1"), row("r2", "n2")])

      store(c, [row("r1", "n1"), row("r2", "n2 B"), row("r3", "n3")])
      Process.sleep(200)
      render(a)

      assert form_keys(a) == ["r3", "r1", "r2"]
    end

    @tag shape: shape
    test "both moved #{shape} #{surface}: A keeps A's order, and the clash banner names the list",
         c do
      store(c, [row("r1", "n1"), row("r2", "n2"), row("r3", "n3")])
      a = tab(c, @surface)
      _ = seen(a)
      dirty_rows(a, [row("r3", "n3"), row("r1", "n1"), row("r2", "n2")])

      store(c, [row("r2", "n2"), row("r1", "n1"), row("r3", "n3")])

      assert eventually(fn -> render(a) && assigns(a)[:doc_conflict] == true end),
             "no clash: #{inspect(form_rows(a))}"

      assert form_keys(a) == ["r3", "r1", "r2"]
      assert "rows" in assigns(a).editor_clash_fields
    end
  end

  describe "RemovedRows.order/3" do
    defp keys(rows), do: Enum.map(rows, & &1["_key"])

    test "A's rows take theirs' order and keep A's words" do
      mine = [row("r1", "n1 A"), row("r2", "n2"), row("r3", "n3")]
      base = [row("r1", "n1"), row("r2", "n2"), row("r3", "n3")]
      theirs = [row("r3", "n3"), row("r1", "n1"), row("r2", "n2 B")]

      assert RemovedRows.order(mine, base, theirs) ==
               [row("r3", "n3"), row("r1", "n1 A"), row("r2", "n2")]
    end

    test "a row only A holds keeps its place" do
      mine = [row("r1", "n1"), row("rA", "new A"), row("r2", "n2")]
      base = [row("r1", "n1"), row("r2", "n2")]
      theirs = [row("r2", "n2"), row("r1", "n1")]

      assert keys(RemovedRows.order(mine, base, theirs)) == ["r2", "rA", "r1"]
    end

    test "a row A removed stays removed" do
      mine = [row("r1", "n1"), row("r3", "n3")]
      base = [row("r1", "n1"), row("r2", "n2"), row("r3", "n3")]
      theirs = [row("r3", "n3"), row("r2", "n2"), row("r1", "n1")]

      assert keys(RemovedRows.order(mine, base, theirs)) == ["r3", "r1"]
    end

    test "with add/3, a row B added and B's move both stand" do
      mine = [row("r1", "n1 A"), row("r2", "n2")]
      base = [row("r1", "n1"), row("r2", "n2")]
      theirs = [row("r2", "n2"), row("r9", "n9 B"), row("r1", "n1")]

      rows = mine |> RemovedRows.add(base, theirs) |> RemovedRows.order(base, theirs)
      assert keys(rows) == ["r2", "r9", "r1"]
      assert row("r1", "n1 A") in rows
    end

    test "a list A reordered, a keyless list and a duplicated key are left as they are" do
      base = [row("r1", "n1"), row("r2", "n2")]
      theirs = [row("r2", "n2"), row("r1", "n1")]
      moved = [row("r2", "n2"), row("r1", "n1 A")]
      assert RemovedRows.order(moved, base, [row("r1", "n1"), row("r2", "n2 B")]) == moved

      keyless = [%{"note" => "a"}, %{"note" => "b"}]
      assert RemovedRows.order(keyless, keyless, Enum.reverse(keyless)) == keyless

      twice = [row("r1", "n1"), row("r1", "n1 again")]
      assert RemovedRows.order(twice, base, theirs) == twice
    end
  end
end
