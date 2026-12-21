defmodule BarkparkWeb.Studio.SheetGrid.ChartsLiveTest do
  @moduledoc """
  Charts in the Studio sheet grid, end to end on one live sheet: insert a
  chart from the selected cells, see it redraw when a cell in its range
  changes (this editor's edit, a formula, and another writer's op), see it on
  the public reader after a publish, and see the reader refuse to change it.
  Delete one chart and press ↶: it comes back in the same slot with the same
  settings. A read-only Studio member sees neither chart Delete nor ↶.

  `async: false` — sheet sessions are globally registered processes.
  """
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: the Sheets session runtime (Sheets.register_late_workers/1).
  @moduletag :requires_plugins

  import Phoenix.LiveViewTest
  import Barkpark.AccessFixtures

  alias Barkpark.{Accounts, Content}
  alias Barkpark.Plugins.Sheets.Session

  @dataset "production"

  setup do
    stop_all_sessions()

    on_exit(fn ->
      stop_all_sessions()
      Application.delete_env(:barkpark, Barkpark.Plugins.Sheets.Session)
    end)

    base = Application.get_env(:barkpark, Barkpark.Plugins.Sheets.Session, [])

    Application.put_env(
      :barkpark,
      Barkpark.Plugins.Sheets.Session,
      Keyword.merge(base, debounce_ms: 60_000, idle_stop_ms: 60_000)
    )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "sheet",
          "title" => "Sheets",
          "icon" => "grid",
          "visibility" => "private",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    Barkpark.TenancyFixtures.ensure_default_scope!()
    :ok
  end

  test "insert a chart from the selection; it redraws on edits; the reader shows it read-only",
       %{conn: conn} do
    slug = "charts-live-#{System.unique_integer([:positive, :monotonic])}"

    cells =
      for {ref, v} <- [
            {"A1", "Month"},
            {"B1", "Sales"},
            {"C1", "Cost"},
            {"A2", "Jan"},
            {"B2", 10},
            {"C2", 4},
            {"A3", "Feb"},
            {"B3", 20},
            {"C3", 5}
          ],
          into: %{},
          do: {ref, %{"v" => v}}

    {:ok, _} =
      Content.create_document(
        "sheet",
        %{"doc_id" => slug, "content" => %{"tabs" => [%{"name" => "Data", "cells" => cells}]}},
        @dataset
      )

    {:ok, view, html} = live(conn, scoped_studio("/d/#{@dataset}/studio/sheet/#{slug}"))
    grid = with_target(view, "#sheet-grid-#{slug}")
    refute html =~ ~s(data-test-id="sheet-chart")

    # Select A1:C3, open the form (range prefilled), insert a line chart.
    render_hook(grid, "cell-click", %{"ref" => "A1", "shift" => false})
    render_hook(grid, "cell-click", %{"ref" => "C3", "shift" => true})
    view |> element(~s([data-test-id="sheet-chart-btn"])) |> render_click()

    assert view |> element(~s([data-test-id="sheet-chart-range"])) |> render() =~
             ~s(value="A1:C3")

    view
    |> element(~s([data-test-id="sheet-chart-form"]))
    |> render_submit(%{
      "chart_id" => "",
      "range" => "A1:C3",
      "type" => "line",
      "title" => "Sales and cost",
      "headers" => "on",
      "labels" => "on"
    })

    first = chart_html(view)
    assert first =~ "Sales and cost"
    assert first =~ "<polyline"
    # The legend names both series; the labels column is not a series.
    assert first =~ ~r/bp-chart__key.*Sales/s
    assert first =~ ~r/bp-chart__key.*Cost/s
    refute first =~ ~r/bp-chart__key[^<]*<i[^>]*><\/i>Month/
    assert first =~ ~s(aria-label="Sales and cost. Line chart of Sales, Cost, 2 points.")
    assert table_values(first) == ["Jan", "10", "4", "Feb", "20", "5"]

    # This editor's own edit, as a formula: the chart draws the computed value.
    render_hook(grid, "cell-click", %{"ref" => "B3", "shift" => false})
    render_hook(grid, "edit-commit", %{"value" => "=B2+89", "move" => "down"})
    own = chart_html(view)
    assert table_values(own) == ["Jan", "10", "4", "Feb", "99", "5"]
    assert polylines(own) != polylines(first)

    # Another writer's op arrives over the session's delta broadcast.
    {:ok, %{errors: []}} =
      Session.apply_ops(slug, @dataset, [
        %{"op" => "set_cell", "tab" => 0, "ref" => "C2", "raw" => 77, "user" => "someone-else"}
      ])

    assert table_values(chart_html(view)) == ["Jan", "10", "77", "Feb", "99", "5"]

    # Edit the chart: switch it to bars.
    view |> element(~s([data-test-id="sheet-chart-edit"])) |> render_click()

    view
    |> element(~s([data-test-id="sheet-chart-form"]))
    |> render_submit(%{
      "chart_id" => "ch-1",
      "range" => "A1:C3",
      "type" => "bar",
      "title" => "Sales and cost",
      "headers" => "on",
      "labels" => "on"
    })

    bars = chart_html(view)
    assert bars =~ "<rect"
    refute bars =~ "<polyline"
    # The y-axis is pinned to round ticks (0..120 for a top value of 99);
    # the last end-anchored label is the final x label.
    assert Regex.scan(~r/bp-chart__tick"[^>]*text-anchor="end">([^<]*)</, bars)
           |> Enum.map(&List.last/1) == ["120", "80", "40", "0", "Feb"]

    # A range of text only says so instead of drawing an empty chart.
    view |> element(~s([data-test-id="sheet-chart-btn"])) |> render_click()

    view
    |> element(~s([data-test-id="sheet-chart-form"]))
    |> render_submit(%{"chart_id" => "", "range" => "A1:A3", "type" => "line", "title" => ""})

    BarkparkWeb.LiveSettle.settle!(view, label: "text-only chart")

    assert view |> element(~s([data-test-id="sheet-chart-empty"])) |> render() =~
             "No numbers in A1:A3"

    # The public reader shows the charts after a publish, with nothing to press.
    :ok = Session.flush(slug, @dataset)
    {:ok, _} = Content.publish_document(slug, "sheet", @dataset)
    {:ok, reader, reader_html} = live(conn, "/sheets/#{slug}")
    assert reader_html =~ "Sales and cost"
    assert reader_html =~ "<rect"
    refute reader_html =~ "sheet-chart-edit"
    refute reader_html =~ "sheet-chart-btn"
    refute reader_html =~ "sheet-chart-delete"
    refute reader_html =~ "sheet-undo-btn"

    # A forged write from the reader is dropped on the server.
    reader_grid = with_target(reader, "#sheet-reader-#{slug}")
    render_hook(reader_grid, "chart-delete", %{"id" => "ch-1"})

    render_hook(reader_grid, "chart-save", %{
      "chart_id" => "",
      "range" => "B1:B3",
      "type" => "line",
      "title" => "forged"
    })

    {:ok, content} = Session.peek(slug, @dataset)
    assert ["ch-1", "ch-2"] == for(c <- hd(content["tabs"])["charts"], do: c["id"])
    refute render(reader) =~ "forged"
  end

  test "a stored charts value the gate would refuse breaks neither the reader, the grid nor the save",
       %{conn: conn} do
    import Ecto.Query
    slug = "charts-junk-#{System.unique_integer([:positive, :monotonic])}"
    tab = %{"name" => "Data", "cells" => %{"A1" => %{"v" => 1}, "A2" => %{"v" => 2}}}

    {:ok, _} =
      Content.create_document(
        "sheet",
        %{"doc_id" => slug, "content" => %{"tabs" => [tab]}},
        @dataset
      )

    {:ok, _} = Content.publish_document(slug, "sheet", @dataset)

    junk = [
      %{"id" => %{"x" => 1}, "range" => "A1:A2", "type" => "line"},
      %{"id" => "ok", "range" => %{}, "type" => "line"},
      "nope",
      %{"id" => "kept", "range" => "A1:A2", "type" => "bar", "title" => "Kept"}
    ]

    # Written straight to the rows: no product write gets past the save gate.
    for doc <-
          Barkpark.Repo.all(
            from(d in Barkpark.Content.Document,
              where: d.doc_id in ^[slug, "drafts." <> slug] and d.type == "sheet"
            )
          ) do
      content = Map.put(doc.content, "tabs", [Map.put(tab, "charts", junk)])

      Barkpark.Repo.update_all(from(x in Barkpark.Content.Document, where: x.id == ^doc.id),
        set: [content: content]
      )
    end

    {:ok, _reader, reader_html} = live(conn, "/sheets/#{slug}")
    assert reader_html =~ "Kept"
    assert length(Regex.scan(~r/data-test-id="sheet-chart"/, reader_html)) == 1

    {:ok, view, html} = live(conn, scoped_studio("/d/#{@dataset}/studio/sheet/#{slug}"))
    assert html =~ "Kept"

    # An edit still saves: the session dropped the junk when it loaded the sheet.
    grid = with_target(view, "#sheet-grid-#{slug}")
    render_hook(grid, "cell-click", %{"ref" => "A2", "shift" => false})
    render_hook(grid, "edit-commit", %{"value" => "7", "move" => "down"})
    assert :ok = Session.flush(slug, @dataset)
    {:ok, content} = Session.peek(slug, @dataset)
    assert [%{"id" => "kept"}] = hd(content["tabs"])["charts"]
  end

  # A chart has no cell anchor: where it sits is its slot in the tab's chart
  # list (the order the figures draw in under the grid), and what it shows is
  # its range plus its settings. ch-2 differs from the defaults on purpose
  # (bar, a title, labels off) so a restore that fell back to them is caught.
  @three_charts [
    %{
      "id" => "ch-1",
      "range" => "A1:C3",
      "type" => "line",
      "title" => "Sales and cost",
      "headers" => true,
      "labels" => true
    },
    %{
      "id" => "ch-2",
      "range" => "B1:C3",
      "type" => "bar",
      "title" => "Quarter bars",
      "headers" => true,
      "labels" => false
    },
    %{
      "id" => "ch-3",
      "range" => "A1:B3",
      "type" => "line",
      "title" => "Sales only",
      "headers" => true,
      "labels" => true
    }
  ]

  @chart_cells for {ref, v} <- [
                     {"A1", "Month"},
                     {"B1", "Sales"},
                     {"C1", "Cost"},
                     {"A2", "Jan"},
                     {"B2", 10},
                     {"C2", 4},
                     {"A3", "Feb"},
                     {"B3", 20},
                     {"C3", 5}
                   ],
                   into: %{},
                   do: {ref, %{"v" => v}}

  test "Delete a chart, press ↶: it is back in the same slot with the same settings",
       %{conn: conn} do
    slug = "charts-undo-#{System.unique_integer([:positive, :monotonic])}"

    {:ok, _} =
      Content.create_document(
        "sheet",
        %{
          "doc_id" => slug,
          "content" => %{
            "tabs" => [%{"name" => "Data", "cells" => @chart_cells, "charts" => @three_charts}]
          }
        },
        @dataset
      )

    {:ok, view, html} = live(conn, scoped_studio("/d/#{@dataset}/studio/sheet/#{slug}"))
    assert figure_ids(html) == ["ch-1", "ch-2", "ch-3"]
    assert hd(stored_content(slug)["tabs"])["charts"] == @three_charts
    before_figure = view |> element(~s([data-chart-id="ch-2"])) |> render()
    assert before_figure =~ "<rect"

    # Delete the MIDDLE chart with its own button, so "same slot" cannot pass
    # by landing at either end.
    view
    |> element(~s([data-chart-id="ch-2"] [data-test-id="sheet-chart-delete"]))
    |> render_click()

    BarkparkWeb.LiveSettle.settle!(view, label: "chart deleted")
    assert figure_ids(render(view)) == ["ch-1", "ch-3"]
    {:ok, gone} = Session.peek(slug, @dataset)
    assert for(c <- hd(gone["tabs"])["charts"], do: c["id"]) == ["ch-1", "ch-3"]

    # The toolbar's ↶ — the button a mouse user presses.
    undo = element(view, ~s([data-test-id="sheet-undo-btn"]))
    assert render(undo) =~ "↶"
    render_click(undo)
    BarkparkWeb.LiveSettle.settle!(view, label: "chart undo")

    # The session: the whole list is back, ch-2 by value in slot 1.
    {:ok, back} = Session.peek(slug, @dataset)
    assert hd(back["tabs"])["charts"] == @three_charts

    # The grid: the same order, and ch-2 drawn as before — a bar chart of the
    # same range under the same title, the same SVG and data table.
    html = render(view)
    assert figure_ids(html) == ["ch-1", "ch-2", "ch-3"]
    after_figure = view |> element(~s([data-chart-id="ch-2"])) |> render()
    assert after_figure == before_figure
    assert after_figure =~ ~s(data-chart-type="bar")
    assert after_figure =~ ~s(data-chart-range="B1:C3")
    assert after_figure =~ "Quarter bars"
    refute html =~ ~s(role="alert")

    # Storage: what a flush writes is the same three charts, in order.
    :ok = Session.flush(slug, @dataset)
    assert hd(stored_content(slug)["tabs"])["charts"] == @three_charts
  end

  test "a read-only Studio member sees the charts but no chart Delete and no ↶",
       %{conn: conn} do
    # An unshared, non-default workspace: the Default one is an open demo
    # posture in test, where every visitor may write.
    ws = Barkpark.TenancyFixtures.create_workspace!("chro-#{System.unique_integer([:positive])}")
    proj = Barkpark.TenancyFixtures.create_project!(ws, "chro-proj")
    scope = [workspace_id: ws.id, project_id: proj.id]
    slug = "charts-ro-#{System.unique_integer([:positive, :monotonic])}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "sheet",
          "title" => "Sheets",
          "icon" => "grid",
          "visibility" => "private",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.create_document(
        "sheet",
        %{
          "doc_id" => slug,
          "content" => %{
            "tabs" => [%{"name" => "Data", "cells" => @chart_cells, "charts" => @three_charts}]
          }
        },
        @dataset,
        scope
      )

    # A member with a read grant and no write grant anywhere.
    email = "chro-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "correct-horse-battery"})
    {:ok, raw} = Accounts.create_user_session_token(user)
    conn = Plug.Test.init_test_session(conn, %{"user_session" => raw})
    bind_grant!(ws, user, %{capabilities: ["read"], project_id: proj.id})

    {:ok, view, html} =
      live(conn, "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/sheet/#{slug}")

    # Not vacuous: the grid is there, it was told it may not write, and it
    # draws all three charts with their headings.
    assert html =~ ~s(id="sheet-grid-#{slug}")
    assert grid_assigns(view)[:write_capable] == false
    assert figure_ids(html) == ["ch-1", "ch-2", "ch-3"]
    assert html =~ "Quarter bars"

    refute html =~ ~s(data-test-id="sheet-chart-delete")
    refute html =~ ~s(data-test-id="sheet-undo-btn")
    refute html =~ "↶"
    refute html =~ ~s(phx-click="chart-delete")
    refute html =~ ~s(phx-click="undo")

    # Forged events from this socket change nothing.
    grid = with_target(view, "#sheet-grid-#{slug}")
    render_hook(grid, "chart-delete", %{"id" => "ch-2"})
    render_hook(grid, "undo", %{})
    BarkparkWeb.LiveSettle.settle!(view, label: "forged chart delete")

    assert figure_ids(render(view)) == ["ch-1", "ch-2", "ch-3"]

    # A live session's memory is the truth while one runs; the stored row
    # otherwise. Both are read, so a forged op that started a session is
    # caught as well as one that reached storage.
    case Session.peek(slug, @dataset, scope) do
      {:ok, content} -> assert hd(content["tabs"])["charts"] == @three_charts
      {:error, :no_session} -> :ok
    end

    assert hd(stored_content(slug)["tabs"])["charts"] == @three_charts
  end

  defp figure_ids(html) do
    ~r/data-test-id="sheet-chart"[^>]*data-chart-id="([^"]+)"/
    |> Regex.scan(html)
    |> Enum.map(&List.last/1)
  end

  # The SheetGrid component's own assigns, from the channel's component store.
  defp grid_assigns(view) do
    {cids, _, _} = :sys.get_state(view.pid).components

    Enum.find_value(cids, fn
      {_cid, {BarkparkWeb.Studio.SheetGrid, _id, assigns, _private, _}} -> assigns
      _ -> nil
    end)
  end

  defp stored_content(slug) do
    import Ecto.Query

    Barkpark.Content.Document
    |> where([d], d.doc_id in ^[slug, "drafts." <> slug] and d.type == "sheet")
    |> Barkpark.Repo.all()
    |> Enum.map(& &1.content)
    |> Enum.find(%{}, &is_map/1)
  end

  # The host forwards each session delta to the grid with send_update, which
  # lands one message after the delta: wait for the mailbox before reading.
  defp chart_html(view) do
    BarkparkWeb.LiveSettle.settle!(view, label: "chart redraw")
    view |> element(~s([data-chart-id="ch-1"])) |> render()
  end

  defp polylines(html), do: Regex.scan(~r/<polyline[^>]*>/, html)

  # The data-table fallback's body, row by row.
  defp table_values(html) do
    [body] = Regex.run(~r/<tbody>.*<\/tbody>/s, html)
    ~r/<t[hd][^>]*>([^<]*)<\/t[hd]>/ |> Regex.scan(body) |> Enum.map(&List.last/1)
  end

  defp stop_all_sessions do
    for {_, pid, _, _} <-
          Barkpark.SheetsSessionTestHelpers.session_children(),
        is_pid(pid) do
      try do
        GenServer.stop(pid, :normal, 5_000)
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end
end
