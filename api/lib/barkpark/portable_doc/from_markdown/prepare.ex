defmodule Barkpark.PortableDoc.FromMarkdown.Prepare do
  @moduledoc """
  Two places where EarmarkParser reads Markdown otherwise than CommonMark, fixed
  around the parse for `Barkpark.PortableDoc.FromMarkdown`:

    * Backslash escapes. CommonMark lets a backslash escape any ASCII
      punctuation; EarmarkParser escapes only ``\\ ` * { } [ ] ( ) # + - . ! _ > $``
      and keeps the backslash before the rest, so `/\\/host` (how
      `@portable-doc/text` `toMarkdown` writes text that would read as an
      address) came back as `/\\/host`, not `//host`, and `\\~~x~~` struck
      `x` through. Before the parse each such escape (`@escaped`) becomes a
      noncharacter of its own, which EarmarkParser reads as plain text; after
      it, the noncharacter is its character again where CommonMark reads
      escapes (text, link and image addresses, alt text, fence info) and the
      escape as typed where it reads none (code spans, code blocks, raw HTML,
      autolinks, which are left alone). An escaped `<` comes back as `&lt;`,
      which the import decodes once, so no tag is read from it. `\\&` and
      `\\|` already read as CommonMark says and are not touched, and a
      backslash before a space (or any character not punctuation) is no
      escape and stays.
    * A one-line HTML block. On a line that starts with `<tag …>…</tag>`,
      EarmarkParser drops everything after the closing tag, so
      `<style>p{}</style>visible` lost `visible` (and `<b>hi</b> there` lost
      `there`). Such a line, at the top level (after a blank line or at the
      start) and outside a fence, is wrapped in a `<div>` block of its own,
      which EarmarkParser keeps whole; `FromMarkdown` then keeps its visible
      text, as for any HTML block. The added lines are returned, so a source
      line number can be given back (`line/2`). The line is read by a linear
      scan, not a backtracking pattern.

  Only what this import put in is taken back out: the noncharacters come from
  one of two sets (`@bases`), the first whose characters and percent-encoded
  forms (EarmarkParser percent-encodes a link address's non-ASCII bytes) the
  Markdown does not already hold, and `restore/2` runs only when an escape was
  marked. A literal noncharacter, or its encoding, in the input (prose, a code
  span, a fence) is never decoded. If the Markdown holds both sets, escapes
  are left alone.
  """

  # CommonMark-escapable ASCII punctuation that EarmarkParser leaves escaped.
  @escaped ~c("%',/:;=?@^<~)

  # Each set's first noncharacter (U+FDD0..U+FDEF); a set takes one per @escaped.
  @bases [0xFDD0, 0xFDDD]

  @sets (for base <- @bases do
           marks =
             @escaped
             |> Enum.with_index()
             |> Map.new(fn {c, i} -> {<<c>>, <<base + i::utf8>>} end)

           encoded = Map.new(marks, fn {c, m} -> {m |> URI.encode() |> String.upcase(), c} end)

           %{
             marks: marks,
             chars: Map.new(marks, fn {c, m} -> {m, c} end),
             encoded: encoded,
             mark_list: Map.values(marks),
             encoded_list: Map.keys(encoded),
             any_mark:
               Regex.compile!(Enum.map_join(Map.values(marks), "|", &Regex.escape/1), "u"),
             any_encoded:
               Regex.compile!(Enum.map_join(Map.keys(encoded), "|", &Regex.escape/1), "i")
           }
         end)

  # An autolink (`<scheme:…>`), kept as typed, or an odd run of backslashes
  # before an @escaped character, whose last backslash escapes it.
  @escape Regex.compile!(
            "(<[A-Za-z][A-Za-z0-9+.-]{1,31}:[^<>\\s]*>)|(?<!\\\\)((?:\\\\\\\\)*)\\\\([" <>
              Regex.escape(to_string(@escaped)) <> "])"
          )

  @wrap_open "<div>"
  @wrap_close "</div>"

  @typedoc "What `restore/2` takes back out: the set of marks used, or nil when none was."
  @opaque marks :: map() | nil

  @doc """
  The Markdown to parse, the (1-based) numbers of the lines this added, in
  order, and the marks `restore/2` takes back out (nil when no escape was
  marked).
  """
  @spec source(String.t()) :: {String.t(), [pos_integer()], marks()}
  def source(markdown) do
    {markdown, marks} = mark_escapes(markdown)
    {text, added} = wrap_html_lines(markdown)
    {text, added, marks}
  end

  @doc """
  The source line a parsed line number stands for, given the added lines (a
  sorted list, or the same as a tuple for repeated lookups: a binary search).
  """
  @spec line(pos_integer(), [pos_integer()] | tuple()) :: pos_integer()
  def line(parsed, added) when is_list(added), do: line(parsed, List.to_tuple(added))

  def line(parsed, added) when is_tuple(added),
    do: parsed - below(added, parsed, 0, tuple_size(added))

  # How many of the sorted `added` are < parsed.
  defp below(_added, _parsed, lo, hi) when lo >= hi, do: lo

  defp below(added, parsed, lo, hi) do
    mid = div(lo + hi, 2)

    if elem(added, mid) < parsed,
      do: below(added, parsed, mid + 1, hi),
      else: below(added, parsed, lo, mid)
  end

  @doc """
  The AST with each escape's noncharacter its character again where CommonMark
  reads escapes and the escape as typed where it does not. With no marks (no
  escape was marked) the AST is returned as it is.
  """
  @spec restore(list(), marks()) :: list()
  def restore(ast, nil) when is_list(ast), do: ast
  def restore(ast, marks) when is_list(ast), do: Enum.map(ast, &restore_node(&1, :text, marks))

  defp restore_node(text, mode, marks) when is_binary(text), do: put_back(text, mode, marks)

  defp restore_node({tag, attrs, children, meta}, mode, marks) when is_list(children) do
    inner = if raw?(tag, meta), do: :raw, else: mode

    {tag, Enum.map(attrs || [], fn {k, v} -> {k, put_back(v, mode, marks)} end),
     Enum.map(children, &restore_node(&1, inner, marks)), meta}
  end

  defp restore_node(other, _mode, _marks), do: other

  defp raw?(tag, %{verbatim: true}) when is_binary(tag), do: true
  defp raw?(tag, _meta), do: tag in [:comment, "pre", "code"]

  defp put_back(value, mode, marks) when is_binary(value) do
    value
    |> String.replace(marks.any_encoded, &char(marks.encoded[String.upcase(&1)], mode))
    |> String.replace(marks.any_mark, &char(marks.chars[&1], mode))
  end

  defp put_back(value, _mode, _marks), do: value

  defp char("<", :text), do: "&lt;"
  defp char(c, :text), do: c
  defp char(c, :raw), do: "\\" <> c

  # The Markdown with each escape marked by the first set the input does not
  # already hold, and that set; or the Markdown as it is and nil when no set is
  # free or nothing was marked.
  defp mark_escapes(markdown) do
    upper = String.upcase(markdown)

    case Enum.find(@sets, &free?(&1, markdown, upper)) do
      nil ->
        {markdown, nil}

      marks ->
        marked =
          Regex.replace(@escape, markdown, fn
            autolink, autolink, _pairs, _char when autolink != "" -> autolink
            _, _, pairs, c -> pairs <> marks.marks[c]
          end)

        if marked == markdown, do: {markdown, nil}, else: {marked, marks}
    end
  end

  defp free?(marks, markdown, upper),
    do:
      not String.contains?(markdown, marks.mark_list) and
        not String.contains?(upper, marks.encoded_list)

  # ── one-line HTML blocks ──────────────────────────────────────────────────

  @fence ~r/\A {0,3}(`{3,}|~{3,})/
  # `\s` in EarmarkParser's (non-Unicode) pattern.
  @space [?\s, ?\t, ?\v, ?\f, ?\r]

  defp wrap_html_lines(markdown) do
    {lines, added, _count, _state} =
      markdown
      |> String.split("\n")
      |> Enum.reduce({[], [], 0, {nil, true}}, fn line, {out, added, n, {fence, after_blank}} ->
        cond do
          fence != nil ->
            {[line | out], added, n + 1, {if(closes?(line, fence), do: nil, else: fence), false}}

          opened = opens_fence(line) ->
            {[line | out], added, n + 1, {opened, false}}

          after_blank and loses_tail?(line) ->
            at = n + 1
            {[@wrap_close, line, @wrap_open | out], [at + 2, at | added], n + 3, {nil, false}}

          true ->
            {[line | out], added, n + 1, {nil, String.trim(line) == ""}}
        end
      end)

    {lines |> Enum.reverse() |> Enum.join("\n"), Enum.reverse(added)}
  end

  defp opens_fence(line) do
    case Regex.run(@fence, line) do
      [_, marker] -> marker
      nil -> nil
    end
  end

  # A line of up to three spaces, at least as many of the marker's character,
  # then only whitespace.
  defp closes?(line, <<char, _::binary>> = marker) do
    rest = drop_spaces(line, 3)
    {run, tail} = take_run(rest, char, 0)
    run >= byte_size(marker) and String.trim(tail) == ""
  end

  defp drop_spaces(<<?\s, rest::binary>>, n) when n > 0, do: drop_spaces(rest, n - 1)
  defp drop_spaces(line, _n), do: line

  defp take_run(<<c, rest::binary>>, c, n), do: take_run(rest, c, n + 1)
  defp take_run(rest, _c, n), do: {n, rest}

  # A one-line HTML block whose closing tag has text after it, which
  # EarmarkParser would drop. EarmarkParser's own test (`html_one_line_matches`)
  # is `\A<([-\w]+?)(?:\s.*)?>.*<\/\1>`; read here in one pass: the tag is the
  # whole name run (a space or `>` must follow it), the first `>` after it ends
  # the opening tag, and `</tag>` must come after that.
  defp loses_tail?("<" <> rest) do
    {tag, after_tag} = take_name(rest)

    with true <- tag != "",
         <<c, _::binary>> when c == ?> or c in @space <- after_tag,
         {gt, 1} <- :binary.match(after_tag, ">"),
         close = "</" <> tag <> ">",
         scope = {gt + 1, byte_size(after_tag) - gt - 1},
         {_, _} <- :binary.match(after_tag, close, scope: scope),
         {start, len} <- :binary.match(after_tag, close) do
      after_tag |> binary_part(start + len, byte_size(after_tag) - start - len) |> String.trim() !=
        ""
    else
      _ -> false
    end
  end

  defp loses_tail?(_line), do: false

  # The leading run of `[-\w]` (ASCII) and what follows it.
  defguardp name_char?(c)
            when c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c == ?_ or c == ?-

  defp take_name(line), do: take_name(line, 0, line)

  defp take_name(<<c, rest::binary>>, n, line) when name_char?(c),
    do: take_name(rest, n + 1, line)

  defp take_name(rest, n, line), do: {binary_part(line, 0, n), rest}
end
