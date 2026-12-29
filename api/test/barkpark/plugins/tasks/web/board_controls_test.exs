defmodule Barkpark.Plugins.Tasks.Web.BoardControlsTest do
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.BoardFixtures
  import Phoenix.LiveViewTest

  setup do
    setup_board()
  end

  describe "filter choices" do
    test "each filter button carries its value and toggles on and off", %{conn: conn} do
      task("a", "Matching task",
        lifecycle: "in_progress",
        parent_id: "epic-9",
        priority: 1,
        labels: ["Design, Oslo"],
        assignee: "Team, East"
      )

      task("b", "Other task", lifecycle: "in_progress", labels: ["Oslo"], assignee: "East")
      {:ok, view, _} = live(conn, "/admin/projects")

      filters = [goal: "epic-9", priority: "1", label: "Design, Oslo", worker: "Team, East"]

      for {facet, value} <- filters do
        assert_toggle(view, facet, value, "a")
      end
    end

    test "labels that differ by a trailing space select different tasks", %{conn: conn} do
      task("a", "Padded label", lifecycle: "in_progress", labels: ["blue "])
      task("b", "Plain label", lifecycle: "in_progress", labels: ["blue"])
      {:ok, view, _} = live(conn, "/admin/projects")

      assert_toggle(view, :label, "blue ", "a")
      assert_toggle(view, :label, "blue", "b")
    end

    defp assert_toggle(view, facet, value, task_id) do
      # LiveView's browser client overwrites phx-value-value with the button's own value.
      button = ~s(button[phx-value-facet="#{facet}"][value="#{value}"])
      assert has_element?(view, button <> ~s([aria-pressed="false"]))

      view |> element(button) |> render_click()
      assert has_element?(view, button <> ~s([aria-pressed="true"]))
      assert_filtered(view, [task_id], [value])

      view |> element(button) |> render_click()
      assert has_element?(view, button <> ~s([aria-pressed="false"]))
      assert_filtered(view, ["a", "b"], [])
    end

    test "a plain label followed by bracketed labels leaves the board unfiltered", %{conn: conn} do
      task("a", "A", lifecycle: "in_progress", labels: ["Old"])
      task("b", "B", lifecycle: "in_progress", labels: ["New"])
      task("c", "C", lifecycle: "in_progress", labels: ["Other"])

      {:ok, view, _} = live(conn, "/admin/projects?label=Old&label[]=New")
      assert_filtered(view, ["a", "b", "c"], [])
    end

    test "a plain label after a bracketed label still wins", %{conn: conn} do
      task("a", "A", lifecycle: "in_progress", labels: ["Old"])
      task("b", "B", lifecycle: "in_progress", labels: ["New"])

      {:ok, view, _} = live(conn, "/admin/projects?label[]=New&label=Old")
      assert_filtered(view, ["a"], ["Old"])
    end

    for query <- ["label[]=New&label[]=New", "label=New,New"] do
      test "one click removes the repeated choice in #{query}", %{conn: conn} do
        task("a", "A", lifecycle: "in_progress", labels: ["New"])
        task("b", "B", lifecycle: "in_progress", labels: ["Other"])

        {:ok, view, _} = live(conn, "/admin/projects?" <> unquote(query))
        assert_filtered(view, ["a"], ["New"])
        assert click_chip(view, "#New") == "/admin/projects"
        assert_filtered(view, ["a", "b"], [])
      end
    end

    test "empty and malformed label values are ignored", %{conn: conn} do
      task("a", "A", lifecycle: "in_progress", labels: ["New"])

      for query <- ["label=", "label[]=", "label[x]=New", "label[][x]=New"] do
        {:ok, view, _} = live(conn, "/admin/projects?" <> query)
        assert_filtered(view, ["a"], [])
      end
    end

    test "a comma in a label survives a chip click and a reload", %{conn: conn} do
      task("a", "A", lifecycle: "in_progress", labels: ["Design, Oslo"])
      task("b", "B", lifecycle: "in_progress", labels: ["Oslo"])
      {:ok, view, _} = live(conn, "/admin/projects")

      path = click_chip(view, "#Design, Oslo")
      assert_filtered(view, ["a"], ["Design, Oslo"])
      {:ok, reloaded, _} = live(conn, path)
      assert_filtered(reloaded, ["a"], ["Design, Oslo"])
    end

    test "labels still match either choice and can be removed separately", %{conn: conn} do
      task("a", "A", lifecycle: "in_progress", labels: ["Design, Oslo"])
      task("b", "B", lifecycle: "in_progress", labels: ["Oslo"])
      task("c", "C", lifecycle: "in_progress", labels: ["Review"])
      {:ok, view, _} = live(conn, "/admin/projects")

      click_chip(view, "#Review")
      path = click_chip(view, "#Design, Oslo")
      {:ok, reloaded, _} = live(conn, path)
      assert_filtered(reloaded, ["a", "c"], ["Design, Oslo", "Review"])

      assert click_chip(reloaded, "#Design, Oslo") == "/admin/projects?label=Review"
      assert_filtered(reloaded, ["c"], ["Review"])
    end

    test "old comma-separated label links still select both labels", %{conn: conn} do
      task("a", "A", lifecycle: "in_progress", labels: ["Design, Oslo"])
      task("b", "B", lifecycle: "in_progress", labels: ["Oslo"])
      task("c", "C", lifecycle: "in_progress", labels: ["Design"])
      {:ok, view, _} = live(conn, "/admin/projects?label=Design,Oslo")
      assert_filtered(view, ["b", "c"], ["Design", "Oslo"])
    end

    test "label punctuation and surrounding spaces survive a reload", %{conn: conn} do
      label = ~S(50% + \draft%2C)
      task("a", "A", lifecycle: "in_progress", labels: [label])
      task("b", "B", lifecycle: "in_progress", labels: [" Review "])
      task("c", "C", lifecycle: "in_progress", labels: ["Review"])
      {:ok, view, _} = live(conn, "/admin/projects")

      path = click_chip(view, "#" <> label)
      {:ok, reloaded, _} = live(conn, path)
      assert_filtered(reloaded, ["a"], [label])
      path = click_chip(reloaded, "# Review")
      {:ok, both, _} = live(conn, path)
      assert_filtered(both, ["a", "b"], [" Review ", label])
    end

    test "a worker name with a comma is also one choice", %{conn: conn} do
      task("a", "A", lifecycle: "in_progress", assignee: "Team, East")
      task("b", "B", lifecycle: "in_progress", assignee: "East")
      {:ok, view, _} = live(conn, "/admin/projects")
      path = click_chip(view, "@Team, East")
      {:ok, reloaded, _} = live(conn, path)
      assert_filtered(reloaded, ["a"], ["Team, East"])
    end

    defp click_chip(view, text) do
      view |> element(~s(button[data-role="chip"]), text) |> render_click()
      assert_patch(view)
    end

    defp assert_filtered(view, ids, values) do
      html = view |> render() |> LazyHTML.from_fragment()
      cards = LazyHTML.query(html, ~s([data-role="task-card"]))
      active = LazyHTML.query(html, ~s(button[data-role="chip"].is-active[aria-pressed="true"]))

      # A task can appear in both the grid and the phone deck.
      assert cards |> LazyHTML.attribute("data-doc-id") |> Enum.uniq() |> Enum.sort() == ids
      assert active |> LazyHTML.attribute("value") |> Enum.sort() == values
    end
  end

  describe "task card controls" do
    setup do
      task("open", "Plan work", lifecycle: "open", labels: ["UI:tests", "UI tests"])
      task("done", "Ship work", lifecycle: "done")
      :ok
    end

    test "each deck and ledger card has one named opener", %{conn: conn} do
      {:ok, view, html} = live(conn, "/admin/projects")
      assert_opener(html, ".bp-deck", "open", "Plan work", "expand")
      assert_opener(html, ".bp-ledger", "done", "Ship work", "peek")

      view |> element(".bp-ledger button[data-card-open]") |> render_click()
      assert_patch(view, "/admin/projects?task=done")
      assert has_element?(view, ".bp-ledger [data-role=peek-title]", "Ship work")
    end

    test "a grouped card still drags and opens task details", %{conn: conn} do
      {:ok, view, html} = live(conn, "/admin/projects?group=goal")
      assert_opener(html, ".bp-board", "open", "Plan work", "peek")
      assert_opener(html, ".bp-board", "done", "Ship work", "peek")
      assert has_element?(view, ~s(article[data-doc-id="open"][draggable="true"]))

      view |> element(~s(article[data-doc-id="open"] button[data-card-open])) |> render_click()
      assert_patch(view, "/admin/projects?group=goal&task=open")
      assert has_element?(view, "[data-role=peek-title]", "Plan work")
    end

    test "repeated labels give one card per distinct lane, each with its own id", %{conn: conn} do
      task("repeat", "Review work", lifecycle: "done", labels: ["UI", "UI", "UX"])
      {:ok, _, html} = live(conn, "/admin/projects?group=label")
      board = LazyHTML.from_fragment(html)

      for id <- ["open", "repeat"] do
        cards = LazyHTML.query(board, ~s(article[data-doc-id="#{id}"]))
        assert [first, second] = LazyHTML.attribute(cards, "id")
        assert first != second
      end

      ids = board |> LazyHTML.query("article[data-role=task-card]") |> LazyHTML.attribute("id")
      assert length(ids) == 5
      assert ids == Enum.uniq(ids)
    end

    test "on expansion the details button takes over and the timeline keeps its own buttons",
         %{conn: conn} do
      task("child", "Write brief", lifecycle: "open", parent_id: "open")
      {:ok, view, html} = live(conn, "/admin/projects?expand=open")
      assert_opener(html, ".bp-deck", "open", "Details for Plan work", "peek")
      assert has_element?(view, "button[data-card-open][data-role=expand-details]")

      view |> element(~s([data-doc-id="child"] button[data-role=gantt-label])) |> render_click()
      assert_patch(view, "/admin/projects?expand=open&task=child")
      assert has_element?(view, "[data-role=peek-title]", "Write brief")
      view |> element("button[data-role=expand-close]") |> render_click()
      assert_patch(view, "/admin/projects?expand=none&task=child")
    end
  end

  defp assert_opener(html, layout, id, name, event) do
    selector = ~s(#{layout} article[data-role="task-card"][data-doc-id="#{id}"])
    card = html |> LazyHTML.from_fragment() |> LazyHTML.query(selector)
    button = LazyHTML.query(card, "button[data-card-open]")
    assert LazyHTML.attribute(button, "type") == ["button"]
    assert LazyHTML.attribute(button, "aria-label") == [name]
    assert LazyHTML.attribute(button, "phx-click") == [event]
    assert LazyHTML.attribute(button, "phx-value-task") == [id]
    assert LazyHTML.attribute(card, "phx-click") == []
    assert LazyHTML.attribute(card, "tabindex") == []
  end

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @tag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @tag :studio_browser
  @tag timeout: 120_000, ownership_timeout: 120_000
  test "Tab, Enter, Space and clicks on live task cards", %{admin_token: token} do
    task("first", "First task", lifecycle: "open", priority: 1)

    card =
      task("next", "Next task",
        lifecycle: "open",
        priority: 2,
        labels: ["UI", "UI", "UX"],
        github: %{"repo" => "example/project", "issue" => 42, "state" => "synced"}
      )

    task("done", "Shipped task", lifecycle: "done")
    signed_in = post(scoped_conn(), "/login", %{"token" => token})
    assert redirected_to(signed_in, 302)

    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [Path.expand("../../../../support/board_cards_browser.mjs", __DIR__)]
      ])

    params = %{
      origin: "http://localhost:#{port}",
      cookies: fetch_cookies(recycle_scoped(signed_in)).req_cookies
    }

    assert Port.command(browser, Jason.encode!(params) <> "\n")
    await_browser(browser, card, "")
  end

  defp await_browser(browser, card, output) do
    receive do
      {^browser, {:data, chunk}} ->
        output = output <> chunk

        if card && String.contains?(output, "focused\n") do
          # A priority change moves the focused card ahead of its neighbour.
          changes = %{title: "Updated task", content: Map.put(card.content, "priority", 0)}
          doc = card |> Ecto.Changeset.change(changes) |> Barkpark.Repo.update!()
          message = {:document_changed, %{type: "task", mutation: "task.mutated", doc: doc}}
          Phoenix.PubSub.broadcast(Barkpark.PubSub, "documents:production", message)
          await_browser(browser, nil, output)
        else
          await_browser(browser, card, output)
        end

      {^browser, {:exit_status, status}} ->
        assert status == 0, output
        assert is_nil(card), "The browser never reached the focused card"
    after
      45_000 -> flunk("The browser stopped responding. #{output}")
    end
  end
end
