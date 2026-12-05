defmodule Barkpark.Plugins.Sheets.TextSplit do
  @moduledoc """
  TEXTBEFORE, TEXTAFTER and TEXTSPLIT with Excel's rules, kept out of the engine.

  The engine passes the argument ASTs and three evaluators bound to the formula:
  `value`, `text` (scalar text) and `number` (scalar number). A negative
  `instance_num` counts from the end; 0 or past the text's length is #VALUE!;
  `match_mode` 1 ignores case; `match_end` 1 counts the text's end (its start,
  from the end) as a delimiter; no match is `if_not_found`, else #N/A.
  TEXTSPLIT returns an `{:array, rows}` that spills like SEQUENCE, short rows
  padded with `pad_with`, else #N/A. A delimiter may be an array literal.
  """

  # The engine's own cap on a generated array (its @array_cap).
  @array_cap 100_000

  @doc "Signatures for the three functions, in the shape of `Engine.function_specs/0`."
  @spec function_specs() :: [map()]
  def function_specs do
    [
      spec(
        "TEXTBEFORE",
        ~w(text delimiter),
        ~w(instance_num match_mode match_end if_not_found),
        "Returns the text before a delimiter."
      ),
      spec(
        "TEXTAFTER",
        ~w(text delimiter),
        ~w(instance_num match_mode match_end if_not_found),
        "Returns the text after a delimiter."
      ),
      spec(
        "TEXTSPLIT",
        ~w(text col_delimiter),
        ~w(row_delimiter ignore_empty match_mode pad_with),
        "Splits text into columns and rows by delimiters."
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
  Evaluate one call. `value`, `text` and `number` each take an argument AST.
  A wrong argument count is #VALUE!, as the engine answers any other function.
  """
  @spec call(String.t(), [term()], (term() -> term()), (term() -> term()), (term() -> term())) ::
          term()
  def call(name, [text_ast, delim_ast | opts], value, text, number)
      when name in ["TEXTBEFORE", "TEXTAFTER"] and length(opts) <= 4 do
    [inst_ast, mode_ast, end_ast, nf_ast] = fill(opts, 4)

    with t when is_binary(t) <- text.(text_ast),
         {:ok, delims} <- delimiters(delim_ast, text),
         {:ok, n} <- int_arg(inst_ast, number),
         {:ok, ci?} <- flag(mode_ast, value),
         {:ok, end?} <- flag(end_ast, value) do
      not_found = fn -> if nf_ast, do: value.(nf_ast), else: {:error, "#N/A"} end
      before_after(name, t, delims, n, ci?, end?, not_found)
    end
  end

  def call("TEXTSPLIT", [text_ast, col_ast | opts], value, text, _number)
      when length(opts) <= 4 do
    [row_ast, skip_ast, mode_ast, pad_ast] = fill(opts, 4)

    with t when is_binary(t) <- text.(text_ast),
         {:ok, cols} <- delimiters(col_ast, text),
         {:ok, rows} <- if(row_ast, do: delimiters(row_ast, text), else: {:ok, []}),
         {:ok, skip?} <- flag(skip_ast, value),
         {:ok, ci?} <- flag(mode_ast, value) do
      pad = fn -> if pad_ast, do: scalar(value.(pad_ast)), else: {:error, "#N/A"} end

      t
      |> split(rows, ci?, skip?)
      |> Enum.map(&split(&1, cols, ci?, skip?))
      |> grid(pad)
    end
  end

  def call(_name, _args, _value, _text, _number), do: {:error, "#VALUE!"}

  defp before_after(name, t, delims, n, ci?, end?, not_found) do
    if n == 0 or abs(n) > String.length(t) do
      {:error, "#VALUE!"}
    else
      ms = matches(t, delims, ci?)

      ms =
        cond do
          not end? -> ms
          n > 0 -> ms ++ [{byte_size(t), 0}]
          true -> [{0, 0} | ms]
        end

      case Enum.at(ms, if(n > 0, do: n - 1, else: n)) do
        nil -> not_found.()
        {at, _len} when name == "TEXTBEFORE" -> binary_part(t, 0, at)
        {at, len} -> binary_part(t, at + len, byte_size(t) - at - len)
      end
    end
  end

  # Cut `s` at every match of a non-empty delimiter; with none, `s` is whole.
  defp split(s, delims, ci?, skip?) do
    parts =
      case Enum.reject(delims, &(&1 == "")) do
        [] -> [s]
        ds -> cut(s, matches(s, ds, ci?))
      end

    if skip?, do: Enum.reject(parts, &(&1 == "")), else: parts
  end

  defp cut(s, ms) do
    {parts, from} =
      Enum.map_reduce(ms, 0, fn {at, len}, from -> {binary_part(s, from, at - from), at + len} end)

    parts ++ [binary_part(s, from, byte_size(s) - from)]
  end

  defp grid(rows, pad) do
    width = rows |> Enum.map(&length/1) |> Enum.max(fn -> 0 end)

    cond do
      width == 0 ->
        {:error, "#VALUE!"}

      width * length(rows) > @array_cap ->
        {:error, "#NUM!"}

      true ->
        p = if Enum.any?(rows, &(length(&1) < width)), do: pad.()
        {:array, Enum.map(rows, &(&1 ++ List.duplicate(p, width - length(&1))))}
    end
  end

  # Byte-indexed, non-overlapping matches of any delimiter, left to right. The
  # longest delimiter wins where two start at the same place.
  defp matches(t, delims, ci?) do
    pattern =
      delims
      |> Enum.uniq()
      |> Enum.sort_by(&(-byte_size(&1)))
      |> Enum.map_join("|", &Regex.escape/1)

    pattern
    |> Regex.compile!(if(ci?, do: "iu", else: "u"))
    |> Regex.scan(t, return: :index)
    |> Enum.map(&hd/1)
  end

  defp delimiters({:array_lit, rows}, text), do: rows |> List.flatten() |> texts(text)
  defp delimiters(ast, text), do: texts([ast], text)

  defp texts(asts, text) do
    Enum.reduce_while(asts, {:ok, []}, fn ast, {:ok, acc} ->
      case text.(ast) do
        s when is_binary(s) -> {:cont, {:ok, [s | acc]}}
        e -> {:halt, e}
      end
    end)
  end

  defp int_arg(nil, _number), do: {:ok, 1}

  defp int_arg(ast, number) do
    case number.(ast) do
      n when is_number(n) -> {:ok, trunc(n)}
      e -> e
    end
  end

  # A 0/1 switch read the way IF reads a condition.
  defp flag(nil, _value), do: {:ok, false}

  defp flag(ast, value) do
    case scalar(value.(ast)) do
      {:error, _} = e -> e
      b when is_boolean(b) -> {:ok, b}
      n when is_number(n) -> {:ok, n != 0}
      :blank -> {:ok, false}
      _ -> {:error, "#VALUE!"}
    end
  end

  defp scalar({:array, [[v | _] | _]}), do: v
  defp scalar(v), do: v

  defp fill(opts, n), do: opts ++ List.duplicate(nil, n - length(opts))
end
