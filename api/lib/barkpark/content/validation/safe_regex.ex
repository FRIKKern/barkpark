defmodule Barkpark.Content.Validation.SafeRegex do
  @moduledoc """
  The `pattern` validation rule, checked when the schema is saved and bounded
  when it runs (task-3e869c5cf35966c0).

  A schema author writes the pattern, and anyone who can write a document
  supplies the value it is matched against. Two things used to go wrong:

    * A pattern that did not compile was stored, and the rule was then skipped
      on every write, so nothing told the author the rule never ran.
      `problem/1` now names it when the schema is saved, and
      `Barkpark.Content.SchemaDefinition.FieldRulesCheck` refuses the save.
    * A pattern with nested repetition, such as `(a+)+$`, can backtrack for
      seconds on a short hostile value. `match/2` runs every match with a
      PCRE step limit, `@match_limit`. A value that needs more steps than the
      limit fails the rule instead of holding a request process. The limit is
      far above what an ordinary pattern needs on a field value.

  Patterns are PCRE, as Erlang's `:re` reads them, not JavaScript. Most
  Sanity `regex` patterns are written the same way in both.
  """

  # Longer patterns are refused at save. A field rule that long is almost
  # always pasted by mistake, and the cap keeps compile time small.
  @max_length 1_000

  # PCRE match steps for one value. About a millisecond of work on an
  # ordinary pattern stays far below it; catastrophic backtracking hits it.
  @match_limit 200_000
  @match_limit_recursion 10_000

  @doc "The longest pattern a schema may store, in bytes."
  def max_length, do: @max_length

  @doc """
  `nil` when `pattern` is a usable rule, otherwise a sentence that says what is
  wrong with it. Used when a schema is saved.
  """
  @spec problem(term()) :: String.t() | nil
  def problem(pattern) when is_binary(pattern) do
    cond do
      pattern == "" ->
        "is empty; remove the rule or write a pattern"

      byte_size(pattern) > @max_length ->
        "is #{byte_size(pattern)} bytes; a pattern may be at most #{@max_length}"

      true ->
        case Regex.compile(pattern) do
          {:ok, _} -> nil
          {:error, {reason, at}} -> "does not compile: #{reason} at position #{at}"
        end
    end
  end

  def problem(other), do: "must be a string, got #{inspect(other)}"

  @doc """
  Whether `value` matches `pattern`: `{:ok, boolean}`. `:invalid` when the
  pattern does not compile (a schema stored before the save check), and
  `:too_slow` when the match needs more than the step limit.
  """
  @spec match(String.t(), String.t()) :: {:ok, boolean()} | :invalid | :too_slow
  def match(pattern, value) when is_binary(pattern) and is_binary(value) do
    case Regex.compile(pattern) do
      {:ok, %Regex{re_pattern: compiled}} -> run(compiled, value)
      _ -> :invalid
    end
  end

  defp run(compiled, value) do
    opts = [
      {:capture, :none},
      {:match_limit, @match_limit},
      {:match_limit_recursion, @match_limit_recursion},
      :report_errors
    ]

    case :re.run(value, compiled, opts) do
      :match -> {:ok, true}
      :nomatch -> {:ok, false}
      {:error, _limit} -> :too_slow
    end
  end
end
