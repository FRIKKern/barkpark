defmodule Barkpark.Plugins.Sheets.ChartsTest do
  @moduledoc """
  Charts on a sheet tab: the `set_chart` / `delete_chart` session ops and
  their undo, how a row/column edit moves a chart's range, what the gate
  refuses, and what a chart reads from the cells.

  No session process: `Session.Ops.apply_one/2` is a state-map transform. It
  needs the DB only because the delta broadcast resolves its topic there.
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.Plugins.Sheets.Charts
  alias Barkpark.Plugins.Sheets.Session.Ops

  @user "u1"

  defp n(v), do: %{"v" => v}

  defp cells do
    %{
      "A1" => n("Month"),
      "B1" => n("Sales"),
      "C1" => n("Cost"),
      "A2" => n("Jan"),
      "B2" => n(10),
      "C2" => n(4),
      "A3" => n("Feb"),
      "B3" => n(20),
      "C3" => n(5),
      "A4" => n("Mar"),
      "B4" => n(30),
      "C4" => n("n/a")
    }
  end

  defp state do
    content = %{"tabs" => [%{"name" => "Sheet 1", "cells" => cells()}]}

    %{
      slug: "charts-test-#{System.unique_integer([:positive])}",
      dataset: "test",
      workspace_id: nil,
      project_id: nil,
      content: content,
      rev: 0,
      epoch: 1,
      dirty?: false,
      ops_since_flush: 0,
      dirty_tabs: %{},
      nonempty: Ops.count_nonempty(content),
      formula_counts: Ops.count_formulas(content),
      cross_tab_index: Ops.build_cross_tab_index(content),
      undo: %{},
      redo: %{},
      cfg: %{cell_cap: 100_000}
    }
  end

  # One op as one user gesture, the way the session's batch loop records it.
  defp run(state, op) do
    op = Map.put(op, "user", @user)
    {:ok, state, inverse} = Ops.apply_one(op, state)
    Ops.record_batch_undo(state, [{op, inverse}])
  end

  defp history(state, kind) do
    {:ok, state, nil} = Ops.apply_one(%{"op" => kind, "user" => @user}, state)
    state
  end

  defp charts(state), do: state.content |> Map.fetch!("tabs") |> hd() |> Charts.list()

  defp set(range, extra \\ %{}) do
    %{
      "op" => "set_chart",
      "tab" => 0,
      "chart" => Map.merge(%{"range" => range, "type" => "line"}, extra)
    }
  end

  test "set_chart stores a chart; undo removes it; redo restores it" do
    state = run(state(), set("a1:c4", %{"title" => " Sales "}))

    assert [
             %{
               "id" => "ch-1",
               "range" => "A1:C4",
               "type" => "line",
               "title" => "Sales",
               "headers" => true,
               "labels" => true
             } = chart
           ] = charts(state)

    assert charts(history(state, "undo")) == []
    assert charts(state |> history("undo") |> history("redo")) == [chart]

    # An edit replaces in place and undoes to the prior chart; delete undoes too.
    edited = run(state, set("A1:B4", %{"id" => "ch-1", "type" => "bar"}))
    assert [%{"range" => "A1:B4", "type" => "bar"}] = charts(edited)
    assert charts(history(edited, "undo")) == [chart]

    deleted = run(state, %{"op" => "delete_chart", "tab" => 0, "id" => "ch-1"})
    assert charts(deleted) == []
    assert charts(history(deleted, "undo")) == [chart]
  end

  test "a row insert above shifts the range; a column delete inside shrinks it; undo restores" do
    state = run(state(), set("A1:C4"))

    shifted = run(state, %{"op" => "insert_rows", "tab" => 0, "at" => 1, "count" => 2})
    assert [%{"range" => "A3:C6"}] = charts(shifted)

    shrunk = run(shifted, %{"op" => "delete_cols", "tab" => 0, "at" => 2, "count" => 1})
    assert [%{"range" => "A3:B6"}] = charts(shrunk)
    assert [%{"range" => "A3:C6"}] = charts(history(shrunk, "undo"))

    # Deleting every row the chart reads removes the chart; undo brings it back.
    gone = run(shifted, %{"op" => "delete_rows", "tab" => 0, "at" => 3, "count" => 4})
    assert charts(gone) == []
    assert [%{"id" => "ch-1", "range" => "A3:C6"}] = charts(history(gone, "undo"))
    assert charts(gone |> history("undo") |> history("redo")) == []
  end

  test "refuses a range outside the sheet, an unknown type, an oversized range and a 21st chart" do
    refused = fn op -> Ops.apply_one(op, state()) end

    assert {:error, "invalid_chart", outside} = refused.(set("A1:XFE5"))
    assert outside =~ "outside the sheet"
    assert {:error, "invalid_chart", _} = refused.(set("nope"))
    assert {:error, "invalid_chart", type} = refused.(set("A1:B2", %{"type" => "pie"}))
    assert type =~ "type must be one of"
    assert {:error, "invalid_chart", big} = refused.(set("A1:Z500"))
    assert big =~ "at most #{Charts.area_cap()}"
    assert {:error, "invalid_chart", _} = refused.(set("A1:B2", %{"script" => "x"}))
    assert {:error, "tab_not_found", _} = refused.(Map.put(set("A1:B2"), "tab", 7))

    assert {:error, "chart_not_found", _} =
             refused.(%{"op" => "delete_chart", "tab" => 0, "id" => "x"})

    full = Enum.reduce(1..Charts.chart_cap(), state(), fn _, st -> run(st, set("A1:B2")) end)
    assert length(charts(full)) == Charts.chart_cap()
    assert {:error, "invalid_chart", cap} = Ops.apply_one(set("A1:B2"), full)
    assert cap =~ "at most #{Charts.chart_cap()}"

    # The save gate speaks the same rules.
    assert Charts.list_errors([%{"id" => "a", "range" => "A1:B2", "type" => "line"}], 0) == []
    assert [_] = Charts.list_errors([%{"id" => "a", "range" => "A1:B2", "type" => "pie"}], 0)
    assert [_] = Charts.list_errors("charts", 0)
  end

  defp tall_state(rows) do
    cells = for r <- 1..rows, c <- ["A", "B"], into: %{}, do: {"#{c}#{r}", n(r)}
    st = state()
    content = %{"tabs" => [%{"name" => "Sheet 1", "cells" => cells}]}
    %{st | content: content, nonempty: Ops.count_nonempty(content)}
  end

  defp tab_cells(state), do: state.content |> Map.fetch!("tabs") |> hd() |> Map.fetch!("cells")

  test "undo of a row delete brings the rows back when the chart sits at the cell cap" do
    state = run(tall_state(1001), set("A1:B1000"))

    # An insert inside would grow the range to 2,006 cells: its end is trimmed.
    grown = run(state, %{"op" => "insert_rows", "tab" => 0, "at" => 5, "count" => 3})
    assert [%{"range" => "A1:B1000"} = chart] = charts(grown)
    assert Charts.list_errors(charts(grown), 0) == []

    deleted = run(grown, %{"op" => "delete_rows", "tab" => 0, "at" => 10, "count" => 1})
    assert [%{"range" => "A1:B999"}] = charts(deleted)
    refute tab_cells(deleted) == tab_cells(grown)

    undone = history(deleted, "undo")
    assert tab_cells(undone) == tab_cells(grown)
    assert charts(undone) == [chart]
    assert charts(history(undone, "redo")) == charts(deleted)

    # The insert undoes exactly too, and the chart can still be changed.
    back = undone |> history("undo")
    assert tab_cells(back) == tab_cells(state)
    assert charts(back) == charts(state)

    assert [%{"title" => "t"}] =
             charts(run(grown, set("A1:B1000", %{"id" => "ch-1", "title" => "t"})))

    gone = run(grown, %{"op" => "delete_chart", "tab" => 0, "id" => "ch-1"})
    assert charts(history(gone, "undo")) == [chart]
  end

  test "undo of a row delete brings the rows back when the tab is full of charts again" do
    state = run(tall_state(30), set("A20:B22"))
    full = Enum.reduce(1..19, state, fn _, st -> run(st, set("A1:B2")) end)
    assert length(charts(full)) == 20

    deleted = run(full, %{"op" => "delete_rows", "tab" => 0, "at" => 20, "count" => 3})
    assert length(charts(deleted)) == 19
    {:ok, refilled, _} = Ops.apply_one(Map.put(set("A1:B3"), "user", "someone-else"), deleted)

    # The rows come back; the chart has no room, so it is the part left out.
    undone = history(refilled, "undo")
    assert tab_cells(undone) == tab_cells(full)
    assert length(charts(undone)) == 20
    refute Enum.any?(charts(undone), &(&1["id"] == "ch-1"))
  end

  test "a generated id is never handed out twice on a tab" do
    state = run(state(), set("A1:B2", %{"title" => "mine"}))
    deleted = run(state, %{"op" => "delete_chart", "tab" => 0, "id" => "ch-1"})

    {:ok, other, _} =
      Ops.apply_one(Map.put(set("A1:C4", %{"title" => "theirs"}), "user", "u2"), deleted)

    assert [%{"id" => "ch-2", "title" => "theirs"}] = charts(other)

    # My undo puts my chart back beside theirs, not over it.
    assert [%{"id" => "ch-1", "title" => "mine"}, %{"id" => "ch-2", "title" => "theirs"}] =
             charts(history(other, "undo"))
  end

  test "undo of a row or column edit leaves another editor's chart changes in place" do
    state = state() |> run(set("A1:C4", %{"title" => "mine"})) |> run(set("A1:B2"))
    as_u2 = fn st, op -> elem(Ops.apply_one(Map.put(op, "user", "u2"), st), 1) end

    inserted = run(state, %{"op" => "insert_rows", "tab" => 0, "at" => 2, "count" => 1})
    assert [%{"range" => "A1:C5"}, %{"range" => "A1:B3"}] = charts(inserted)

    # Another editor retitles the first chart and deletes the second.
    other =
      inserted
      |> as_u2.(set("A1:C5", %{"id" => "ch-1", "title" => "theirs"}))
      |> as_u2.(%{"op" => "delete_chart", "tab" => 0, "id" => "ch-2"})

    # My undo takes the row out again and moves their chart with it; it does
    # not put back the title or the chart they deleted.
    undone = history(other, "undo")
    assert tab_cells(undone) == tab_cells(state)
    assert [%{"id" => "ch-1", "range" => "A1:C4", "title" => "theirs"}] = charts(undone)

    # The same for a column edit.
    cols = run(state, %{"op" => "delete_cols", "tab" => 0, "at" => 3, "count" => 1})
    theirs = as_u2.(cols, set("A1:B2", %{"id" => "ch-2", "type" => "bar"}))

    assert [%{"range" => "A1:C4"}, %{"id" => "ch-2", "type" => "bar"}] =
             charts(history(theirs, "undo"))
  end

  test "undo of a trimming row insert leaves another editor's shorter range in place" do
    state = run(tall_state(1001), set("A1:B1000"))
    as_u2 = fn st, op -> elem(Ops.apply_one(Map.put(op, "user", "u2"), st), 1) end

    # The insert would grow the range past the cell cap: its end is trimmed.
    inserted = run(state, %{"op" => "insert_rows", "tab" => 0, "at" => 1000, "count" => 1})
    assert [%{"range" => "A1:B1000"}] = charts(inserted)

    # Another editor shortens the trimmed chart. Moving the row back out leaves
    # their range as it is, so undo must not mistake it for mine.
    other = as_u2.(inserted, set("A1:B999", %{"id" => "ch-1"}))
    undone = history(other, "undo")
    assert tab_cells(undone) == tab_cells(state)
    assert [%{"id" => "ch-1", "range" => "A1:B999"}] = charts(undone)

    redone = history(undone, "redo")
    assert [%{"range" => "A1:B999"}] = charts(redone)
    assert [%{"range" => "A1:B999"}] = charts(history(redone, "undo"))

    # Left alone, the chart comes back exactly, through undo and redo again.
    mine = history(inserted, "undo")
    assert charts(mine) == charts(state)
    again = history(mine, "redo")
    assert charts(again) == charts(inserted)
    assert charts(history(again, "undo")) == charts(state)

    # And their edit after my redo holds through my next undo too.
    theirs = as_u2.(again, set("A1:B999", %{"id" => "ch-1"}))
    assert [%{"range" => "A1:B999"}] = charts(history(theirs, "undo"))
  end

  test "undo of a trimming row insert keeps another editor's chart order" do
    state = tall_state(1001) |> run(set("A1:B1000")) |> run(set("A1:B2"))
    inserted = run(state, %{"op" => "insert_rows", "tab" => 0, "at" => 1000, "count" => 1})

    assert [%{"id" => "ch-1", "range" => "A1:B1000"} = trimmed, %{"id" => "ch-2"}] =
             charts(inserted)

    # Another editor moves my trimmed chart to the end without changing it.
    {:ok, other, _} =
      Ops.apply_one(
        %{"op" => "set_chart", "tab" => 0, "chart" => trimmed, "at" => 1, "user" => "u2"},
        inserted
      )

    assert [%{"id" => "ch-2"}, %{"id" => "ch-1"}] = charts(other)

    # Undo restores the range where the chart now stands.
    assert [%{"id" => "ch-2"}, %{"id" => "ch-1", "range" => "A1:B1000"}] =
             charts(history(other, "undo"))
  end

  test "undo of a row delete brings back a chart the delete removed, not one deleted since" do
    state = state() |> run(set("A3:C3")) |> run(set("A1:B2"))
    deleted = run(state, %{"op" => "delete_rows", "tab" => 0, "at" => 3, "count" => 1})
    assert [%{"id" => "ch-2"}] = charts(deleted)

    {:ok, other, _} =
      Ops.apply_one(
        %{"op" => "delete_chart", "tab" => 0, "id" => "ch-2", "user" => "u2"},
        deleted
      )

    undone = history(other, "undo")
    assert [%{"id" => "ch-1", "range" => "A3:C3"}] = charts(undone)
    assert [] = charts(history(undone, "redo"))
  end

  # How many `{:charts, …}` wrappers sit on top of each other in an entry.
  defp chart_depth({:charts, _tab, _items, inverse}), do: 1 + chart_depth(inverse)
  defp chart_depth(_entry), do: 0

  defp top(state, kind), do: state |> Map.fetch!(kind) |> Map.fetch!(@user) |> hd()

  test "undo and redo of a chart-removing row delete stay one chart entry deep" do
    state = run(state(), set("A3:C3"))
    deleted = run(state, %{"op" => "delete_rows", "tab" => 0, "at" => 3, "count" => 1})
    assert charts(deleted) == []

    final =
      Enum.reduce(1..4, deleted, fn _, st ->
        undone = history(st, "undo")
        assert [%{"id" => "ch-1", "range" => "A3:C3"}] = charts(undone)
        assert chart_depth(top(undone, :redo)) == 1

        redone = history(undone, "redo")
        assert charts(redone) == []
        assert chart_depth(top(redone, :undo)) == 1
        redone
      end)

    assert [%{"id" => "ch-1", "range" => "A3:C3"}] = charts(history(final, "undo"))
  end

  test "put_back takes an item with the restore form's fourth field" do
    [chart] =
      Charts.list(%{"charts" => [%{"id" => "ch-1", "range" => "A1:B2", "type" => "line"}]})

    tab = %{"cells" => cells()}

    assert {%{"charts" => [^chart]}, [{"ch-1", nil, 0}]} =
             Charts.put_back(tab, [{"ch-1", chart, 0, nil}])

    assert {%{"charts" => []}, [{"ch-1", ^chart, 0}]} =
             Charts.put_back(Map.put(tab, "charts", [chart]), [{"ch-1", nil, 0, chart}])
  end

  test "reading stored charts is total: junk is dropped, never raised on" do
    good = %{"id" => "a", "range" => "A1:B2", "type" => "line"}

    for junk <- [
          "charts",
          %{"a" => 1},
          5,
          [1, "x", nil, [], %{}],
          [%{"id" => %{}}],
          [%{"id" => "a", "range" => %{}, "type" => "line"}],
          [%{"id" => "a", "range" => "A1:B2", "type" => %{}}],
          [%{"id" => [1], "range" => "A1", "type" => "bar", "title" => %{}}]
        ] do
      tab = %{"cells" => cells(), "charts" => junk}
      assert Charts.list(tab) == []
      assert BarkparkWeb.Studio.SheetGrid.Charts.views(tab) == []
      assert %{"tabs" => [%{"charts" => []}]} = Charts.clean_content(%{"tabs" => [tab]})
    end

    # Good entries survive beside junk; a repeated id and the 21st are dropped;
    # a range over the cell cap is trimmed, and the gate refuses it untrimmed.
    many = for i <- 1..30, do: Map.put(good, "id", "c#{i}")
    assert length(Charts.list(%{"charts" => [%{"id" => %{}}, good, good | many]})) == 20
    big = Map.put(good, "range", "A1:Z5000")
    assert [%{"range" => "A1:Z76"}] = Charts.list(%{"charts" => [big]})
    assert [error] = Charts.list_errors([big], 0)
    assert error =~ "at most 2000"

    assert Charts.clean_content(%{"tabs" => [%{"name" => "t"}]}) == %{
             "tabs" => [%{"name" => "t"}]
           }
  end

  test "a duplicated tab keeps its charts; exports and the snapshot ignore them" do
    state = run(state(), set("A1:C4"))
    copied = run(state, %{"op" => "duplicate_tab", "tab" => 0})
    assert [%{"charts" => [chart]}, %{"charts" => [chart]}] = copied.content["tabs"]

    removed = run(copied, %{"op" => "delete_tab", "tab" => 1})
    assert [%{"charts" => [^chart]}] = removed.content["tabs"]

    assert {:ok, xlsx} = Barkpark.Plugins.Sheets.XlsxExport.to_binary(state.content)
    assert is_binary(xlsx)
    assert {:ok, "Month,Sales,Cost" <> _} = Barkpark.Plugins.Sheets.Csv.export(state.content)
    assert %{"rows" => [_ | _]} = Barkpark.Plugins.Sheets.Core.snapshot_for(state.content, 0)
  end

  test "data skips cells that are not numbers and says when nothing is" do
    chart = %{"range" => "A1:C4", "headers" => true, "labels" => true}

    # C4 is text: the Mar row is left out for both series, never drawn as zero.
    assert %{
             state: :ok,
             series: [%{label: "Sales", points: [10, 20]}, %{label: "Cost", points: [4, 5]}],
             labels: ["Jan", "Feb"],
             skipped: 1,
             table: [["Month", "Sales", "Cost"], ["Jan", "10", "4"], ["Feb", "20", "5"]]
           } = Charts.data(chart, cells())

    assert %{state: :no_numbers, series: []} = Charts.data(%{"range" => "A1:A4"}, cells())
    assert %{state: :bad_range} = Charts.data(%{"range" => nil}, cells())

    # Without the toggles the header row is data: B1 is text, so row 1 drops.
    assert %{series: [%{label: "B", points: [10, 20, 30]}], labels: []} =
             Charts.data(%{"range" => "B1:B4", "headers" => false, "labels" => false}, cells())
  end
end
