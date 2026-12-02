defmodule BarkparkWeb.Studio.DeskSchedulePublishTest do
  @moduledoc """
  The desk's Schedule publish… (`Desk.SchedulePublish`): the document menu
  sets a scheduled publish of the open draft at a date and time in the
  workspace's time zone, the header shows it while it is pending, and its
  Cancel schedule cancels it. A past time is refused with a message. A
  document with no draft, or a seat that cannot publish, gets no menu item.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.ScheduledPublish
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Caps
  alias BarkparkWeb.Studio.Desk.SchedulePublish

  @dataset "production"
  @menu ~s([data-pane-editing] [role="menu"][popover][id$="-editor-actions"])
  @item ~s(#{@menu} [data-desk-doc-action="schedule-publish"])
  @dialog ~s([data-pane-editing] [data-desk-dialog="schedule-publish"])
  @pending ~s([data-pane-editing] [data-desk-schedule])

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "sched_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Sched #{type}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    id = "sched-#{n}"
    draft = %{"doc_id" => "drafts." <> id, "title" => "Soon"}
    {:ok, _} = Content.create_document(type, draft, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-sched-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-sched", @dataset, ~w(read write admin), ws_id)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     type: type,
     id: id,
     ws: ws,
     proj: proj}
  end

  defp open(c, id) do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type};#{id}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp rows(c) do
    Repo.all(from s in ScheduledPublish, where: s.doc_id == ^c.id and s.type == ^c.type)
  end

  # Two days ahead at 10:00 in the workspace's zone, and that instant in UTC.
  defp ahead do
    zone = Tenancy.workspace_time_zone(Tenancy.get_default_workspace()) || "Etc/UTC"
    date = Date.utc_today() |> Date.add(2)

    at =
      date
      |> DateTime.new!(~T[10:00:00], zone, Tz.TimeZoneDatabase)
      |> DateTime.shift_zone!("Etc/UTC", Tz.TimeZoneDatabase)

    {Date.to_iso8601(date), at}
  end

  defp schedule(view, date, time) do
    view |> element(@item) |> render_click()
    assert has_element?(view, @dialog)

    view
    |> form(~s(#{@dialog} form), %{"date" => date, "time" => time})
    |> render_submit()
  end

  test "Schedule publish on a draft sets a pending publish at its time, shown in the header", c do
    view = open(c, c.id)
    refute has_element?(view, @pending)
    {date, at} = ahead()

    schedule(view, date, "10:00")

    assert [row] = rows(c)
    assert row.status == "scheduled"
    assert DateTime.compare(row.publish_at, at) == :eq
    refute has_element?(view, @dialog)
    assert view |> element(@pending) |> render() =~ "Publishes #{date} 10:00"
    # One pending schedule per document: the menu stops offering another.
    refute has_element?(view, @item)
  end

  test "Cancel schedule in the header cancels it, and the header stops showing it", c do
    view = open(c, c.id)
    {date, _at} = ahead()
    schedule(view, date, "10:00")
    assert has_element?(view, @pending)

    view |> element(~s(#{@pending} [data-desk-schedule-cancel])) |> render_click()

    assert [%{status: "cancelled"}] = rows(c)
    refute has_element?(view, @pending)
    assert has_element?(view, @item)
  end

  test "a time in the past is refused with a message, and nothing is scheduled", c do
    view = open(c, c.id)
    yesterday = Date.utc_today() |> Date.add(-1) |> Date.to_iso8601()

    schedule(view, yesterday, "10:00")

    assert view |> element(~s(#{@dialog} [data-desk-schedule-error])) |> render() =~
             "Pick a time in the future."

    assert rows(c) == []
    refute has_element?(view, @pending)
  end

  test "a document with no draft has no Schedule publish", c do
    id = c.id <> "-pub"
    {:ok, _} = Content.create_document(c.type, %{"doc_id" => id, "title" => "Out"}, @dataset)
    {:ok, _} = Content.publish_document(id, c.type, @dataset)
    view = open(c, id)

    assert has_element?(view, @menu)
    refute has_element?(view, @item)
  end

  # The desk opens for admins only today, so a seat that may read but not
  # write is built by hand: the menu reads the rule `follow/1` keeps.
  test "a seat that cannot publish gets no Schedule publish; its events are publish-side", c do
    raw = "desk-sched-read-" <> Ecto.UUID.generate()
    {:ok, token} = Auth.create_token(raw, "desk-sched-read", @dataset, ~w(read), c.ws.id)
    {:ok, draft} = Content.get_document("drafts." <> c.id, c.type, @dataset)

    assigns = %{
      __changed__: %{},
      api_token: token,
      caps: %{read: true, write: false, admin: false},
      current_workspace: Tenancy.get_default_workspace(),
      current_project: c.proj,
      dataset: @dataset,
      editor_type: c.type,
      editor_doc: draft,
      editor_is_draft: true
    }

    socket = SchedulePublish.follow(%Phoenix.LiveView.Socket{assigns: assigns})
    assert %{can?: false} = socket.assigns.desk_schedule

    publish = [%{label: "Publish", name: "publish", event: "publish"}]
    assert SchedulePublish.with_item(publish, socket.assigns) == publish

    # The same seat with write gets it, right after Publish.
    caps = %{assigns.caps | write: true}
    writer = SchedulePublish.follow(%Phoenix.LiveView.Socket{assigns: %{assigns | caps: caps}})
    items = SchedulePublish.with_item(publish, writer.assigns)
    assert Enum.map(items, & &1.name) == ["publish", "schedule-publish"]

    for event <- ~w(schedule-publish schedule-publish-confirm schedule-publish-cancel),
        do: assert(Caps.classify(event) == :publish, event)
  end

  test "the dialog's date and time are read in the workspace's zone" do
    at = fn date ->
      SchedulePublish.publish_at(%{"date" => date, "time" => "10:00"}, "Europe/Oslo")
    end

    assert {:ok, winter} = at.("2027-01-15")
    assert DateTime.compare(winter, ~U[2027-01-15 09:00:00Z]) == :eq
    assert {:ok, summer} = at.("2027-07-15")
    assert DateTime.compare(summer, ~U[2027-07-15 08:00:00Z]) == :eq
    assert {:error, :bad_time} = at.("")
  end
end
