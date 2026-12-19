defmodule Barkpark.PortableDoc.FromMarkdown.TextWork do
  @moduledoc """
  The work a Markdown import does, counted from the text alone, before
  anything is parsed. `@portable-doc/text` counts the same way
  (`import-work.js`), and both cut at the same line: the shared cases are
  portable-doc's `fixtures/text-work/work-cases.json`, copied into
  `test/support/fixtures/portable-doc-text-work/` by
  `scripts/copy-portable-doc-cases.mjs`.

  The budget and the rules, in words, are stated once, in the pack:
  `priv/portable_doc/spec/text-work.rules.json` (`budget/0`, `rules/0`).
  A line nested D deep is read D + 1 times by a parser that re-reads each container's lines, so a
  line costs `(D + 1) * (2 + its bytes)`. Where the running sum passes the
  budget, `FromMarkdown` reads the lines before that line as a document and
  keeps every line from it as one plain paragraph.

  Barkpark has no line rule (portable-doc's `lineBytes`), so no line is
  "long" here and the fence rule, which only acts on a long line, never
  applies.
  """

  @pack Path.expand("../../../../priv/portable_doc/spec/text-work.rules.json", __DIR__)
  @external_resource @pack
  @spec_pack @pack |> File.read!() |> Jason.decode!()

  @budget Map.fetch!(@spec_pack, "budget")
  @rules Map.fetch!(@spec_pack, "rule")

  @doc "The work budget, shared with `@portable-doc/text` (`IMPORT_WORK.budget`)."
  @spec budget() :: pos_integer()
  def budget, do: @budget

  @doc "The shapes the count is checked against Earmark's own per-line work on."
  @spec disagreement_cases() :: [String.t()]
  def disagreement_cases, do: Map.fetch!(@spec_pack, "disagreementCases")

  @doc "The counting rules in words, as the pack states them."
  @spec rules() :: %{String.t() => String.t()}
  def rules, do: @rules

  @doc ~S'The text as lines: "\r\n" and a lone "\r" become "\n", NUL becomes U+FFFD, then split at "\n".'
  @spec lines(String.t()) :: [String.t()]
  def lines(markdown) when is_binary(markdown) do
    markdown
    |> String.replace(["\r\n", "\r"], "\n")
    |> String.replace(<<0>>, "\uFFFD")
    |> :binary.split("\n", [:global])
  end

  @doc """
  The text's count: `work` (the sum), `cut` (the first line, from 0, where
  the running sum passes `budget`, or nil) and `depths`, each line's depth.
  """
  @spec plan(String.t(), number()) :: %{
          work: non_neg_integer(),
          cut: non_neg_integer() | nil,
          depths: [non_neg_integer()]
        }
  def plan(markdown, budget \\ @budget) when is_binary(markdown) do
    {work, cut, _before, _after_blank, _n, depths} =
      markdown
      |> lines()
      |> Enum.reduce({0, nil, 0, true, 0, []}, fn line, {work, cut, before, after_blank, n, ds} ->
        blank? = blank?(line)

        d =
          cond do
            blank? -> before
            after_blank -> own_depth(line)
            true -> max(own_depth(line), before)
          end

        cost = (d + 1) * (2 + byte_size(line))
        cut = if cut == nil and work + cost > budget, do: n, else: cut
        {work + cost, cut, d, blank?, n + 1, [d | ds]}
      end)

    %{work: work, cut: cut, depths: Enum.reverse(depths)}
  end

  @doc "The first line (from 0) where the work passes `budget`, or nil."
  @spec cut(String.t(), number()) :: non_neg_integer() | nil
  def cut(markdown, budget \\ @budget), do: plan(markdown, budget).cut

  defp blank?(<<>>), do: true
  defp blank?(<<c, rest::binary>>) when c in [?\s, ?\t], do: blank?(rest)
  defp blank?(_), do: false

  @doc "A non-blank line's own depth: m + floor(w / 2) over its prefix (the \"markers\" rule)."
  @spec own_depth(String.t()) :: non_neg_integer()
  def own_depth(line), do: prefix(line, 0, 0, 0)

  # col: the column so far; m: markers; w: columns of spaces and tabs.
  defp prefix(<<?\s, rest::binary>>, col, m, w), do: prefix(rest, col + 1, m, w + 1)

  defp prefix(<<?\t, rest::binary>>, col, m, w) do
    width = 4 - rem(col, 4)
    prefix(rest, col + width, m, w + width)
  end

  defp prefix(<<?>, rest::binary>>, col, m, w), do: prefix(rest, col + 1, m + 1, w)

  defp prefix(<<c, rest::binary>> = line, col, m, w) when c in [?-, ?+, ?*] do
    if ends_marker?(rest), do: prefix(rest, col + 1, m + 1, w), else: depth(line, m, w)
  end

  defp prefix(<<c, _::binary>> = line, col, m, w) when c in ?0..?9 do
    case ordered_marker(line, 0) do
      {:ok, len, rest} -> prefix(rest, col + len, m + 1, w)
      :no -> depth(line, m, w)
    end
  end

  defp prefix(line, _col, m, w), do: depth(line, m, w)

  defp depth(_line, m, w), do: m + div(w, 2)

  defp ends_marker?(<<>>), do: true
  defp ends_marker?(<<c, _::binary>>) when c in [?\s, ?\t], do: true
  defp ends_marker?(_), do: false

  # 1 to 9 digits, then "." or ")", then a space, a tab or the line end.
  defp ordered_marker(<<c, rest::binary>>, n) when c in ?0..?9 and n < 9,
    do: ordered_marker(rest, n + 1)

  defp ordered_marker(<<c, rest::binary>>, n) when c in [?., ?)] and n >= 1 do
    if ends_marker?(rest), do: {:ok, n + 1, rest}, else: :no
  end

  defp ordered_marker(_, _), do: :no
end
