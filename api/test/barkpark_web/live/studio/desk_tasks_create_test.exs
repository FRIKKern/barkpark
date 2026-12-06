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

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content.Document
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

  test "a title is required, and the wall's refusal is shown word for word; nothing is written",
       c do
    view = open_sidebar(c)
    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()

    view |> element(@form) |> render_submit(filled(""))
    assert has_element?(view, ~s(#{@form} [role=alert]), "Title is required")

    view |> element(@form) |> render_submit(filled("Short description #{c.n}", "Too short"))
    assert has_element?(view, ~s(#{@form} [role=alert]), "at least 20 characters")
    # Neither a published task nor a draft: a draft alone is a task no board
    # or `bp task ready` lists.
    assert tasks() == []
  end

  test "an unregistered tag is refused by the wall and leaves no draft", c do
    view = open_sidebar(c)
    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()

    params = put_in(filled("Unregistered tag #{c.n}"), ["task", "tags", "0", "tag"], "nope")
    view |> element(@form) |> render_submit(params)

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
    p2 = Barkpark.TenancyFixtures.create_project!(Tenancy.get_default_workspace())
    forged = "forged-#{c.n}"

    smuggled = %{
      "_id" => "drafts." <> forged,
      "workspace_id" => Ecto.UUID.generate(),
      "project_id" => p2.id,
      "dataset" => "other",
      "type" => "post"
    }

    params = filled("Forged #{c.n}")
    params = Map.merge(%{params | "task" => Map.merge(params["task"], smuggled)}, smuggled)
    render_click(with_target(view, "#dk-tasks"), "create", params)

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
  end

  test "Discard goes back to the list and files nothing", c do
    view = open_sidebar(c)
    view |> element(~s(#{@panel} button.tasks-new)) |> render_click()
    view |> element(~s(#{@form} button), "Discard") |> render_click()
    refute has_element?(view, @form)
    assert has_element?(view, ~s(#{@panel} [role=tablist]))
    assert tasks() == []
  end
end
