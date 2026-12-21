defmodule BarkparkWeb.Studio.DeskTasksCreateTest do
  @moduledoc """
  The desk Tasks sidebar's create form (task-33b562b8ee16bb4f), as the
  TanStack Studio's `TaskCreate.tsx`: "New task" in the sidebar's header and
  "Create new task" in an empty list open it, and "Create Task" files the task.

  A task is filed as `bp task create --publish` files it: one batch through the
  mutate door (`Content.apply_mutations/3`), the create and the publish
  together, in the desk's workspace, project and dataset. The publish wall's
  rules hold (a description, registered tags), and a refusal writes nothing.
  """
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: the tasks plugin owns the task schema and the desk Tasks sidebar
  @moduletag :requires_plugins

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.{Accounts, Auth}
  alias Barkpark.Content.Document
  alias Barkpark.Content.Revision
  alias Barkpark.Repo
  alias Barkpark.Tenancy

  @dataset "production"
  @bar ~s(#studio-bar .studio-bar-right > button#dk-tasks-btn)
  @panel ~s(aside#dk-tasks.tasks-panel)
  @form ~s(#{@panel} form#dk-task-create)

  setup %{conn: conn} do
    Repo.delete_all(from(d in Document, where: d.type == "task"))
    Barkpark.LabelFixtures.register_tags!(@dataset, ["studio", "testing"])

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    ws_id = Tenancy.get_default_workspace().id
    raw = "desk-tasks-create-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-tasks-create", @dataset, ~w(read write admin), ws_id)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     workspace: ws,
     ws_id: ws_id,
     proj_id: proj.id,
     n: System.unique_integer([:positive])}
  end

  defp tasks, do: Repo.all(from(d in Document, where: d.type == "task"))

  defp open_sidebar(c) do
    {:ok, view, _html} = live(c.conn, c.base)
    view |> element(@bar) |> render_click()
    view
  end

  defp filled(title, description \\ "Why this task exists, in a full sentence."),
    do: %{
      "task" => %{
        "title" => title,
        "description" => description,
        "tags" => %{
          "0" => %{
            "tag" => "studio",
            "strength" => "70",
            "rationale" => "desk parity with the TanStack Studio"
          }
        }
      }
    }

  test "New task opens the form; Create Task files the task in the desk's scope and lists it",
       c do
    view = open_sidebar(c)
    view |> element(~s(#{@panel} .tasks-head button.tasks-new), "New task") |> render_click()
    assert has_element?(view, @form)
    assert has_element?(view, ~s(#{@form} input[aria-label="Task title"]))
    assert has_element?(view, ~s(#{@form} textarea[aria-label="Add description"]))

    title = "Filed from the desk #{c.n}"
    view |> element(@form) |> render_submit(filled(title))
    assert tasks() == []
    assert has_element?(view, "#publish-review [data-publish-result]", title)
    # Cross the second boundary of the server's created_by.at stamp.
    Process.sleep(1050)
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    assert [row] = Enum.reject(tasks(), &String.starts_with?(&1.doc_id, "drafts."))
    assert row.title == title
    assert row.status == "published"
    assert {row.workspace_id, row.project_id, row.dataset} == {c.ws_id, c.proj_id, @dataset}
    assert row.content["lifecycle_status"] == "open"
    assert row.content["kind"] == "task"
    assert [%{"tag" => "studio", "strength" => 70}] = row.content["tags"]
    refute Enum.any?(tasks(), &String.starts_with?(&1.doc_id, "drafts."))

    # The sidebar shows it: the list, with its title.
    refute has_element?(view, @form)
    assert has_element?(view, "#{@panel} #dk-task-#{row.doc_id}", title)
  end

  test "Create new task in an empty list opens the same form", c do
    view = open_sidebar(c)

    view
    |> element(~s(#{@panel} .tasks-empty button), "Create new task")
    |> render_click()

    assert has_element?(view, @form)
  end

  test "a title is required, and a wall refusal explains the rule without writing anything",
       c do
    {:ok, _} = Tenancy.set_workspace_locale(c.workspace, "en")
    view = open_sidebar(c)
    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()

    view |> element(@form) |> render_submit(filled(""))
    assert has_element?(view, ~s(#{@form} [role=alert]), "Title is required")

    view |> element(@form) |> render_submit(filled("Short description #{c.n}", "Too short"))
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    assert alert(view) ==
             "Publish blocked: description — A description must be non-trivial (at least 20 characters). — " <>
               "Write a description that summarizes the document in a sentence or two."

    # Neither a published task nor a draft: a draft alone is a task no board
    # or `bp task ready` lists.
    assert tasks() == []
  end

  test "a publish-wall refusal uses the workspace's Norwegian locale", c do
    {:ok, _} = Tenancy.set_workspace_locale(c.workspace, "nb-NO")
    view = open_sidebar(c)
    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()

    view |> element(@form) |> render_submit(filled("Kort beskrivelse #{c.n}", "For kort"))
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    assert alert(view) ==
             "Publisering blokkert: description — En beskrivelse må ha innhold (minst 20 tegn). — " <>
               "Skriv en beskrivelse som oppsummerer dokumentet i en setning eller to."

    assert tasks() == []
  end

  test "a tag beyond the first 500 suggestions can be typed and published", c do
    tag = "zzzz-task-create"
    earlier = for i <- 1..500, do: "early-task-create-#{i}"
    Barkpark.LabelFixtures.register_tags!(@dataset, [tag | earlier])
    view = open_sidebar(c)
    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()

    assert has_element?(view, ~s(#{@form} input[type="text"][list="dk-task-tag-suggestions"]))
    assert has_element?(view, ~s(#{@form} datalist option[value="early-task-create-1"]))
    refute has_element?(view, ~s(#{@form} datalist option[value="#{tag}"]))

    params = put_in(filled("Typed tag #{c.n}"), ["task", "tags", "0", "tag"], tag)
    view |> form(@form, params) |> render_submit()
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    assert [row] = tasks()
    assert row.status == "published"
    assert [%{"tag" => ^tag}] = row.content["tags"]
  end

  test "a project patch closes the form and rejects its submit even after reopening", c do
    project = Barkpark.TenancyFixtures.create_project!(c.workspace)
    {:ok, _} = Tenancy.get_or_create_dataset(project, @dataset)
    base = "/w/#{c.workspace.slug}/p/#{project.slug}/d/#{@dataset}/studio/_desk"
    view = open_sidebar(c)
    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()
    token = form_token(view)

    render_patch(view, c.base <> "?q=1")
    assert form_token(view) == token

    render_patch(view, base)
    assert has_element?(view, @panel)
    refute has_element?(view, @form)
    stale_params = Map.put(filled("Stale task #{c.n}"), "form_token", token)
    render_submit(with_target(view, "#dk-tasks"), "create", stale_params)
    assert tasks() == []

    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()
    refute form_token(view) == token
    render_submit(with_target(view, "#dk-tasks"), "create", stale_params)
    assert tasks() == []

    view |> element(@form) |> render_submit(filled("Fresh task #{c.n}"))
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)
    assert [%{title: title, project_id: project_id, status: "published"}] = tasks()
    assert title == "Fresh task #{c.n}"
    assert project_id == project.id
  end

  test "an unregistered tag is refused by the wall and leaves no draft", c do
    view = open_sidebar(c)
    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()

    params = put_in(filled("Unregistered tag #{c.n}"), ["task", "tags", "0", "tag"], "nope")
    view |> element(@form) |> render_submit(params)
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    assert has_element?(view, ~s(#{@form} [role=alert]))
    assert tasks() == []
  end

  # QuotaGate is a parent hook too: a suspended or full workspace refuses the
  # create as the desk's own events are refused (`TaskWriteGate`).
  test "a workspace suspended under the open desk files no task", c do
    view = open_sidebar(c)
    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()
    {:ok, _} = Barkpark.Tenancy.Quota.suspend(Tenancy.get_default_workspace(), "probe")

    view |> element(@form) |> render_submit(filled("Suspended #{c.n}"))

    assert has_element?(view, ~s(#{@form} [role=alert]), "suspended")
    assert tasks() == []
  end

  test "a workspace at its document quota files no task", c do
    view = open_sidebar(c)
    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()

    Repo.update_all(
      from(w in Barkpark.Tenancy.Workspace, where: w.id == ^c.ws_id),
      set: [quota: 0]
    )

    view |> element(@form) |> render_submit(filled("Full #{c.n}"))

    assert has_element?(view, ~s(#{@form} [role=alert]), "document quota")
    assert tasks() == []
  end

  test "a forged create cannot name another scope or id; the task lands in the desk's", c do
    {:ok, view, _html} = live(c.conn, c.base)
    view |> element(@bar) |> render_click()
    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()
    p2 = Barkpark.TenancyFixtures.create_project!(Tenancy.get_default_workspace())
    forged = "forged-#{c.n}"

    smuggled = %{
      "_id" => "drafts." <> forged,
      "workspace_id" => Ecto.UUID.generate(),
      "project_id" => p2.id,
      "dataset" => "other",
      "type" => "post"
    }

    params = Map.put(filled("Forged #{c.n}"), "form_token", form_token(view))
    params = Map.merge(%{params | "task" => Map.merge(params["task"], smuggled)}, smuggled)
    render_click(with_target(view, "#dk-tasks"), "create", params)
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    assert [row] = Enum.reject(tasks(), &String.starts_with?(&1.doc_id, "drafts."))
    assert {row.workspace_id, row.project_id, row.dataset} == {c.ws_id, c.proj_id, @dataset}
    assert row.type == "task"
    refute row.doc_id =~ "forged"
    refute Repo.exists?(from(d in Document, where: like(d.doc_id, ^"%#{forged}%")))
    refute Repo.exists?(from(d in Document, where: d.project_id == ^p2.id))
  end

  # As DeskChromeCreateFreshTokenTest: a token cut to read, revoked or expired
  # while the desk is open files nothing (task-6dd234b8f84baaf5's rule).
  for {label, change} <- [
        {"cut to read", %{permissions: ["read"]}},
        {"revoked", %{revoked_at: ~U[2026-01-01 00:00:00Z]}},
        {"expired", %{expires_at: ~U[2026-01-01 00:00:00Z]}}
      ] do
    test "a token #{label} under the open desk files no task", c do
      view = open_sidebar(c)
      view |> element(~s(#{@panel} button.tasks-new)) |> render_click()

      hash = Barkpark.Auth.ApiToken.hash_token(c.conn.private.plug_session["api_token"])

      {:ok, _} =
        Barkpark.Auth.ApiToken
        |> Repo.get_by!(token_hash: hash)
        |> Ecto.Changeset.change(unquote(Macro.escape(change)))
        |> Repo.update()

      view |> element(@form) |> render_submit(filled("Cut token #{c.n}"))
      assert tasks() == []
      assert has_element?(view, ~s(#{@form} [role=alert]))
    end

    test "a token #{label} under a dual-credential desk attributes the task to the account", c do
      {:ok, user} =
        Accounts.register_user(%{
          email: "desk-task-#{c.n}@example.com",
          password: "a long test password"
        })

      {:ok, _} = Tenancy.Auth.create_membership(c.ws_id, user.id, "admin", "user")
      {:ok, session} = Accounts.create_user_session_token(user)
      raw = c.conn.private.plug_session["api_token"]

      conn = Plug.Test.init_test_session(c.conn, %{"api_token" => raw, "user_session" => session})
      view = open_sidebar(%{c | conn: conn})
      view |> element(~s(#{@panel} button.tasks-new)) |> render_click()

      token = Repo.get_by!(Auth.ApiToken, token_hash: Auth.ApiToken.hash_token(raw))
      {:ok, _} = token |> Ecto.Changeset.change(unquote(Macro.escape(change))) |> Repo.update()

      view |> element(@form) |> render_submit(filled("Account task #{c.n}"))
      BarkparkWeb.PublishReviewTestHelpers.confirm(view)

      assert [%{doc_id: id, status: "published"}] = tasks()

      actors =
        Repo.all(
          from(r in Revision,
            where: r.workspace_id == ^c.ws_id and r.doc_id in ^[id, "drafts." <> id],
            distinct: true,
            select: {r.actor_kind, r.actor_id}
          )
        )

      assert actors == [{"user", user.id}]
    end
  end

  test "Discard goes back to the list and files nothing", c do
    view = open_sidebar(c)
    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()
    view |> element(~s(#{@form} button), "Discard") |> render_click()
    refute has_element?(view, @form)
    assert has_element?(view, ~s(#{@panel} [role=tablist]))
    assert tasks() == []
  end

  defp form_token(view) do
    [token] =
      view
      |> element(~s(#{@form} input[name="form_token"]))
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("value")

    token
  end

  defp alert(view) do
    view
    |> element(~s(#{@form} [role=alert]))
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.trim()
  end
end
