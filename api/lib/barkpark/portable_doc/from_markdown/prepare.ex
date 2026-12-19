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
      `\\|` already read as CommonMark says and are not touched.
    * A one-line HTML block. On a line that starts with `<tag …>…</tag>`,
      EarmarkParser drops everything after the closing tag, so
      `<style>p{}</style>visible` lost `visible` (and `<b>hi</b> there` lost
      `there`). Such a line, at the top level (after a blank line or at the
      start) and outside a fence, is wrapped in a `<div>` block of its own,
      which EarmarkParser keeps whole; `FromMarkdown` then keeps its visible
      text, as for any HTML block. The added lines are returned, so a source
      line number can be given back (`line/2`).

  If the Markdown already holds one of the noncharacters, escapes are left
  alone.
  """

  # CommonMark-escapable ASCII punctuation that EarmarkParser leaves escaped, each
  # with the noncharacter (U+FDD0 on) that stands for it during the parse.
  @escaped ~c(" % ' , / : ; = ? @ ^ < ~)
  @marks @escaped |> Enum.with_index() |> Map.new(fn {c, i} -> {<<c>>, <<0xFDD0 + i::utf8>>} end)
  @chars Map.new(@marks, fn {c, m} -> {m, c} end)
  @any_mark Regex.compile!("[\\x{FDD0}-\\x{FDEF}]", "u")
  # EarmarkParser percent-encodes a link address's non-ASCII bytes.
  @encoded Map.new(@marks, fn {c, m} -> {m |> URI.encode() |> String.upcase(), c} end)
  @any_encoded Regex.compile!(Enum.map_join(Map.keys(@encoded), "|", &Regex.escape/1), "i")

  # An autolink (`<scheme:…>`), kept as typed, or an odd run of backslashes
  # before an @escaped character, whose last backslash escapes it.
  @escape Regex.compile!(
            "(<[A-Za-z][A-Za-z0-9+.-]{1,31}:[^<>\\s]*>)|(?<!\\\\)((?:\\\\\\\\)*)\\\\([" <>
              Regex.escape(to_string(@escaped)) <> "])"
          )

  @wrap_open "<div>"
  @wrap_close "</div>"

  @doc """
  The Markdown to parse, and the (1-based) numbers of the lines this added, in
  order.
  """
  @spec source(String.t()) :: {String.t(), [pos_integer()]}
  def source(markdown) do
    markdown = if Regex.match?(@any_mark, markdown), do: markdown, else: mark_escapes(markdown)
    wrap_html_lines(markdown)
  end

  @doc "The source line a parsed line number stands for, given the added lines."
  @spec line(pos_integer(), [pos_integer()]) :: pos_integer()
  def line(parsed, added), do: parsed - Enum.count(added, &(&1 < parsed))

  @doc """
  The AST with each escape's noncharacter its character again where CommonMark
  reads escapes and the escape as typed where it does not.
  """
  @spec restore(list()) :: list()
  def restore(ast) when is_list(ast), do: Enum.map(ast, &restore_node(&1, :text))

  defp restore_node(text, mode) when is_binary(text), do: put_back(text, mode)

  defp restore_node({tag, attrs, children, meta}, mode) when is_list(children) do
    inner = if raw?(tag, meta), do: :raw, else: mode

    {tag, Enum.map(attrs || [], fn {k, v} -> {k, put_back(v, mode)} end),
     Enum.map(children, &restore_node(&1, inner)), meta}
  end

  defp restore_node(other, _mode), do: other

  defp raw?(tag, %{verbatim: true}) when is_binary(tag), do: true
  defp raw?(tag, _meta), do: tag in [:comment, "pre", "code"]

  defp put_back(value, mode) when is_binary(value) do
    value
    |> String.replace(@any_encoded, &char(@encoded[String.upcase(&1)], mode))
    |> String.replace(@any_mark, &char(@chars[&1], mode))
  end

  defp put_back(value, _mode), do: value

  defp char("<", :text), do: "&lt;"
  defp char(c, :text), do: c
  defp char(c, :raw), do: "\\" <> c

  defp mark_escapes(markdown) do
    Regex.replace(@escape, markdown, fn
      autolink, autolink, _pairs, _char when autolink != "" -> autolink
      _, _, pairs, c -> pairs <> @marks[c]
    end)
  end

  # ── one-line HTML blocks ──────────────────────────────────────────────────

  # EarmarkParser's own test for a one-line HTML block (`html_one_line_matches`).
  @one_line ~r/\A<([-\w]+?)(?:\s.*)?>.*<\/\1>/
  @fence ~r/\A {0,3}(`{3,}|~{3,})/

  defp wrap_html_lines(markdown) do
    {lines, added, _state} =
      markdown
      |> String.split("\n")
      |> Enum.reduce({[], [], {nil, true}}, fn line, {out, added, {fence, after_blank}} ->
        cond do
          fence != nil ->
            {[line | out], added, {if(closes?(line, fence), do: nil, else: fence), false}}

          opened = opens_fence(line) ->
            {[line | out], added, {opened, false}}

          after_blank and loses_tail?(line) ->
            at = length(out) + 1
            {[@wrap_close, line, @wrap_open | out], [at + 2, at | added], {nil, false}}

          true ->
            {[line | out], added, {nil, String.trim(line) == ""}}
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

  defp closes?(line, marker) do
    char = String.first(marker)

    case Regex.run(~r/\A {0,3}(#{Regex.escape(char)}+)\s*\z/, line) do
      [_, run] -> String.length(run) >= String.length(marker)
      nil -> false
    end
  end

  # A one-line HTML block whose closing tag has text after it, which
  # EarmarkParser would drop.
  defp loses_tail?(line) do
    with [_, tag] <- Regex.run(@one_line, line),
         [{start, len}] <- Regex.run(~r/<\/#{Regex.escape(tag)}>/, line, return: :index) do
      tail = binary_part(line, start + len, byte_size(line) - start - len)
      String.trim(tail) != ""
    else
      _ -> false
    end
  end
end
