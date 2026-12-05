defmodule Barkpark.Plugins.Sheets.TextSplit do
  @moduledoc """
  `TEXTBEFORE`, `TEXTAFTER` and `TEXTSPLIT` with Excel's semantics, kept out of
  the engine. The engine evaluates every argument and hands the values over
  with its own text coercion; the answer is an engine value: a string, an
  `{:error, code}`, or an `{:array, rows}` that a formula cell spills.

    * `TEXTBEFORE(text, delimiter, [instance_num], [match_mode], [match_end],
      [if_not_found])` / `TEXTAFTER(…)` — the text before / after the
      `instance_num`-th delimiter (default 1; a negative number counts from the
      end). `match_mode` 1 ignores case. `match_end` 1 treats the end of the
      text (the start, for a negative instance) as a delimiter. No match
      answers `if_not_found`, else `#N/A`. An `instance_num` of 0 or longer
      than the text is `#VALUE!`. An empty delimiter matches at every
      character boundary.
    * `TEXTSPLIT(text, col_delimiter, [row_delimiter], [ignore_empty],
      [match_mode], [pad_with])` — splits into rows, then each row into
      columns, and spills the grid. `ignore_empty` drops empty pieces; a short
      row pads with `pad_with`, else `#N/A`. No delimiter at all is `#VALUE!`.

  A delimiter may be an array literal (`{",",";"}`): any of them matches, the
  longest first.
  """

  # The engine's SEQUENCE bound: a grid bigger than this is #NUM!.
  @array_cap 100_000
  @na {:error, "#N/A"}
  @value {:error, "#VALUE!"}

  @doc "Specs for the three functions, in `Engine.function_specs/0`'s shape."
  @spec function_specs() :: [map()]
  def function_specs do
    around = ~w(instance_num match_mode match_end if_not_found)
    split = ~w(row_delimiter ignore_empty match_mode pad_with)

    [
      spec("TEXTBEFORE", ~w(text delimiter), around, "Returns the text before a delimiter."),
      spec("TEXTAFTER", ~w(text delimiter), around, "Returns the text after a delimiter."),
      spec("TEXTSPLIT", ~w(text col_delimiter), split, "Splits text into rows and columns.")
    ]
  end

  defp spec(name, required, optional, doc) do
    args =
      Enum.map(required, &%{name: &1, optional: false, variadic: false}) ++
        Enum.map(optional, &%{name: &1, optional: true, variadic: false})

    %{name: name, args: args, doc: doc}
  end

  @doc "Answer one call from its evaluated `args` and the engine's `to_text`."
  @spec call(String.t(), [term()], (term() -> String.t())) :: term()
  def call(name, [text, delim | opts], to_text)
      when name in ~w(TEXTBEFORE TEXTAFTER) and length(opts) <= 4 do
    [n, mode, at_end, if_not_found] = opts ++ Enum.drop([1, 0, 0, @na], length(opts))

    with {:ok, text} <- text_arg(text, to_text),
         {:ok, delims} <- delims_arg(delim, to_text),
         {:ok, n} <- int_arg(n),
         {:ok, ci} <- flag_arg(mode),
         {:ok, at_end} <- flag_arg(at_end) do
      if n == 0 or abs(n) > String.length(text) do
        @value
      else
        hit =
          text |> hits(pattern(delims, ci), n, at_end) |> Enum.at(if n > 0, do: n - 1, else: n)

        cut(name, text, hit, scalar(if_not_found))
      end
    end
  end

  def call("TEXTSPLIT", [text, col | opts], to_text) when length(opts) <= 4 do
    [row, ignore, mode, pad_with] = opts ++ Enum.drop([:blank, false, 0, @na], length(opts))

    with {:ok, text} <- text_arg(text, to_text),
         {:ok, cols} <- delims_arg(col, to_text),
         {:ok, rows} <- delims_arg(row, to_text),
         {:ok, ignore} <- truth_arg(ignore),
         {:ok, ci} <- flag_arg(mode) do
      cols = Enum.reject(cols, &(&1 == ""))
      rows = Enum.reject(rows, &(&1 == ""))

      if cols == [] and rows == [],
        do: @value,
        else: split(text, pattern(cols, ci), pattern(rows, ci), ignore, scalar(pad_with))
    end
  end

  def call(_name, _args, _to_text), do: @value

  # Every match as {byte_offset, byte_length}. With match_end the text's end
  # (forward) or start (backward) counts as one more delimiter.
  defp hits(text, re, n, at_end) do
    found = re |> Regex.scan(text, return: :index) |> Enum.map(&hd/1)

    cond do
      not at_end -> found
      n > 0 -> found ++ [{byte_size(text), 0}]
      true -> [{0, 0} | found]
    end
  end

  defp cut(_name, _text, nil, if_not_found), do: if_not_found
  defp cut("TEXTBEFORE", text, {at, _len}, _), do: binary_part(text, 0, at)

  defp cut("TEXTAFTER", text, {at, len}, _),
    do: binary_part(text, at + len, byte_size(text) - at - len)

  defp split(text, col_re, row_re, ignore, pad_with) do
    grid =
      text
      |> pieces(row_re, ignore)
      |> Enum.map(&pieces(&1, col_re, ignore))
      |> Enum.reject(&(&1 == []))

    width = grid |> Enum.map(&length/1) |> Enum.max(fn -> 0 end)

    if length(grid) * width > @array_cap,
      do: {:error, "#NUM!"},
      else: {:array, Enum.map(grid, &(&1 ++ List.duplicate(pad_with, width - length(&1))))}
  end

  defp pieces(text, nil, _ignore), do: [text]

  defp pieces(text, re, ignore) do
    parts = Regex.split(re, text)
    if ignore, do: Enum.reject(parts, &(&1 == "")), else: parts
  end

  # One alternation over the escaped delimiters, longest first, so ", " wins
  # over ",". The "u" flag keeps offsets on character boundaries.
  defp pattern([], _ci), do: nil

  defp pattern(delims, ci) do
    delims
    |> Enum.uniq()
    |> Enum.sort_by(&(-byte_size(&1)))
    |> Enum.map_join("|", &Regex.escape/1)
    |> Regex.compile!(if(ci, do: "iu", else: "u"))
  end

  # An array argument in a scalar slot reads its top-left, as everywhere else.
  defp scalar({:array, [[v | _] | _]}), do: v
  defp scalar({:array, _}), do: :blank
  defp scalar(v), do: v

  defp text_arg(v, to_text) do
    case scalar(v) do
      {:error, _} = e -> e
      s -> if String.valid?(t = to_text.(s)), do: {:ok, t}, else: @value
    end
  end

  # A delimiter is one value or every element of an array literal.
  defp delims_arg(v, to_text) do
    values = if match?({:array, _}, v), do: List.flatten(elem(v, 1)), else: [v]

    case Enum.find(values, &match?({:error, _}, &1)) do
      nil -> {:ok, Enum.map(values, to_text)}
      e -> e
    end
  end

  defp int_arg(v) do
    case scalar(v) do
      {:error, _} = e -> e
      :blank -> {:ok, 0}
      b when is_boolean(b) -> {:ok, if(b, do: 1, else: 0)}
      n when is_number(n) -> {:ok, trunc(n)}
      _ -> @value
    end
  end

  # match_mode / match_end: 0 or 1, nothing else.
  defp flag_arg(v) do
    case int_arg(v) do
      {:ok, 0} -> {:ok, false}
      {:ok, 1} -> {:ok, true}
      {:ok, _} -> @value
      e -> e
    end
  end

  # ignore_empty: any nonzero number or TRUE.
  defp truth_arg(v) do
    case int_arg(v) do
      {:ok, n} -> {:ok, n != 0}
      e -> e
    end
  end
end
