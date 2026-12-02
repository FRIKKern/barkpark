defmodule BarkparkWeb.Studio.DeskScheduledTest do
  @moduledoc """
  The desk's Scheduled view (`Desk.Scheduled`): the dataset's pending and
  paused scheduled publishes, soonest first, with Pause, Resume and Cancel
  for an editor who may change them.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.ScheduledPublish
  alias BarkparkWeb.Studio.Desk.Scheduled

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    workspace = Tenancy.get_default_workspace()
    {:ok, workspace} = Tenancy.set_workspace_time_zone(workspace, "Europe/Oslo")
    raw = "dsch-token-" <> Ecto.UUID.generate()
    {:ok, token} = Auth.create_token(raw, "dsch", @dataset, ~w(read write admin), workspace.id)
    type = "dsch_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Scheduled #{n}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    # Only this test's schedules.
    Repo.delete_all(ScheduledPublish)

    studio = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     path: studio <> "/_desk/_tools/scheduled",
     base: studio <> "/_desk",
     ws: workspace,
     proj: proj,
     token: token,
     type: type,
     n: n}
  end

  defp schedule!(c, name, at, opts \\ []) do
    id = "#{name}-#{c.n}"
    dataset = Keyword.get(opts, :dataset, @dataset)

    # The type is this dataset's; another dataset's row needs no document.
    if dataset == @dataset do
      {:ok, _} =
        Content.create_document(c.type, %{"doc_id" => id, "title" => "Doc #{name}"}, dataset,
          workspace_id: c.ws.id,
          project_id: c.proj.id
        )
    end

    {:ok, row} =
      %{
        workspace_id: c.ws.id,
        project_id: c.proj.id,
        dataset: dataset,
        type: c.type,
        doc_id: id,
        publish_at: at,
        principal_type: "api_token",
        principal_id: c.token.id
      }
      |> ScheduledPublish.create_changeset()
      |> Repo.insert()

    case Keyword.get(opts, :status) do
      nil -> row
      "paused" -> Repo.update!(ScheduledPublish.pause_changeset(row))
      status -> Repo.update!(ScheduledPublish.finish_changeset(row, status, nil))
    end
  end

  defp titles(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("#dk-scheduled li .dk-sched-title")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
  end

  defp status!(row), do: Repo.get!(ScheduledPublish, row.id).status

  test "lists pending and paused publishes soonest first, never another dataset's", c do
    later = schedule!(c, "later", ~U[2030-01-15 12:00:00.000000Z])
    _paused = schedule!(c, "paused", ~U[2030-01-10 08:30:00.000000Z], status: "paused")
    _first = schedule!(c, "first", ~U[2030-01-05 09:00:00.000000Z])
    _done = schedule!(c, "done", ~U[2030-01-01 09:00:00.000000Z], status: "cancelled")
    _other = schedule!(c, "other", ~U[2030-01-02 09:00:00.000000Z], dataset: "dsch-other")

    {:ok, view, html} = live(c.conn, c.path)

    assert titles(html) == ["Doc first", "Doc paused", "Doc later"]

    row = "#dk-sched-#{later.id}"
    # The workspace's zone: 12:00 UTC is 13:00 in Oslo in January.
    time = row <> ~s( time[datetime="2030-01-15T12:00:00.000000Z"])
    assert has_element?(view, time, "2030-01-15 13:00 CET")
    assert has_element?(view, row <> " .dk-sched-type", c.type)
    assert has_element?(view, row <> " .dk-sched-by", "dsch")
    link = row <> ~s( a.dk-sched-doc[href^="#{c.base}/"][href*="later-#{c.n}"])
    assert has_element?(view, link)
  end

  test "an empty dataset says nothing is scheduled", c do
    {:ok, view, _html} = live(c.conn, c.path)

    assert has_element?(view, "#dk-scheduled .dk-scheduled-empty", "Nothing is scheduled")
    refute has_element?(view, "#dk-scheduled li")
  end

  test "Pause, then Resume, change the schedule and the row shows it", c do
    row = schedule!(c, "pause", ~U[2030-02-01 10:00:00.000000Z])
    {:ok, view, _html} = live(c.conn, c.path)
    li = "#dk-sched-#{row.id}"

    view |> element(li <> " button", "Pause") |> render_click()
    assert status!(row) == "paused"
    assert has_element?(view, li <> ~s([data-status="paused"]))
    assert has_element?(view, li <> " button", "Resume")
    refute has_element?(view, li <> " button", "Pause")

    view |> element(li <> " button", "Resume") |> render_click()
    assert status!(row) == "scheduled"
    assert has_element?(view, li <> ~s([data-status="scheduled"]))
    assert has_element?(view, li <> " button", "Pause")
  end

  test "Cancel ends the schedule and the row keeps no buttons", c do
    row = schedule!(c, "cancel", ~U[2030-03-01 10:00:00.000000Z])
    {:ok, view, _html} = live(c.conn, c.path)
    li = "#dk-sched-#{row.id}"

    # Read from the click's own render: the list reads again a moment later,
    # and then a cancelled schedule is no longer listed.
    html = view |> element(li <> " button", "Cancel") |> render_click()
    assert status!(row) == "cancelled"
    doc = LazyHTML.from_fragment(html)
    assert Enum.count(LazyHTML.query(doc, li <> ~s([data-status="cancelled"]))) == 1
    assert Enum.count(LazyHTML.query(doc, li <> " button")) == 0
  end

  test "an action names only a schedule the view listed", c do
    other = schedule!(c, "elsewhere", ~U[2030-04-01 10:00:00.000000Z], dataset: "dsch-other")
    {:ok, view, _html} = live(c.conn, c.path)

    render_click(view, "desk-sched-cancel", %{"id" => other.id})
    assert status!(other) == "scheduled"
  end

  test "a viewer who may not change a schedule sees no buttons" do
    row = %{
      id: Ecto.UUID.generate(),
      doc_id: "d1",
      type: "post",
      title: "A post",
      status: "scheduled",
      at: ~U[2030-01-01 09:00:00Z],
      zone: "Etc/UTC",
      by: "Someone",
      href: "/studio/_desk/post;d1"
    }

    html = render_component(&Scheduled.list/1, sched: %{rows: [row], next: nil})
    assert html =~ "A post"
    refute html =~ "<button"
  end

  test "the desk's More and drawer carry Scheduled", c do
    {:ok, _view, html} = live(c.conn, c.base)
    doc = LazyHTML.from_document(html)

    for selector <- [~s(#dk-nav-more[popover] > a), ~s(#dk-drawer nav a.drawer-item)] do
      hrefs = doc |> LazyHTML.query(selector) |> LazyHTML.attribute("href")
      assert c.path in hrefs, selector
    end
  end
end
