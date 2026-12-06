defmodule Barkpark.Groq.TextQuery do
  @moduledoc """
  `text::query()`: full-text search over the current document. The text is
  every string leaf (keys starting with `_` skipped) plus the plain text of
  block arrays: Portable Text as `pt::text()` reads it, and PortableDoc
  (`%{"blocks" => [...]}` or the bare block list) as a richText body reads.
  Terms follow `match`: in a filter every term must match a token; inside
  `score()` the weight is `match`'s score over that text.
  """

  alias Barkpark.Groq.{Match, PortableText}

  @spec match(term(), term()) :: boolean() | nil
  def match(doc, query) when is_binary(query), do: Match.match?(texts(doc), query)
  def match(_doc, _query), do: nil

  @spec score(term(), term()) :: number()
  def score(doc, query) when is_binary(query), do: Match.score(texts(doc), query)
  def score(_doc, _query), do: 0

  @doc "The document's searchable text, one string per leaf or block array."
  @spec texts(term()) :: [String.t()]
  def texts(value), do: value |> collect([]) |> Enum.reverse()

  defp collect(s, acc) when is_binary(s), do: [s | acc]

  defp collect(%{"blocks" => blocks}, acc) when is_list(blocks), do: collect(blocks, acc)

  defp collect(%{} = map, acc) do
    Enum.reduce(map, acc, fn
      {"_" <> _, _v}, acc -> acc
      {_k, v}, acc -> collect(v, acc)
    end)
  end

  defp collect(list, acc) when is_list(list) do
    cond do
      Enum.any?(list, &pt_block?/1) -> add(PortableText.text(list), acc)
      Enum.any?(list, &doc_block?/1) -> add(PortableText.doc_text(list), acc)
      true -> Enum.reduce(list, acc, &collect/2)
    end
  end

  defp collect(_other, acc), do: acc

  defp add(nil, acc), do: acc
  defp add(text, acc), do: [text | acc]

  defp pt_block?(%{"_type" => t, "children" => c}) when is_binary(t) and is_list(c), do: true
  defp pt_block?(_), do: false

  defp doc_block?(%{"type" => t, "content" => c}) when is_binary(t) and is_list(c), do: true
  defp doc_block?(%{"type" => "list", "items" => i}) when is_list(i), do: true
  defp doc_block?(_), do: false
end
