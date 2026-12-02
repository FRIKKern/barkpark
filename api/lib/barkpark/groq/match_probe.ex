defmodule Barkpark.Groq.MatchProbe do
  @moduledoc """
  The SQL test for `a.b match "jo*"` (`Barkpark.Groq.Pushdown`'s
  `{:match, path, words}`), which narrows a read before the evaluator applies
  the whole filter. A string at the path must hold every word, each a
  lowercase ASCII run from `Barkpark.Groq.Match.probe_words/1`. Any other
  value at the path, an array of strings included, is kept for the evaluator.

  The text is folded as the evaluator's caseless regex folds it against
  ASCII: the Kelvin sign and long s, the two non-ASCII letters that match an
  ASCII one, and the Turkish i's map to their ASCII letter; `lower()` under
  "C" folds A-Z only; and the dots go, as `Match` drops them between letters.
  So the test keeps every row `match` keeps.
  """

  import Ecto.Query

  @spec condition([String.t()], [String.t()]) :: Ecto.Query.dynamic_expr()
  def condition(path, words) do
    likes = Enum.map(words, &("%" <> String.replace(&1, ~r/[\\%_]/, "\\\\\\0") <> "%"))

    dynamic(
      [bp_content: c],
      fragment(
        "(jsonb_typeof(? #> ?) IS DISTINCT FROM 'string' OR replace(lower(translate(? #>> ?, 'Kſİı', 'ksii') COLLATE \"C\"), '.', '') LIKE ALL (?))",
        c.content,
        type(^path, {:array, :string}),
        c.content,
        type(^path, {:array, :string}),
        type(^likes, {:array, :string})
      )
    )
  end
end
