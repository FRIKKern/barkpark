defmodule Barkpark.Content.PortableText.Halves do
  @moduledoc """
  Which stored paragraph was split by Enter, for
  `Barkpark.Content.PortableTextPairing` (task-1d3ebe3d1a3d910a).

  Enter inside a word leaves two paragraphs that may each share too few whole
  words with the stored one. Two new paragraphs in a row are that one when the
  first begins as it begins and the second ends as it ends. The first takes its
  place; the second is new. What two texts have in common is counted in whole
  letters: `ø` and `å` begin with the same byte and have nothing in common.
  """

  # New × stored paragraphs looked at, and pairs of them read to the end, at
  # most in one save. Past it a split paragraph is new, as it was before.
  @max_cells 10_000
  @max_read 100

  @doc """
  `%{position => stored index}`: for each stored block of `left`, in order, the
  first of two halves in `rebuilt` (`[{position, block}]`). The second is the
  next block, or the last one in a row (Enter pressed more than once).
  """
  @spec pairs([{integer(), map()}], [{integer(), map()}]) :: %{integer() => integer()}
  def pairs(rebuilt, left) do
    if length(rebuilt) * length(left) <= @max_cells,
      do: rebuilt |> rows() |> split(left, @max_read, %{}),
      else: %{}
  end

  # `{position, block, next block, {position, block} of the last one in the
  # row}` of every block with one right after it.
  defp rows(rebuilt) do
    rebuilt
    |> Enum.reverse()
    |> Enum.reduce({[], nil, nil}, fn
      {p, block}, {rows, {q, next}, last} when q == p + 1 ->
        {[{p, block, next, last} | rows], {p, block}, last}

      {p, block}, {rows, _next, _last} ->
        {rows, {p, block}, {p, block}}
    end)
    |> elem(0)
  end

  defp split([_ | _] = rows, [{j, stored} | left], reads, found) when reads > 0 do
    whole = text(stored)

    case whole != "" and first_half(rows, whole, String.first(whole), reads) do
      {p, upto, reads} ->
        rows
        |> Enum.drop_while(&(elem(&1, 0) <= upto))
        |> split(left, reads, Map.put(found, p, j))

      reads when is_integer(reads) ->
        split(rows, left, reads, found)

      false ->
        split(rows, left, reads, found)
    end
  end

  defp split(_rows, _left, _reads, found), do: found

  # `{position, last position used, reads left}`, or the reads left.
  defp first_half([{p, block, next, {last_p, last}} | rows], whole, letter, reads)
       when reads > 0 do
    if begins?(block, letter) do
      first = text(block)

      cond do
        halves?(first, text(next), whole) -> {p, p + 1, reads - 1}
        last_p > p + 1 and halves?(first, text(last), whole) -> {p, last_p, reads - 1}
        true -> first_half(rows, whole, letter, reads - 1)
      end
    else
      first_half(rows, whole, letter, reads)
    end
  end

  defp first_half(_rows, _whole, _letter, reads), do: reads

  # Whether a block can begin with `letter`: asked of its first words alone, so
  # most blocks are not read. A space is let through for `text/1` to judge.
  defp begins?(%{"children" => [%{"text" => text} | _]}, letter) when is_binary(text),
    do: String.starts_with?(text, [letter, " ", "\u00A0", "\n"]) or text == ""

  defp begins?(_block, _letter), do: true

  # As the pairing's own measure (`score/2`), in characters: what the two have
  # of the stored block's start and end, against the length of all three.
  defp halves?(first, last, whole) do
    start = common_start(first, whole)
    finish = common_end(last, whole)
    both = min(start + finish, byte_size(whole))
    start > 0 and finish > 0 and 4 * both >= byte_size(first) + byte_size(last) + byte_size(whole)
  end

  @doc "A block's text as one string, each inline object in it a character."
  @spec text(map()) :: String.t()
  def text(%{"children" => children}) when is_list(children) do
    children
    |> Enum.map_join(fn
      %{"text" => text} when is_binary(text) -> text
      _child -> "\uFFFC"
    end)
    |> String.replace("\u00A0", " ")
    |> String.trim()
  end

  def text(_block), do: ""

  @doc "How much two texts begin with in common, in bytes, whole letters only."
  @spec common_start(String.t(), String.t()) :: non_neg_integer()
  def common_start(a, b), do: whole_start(a, b, :binary.longest_common_prefix([a, b]))

  defp whole_start(_a, _b, 0), do: 0

  defp whole_start(a, b, n),
    do: if(letter_ends?(a, n) and letter_ends?(b, n), do: n, else: whole_start(a, b, n - 1))

  @doc "How much two texts end with in common, in bytes, whole letters only."
  @spec common_end(String.t(), String.t()) :: non_neg_integer()
  def common_end(a, b), do: whole_end(a, b, :binary.longest_common_suffix([a, b]))

  defp whole_end(_a, _b, 0), do: 0

  defp whole_end(a, b, n) do
    if letter_ends?(a, byte_size(a) - n) and letter_ends?(b, byte_size(b) - n),
      do: n,
      else: whole_end(a, b, n - 1)
  end

  # Whether a letter with all its accents ends at byte `n`: what follows starts a
  # character, and one that is not a mark on, or joined to, the one before.
  defp letter_ends?(text, n) when n == 0 or n == byte_size(text), do: true

  defp letter_ends?(text, n) do
    case text do
      <<_::binary-size(n), byte, _::binary>> when byte < 0x80 ->
        :binary.at(text, n - 1) < 0x80 or not String.ends_with?(binary_part(text, 0, n), "\u200D")

      <<head::binary-size(n), char::utf8, _::binary>> ->
        not String.ends_with?(head, "\u200D") and String.length("a" <> <<char::utf8>>) == 2

      _inside_a_character ->
        false
    end
  end
end
