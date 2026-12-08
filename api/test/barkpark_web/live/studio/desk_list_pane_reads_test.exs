defmodule BarkparkWeb.Studio.DeskListPaneReadsTest do
  @moduledoc """
  A desk pane never stays a skeleton: whatever path it took to its loading
  state, a read is running or the page is about to hand it its data.
  A list that already has rows keeps them through a refresh until a new
  result is ready to show.

  The pane is hosted by a bare LiveView here, so a test can change what the
  page passes it (`hold`, `warm`) exactly as `DeskLive` does between two
  patches, and the `reader:` seam holds every read until the test lets it go.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias BarkparkWeb.Studio.Desk.PaneComponent
  alias BarkparkWeb.Studio.Desk.Panes

  defmodule Host do
    use Phoenix.LiveView

    @impl true
    def mount(_params, %{"assigns" => assigns}, socket), do: {:ok, assign(socket, assigns)}

    @impl true
    def handle_info({:set, kv}, socket), do: {:noreply, assign(socket, kv)}
    def handle_info({:desk_pane_title, _index, _title, _viewer}, socket), do: {:noreply, socket}
    def handle_info({:desk_list_sort, _type, _sort}, socket), do: {:noreply, socket}
    def handle_info({:desk_pane_failed, _id}, socket), do: {:noreply, socket}

    def handle_info({:desk_doc_titles, titles}, socket) do
      if socket.assigns[:test], do: send(socket.assigns.test, {:titles, titles})
      {:noreply, socket}
    end

    @impl true
    def render(assigns) do
      ~H"""
      <.live_component
        module={PaneComponent}
        id="pane"
        pane={Enum.at(@panes, @index)}
        index={@index}
        node={nil}
        hold={@hold}
        warm={@warm}
        panes={@panes}
        base="/desk"
        dataset="production"
        scope={[]}
        sorts={["created", "updated"]}
      />
      """
    end
  end

  setup do
    test = self()

    # Every read says it started and waits for the value the test hands it.
    Application.put_env(:barkpark, PaneComponent,
      reader: fn _pane, _node, _dataset, _scope, _title ->
        send(test, {:reading, self()})

        receive do
          {:go, value} -> %{title: "Alpha", fields: [%{title: "Summary", value: value}]}
          {:go, value, title} -> %{title: title, fields: [%{title: "Summary", value: value}]}
          {:rows, titles} -> list_data(titles)
          {:fail, :exit} -> exit(:connection_lost)
          {:fail, :error} -> raise DBConnection.ConnectionError, message: "list read failed"
        end
      end
    )

    on_exit(fn -> Application.delete_env(:barkpark, PaneComponent) end)
    :ok
  end

  defp host(conn, assigns) do
    panes = Panes.parse("note;doc-a;doc-b,type=note,parentRefPath=more")
    assigns = Map.merge(%{panes: panes, index: 2, hold: false, warm: nil}, assigns)
    {:ok, view, _html} = live_isolated(conn, Host, session: %{"assigns" => assigns})
    view
  end

  @initial_rows ["Alpha note", "Beta note"]
  @busy ~s(#pane[aria-busy="true"])

  defp list_data(titles) do
    entries =
      for {title, index} <- Enum.with_index(titles) do
        %{title: title, next: %{kind: :doc, id: "note-#{index}", type: "note"}}
      end

    %{title: "Notes", entries: entries}
  end

  defp list_with_rows(conn) do
    view = host(conn, %{panes: Panes.parse("note"), index: 1})
    assert_receive {:reading, task}, 2_000
    send(task, {:rows, @initial_rows})
    assert row_titles(render_async(view, 5_000)) == @initial_rows
    view
  end

  defp row_titles(html) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#pane a[data-desk-row] .dk-row-title")
    |> Enum.map(&LazyHTML.text/1)
  end

  defp refresh(view),
    do: Phoenix.LiveView.send_update(view.pid, PaneComponent, id: "pane", refresh: true)

  describe "refreshing a list that shows rows" do
    test "keeps the rows from the refresh request through the read", %{conn: conn} do
      view = list_with_rows(conn)

      refresh(view)
      assert row_titles(render(view)) == @initial_rows
      assert_receive {:reading, task}, 2_000

      assert has_element?(view, @busy)
      assert row_titles(render(view)) == @initial_rows

      send(task, {:rows, ["Refreshed note"]})
      assert row_titles(render_async(view, 5_000)) == ["Refreshed note"]
      refute has_element?(view, @busy)
    end

    test "keeps rows while refresh requests queue one follow-up read", %{conn: conn} do
      view = list_with_rows(conn)

      refresh(view)
      assert_receive {:reading, first}, 2_000
      refresh(view)
      refresh(view)
      assert row_titles(render(view)) == @initial_rows

      send(first, {:rows, ["First refresh"]})
      assert_receive {:reading, follow_up}, 2_000
      assert has_element?(view, @busy)
      assert row_titles(render(view)) == ["First refresh"]

      send(follow_up, {:rows, ["Latest refresh"]})
      assert row_titles(render_async(view, 5_000)) == ["Latest refresh"]
      refute has_element?(view, @busy)
    end

    test "discards superseded reads for the same list", %{conn: conn} do
      view = list_with_rows(conn)

      refresh(view)
      assert_receive {:reading, older}, 2_000
      ref = Process.monitor(older)

      # The sort starts another read for the same pane while the refresh is out.
      view |> element(~s(#pane [phx-click="sort"][phx-value-sort="created"])) |> render_click()
      assert_receive {:reading, first_sort}, 2_000
      sort_ref = Process.monitor(first_sort)

      view |> element(~s(#pane [phx-click="sort"][phx-value-sort="updated"])) |> render_click()
      assert_receive {:reading, latest_sort}, 2_000
      assert row_titles(render(view)) == @initial_rows

      send(older, {:rows, ["Superseded rows"]})
      assert_receive {:DOWN, ^ref, :process, ^older, _reason}, 2_000
      assert has_element?(view, @busy)
      assert row_titles(render(view)) == @initial_rows

      send(latest_sort, {:rows, ["New sort order"]})
      assert row_titles(render_async(view, 5_000)) == ["New sort order"]
      refute has_element?(view, @busy)

      send(first_sort, {:rows, ["Superseded sort order"]})
      assert_receive {:DOWN, ^sort_ref, :process, ^first_sort, _reason}, 2_000
      assert row_titles(render(view)) == ["New sort order"]
    end

    for failure <- [:exit, :error] do
      @tag capture_log: true
      test "keeps rows and offers Retry after a read #{failure}", %{conn: conn} do
        view = list_with_rows(conn)

        refresh(view)
        assert_receive {:reading, task}, 2_000
        send(task, {:fail, unquote(failure)})

        assert row_titles(render_async(view, 5_000)) == @initial_rows
        assert has_element?(view, ~s(#pane [role="alert"] button[phx-click="retry"]))
        refute has_element?(view, @busy)
      end
    end
  end

  # CI is slower than this machine: wait for the value itself (CAMPAIGN rule 6).
  defp eventually(fun, tries \\ 100) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(20) && eventually(fun, tries - 1)
    end
  end

  defp shows?(view, text), do: has_element?(view, "#pane dd", text)

  test "a pane drawn on hold for the editor reads when it becomes a parent", %{conn: conn} do
    view = host(conn, %{hold: true})

    # On hold the editor reads: the pane draws its frame and reads nothing.
    assert has_element?(view, ~s(#pane[aria-busy="true"]))
    refute_receive {:reading, _}, 100

    # A reference opened the next pane: this one is a read-only parent now.
    send(view.pid, {:set, hold: false})

    assert_receive {:reading, task}, 2_000
    send(task, {:go, "the parent's summary"})
    assert eventually(fn -> shows?(view, "the parent's summary") end)
    refute has_element?(view, "#pane[aria-busy]")
  end

  test "a refresh during a read waits for it, then reads once more", %{conn: conn} do
    view = host(conn, %{})
    assert_receive {:reading, first}, 2_000

    # Two saves land while the read is out: neither throws it away.
    Phoenix.LiveView.send_update(view.pid, PaneComponent, id: "pane", refresh: true)
    Phoenix.LiveView.send_update(view.pid, PaneComponent, id: "pane", refresh: true)
    refute_receive {:reading, _}, 200

    send(first, {:go, "before the saves"})
    assert eventually(fn -> shows?(view, "before the saves") end)

    # One more read for both saves, and its value is the one shown.
    assert_receive {:reading, again}, 2_000
    send(again, {:go, "after the saves"})
    assert eventually(fn -> shows?(view, "after the saves") end)
    refute_receive {:reading, _}, 200
    refute has_element?(view, "#pane[aria-busy]")
  end

  test "a read cancelled for a hover's data is not a failed pane", %{conn: conn} do
    view = host(conn, %{})
    assert_receive {:reading, task}, 2_000
    ref = Process.monitor(task)

    # A hover read the same pane first: the pane takes it and cancels its own.
    warm = %{title: "Alpha", fields: [%{title: "Summary", value: "read ahead"}]}
    send(view.pid, {:set, warm: warm})

    assert_receive {:DOWN, ^ref, :process, ^task, {:shutdown, :cancel}}, 2_000
    assert eventually(fn -> shows?(view, "read ahead") end)

    # The cancelled read's exit has reached the pane by now; it shows no error.
    for _ <- 1..5 do
      Process.sleep(20)
      refute has_element?(view, ~s(#pane [role="alert"]))
    end

    assert shows?(view, "read ahead")
  end

  # task-f8383ce8dd2ef270 criterion 8: while a pane reads for a new key its
  # last result stays on screen. The note about what the desk leaves out is
  # from the URL, so it sat over the document before.
  test "no revision note over the document before while the next is read", %{conn: conn} do
    view = host(conn, %{})
    assert_receive {:reading, task}, 1_000
    send(task, {:go, "about the first"})
    assert eventually(fn -> shows?(view, "about the first") end)
    refute has_element?(view, "#pane [data-desk-left-out]")

    tail = ";doc-b,type=note,parentRefPath=more"
    send(view.pid, {:set, panes: Panes.parse("note;doc-z,rev=abc123" <> tail)})
    assert_receive {:reading, task}, 1_000

    # The first document's fields are still there; the note is not theirs.
    assert shows?(view, "about the first")
    refute has_element?(view, "#pane [data-desk-left-out]")

    send(task, {:go, "about the second"})
    assert eventually(fn -> shows?(view, "about the second") end)
    assert has_element?(view, "#pane [data-desk-left-out]", "abc123")

    # The same document asked for with another `rev=` is not read again: the
    # note is its own at once.
    send(view.pid, {:set, panes: Panes.parse("note;doc-z,rev=def456" <> tail)})
    assert eventually(fn -> has_element?(view, "#pane [data-desk-left-out]", "def456") end)
    refute_receive {:reading, _task}, 100
  end

  # A refresh of a list that names the same documents would send the page
  # every title again; a 2,000-row list does that on each save.
  test "a re-read that names the same documents tells the page nothing new", %{conn: conn} do
    view = host(conn, %{test: self()})
    assert_receive {:reading, first}, 2_000
    send(first, {:go, "first"})
    assert_receive {:titles, %{"doc-a" => "Alpha"}}, 2_000

    Phoenix.LiveView.send_update(view.pid, PaneComponent, id: "pane", refresh: true)
    assert_receive {:reading, again}, 2_000
    send(again, {:go, "same title"})
    assert eventually(fn -> shows?(view, "same title") end)
    refute_receive {:titles, _}, 200

    # Renamed: that one is news.
    Phoenix.LiveView.send_update(view.pid, PaneComponent, id: "pane", refresh: true)
    assert_receive {:reading, renamed}, 2_000
    send(renamed, {:go, "renamed", "Alpha two"})
    assert_receive {:titles, %{"doc-a" => "Alpha two"}}, 2_000
  end

  # task-ad86cbf23b7dc0e8: a read belongs to the key it was started for. One
  # that lands after the pane's key has moved on is not this pane's data.
  describe "a read that lands after its key has moved on" do
    @next "note;doc-z" <> ";doc-b,type=note,parentRefPath=more"

    test "is not shown in a pane now held for the editor", %{conn: conn} do
      view = host(conn, %{})
      assert_receive {:reading, old}, 2_000

      # Another document takes the pane, and the page holds it for the editor.
      send(view.pid, {:set, panes: Panes.parse(@next), hold: true})
      assert eventually(fn -> has_element?(view, ~s(#pane[aria-busy="true"])) end)

      send(old, {:go, "about the document before"})
      Process.sleep(100)
      refute shows?(view, "about the document before")

      # The hold lifts: the pane reads its own document.
      send(view.pid, {:set, hold: false})
      assert_receive {:reading, mine}, 2_000
      send(mine, {:go, "about this document"})
      assert eventually(fn -> shows?(view, "about this document") end)
      refute has_element?(view, "#pane[aria-busy]")
    end

    test "is not shown in a pane that took a hover's read for the new key", %{conn: conn} do
      view = host(conn, %{})
      assert_receive {:reading, old}, 2_000
      send(old, {:go, "about the document before"})
      assert eventually(fn -> shows?(view, "about the document before") end)

      # A refresh of the first document is out when the pane moves on with a
      # hover's read of the next.
      Phoenix.LiveView.send_update(view.pid, PaneComponent, id: "pane", refresh: true)
      assert_receive {:reading, again}, 2_000
      warm = %{title: "Zeta", fields: [%{title: "Summary", value: "read ahead"}]}
      send(view.pid, {:set, panes: Panes.parse(@next), warm: warm})
      assert eventually(fn -> shows?(view, "read ahead") end)

      send(again, {:go, "the document before, read again"})
      Process.sleep(100)
      assert shows?(view, "read ahead")
      refute shows?(view, "the document before, read again")
    end
  end
end
