defmodule Barkpark.Groq.PortableText do
  @moduledoc """
  `pt::text()`: the plain text of Portable Text blocks, ported from groq-js
  `evaluator/pt.ts`. Blocks are joined with a blank line; only `span` children
  with string `text` contribute.
  """

  @spec text(term()) :: String.t() | nil
  def text(%{} = block), do: block_text(block)

  def text(list) when is_list(list) do
    case array_text(list, []) do
      [] -> nil
      texts -> texts |> Enum.reverse() |> Enum.join("\n\n")
    end
  end

  def text(_), do: nil

  defp array_text(list, acc) do
    Enum.reduce(list, acc, fn
      nested, acc when is_list(nested) ->
        array_text(nested, acc)

      %{} = block, acc ->
        case block_text(block) do
          nil -> acc
          text -> [text | acc]
        end

      _, acc ->
        acc
    end)
  end

  defp block_text(%{"_type" => type, "children" => children})
       when is_binary(type) and is_list(children) do
    Enum.map_join(children, fn
      %{"_type" => "span", "text" => text} when is_binary(text) -> text
      _ -> ""
    end)
  end

  defp block_text(_), do: nil

  @doc """
  `pt::text()` of a declared richText field stored as PortableDoc
  (`%{"blocks" => [...]}` or the bare block list), read as Sanity reads the
  Portable Text it maps from: its text blocks (`paragraph`, `heading`,
  `pullquote`, `blockquote`, and each `list` item as its own block) joined
  with a blank line. Inline `text` values count, and the text inside marks
  and links; an inline object counts as "", as a non-span child does in
  Sanity. A custom object block (a callout, a chart) counts as nothing, as
  Sanity's non-`block` blocks do.
  """
  @spec doc_text(term()) :: String.t() | nil
  def doc_text(%{"blocks" => blocks}), do: doc_text(blocks)

  def doc_text(blocks) when is_list(blocks) do
    case Enum.flat_map(blocks, &doc_block_texts/1) do
      [] -> nil
      texts -> Enum.join(texts, "\n\n")
    end
  end

  def doc_text(_), do: nil

  @prose ~w(paragraph heading pullquote blockquote)

  defp doc_block_texts(%{"type" => type, "content" => content}) when type in @prose,
    do: [inline_text(content)]

  defp doc_block_texts(%{"type" => "list", "items" => items}) when is_list(items),
    do: list_texts(items)

  defp doc_block_texts(_block), do: []

  # A list item reads as the reader draws it: its `content`, else its `text`
  # when `content` is missing or empty, then the items of each nested list
  # under `children`, at any depth, each item its own block.
  @list_types ~w(list ordered-list numbered_list bulletList bullet_list bulleted-list bulleted_list)

  defp list_texts(items), do: Enum.flat_map(items, &list_item_texts/1)

  defp list_item_texts(%{} = item), do: [item_text(item) | nested_list_texts(item)]

  defp list_item_texts(item) when is_binary(item) do
    case Jason.decode(item) do
      {:ok, [%{} | _] = nodes} -> [inline_text(nodes)]
      _ -> [item]
    end
  end

  defp list_item_texts(content), do: [inline_text(content)]

  defp item_text(%{"content" => [_ | _] = content}), do: inline_text(content)
  defp item_text(%{"text" => text}) when is_binary(text), do: text
  defp item_text(_item), do: ""

  defp nested_list_texts(%{"children" => children}) when is_list(children) do
    Enum.flat_map(children, fn
      %{"type" => type, "items" => items} when type in @list_types and is_list(items) ->
        list_texts(items)

      _child ->
        []
    end)
  end

  defp nested_list_texts(_item), do: []

  defp inline_text(nodes) when is_list(nodes), do: Enum.map_join(nodes, &inline_text/1)
  defp inline_text(%{"type" => "text", "value" => v}) when is_binary(v), do: v
  defp inline_text(%{"children" => children}) when is_list(children), do: inline_text(children)
  defp inline_text(_node), do: ""
end
