defmodule BarkparkWeb.Studio.DeskSchedulePublishTest do
  @moduledoc """
  The desk's "Schedule publish…" (`Desk.SchedulePublish`): the header's
  document menu offers it after Publish, for a document with a draft and a
  seat that may publish. Its dialog creates a pending scheduled publish at
  the chosen time, which the header then shows with Cancel schedule. A time
  in the past is refused with a message. No item for a read-only seat or a
  document with no draft.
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
  @publish_item ~s(#{@pane} [data-desk-doc-action="publish"])
  @dialog ~s(#{@pane} [role="dialog"][data-desk-dialog="schedule-publish"])
  @line ~s(#{@pane} [data-desk-schedule])

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "sp_post_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Schedule publish #{n}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    draft = "sp-draft-#{n}"
    published = "sp-published-#{n}"

    for id <- [draft, published] do
      {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Here"}, @dataset)
    end

    {:ok, _} = Content.publish_document(published, type, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    ws_id = Tenancy.get_default_workspace().id

    {:ok,
     conn: session(conn, ws_id, ~w(read write admin)),
     ws_id: ws_id,
     base: base,
     type: type,
     draft: draft,
     published: published}
  end

  defp session(conn, ws_id, perms) do
    raw = "desk-schedule-publish-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-schedule-publish", @dataset, perms, ws_id)
    Plug.Test.init_test_session(conn, %{"api_token" => raw})
  end

  defp open(conn, c, id) do
    {:ok, view, _html} = live(conn, c.base <> "/" <> c.type <> ";" <> id)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#{@pane} #editor-form") end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp schedules(id),
    do: Repo.all(from s in ScheduledPublish, where: s.doc_id == ^id, order_by: s.inserted_at)

  defp open_dialog(view) do
    view |> element(@item, "Schedule publish…") |> render_click()
    assert has_element?(view, ~s(#{@dialog} h2), "Schedule publish")
  end

  test "Schedule publish creates a pending schedule at the chosen time, shown in the header", c do
    view = open(c.conn, c, c.draft)
    refute has_element?(view, @line)
    open_dialog(view)

    date = Date.utc_today() |> Date.add(3) |> Date.to_iso8601()
    view |> form("#{@dialog} form", %{"date" => date, "time" => "12:30"}) |> render_submit()

    assert [row] = schedules(c.draft)
    assert row.status == "scheduled"
    assert row.type == c.type
    assert DateTime.compare(row.publish_at, DateTime.utc_now()) == :gt

    refute has_element?(view, @dialog)
    assert has_element?(view, @line, "Publishes #{date} 12:30")
    # One pending schedule at a time: the header holds it, the menu no longer offers another.
    refute has_element?(view, @item)
  end

  test "Cancel schedule cancels it and the header stops showing it", c do
    view = open(c.conn, c, c.draft)
    open_dialog(view)
    date = Date.utc_today() |> Date.add(2) |> Date.to_iso8601()
    view |> form("#{@dialog} form", %{"date" => date, "time" => "08:00"}) |> render_submit()
    assert [row] = schedules(c.draft)

    view
    |> element(~s(#{@line} button[data-desk-schedule-cancel]), "Cancel schedule")
    |> render_click()

    assert Repo.get!(ScheduledPublish, row.id).status == "cancelled"
    refute has_element?(view, @line)
    assert has_element?(view, @item)
  end

  test "a time in the past is refused with a message and schedules nothing", c do
    view = open(c.conn, c, c.draft)
    open_dialog(view)

    date = Date.utc_today() |> Date.add(-1) |> Date.to_iso8601()
    view |> form("#{@dialog} form", %{"date" => date, "time" => "09:00"}) |> render_submit()

    assert has_element?(view, ~s(#{@dialog} [role="alert"]), "Pick a time in the future.")
    assert schedules(c.draft) == []
    refute has_element?(view, @line)
  end

  test "no item for a document with no draft", c do
    view = open(c.conn, c, c.published)
    assert has_element?(view, ~s(#{@pane} [data-desk-doc-action="unpublish"]))
    refute has_element?(view, @publish_item)
    refute has_element?(view, @item)
  end

  test "no item for a seat that cannot publish, and a crafted confirm is refused", c do
    conn = session(Phoenix.ConnTest.build_conn(), c.ws_id, ~w(read))
    view = open(conn, c, c.draft)

    assert has_element?(view, @publish_item)
    refute has_element?(view, @item)

    date = Date.utc_today() |> Date.add(3) |> Date.to_iso8601()
    mark = BarkparkWeb.EditorPost.mark(view)

    render_hook(
      view,
      "desk-schedule-publish",
      Map.merge(mark, %{"date" => date, "time" => "10:00"})
    )

    assert schedules(c.draft) == []
  end
end
