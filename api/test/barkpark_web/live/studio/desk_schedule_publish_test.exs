defmodule BarkparkWeb.Studio.DeskSchedulePublishTest do
  @moduledoc """
  The desk's "Schedule publish…" (`Desk.SchedulePublish`): the document menu
  offers it where it offers Publish, its dialog schedules the draft through
  `ScheduledPublishes.schedule/5`, and the header shows the pending schedule
  with Cancel schedule, which cancels it. A past time is refused with a
  message; a seat that cannot publish and a document with no draft get no
  menu item.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.ScheduledPublish
  alias Barkpark.Repo
  alias Barkpark.Tenancy

  @dataset "production"
  @pane "[data-pane-editing]"
  @item ~s(#{@pane} [data-desk-doc-action="schedule-publish"])
  @dialog ~s(#{@pane} [role="dialog"][data-desk-dialog="schedule-publish"])
  @pending ~s(#{@pane} [data-desk-schedule-pending])

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "sp_post_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Schedule #{n}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    draft = "sp-draft-#{n}"
    live = "sp-live-#{n}"

    {:ok, _} = Content.create_document(type, %{"doc_id" => draft, "title" => "Draft"}, @dataset)
    {:ok, _} = Content.create_document(type, %{"doc_id" => live, "title" => "Live"}, @dataset)
    {:ok, _} = Content.publish_document(live, type, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    ws_id = Tenancy.get_default_workspace().id

    {:ok, conn: conn, base: base, type: type, draft: draft, live: live, ws_id: ws_id}
  end

  defp as(c, permissions) do
    raw = "desk-schedule-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-schedule", @dataset, permissions, c.ws_id)
    Plug.Test.init_test_session(c.conn, %{"api_token" => raw})
  end

  defp open(c, id, permissions \\ ~w(read write admin)) do
    {:ok, view, _html} = live(as(c, permissions), "#{c.base}/#{c.type};#{id}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#{@pane} #editor-form") end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp schedules(id),
    do: Repo.all(from(s in ScheduledPublish, where: s.doc_id == ^id, order_by: s.inserted_at))

  defp submit(view, date, time) do
    view |> element(@item) |> render_click()
    assert has_element?(view, ~s(#{@dialog} h2), "Schedule publish")

    view
    |> form(~s(#{@dialog} form), %{"date" => Date.to_iso8601(date), "time" => time})
    |> render_submit()
  end

  test "Schedule publish sets a pending publish, the header shows it, Cancel schedule drops it",
       c do
    view = open(c, c.draft)
    assert has_element?(view, @item, "Schedule publish…")
    refute has_element?(view, @pending)

    day = Date.add(Date.utc_today(), 2)
    submit(view, day, "12:00")

    assert [%{status: "scheduled"} = row] = schedules(c.draft)
    assert DateTime.compare(row.publish_at, DateTime.utc_now()) == :gt
    refute has_element?(view, @dialog)
    assert has_element?(view, @pending, "Publishes #{Date.to_iso8601(day)} 12:00")
    # One pending schedule at a time: the menu no longer offers another.
    refute has_element?(view, @item)

    view |> element(~s(#{@pending} button[data-desk-schedule-cancel])) |> render_click()

    assert [%{status: "cancelled"}] = schedules(c.draft)
    refute has_element?(view, @pending)
    assert has_element?(view, @item)
  end

  test "a time in the past is refused with a message and schedules nothing", c do
    view = open(c, c.draft)
    submit(view, Date.add(Date.utc_today(), -1), "12:00")

    assert has_element?(
             view,
             ~s(#{@dialog} [role="alert"]),
             "Choose a date and a time in the future."
           )

    assert schedules(c.draft) == []
    refute has_element?(view, @pending)
  end

  test "a document with no draft has no Schedule publish", c do
    view = open(c, c.live)
    refute has_element?(view, @item)
  end

  test "a seat that cannot publish has no Schedule publish, and its event schedules nothing",
       c do
    view = open(c, c.draft, ~w(read))
    refute has_element?(view, @item)

    render_hook(view, "desk-schedule-publish", %{
      "date" => Date.to_iso8601(Date.add(Date.utc_today(), 2)),
      "time" => "12:00"
    })

    assert schedules(c.draft) == []
  end
end
