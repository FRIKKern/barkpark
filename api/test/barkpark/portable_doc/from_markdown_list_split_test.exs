defmodule Barkpark.PortableDoc.FromMarkdownListSplitTest do
  @moduledoc """
  `FromMarkdown.read_markdown/1` against portable-doc's list-split cases
  (`fixtures/list-split/`, each `{"markdown", "blocks", "notices"}`), copied
  byte for byte into `test/support/fixtures/portable-doc-list-split` by
  `scripts/copy-portable-doc-cases.mjs`, which records the commit in its
  SOURCE. `@portable-doc/text` `readMarkdown` gives the same blocks and notices:
  text after an item's nested list is the next item, in source order, with one
  `list_item_split` notice each.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.FromMarkdown

  @dir Path.expand("../../support/fixtures/portable-doc-list-split/list-split", __DIR__)

  defp cases do
    @dir
    |> Path.join("*.json")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map(&{Path.basename(&1, ".json"), Jason.decode!(File.read!(&1))})
  end

  test "the copy holds the five kept list-split cases" do
    assert length(cases()) == 5
  end

  test "FromMarkdown gives each case's blocks and notices" do
    failures =
      for {name, %{"markdown" => md, "blocks" => blocks, "notices" => notices}} <- cases(),
          got = FromMarkdown.read_markdown(md),
          got.blocks != blocks or got.notices != notices,
          do:
            "#{name}:\n  got  #{Jason.encode!(got.blocks)} #{Jason.encode!(got.notices)}\n" <>
              "  want #{Jason.encode!(blocks)} #{Jason.encode!(notices)}"

    assert failures == [], "list-split cases that differ:\n" <> Enum.join(failures, "\n")
  end

  test "every word stays, in source order" do
    for {name, %{"markdown" => md}} <- cases() do
      words = md |> String.split(~r/[\s\-]+|\d+\./, trim: true)
      got = md |> FromMarkdown.blocks() |> texts() |> Enum.join(" ") |> String.split()
      assert got == words, name
    end
  end

  test "a split under a wrapped one-line HTML block still names its source line" do
    md = "<b>x</b> y\n\n- w0\n  - w1\n\n  w3"
    %{blocks: [_para, _list], notices: notices} = FromMarkdown.read_markdown(md)

    assert notices == [
             %{
               "code" => "list_item_split",
               "path" => "/blocks/1/items/1",
               "line" => 6,
               "lines" => 1
             }
           ]
  end

  test "a content-only item spliced from a portabledoc fence is kept as it is" do
    list = %{
      "type" => "list",
      "ordered" => false,
      "items" => [
        %{"content" => [%{"type" => "text", "value" => "a"}]},
        %{
          "content" => [%{"type" => "text", "value" => "b"}],
          "children" => [
            %{
              "type" => "list",
              "ordered" => false,
              "items" => [%{"content" => [%{"type" => "text", "value" => "c"}]}]
            }
          ]
        }
      ]
    }

    md = "```portabledoc\n" <> Jason.encode!([list]) <> "\n```"
    assert FromMarkdown.read_markdown(md) == %{blocks: [list], kept: [], notices: []}
  end

  test "an emptied nested list moves no text: the split names the text after the kept list" do
    md = "- a\n  - ![](javascript:x)\n\n  b\n\n  - c\n\n  d"
    %{blocks: [%{"items" => [first, second]}], notices: notices} = FromMarkdown.read_markdown(md)

    assert first["content"] == [%{"type" => "text", "value" => "a b"}]
    assert [%{"items" => [[%{"value" => "c"}]]}] = first["children"]
    assert second == [%{"type" => "text", "value" => "d"}]

    assert notices == [
             %{
               "code" => "list_item_split",
               "path" => "/blocks/0/items/1",
               "line" => 8,
               "lines" => 1
             }
           ]
  end

  test "a split's text runs past an emptied nested list to the next kept one" do
    md = "- a\n  - c\n\n  d\n\n  - ![](javascript:x)\n\n  e\n\n  - f\n\n  g"
    %{blocks: [%{"items" => [_a, d_e, g]}], notices: notices} = FromMarkdown.read_markdown(md)

    assert d_e["content"] == [%{"type" => "text", "value" => "d e"}]
    assert g == [%{"type" => "text", "value" => "g"}]

    assert notices == [
             %{
               "code" => "list_item_split",
               "path" => "/blocks/0/items/1",
               "line" => 4,
               "lines" => 5
             },
             %{
               "code" => "list_item_split",
               "path" => "/blocks/0/items/2",
               "line" => 12,
               "lines" => 1
             }
           ]
  end

  test "read/1 keeps its shape and gives no notices" do
    assert {[%{"type" => "list"}], []} = FromMarkdown.read("- a\n  - b\n\n  c")
  end

  # Every text value in reading order: an item's content before its children.
  defp texts(nodes) when is_list(nodes), do: Enum.flat_map(nodes, &texts/1)
  defp texts(%{"type" => "text", "value" => v}), do: [v]
  defp texts(%{"type" => "list", "items" => items}), do: texts(items)
  defp texts(%{"type" => "paragraph", "content" => content}), do: texts(content)
  defp texts(%{"content" => content} = item), do: texts(content) ++ texts(item["children"] || [])
  defp texts(_), do: []
end
