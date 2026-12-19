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
      mark of its own (below), which EarmarkParser reads as plain text; after
      it, the mark is its character again where CommonMark reads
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

  Only what this import put in is taken back out, by byte stuffing. A mark
  is U+FDEF then a noncharacter of its own (U+FDD0 on). Each U+FDEF the
  input already holds gets U+FDDF after it, and so does each percent-encoded
  U+FDEF (`%EF%B7%AF`, in any case) its encoded form (`%EF%B7%9F`), the input's
  case kept: EarmarkParser percent-encodes a bare or `<…>` address's non-ASCII
  bytes, so either form can meet a mark there. Every U+FDEF in the parsed
  text, raw or encoded, is so followed by U+FDDF (the input's) or a mark's
  noncharacter (this import's), and `restore/2` reads each pair in one pass
  left to right: no input holds a mark, and each byte at most triples, so
  preparing and restoring are linear in time and space. Stuffing and
  restoring both cover the whole text (prose, addresses, code spans, fences,
  raw HTML), so a literal U+FDEF, noncharacter or encoding comes back as
  typed. `restore/2` runs only when the Markdown was changed.
  """

  # CommonMark-escapable ASCII punctuation that EarmarkParser leaves escaped.
  @escaped ~c("%',/:;=?@^<~)

  # A mark is @prefix then the noncharacter for its character; @stuff after
  # @prefix is the input's own @prefix.
  @prefix <<0xFDEF::utf8>>
  @stuff <<0xFDDF::utf8>>
  @first 0xFDD0

  @marks @escaped |> Enum.with_index() |> Map.new(fn {c, i} -> {<<c>>, <<@first + i::utf8>>} end)
  @chars Map.new(@marks, fn {c, m} -> {m, c} end)
  # A mark's noncharacter, percent-encoded, ends in `%EF%B7%9` and one hex
  # digit (U+FDD0 on is `%EF%B7%90` on); @stuff's is `F`.
  @hex_chars Map.new(@marks, fn {c, m} -> {m |> URI.encode() |> String.last(), c} end)
  @mark_range "\\x{#{Integer.to_string(@first, 16)}}-\\x{#{Integer.to_string(@first + length(@escaped) - 1, 16)}}"

  # An autolink (`<scheme:…>`), its escapes kept as typed; the input's
  # @prefix, raw or encoded; or an odd run of backslashes before an @escaped
  # character, whose last backslash escapes it.
  @autolink "<[A-Za-z][A-Za-z0-9+.-]{1,31}:[^<>\\x00-\\x20\\x7F]*>"
  @prefix_any "\\x{FDEF}|%[eE][fF]%[bB]7%[aA][fF]"
  @escape Regex.compile!(
            "(#{@autolink})|(#{@prefix_any})|(?<!\\\\)((?:\\\\\\\\)*)\\\\([" <>
              Regex.escape(to_string(@escaped)) <> "])",
            "u"
          )
  @prefix_in Regex.compile!(@prefix_any, "u")

  # A pair in the parsed text: @prefix then @stuff or a mark, raw; or the same
  # percent-encoded, in any case.
  @pair Regex.compile!(
          "\\x{FDEF}([\\x{FDDF}#{@mark_range}])|(%[eE][fF]%[bB]7%[aA][fF])%[eE][fF]%[bB]7%9([0-9a-cA-CfF])",
          "u"
        )

  @wrap_open "<div>"
  @wrap_close "</div>"

  @typedoc "Whether `restore/2` has anything to take back out: true, or nil when the Markdown is unchanged."
  @opaque marks :: true | nil

  @doc """
  The Markdown to parse, the (1-based) numbers of the lines this added, in
  order, and whether `restore/2` has marks to take back out (nil when the
  Markdown was not changed).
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
  reads escapes and the escape as typed where it does not, and each stuffed
  U+FDEF as typed. With no marks (the Markdown was not changed) the AST is
  returned as it is.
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

  # Each pair read once, left to right: @stuff gives back the input's own
  # @prefix (in its own case, when encoded), a mark its character.
  defp put_back(value, mode, true) when is_binary(value) do
    Regex.replace(@pair, value, fn
      _whole, @stuff, "", "" -> @prefix
      _whole, m, "", "" -> char(@chars[m], mode)
      _whole, "", encoded, h when h in ["f", "F"] -> encoded
      _whole, "", _encoded, h -> char(@hex_chars[String.upcase(h)], mode)
    end)
  end

  defp put_back(value, _mode, _marks), do: value

  defp char("<", :text), do: "&lt;"
  defp char(c, :text), do: c
  defp char(c, :raw), do: "\\" <> c

  # The Markdown with each escape marked and each @prefix stuffed, in one
  # pass, and true; or the Markdown as it is and nil when nothing changed.
  defp mark_escapes(markdown) do
    marked =
      Regex.replace(@escape, markdown, fn
        autolink, autolink, _, _, _ when autolink != "" -> stuff(autolink)
        prefix, "", prefix, _, _ -> prefix <> stuff_for(prefix)
        _, _, _, pairs, c -> pairs <> @prefix <> @marks[c]
      end)

    if marked == markdown, do: {markdown, nil}, else: {marked, true}
  end

  defp stuff(text), do: Regex.replace(@prefix_in, text, &(&1 <> stuff_for(&1)))

  defp stuff_for(@prefix), do: @stuff
  defp stuff_for(_encoded), do: "%EF%B7%9F"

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
