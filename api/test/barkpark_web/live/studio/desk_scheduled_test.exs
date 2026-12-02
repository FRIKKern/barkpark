defmodule BarkparkWeb.Studio.DeskScheduledTest do
  @moduledoc """
  The desk's Scheduled view (`Desk.Scheduled`): the dataset's pending and
  paused scheduled publishes, soonest first, with Pause, Resume and Cancel
  for a seat that may write.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Accounts, AccountsFixtures, Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.{ScheduledPublish, ScheduledPublishes}
  alias Barkpark.Tenancy.{Role, RolePermission}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.Studio.Desk.Scheduled

  @dataset "production"
  @type_name "notice"

  setup %{conn: conn} do
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Notice",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    raw = "dsch-token-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "dsch", @dataset, ["read", "write", "admin"], ws.id)

    user = AccountsFixtures.register_user(email("dsch"))
    {:ok, user} = Accounts.update_display_name(user, %{display_name: "Ada Planner"})

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     ws: ws,
     proj: proj,
     user: user,
     url: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk/_tools/scheduled"}
  end

  defp email(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}@example.com"

  defp schedule!(c, attrs \\ %{}) do
    base = %{
      workspace_id: c.ws.id,
      project_id: c.proj.id,
      dataset: @dataset,
      type: @type_name,
      doc_id: "dsch-#{System.unique_integer([:positive])}",
      publish_at: ~U[2031-01-15 09:00:00.000000Z],
      principal_type: "user",
      principal_id: c.user.id,
      acting_user_id: c.user.id
    }

    {:ok, row} = Repo.insert(ScheduledPublish.create_changeset(Map.merge(base, attrs)))
    row
  end

  defp draft!(c, title) do
    id = "dsch-doc-#{System.unique_integer([:positive])}"
    attrs = %{"doc_id" => id, "title" => title}
    scope = [workspace_id: c.ws.id, project_id: c.proj.id]
    {:ok, _} = Content.create_document(@type_name, attrs, @dataset, scope)
    id
  end

  defp row_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#dk-scheduled tbody tr")
    |> LazyHTML.attribute("id")
  end

  # The button hands its action to the page, which updates the list after:
  # the render after the click is the one that holds the new state.
  defp click(view, selector, text) do
    view |> element(selector, text) |> render_click()
    render(view)
  end

  defp status(row), do: Repo.get!(ScheduledPublish, row.id).status

  defp eventually(fun, tries \\ 40)
  defp eventually(fun, 0), do: fun.()
  defp eventually(fun, tries), do: fun.() || (Process.sleep(50) && eventually(fun, tries - 1))

  test "lists pending and paused, soonest first, in the workspace's zone; no other dataset", c do
    {:ok, _} = Tenancy.set_workspace_time_zone(c.ws, "Europe/Oslo")
    doc = draft!(c, "Spring notice")

    late = schedule!(c, %{doc_id: doc})
    soon = schedule!(c, %{publish_at: ~U[2031-01-14 09:00:00.000000Z]})
    {:ok, soon} = Repo.update(ScheduledPublish.pause_changeset(soon))
    mid = schedule!(c, %{publish_at: ~U[2031-01-14 12:00:00.000000Z]})
    other = schedule!(c, %{dataset: "dsch-other", publish_at: ~U[2031-01-13 09:00:00.000000Z]})
    gone = schedule!(c, %{publish_at: ~U[2031-01-13 10:00:00.000000Z]})
    {:ok, _} = Repo.update(ScheduledPublish.finish_changeset(gone, "cancelled", nil))

    {:ok, view, _html} = live(c.conn, c.url)

    assert page_title(view) =~ "Scheduled"
    assert row_ids(view) == Enum.map([soon, mid, late], &"dk-scheduled-#{&1.id}")
    refute has_element?(view, "#dk-scheduled-#{other.id}")
    refute has_element?(view, "#dk-scheduled-#{gone.id}")

    row = "#dk-scheduled-#{late.id}"
    assert has_element?(view, ~s(#{row} a[href$="#{doc}"]), "Spring notice")
    assert has_element?(view, "#{row} td", "Ada Planner")

    paused = ~s(#dk-scheduled-#{soon.id}[data-status="paused"])
    assert has_element?(view, "#{paused} td", "Paused")

    assert has_element?(
             view,
             ~s(#{paused} time[datetime="2031-01-14T09:00:00.000000Z"]),
             "2031-01-14 10:00 CET"
           )

    # Scheduled leads More and is the page; Structure is not. The drawer has it too.
    more = ~s(#dk-nav-more a.dk-nav-item.active[aria-current="page"][href="#{c.url}"])
    assert has_element?(view, more, "Scheduled")
    refute has_element?(view, ~s(.dk-nav > a.dk-nav-tab[aria-current="page"]), "Structure")
    assert has_element?(view, ~s(#dk-drawer nav a.drawer-item[href="#{c.url}"]), "Scheduled")
  end

  test "an empty dataset says nothing is scheduled", c do
    {:ok, view, _html} = live(c.conn, c.url)

    assert has_element?(view, "#dk-scheduled .dk-scheduled-empty", "Nothing is scheduled")
    refute has_element?(view, "#dk-scheduled table")
  end

  # A row with no document behind it: a change announces nothing, so the
  # list does not read again between the click and the assertion.
  test "Pause, Resume and Cancel change the schedule, and the row shows its new state", c do
    row = schedule!(c)
    {:ok, view, _html} = live(c.conn, c.url)
    tr = "#dk-scheduled-#{row.id}"

    click(view, "#{tr} button", "Pause")
    assert has_element?(view, ~s(#{tr}[data-status="paused"] td), "Paused")
    assert status(row) == "paused"
    refute has_element?(view, "#{tr} button", "Pause")

    click(view, "#{tr} button", "Resume")
    assert has_element?(view, ~s(#{tr}[data-status="scheduled"] td), "Scheduled")
    assert status(row) == "scheduled"

    click(view, "#{tr} button", "Cancel")
    assert has_element?(view, ~s(#{tr}[data-status="cancelled"] td), "Cancelled")
    assert status(row) == "cancelled"
    refute has_element?(view, "#{tr} button")
  end

  test "the list reads again when a publish runs", c do
    {:ok, _} = TenancyAuth.create_membership(c.ws.id, c.user.id, "member", "user")
    row = schedule!(c, %{doc_id: draft!(c, "Goes live")})
    {:ok, view, _html} = live(c.conn, c.url)
    assert has_element?(view, "#dk-scheduled-#{row.id}")

    assert {:ok, %{status: "published"}} = ScheduledPublishes.run(row.id)
    assert eventually(fn -> not has_element?(view, "#dk-scheduled-#{row.id}") end)
  end

  test "one page is 100 rows; Load more reads the next", c do
    for _ <- 1..101, do: schedule!(c)
    {:ok, view, _html} = live(c.conn, c.url)

    assert length(row_ids(view)) == 100
    view |> element("#dk-scheduled > button", "Load more") |> render_click()
    assert length(row_ids(view)) == 101
    refute has_element?(view, "#dk-scheduled > button", "Load more")
  end

  test "a seat that may not write sees no buttons, and a forged action does nothing", c do
    {:ok, role} =
      Repo.insert(Role.changeset(%Role{}, %{name: "dsch-viewer", workspace_id: c.ws.id}))

    for action <- ["read", "admin"] do
      perm = RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: action})
      {:ok, _} = Repo.insert(perm)
    end

    viewer = AccountsFixtures.register_user(email("dsch-v"))
    {:ok, _} = TenancyAuth.create_membership(c.ws.id, viewer.id, "dsch-viewer", "user")
    {:ok, token} = Accounts.create_user_session_token(viewer)
    conn = Plug.Test.init_test_session(build_conn(), %{"user_session" => token})

    row = schedule!(c, %{doc_id: draft!(c, "Read only")})
    {:ok, view, _html} = live(conn, c.url)

    assert has_element?(view, "#dk-scheduled-#{row.id}", "Read only")
    refute has_element?(view, "#dk-scheduled button")

    send(view.pid, {Scheduled, "pause", row.id})
    render(view)
    assert status(row) == "scheduled"
  end
end
