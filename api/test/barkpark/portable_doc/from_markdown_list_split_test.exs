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
