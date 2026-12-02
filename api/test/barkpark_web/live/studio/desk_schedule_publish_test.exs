defmodule BarkparkWeb.Studio.DeskSchedulePublishTest do
  @moduledoc """
  The desk's "Schedule publish…" and Cancel schedule (`Desk.Schedule`): the
  rows they write are `Content.ScheduledPublishes`' (the workspace is UTC here).
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.ScheduledPublish
  alias BarkparkWeb.Studio.Caps

  @dataset "production"
  @menu ~s([data-pane-editing] [role="menu"][id$="-editor-actions"])
  @item ~s([data-desk-doc-action="schedule-publish"])
  @dialog ~s([data-desk-dialog="schedule"])
  @pending "[data-desk-schedule]"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "dsched_#{n}"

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

    draft = "dsched-draft-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => draft, "title" => "Draft"}, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    ws_id = Tenancy.get_default_workspace().id
    raw = "desk-dsched-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-dsched", @dataset, ~w(read write admin), ws_id)
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    {:ok,
     editor: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     conn: conn,
     ws_id: ws_id,
     type: type,
     draft: draft,
     at: fn id -> "#{root}/#{type};#{id}" end}
  end

  defp open(conn, path) do
    {:ok, view, _html} = live(conn, path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, @menu) end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp rows(id),
    do: Repo.all(from s in ScheduledPublish, where: s.doc_id == ^id, order_by: s.inserted_at)

  # A `datetime-local` value, `seconds` from now, in UTC (the workspace has no zone).
  defp local(seconds) do
    DateTime.utc_now()
    |> DateTime.add(seconds, :second)
    |> Map.merge(%{second: 0, microsecond: {0, 0}})
  end

  defp field(at), do: Calendar.strftime(at, "%Y-%m-%dT%H:%M")

  defp schedule(view, at) do
    view |> element("#{@menu} #{@item}") |> render_click()
    assert has_element?(view, @dialog)
    view |> form("#{@dialog} form", %{"at" => at}) |> render_submit()
  end

  defp names(view) do
    menu = view |> element(@menu) |> render()
    Regex.scan(~r/data-desk-doc-action="([^"]+)"/, menu) |> Enum.map(&List.last/1)
  end

  test "Schedule publish on a draft makes a pending schedule at the chosen time, shown in the header",
       c do
    view = open(c.editor, c.at.(c.draft))
    names = names(view)
    at = Enum.find_index(names, &(&1 == "publish"))
    assert Enum.at(names, at + 1) == "schedule-publish"
    refute has_element?(view, @pending)

    when_at = local(2 * 86_400)
    schedule(view, field(when_at))

    assert [row] = rows(c.draft)
    assert row.status == "scheduled"
    assert row.type == c.type
    assert DateTime.compare(row.publish_at, when_at) == :eq
    assert row.workspace_id == c.ws_id

    refute has_element?(view, @dialog)

    assert has_element?(
             view,
             @pending,
             "Publishes #{Calendar.strftime(when_at, "%Y-%m-%d %H:%M")}"
           )

    # One pending schedule per document: the item goes while it is pending.
    refute "schedule-publish" in names(view)

    # A fresh page reads it back.
    again = open(c.editor, c.at.(c.draft))
    assert has_element?(again, @pending, Calendar.strftime(when_at, "%Y-%m-%d %H:%M"))
  end

  test "Cancel schedule cancels it and the header stops showing it", c do
    view = open(c.editor, c.at.(c.draft))
    schedule(view, field(local(86_400)))
    assert [%{status: "scheduled"}] = rows(c.draft)

    view |> element("#{@pending} button", "Cancel schedule") |> render_click()

    assert [%{status: "cancelled"}] = rows(c.draft)
    refute has_element?(view, @pending)
    assert "schedule-publish" in names(view)
  end

  test "a time in the past is refused with a message, and nothing is scheduled", c do
    view = open(c.editor, c.at.(c.draft))
    schedule(view, field(local(-3600)))

    assert has_element?(
             view,
             "#{@dialog} [data-desk-schedule-error]",
             "Pick a time in the future."
           )

    assert rows(c.draft) == []
    refute has_element?(view, @pending)
  end

  test "a document with no draft has no Schedule publish", c do
    id = "dsched-pub-#{System.unique_integer([:positive])}"
    {:ok, _} = Content.create_document(c.type, %{"doc_id" => id, "title" => "Pub"}, @dataset)
    {:ok, _} = Content.publish_document(id, c.type, @dataset)

    view = open(c.editor, c.at.(id))
    refute "publish" in names(view)
    refute has_element?(view, @item)
  end

  test "a viewer who cannot publish has no Schedule publish, and cannot open it", c do
    raw = "desk-dsched-ro-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-dsched-ro", @dataset, ~w(read), c.ws_id)
    viewer = Plug.Test.init_test_session(c.conn, %{"api_token" => raw})

    view = open(viewer, c.at.(c.draft))
    refute has_element?(view, @item)

    render_hook(view, "desk-schedule-open", %{})
    refute has_element?(view, @dialog)
    assert rows(c.draft) == []
  end

  test "opening and saving are publish-side in the capability gate, Cancel schedule a write" do
    assert Caps.classify("desk-schedule-open") == :publish
    assert Caps.classify("desk-schedule-save") == :publish
    assert Caps.classify("desk-schedule-cancel") == :write
    assert Caps.classify("desk-schedule-close") == :none
  end
end
