defmodule BarkparkWeb.Studio.DeskSchedulePublishTest do
  @moduledoc """
  "Schedule publish…" in the desk's document menu (`Desk.SchedulePublish`):
  it schedules the draft at a date and time in the workspace's zone, and the
  header shows the pending schedule with Cancel schedule.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.ScheduledPublishes
  alias Barkpark.Tenancy

  @dataset "production"
  @zone "Europe/Oslo"
  @menu ~s([data-pane-editing] [role="menu"][id$="-editor-actions"])
  @item ~s([data-desk-doc-action="schedule-publish"])
  @dialog ~s([data-desk-dialog="schedule-publish"])

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "dsched_#{n}"

    title = %{"name" => "title", "title" => "Title", "type" => "string"}
    schema = %{"name" => type, "title" => type, "visibility" => "public", "fields" => [title]}
    {:ok, _} = Content.upsert_schema(schema, @dataset)

    draft = "dsched-draft-#{n}"
    published = "dsched-pub-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => draft, "title" => "Draft"}, @dataset)
    {:ok, _} = Content.create_document(type, %{"doc_id" => published, "title" => "Pub"}, @dataset)
    {:ok, _} = Content.publish_document(published, type, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    {:ok, _} = Tenancy.set_workspace_time_zone(Tenancy.get_default_workspace(), @zone)
    ws_id = Tenancy.get_default_workspace().id
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    {:ok,
     conn: session(conn, ~w(read write admin), ws_id),
     viewer: session(build_conn(), ~w(read), ws_id),
     ws_id: ws_id,
     draft: draft,
     published: published,
     at: fn id -> "#{root}/#{type};#{id}" end}
  end

  defp session(conn, perms, ws_id) do
    raw = "desk-sched-" <> Ecto.UUID.generate()
    {:ok, _token} = Auth.create_token(raw, "desk-sched", @dataset, perms, ws_id)
    Plug.Test.init_test_session(conn, %{"api_token" => raw})
  end

  # The document open in the desk, its menu drawn with `action` (Publish or
  # Unpublish): the control that the menu is there before an item is refuted.
  defp open(conn, path, action \\ "publish") do
    {:ok, view, _html} = live(conn, path)
    render_async(view, 5_000)
    drawn = ~s(#{@menu} [data-desk-doc-action="#{action}"])
    assert eventually(fn -> has_element?(view, drawn) end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp rows(c, id),
    do: ScheduledPublishes.list(@dataset, %{"id" => id, "status" => "all"}, workspace_id: c.ws_id)

  defp in_days(days), do: Date.utc_today() |> Date.add(days) |> Date.to_iso8601()

  defp schedule(view, date, time) do
    view |> element("#{@menu} #{@item}") |> render_click()
    assert has_element?(view, @dialog)
    picked = %{"date" => date, "time" => time}
    view |> form("[data-desk-schedule-form]", picked) |> render_submit()
  end

  test "Schedule publish sits after Publish and schedules the draft at the zone's time", c do
    view = open(c.conn, c.at.(c.draft))
    menu = view |> element(@menu) |> render()
    names = Regex.scan(~r/data-desk-doc-action="([^"]+)"/, menu) |> Enum.map(&List.last/1)
    at = Enum.find_index(names, &(&1 == "publish"))
    assert Enum.at(names, at + 1) == "schedule-publish"

    view |> element("#{@menu} #{@item}") |> render_click()
    assert view |> element(@dialog) |> render() =~ "Times are in #{@zone}."

    date = in_days(2)
    picked = %{"date" => date, "time" => "10:00"}
    view |> form("[data-desk-schedule-form]", picked) |> render_submit()
    naive = NaiveDateTime.new!(Date.from_iso8601!(date), ~T[10:00:00])
    expected = DateTime.from_naive!(naive, @zone, Tz.TimeZoneDatabase)

    assert [%{status: "scheduled", publish_at: publish_at}] = rows(c, c.draft)
    assert DateTime.compare(publish_at, expected) == :eq
    refute has_element?(view, @dialog)
    assert view |> element("[data-desk-schedule]") |> render() =~ "Publishes #{date} 10:00"
    refute has_element?(view, "#{@menu} #{@item}")
  end

  test "Cancel schedule in the header cancels it and the header stops showing it", c do
    view = open(c.conn, c.at.(c.draft))
    schedule(view, in_days(3), "09:30")
    assert [%{status: "scheduled"}] = rows(c, c.draft)

    view |> element("[data-desk-schedule-cancel]") |> render_click()

    assert [%{status: "cancelled"}] = rows(c, c.draft)
    refute has_element?(view, "[data-desk-schedule]")
    assert has_element?(view, "#{@menu} #{@item}")
  end

  test "a time in the past is refused with a message and schedules nothing", c do
    view = open(c.conn, c.at.(c.draft))
    schedule(view, in_days(-1), "10:00")

    error = view |> element("[data-desk-schedule-error]") |> render()
    assert error =~ "Pick a time in the future."

    assert rows(c, c.draft) == []
    refute has_element?(view, "[data-desk-schedule]")
  end

  test "no Schedule publish for a viewer who cannot publish", c do
    view = open(c.viewer, c.at.(c.draft))
    refute has_element?(view, "#{@menu} #{@item}")

    render_hook(view, "desk-schedule-open", %{})
    refute has_element?(view, @dialog)
  end

  test "no Schedule publish on a document with no draft", c do
    view = open(c.conn, c.at.(c.published), "unpublish")
    refute has_element?(view, "#{@menu} #{@item}")
  end
end
