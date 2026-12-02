defmodule Barkpark.Groq.MatchSql do
  @moduledoc """
  The SQL test for a `{:match, path, needles}` check (`Barkpark.Groq.Pushdown`):
  a narrowing that keeps every row `a.b match "..."` can keep.

  `Barkpark.Groq.Match` splits the text into tokens after dropping dots next
  to a word character, and matches each pattern term case-insensitively,
  where an ASCII letter also matches `K` (U+212A) and `ſ` (U+017F). So a row
  can match only when its string at the path, with every dot dropped and
  those letters folded to lowercase ASCII, holds each needle as a substring.
  `translate/3` folds exactly those characters, with no collation involved.

  Anything but a string at the path passes: an array of strings matches
  across its members, and the rendered value may differ from the stored one
  (a bare slug stored where `slug.current` is read), so only the evaluator,
  which always runs the whole filter afterwards, can judge it.
  """

  import Ecto.Query, only: [dynamic: 2]

  @fold_from "ABCDEFGHIJKLMNOPQRSTUVWXYZKſ."
  @fold_to "abcdefghijklmnopqrstuvwxyzks"

  @spec condition([String.t()], [String.t()]) :: Ecto.Query.dynamic_expr()
  def condition(path, needles) do
    likes = Enum.map(needles, &("%" <> &1 <> "%"))

    dynamic(
      [bp_content: c],
      fragment(
        "(jsonb_typeof(? #> ?) IS DISTINCT FROM 'string' OR translate(? #>> ?, ?, ?) LIKE ALL (?))",
        c.content,
        type(^path, {:array, :string}),
        c.content,
        type(^path, {:array, :string}),
        type(^@fold_from, :string),
        type(^@fold_to, :string),
        type(^likes, {:array, :string})
      )
    )
  end
end
