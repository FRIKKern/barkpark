defmodule Barkpark.Plugins.Sheets.XLookup do
  @moduledoc """
  The match_mode and search_mode of XLOOKUP and XMATCH, kept out of the engine.

  The engine hands over the lookup vector as ascending `{coordinate, value}`
  cells (blanks dropped) and three of its comparators: `eq` (lookup equality),
  `wild` (the wildcard-aware exact scan, `(key, cells) -> coordinate | nil`)
  and `order` (`:lt | :eq | :gt | :mismatch`).

  match_mode: 0 exact (default), -1 exact or next smaller, 1 exact or next
  larger (no sort order assumed), 2 wildcard. search_mode: 1 first to last
  (default), -1 last to first. Excel's 2 and -2 binary-search sorted data;
  here they scan the same way as 1 and -1, which gives the same answer.
  Any other mode is `:error`, which the engine answers as #VALUE!.
  """

  @doc "XMATCH's signature, in the shape of `Engine.function_specs/0`."
  @spec function_specs() :: [map()]
  def function_specs do
    args =
      Enum.map(~w(search_key lookup_range), &%{name: &1, optional: false, variadic: false}) ++
        Enum.map(~w(match_mode search_mode), &%{name: &1, optional: true, variadic: false})

    [%{name: "XMATCH", args: args, doc: "Returns the position of a matching item in a range."}]
  end

  @doc """
  Read `[match_mode, search_mode]` from their argument ASTs (either may be
  missing or `:omitted`). `number` evaluates an AST to a number or an error.
  """
  @spec modes([term()], (term() -> term())) :: {:ok, integer(), integer()} | :error | term()
  def modes(asts, number) do
    with {:ok, match} <- mode(Enum.at(asts, 0), 0, [-1, 0, 1, 2], number),
         {:ok, search} <- mode(Enum.at(asts, 1), 1, [-2, -1, 1, 2], number) do
      {:ok, match, search}
    end
  end

  defp mode(ast, default, _allowed, _number) when ast in [nil, :omitted], do: {:ok, default}

  defp mode(ast, _default, allowed, number) do
    case number.(ast) do
      {:error, _} = e -> e
      n -> if trunc(n) in allowed, do: {:ok, trunc(n)}, else: :error
    end
  end

  @doc "The coordinate of the hit in `cells`, or nil."
  @spec find(term(), integer(), integer(), [{integer(), term()}], map()) :: integer() | nil
  def find(key, match, search, cells, %{eq: eq, wild: wild, order: order}) do
    cells = if search < 0, do: Enum.reverse(cells), else: cells

    case match do
      0 -> first(cells, &eq.(&1, key))
      2 -> wild.(key, cells)
      -1 -> nearest(cells, &(order.(&1, key) in [:lt, :eq]), :gt, order)
      1 -> nearest(cells, &(order.(&1, key) in [:gt, :eq]), :lt, order)
    end
  end

  defp first(cells, hit?) do
    case Enum.find(cells, fn {_coord, cell} -> hit?.(cell) end) do
      {coord, _cell} -> coord
      nil -> nil
    end
  end

  # The qualifying cell whose value sits closest to the key: mode -1 keeps the
  # LARGEST cell <= key (better = :gt), mode 1 the SMALLEST cell >= key
  # (better = :lt). A tie keeps the first one met in search order, so
  # search_mode -1 answers the last. Cross-type cells never qualify (order is
  # :mismatch), so every candidate compares with every other.
  defp nearest(cells, qualifies?, better, order) do
    cells
    |> Enum.filter(fn {_coord, cell} -> qualifies?.(cell) end)
    |> Enum.reduce(nil, fn {coord, cell}, best ->
      case best do
        nil -> {coord, cell}
        {_bc, bcell} -> if order.(cell, bcell) == better, do: {coord, cell}, else: best
      end
    end)
    |> case do
      nil -> nil
      {coord, _cell} -> coord
    end
  end
end
