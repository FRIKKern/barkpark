defmodule Barkpark.Plugins.Sheets.ArraySort do
  @moduledoc """
  SORT's shape rule, kept out of the engine: Excel's
  `SORT(array, sort_index, sort_order, by_col)` over a row-major grid.

  Whole rows move together, ordered by their value in column `index`
  (1-based); `by_col` moves whole columns, ordered by their value in row
  `index`. A row (or, by column, a column) that is all blank is dropped, so a
  one-column range sorts exactly as the old vector SORT did. Numbers sort
  before text (case-folded) before booleans, then anything else; the sort is
  stable, so equal keys keep their source order. An `index` outside the
  grid's width (its height, by column) is `:bad_index`.

  A range read clamped to its written cells passes a `{leading, extent}` frame
  for the key axis, so `index` counts from the range's first column (row):
  `leading` unwritten columns sit before the grid and the range is `extent`
  wide. A key column outside the grid is all blank, so the order is unchanged.
  """

  @doc """
  Read SORT's optional arguments, already evaluated to scalars, as
  `{:ok, sort_index, :asc | :desc, by_col}`. Blank reads as 0 and only a
  number is a number; `by_col` takes a boolean or a number. A lone negative
  argument is the legacy `SORT(range, -1)`: the order, not an index.

      iex> Barkpark.Plugins.Sheets.ArraySort.args([2, -1])
      {:ok, 2, :desc, false}

      iex> Barkpark.Plugins.Sheets.ArraySort.args([-1])
      {:ok, 1, :desc, false}

      iex> Barkpark.Plugins.Sheets.ArraySort.args(["a"])
      :error
  """
  @spec args(list()) :: {:ok, integer(), :asc | :desc, boolean()} | :error
  def args([]), do: {:ok, 1, :asc, false}

  def args([order]) do
    case number(order) do
      n when is_number(n) and n < 0 -> {:ok, 1, :desc, false}
      n when is_number(n) -> {:ok, trunc(n), :asc, false}
      :error -> :error
    end
  end

  def args([index, order | by_col]) do
    with i when is_number(i) <- number(index),
         o when is_number(o) <- number(order),
         {:ok, b} <- by_col(by_col) do
      {:ok, trunc(i), if(o < 0, do: :desc, else: :asc), b}
    end
  end

  defp number(n) when is_number(n), do: n
  defp number(:blank), do: 0
  defp number(_), do: :error

  defp by_col([]), do: {:ok, false}
  defp by_col([b]) when is_boolean(b), do: {:ok, b}
  defp by_col([v]), do: with(n when is_number(n) <- number(v), do: {:ok, n != 0})

  @doc """
  Sort the rows (or, with `by_col`, the columns) of `grid`.

      iex> Barkpark.Plugins.Sheets.ArraySort.sort([["x", 1], ["y", 3], ["z", 2]], 2, :desc, false)
      {:ok, [["y", 3], ["z", 2], ["x", 1]]}

      iex> Barkpark.Plugins.Sheets.ArraySort.sort([["a", "b"], [2, 1]], 2, :asc, true)
      {:ok, [["b", "a"], [1, 2]]}

      iex> Barkpark.Plugins.Sheets.ArraySort.sort([[1], [2]], 2, :asc, false)
      :bad_index

      iex> Barkpark.Plugins.Sheets.ArraySort.sort([[3, "x"], [1, "y"]], 2, :asc, false, {1, 3})
      {:ok, [[1, "y"], [3, "x"]]}
  """
  @spec sort(
          [list()],
          integer(),
          :asc | :desc,
          boolean(),
          {non_neg_integer(), non_neg_integer()} | nil
        ) ::
          {:ok, [list()]} | :bad_index
  def sort(grid, index, dir, by_col, frame \\ nil)
  def sort([], _index, _dir, _by_col, _frame), do: {:ok, []}
  def sort(grid, index, dir, true, nil), do: sort(grid, index, dir, true, {0, length(grid)})

  def sort([first | _] = grid, index, dir, false, nil),
    do: sort(grid, index, dir, false, {0, length(first)})

  def sort(grid, index, dir, true, frame) do
    with {:ok, rows} <- sort(columns(grid), index, dir, false, frame), do: {:ok, columns(rows)}
  end

  def sort(grid, index, dir, false, {leading, extent}) when index >= 1 and index <= extent do
    at = index - leading - 1

    {:ok,
     grid
     |> Enum.reject(fn row -> Enum.all?(row, &(&1 == :blank)) end)
     |> Enum.sort_by(&key(if(at >= 0, do: Enum.at(&1, at, :blank), else: :blank)), dir)}
  end

  def sort(_grid, _index, _dir, _by_col, _frame), do: :bad_index

  defp columns([]), do: []
  defp columns(rows), do: Enum.zip_with(rows, & &1)

  defp key(n) when is_number(n), do: {0, n}
  defp key(s) when is_binary(s), do: {1, String.downcase(s)}
  defp key(false), do: {2, 0}
  defp key(true), do: {2, 1}
  defp key(other), do: {3, other}
end
