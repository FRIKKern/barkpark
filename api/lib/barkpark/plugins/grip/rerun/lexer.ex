defmodule Barkpark.Plugins.Grip.Rerun.Lexer do
  @moduledoc """
  The quote-aware lexer behind `Barkpark.Plugins.Grip.Rerun`: a same-length
  mask of a command string, the byte spans of its substitution bodies, and
  argv after quote removal. Pure. Split out of `Rerun` to keep that module
  under the repository's 2000-line file cap.
  """

  # THE LEXER. Returns a SAME-LENGTH mask plus the byte spans of every
  # substitution body, and whether every quote and substitution closed.
  #
  # In the mask, single-quoted content becomes `x` (inert in every POSIX
  # shell). Double-quoted content becomes `x` EXCEPT what sh still expands
  # there — a `$` that starts an expansion and a backtick — which stays raw,
  # because masking those was how `grep -n "$(id)" .` read as a plain grep.
  # A backslash and the byte it escapes become `xx` in both contexts, so an
  # escaped quote (`\'`) can never open a span sh does not open. `$'…'`
  # escapes its own quote too (`$'\''` is ONE quoted `'`), and a lexer that
  # missed that saw a quoted span where sh saw `; cmd ;` in the clear.
  #
  # BYTE offsets are preserved so a caller can slice the ORIGINAL string by
  # positions found in the mask. Byte-level (not grapheme-level) on purpose: a
  # multi-byte grapheme replaced by a one-byte `x` would shift every later
  # offset. Quote characters are ASCII, and a UTF-8 continuation byte can
  # never collide with one.
  @doc "Mask, substitution bodies and status of a command string."
  def lex(command) do
    {acc, bodies, state, frames} = scan(:binary.bin_to_list(command), 0, {[], [], :plain, []})
    status = if state == :plain and frames == [], do: :ok, else: :unterminated
    mask = acc |> Enum.reverse() |> :erlang.list_to_binary()
    %{mask: mask, bodies: Enum.reverse(bodies), status: status}
  end

  defp scan([], _pos, result), do: result

  defp scan(bytes, pos, {acc, bodies, state, frames}) do
    {taken, out, state, frames, bodies} = step(bytes, pos, state, frames, bodies)
    scan(Enum.drop(bytes, taken), pos + taken, {Enum.reverse(out, acc), bodies, state, frames})
  end

  # Bytes after a `$` that start an expansion sh performs inside "…".
  @expansion_start Enum.concat([~c"{_@*#?$!-", ?a..?z, ?A..?Z, ?0..?9])

  # step(bytes, pos, state, frames, bodies) ->
  #   {bytes consumed, mask bytes emitted, state, frames, bodies}
  # frames: {:paren, depth, return_state, body_start} | {:tick, return_state, body_start}

  # single quotes: nothing escapes, nothing expands
  defp step([?' | _], _, :single, f, b), do: {1, [?'], :plain, f, b}
  defp step([?\n | _], _, s, f, b) when s != :plain, do: {1, [?\n], s, f, b}
  defp step(_, _, :single, f, b), do: {1, [?x], :single, f, b}

  # $'…': a backslash escapes the next byte, the quote included
  defp step([?\\, _ | _], _, :ansi, f, b), do: {2, [?x, ?x], :ansi, f, b}
  defp step([?' | _], _, :ansi, f, b), do: {1, [?'], :plain, f, b}
  defp step(_, _, :ansi, f, b), do: {1, [?x], :ansi, f, b}

  # double quotes: `$` expansions and backticks stay live
  defp step([?\\, _ | _], _, :double, f, b), do: {2, [?\\, ?x], :double, f, b}
  defp step([?" | _], _, :double, f, b), do: {1, [?"], :plain, f, b}

  defp step([?$, ?( | _], pos, :double, f, b),
    do: {2, [?$, ?(], :plain, paren(f, :double, pos), b}

  defp step([?$, c | _], _, :double, f, b) when c in @expansion_start,
    do: {2, [?$, c], :double, f, b}

  defp step([?$ | _], _, :double, f, b), do: {1, [?$], :double, f, b}
  defp step([?! | _], _, :double, f, b), do: {1, [?!], :double, f, b}

  defp step([?` | _], pos, :double, f, b), do: {1, [?`], :plain, tick(f, :double, pos), b}
  defp step(_, _, :double, f, b), do: {1, [?x], :double, f, b}

  # unquoted
  defp step([?\\, _ | _], _, :plain, f, b), do: {2, [?\\, ?x], :plain, f, b}
  defp step([?' | _], _, :plain, f, b), do: {1, [?'], :single, f, b}
  defp step([?" | _], _, :plain, f, b), do: {1, [?"], :double, f, b}
  defp step([?$, ?' | _], _, :plain, f, b), do: {2, [?$, ?'], :ansi, f, b}
  defp step([?$, ?" | _], _, :plain, f, b), do: {2, [?$, ?"], :double, f, b}

  defp step([c, ?( | _], pos, :plain, f, b) when c in ~c"$<>",
    do: {2, [c, ?(], :plain, paren(f, :plain, pos), b}

  defp step([?( | _], _, :plain, [{:paren, d, r, s} | f], b),
    do: {1, [?(], :plain, [{:paren, d + 1, r, s} | f], b}

  defp step([?) | _], p, :plain, [{:paren, 1, r, s} | f], b), do: {1, [?)], r, f, body(b, s, p)}

  defp step([?) | _], _, :plain, [{:paren, d, r, s} | f], b),
    do: {1, [?)], :plain, [{:paren, d - 1, r, s} | f], b}

  defp step([?` | _], pos, :plain, [{:tick, r, s} | f], b), do: {1, [?`], r, f, body(b, s, pos)}
  defp step([?` | _], pos, :plain, f, b), do: {1, [?`], :plain, tick(f, :plain, pos), b}
  defp step([c | _], _, :plain, f, b), do: {1, [c], :plain, f, b}

  # A `$(`/`<(`/`>(` opener is two bytes, a backtick one; the body starts after.
  defp paren(frames, return_to, pos), do: [{:paren, 1, return_to, pos + 2} | frames]
  defp tick(frames, return_to, pos), do: [{:tick, return_to, pos + 1} | frames]
  defp body(bodies, start, pos), do: [{start, pos - start} | bodies]

  # argv after quote removal, split on unquoted blanks. The screen has
  # already refused every expansion, so this IS what the program receives.
  @doc "argv after quote removal, split on unquoted blanks."
  def shell_words(text), do: words(:binary.bin_to_list(text), :plain, [], [], false)

  defp words([], _state, cur, acc, has), do: Enum.reverse(push_word(cur, acc, has))
  defp words([?\\, c | rest], :plain, cur, acc, _), do: words(rest, :plain, [c | cur], acc, true)
  defp words([?' | rest], :plain, cur, acc, _), do: words(rest, :single, cur, acc, true)
  defp words([?" | rest], :plain, cur, acc, _), do: words(rest, :double, cur, acc, true)

  defp words([c | rest], :plain, cur, acc, has) when c in [?\s, ?\t],
    do: words(rest, :plain, [], push_word(cur, acc, has), false)

  defp words([c | rest], :plain, cur, acc, _), do: words(rest, :plain, [c | cur], acc, true)
  defp words([?' | rest], :single, cur, acc, has), do: words(rest, :plain, cur, acc, has)
  defp words([c | rest], :single, cur, acc, has), do: words(rest, :single, [c | cur], acc, has)

  defp words([?\\, c | rest], :double, cur, acc, has) when c in ~c"$`\"\\\n",
    do: words(rest, :double, [c | cur], acc, has)

  defp words([?" | rest], :double, cur, acc, has), do: words(rest, :plain, cur, acc, has)
  defp words([c | rest], :double, cur, acc, has), do: words(rest, :double, [c | cur], acc, has)

  defp push_word(_cur, acc, false), do: acc
  defp push_word(cur, acc, true), do: [cur |> Enum.reverse() |> :erlang.list_to_binary() | acc]
end
