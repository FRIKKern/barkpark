defmodule Barkpark.Plugins.Sheets.ArrayFilter do
  @moduledoc """
  FILTER's shape rule, kept out of the engine: which rows (or columns) of a
  data grid an include grid keeps.

  Both grids are row-major lists of rows. An include that is one column as tall
  as the data keeps whole ROWS; an include that is one row as wide as the data
  keeps whole COLUMNS (Excel's two FILTER shapes). A one-column data range with
  a one-column include is the row case, so the old vector FILTER is unchanged.
  Any other shape, or empty data, is a mismatch the engine answers `#VALUE!`.
  """

  @doc """
  Keep the rows (or columns) of `data` whose include value passes `keep?`.

  Returns `{:ok, rows}` (`rows` may be `[]` when nothing passes) or `:mismatch`.

      iex> Barkpark.Plugins.Sheets.ArrayFilter.keep([[1, "a"], [2, "b"], [3, "c"]], [[true], [false], [true]], &(&1 == true))
      {:ok, [[1, "a"], [3, "c"]]}

      iex> Barkpark.Plugins.Sheets.ArrayFilter.keep([[1, 2, 3], [4, 5, 6]], [[true, false, true]], &(&1 == true))
      {:ok, [[1, 3], [4, 6]]}

      iex> Barkpark.Plugins.Sheets.ArrayFilter.keep([[1], [2], [3]], [[true], [true]], &(&1 == true))
      :mismatch
  """
  @spec keep([list()], [list()], (term() -> boolean())) :: {:ok, [list()]} | :mismatch
  def keep([], _include, _keep?), do: :mismatch

  def keep([first | _] = data, include, keep?) do
    cond do
      length(include) == length(data) and Enum.all?(include, &match?([_], &1)) ->
        {:ok, pick(data, List.flatten(include), keep?)}

      match?([row] when length(row) == length(first), include) ->
        {:ok, data |> columns() |> pick(hd(include), keep?) |> columns()}

      true ->
        :mismatch
    end
  end

  defp pick(lines, flags, keep?) do
    for {line, flag} <- Enum.zip(lines, flags), keep?.(flag), do: line
  end

  # Rows <-> columns. Zero lines stay zero lines.
  defp columns([]), do: []
  defp columns(lines), do: Enum.zip_with(lines, & &1)
end
