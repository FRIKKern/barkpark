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

  Only what this import put in is taken back out. Each mark is a run of `k`
  U+FDEF then a noncharacter of its own (U+FDD0 on), `k` the least number of
  U+FDEF, and of its percent-encoded form (EarmarkParser percent-encodes a
  link address's non-ASCII bytes), that the Markdown does not already hold in
  a row; so no finite input holds a mark, in either form, and every input
  gets one. `restore/2` takes back only marks of that `k`, and runs only when
  an escape was marked. A literal noncharacter, or its encoding, in the input
  (prose, a code span, a fence) is never decoded.
  """

  # CommonMark-escapable ASCII punctuation that EarmarkParser leaves escaped.
  @escaped ~c("%',/:;=?@^<~)

  # A mark is @prefix k times, then the noncharacter for its character.
  @prefix <<0xFDEF::utf8>>
  @prefix_encoded "%EF%B7%AF"
  @first 0xFDD0

  @marks @escaped |> Enum.with_index() |> Map.new(fn {c, i} -> {<<c>>, <<@first + i::utf8>>} end)
  @chars Map.new(@marks, fn {c, m} -> {m, c} end)
  @encoded Map.new(@marks, fn {c, m} -> {m |> URI.encode() |> String.upcase(), c} end)
  @mark_alt Enum.map_join(Map.values(@marks), "|", &Regex.escape/1)
  @encoded_alt Enum.map_join(Map.keys(@encoded), "|", &Regex.escape/1)

  # A whole run of @prefix (its encoded form) and what follows it, when that is
  # a mark's last noncharacter. The lookbehind and possessive run keep it linear.
  @any_mark Regex.compile!("(?<!#{@prefix})((?:#{@prefix})++)(#{@mark_alt})", "u")
  @any_encoded Regex.compile!(
                 "(?<!#{@prefix_encoded})((?:#{@prefix_encoded})++)(#{@encoded_alt})",
                 "i"
               )
  @prefix_run Regex.compile!("(?:#{@prefix})++", "u")
  @prefix_encoded_run Regex.compile!("(?:#{@prefix_encoded})++", "i")

  # An autolink (`<scheme:…>`), kept as typed, or an odd run of backslashes
  # before an @escaped character, whose last backslash escapes it.
  @escape Regex.compile!(
            "(<[A-Za-z][A-Za-z0-9+.-]{1,31}:[^<>\\s]*>)|(?<!\\\\)((?:\\\\\\\\)*)\\\\([" <>
              Regex.escape(to_string(@escaped)) <> "])"
          )

  @wrap_open "<div>"
  @wrap_close "</div>"

  @typedoc "What `restore/2` takes back out: the marks' run of @prefix, or nil when none was used."
  @opaque marks :: pos_integer() | nil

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

  # A run of at least k @prefix before a mark's noncharacter ends in a mark (the
  # input holds no k in a row); any @prefix before those k is the input's own.
  defp put_back(value, mode, k) when is_binary(value) do
    value
    |> then(
      &Regex.replace(@any_encoded, &1, fn whole, run, e ->
        take_back(whole, run, k * byte_size(@prefix_encoded), @encoded[String.upcase(e)], mode)
      end)
    )
    |> then(
      &Regex.replace(@any_mark, &1, fn whole, run, m ->
        take_back(whole, run, k * byte_size(@prefix), @chars[m], mode)
      end)
    )
  end

  defp put_back(value, _mode, _marks), do: value

  defp take_back(whole, run, lead, _c, _mode) when byte_size(run) < lead, do: whole

  defp take_back(_whole, run, lead, c, mode),
    do: binary_part(run, 0, byte_size(run) - lead) <> char(c, mode)

  defp char("<", :text), do: "&lt;"
  defp char(c, :text), do: c
  defp char(c, :raw), do: "\\" <> c

  # The Markdown with each escape marked, and the marks' run of @prefix; or the
  # Markdown as it is and nil when nothing was marked.
  defp mark_escapes(markdown) do
    k = free_run(markdown)
    lead = String.duplicate(@prefix, k)

    marked =
      Regex.replace(@escape, markdown, fn
        autolink, autolink, _pairs, _char when autolink != "" -> autolink
        _, _, pairs, c -> pairs <> lead <> @marks[c]
      end)

    if marked == markdown, do: {markdown, nil}, else: {marked, k}
  end

  # One more @prefix than the input's longest run of it, or of its encoded form:
  # so no run of k in a row, in either form, is the input's own.
  defp free_run(markdown) do
    longest = fn pattern, size ->
      pattern
      |> Regex.scan(markdown)
      |> Enum.reduce(0, fn [run], acc -> max(acc, div(byte_size(run), size)) end)
    end

    max(
      longest.(@prefix_run, byte_size(@prefix)),
      longest.(@prefix_encoded_run, byte_size(@prefix_encoded))
    ) + 1
  end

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
