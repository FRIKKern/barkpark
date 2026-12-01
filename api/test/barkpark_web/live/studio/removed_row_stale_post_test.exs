defmodule BarkparkWeb.Studio.RemovedRowStalePostTest do
  @moduledoc """
  task-4e5a5f644b7c38cc. Rows [r1, r2]. B removes r1 and saves. A's page
  still draws r1, A types in r2, and A's post carries both rows. B's
  removal stands: the store is [r2 with A's words], and A's form drops r1.
  If A had typed in r1, A's words go to the banner, never back into the
  store.

  Three ways A's post can still carry r1:
  - unheard: A's socket reads the post before it hears of B's save;
  - in flight: A heard B's save, but the post left the page first;
  - dirty: A's own save did not land, so A's form keeps A's rows over B's
    (`Lifecycle.keep_unsaved_fields`).

  And the mirror (task-12aac8153ae09b62): on a dirty list, a row B added
  stays. A's form takes it, at its place in B's list, and A's next post
  does not delete it.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText, only: [eventually: 1]
  import BarkparkWeb.RowRejoinPage
  alias Barkpark.Content.Broadcast
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live
  @n0 "doc[rows][0].note"
  @n1 "doc[rows][1].note"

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

  defp form_keys(a), do: Enum.map(assigns(a).editor_form["rows"] || [], & &1["_key"])

  # A's save of `words` in row `i` did not land: the form keeps A's rows.
  defp dirty(a, i, words) do
    :sys.replace_state(a.pid, fn st ->
      update_in(st.socket.assigns, fn as ->
        rows = List.update_at(as.editor_form["rows"], i, &Map.put(&1, "note", words))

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
    test "#{shape} #{surface}: unheard, B removed r1, A typed in r2: [r2 A's words]", c do
      store(c, [row("r1", "n1"), row("r2", "n2")])
      a = tab(c, @surface)
      inputs = drawn(a)
      s = seen(a)

      Broadcast.claim_deferred_queue()
      {:ok, _} = Barkpark.Repo.transaction(fn -> store(c, [row("r2", "n2")]) end)
      post(a, inputs, s, @n1, "n2 A")
      Broadcast.flush_deferred_broadcasts()

      assert eventually(fn -> notes(c) == [{"r2", "n2 A"}] end), "stored #{inspect(notes(c))}"
      assert eventually(fn -> render(a) && form_keys(a) == ["r2"] end)
    end

    @tag shape: shape
    test "#{shape} #{surface}: in flight, B removed r1, A typed in r2: [r2 A's words]", c do
      store(c, [row("r1", "n1"), row("r2", "n2")])
      a = tab(c, @surface)
      inputs = drawn(a)
      s = seen(a)

      store(c, [row("r2", "n2")])
      assert eventually(fn -> render(a) && form_keys(a) == ["r2"] end)
      post(a, inputs, s, @n1, "n2 A")

      assert eventually(fn -> notes(c) == [{"r2", "n2 A"}] end), "stored #{inspect(notes(c))}"
      assert eventually(fn -> render(a) && form_keys(a) == ["r2"] end)
    end

    @tag shape: shape
    test "#{shape} #{surface}: dirty in r2, B removed r1, A types in r2: [r2 A's words] or held",
         c do
      store(c, [row("r1", "n1"), row("r2", "n2")])
      a = tab(c, @surface)
      inputs = drawn(a) |> Map.put(@n1, "n2 A")
      s = seen(a)
      dirty(a, 1, "n2 A")

      store(c, [row("r2", "n2")])
      render(a)
      post(a, inputs, s, @n1, "n2 AX")
      render(a)

      stored = notes(c)

      refute Enum.any?(stored, &(elem(&1, 0) == "r1")),
             "B's removed r1 came back: #{inspect(stored)}"

      assert stored == [{"r2", "n2 AX"}] or
               (held?(a) and render(a) =~ "n2 AX" and stored == [{"r2", "n2"}]),
             "stored #{inspect(stored)} held=#{inspect(held?(a))}"
    end

    @tag shape: shape
    test "#{shape} #{surface}: dirty in r1, B removed r1, A types in r1: removed, A's words in the banner",
         c do
      store(c, [row("r1", "n1"), row("r2", "n2")])
      a = tab(c, @surface)
      inputs = drawn(a) |> Map.put(@n0, "n1 A")
      s = seen(a)
      dirty(a, 0, "n1 A")

      store(c, [row("r2", "n2")])
      render(a)
      post(a, inputs, s, @n0, "n1 AX")

      assert eventually(fn -> notes(c) == [{"r2", "n2"}] end), "stored #{inspect(notes(c))}"

      assert eventually(fn -> render(a) =~ "n1 AX" and render(a) =~ "moved or removed" end),
             "A's words not in the banner"
    end

    # A's unsaved words were only in A's form: with no later post they go
    # to the banner when B's removal is heard, not out with the row.
    @tag shape: shape
    test "#{shape} #{surface}: dirty in r1, B removed r1, no post: A's unsaved words in the banner",
         c do
      store(c, [row("r1", "n1"), row("r2", "n2")])
      a = tab(c, @surface)
      dirty(a, 0, "n1 A")

      store(c, [row("r2", "n2")])

      assert eventually(fn -> render(a) && form_keys(a) == ["r2"] end)

      assert eventually(fn -> render(a) =~ "n1 A" and render(a) =~ "moved or removed" end),
             "A's unsaved words not in the banner"

      assert notes(c) == [{"r2", "n2"}]
    end
  end

  for shape <- [:list, :map], surface <- [:desk, :studio] do
    @surface surface

    @tag shape: shape
    test "#{shape} #{surface}: dirty in r2, B added r9 in front, A types in r2: r9 stays", c do
      store(c, [row("r1", "n1"), row("r2", "n2")])
      a = tab(c, @surface)
      inputs = drawn(a) |> Map.put(@n1, "n2 A")
      s = seen(a)
      dirty(a, 1, "n2 A")

      store(c, [row("r9", "n9 B"), row("r1", "n1"), row("r2", "n2")])

      assert eventually(fn -> render(a) && form_keys(a) == ["r9", "r1", "r2"] end),
             "form #{inspect(form_keys(a))}"

      post(a, inputs, s, @n1, "n2 AX")
      render(a)

      assert notes(c) == [{"r9", "n9 B"}, {"r1", "n1"}, {"r2", "n2 AX"}],
             "stored #{inspect(notes(c))}"
    end

    @tag shape: shape
    test "#{shape} #{surface}: dirty in r1, B added r9 behind r2, A types in r1: r9 stays", c do
      store(c, [row("r1", "n1"), row("r2", "n2")])
      a = tab(c, @surface)
      inputs = drawn(a) |> Map.put(@n0, "n1 A")
      s = seen(a)
      dirty(a, 0, "n1 A")

      store(c, [row("r1", "n1"), row("r2", "n2"), row("r9", "n9 B")])

      assert eventually(fn -> render(a) && form_keys(a) == ["r1", "r2", "r9"] end),
             "form #{inspect(form_keys(a))}"

      post(a, inputs, s, @n0, "n1 AX")
      render(a)

      assert notes(c) == [{"r1", "n1 AX"}, {"r2", "n2"}, {"r9", "n9 B"}],
             "stored #{inspect(notes(c))}"
    end

    # B adds one row and removes another in one save: both stand.
    @tag shape: shape
    test "#{shape} #{surface}: dirty in r2, B swapped r1 for r9, A types in r2: [r9, r2 A's words]",
         c do
      store(c, [row("r1", "n1"), row("r2", "n2")])
      a = tab(c, @surface)
      inputs = drawn(a) |> Map.put(@n1, "n2 A")
      s = seen(a)
      dirty(a, 1, "n2 A")

      store(c, [row("r9", "n9 B"), row("r2", "n2")])

      assert eventually(fn -> render(a) && form_keys(a) == ["r9", "r2"] end),
             "form #{inspect(form_keys(a))}"

      post(a, inputs, s, @n1, "n2 AX")
      render(a)

      assert notes(c) == [{"r9", "n9 B"}, {"r2", "n2 AX"}], "stored #{inspect(notes(c))}"
    end
  end
end
