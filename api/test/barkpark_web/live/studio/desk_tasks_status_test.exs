defmodule BarkparkWeb.Studio.DeskTasksStatusTest do
  @moduledoc """
  The desk's Tasks sidebar changes a task's status through the task verbs,
  never by writing `lifecycle_status` (task-e9d318ece27b4906). TanStack's
  "Change status" toggle (`TasksPanel.tsx` `StatusToggle`), in the task view
  and on each row:

    * not done -> Done: the desk claims the task as `desk:<principal>` and
      closes it on that claim's epoch, in one action.
    * Done -> open: `Tasks.stage/3`, the reopen edge.

  A refusal is shown in the API's own words, and leaves the row as it was:
  another worker's claim is never released or taken, and a claim the desk
  took for a close that was refused is released again.
  """
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @moduletag :requires_plugins

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.{Accounts, Auth, Content}
  alias Barkpark.Content.{Document, MutationEvent}
  alias Barkpark.Repo
  alias Barkpark.Tasks
  alias Barkpark.Tenancy

  @dataset "production"
  @bar ~s(#studio-bar .studio-bar-right > button#dk-tasks-btn)
  @panel ~s(aside#dk-tasks.tasks-panel)
  @toggle ~s(button.task-status[role="checkbox"][aria-label="Change status"])

  setup %{conn: conn} do
    Repo.delete_all(from(d in Document, where: d.type == "task"))

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    ws_id = Tenancy.get_default_workspace().id
    raw = "desk-tasks-status-" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "desk-tasks-status", @dataset, ~w(read write admin), ws_id)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     ws: ws,
     scope: {ws_id, proj.id},
     token_id: token_id(token),
     worker: "desk:token-#{token_id(token)}",
     n: System.unique_integer([:positive])}
  end

  defp token_id({:ok, %{id: id}}), do: id
  defp token_id(%{id: id}), do: id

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
      content: Map.put_new(content, "kind", "task")
    })
  end

  defp criterion(met?),
    do: [
      %{
        "criterion" => "The thing works",
        "met" => met?,
        "evidence" => if(met?, do: "run 1", else: "")
      }
    ]

  defp stored(doc_id) do
    Repo.one!(from(d in Document, where: d.type == "task" and d.doc_id == ^doc_id))
  end

  defp staged_event(doc_id) do
    Repo.one!(
      from(e in MutationEvent, where: e.doc_id == ^doc_id and e.mutation == "task.staged")
    ).document
  end

  defp claim_opts({ws_id, project_id}),
    do: [workspace_id: ws_id, project_id: project_id, dataset: @dataset]

  defp open_view(c, doc_id) do
    {:ok, view, _html} = live(c.conn, c.base)
    view |> element(@bar) |> render_click()
    view |> element("#dk-task-#{doc_id}") |> render_click()
    assert has_element?(view, "#{@panel} .tasks-crumbs")
    view
  end

  test "Change status in a task's view closes it done through a desk claim", c do
    id = "dts-s-#{c.n}"

    task(id, "Close me", c.scope, %{
      "lifecycle_status" => "open",
      "acceptance_criteria" => criterion(true)
    })

    view = open_view(c, id)

    assert has_element?(view, ~s(#{@panel} .task-view-title #{@toggle}[aria-checked="false"]))
    view |> element("#{@panel} .task-view-title #{@toggle}") |> render_click()

    row = stored(id)
    assert row.content["lifecycle_status"] == "done"
    assert row.content["claim"]["worker"] == c.worker
    assert row.content["claim"]["closed_by"] == c.worker
    assert has_element?(view, ~s(#{@panel} .task-view-title #{@toggle}[aria-checked="true"]))
    assert has_element?(view, "#{@panel} .task-facts dd", "Done")
    refute has_element?(view, "#{@panel} [role=alert]")
  end

  test "Change status on a done task reopens it through the stage verb", c do
    id = "dts-r-#{c.n}"

    task(id, "Reopen me", c.scope, %{
      "lifecycle_status" => "done",
      "acceptance_criteria" => criterion(true)
    })

    view = open_view(c, id)

    view
    |> element("#{@panel} .task-view-title #{@toggle}[aria-checked=\"true\"]")
    |> render_click()

    assert stored(id).content["lifecycle_status"] == "open"
    assert staged_event(id)["caller"] == %{"kind" => "api_token", "id" => c.token_id}
    assert has_element?(view, ~s(#{@panel} .task-view-title #{@toggle}[aria-checked="false"]))
  end

  for credential <- [:account_only, :revoked_token] do
    test "reopening a task records the verified account with #{credential}", c do
      {:ok, user} =
        Accounts.register_user(%{
          email: "desk-reopen-#{c.n}@example.com",
          password: "a long test password"
        })

      {:ok, _} = Tenancy.Auth.create_membership(c.ws.id, user.id, "admin", "user")
      {:ok, session} = Accounts.create_user_session_token(user)
      raw = c.conn.private.plug_session["api_token"]
      session_params = %{"user_session" => session}

      session_params =
        if unquote(credential) == :revoked_token,
          do: Map.put(session_params, "api_token", raw),
          else: session_params

      conn = Plug.Test.init_test_session(scoped_conn(), session_params)
      id = "dts-user-reopen-#{c.n}"
      task(id, "Reopen as the account", c.scope, %{"lifecycle_status" => "done"})
      view = open_view(%{c | conn: conn}, id)

      if unquote(credential) == :revoked_token do
        # Change the stored token while the socket stays open so the press
        # must resolve its principal from the latest credentials.
        Auth.ApiToken
        |> Repo.get!(c.token_id)
        |> Ecto.Changeset.change(revoked_at: ~U[2026-01-01 00:00:00Z])
        |> Repo.update!()
      end

      view |> element("#{@panel} .task-view-title #{@toggle}") |> render_click()

      assert stored(id).content["lifecycle_status"] == "open"
      event = staged_event(id)
      assert event["caller"] == %{"kind" => "user", "id" => user.id}
      refute Map.has_key?(event, "caller_token_id")
    end
  end

  test "a dual-credential Desk claims as the token when the account has no write seat", c do
    {:ok, user} =
      Accounts.register_user(%{
        email: "desk-status-#{c.n}@example.com",
        password: "a long test password"
      })

    {:ok, session} = Accounts.create_user_session_token(user)
    raw = c.conn.private.plug_session["api_token"]
    conn = Plug.Test.init_test_session(c.conn, %{"api_token" => raw, "user_session" => session})
    id = "dts-dual-#{c.n}"

    task(id, "Close me as the token", c.scope, %{
      "lifecycle_status" => "open",
      "acceptance_criteria" => criterion(true)
    })

    view = open_view(%{c | conn: conn}, id)
    view |> element("#{@panel} .task-view-title #{@toggle}") |> render_click()

    assert stored(id).content["claim"]["closed_by"] == c.worker
  end

  test "a row's Change status moves it between To Do and Done", c do
    id = "dts-l-#{c.n}"

    task(id, "Row task", c.scope, %{
      "lifecycle_status" => "open",
      "acceptance_criteria" => criterion(true)
    })

    {:ok, view, _html} = live(c.conn, c.base)
    view |> element(@bar) |> render_click()

    view |> element(~s(#{@panel} ul[aria-label="To Do"] li.task-row #{@toggle})) |> render_click()
    assert stored(id).content["lifecycle_status"] == "done"
    assert has_element?(view, ~s(#{@panel} ul[aria-label="Done"] #dk-task-#{id}))

    view |> element(~s(#{@panel} ul[aria-label="Done"] li.task-row #{@toggle})) |> render_click()
    assert stored(id).content["lifecycle_status"] == "open"
    assert has_element?(view, ~s(#{@panel} ul[aria-label="To Do"] #dk-task-#{id}))
  end

  test "an editor cannot toggle another owner's task on an owner-scoped schema", c do
    opts = claim_opts(c.scope)

    assert {:ok, _} =
             Content.upsert_schema(
               %{"name" => "task", "title" => "Tasks", "owner_scoped" => true, "fields" => []},
               @dataset,
               opts
             )

    {:ok, user} =
      Barkpark.Accounts.register_user(%{
        email: "task-editor-#{c.n}@example.com",
        password: "correct-horse-battery"
      })

    {:ok, _} = Barkpark.Tenancy.Auth.create_membership(c.ws.id, user.id, "member", "user")
    {:ok, raw} = Barkpark.Accounts.create_user_session_token(user)
    conn = Plug.Test.init_test_session(scoped_conn(), %{"user_session" => raw})

    doc = task("another-owner", "Another owner's task", c.scope, %{"lifecycle_status" => "done"})
    doc |> Ecto.Changeset.change(owner_id: Ecto.UUID.generate()) |> Repo.update!()

    {:ok, view, _html} = live(conn, c.base)
    view |> element(@bar) |> render_click()
    assert has_element?(view, @panel)

    render_click(with_target(view, "#dk-tasks"), "status", %{"id" => doc.doc_id})

    assert stored(doc.doc_id).content["lifecycle_status"] == "done"
    assert stored(doc.doc_id).rev == doc.rev
  end

  test "a draft close cannot unblock a published dependent for a contributor", c do
    slug = "dts-cascade-#{c.n}"

    draft =
      task("drafts." <> slug, "Draft blocker", c.scope, %{
        "lifecycle_status" => "open",
        "acceptance_criteria" => criterion(true)
      })
      |> Ecto.Changeset.change(status: "draft")
      |> Repo.update!()

    live = task("dependent-#{c.n}", "Live dependent", c.scope, %{"lifecycle_status" => "blocked"})
    {:ok, _} = Tasks.add_dep(live, draft)
    before = Repo.reload!(live)
    draft_before = Repo.reload!(draft)

    raw = Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "desk-cascade", @dataset, ~w(read write publish), c.ws.id)

    {:ok, _} =
      Tenancy.Members.update_role(c.ws.id, %{type: :api_token, id: token.id}, "contributor")

    conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})
    view = open_view(%{c | conn: conn}, slug)
    render_click(with_target(view, "#dk-tasks"), "status", %{"id" => slug})

    assert has_element?(view, "#{@panel} [role=alert]", "cannot publish")
    assert Repo.reload!(live) == before
    assert Repo.reload!(draft) == draft_before

    admin = open_view(c, slug)
    render_click(with_target(admin, "#dk-tasks"), "status", %{"id" => slug})
    assert Repo.reload!(draft).content["lifecycle_status"] == "done"
    assert Repo.reload!(live).content["lifecycle_status"] == "open"
  end

  test "closing an owned draft leaves another owner's published twin untouched", c do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "task", "title" => "Tasks", "owner_scoped" => true, "fields" => []},
        @dataset,
        claim_opts(c.scope)
      )

    {:ok, editor} =
      Barkpark.Accounts.register_user(%{
        email: "task-draft-owner-#{c.n}@example.com",
        password: "correct-horse-battery"
      })

    {:ok, _} = Tenancy.Auth.create_membership(c.ws.id, editor.id, "member", "user")
    {:ok, raw} = Barkpark.Accounts.create_user_session_token(editor)
    conn = Plug.Test.init_test_session(scoped_conn(), %{"user_session" => raw})

    {:ok, publisher} =
      Barkpark.Accounts.register_user(%{
        email: "task-published-owner-#{c.n}@example.com",
        password: "correct-horse-battery"
      })

    slug = "task-with-two-owners"
    content = %{"lifecycle_status" => "open", "acceptance_criteria" => criterion(true)}

    draft =
      task("drafts." <> slug, "Editor's draft task", c.scope, content)
      |> Ecto.Changeset.change(owner_id: editor.id, status: "draft")
      |> Repo.update!()

    view = open_view(%{c | conn: conn}, slug)
    assert has_element?(view, "#{@panel} .task-view-title", "Editor's draft task")

    # A published twin appears after the status handler authorizes the draft.
    ref = make_ref()
    test_pid = self()
    view_pid = view.pid

    :ok =
      :telemetry.attach(
        ref,
        [:barkpark, :repo, :query],
        fn _, _, meta, _ ->
          if self() == view_pid and meta[:source] == "documents" and
               String.contains?(meta.query, "NOT EXISTS") and not Process.get(ref, false) do
            Process.put(ref, true)
            send(test_pid, {:draft_read, ref})

            receive do
              {:twin_inserted, ^ref} -> :ok
            after
              5_000 -> raise "published twin was not inserted"
            end
          end
        end,
        nil
      )

    published =
      try do
        click =
          Task.async(fn ->
            render_click(with_target(view, "#dk-tasks"), "status", %{"id" => slug})
          end)

        assert_receive {:draft_read, ^ref}, 5_000

        published =
          task(slug, "Another owner's published task", c.scope, content)
          |> Ecto.Changeset.change(owner_id: publisher.id)
          |> Repo.update!()

        send(view_pid, {:twin_inserted, ref})
        Task.await(click)
        published
      after
        :telemetry.detach(ref)
      end

    assert Repo.reload!(published) == published
    assert Repo.reload!(draft).content["lifecycle_status"] == "done"
  end

  test "an unmet criterion refuses the close in the API's words and releases the desk's claim",
       c do
    id = "dts-u-#{c.n}"

    task(id, "Not yet", c.scope, %{
      "lifecycle_status" => "open",
      "acceptance_criteria" => criterion(false)
    })

    view = open_view(c, id)

    view |> element("#{@panel} .task-view-title #{@toggle}") |> render_click()

    assert has_element?(view, "#{@panel} [role=alert]", "criteria_unmet:0")
    row = stored(id)
    assert row.content["lifecycle_status"] == "open"
    # The desk's own claim, taken for this close, is released again.
    assert row.content["claim"]["released_by"] == c.worker or
             is_nil(row.content["claim"]["worker"])

    refute has_element?(view, ~s(#{@panel} .task-view-title #{@toggle}[aria-checked="true"]))
  end

  test "another worker's live claim is refused in the API's words and left as it was", c do
    id = "dts-o-#{c.n}"

    task(id, "Theirs", c.scope, %{
      "lifecycle_status" => "open",
      "acceptance_criteria" => criterion(true)
    })

    {:ok, _} = Tasks.claim_by_id(id, "other-worker", claim_opts(c.scope))
    before = stored(id)
    view = open_view(c, id)

    view |> element("#{@panel} .task-view-title #{@toggle}") |> render_click()

    assert has_element?(view, "#{@panel} [role=alert]", "other-worker")
    row = stored(id)
    assert row.rev == before.rev
    assert row.content["claim"] == before.content["claim"]
    assert row.content["lifecycle_status"] == "in_progress"
  end

  for field <- ~w(assignee close_reason) do
    test "an editor cannot change protected task #{field}", c do
      field = unquote(field)
      id = "dts-lock-#{c.n}"
      opts = claim_opts(c.scope)

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "task",
            "title" => "Tasks",
            "fields" => [%{"name" => field, "type" => "string", "readOnly" => true}]
          },
          @dataset,
          opts
        )

      task(id, "Protected task", c.scope, %{
        "lifecycle_status" => "open",
        "acceptance_criteria" => criterion(true)
      })

      {:ok, _} =
        Tenancy.Members.update_role(c.ws.id, %{type: :api_token, id: c.token_id}, "member")

      before = stored(id)
      view = open_view(c, id)
      view |> element("#{@panel} .task-view-title #{@toggle}") |> render_click()

      assert has_element?(view, "#{@panel} [role=alert]", field)
      assert stored(id).rev == before.rev
      assert stored(id).content == before.content
    end
  end

  # As DeskChromeCreateFreshTokenTest: a token cut to read, revoked or expired while
  # the desk is open changes nothing (task-6dd234b8f84baaf5's rule). A
  # component's event never passes the LiveView's hooks, so the panel asks
  # `Caps` itself, at the press.
  for {label, change} <- [
        {"cut to read", %{permissions: ["read"]}},
        {"revoked", %{revoked_at: ~U[2026-01-01 00:00:00Z]}},
        {"expired", %{expires_at: ~U[2026-01-01 00:00:00Z]}}
      ] do
    test "a token #{label} under the open desk changes no status", c do
      id = "dts-t-#{c.n}"

      task(id, "Cut token", c.scope, %{
        "lifecycle_status" => "open",
        "acceptance_criteria" => criterion(true)
      })

      view = open_view(c, id)
      hash = Barkpark.Auth.ApiToken.hash_token(c.conn.private.plug_session["api_token"])

      {:ok, _} =
        Barkpark.Auth.ApiToken
        |> Repo.get_by!(token_hash: hash)
        |> Ecto.Changeset.change(unquote(Macro.escape(change)))
        |> Repo.update()

      view |> element("#{@panel} .task-view-title #{@toggle}") |> render_click()

      row = stored(id)
      assert row.content["lifecycle_status"] == "open"
      assert is_nil(row.content["claim"])
      assert has_element?(view, "#{@panel} [role=alert]")
    end
  end

  # QuotaGate is a parent hook too: /v1/tasks answers 403 workspace_suspended,
  # and the desk's own press must refuse the same (`TaskWriteGate`).
  for {label, from, to} <- [{"close", "open", "done"}, {"reopen", "done", "open"}] do
    test "a workspace suspended under the open desk refuses a #{label}", c do
      id = "dts-q-#{c.n}"

      task(id, "Suspended", c.scope, %{
        "lifecycle_status" => unquote(from),
        "acceptance_criteria" => criterion(true)
      })

      view = open_view(c, id)
      before = stored(id)
      {:ok, _} = Barkpark.Tenancy.Quota.suspend(Tenancy.get_default_workspace(), "probe")

      view |> element("#{@panel} .task-view-title #{@toggle}") |> render_click()

      row = stored(id)
      assert row.rev == before.rev
      assert row.content["lifecycle_status"] == unquote(from)
      refute row.content["lifecycle_status"] == unquote(to)
      assert is_nil(row.content["claim"])
      assert has_element?(view, "#{@panel} [role=alert]", "suspended")
    end
  end

  for {role, perms} <- [{"member", ~w(read)}, {"contributor", ~w(read write)}] do
    test "#{role} with #{inspect(perms)} cannot change a published task's status", c do
      id = "dts-role-#{c.n}"
      task(id, "Read this task", c.scope, %{"lifecycle_status" => "done"})

      raw = "dts-role-" <> Ecto.UUID.generate()
      {:ok, token} = Auth.create_token(raw, "dts-role", @dataset, unquote(perms), c.ws.id)

      {:ok, _} =
        Barkpark.Tenancy.Members.update_role(
          c.ws.id,
          %{type: :api_token, id: token.id},
          unquote(role)
        )

      conn = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})
      view = open_view(%{c | conn: conn}, id)
      render_click(with_target(view, "#dk-tasks"), "status", %{"id" => id})
      assert stored(id).content["lifecycle_status"] == "done"
    end
  end

  test "a task of another project forged into status is refused and not written", c do
    {ws_id, _} = c.scope
    p2 = Barkpark.TenancyFixtures.create_project!(c.ws)
    mine = "dts-m-#{c.n}"
    theirs = "dts-p2-#{c.n}"

    task(mine, "Mine", c.scope, %{
      "lifecycle_status" => "open",
      "acceptance_criteria" => criterion(true)
    })

    task(theirs, "Project two's", {ws_id, p2.id}, %{
      "lifecycle_status" => "open",
      "acceptance_criteria" => criterion(true)
    })

    {:ok, view, _html} = live(c.conn, c.base)
    view |> element(@bar) |> render_click()
    render_click(with_target(view, "#dk-tasks"), "status", %{"id" => theirs})

    assert stored(theirs).content["lifecycle_status"] == "open"
    assert is_nil(stored(theirs).content["claim"])
  end

  # The status verbs read a row only through `TasksRead.row/2`, held to the
  # desk's workspace, project and dataset; never by its primary key.
  test "a task of another workspace forged into status is refused, never read or written", c do
    ws2 = Barkpark.TenancyFixtures.create_workspace!()
    p2 = Barkpark.TenancyFixtures.create_project!(ws2)
    theirs = "dts-w2-#{c.n}"

    task(theirs, "Workspace two's", {ws2.id, p2.id}, %{
      "lifecycle_status" => "open",
      "acceptance_criteria" => criterion(true)
    })

    before = stored(theirs)
    {:ok, view, _html} = live(c.conn, c.base)
    view |> element(@bar) |> render_click()
    render_click(with_target(view, "#dk-tasks"), "status", %{"id" => theirs})

    assert has_element?(view, "#{@panel} [role=alert]", "not_found")
    after_press = stored(theirs)
    assert after_press.content == before.content
    assert after_press.rev == before.rev
    assert after_press.updated_at == before.updated_at
    refute has_element?(view, "#{@panel}", "Workspace two's")
  end
end
