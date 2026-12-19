defmodule Barkpark.PortableDoc.FromMarkdownTest do
  @moduledoc """
  GFM → PortableDoc block mapping for the chat surface, including the two
  upgrade fences (mermaid → diagram, portabledoc → validated native blocks)
  and every fail-soft path (malformed JSON, disallowed types, parser crash).
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.FromMarkdown
  alias Barkpark.PortableDoc.Render

  describe "block mapping" do
    test "headings keep their level, 1 through 6" do
      assert [
               %{
                 "type" => "heading",
                 "level" => 2,
                 "content" => [%{"type" => "text", "value" => "Title"}]
               }
             ] = FromMarkdown.blocks("## Title")

      # Six levels since owner ruling 2026-10-03 (#63); this used to clamp to 3.
      assert [%{"type" => "heading", "level" => 4}] = FromMarkdown.blocks("#### Deeper")
      assert [%{"type" => "heading", "level" => 5}] = FromMarkdown.blocks("##### Deep")
      assert [%{"type" => "heading", "level" => 6}] = FromMarkdown.blocks("###### Deepest")
    end

    # A heading used to be flattened to plain `text`, losing its bold and its link.
    test "a heading keeps its bold and its link as inline content" do
      assert FromMarkdown.blocks("## Hello **world** and [a link](https://example.com)") == [
               %{
                 "type" => "heading",
                 "level" => 2,
                 "content" => [
                   %{"type" => "text", "value" => "Hello "},
                   %{"type" => "strong", "children" => [%{"type" => "text", "value" => "world"}]},
                   %{"type" => "text", "value" => " and "},
                   %{
                     "type" => "link",
                     "href" => "https://example.com",
                     "children" => [%{"type" => "text", "value" => "a link"}]
                   }
                 ]
               }
             ]
    end

    test "paragraph with bold, italic, inline code, and link" do
      [%{"type" => "paragraph", "content" => content}] =
        FromMarkdown.blocks("plain **bold** *it* `code` [go](https://x.example)")

      assert %{"type" => "text", "value" => "plain "} in content
      assert Enum.any?(content, &match?(%{"type" => "strong"}, &1))
      assert Enum.any?(content, &match?(%{"type" => "em"}, &1))
      assert Enum.any?(content, &match?(%{"type" => "code", "value" => "code"}, &1))

      assert Enum.any?(
               content,
               &match?(%{"type" => "link", "href" => "https://x.example"}, &1)
             )
    end

    # A nested list used to be flattened into its parent's text after " — ";
    # it now stays a list in the item's `children` (from-markdown case
    # nested-list-children).
    test "lists keep order flag and nest sub-lists in the item's children" do
      md = """
      1. first
      2. second
         - nested
      """

      [%{"type" => "list", "ordered" => true, "items" => [first, second]}] =
        FromMarkdown.blocks(md)

      assert [%{"type" => "text", "value" => "first"}] = first

      assert %{
               "content" => [%{"type" => "text", "value" => "second"}],
               "children" => [
                 %{"type" => "list", "ordered" => false, "items" => [[%{"value" => "nested"}]]}
               ]
             } = second
    end

    test "a checklist item keeps its nested list" do
      [%{"task" => true, "items" => [first, second]}] =
        FromMarkdown.blocks("- [ ] a\n  - b\n- [x] c")

      assert %{"checked" => false, "content" => [%{"value" => "a"}], "children" => [_]} = first
      assert second == %{"checked" => true, "content" => [%{"type" => "text", "value" => "c"}]}
    end

    test "code fence becomes a code block" do
      assert [%{"type" => "code", "value" => "IO.puts(:hi)"}] =
               FromMarkdown.blocks("```elixir\nIO.puts(:hi)\n```")
    end

    # bl-frommarkdown-fence-language. The info string is the ONLY place a
    # markdown author can say what language a fence is, and the converter used
    # to read it (to dispatch mermaid/portabledoc) and then throw it away — so
    # ```python arrived at every surface indistinguishable from ```.
    test "the fence info string is carried onto the code block as `lang`" do
      assert [%{"type" => "code", "value" => "print(1)", "lang" => "python"}] =
               FromMarkdown.blocks("```python\nprint(1)\n```")

      # `lang`, not `language`: that is the field `Blocks.default_block/1`
      # writes, `build_block_patch/2` patches and the Studio code editor reads.
      # A `language` key would be a decoy nothing consumes.
      [block] = FromMarkdown.blocks("```elixir\nIO.puts(:hi)\n```")
      assert block["lang"] == "elixir"
      refute Map.has_key?(block, "language")

      # the tilde fence spells its info string the same way
      assert [%{"lang" => "js"}] = FromMarkdown.blocks("~~~js\nlet a = 1\n~~~")
    end

    # THE BYTE-COMPAT HALF (criterion 0). A language-less fence must emit the
    # map it has always emitted — EXACTLY two keys, no `"lang" => ""` — because
    # `put_if_present/3` drops a blank lang on the write path, the pd-parity
    # golden `code.golden.json` freezes this input, and the JS emitter mirrors
    # it byte-for-byte. Asserting the KEY SET is what makes this non-vacuous: a
    # pattern match would pass with an extra key present.
    test "a language-less fence emits the IDENTICAL shape it does today" do
      for markdown <- [
            "```\nplain\n```",
            "~~~\nplain\n~~~",
            "    plain\n"
          ] do
        assert [block] = FromMarkdown.blocks(markdown)

        assert Map.keys(block) |> Enum.sort() == ["type", "value"],
               "a fence with no info string must keep the two-key shape, got #{inspect(block)}"

        assert block["type"] == "code"
      end
    end

    # The two reserved info strings still DISPATCH rather than becoming a lang.
    test "mermaid and portabledoc fences are unaffected by the lang carry" do
      assert [%{"type" => "diagram"}] = FromMarkdown.blocks("```mermaid\ngraph TD\n  A-->B\n```")

      fence = ~s([{"type":"callout","tone":"info","content":[]}])
      assert [%{"type" => "callout"}] = FromMarkdown.blocks("```portabledoc\n#{fence}\n```")

      # …and the degrade path stays a bare code block, with no `lang` invented
      # out of the reserved word.
      assert [degraded] = FromMarkdown.blocks("```portabledoc\n[{oops\n```")
      assert Map.keys(degraded) |> Enum.sort() == ["type", "value"]
    end

    test "mermaid fence becomes a diagram block" do
      assert [%{"type" => "diagram", "source" => "graph TD\n  A-->B"}] =
               FromMarkdown.blocks("```mermaid\ngraph TD\n  A-->B\n```")
    end

    # Owner ruling 2026-10-03 #62 (Barkdown#16): `> ` is a plain quote, as in the
    # canvas; `> [!type] ` is a callout. Every quote used to become an info callout.
    test "a blockquote becomes a plain quote block" do
      [%{"type" => "blockquote", "content" => content}] = FromMarkdown.blocks("> heads up")

      assert [%{"type" => "text", "value" => "heads up"}] = content
    end

    test "an Obsidian-style [!type] quote becomes a callout of that tone" do
      [%{"type" => "callout", "tone" => "warning", "content" => content}] =
        FromMarkdown.blocks("> [!warn] mind the gap")

      assert [%{"type" => "text", "value" => "mind the gap"}] = content

      assert [%{"type" => "callout", "tone" => "info"}] =
               FromMarkdown.blocks("> [!note] a note")

      assert [%{"type" => "callout", "tone" => "success"}] =
               FromMarkdown.blocks("> [!success]- folded")
    end

    test "a plain quote renders as the reader's blockquote" do
      html = Render.render_blocks(FromMarkdown.blocks("> quoted words"), %{style: :article})
      assert html =~ ~s(<blockquote class="bp-blockquote")
      assert html =~ "quoted words"
      refute html =~ "bp-callout"
    end

    test "gfm table maps head and rows" do
      md = """
      | Name | N |
      | ---- | - |
      | a    | 1 |
      """

      # `head` is ONE row (a list of cells) — the same shape compose_block
      # feeds to compose_row; `rows` is a list of such rows.
      [%{"type" => "table", "head" => head_row, "rows" => [row]}] = FromMarkdown.blocks(md)
      assert [[%{"value" => "Name"}], [%{"value" => "N"}]] = head_row
      assert [[%{"value" => "a"}], [%{"value" => "1"}]] = row
    end

    test "hr becomes a divider" do
      assert [%{"type" => "divider"}] = FromMarkdown.blocks("---")
    end
  end

  describe "portabledoc fence" do
    test "valid native blocks are spliced in verbatim" do
      fence =
        ~s([{"type":"callout","tone":"success","content":[{"type":"text","value":"ok"}]},{"type":"divider"}])

      assert [%{"type" => "callout", "tone" => "success"}, %{"type" => "divider"}] =
               FromMarkdown.blocks("```portabledoc\n#{fence}\n```")
    end

    test "chart and stats block types are allowed" do
      fence = ~s([{"type":"chart","kind":"bars","series":[{"label":"s","points":[1,2]}]}])
      assert [%{"type" => "chart"}] = FromMarkdown.blocks("```portabledoc\n#{fence}\n```")
    end

    test "malformed JSON degrades to a code block" do
      assert [%{"type" => "code", "value" => "[{oops"}] =
               FromMarkdown.blocks("```portabledoc\n[{oops\n```")
    end

    test "disallowed block types reject the whole fence" do
      fence = ~s([{"type":"field-string","label":"x","value":"y"}])
      assert [%{"type" => "code"}] = FromMarkdown.blocks("```portabledoc\n#{fence}\n```")
    end

    test "allowed blocks nested in a list item or a callout slot are spliced in" do
      fence =
        ~s([{"type":"list","ordered":false,"items":[{"content":[],"children":[{"type":"divider"}]}]},) <>
          ~s({"type":"callout","tone":"info","content":[],"slots":{"body":[{"type":"paragraph","content":[]}]}}])

      assert [%{"type" => "list"}, %{"type" => "callout"}] =
               FromMarkdown.blocks("```portabledoc\n#{fence}\n```")
    end

    test "a non-array payload degrades to a code block" do
      assert [%{"type" => "code"}] =
               FromMarkdown.blocks(~s(```portabledoc\n{"type":"divider"}\n```))
    end
  end

  # The from-markdown case `entities` pins the main rule; these are the edges.
  describe "entity references" do
    test "a link URL and image alt are decoded, a code span and fence info are not" do
      [%{"content" => [link, _space, image]}] =
        FromMarkdown.blocks("[a](https://x.example/?a=1&amp;b=2) ![&lt;](https://x.example/i)")

      assert link["href"] == "https://x.example/?a=1&b=2"
      assert image["children"] == [%{"type" => "text", "value" => "<"}]
      assert [%{"lang" => "&#x6a;s"}] = FromMarkdown.blocks("```&#x6a;s\nx\n```")
    end

    test "an encoded javascript: URL is still refused" do
      assert [%{"content" => [%{"type" => "text", "value" => "x"}]}] =
               FromMarkdown.blocks("[x](javascript&#58;alert(1))")
    end

    test "an invalid code point is U+FFFD and a backslash escapes the ampersand" do
      assert [%{"content" => [%{"value" => "� � &amp;"}]}] =
               FromMarkdown.blocks("&#0; &#xD800; \\&amp;")
    end

    test "raw HTML text and table cells are decoded" do
      assert [%{"content" => [%{"value" => "a & b"}]}] =
               FromMarkdown.blocks("<div>a &amp; b</div>")

      assert [%{"head" => [[%{"value" => "a &"}]], "rows" => [[[%{"value" => "<"}]]]}] =
               FromMarkdown.blocks("| a &amp; |\n|---|\n| &lt; |")
    end
  end

  describe "fail-soft" do
    test "model-supplied HTML never reaches the rendered output unescaped" do
      html =
        "<script>alert(1)</script>hi **there**"
        |> FromMarkdown.blocks()
        |> Render.render_blocks(%{style: :article})

      refute html =~ "<script>"
    end

    test "whole pipeline renders through the article walker without raising" do
      md = """
      ## Report

      Some **bold** and a [link](https://example.com).

      ```mermaid
      graph TD
        A-->B
      ```

      ```portabledoc
      [{"type":"stats","items":[{"type":"stat","label":"Tests","value":"28"}]}]
      ```

      | a | b |
      | - | - |
      | 1 | 2 |
      """

      html = md |> FromMarkdown.blocks() |> Render.render_blocks(%{style: :article})
      assert html =~ "Report"
      assert html =~ "mermaid"
      assert html =~ "bp-stat"
      assert html =~ "example.com"
    end
  end

  # bl-frommarkdown-fence-language, criterion 1. Carrying the field is only
  # half a fix — the row's complaint is that "a code fence gets its chrome and
  # language label" is unreachable on EVERY surface. This is the end-to-end
  # proof on a server-rendered one: markdown in, the language visible in the
  # DOM, no stub in between.
  describe "the fence language reaches a render surface" do
    import Phoenix.LiveViewTest

    alias BarkparkWeb.Studio.StudioLive.Components.PaperEditor

    test "the Studio code-block editor shows the imported fence's language" do
      [block] = FromMarkdown.blocks("```python\nprint(1)\n```")
      block = Map.put(block, "id", "b1")

      html = render_component(&PaperEditor.paper_block_fields/1, %{block: block})

      assert html =~ ~s(name="lang")

      assert html =~ ~s(value="python"),
             "the lang control must carry the imported fence's language, got: #{html}"
    end

    test "a language-less fence leaves that control empty, exactly as before" do
      [block] = FromMarkdown.blocks("```\nprint(1)\n```")
      block = Map.put(block, "id", "b1")

      html = render_component(&PaperEditor.paper_block_fields/1, %{block: block})

      assert html =~ ~s(name="lang")
      assert html =~ ~s(value="")
      refute html =~ ~s(value="python")
    end

    # THE GOLDENS DO NOT MOVE, and this is the assertion that says so at the
    # emitter rather than by trusting the fixture list. `Figures.code_block_html/1`
    # is mirrored byte-for-byte by `codeBlockHtml` in
    # js/packages/react/src/blocks/core.ts and frozen in
    # test/support/fixtures/pd-parity/code.golden.json, so the article reader's
    # `<pre>` must be identical with and without a lang — adding a label there
    # would be a cross-surface divergence, not a fix.
    test "the article reader's <pre> differs with and without a lang only by data-lang (plan #27)" do
      with_lang = FromMarkdown.blocks("```python
print(1)
```")
      without = FromMarkdown.blocks("```
print(1)
```")

      rendered = Render.render_blocks(with_lang, %{style: :article})
      assert rendered =~ ~s( data-lang="python")

      assert String.replace(rendered, ~s( data-lang="python"), "") ==
               Render.render_blocks(without, %{style: :article})
    end
  end
end
