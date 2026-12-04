defmodule Barkpark.Plugins.Sheets.TextSplit do
  @moduledoc """
  The string cutting behind the Sheets formulas `TEXTBEFORE`, `TEXTAFTER` and
  `TEXTSPLIT`. Plain strings and delimiter lists in, plain results out: the
  engine owns argument evaluation, error values, padding and the spill.

  Several delimiters match as alternatives, the longest first at any one
  position. Cuts use the byte offsets `Regex` reports, so a cut never lands
  inside a multi-byte character.
  """

  @type cut :: {:ok, String.t()} | :not_found | :bad_instance

  @doc """
  The text before (`:before`) or after (`:after`) the `n`th delimiter match. A
  negative `n` counts from the end. With `match_end?`, the end of the text (the
  start, for a negative `n`) counts as one more match. `n` of 0, or past the
  text's length, is `:bad_instance` (Excel's `#VALUE!`).

  An empty delimiter matches at once: `:before` gives `""` from the front and
  the whole text from the back; `:after` the reverse (Excel).
  """
  @spec cut(:before | :after, String.t(), [String.t()], integer(), boolean(), boolean()) :: cut
  def cut(side, text, delims, n, ci?, match_end?) do
    cond do
      n == 0 or abs(n) > max(String.length(text), 1) ->
        :bad_instance

      Enum.all?(delims, &(&1 == "")) ->
        {:ok, empty_delimiter(side, n > 0, text)}

      true ->
        ms = matches(text, delims, ci?)
        count = length(ms)
        idx = if n > 0, do: n - 1, else: count + n

        cond do
          idx >= 0 and idx < count -> {:ok, slice(side, text, Enum.at(ms, idx))}
          match_end? and n > 0 and idx == count -> {:ok, if(side == :before, do: text, else: "")}
          match_end? and n < 0 and idx == -1 -> {:ok, if(side == :before, do: "", else: text)}
          true -> :not_found
        end
    end
  end

  @doc """
  `text` cut into rows by `row_delims`, then each row into cells by
  `col_delims`. An empty delimiter list leaves that axis uncut. With
  `ignore_empty?`, empty cells are dropped and so are rows left with none. Rows
  may be ragged; the caller pads them.
  """
  @spec split(String.t(), [String.t()], [String.t()], boolean(), boolean()) :: [[String.t()]]
  def split(text, col_delims, row_delims, ignore_empty?, ci?) do
    rows =
      text
      |> pieces(row_delims, ci?)
      |> Enum.map(&pieces(&1, col_delims, ci?))

    if ignore_empty? do
      rows |> Enum.map(fn row -> Enum.reject(row, &(&1 == "")) end) |> Enum.reject(&(&1 == []))
    else
      rows
    end
  end

  defp pieces(text, delims, ci?) do
    case Enum.reject(delims, &(&1 == "")) do
      [] -> [text]
      ds -> Regex.split(regex(ds, ci?), text)
    end
  end

  defp matches(text, delims, ci?) do
    regex(Enum.reject(delims, &(&1 == "")), ci?)
    |> Regex.scan(text, return: :index)
    |> Enum.map(fn [m] -> m end)
  end

  defp regex(delims, ci?) do
    delims
    |> Enum.uniq()
    |> Enum.sort_by(&(-byte_size(&1)))
    |> Enum.map_join("|", &Regex.escape/1)
    |> Regex.compile!(if(ci?, do: "iu", else: "u"))
  end

  defp empty_delimiter(:before, true, _text), do: ""
  defp empty_delimiter(:after, false, _text), do: ""
  defp empty_delimiter(_side, _front?, text), do: text

  defp slice(:before, text, {start, _len}), do: binary_part(text, 0, start)

  defp slice(:after, text, {start, len}),
    do: binary_part(text, start + len, byte_size(text) - start - len)
end
