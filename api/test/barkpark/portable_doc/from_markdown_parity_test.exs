defmodule Barkpark.PortableDoc.FromMarkdownParityTest do
  @moduledoc """
  The rules `FromMarkdown` shares with `@portable-doc/text` `fromMarkdown`
  beyond the pack's from-markdown cases (from_markdown_fixtures_test.exs):
  every address field of a portabledoc fence, the backslash escapes and
  one-line HTML blocks EarmarkParser reads otherwise (`FromMarkdown.Prepare`),
  blocks the import leaves empty, and lists as deep as Validate allows.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.FromMarkdown
  alias Barkpark.PortableDoc.FromMarkdown.Url

  defp t(value), do: %{"type" => "text", "value" => value}
  defp para(content), do: [%{"type" => "paragraph", "content" => content}]
  defp fence(blocks), do: "```portabledoc\n" <> Jason.encode!(blocks) <> "\n```"

  describe "a portabledoc fence" do
    test "the address keys are portable-doc's ADDRESS_KEYS" do
      assert Url.address_keys() == ~w(href src poster url)
    end

    test "with an unsafe value in any address field stays a code block, whole" do
      bad = "javascript:alert(1)"

      fences = [
        [%{"type" => "paragraph", "content" => [t("a")], "src" => bad}],
        [%{"type" => "paragraph", "content" => [t("a"), %{"type" => "image", "src" => bad}]}],
        [
          %{
            "type" => "callout",
            "tone" => "info",
            "slots" => %{
              "body" => [%{"type" => "paragraph", "content" => [t("a")], "poster" => bad}]
            }
          }
        ],
        [%{"type" => "heading", "level" => 2, "text" => "a", "url" => " data:text/html,x"}],
        [
          %{
            "type" => "paragraph",
            "content" => [%{"type" => "link", "href" => bad, "children" => [t("a")]}]
          }
        ]
      ]

      for blocks <- fences do
        source = Jason.encode!(blocks)

        assert FromMarkdown.blocks(fence(blocks)) == [%{"type" => "code", "value" => source}],
               source
      end
    end

    test "with safe addresses is spliced in" do
      safe = [
        %{
          "type" => "paragraph",
          "content" => [t("a"), %{"type" => "image", "src" => "https://example.com/a.png"}],
          "poster" => "/a.png"
        }
      ]

      assert FromMarkdown.blocks(fence(safe)) == safe
    end
  end

  describe "backslash escapes" do
    test "every ASCII punctuation escape reads as its character" do
      md = ~S(\" \% \' \, \/ \: \; \= \? \@ \^ \< \~)
      assert FromMarkdown.blocks(md) == para([t(~S(" % ' , / : ; = ? @ ^ < ~))])
    end

    test "an escaped tilde or angle bracket opens nothing" do
      assert FromMarkdown.blocks(~S(\~~x~~)) == para([t("~~x~~")])
      assert FromMarkdown.blocks(~S(a \<b> c)) == para([t("a <b> c")])
    end

    test "code, raw HTML and fences keep the escape as typed" do
      assert FromMarkdown.blocks(~S(`a\/b` and a\/b)) ==
               para([%{"type" => "code", "value" => ~S(a\/b)}, t(" and a/b")])

      assert FromMarkdown.blocks("```\na\\/b\n```") == [%{"type" => "code", "value" => ~S(a\/b)}]
      assert FromMarkdown.blocks(~S(<div>a\/b</div>)) == para([t(~S(a\/b))])

      json = ~S([{"type":"paragraph","content":[{"type":"text","value":"a\/b"}]}])
      assert FromMarkdown.blocks("```portabledoc\n#{json}\n```") == para([t("a/b")])
    end

    test "an escaped backslash before a slash keeps one backslash" do
      assert FromMarkdown.blocks(~S(a\\/b)) == para([t(~S(a\/b))])
    end

    test "a link address reads its escapes; an autolink keeps them" do
      assert FromMarkdown.blocks(~S|[x](https://e.example/a\/b)|) ==
               para([
                 %{"type" => "link", "href" => "https://e.example/a/b", "children" => [t("x")]}
               ])

      [%{"content" => [%{"type" => "link", "children" => children}]}] =
        FromMarkdown.blocks(~S(<https://x.example/a\/b>))

      assert children == [t(~S(https://x.example/a\/b))]
    end
  end

  describe "a one-line HTML block" do
    test "keeps the text after its closing tag" do
      assert FromMarkdown.blocks("<b>hi</b> there") == para([t("hi there")])
      assert FromMarkdown.blocks("<div>a</div>b\n\nnext") == para([t("ab")]) ++ para([t("next")])
      assert FromMarkdown.blocks("<script>run()</script>shown") == para([t("shown")])
    end

    test "inside a fence is code, as typed" do
      md = "```\n<b>hi</b> there\n```"
      assert FromMarkdown.blocks(md) == [%{"type" => "code", "value" => "<b>hi</b> there"}]
    end

    test "a multi-line script or style block still shows only the text after it" do
      assert FromMarkdown.blocks("<style>\np{}\n</style>visible") == para([t("visible")])
    end
  end

  describe "a block the import leaves empty" do
    test "is dropped; an author's empty fence and a callout stay" do
      assert FromMarkdown.blocks("# <script>x</script>") == []
      assert FromMarkdown.blocks("# &nbsp;") == []
      assert FromMarkdown.blocks("```\n```") == [%{"type" => "code", "value" => ""}]

      assert [%{"type" => "callout", "tone" => "info"}] =
               FromMarkdown.blocks("> [!note] ![](javascript:x)")
    end

    test "a quote keeps its cite" do
      assert [%{"type" => "blockquote", "cite" => "Ada"}] =
               FromMarkdown.blocks("> words\n>\n> — Ada")
    end
  end

  describe "a deep list" do
    defp nested(depth),
      do: Enum.map_join(0..(depth - 1), "\n", &(String.duplicate("  ", &1) <> "- w#{&1}"))

    defp deepest(%{"type" => "list", "items" => [item]}, depth) do
      case item do
        %{"children" => [list]} -> deepest(list, depth + 1)
        %{"content" => content} -> {depth, content}
        content -> {depth, content}
      end
    end

    test "keeps its shape down to the deepest list Validate allows" do
      [list] = FromMarkdown.blocks(nested(60))
      assert deepest(list, 0) == {59, [t("w59")]}
    end

    test "past it, the deepest item holds the rest as its text, every word kept" do
      [list] = FromMarkdown.blocks(nested(101))
      assert deepest(list, 0) == {99, [t("w99 w100")]}
    end
  end
end
