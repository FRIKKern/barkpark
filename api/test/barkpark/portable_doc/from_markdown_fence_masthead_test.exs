defmodule Barkpark.PortableDoc.FromMarkdownFenceMastheadTest.Nodes do
  @moduledoc false
  # Inline and block shorthands, in their own module so the test's case
  # tables (module attributes) can use them at compile time.
  def t(value), do: %{"type" => "text", "value" => value}
  def t(value, marks), do: %{"type" => "text", "value" => value, "marks" => marks}
  def para(value), do: %{"type" => "paragraph", "content" => [t(value)]}
end

defmodule Barkpark.PortableDoc.FromMarkdownFenceMastheadTest do
  @moduledoc """
  A `byline` or an `ingress` in a ` ```portabledoc ` fence (#27351): masthead
  text that splices back exactly, and nothing else. A fenced byline or ingress
  that tries to carry a live address (a `binding`, a field-ref, a valueref,
  blockref, wikilink or tag, an unsafe link) or a child block (in `items`,
  `content`, `slots`, `blocks`, `children`) stays a code block, bare and nested
  in a callout or a list item. Each refused block validates, so the fence's own
  rule is what refuses it. The shared cases are `fence-byline` and
  `fence-ingress` in the golden pack's `from-markdown/`.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.FromMarkdown
  alias Barkpark.PortableDoc.FromMarkdown.Fence
  alias Barkpark.PortableDoc.Validate

  import __MODULE__.Nodes

  defp fence(blocks), do: "```portabledoc\n" <> Jason.encode!(blocks) <> "\n```"

  defp in_callout(block),
    do: %{
      "type" => "callout",
      "tone" => "info",
      "content" => [t("Note")],
      "slots" => %{"body" => [block]}
    }

  defp in_list(block),
    do: %{
      "type" => "list",
      "ordered" => false,
      "items" => [%{"content" => [t("Item")], "children" => [block]}]
    }

  @field_ref %{
    "type" => "field-ref",
    "doc_id" => "d1",
    "doc_type" => "article",
    "id" => "r1",
    "path" => "/summary"
  }

  @kept [
    {"byline items", %{"type" => "byline", "items" => ["Jane Rae", "2026-07-16"]}},
    {"byline text", %{"type" => "byline", "id" => "by-1", "text" => "Jane Rae"}},
    {"byline flags",
     %{"type" => "byline", "items" => [], "role" => "lead", "bleed" => true, "locked" => false}},
    {"byline empty", %{"type" => "byline"}},
    {"ingress text",
     %{"type" => "ingress", "content" => [%{"type" => "text", "value" => "Lead"}]}},
    {"ingress marks and link",
     %{
       "type" => "ingress",
       "id" => "in-1",
       "content" => [
         %{
           "type" => "text",
           "value" => "A ",
           "marks" => [%{"type" => "strong"}, %{"type" => "em"}]
         },
         %{"type" => "code", "value" => "x"},
         %{"type" => "strong", "children" => [%{"type" => "text", "value" => "bold"}]},
         %{
           "type" => "link",
           "href" => "https://example.com",
           "children" => [%{"type" => "text", "value" => "go"}]
         },
         %{
           "type" => "text",
           "value" => "mark",
           "marks" => [%{"type" => "link", "href" => "/papers/x"}, %{"type" => "bold"}]
         }
       ]
     }},
    {"ingress plain-string text", %{"type" => "ingress", "text" => "Lead", "bleed" => false}},
    {"ingress empty", %{"type" => "ingress", "content" => []}}
  ]

  describe "a fenced byline or ingress of plain text" do
    test "splices back exactly, bare, in a callout and in a list item" do
      for {name, block} <- @kept, wrapped <- [block, in_callout(block), in_list(block)] do
        assert Validate.validate(Fence.document([wrapped])) == :ok, name
        assert FromMarkdown.blocks(fence([wrapped])) == [wrapped], name
        assert {:ok, [^wrapped], _} = Fence.splice(Jason.encode!([wrapped]), MapSet.new()), name
      end
    end

    test "both types are in the allowlist" do
      assert "byline" in Fence.allowed_types()
      assert "ingress" in Fence.allowed_types()
    end
  end

  @live_addresses [
    {"byline binding",
     %{"type" => "byline", "items" => ["Jane"], "binding" => %{"field" => "author"}}},
    {"byline binding with fallback",
     %{
       "type" => "byline",
       "text" => "Jane",
       "binding" => %{"field" => "author", "fallback" => "x"}
     }},
    {"byline field-ref key", %{"type" => "byline", "text" => "Jane", "field-ref" => @field_ref}},
    {"byline query", %{"type" => "byline", "text" => "Jane", "query" => %{"type" => "article"}}},
    {"byline href", %{"type" => "byline", "text" => "Jane", "href" => "https://example.com"}},
    {"byline field-ref item", %{"type" => "byline", "items" => [@field_ref]}},
    {"ingress binding",
     %{"type" => "ingress", "content" => [t("Lead")], "binding" => %{"field" => "summary"}}},
    {"ingress binding, rich",
     %{"type" => "ingress", "binding" => %{"field" => "summary", "mode" => "rich"}}},
    {"ingress field-ref inline", %{"type" => "ingress", "content" => [@field_ref]}},
    {"ingress field-ref in a link",
     %{
       "type" => "ingress",
       "content" => [%{"type" => "link", "href" => "/a", "children" => [@field_ref]}]
     }},
    {"ingress field-ref in a style wrapper",
     %{"type" => "ingress", "content" => [%{"type" => "em", "children" => [@field_ref]}]}},
    {"ingress valueref mark",
     %{"type" => "ingress", "content" => [t("x", [%{"type" => "valueref", "ref" => "p"}])]}},
    {"ingress blockref mark",
     %{"type" => "ingress", "content" => [t("x", [%{"type" => "blockref", "id" => "b1"}])]}},
    {"ingress wikilink mark",
     %{"type" => "ingress", "content" => [t("x", [%{"type" => "wikilink", "target" => "Page"}])]}},
    {"ingress tag mark",
     %{"type" => "ingress", "content" => [t("x", [%{"type" => "tag", "tag" => "t"}])]}},
    {"ingress unknown mark",
     %{"type" => "ingress", "content" => [t("x", [%{"type" => "query"}])]}},
    {"ingress style mark with a ref",
     %{"type" => "ingress", "content" => [t("x", [%{"type" => "strong", "ref" => "p"}])]}},
    {"ingress valueref node",
     %{"type" => "ingress", "content" => [%{"type" => "valueref", "ref" => "p"}]}},
    {"ingress blockref node",
     %{"type" => "ingress", "content" => [%{"type" => "blockref", "id" => "b1"}]}},
    {"ingress wikilink node",
     %{
       "type" => "ingress",
       "content" => [%{"type" => "wikilink", "target" => "Page", "children" => []}]
     }},
    {"ingress tag node", %{"type" => "ingress", "content" => [%{"type" => "tag", "tag" => "t"}]}},
    {"ingress chip node",
     %{"type" => "ingress", "content" => [%{"type" => "chip", "label" => "c"}]}},
    {"ingress text with a binding",
     %{"type" => "ingress", "content" => [Map.put(t("x"), "binding", %{"field" => "summary"})]}},
    {"ingress unsafe link",
     %{
       "type" => "ingress",
       "content" => [%{"type" => "link", "href" => "javascript:alert(1)", "children" => [t("x")]}]
     }},
    {"ingress unsafe link mark",
     %{
       "type" => "ingress",
       "content" => [t("x", [%{"type" => "link", "href" => "javascript:alert(1)"}])]
     }},
    {"ingress src",
     %{"type" => "ingress", "content" => [t("x")], "src" => "https://example.com/a.png"}}
  ]

  @child_blocks [
    {"byline item block", %{"type" => "byline", "items" => [para("Jane")]}},
    {"byline item list", %{"type" => "byline", "items" => [["Jane"]]}},
    {"byline item number", %{"type" => "byline", "items" => [1]}},
    {"byline items not a list", %{"type" => "byline", "items" => %{"0" => "Jane"}}},
    {"byline slots",
     %{"type" => "byline", "text" => "Jane", "slots" => %{"body" => [para("x")]}}},
    {"byline blocks", %{"type" => "byline", "text" => "Jane", "blocks" => [para("x")]}},
    {"byline children", %{"type" => "byline", "text" => "Jane", "children" => [para("x")]}},
    {"byline content", %{"type" => "byline", "content" => [t("Jane")]}},
    {"ingress block in content", %{"type" => "ingress", "content" => [para("x")]}},
    {"ingress block in a link",
     %{
       "type" => "ingress",
       "content" => [%{"type" => "link", "href" => "/a", "children" => [para("x")]}]
     }},
    {"ingress slots",
     %{"type" => "ingress", "content" => [t("x")], "slots" => %{"body" => [para("y")]}}},
    {"ingress blocks", %{"type" => "ingress", "content" => [t("x")], "blocks" => [para("y")]}},
    {"ingress items",
     %{"type" => "ingress", "content" => [t("x")], "items" => [%{"children" => [para("y")]}]}},
    {"ingress text node with children",
     %{"type" => "ingress", "content" => [Map.put(t("x"), "children", [para("y")])]}},
    {"ingress content not a list", %{"type" => "ingress", "content" => %{"0" => t("x")}}}
  ]

  describe "a fenced byline or ingress that carries more than text" do
    for {group, cases} <- [live_address: @live_addresses, child_block: @child_blocks],
        {name, block} <- cases do
      @block block
      test "#{group}: #{name} stays a code block, bare, in a callout and in a list item" do
        for wrapped <- [@block, in_callout(@block), in_list(@block)] do
          source = Jason.encode!([wrapped])
          assert Fence.splice(source, MapSet.new()) == :error, source
          assert FromMarkdown.blocks(fence([wrapped])) == [%{"type" => "code", "value" => source}]
        end
      end
    end

    # The fence's own rule refuses these, not Validate: without it, each would
    # splice. (Unsafe links are refused by the href scan, the rest here.)
    test "most of the refused blocks validate, so the plain-text rule is what refuses them" do
      refused_by_rule =
        for {name, block} <- @live_addresses ++ @child_blocks,
            Validate.validate(Fence.document([block])) == :ok,
            do: name

      for name <- [
            "byline binding",
            "ingress binding",
            "ingress field-ref inline",
            "byline item block",
            "ingress valueref mark",
            "byline slots",
            "ingress slots",
            "ingress block in content"
          ] do
        assert name in refused_by_rule, "#{name} must validate, or the case proves nothing"
      end

      for {name, block} <- @live_addresses ++ @child_blocks,
          not String.contains?(name, "unsafe") do
        refute Fence.plain_text_block?(block), "#{name} passes the plain-text rule"
      end
    end
  end
end
