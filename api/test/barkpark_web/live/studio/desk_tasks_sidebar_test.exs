defmodule BarkparkWeb.Studio.DeskTasksSidebarTest do
  @moduledoc """
  The desk's Tasks sidebar (`Desk.TasksPanel`), as the TanStack Studio's
  (`Navbar.tsx` `TasksButton`, `TasksPanel.tsx`; rig `navbar.spec.ts` J46 at
  :127): a Tasks button in the navbar and in the phone drawer opens a
  sidebar of the workspace's tasks, with a read-only view of each.

  Workspace seats can open the sidebar while the Tasks plugin is enabled.
  The list is scoped to the current workspace and project, as `/v1/tasks` is.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Desk.TasksRead

  @dataset "production"
  @bar ~s(#studio-bar .studio-bar-right > button#dk-tasks-btn.tasks-btn[aria-label="Tasks"])
  @drawer_tasks ~s(#dk-drawer .drawer-foot button.drawer-tasks[data-desk-drawer-tasks][data-desk-drawer-pick])
  @panel ~s(.dk-tasks-host aside#dk-tasks.tasks-panel[aria-label="Tasks"])

  setup %{conn: conn} do
    # Stray committed task rows would show in the lists; this rolls back.
    Repo.delete_all(from(d in Document, where: d.type == "task"))

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    ws_id = Tenancy.get_default_workspace().id
    raw = "desk-tasks-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-tasks", @dataset, ~w(read write admin), ws_id)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     raw: raw,
     ws_id: ws_id,
     scope: {ws_id, proj.id},
     ws: ws,
     n: System.unique_integer([:positive])}
  end

  # `scope` is `{workspace_id, project_id}`; a nil project is a row with none.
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

  defp other_workspace_task(c) do
    other = Barkpark.TenancyFixtures.create_workspace!()
    scope = {other.id, Barkpark.TenancyFixtures.create_project!(other).id}
    task("dts-other-#{c.n}", "Other workspace's task", scope, %{"lifecycle_status" => "open"})
    scope
  end

  defp open_sidebar(view) do
    view |> element(@bar) |> render_click()
    assert has_element?(view, @panel)
  end

  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @tag :requires_plugins
  test "a viewer reads a task without its restricted lifecycle status", c do
    {workspace_id, project_id} = c.scope

    assert {:ok, _} =
             Content.upsert_schema(
               %{
                 "name" => "task",
                 "fields" => [
                   %{"name" => "lifecycle_status", "type" => "string", "private" => true}
                 ]
               },
               @dataset,
               workspace_id: workspace_id,
               project_id: project_id
             )

    id = "dts-private-#{c.n}"
    task(id, "Hidden status task", c.scope, %{"lifecycle_status" => "done"})

    raw = "desk-tasks-reader-" <> Ecto.UUID.generate()

    assert {:ok, _} =
             Auth.create_token(raw, "desk-tasks-reader", @dataset, ~w(read), workspace_id)

    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})
    {:ok, view, _html} = live(conn, c.base)
    open_sidebar(view)

    assert has_element?(view, "ul[aria-label='Tasks'] #dk-task-#{id}", "Hidden status task")
    refute has_element?(view, "#{@panel} [role=checkbox]")
    refute has_element?(view, "#{@panel} [data-done]")

    view |> element("#dk-task-#{id}") |> render_click()
    assert has_element?(view, "#{@panel} .task-view-title", "Hidden status task")
    refute has_element?(view, "#{@panel} .task-facts dt", "Status")
  end

  test "list, parent and detail omit titles derived from a private preview field", c do
    {workspace_id, project_id} = c.scope
    scope = [dataset: @dataset, workspace_id: workspace_id, project_id: project_id]

    assert {:ok, _} =
             Content.upsert_schema(
               %{
                 "name" => "task",
                 "title" => "Tasks",
                 "list_preview" => %{"title" => "summary.label"},
                 "fields" => [
                   %{
                     "name" => "summary",
                     "type" => "object",
                     "fields" => [%{"name" => "label", "type" => "string", "private" => true}]
                   }
                 ]
               },
               @dataset,
               scope
             )

    parent = task("preview-parent", "Private parent title", c.scope, %{})
    child = task("preview-child", "Private child title", c.scope, %{"parent_id" => parent.doc_id})

    assert %{title: "preview-child", parent_title: nil} =
             Enum.find(TasksRead.list("all", scope).todo, &(&1.doc_id == child.doc_id))

    assert %{title: "preview-child"} = TasksRead.get(child.doc_id, scope)
    assert %{title: "preview-parent"} = TasksRead.get(parent.doc_id, scope)
  end

  test "list rows, parent labels and detail hide titles derived from private content status", c do
    {workspace_id, project_id} = c.scope
    scope = [dataset: @dataset, workspace_id: workspace_id, project_id: project_id]

    assert {:ok, _} =
             Content.upsert_schema(
               %{
                 "name" => "task",
                 "title" => "Tasks",
                 "list_preview" => %{"title" => %{"field" => "status"}},
                 "fields" => [%{"name" => "status", "type" => "string", "private" => true}]
               },
               @dataset,
               scope
             )

    parent_id = "status-title-parent"
    child_id = "status-title-child"
    titles = %{parent_id => "Secret glacier itinerary", child_id => "Hidden observatory schedule"}

    for {id, links} <- [{parent_id, %{}}, {child_id, %{"parent_id" => parent_id}}] do
      content =
        Map.merge(
          %{"kind" => "task", "lifecycle_status" => "open", "status" => titles[id]},
          links
        )

      attrs = %{"doc_id" => id, "content" => content}
      assert {:ok, doc} = Content.create_document("task", attrs, @dataset, scope)
      assert doc.title == titles[id]
    end

    viewer = Content.CallerContext.from_user(Ecto.UUID.generate(), load_grants: false)
    opts = [caller_context: viewer] ++ scope
    rows = Map.new(TasksRead.list("all", opts).todo, &{&1.doc_id, &1})
    detail = TasksRead.get(child_id, opts)

    assert {rows[parent_id].title, rows[child_id].title, rows[child_id].parent_title,
            detail.title} ==
             {parent_id, child_id, nil, child_id}

    assert rows[child_id].parent_id == parent_id
  end

  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @tag :requires_plugins
  test "list rows, parent labels and detail hide titles derived from private inline text", c do
    {workspace_id, project_id} = c.scope
    scope = [dataset: @dataset, workspace_id: workspace_id, project_id: project_id]

    assert {:ok, _} =
             Content.upsert_schema(
               %{
                 "name" => "task",
                 "list_preview" => %{"title" => "body.blocks.0.content.0.note"},
                 "fields" => [
                   %{
                     "name" => "body",
                     "type" => "richText",
                     "format" => "portableDoc",
                     "blocks" => %{
                       "inline" => [
                         %{
                           "name" => "marker",
                           "fields" => [
                             %{"name" => "note", "type" => "string", "private" => true}
                           ]
                         }
                       ]
                     }
                   }
                 ]
               },
               @dataset,
               scope
             )

    parent_id = "inline-title-parent"
    child_id = "inline-title-child"

    for {id, links} <- [{parent_id, %{}}, {child_id, %{"parent_id" => parent_id}}] do
      secret = "Private title for #{id}"
      inline = %{"type" => "marker", "note" => secret}
      body = %{"blocks" => [%{"type" => "paragraph", "id" => "p", "content" => [inline]}]}

      content =
        Map.merge(%{"kind" => "task", "lifecycle_status" => "open", "body" => body}, links)

      assert {:ok, %{title: ^secret}} =
               Content.create_document(
                 "task",
                 %{"doc_id" => id, "content" => content},
                 @dataset,
                 scope
               )
    end

    viewer = Content.CallerContext.from_user(Ecto.UUID.generate(), load_grants: false)
    opts = [caller_context: viewer] ++ scope
    rows = Map.new(TasksRead.list("all", opts).todo, &{&1.doc_id, &1})
    parent_detail = TasksRead.get(parent_id, opts)
    child_detail = TasksRead.get(child_id, opts)

    assert {rows[parent_id].title, rows[child_id].title, rows[child_id].parent_title,
            parent_detail.title, child_detail.title} ==
             {parent_id, child_id, nil, parent_id, child_id}

    assert rows[child_id].parent_id == parent_id
  end

  for title_path <- ~w(
        body.blocks.0.secret
        body.0.secret
        blocks.+0.secret
        items.+0.secret
        matrix.+0.+1.secret
        entries.+0.blocks.+1.secret
      ) do
    # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
    @tag :requires_plugins
    test "a viewer sees the task ID when its title is derived from #{title_path}", c do
      {workspace_id, project_id} = c.scope
      scope = [dataset: @dataset, workspace_id: workspace_id, project_id: project_id]
      title_path = unquote(title_path)

      secret_field = %{"name" => "secret", "type" => "string", "private" => true}
      object = %{"type" => "object", "fields" => [secret_field]}
      array = %{"type" => "array", "of" => object}

      rich_text = %{
        "type" => "richText",
        "blocks" => %{"of" => [Map.put(object, "name", "card")]}
      }

      fields = [
        Map.put(rich_text, "name", "body"),
        Map.put(rich_text, "name", "blocks"),
        Map.put(array, "name", "items"),
        %{"name" => "matrix", "type" => "array", "of" => array},
        %{"name" => "entries", "type" => "array", "of" => rich_text}
      ]

      assert {:ok, _} =
               Content.upsert_schema(
                 %{
                   "name" => "task",
                   "list_preview" => %{"title" => title_path},
                   "fields" => fields
                 },
                 @dataset,
                 scope
               )

      id = "array-preview-task"
      secret = "Private array title"
      card = %{"id" => "card-1", "type" => "card", "secret" => secret}
      body = if title_path == "body.0.secret", do: [card], else: %{"blocks" => [card]}

      content = %{
        "kind" => "task",
        "lifecycle_status" => "open",
        "body" => body,
        "blocks" => [card],
        "items" => [%{"secret" => secret}],
        "matrix" => [[%{}, %{"secret" => secret}]],
        "entries" => [%{"blocks" => [%{}, card]}]
      }

      assert {:ok, doc} =
               Content.create_document(
                 "task",
                 %{"doc_id" => id, "content" => content},
                 @dataset,
                 scope
               )

      assert doc.title == secret

      viewer = Content.CallerContext.from_user(Ecto.UUID.generate(), load_grants: false)
      opts = [caller_context: viewer] ++ scope

      list_title = Enum.find(TasksRead.list("all", opts).todo, &(&1.doc_id == id)).title
      detail_title = TasksRead.get(id, opts).title
      readable? = Barkpark.Tasks.Board.field_visibility_gate(@dataset, scope)

      assert {list_title, detail_title, readable?.("title")} == {id, id, false}
    end
  end

  for key <- ["0", "+0"] do
    # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
    @tag :requires_plugins
    test "list and detail hide a preview title from the literal object key #{key}", c do
      {workspace_id, project_id} = c.scope
      scope = [dataset: @dataset, workspace_id: workspace_id, project_id: project_id]
      key = unquote(key)
      path = "summary." <> key

      assert {:ok, schema} =
               Content.upsert_schema(
                 %{
                   "name" => "task",
                   "list_preview" => %{"title" => path},
                   "fields" => [
                     %{
                       "name" => "summary",
                       "type" => "object",
                       "fields" => [%{"name" => key, "type" => "string", "private" => true}]
                     }
                   ]
                 },
                 @dataset,
                 scope
               )

      id = "numeric-preview-task"
      secret = "Private numeric title"

      assert {:ok, %{title: ^secret}} =
               Content.create_document(
                 "task",
                 %{
                   "doc_id" => id,
                   "content" => %{
                     "kind" => "task",
                     "lifecycle_status" => "open",
                     "summary" => %{key => secret}
                   }
                 },
                 @dataset,
                 scope
               )

      viewer = Content.CallerContext.from_user(Ecto.UUID.generate(), load_grants: false)
      opts = [caller_context: viewer] ++ scope
      list_title = Enum.find(TasksRead.list("all", opts).todo, &(&1.doc_id == id)).title
      detail_title = TasksRead.get(id, opts).title

      assert {list_title, detail_title,
              Content.Envelope.content_field_readable?(schema, path, viewer)} ==
               {id, id, false}
    end
  end

  test "a hidden published twin cannot suppress a visible owned draft", c do
    {workspace_id, project_id} = c.scope
    scope = [dataset: @dataset, workspace_id: workspace_id, project_id: project_id]

    assert {:ok, _} =
             Content.upsert_schema(
               %{"name" => "task", "title" => "Tasks", "owner_scoped" => true, "fields" => []},
               @dataset,
               scope
             )

    uid = Ecto.UUID.generate()
    opts = [caller_context: Content.CallerContext.from_user(uid, load_grants: false)] ++ scope
    twin = task("paired-task", "Foreign published twin", c.scope, %{})
    draft = task("drafts.paired-task", "My draft", c.scope, %{})

    twin |> Ecto.Changeset.change(owner_id: Ecto.UUID.generate()) |> Repo.update!()
    draft |> Ecto.Changeset.change(owner_id: uid) |> Repo.update!()

    assert [%{doc_id: "paired-task", title: "My draft"}] = TasksRead.list("all", opts).todo
    assert %{title: "My draft"} = TasksRead.get("paired-task", opts)

    twin |> Ecto.Changeset.change(owner_id: uid) |> Repo.update!()
    assert [%{title: "Foreign published twin"}] = TasksRead.list("all", opts).todo
    assert %{title: "Foreign published twin"} = TasksRead.get("paired-task", opts)
  end

  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @tag :requires_plugins
  test "a viewer lists and opens only accessible tasks on an owner-scoped schema", c do
    {workspace_id, project_id} = c.scope
    scope = [dataset: @dataset, workspace_id: workspace_id, project_id: project_id]

    assert {:ok, _} =
             Content.upsert_schema(
               %{"name" => "task", "title" => "Tasks", "owner_scoped" => true, "fields" => []},
               @dataset,
               scope
             )

    {:ok, viewer} =
      Barkpark.Accounts.register_user(%{
        email: "task-viewer-#{c.n}@example.com",
        password: "correct-horse-battery"
      })

    role = Repo.insert!(%Barkpark.Tenancy.Role{name: "task_reader", workspace_id: workspace_id})
    Repo.insert!(%Barkpark.Tenancy.RolePermission{role_id: role.id, action: "read"})

    {:ok, _} =
      Barkpark.Tenancy.Auth.create_membership(workspace_id, viewer.id, role.name, "user")

    {:ok, raw} = Barkpark.Accounts.create_user_session_token(viewer)
    conn = Plug.Test.init_test_session(scoped_conn(), %{"user_session" => raw})
    other = task("other-owner", "Other owner's title", c.scope, %{"lifecycle_status" => "open"})
    own = task("own-task", "My task", c.scope, %{"parent_id" => other.doc_id})

    other |> Ecto.Changeset.change(owner_id: Ecto.UUID.generate()) |> Repo.update!()
    own |> Ecto.Changeset.change(owner_id: viewer.id) |> Repo.update!()

    opts =
      [caller_context: Content.CallerContext.from_user(viewer.id, load_grants: false)] ++ scope

    assert [%{doc_id: "own-task", parent_title: nil}] = TasksRead.list("all", opts).todo
    assert %{doc_id: "own-task"} = TasksRead.get(own.doc_id, opts)
    assert is_nil(TasksRead.row(other.doc_id, opts))
    assert is_nil(TasksRead.get(other.doc_id, opts))

    {:ok, view, _html} = live(conn, c.base)
    open_sidebar(view)
    assert has_element?(view, "#dk-task-own-task")
    refute has_element?(view, "#dk-task-other-owner")
    html = render_click(with_target(view, "#dk-tasks"), "open", %{"id" => other.doc_id})
    refute html =~ "Other owner"
    refute has_element?(view, "#{@panel} .task-view-title")
  end

  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @tag :requires_plugins
  test "a personal token on a writable member seat lists and opens only its owner's tasks", c do
    {workspace_id, project_id} = c.scope

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "task", "title" => "Tasks", "owner_scoped" => true, "fields" => []},
        @dataset,
        workspace_id: workspace_id,
        project_id: project_id
      )

    {:ok, owner} =
      Barkpark.Accounts.register_user(%{
        email: "task-token-owner-#{c.n}@example.com",
        password: "correct-horse-battery"
      })

    {:ok, _} = Tenancy.Auth.create_membership(workspace_id, owner.id, "admin", "user")
    raw = "desk-tasks-pat-" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "desk-tasks-pat", @dataset, ~w(read write admin), workspace_id,
        owner_user_id: owner.id
      )

    {:ok, _} =
      Tenancy.Members.update_role(workspace_id, %{type: :api_token, id: token.id}, "member")

    assert :ok = Tenancy.Auth.authorize(token, workspace_id, :write)
    assert {:error, :forbidden} = Tenancy.Auth.authorize(token, workspace_id, :admin)

    own = task("pat-task-own", "Personal token's task", c.scope, %{"lifecycle_status" => "open"})
    other = task("pat-task-other", "Foreign task title", c.scope, %{"lifecycle_status" => "open"})
    own |> Ecto.Changeset.change(owner_id: owner.id) |> Repo.update!()
    other |> Ecto.Changeset.change(owner_id: Ecto.UUID.generate()) |> Repo.update!()

    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})
    {:ok, view, _} = live(conn, c.base)
    open_sidebar(view)
    assert has_element?(view, "#dk-task-pat-task-own")
    other_listed? = has_element?(view, "#dk-task-pat-task-other")
    html = render_click(with_target(view, "#dk-tasks"), "open", %{"id" => other.doc_id})
    assert {other_listed?, html =~ "Foreign task title"} == {false, false}
    refute has_element?(view, "#{@panel} .task-view-title")
  end

  describe "paging through Done" do
    @describetag :requires_plugins
    @more "#dk-tasks .tasks-done button[phx-click=more-done]"
    @count "#dk-tasks .tasks-done .tasks-more"

    defp seed_done(c, count) do
      tasks =
        for i <- 1..count do
          task("done-#{c.n}-#{i}", "Finished #{i}", c.scope, %{"lifecycle_status" => "done"})
        end

      tasks
      |> Enum.sort_by(&{DateTime.to_unix(&1.updated_at, :microsecond), &1.id}, :desc)
      |> Enum.map(& &1.doc_id)
    end

    defp open_done(c, count) do
      ids = seed_done(c, count)
      {:ok, view, _} = live(c.conn, c.base)
      open_sidebar(view)
      assert done_ids(view) == Enum.take(ids, 50)
      {view, ids}
    end

    defp done_ids(view) do
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#dk-tasks .tasks-done button.task-title")
      |> LazyHTML.attribute("phx-value-id")
    end

    # Ecto emits this after the SELECT returns. Write once, before the old
    # page loop can read page two. The next refresh must see the write.
    def after_done(_, _, %{query: sql, params: params, result: result}, {pid, ref, owner, write})
        when pid == self() do
      if ["done"] in params and sql =~ "LIMIT" do
        :ok = :telemetry.detach(ref)
        {:ok, %{num_rows: rows}} = result
        send(owner, {ref, rows, write.()})
      end
    end

    def after_done(_, _, _, _), do: :ok

    defp change_status(id, status) do
      Repo.update_all(from(d in Document, where: d.doc_id == ^id),
        set: [content: %{"lifecycle_status" => status}, updated_at: DateTime.utc_now()]
      )
    end

    defp refresh_done(view) do
      Phoenix.LiveView.send_update(view.pid, BarkparkWeb.Studio.Desk.TasksPanel,
        id: "dk-tasks",
        refresh: true
      )
    end

    defp expand_during(view, id, status) do
      ref = make_ref()
      write = fn -> change_status(id, status) end

      :ok =
        :telemetry.attach(
          ref,
          [:barkpark, :repo, :query],
          &__MODULE__.after_done/4,
          {view.pid, ref, self(), write}
        )

      try do
        render_click(element(view, @more))
        assert_received {^ref, rows, {1, nil}}
        rows
      after
        :telemetry.detach(ref)
      end
    end

    test "a completion after the first Done read cannot split the 101 rows", c do
      id = "late-#{c.n}"
      task(id, "Finish later", c.scope, %{"lifecycle_status" => "open"})
      {view, ids} = open_done(c, 101)
      render_click(element(view, @more))
      assert done_ids(view) == Enum.take(ids, 100)
      rows = expand_during(view, id, "done")
      assert done_ids(view) == ids
      refute has_element?(view, @count)
      # Deduplication alone can give the old 101 IDs despite mixing snapshots.
      assert rows >= 101

      refresh_done(view)
      assert done_ids(view) == [id | ids]
      refute has_element?(view, @count)
    end

    test "reopening the first of 100 between pages cannot skip task 51", c do
      {view, ids} = open_done(c, 100)
      rows = expand_during(view, hd(ids), "open")
      assert Enum.at(ids, 50) in done_ids(view)
      assert done_ids(view) == ids
      assert rows == 100
      refute has_element?(view, @count)

      refresh_done(view)
      assert done_ids(view) == tl(ids)
      refute has_element?(view, @count)
    end

    test "Show more focuses the first unseen title when earlier rows shift", c do
      {view, ids} = open_done(c, 100)
      {1, _} = change_status(hd(ids), "open")
      render_click(element(view, @more))
      assert done_ids(view) == tl(ids)
      target = "dk-task-#{Enum.at(ids, 50)}"
      assert_push_event(view, "desk:focus-done", %{id: ^target})
    end

    test "when no new title remains focus stays where Show more was", c do
      {view, ids} = open_done(c, 51)
      {1, _} = change_status(List.last(ids), "open")
      render_click(element(view, @more))
      assert done_ids(view) == Enum.take(ids, 50)
      refute has_element?(view, @more)
      assert_push_event(view, "desk:focus-done", %{id: "dk-tasks-end"})
      refresh_done(view)
      assert has_element?(view, "#dk-tasks-end[tabindex='-1']", "No more completed tasks")
      refute_push_event(view, "desk:focus-done", _)
    end

    test "51 completed tasks show the remaining count and let the reader open the oldest", c do
      {view, ids} = open_done(c, 51)
      assert has_element?(view, @count, "1 more task is not shown")
      view |> element(@more, "Show more") |> render_click()
      assert done_ids(view) == ids
      refute has_element?(view, @more)
      target = "dk-task-#{List.last(ids)}"
      assert_push_event(view, "desk:focus-done", %{id: ^target})
      oldest = "#" <> target
      view |> element(oldest) |> render_click()
      assert has_element?(view, "#dk-tasks .task-view-title")
      view |> element("#dk-tasks button[phx-click=back]") |> render_click()
      assert done_ids(view) == ids
      assert has_element?(view, "details.tasks-done[open] " <> oldest <> "[phx-mounted]")
    end

    test "exactly 50 completed tasks need neither count nor button", c do
      {view, _} = open_done(c, 50)
      refute has_element?(view, @count)
      refute has_element?(view, @more)
    end

    test "101 completed tasks appear in order exactly once", c do
      {view, ids} = open_done(c, 101)
      assert has_element?(view, @count, "51 more tasks are not shown")
      view |> element(@more) |> render_click()
      assert done_ids(view) == Enum.take(ids, 100)
      assert has_element?(view, @count, "1 more task is not shown")
      view |> element(@more) |> render_click()
      assert done_ids(view) == ids
      refute has_element?(view, @count)
      refute has_element?(view, @more)
    end

    test "finishing a task while expanded shifts the page boundary without duplicates", c do
      id = "finish-#{c.n}"

      task(id, "Finish now", c.scope, %{
        "kind" => "task",
        "lifecycle_status" => "open",
        "acceptance_criteria" => [
          %{"criterion" => "Ready", "met" => true, "evidence" => "Checked"}
        ]
      })

      {view, ids} = open_done(c, 100)
      view |> element(@more) |> render_click()
      assert done_ids(view) == ids
      view |> element("#dk-tasks ul[aria-label='To Do'] button.task-status") |> render_click()
      assert done_ids(view) == Enum.take([id | ids], 100)
      view |> element(@more) |> render_click()
      assert done_ids(view) == [id | ids]
    end
  end

  describe "keyboard focus after Show more in Chromium" do
    # Plugins-off: the Tasks plugin supplies the sidebar.
    @describetag :requires_plugins
    @describetag timeout: 120_000, ownership_timeout: 120_000

    unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
      @describetag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright"
    end

    @tag :studio_browser
    test "a task moved from To Do to Done takes focus", c do
      check_focus(c, "complete")
    end

    @tag :studio_browser
    test "reopening the last task leaves focus on the end message through refresh", c do
      check_focus(c, "reopen")
    end

    defp check_focus(c, action) do
      ids = seed_done(c, 51)
      b = task("b-#{c.n}", "Task B", c.scope, %{"lifecycle_status" => "open"})
      a = task("a-#{c.n}", "Task A", c.scope, %{"lifecycle_status" => "open"})
      signed_in = post(scoped_conn(), "/login", %{"token" => c.raw})
      assert redirected_to(signed_in, 302)
      server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
      assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

      browser =
        Port.open({:spawn_executable, System.find_executable("node")}, [
          :binary,
          :exit_status,
          {:line, 4096},
          args: [Path.expand("../../../support/desk_tasks_focus_browser.mjs", __DIR__)]
        ])

      page = %{
        url: "http://localhost:#{port}#{c.base}",
        cookies: fetch_cookies(recycle_scoped(signed_in)).req_cookies,
        action: action,
        done: ids,
        a: a.doc_id,
        b: b.doc_id
      }

      Port.command(browser, Jason.encode!(page) <> "\n")
      # Hold the notification until the click has read the new status. This
      # puts the click ahead of the desk's timer without racing a 120 ms clock.
      await_step(browser, "change")

      {id, status} =
        if action == "complete", do: {a.doc_id, "done"}, else: {List.last(ids), "open"}

      {1, _} = change_status(id, status)
      Port.command(browser, "go\n")

      for title <- ["First refresh", "Second refresh"] do
        await_step(browser, title)
        # The new title lets the browser see exactly when this patch lands.
        {1, _} = Repo.update_all(from(d in Document, where: d.id == ^b.id), set: [title: title])
        topic = Barkpark.Content.Broadcast.workspace_list_topic(@dataset, b.workspace_id)
        frame = Map.take(b, [:type, :doc_id, :workspace_id, :project_id])
        Phoenix.PubSub.broadcast(Barkpark.PubSub, topic, {:document_changed, frame})
        Port.command(browser, "go\n")
      end

      await_step(browser, "close")
      BarkparkWeb.QuietPages.wait()
      Port.command(browser, "go\n")
      assert_receive {^browser, {:exit_status, 0}}, 10_000
    end

    defp await_step(browser, step) do
      receive do
        {^browser, {:data, {:eol, ^step}}} -> :ok
        {^browser, other} -> flunk("Waiting for #{step}, got #{inspect(other)}")
      after
        30_000 -> flunk("The browser did not reach #{step}")
      end
    end
  end

  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @tag :requires_plugins
  test "the bar and the drawer carry Tasks; it opens the sidebar on All, To Do and Done", c do
    task("dts-open-#{c.n}", "Write the brief", c.scope, %{
      "lifecycle_status" => "in_progress",
      "assignee" => "tasks-builder",
      "due_at" => "2026-12-01T09:00:00Z"
    })

    task("dts-done-#{c.n}", "Ship the brief", c.scope, %{"lifecycle_status" => "done"})
    task("dts-gone-#{c.n}", "Dropped idea", c.scope, %{"lifecycle_status" => "cancelled"})
    other_workspace_task(c)

    {:ok, view, _html} = live(c.conn, c.base)

    assert has_element?(view, @bar <> ~s([aria-pressed="false"][phx-click="desk-tasks-toggle"]))
    assert has_element?(view, @drawer_tasks <> ~s([phx-click="desk-tasks-toggle"]), "Tasks")
    refute has_element?(view, @panel)

    open_sidebar(view)
    assert has_element?(view, @bar <> ~s([aria-pressed="true"]))
    assert has_element?(view, ~s(.dk-tasks-host[data-tasks-open]))
    assert has_element?(view, "#{@panel} .tasks-head h2", "Tasks")
    assert has_element?(view, ~s(#{@panel} [role="tab"][aria-selected="true"]), "All")

    assert has_element?(
             view,
             ~s(#{@panel} [role="tab"][aria-selected="false"]),
             "Active Document"
           )

    todo = ~s(#{@panel} details.tasks-group[open] ul[aria-label="To Do"])
    assert has_element?(view, "#{todo} button.task-title", "Write the brief")
    assert has_element?(view, "#{todo} .task-meta", "In progress")
    assert has_element?(view, "#{todo} .task-meta", "2026-12-01")
    assert has_element?(view, ~s(#{todo} .task-assignee[title="tasks-builder"]), "TB")

    done = ~s|#{@panel} details.tasks-done:not([open]) ul[aria-label="Done"]|

    assert has_element?(
             view,
             ~s(#{done} li.task-row[data-done] button.task-title),
             "Ship the brief"
           )

    # Cancelled is in neither group, and another workspace's task is nowhere.
    refute render(view) =~ "Dropped idea"
    refute render(view) =~ "Other workspace&#39;s task"

    # The drawer's button toggles it too.
    view |> element(@drawer_tasks) |> render_click()
    refute has_element?(view, @panel)
    assert has_element?(view, @bar <> ~s([aria-pressed="false"]))
    view |> element(@drawer_tasks) |> render_click()
    assert has_element?(view, @panel)
  end

  # axe's aria-valid-attr-value (J01 J02 in panes-list.spec, F13): aria-controls
  # names the sidebar only while it is in the page.
  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @tag :requires_plugins
  test "the Tasks button names the sidebar in aria-controls only while it is drawn", c do
    {:ok, view, _html} = live(c.conn, c.base)

    refute has_element?(view, @panel)
    refute has_element?(view, @bar <> "[aria-controls]")

    open_sidebar(view)
    assert has_element?(view, @bar <> ~s([aria-controls="dk-tasks"]))
    assert has_element?(view, "#dk-tasks")

    view |> element(@bar) |> render_click()
    refute has_element?(view, @panel)
    refute has_element?(view, @bar <> "[aria-controls]")
  end

  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @tag :requires_plugins
  test "a task's view reads its fields, walks the list, and goes back to its row", c do
    task("dts-a-#{c.n}", "First task", c.scope, %{
      "lifecycle_status" => "blocked",
      "description" => "Why it waits",
      "priority" => 1,
      "acceptance_criteria" => [
        %{"criterion" => "It works", "met" => true},
        %{"criterion" => "It is fast"}
      ]
    })

    Repo.update_all(from(d in Document, where: d.doc_id == ^"dts-a-#{c.n}"),
      set: [updated_at: ~U[2026-01-02 00:00:00Z]]
    )

    task("dts-b-#{c.n}", "Second task", c.scope, %{"lifecycle_status" => "open"})

    Repo.update_all(from(d in Document, where: d.doc_id == ^"dts-b-#{c.n}"),
      set: [updated_at: ~U[2026-01-01 00:00:00Z]]
    )

    task("dts-c-#{c.n}", "Done task", c.scope, %{"lifecycle_status" => "done"})

    {:ok, view, _html} = live(c.conn, c.base)
    open_sidebar(view)

    view |> element("#dk-task-dts-a-#{c.n}") |> render_click()

    crumbs = ~s(#{@panel} nav.tasks-crumbs[aria-label="Tasks"])
    assert has_element?(view, ~s(#{crumbs} button[phx-click="back"][phx-mounted]), "Tasks")
    assert has_element?(view, "#{crumbs} h2", "First task")
    assert has_element?(view, "#{@panel} .task-description", "Why it waits")
    assert has_element?(view, "#{@panel} .task-facts dd", "Blocked")
    assert has_element?(view, "#{@panel} .task-facts dd", "1 of 2 met")
    assert has_element?(view, "#{@panel} .task-facts dd code", "dts-a-#{c.n}")

    assert has_element?(
             view,
             ~s(#{@panel} a.task-open[data-phx-link="patch"][href$=";dts-a-#{c.n}"]),
             "Open the task to edit it"
           )

    # The newest is first: previous is at its end, next goes to the second.
    prev = ~s(#{@panel} button[aria-label="Go to previous task"])
    assert has_element?(view, prev <> ~s([aria-disabled="true"]))
    view |> element(~s(#{@panel} button[aria-label="Go to next task"])) |> render_click()
    assert has_element?(view, "#{crumbs} h2", "Second task")
    assert has_element?(view, prev <> ~s([aria-disabled="false"]))

    # Back on the list, the focus goes to the row of the task it left.
    view |> element(~s(#{crumbs} button[phx-click="back"])) |> render_click()
    assert has_element?(view, ~s(#dk-task-dts-b-#{c.n}[phx-mounted]))
    refute has_element?(view, ~s(#dk-task-dts-a-#{c.n}[phx-mounted]))
    refute has_element?(view, ~s(details.tasks-done[open]))

    # A done task's row is in Done, which unfolds so the focus can land there.
    view |> element("#dk-task-dts-c-#{c.n}") |> render_click()
    view |> element(~s(#{crumbs} button[phx-click="back"])) |> render_click()
    assert has_element?(view, ~s(details.tasks-done[open] #dk-task-dts-c-#{c.n}[phx-mounted]))
  end

  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @tag :requires_plugins
  test "Active Document lists the tasks that link to the open document", c do
    type = "dts_post_#{c.n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Task posts",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    id = "dts-doc-#{c.n}"

    {:ok, _} =
      Content.create_document(type, %{"doc_id" => id, "title" => "Linked post"}, @dataset)

    {:ok, _} = Content.publish_document(id, type, @dataset)

    task("dts-paper-#{c.n}", "Linked by papers", c.scope, %{
      "lifecycle_status" => "open",
      "papers" => [id]
    })

    task("dts-child-#{c.n}", "Linked by parent", c.scope, %{
      "lifecycle_status" => "open",
      "parent_id" => "drafts." <> id
    })

    task("dts-loose-#{c.n}", "Not linked", c.scope, %{"lifecycle_status" => "open"})

    other = Barkpark.TenancyFixtures.create_workspace!()
    far = {other.id, Barkpark.TenancyFixtures.create_project!(other).id}

    task("dts-far-#{c.n}", "Linked elsewhere", far, %{
      "lifecycle_status" => "open",
      "papers" => [id]
    })

    # With no document open, the tab says to open one.
    {:ok, view, _html} = live(c.conn, c.base)
    open_sidebar(view)
    view |> element("#dk-tasks-tab-document") |> render_click()
    assert has_element?(view, "#{@panel} .tasks-empty h3", "Open a document to see its task")

    {:ok, view, _html} = live(c.conn, "#{c.base}/#{type};#{id}")
    render_async(view, 5_000)
    open_sidebar(view)
    view |> element("#dk-tasks-tab-document") |> render_click()
    assert has_element?(view, ~s(#dk-tasks-tab-document[aria-selected="true"]))

    html = view |> element(@panel) |> render()
    assert html =~ "Linked by papers"
    assert html =~ "Linked by parent"
    refute html =~ "Not linked"
    refute html =~ "Linked elsewhere"
  end

  test "with the Tasks plugin off there is no button, no drawer item and no sidebar", c do
    {:ok, _} = Tenancy.set_workspace_plugin_settings(c.ws_id, %{"tasks" => %{"enabled" => false}})
    task("dts-off-#{c.n}", "Hidden while off", c.scope, %{"lifecycle_status" => "open"})

    {:ok, view, html} = live(c.conn, c.base)
    refute has_element?(view, "#dk-tasks-btn")
    refute has_element?(view, "#dk-drawer [data-desk-drawer-tasks]")

    # A forged press does nothing.
    render_click(view, "desk-tasks-toggle", %{})
    refute has_element?(view, "#dk-tasks")
    refute html =~ "Hidden while off"
  end

  # task-201728402ff92af7: `:desk_tasks?` was read at mount only, so a live
  # patch into a workspace with the plugin off kept the button and the sidebar.
  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @tag :requires_plugins
  test "a patch into a workspace with Tasks off drops the button, drawer item and sidebar", c do
    email = "desk-tasks-patch-#{c.n}@example.com"

    {:ok, user} =
      Barkpark.Accounts.register_user(%{email: email, password: "correct-horse-battery"})

    [on, off] =
      for name <- ~w(on off) do
        ws = Barkpark.TenancyFixtures.create_workspace!("dts-#{name}-#{c.n}")
        proj = Barkpark.TenancyFixtures.create_project!(ws, "default")
        {:ok, _} = Tenancy.get_or_create_dataset(proj, @dataset)
        {:ok, _} = Tenancy.Auth.create_membership(ws.id, user.id, "admin", "user")
        "/w/#{ws.slug}/p/default/d/#{@dataset}/studio/_desk"
      end

    off_ws = Tenancy.get_workspace_by_slug("dts-off-#{c.n}")

    {:ok, _} =
      Tenancy.set_workspace_plugin_settings(off_ws.id, %{"tasks" => %{"enabled" => false}})

    {:ok, raw} = Barkpark.Accounts.create_user_session_token(user)
    conn = Plug.Test.init_test_session(scoped_conn(), %{"user_session" => raw})

    {:ok, view, _html} = live(conn, on)
    open_sidebar(view)

    render_patch(view, off)
    refute has_element?(view, "#dk-tasks-btn")
    refute has_element?(view, "#dk-drawer [data-desk-drawer-tasks]")
    refute has_element?(view, "#dk-tasks")
    render_click(view, "desk-tasks-toggle", %{})
    refute has_element?(view, "#dk-tasks")

    render_patch(view, on)
    assert has_element?(view, @bar)
    assert has_element?(view, @drawer_tasks)
    refute has_element?(view, "#dk-tasks")
    open_sidebar(view)
  end

  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @tag :requires_plugins
  test "an editor can open Tasks from Desk", c do
    raw = "desk-tasks-member-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-tasks-member", @dataset, ~w(read write), c.ws_id)
    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})

    assert {:ok, view, _html} = live(conn, c.base)
    open_sidebar(view)
    assert has_element?(view, @panel)
  end

  test "the reads are held to one workspace and project, and refuse a read without one", c do
    {other_ws, other_proj} = other_workspace_task(c)
    task("dts-mine-#{c.n}", "Mine", c.scope, %{"lifecycle_status" => "open"})
    {ws_id, proj_id} = c.scope

    opts = [dataset: @dataset, workspace_id: ws_id, project_id: proj_id]
    assert TasksRead.get("dts-other-#{c.n}", opts) == nil
    assert %{title: "Mine"} = TasksRead.get("dts-mine-#{c.n}", opts)

    assert %{title: "Other workspace's task"} =
             TasksRead.get("dts-other-#{c.n}",
               workspace_id: other_ws,
               project_id: other_proj,
               dataset: @dataset
             )

    %{todo: todo} = TasksRead.list("all", opts)
    assert Enum.map(todo, & &1.doc_id) == ["dts-mine-#{c.n}"]

    for bad <- [[workspace_id: nil, project_id: proj_id], [workspace_id: ws_id, project_id: nil]] do
      assert_raise ArgumentError, fn -> TasksRead.list("all", [dataset: @dataset] ++ bad) end

      assert_raise ArgumentError, fn ->
        TasksRead.get("dts-mine-#{c.n}", [dataset: @dataset] ++ bad)
      end
    end
  end

  # Review of #27767 (B1): every project has its own "production" dataset, so
  # the slug alone read every project's tasks. The desk reads one project, as
  # `/v1/tasks` does, and a row with no project is not listed there either.
  describe "held to the desk's project, as /v1/tasks" do
    # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
    @describetag :requires_plugins

    setup c do
      {ws_id, proj_id} = c.scope
      p2 = Barkpark.TenancyFixtures.create_project!(c.ws)
      task("dts-p1-#{c.n}", "Project one task", c.scope, %{"lifecycle_status" => "open"})
      task("dts-p1b-#{c.n}", "Project one later", c.scope, %{"lifecycle_status" => "open"})
      task("dts-p1d-#{c.n}", "Project one done", c.scope, %{"lifecycle_status" => "done"})
      task("dts-p2-#{c.n}", "Project two task", {ws_id, p2.id}, %{"lifecycle_status" => "open"})
      task("dts-p2d-#{c.n}", "Project two done", {ws_id, p2.id}, %{"lifecycle_status" => "done"})
      task("dts-np-#{c.n}", "No project task", {ws_id, nil}, %{"lifecycle_status" => "open"})

      {:ok,
       p2: p2,
       p1_base: c.base,
       p2_base: "/w/#{c.ws.slug}/p/#{p2.slug}/d/#{@dataset}/studio/_desk",
       proj_id: proj_id}
    end

    defp listed(view) do
      ~r/id="dk-task-([^"]+)"/
      |> Regex.scan(view |> element(@panel) |> render(), capture: :all_but_first)
      |> List.flatten()
      |> MapSet.new()
    end

    test "each project's desk lists only its own tasks, and none with no project", c do
      {:ok, p1, _html} = live(c.conn, c.p1_base)
      open_sidebar(p1)

      assert listed(p1) ==
               MapSet.new(["dts-p1-#{c.n}", "dts-p1b-#{c.n}", "dts-p1d-#{c.n}"])

      html = p1 |> element(@panel) |> render()
      refute html =~ "Project two"
      refute html =~ "No project task"

      {:ok, p2, _html} = live(c.conn, c.p2_base)
      open_sidebar(p2)
      assert listed(p2) == MapSet.new(["dts-p2-#{c.n}", "dts-p2d-#{c.n}"])
    end

    test "a project-two task id forged into open, walk or tab is refused", c do
      {:ok, view, _html} = live(c.conn, c.p1_base)
      open_sidebar(view)
      panel = with_target(view, "#dk-tasks")

      for id <- ["dts-p2-#{c.n}", "drafts.dts-p2-#{c.n}", "dts-np-#{c.n}"] do
        render_click(panel, "open", %{"id" => id})
        html = view |> element(@panel) |> render()
        refute html =~ "Project two task", "open #{id}"
        refute html =~ "No project task", "open #{id}"
        refute has_element?(view, "#{@panel} .tasks-crumbs")
      end

      # Walk from project one's first task never lands on project two's.
      view |> element("#dk-task-dts-p1-#{c.n}") |> render_click()

      for dir <- ~w(next prev next next next) do
        render_click(panel, "walk", %{"to" => dir})
        html = view |> element(@panel) |> render()
        refute html =~ "Project two"
        refute html =~ "No project task"
      end

      for tab <- ~w(all document assigned subscribed) do
        render_click(panel, "back", %{})
        render_click(panel, "tab", %{"tab" => tab})
        refute view |> element(@panel) |> render() =~ "Project two"
      end
    end

    # Review of #27767 r2 (N1), task-5316f30cfdb0835b: a live patch to project
    # two's desk, the sidebar open, kept project one's rows until a tab switch.
    test "a patch to project two's desk with the sidebar open lists project two's tasks", c do
      {:ok, view, _html} = live(c.conn, c.p1_base)
      open_sidebar(view)
      assert MapSet.member?(listed(view), "dts-p1-#{c.n}")

      render_patch(view, c.p2_base)

      assert has_element?(view, @panel)
      assert listed(view) == MapSet.new(["dts-p2-#{c.n}", "dts-p2d-#{c.n}"])
      refute view |> element(@panel) |> render() =~ "Project one"

      # And back: project one's rows, none of project two's.
      render_patch(view, c.p1_base)
      assert listed(view) == MapSet.new(["dts-p1-#{c.n}", "dts-p1b-#{c.n}", "dts-p1d-#{c.n}"])
    end

    test "a patch to another dataset's desk with the sidebar open lists its tasks", c do
      {ws_id, proj_id} = c.scope
      {:ok, _} = Tenancy.get_or_create_dataset(Tenancy.get_project_by_id(proj_id), "staging")

      Repo.insert!(%Document{
        doc_id: "dts-st-#{c.n}",
        type: "task",
        dataset: "staging",
        status: "published",
        title: "Staging task",
        rev: "rev-dts-st-#{c.n}",
        workspace_id: ws_id,
        project_id: proj_id,
        content: %{"lifecycle_status" => "open"}
      })

      {:ok, view, _html} = live(c.conn, c.p1_base)
      open_sidebar(view)
      assert MapSet.member?(listed(view), "dts-p1-#{c.n}")

      render_patch(view, String.replace(c.p1_base, "/d/#{@dataset}/", "/d/staging/"))
      assert listed(view) == MapSet.new(["dts-st-#{c.n}"])
    end

    test "the sidebar lists the ids /v1/tasks gives the same admin", c do
      api =
        scoped_conn()
        |> put_req_header("authorization", "Bearer " <> c.raw)
        |> get("/v1/tasks?dataset=#{@dataset}&limit=1000")
        |> json_response(200)
        |> Map.fetch!("docs")
        |> MapSet.new(&String.replace_prefix(&1["doc_id"], "drafts.", ""))

      {:ok, view, _html} = live(c.conn, c.p1_base)
      open_sidebar(view)
      assert listed(view) == api
      assert MapSet.member?(api, "dts-p1-#{c.n}")
      refute MapSet.member?(api, "dts-p2-#{c.n}")
      refute MapSet.member?(api, "dts-np-#{c.n}")
    end
  end

  # Review of #27767 (B2): TanStack's panel lies over the panes from 900 px
  # down and takes the whole width from 600 px down (`max-width: 900px` and
  # `600px`, styles.css); its button gives way under 900 (`899px`).
  test "the sidebar's breakpoints are TanStack's" do
    css = rendered_to_string(BarkparkWeb.Studio.Desk.TasksStyle.sheet(%{}))

    over =
      ~r/@media \(max-width: 900px\) \{\s*\.dk\.dk-tasks-host\[data-tasks-open\] > \.panes \{ margin-right: 0; \}/

    full = ~r/@media \(max-width: 600px\) \{\s*\.dk \.tasks-panel \{ left: 0; width: auto;/

    button =
      ~r/@media \(max-width: 899px\) \{\s*\.studio-shell:has\(\.dk\) \.navbar \.studio-bar-right > \.tasks-btn \{ display: none; \}/

    assert css =~ over
    assert css =~ full
    assert css =~ button
    refute css =~ "max-width: 599px"
  end
end
