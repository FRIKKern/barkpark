defmodule Barkpark.Plugins.Sheets.TextSplit do
  @moduledoc """
  Excel's `TEXTBEFORE`, `TEXTAFTER` and `TEXTSPLIT`, kept out of the engine.

  A negative instance counts from the end; `match_mode` 1 ignores case;
  `match_end` 1 counts the text's end (start, counting back) as a delimiter.
  No match is `if_not_found`, else `#N/A`. Instance 0 or past the text is
  `#VALUE!`. `TEXTSPLIT` spills like `SEQUENCE`, short rows padded with
  `pad_with` (else `#N/A`); no delimiter or nothing left is `#VALUE!`. A
  delimiter may be an array (`{",",";"}`); the longest match wins.
  """

  import Barkpark.Plugins.Sheets.FnSpec

  @value {:error, "#VALUE!"}
  @na {:error, "#N/A"}
  @num {:error, "#NUM!"}
  @array_cap 100_000

  @doc "The signatures `Engine.function_specs/0` lists for these functions."
  def specs do
    cut = [farg("text"), farg("delimiter"), fopt("instance_num"), fopt("match_mode")]
    cut = cut ++ [fopt("match_end"), fopt("if_not_found")]

    [
      fspec("TEXTBEFORE", cut, "Returns the text before a delimiter."),
      fspec("TEXTAFTER", cut, "Returns the text after a delimiter."),
      fspec(
        "TEXTSPLIT",
        [farg("text"), farg("col_delimiter"), fopt("row_delimiter")] ++
          [fopt("ignore_empty"), fopt("match_mode"), fopt("pad_with")],
        "Splits text at delimiters into rows and columns that spill."
      )
    ]
  end

  @doc "One call; `ev`/`txt` are the engine's value and text evaluators."
  def call(name, [text_ast, delim_ast | opt], ctx, ev, txt)
      when name in ["TEXTBEFORE", "TEXTAFTER"] and length(opt) <= 4 do
    [n_ast, mode_ast, end_ast, nf_ast] = fill(opt)

    with t when is_binary(t) <- txt.(text_ast, ctx),
         {:ok, delims} <- delimiters(delim_ast, ctx, ev, txt),
         {:ok, n} <- number(n_ast, 1, ctx, ev),
         {:ok, fold?} <- match_mode(mode_ast, ctx, ev),
         {:ok, at_end} <- number(end_ast, 0, ctx, ev) do
      side = if name == "TEXTBEFORE", do: :before, else: :after

      case cut(side, t, delims, n, fold?, at_end != 0) do
        :not_found when nf_ast == nil -> @na
        :not_found -> scalar(ev.(nf_ast, ctx))
        found -> found
      end
    end
  end

  def call("TEXTSPLIT", [text_ast, col_ast | opt], ctx, ev, txt) when length(opt) <= 4 do
    [row_ast, ignore_ast, mode_ast, pad_ast] = fill(opt)

    with t when is_binary(t) <- txt.(text_ast, ctx),
         {:ok, cols} <- delimiters(col_ast, ctx, ev, txt),
         {:ok, rows} <- delimiters(row_ast, ctx, ev, txt),
         {:ok, ignore} <- number(ignore_ast, 0, ctx, ev),
         {:ok, fold?} <- match_mode(mode_ast, ctx, ev) do
      pad = if pad_ast == nil, do: @na, else: scalar(ev.(pad_ast, ctx))

      t |> split(cols, rows, ignore != 0, fold?) |> pad_grid(pad)
    end
  end

  def call(_name, _args, _ctx, _ev, _txt), do: @value

  defp cut(side, text, delims, n, fold?, at_end?) do
    g = String.graphemes(text)
    len = length(g)

    if n == 0 or abs(n) > len do
      @value
    else
      marks = g |> marks(delims, fold?) |> with_end(at_end?, n, len)
      idx = if n > 0, do: n - 1, else: length(marks) + n

      case idx >= 0 && Enum.at(marks, idx) do
        {pos, _k} when side == :before -> g |> Enum.take(pos) |> Enum.join()
        {pos, k} -> g |> Enum.drop(pos + k) |> Enum.join()
        _ -> :not_found
      end
    end
  end

  # Rows at `rows`, then each row at `cols`: a ragged grid, or [] for #VALUE!.
  defp split(text, cols, rows, ignore?, fold?) do
    cols = needles(cols, fold?)
    rows = needles(rows, fold?)

    if cols == [] and rows == [] do
      []
    else
      text
      |> pieces(rows, fold?)
      |> drop_empty(ignore?)
      |> Enum.map(&(&1 |> pieces(cols, fold?) |> drop_empty(ignore?)))
      |> Enum.reject(&(&1 == []))
    end
  end

  # Matches as {grapheme offset, length}; an empty delimiter matches everywhere.
  defp marks(g, delims, fold?) do
    case needles(delims, fold?) do
      [] -> for i <- 0..length(g), do: {i, 0}
      ns -> g |> fold(fold?) |> scan(ns, 0, [])
    end
  end

  defp with_end(marks, false, _n, _len), do: marks
  defp with_end(marks, true, n, len) when n > 0, do: marks ++ [{len, 0}]
  defp with_end(marks, true, _n, _len), do: [{0, 0} | marks]

  defp pieces(text, [], _fold?), do: [text]

  defp pieces(text, needles, fold?) do
    g = String.graphemes(text)
    g |> fold(fold?) |> scan(needles, 0, []) |> slice(g)
  end

  defp slice(marks, g) do
    {done, rest, _at} =
      Enum.reduce(marks, {[], g, 0}, fn {pos, k}, {done, rest, at} ->
        {piece, rest} = Enum.split(rest, pos - at)
        {[Enum.join(piece) | done], Enum.drop(rest, k), pos + k}
      end)

    Enum.reverse([Enum.join(rest) | done])
  end

  defp scan([], _needles, _i, acc), do: Enum.reverse(acc)

  defp scan([_ | tail] = hay, needles, i, acc) do
    case needles |> Enum.find(&prefix?(hay, &1)) |> length_or_nil() do
      nil -> scan(tail, needles, i + 1, acc)
      k -> scan(Enum.drop(hay, k), needles, i + k, [{i, k} | acc])
    end
  end

  defp length_or_nil(nil), do: nil
  defp length_or_nil(needle), do: length(needle)

  defp prefix?(_hay, []), do: true
  defp prefix?([x | hay], [x | needle]), do: prefix?(hay, needle)
  defp prefix?(_hay, _needle), do: false

  # Delimiters as grapheme lists, empty ones dropped, longest first.
  defp needles(delims, fold?) do
    delims
    |> Enum.map(&(&1 |> String.graphemes() |> fold(fold?)))
    |> Enum.reject(&(&1 == []))
    |> Enum.uniq()
    |> Enum.sort_by(&length/1, :desc)
  end

  # Case folding per grapheme, so text and delimiter fold the same way.
  defp fold(g, false), do: g
  defp fold(g, true), do: Enum.map(g, &String.downcase/1)

  defp drop_empty(pieces, false), do: pieces
  defp drop_empty(pieces, true), do: Enum.reject(pieces, &(&1 == ""))

  defp pad_grid([], _pad), do: @value

  defp pad_grid(grid, pad) do
    width = grid |> Enum.map(&length/1) |> Enum.max()

    if length(grid) * width > @array_cap do
      @num
    else
      {:array, Enum.map(grid, &(&1 ++ List.duplicate(pad, width - length(&1))))}
    end
  end

  defp fill(opt), do: opt ++ List.duplicate(nil, 4 - length(opt))

  defp delimiters(nil, _ctx, _ev, _txt), do: {:ok, []}

  defp delimiters(ast, ctx, ev, txt) do
    case ev.(ast, ctx) do
      {:array, rows} ->
        if Enum.all?(List.flatten(rows), &is_binary/1),
          do: {:ok, List.flatten(rows)},
          else: @value

      _ ->
        with t when is_binary(t) <- txt.(ast, ctx), do: {:ok, [t]}
    end
  end

  defp match_mode(ast, ctx, ev) do
    with {:ok, m} <- number(ast, 0, ctx, ev), do: if(m in [0, 1], do: {:ok, m == 1}, else: @value)
  end

  # Omitted takes the default; blank is 0, TRUE/FALSE 1/0, a fraction truncates.
  defp number(nil, default, _ctx, _ev), do: {:ok, default}

  defp number(ast, _default, ctx, ev) do
    case scalar(ev.(ast, ctx)) do
      n when is_number(n) -> {:ok, trunc(n)}
      :blank -> {:ok, 0}
      true -> {:ok, 1}
      false -> {:ok, 0}
      {:error, _} = e -> e
      _ -> @value
    end
  end

  defp scalar({:array, [[v | _] | _]}), do: v
  defp scalar({:array, _}), do: @value
  defp scalar(v), do: v
end
