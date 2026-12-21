defmodule BarkparkWeb.Studio.DeskTasksLiveTest do
  @moduledoc """
  The desk's Tasks sidebar (`Desk.TasksPanel`) is live while open, as the
  TanStack Studio's (`TasksPanel.tsx`): a task saved elsewhere shows its
  change in the open list and in the open task's view
  (task-e9d318ece27b4906). A task of another workspace, or another project,
  never shows, and a refresh never moves the reader's focus.

  "Elsewhere" is a row write announced with `Broadcast.tap_broadcast/5`, the
  call every writer makes after it saves.
  """
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @moduletag :requires_plugins

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content.Broadcast
  alias Barkpark.Content.Document
  alias Barkpark.Repo
  alias Barkpark.Tenancy

  @dataset "production"
  @bar ~s(#studio-bar .studio-bar-right > button#dk-tasks-btn)
  @panel ~s(aside#dk-tasks.tasks-panel)

  setup %{conn: conn} do
    Repo.delete_all(from(d in Document, where: d.type == "task"))

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    ws_id = Tenancy.get_default_workspace().id
    raw = "desk-tasks-live-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-tasks-live", @dataset, ~w(read write admin), ws_id)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     ws: ws,
     scope: {ws_id, proj.id},
     n: System.unique_integer([:positive])}
  end

  defp task(doc_id, title, {ws_id, project_id}, content) do
    Repo.insert!(%Document{
      doc_id: doc_id,
      type: "task",
      dataset: @dataset,
      status: "published",
      title: title,
      rev: "rev-#{doc_id}",
      workspace_id: ws_id,
      project_id: project_id,
      content: content
    })
  end

  # Someone else saves the task: the row changes and the change is announced.
  defp elsewhere(%Document{} = doc, changes) do
    updated =
      doc |> Ecto.Changeset.change(Map.put(changes, :rev, Ecto.UUID.generate())) |> Repo.update!()

    Broadcast.tap_broadcast({:ok, updated}, @dataset, "task", "update", doc.rev)
    updated
  end

  # The page has handled the announcement and the refresh it asked for.
  defp settled(view) do
    Process.sleep(250)
    _ = :sys.get_state(view.pid)
    render(view)
  end

  defp open_sidebar(view) do
    view |> element(@bar) |> render_click()
    assert has_element?(view, @panel)
  end

  test "a task retitled elsewhere shows its new title in the open sidebar", c do
    doc = task("dtl-a-#{c.n}", "Old title", c.scope, %{"lifecycle_status" => "open"})
    {:ok, view, _html} = live(c.conn, c.base)
    open_sidebar(view)
    assert has_element?(view, "#dk-task-dtl-a-#{c.n}", "Old title")

    elsewhere(doc, %{title: "New title"})
    settled(view)

    assert has_element?(view, "#dk-task-dtl-a-#{c.n}", "New title")
    refute view |> element(@panel) |> render() =~ "Old title"
  end

  test "a task added or finished elsewhere moves into its group in the open sidebar", c do
    doc = task("dtl-b-#{c.n}", "Finish me", c.scope, %{"lifecycle_status" => "open"})
    {:ok, view, _html} = live(c.conn, c.base)
    open_sidebar(view)

    added = task("dtl-c-#{c.n}", "Added later", c.scope, %{"lifecycle_status" => "open"})
    Broadcast.tap_broadcast({:ok, added}, @dataset, "task", "create", nil)
    elsewhere(doc, %{content: %{"lifecycle_status" => "done"}})
    settled(view)

    assert has_element?(view, ~s(#{@panel} ul[aria-label="To Do"] #dk-task-dtl-c-#{c.n}))
    assert has_element?(view, ~s(#{@panel} ul[aria-label="Done"] #dk-task-dtl-b-#{c.n}))
  end

  test "the open task's view shows a change made elsewhere", c do
    doc =
      task("dtl-d-#{c.n}", "Viewed task", c.scope, %{
        "lifecycle_status" => "open",
        "description" => "First words"
      })

    {:ok, view, _html} = live(c.conn, c.base)
    open_sidebar(view)
    view |> element("#dk-task-dtl-d-#{c.n}") |> render_click()
    assert has_element?(view, "#{@panel} .task-description", "First words")

    elsewhere(doc, %{
      title: "Viewed task, renamed",
      content: %{"lifecycle_status" => "blocked", "description" => "Second words"}
    })

    settled(view)

    assert has_element?(view, "#{@panel} .tasks-crumbs h2", "Viewed task, renamed")
    assert has_element?(view, "#{@panel} .task-description", "Second words")
    assert has_element?(view, "#{@panel} .task-facts dd", "Blocked")
  end

  test "another project's task announced in the dataset does not show", c do
    {ws_id, _} = c.scope
    p2 = Barkpark.TenancyFixtures.create_project!(c.ws)
    task("dtl-e-#{c.n}", "Mine", c.scope, %{"lifecycle_status" => "open"})
    {:ok, view, _html} = live(c.conn, c.base)
    open_sidebar(view)

    theirs =
      task("dtl-f-#{c.n}", "Project two's", {ws_id, p2.id}, %{"lifecycle_status" => "open"})

    Broadcast.tap_broadcast({:ok, theirs}, @dataset, "task", "create", nil)
    settled(view)

    assert has_element?(view, "#dk-task-dtl-e-#{c.n}")
    refute has_element?(view, "#dk-task-dtl-f-#{c.n}")
  end
end
