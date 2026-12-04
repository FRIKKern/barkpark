defmodule Barkpark.Plugins.Sheets.ArraySort do
  @moduledoc """
  SORT's shape rule, kept out of the engine: Excel's
  `SORT(array, sort_index, sort_order, by_col)` on a row-major grid.

  The grid's rows move whole, ordered by the value in column `index`
  (1-based). With `by_col` the columns move instead, ordered by row `index`.
  `order` is `1` (ascending) or `-1` (descending); the sort is stable. A line
  that is blank all the way across is dropped, as the old vector SORT dropped
  blank cells. An `index` outside the lines' width, or any other `order`, is
  `:bad`, which the engine answers `#VALUE!`. Values order numbers, then text
  (case-folded), then booleans, then anything else: Excel's type grouping.
  """

  @doc """
  Sort the rows (or, with `by_col?`, the columns) of `grid` by line `index`.

      iex> Barkpark.Plugins.Sheets.ArraySort.sort([[1, 30], [2, 10], [3, 20]], 2, -1, false)
      {:ok, [[1, 30], [3, 20], [2, 10]]}

      iex> Barkpark.Plugins.Sheets.ArraySort.sort([[3, 1], [9, 8]], 1, 1, true)
      {:ok, [[1, 3], [8, 9]]}

      iex> Barkpark.Plugins.Sheets.ArraySort.sort([[1], [2]], 2, 1, false)
      :bad
  """
  @spec sort([list()], integer(), number(), boolean()) :: {:ok, [list()]} | :bad
  def sort(grid, index, order, by_col?) do
    lines = grid |> flip(by_col?) |> Enum.reject(fn l -> Enum.all?(l, &(&1 == :blank)) end)

    cond do
      order != 1 and order != -1 ->
        :bad

      lines == [] ->
        {:ok, []}

      index < 1 or index > length(hd(lines)) ->
        :bad

      true ->
        sorted = Enum.sort_by(lines, &key(Enum.at(&1, index - 1)), dir(order))
        {:ok, flip(sorted, by_col?)}
    end
  end

  defp key(n) when is_number(n), do: {0, n}
  defp key(s) when is_binary(s), do: {1, String.downcase(s)}
  defp key(b) when is_boolean(b), do: {2, if(b, do: 1, else: 0)}
  defp key(other), do: {3, other}

  defp dir(order) when order == 1, do: :asc
  defp dir(_), do: :desc

  # Rows <-> columns when sorting by column. Zero lines stay zero lines.
  defp flip(lines, false), do: lines
  defp flip([], true), do: []
  defp flip(lines, true), do: Enum.zip_with(lines, & &1)
end
