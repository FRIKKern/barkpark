defmodule Barkpark.Groq.MatchProbe do
  @moduledoc """
  The SQL probe for a top-level `a.b match "jo*"` (`Barkpark.Groq.Pushdown`'s
  `{:match, path, words}` check). It only narrows the read: the evaluator
  still runs `Barkpark.Groq.Match` on every row SQL keeps.

  The words are the pattern's terms as `Match` reads them, cut at each `*`
  and `.` (both wildcards), lowercased. A token `Match` keeps for a term
  holds every word of that term, so the field's text holds each word too.
  The text is folded first: `ſ` to `s` and the Kelvin sign to `k`, the two
  non-ASCII letters Unicode folds onto ASCII letters, then ASCII-only
  lowercase (`COLLATE "C"`), and every `.` dropped, since `Match` drops the
  dots at a word's edge before it splits the text.

  No probe when a word holds a non-ASCII character, whose case SQL may fold
  otherwise than `Match`, or when no word holds a letter or digit. A field
  that holds an array keeps its row: `Match` reads each string in it. Any
  other value, missing included, never matches.
  """

  import Ecto.Query, only: [dynamic: 2]

  @folds "ſK."
  @folded "sk"

  @doc """
  The words a row's text must hold for `pattern` to match it, or `:error`
  when the pattern gets no probe.
  """
  @spec words(term()) :: {:ok, [String.t()]} | :error
  def words(pattern) when is_binary(pattern) do
    words =
      pattern
      |> Barkpark.Groq.Match.pattern_terms()
      |> Enum.flat_map(fn {term, _re} -> String.split(term, ["*", "."], trim: true) end)

    cond do
      not Enum.all?(words, &ascii?/1) -> :error
      not Enum.any?(words, &(&1 =~ ~r/[A-Za-z0-9]/)) -> :error
      true -> {:ok, words |> Enum.map(&String.downcase(&1, :ascii)) |> Enum.uniq()}
    end
  end

  def words(_pattern), do: :error

  defp ascii?(word), do: word =~ ~r/\A[\x00-\x7F]*\z/

  @doc "The probe on the `bp_content` binding, a superset of what `match` keeps."
  @spec sql_condition([String.t()], [String.t()]) :: Ecto.Query.dynamic_expr()
  def sql_condition(path, words) do
    likes = Enum.map(words, &("%" <> like_escape(&1) <> "%"))

    dynamic(
      [bp_content: c],
      fragment(
        """
        CASE jsonb_typeof(? #> ?)
          WHEN 'string' THEN lower(translate(? #>> ?, ?, ?) COLLATE "C") LIKE ALL (?)
          WHEN 'array' THEN true
          ELSE false
        END
        """,
        c.content,
        type(^path, {:array, :string}),
        c.content,
        type(^path, {:array, :string}),
        type(^@folds, :string),
        type(^@folded, :string),
        type(^likes, {:array, :string})
      )
    )
  end

  # LIKE's default escape character is `\`.
  defp like_escape(word), do: String.replace(word, ["\\", "%", "_"], fn c -> "\\" <> c end)
end
