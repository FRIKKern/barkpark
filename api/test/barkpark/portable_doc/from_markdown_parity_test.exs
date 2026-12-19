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

    test "a backslash before a space is no escape and stays" do
      assert FromMarkdown.blocks(~S(a\ b)) == para([t(~S(a\ b))])
      assert FromMarkdown.blocks(~S(a\ b \/c)) == para([t(~S(a\ b /c))])
    end

    test "a literal percent-encoded noncharacter in the input is never decoded" do
      for md <- [~S(a %EF%B7%90 b), ~S(a %ef%b7%90 b \/c)] do
        [%{"content" => [%{"value" => value}]}] = FromMarkdown.blocks(md)
        assert value =~ ~r/%EF%B7%90/i, md
      end

      for md <- ["```\na %EF%B7%90 b\n```", "```\na %EF%B7%90 b \\/c\n```\n\n\\/d"] do
        [%{"type" => "code", "value" => value} | _] = FromMarkdown.blocks(md)
        assert value =~ "a %EF%B7%90 b", md
      end

      assert FromMarkdown.blocks("`%EF%B7%90` \\/x") ==
               para([%{"type" => "code", "value" => "%EF%B7%90"}, t(" /x")])

      [%{"content" => [%{"type" => "link", "href" => href}, tail]}] =
        FromMarkdown.blocks(~S|[x](https://e.example/%EF%B7%90) \/y|)

      assert href =~ "%EF%B7%90"
      assert tail == t(" /y")
    end

    test "no input runs out of marks: both former mark ranges, encoded, and escapes still read" do
      assert FromMarkdown.blocks(~S(%EF%B7%90 %EF%B7%9D a\/b)) ==
               para([t("%EF%B7%90 %EF%B7%9D a/b")])

      assert FromMarkdown.blocks("\u{FDD0} \u{FDDD} \u{FDEF} %EF%B7%AF a\\/b") ==
               para([t("\u{FDD0} \u{FDDD} \u{FDEF} %EF%B7%AF a/b")])

      assert FromMarkdown.blocks("\u{FDEF}\u{FDD3} %EF%B7%AF%EF%B7%93 a\\/b") ==
               para([t("\u{FDEF}\u{FDD3} %EF%B7%AF%EF%B7%93 a/b")])

      assert FromMarkdown.blocks("\u{FDEF}\u{FDEF}\\/b %EF%B7%AF\\/c") ==
               para([t("\u{FDEF}\u{FDEF}/b %EF%B7%AF/c")])

      [%{"content" => [%{"type" => "link", "href" => href}, tail]}] =
        FromMarkdown.blocks(~S|[x](https://e.example/%EF%B7%AF%EF%B7%92/a\/b) \/y|)

      assert href == "https://e.example/%EF%B7%AF%EF%B7%92/a/b"
      assert tail == t(" /y")
    end

    test "raw, encoded and mixed-case U+FDEF in every address form never read as an escape" do
      u = "\u{FDEF}%ef%b7%af%EF%B7%9F\u{FDDF}\u{FDD0}"
      # EarmarkParser percent-encodes a bare or `<…>` address, not `[x](…)`.
      encoded = "%EF%B7%AF%ef%b7%af%EF%B7%9F%EF%B7%9F%EF%B7%90"

      for {md, href} <- [
            {"[x](https://e.example/#{u}/c\\/d)", "https://e.example/#{u}/c/d"},
            {"https://e.example/#{u}/c\\/d", "https://e.example/#{encoded}/c/d"},
            {"<https://e.example/#{u}>", "https://e.example/#{encoded}"},
            {"https://e.example/\u{FDEF}%EF%B7%AF%EF%B7%90",
             "https://e.example/%EF%B7%AF%EF%B7%AF%EF%B7%90"},
            {"https://e.example/\u{FDEF}0\u{FDD0}", "https://e.example/%EF%B7%AF0%EF%B7%90"},
            {"https://e.example/%EF%B7\\%AF", "https://e.example/%EF%B7%AF"}
          ] do
        blocks = FromMarkdown.blocks(md <> " a\\/b")
        assert match?([%{"content" => [%{"type" => "link", "href" => ^href}, _]}], blocks), md
        [%{"content" => [_, tail]}] = blocks

        assert tail == t(" a/b"), md
      end

      assert FromMarkdown.blocks("#{u} %ef%b7%af1%EF%B7%90 a\\/b") ==
               para([t("#{u} %ef%b7%af1%EF%B7%90 a/b")])
    end

    test "a literal U+FDEF or its encoding in code comes back as typed" do
      u = "\u{FDEF}%ef%b7%af%EF%B7%9F\u{FDDF}\u{FDD0}"

      assert FromMarkdown.blocks("`#{u} \\/` a\\/b") ==
               para([%{"type" => "code", "value" => "#{u} \\/"}, t(" a/b")])

      for md <- ["```\n#{u} \\/\n```\n\na\\/b", "    #{u} \\/\n\na\\/b"] do
        code = "#{u} \\/"
        blocks = FromMarkdown.blocks(md)
        assert match?([%{"type" => "code", "value" => ^code} | _], blocks), md
        [_ | rest] = blocks
        assert rest == para([t("a/b")]), md
      end
    end

    test "marks stay short: a long run of U+FDEF and many escapes at most triple in size" do
      md = String.duplicate("\u{FDEF}", 10_000) <> " " <> String.duplicate("a\\/b ", 10_000)
      {source, _added, _marks} = FromMarkdown.Prepare.source(md)

      assert byte_size(source) <= 3 * byte_size(md)

      # A mark's size does not grow with what the input already holds.
      md_taken =
        Enum.map_join(0..999, &"\u{FDEF}#{&1} ") <> String.duplicate("\\/", 100_000)

      {source_taken, _added, _marks} = FromMarkdown.Prepare.source(md_taken)
      assert byte_size(source_taken) <= 3 * byte_size(md_taken)

      md_encoded = String.duplicate("%ef%b7%af", 10_000) <> String.duplicate("\\/", 10_000)
      {source_encoded, _added, _marks} = FromMarkdown.Prepare.source(md_encoded)
      assert byte_size(source_encoded) <= 3 * byte_size(md_encoded)

      assert FromMarkdown.blocks(md_encoded) ==
               para([t(String.duplicate("%ef%b7%af", 10_000) <> String.duplicate("/", 10_000))])

      [%{"content" => [%{"value" => value}]}] = FromMarkdown.blocks(md)

      # Compared apart from the assertion, so a failure does not print 70 KB.
      same? =
        value == String.duplicate("\u{FDEF}", 10_000) <> " " <> String.duplicate("a/b ", 10_000)

      assert same?
    end

    test "a literal noncharacter in the input is kept as typed, escapes still read" do
      assert FromMarkdown.blocks("a \u{FDD0} b \\/c") == para([t("a \u{FDD0} b /c")])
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

    test "an autolink with a non-ASCII space keeps its escapes as typed" do
      assert FromMarkdown.blocks("<https://e.example/a\u00A0b\\/c>") ==
               para([
                 %{
                   "type" => "link",
                   "href" => "https://e.example/a%C2%A0b%5C/c",
                   "children" => [t("https://e.example/a\u00A0b\\/c")]
                 }
               ])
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

  describe "a large input" do
    @tag timeout: 30_000
    test "imports in time that grows with its length" do
      tags = "<a " <> String.duplicate("> <a ", 40_000) <> "</b> tail"
      {micros, [_ | _]} = :timer.tc(fn -> FromMarkdown.blocks(tags) end)
      assert micros < 5_000_000

      html = Enum.map_join(1..4_000, "\n\n", &"<b>#{&1}</b> t")
      {micros, blocks} = :timer.tc(fn -> FromMarkdown.blocks(html) end)
      assert length(blocks) == 4_000
      assert micros < 5_000_000

      splits = "- a\n" <> Enum.map_join(1..2_000, "\n\n", &"  - n#{&1}\n\n  t#{&1}")

      {micros, %{blocks: [%{"items" => items}], notices: notices}} =
        :timer.tc(fn -> FromMarkdown.read_markdown(splits) end)

      assert length(items) == 2_001
      assert length(notices) == 2_000
      assert List.last(notices)["line"] == 8_000
      assert micros < 10_000_000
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
