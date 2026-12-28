defmodule BarkparkWeb.Studio.DeskSchedulePublishTest do
  @moduledoc """
  The desk's Schedule publish (`Desk.SchedulePublish`): the document menu
  offers it on a draft, its dialog makes a pending scheduled publish
  (`Content.ScheduledPublishes.schedule/5`, as the schedule API), the header
  says "Publishes <date> <time>" while it is pending, and Cancel schedule
  cancels it. A past time is refused with a message. A seat that cannot
  publish, and a document with no draft, get no menu item.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.{Accounts, Content, Repo, Tenancy, TenancyFixtures}
  alias Barkpark.Content.ScheduledPublish
  alias Barkpark.Tenancy.{Role, RolePermission}
  alias BarkparkWeb.Studio.Caps

  @dataset "production"
  @menu ~s([data-pane-editing] [role="menu"][popover][id$="-editor-actions"])
  @item ~s([data-desk-doc-action="schedule-publish"])
  @dialog ~s([data-desk-dialog="schedule-publish"])
  @pending "[data-desk-schedule-pending]"
  @needs_approval "The draft changed and must be approved again to be published."

  setup do
    ws_id = TenancyFixtures.default_workspace_id!()
    n = System.unique_integer([:positive])
    type = "sched_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Sched #{n}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    id = "sched-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Soon"}, @dataset)

    zone = Tenancy.workspace_time_zone(Tenancy.get_default_workspace()) || "Etc/UTC"
    %{ws_id: ws_id, type: type, id: id, zone: zone}
  end

  defp user_conn(conn, ws_id, role) do
    email = "desk-sched-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "correct-horse-battery"})
    {:ok, _} = Tenancy.Auth.create_membership(ws_id, user.id, role, "user")
    {:ok, raw} = Accounts.create_user_session_token(user)
    Plug.Test.init_test_session(conn, %{"user_session" => raw})
  end

  # The desk opens only for an admin seat (`DeskLive`), so the seat that may not
  # publish is a custom role that reads and administers but holds no write.
  defp reader_role(ws_id) do
    name = "sched-reader-#{System.unique_integer([:positive])}"
    {:ok, role} = Repo.insert(Role.changeset(%Role{}, %{name: name, workspace_id: ws_id}))

    for action <- ~w(read admin) do
      {:ok, _} =
        Repo.insert(
          RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: action})
        )
    end

    name
  end

  # Open when the editor holds the document; a read seat's form may be drawn
  # read-only, so it waits for the document's menu instead.
  defp open(conn, c, ready \\ "[data-pane-editing] #editor-form") do
    {:ok, view, _html} =
      live(conn, scoped_studio("/d/#{@dataset}/studio/_desk/#{c.type};#{c.id}"))

    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, ready) end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp items(view) do
    html = view |> element(@menu) |> render()
    for [_, label] <- Regex.scan(~r/role="menuitem"[^>]*>\s*([^<]+?)\s*</, html), do: label
  end

  defp rows(id), do: Repo.all(from s in ScheduledPublish, where: s.doc_id == ^id)

  # Two days ahead, to the minute, as the dialog's field holds it (the
  # workspace's zone), and the instant it names.
  defp ahead(zone) do
    at = DateTime.utc_now() |> DateTime.add(2 * 86_400) |> DateTime.truncate(:second)
    {:ok, local} = DateTime.shift_zone(at, zone, Tz.TimeZoneDatabase)
    {Calendar.strftime(local, "%Y-%m-%dT%H:%M"), %{at | second: 0}, local}
  end

  defp schedule(view, value) do
    view |> element("#{@menu} #{@item}") |> render_click()
    assert has_element?(view, "#{@dialog}[role=dialog]")
    view |> element("#{@dialog} form") |> render_submit(%{"at" => value})
  end

  # Scheduled and approved, two days ahead: the one pending row.
  defp plan(view, c) do
    {value, _at, _local} = ahead(c.zone)
    schedule(view, value)
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)
    assert [%{status: "scheduled"} = row] = rows(c.id)
    row
  end

  # The title typed in the form: its autosave writes the draft.
  defp type_title(view, title) do
    view
    |> element("[data-pane-editing] #editor-form")
    |> render_change(%{"_target" => ["doc", "title"], "doc" => %{"title" => title}})
  end

  test "the events pass the Studio's gate as Publish does; cancelling is a write" do
    assert Caps.classify("desk-schedule-open") == :publish
    assert Caps.classify("desk-schedule-publish") == :publish
    assert Caps.classify("desk-schedule-cancel") == :write
    assert Caps.classify("desk-schedule-close") == :none
  end

  test "Schedule publish on a draft makes a pending schedule, and the header shows it",
       %{conn: conn} = c do
    view = open(user_conn(conn, c.ws_id, "admin"), c)
    assert "Schedule publish…" in items(view), inspect(items(view))
    refute has_element?(view, @pending)

    {value, at, local} = ahead(c.zone)
    schedule(view, value)
    assert rows(c.id) == []
    assert has_element?(view, "#approve-publication", "Approve and schedule")
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    assert [row] = rows(c.id)
    assert row.status == "scheduled"
    assert row.principal_type == "user"
    assert abs(DateTime.diff(row.publish_at, at)) < 60
    # Not published: it waits for its time.
    assert {:error, _} = Content.get_document(c.id, c.type, @dataset)

    refute has_element?(view, @dialog)

    line =
      "Publishes #{Calendar.strftime(local, "%Y-%m-%d")} #{Calendar.strftime(local, "%H:%M")}"

    assert has_element?(view, @pending, line)
    # One pending schedule per document: the menu stops offering another.
    refute "Schedule publish…" in items(view)
  end

  test "Cancel schedule cancels it, and the header stops showing it", %{conn: conn} = c do
    view = open(user_conn(conn, c.ws_id, "admin"), c)
    {value, _at, _local} = ahead(c.zone)
    schedule(view, value)
    assert rows(c.id) == []
    assert has_element?(view, "#approve-publication", "Approve and schedule")
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)
    assert [%{status: "scheduled"}] = rows(c.id)

    view |> element("#{@pending} [data-desk-schedule-cancel]") |> render_click()

    assert [%{status: "cancelled"}] = rows(c.id)
    refute has_element?(view, @pending)
    assert "Schedule publish…" in items(view)
  end

  # The job publishes only the revision that was approved, so a saved change
  # ends the promise: the line may not go on saying when it publishes.
  test "a title saved after the approval replaces the promise at once", %{conn: conn} = c do
    view = open(user_conn(conn, c.ws_id, "admin"), c)
    plan(view, c)
    assert has_element?(view, @pending, "Publishes")

    type_title(view, "Sooner")

    assert {:ok, %{title: "Sooner"}} =
             Content.get_document("drafts." <> c.id, c.type, @dataset)

    refute has_element?(view, @pending, "Publishes")
    assert has_element?(view, @pending, @needs_approval)
  end

  test "a past time is refused with a message, and nothing is scheduled", %{conn: conn} = c do
    view = open(user_conn(conn, c.ws_id, "admin"), c)
    schedule(view, "2020-01-01T10:00")

    assert has_element?(
             view,
             "#{@dialog} [data-desk-schedule-error][role=alert]",
             "Pick a time in the future."
           )

    assert rows(c.id) == []
    refute has_element?(view, @pending)
  end

  test "a seat that cannot publish has no menu item, and a forged schedule is refused",
       %{conn: conn} = c do
    view = open(user_conn(conn, c.ws_id, reader_role(c.ws_id)), c, @menu)

    # Control: the menu is there, with its other items.
    assert "History" in items(view), inspect(items(view))
    refute has_element?(view, @item)

    {value, _at, _local} = ahead(c.zone)
    render_hook(view, "desk-schedule-open", %{})
    render_hook(view, "desk-schedule-publish", %{"at" => value})

    refute has_element?(view, @dialog)
    assert rows(c.id) == []
  end

  test "a document with no draft has no menu item", %{conn: conn} = c do
    {:ok, _} = Content.publish_document(c.id, c.type, @dataset)
    view = open(user_conn(conn, c.ws_id, "admin"), c)

    # Control: its menu offers Unpublish instead of Publish.
    assert "Unpublish" in items(view), inspect(items(view))
    refute has_element?(view, @item)
  end
end
