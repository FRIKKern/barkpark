defmodule BarkparkWeb.Studio.DeskSchedulePublishTest do
  @moduledoc """
  The desk schedules a draft's publish (`Desk.SchedulePublish`) from the
  document menu, shows it in the header and cancels it there.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.ScheduledPublish
  alias BarkparkWeb.Studio.Desk.SchedulePublish

  @dataset "production"
  @menu ~s([data-pane-editing] [role="menu"][popover][id$="-editor-actions"])
  @item ~s(#{@menu} [data-desk-doc-action="schedule-publish"])
  @dialog ~s([data-desk-dialog="schedule-publish"])
  @pending ~s([data-pane-editing] .pane-header [data-desk-schedule-pending])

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
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Here"}, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    {:ok, conn: conn, base: base, type: type, id: id, ws: Tenancy.get_default_workspace()}
  end

  defp open(c, permissions) do
    raw = "desk-sched-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-sched", @dataset, permissions, c.ws.id)
    conn = Plug.Test.init_test_session(c.conn, %{"api_token" => raw})
    {:ok, view, _html} = live(conn, "#{c.base}/#{c.type};#{c.id}")
    assert poll(view, fn -> has_element?(view, @menu) end), "the document menu never drew"
    view
  end

  defp poll(view, fun, tries \\ 50) do
    render_async(view, 5_000)

    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(100) && poll(view, fun, tries - 1)
    end
  end

  defp rows(c),
    do: Repo.all(from s in ScheduledPublish, where: s.doc_id == ^c.id and s.type == ^c.type)

  defp zone(c), do: Tenancy.workspace_time_zone(c.ws) || "Etc/UTC"

  defp day(offset), do: Date.utc_today() |> Date.add(offset) |> Date.to_iso8601()

  test "Schedule publish schedules the draft, the header shows it, Cancel schedule cancels it",
       c do
    view = open(c, ~w(read write))
    view |> element(@item) |> render_click()
    assert has_element?(view, @dialog)

    date = day(2)
    view |> form("#{@dialog} form", %{"date" => date, "time" => "10:30"}) |> render_submit()

    {:ok, expected} = SchedulePublish.to_utc(date, "10:30", zone(c))
    assert [%{status: "scheduled", publish_at: at}] = rows(c)
    assert DateTime.compare(at, expected) == :eq
    refute has_element?(view, @dialog)
    assert has_element?(view, @pending, "Publishes #{date} 10:30")

    view |> element("#{@pending} button", "Cancel schedule") |> render_click()

    assert [%{status: "cancelled"}] = rows(c)
    refute has_element?(view, @pending)
  end

  test "a time in the past is refused with a message, and nothing is scheduled", c do
    view = open(c, ~w(read write))
    view |> element(@item) |> render_click()

    view |> form("#{@dialog} form", %{"date" => day(-2), "time" => "09:00"}) |> render_submit()

    assert has_element?(view, ~s(#{@dialog} [role="alert"]), "Pick a time in the future.")
    assert rows(c) == []
    refute has_element?(view, @pending)
  end

  test "no item for a seat that cannot publish; the same draft has one for a writer", c do
    assert has_element?(open(c, ~w(read write)), @item)

    view = open(c, ~w(read))
    refute has_element?(view, @item)
  end

  test "no item for a document with no draft, where Unpublish is offered instead", c do
    {:ok, _} = Content.publish_document(c.id, c.type, @dataset)

    view = open(c, ~w(read write))

    assert poll(view, fn ->
             has_element?(view, ~s(#{@menu} [data-desk-doc-action="unpublish"]))
           end)

    refute has_element?(view, @item)
  end

  test "a date and a time are read in the given zone" do
    assert {:ok, winter} = SchedulePublish.to_utc("2027-01-15", "09:00", "Europe/Oslo")
    assert DateTime.compare(winter, ~U[2027-01-15 08:00:00Z]) == :eq
    assert {:ok, summer} = SchedulePublish.to_utc("2027-07-15", "09:00", "Europe/Oslo")
    assert DateTime.compare(summer, ~U[2027-07-15 07:00:00Z]) == :eq
    assert SchedulePublish.to_utc("2027-13-40", "09:00", "Etc/UTC") == :error
    assert SchedulePublish.to_utc("2027-01-15", "9 am", "Etc/UTC") == :error
  end
end
