defmodule Barkpark.Plugins.Sheets.XLookup do
  @moduledoc """
  The mode arguments and signatures of XLOOKUP and XMATCH, kept out of the engine.

  `match_mode`: 0 exact (default), -1 exact or next smaller, 1 exact or next
  larger (nearest neighbours over UNSORTED data), 2 wildcard. `search_mode`:
  1 first to last (default), -1 last to first, so duplicate keys answer the
  last match; 2 and -2 are Excel's binary searches over sorted data, scanned
  here first to last, which gives the same answer on sorted data. An omitted
  argument (`XLOOKUP(k,A:A,B:B,,0,-1)`) takes its default; any other value
  outside its list is #VALUE!.
  """

  @doc "Signatures for the two functions, in the shape of `Engine.function_specs/0`."
  @spec function_specs() :: [map()]
  def function_specs do
    [
      spec(
        "XLOOKUP",
        ~w(search_key lookup_range result_range),
        ~w(missing_value match_mode search_mode),
        "Searches a range and returns a matching result."
      ),
      spec(
        "XMATCH",
        ~w(search_key lookup_range),
        ~w(match_mode search_mode),
        "Returns the position of a matching value in a range."
      )
    ]
  end

  defp spec(name, required, optional, doc) do
    args =
      Enum.map(required, &%{name: &1, optional: false, variadic: false}) ++
        Enum.map(optional, &%{name: &1, optional: true, variadic: false})

    %{name: name, args: args, doc: doc}
  end

  @doc """
  `{:ok, match_mode, search_mode}` from the optional `[match_mode, search_mode]`
  argument ASTs; `number` evaluates an AST to a number or an `{:error, _}`,
  which passes through. A mode outside its list is `:error` (#VALUE!).
  """
  @spec modes([term()], (term() -> term())) :: {:ok, integer(), integer()} | term()
  def modes(mode_asts, number) when length(mode_asts) <= 2 do
    [match_ast, search_ast] = mode_asts ++ List.duplicate(:omitted, 2 - length(mode_asts))

    with {:ok, match} <- mode(match_ast, 0, [-1, 0, 1, 2], number),
         {:ok, search} <- mode(search_ast, 1, [-2, -1, 1, 2], number) do
      {:ok, match, search}
    end
  end

  defp mode(:omitted, default, _allowed, _number), do: {:ok, default}

  defp mode(ast, _default, allowed, number) do
    case number.(ast) do
      {:error, _} = e -> e
      n -> if trunc(n) in allowed, do: {:ok, trunc(n)}, else: :error
    end
  end

  @doc "The lookup cells in the order search_mode scans them: last first for -1."
  @spec scan_order(list(), integer()) :: list()
  def scan_order(cells, -1), do: Enum.reverse(cells)
  def scan_order(cells, _search_mode), do: cells
end
