defmodule BarkparkWeb.Studio.DeskSchedulePublishTest do
  @moduledoc """
  Scheduled publishing in the desk (`Desk.SchedulePublish`): "Schedule
  publish…" in the document menu sets a pending scheduled publish at a time
  in the workspace's zone, the title bar shows it, and Cancel schedule
  cancels it. A past time is refused in the dialog; a seat that cannot
  publish, or a document with no draft, gets no item.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.ScheduledPublishes
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Caps

  @dataset "production"
  @menu ~s([data-pane-editing] [role="menu"][popover][id$="-editor-actions"])
  @item ~s(#{@menu} [data-desk-doc-action="schedule-publish"])
  @dialog ~s([data-desk-dialog="schedule-publish"])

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

    draft = "sched-draft-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => draft, "title" => "Draft"}, @dataset)

    live_only = "sched-live-#{n}"

    {:ok, _} =
      Content.create_document(type, %{"doc_id" => live_only, "title" => "Live"}, @dataset)

    {:ok, _} = Content.publish_document(live_only, type, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    {:ok, _} = Tenancy.set_workspace_time_zone(ws.id, "Europe/Oslo")

    {:ok,
     conn: conn,
     ws: ws,
     type: type,
     draft: draft,
     live_only: live_only,
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"}
  end

  defp signed_in(c, perms) do
    raw = "desk-sched-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-sched", @dataset, perms, c.ws.id)
    Plug.Test.init_test_session(c.conn, %{"api_token" => raw})
  end

  defp open(c, id, perms \\ ~w(read write admin)) do
    {:ok, view, _html} = live(signed_in(c, perms), "#{c.base}/#{c.type};#{id}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, @menu) end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp schedules(c, id, status \\ "scheduled"),
    do:
      ScheduledPublishes.list(@dataset, %{"id" => id, "status" => status}, workspace_id: c.ws.id)

  defp open_dialog(view) do
    BarkparkWeb.EditorPost.press_on(view, element(view, @item))
    assert has_element?(view, @dialog)
  end

  test "Schedule publish sets a pending publish in the workspace's zone; Cancel schedule cancels it",
       c do
    view = open(c, c.draft)
    open_dialog(view)

    view |> element("#{@dialog} form") |> render_submit(%{"at" => "2030-06-01T12:00"})

    # Oslo is two hours ahead of UTC in June.
    assert [row] = schedules(c, c.draft)
    assert DateTime.compare(row.publish_at, ~U[2030-06-01 10:00:00Z]) == :eq
    refute has_element?(view, @dialog)
    assert has_element?(view, "[data-desk-schedule]", "Publishes 2030-06-01 12:00")
    # One pending schedule per document: the item is gone while it is.
    refute has_element?(view, @item)

    view |> element("[data-desk-schedule-cancel]") |> render_click()

    assert schedules(c, c.draft) == []
    assert [%{status: "cancelled"}] = schedules(c, c.draft, "all")
    refute has_element?(view, "[data-desk-schedule]")
    assert has_element?(view, @item)
  end

  test "a time in the past is refused with a message and schedules nothing", c do
    view = open(c, c.draft)
    open_dialog(view)

    view |> element("#{@dialog} form") |> render_submit(%{"at" => "2020-01-01T10:00"})

    assert has_element?(
             view,
             "#{@dialog} [data-desk-schedule-error]",
             "Pick a time in the future."
           )

    assert schedules(c, c.draft, "all") == []
    refute has_element?(view, "[data-desk-schedule]")
  end

  test "a document with no draft has no Schedule publish", c do
    view = open(c, c.live_only)

    assert has_element?(view, ~s(#{@menu} [data-desk-doc-action="unpublish"]))
    refute has_element?(view, @item)
  end

  test "a seat that cannot publish has no Schedule publish, and a press by hand schedules nothing",
       c do
    view = open(c, c.draft, ~w(read))

    refute has_element?(view, @item)

    render_click(view, "desk-schedule-open", %{})
    refute has_element?(view, @dialog)

    render_submit(view, "desk-schedule-publish", %{"at" => "2030-06-01T12:00"})
    assert schedules(c, c.draft, "all") == []
  end

  test "the gate asks what Publish asks for schedule and cancel; open and close write nothing" do
    assert Caps.classify("desk-schedule-publish") == :publish
    assert Caps.classify("desk-schedule-cancel") == :publish
    assert Caps.classify("desk-schedule-open") == :none
    assert Caps.classify("desk-schedule-close") == :none
  end
end
