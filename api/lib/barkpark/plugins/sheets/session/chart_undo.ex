defmodule Barkpark.Plugins.Sheets.Session.ChartUndo do
  @moduledoc """
  The chart half of a row/column edit's undo, for `Session.Ops`. Pure.

  A row/column edit that trims, shrinks or removes a chart gets a
  `{:charts, tab_idx, items, inverse}` undo entry: the edit's own inverse plus
  those charts (`Charts.wrap_shift_inverse/5`). Each is put back only while
  still as the edit left it, checked on the tab BEFORE the inverse moves the
  rows or columns, since moving them can make another editor's chart look like
  the one the edit left (`Charts.restore/3`). Applying the entry yields the
  same shape for redo, and the chart half cannot fail. The older
  `{:charts, tab_idx, items}` group member is still read by `Session.Ops`.
  """

  alias Barkpark.Plugins.Sheets.Charts
  alias Barkpark.Plugins.Sheets.Core, as: Sheets
  alias Barkpark.Plugins.Sheets.Structure

  @doc """
  Wrap a row/column edit's `inverse` with the charts it changed, or return it
  as it is. `op` is the edit, `old_tab`/`new_tab` the tab before and after.
  """
  @spec wrap(term(), String.t(), map(), map(), integer(), integer(), non_neg_integer()) :: term()
  def wrap(inverse, op, old_tab, new_tab, at, count, tab_idx) do
    undone = undone_charts(op, new_tab, at, count)
    Charts.wrap_shift_inverse(inverse, old_tab, new_tab, undone, tab_idx)
  end

  @doc """
  Put an entry's chart `items` back after its inverse ran. `pre_tab` is the tab
  before the inverse, `state` the session state after it, `inverse_counter` the
  inverse's own counter. Returns `{new_tab, counter_entry}`.
  """
  @spec restore(map(), map(), non_neg_integer(), list(), term()) :: {map(), term()}
  def restore(pre_tab, %{content: content}, tab_idx, items, inverse_counter) do
    post_tab = Sheets.get_tab(content, tab_idx)
    {new_tab, counter} = Charts.restore(pre_tab, post_tab, items)
    {new_tab, charts_counter(tab_idx, counter, inverse_counter)}
  end

  # Redoing a row/column edit that trims or removes a chart yields its own
  # `{:charts, …}` inverse. Both halves restore against the same tab before the
  # rows move, so they fold into one entry instead of nesting deeper on every
  # undo/redo cycle; this call's items go last, as they would have run last.
  defp charts_counter(tab_idx, counter, {:charts, tab_idx, inner, inverse}) do
    ids = MapSet.new(counter, &elem(&1, 0))
    {:charts, tab_idx, Enum.reject(inner, &MapSet.member?(ids, elem(&1, 0))) ++ counter, inverse}
  end

  defp charts_counter(tab_idx, counter, inverse), do: {:charts, tab_idx, counter, inverse}

  # The edit's charts as the inverse row/column edit leaves them — what undo
  # gets before it puts any chart back.
  defp undone_charts(op, new_tab, at, count) do
    charts = Map.take(new_tab, ["charts"])

    result =
      case op do
        "insert_rows" -> Structure.delete_rows(charts, at, count)
        "insert_cols" -> Structure.delete_cols(charts, at, count)
        "delete_rows" -> Structure.insert_rows(charts, at, count)
        "delete_cols" -> Structure.insert_cols(charts, at, count)
      end

    case result do
      {:ok, tab} -> tab
      {:error, _code, _message} -> %{}
    end
  end
end
