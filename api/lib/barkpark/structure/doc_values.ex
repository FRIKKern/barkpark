defmodule Barkpark.Structure.DocValues do
  @moduledoc """
  Values read from a document, for desk lists that Sanity builds in code from
  document content (task-1d6a6fb3ddcfdebc).

  A path names where to read: `_id` (the published id), `title` (the row
  title), or a content path, with or without the `content.` prefix. A segment
  ending in `[]` reads every member of an array, so
  `content.editions[]._ref` is the list of ids an array of references points
  at (Sanity's `editions[]._ref`).

  A child filter names such a read as a value, `{"$doc": path}`, and may use
  `startsWithAny` for "starts with any of": `resolve_filter/2` turns that into
  a `$or` of `startsWith` clauses, which the query layer runs.
  """

  alias Barkpark.Content.{DraftId, Query}

  @doc "Read `path` from `doc`. A missing value is nil; an array read is a list."
  @spec read(map(), String.t()) :: term()
  def read(doc, "_id"), do: DraftId.published_id(doc.doc_id)
  def read(doc, "title"), do: doc.title

  def read(doc, path) when is_binary(path) do
    path
    |> String.replace_prefix("content.", "")
    |> String.split(".")
    |> Enum.reduce(doc.content || %{}, &step/2)
  end

  defp step(segment, value) do
    if String.ends_with?(segment, "[]") do
      value |> get(String.trim_trailing(segment, "[]")) |> List.wrap()
    else
      get(value, segment)
    end
  end

  defp get(list, key) when is_list(list),
    do: list |> Enum.map(&get(&1, key)) |> Enum.reject(&is_nil/1)

  defp get(%{} = map, key), do: Map.get(map, key)
  defp get(_value, _key), do: nil

  @doc """
  The filter `filter` makes for `doc`: every `{"$doc": path}` replaced by what
  `doc` holds there, and `startsWithAny` turned into a `$or` group. Returns
  `{:ok, filter}`, `:empty` when `startsWithAny` has nothing to match (the
  list is empty), or `{:error, reason}`.
  """
  @spec resolve_filter(map(), map()) :: {:ok, map()} | :empty | {:error, String.t()}
  def resolve_filter(filter, doc), do: filter |> substitute(&read(doc, &1)) |> expand_any()

  @doc """
  The filter `filter` makes with every `{"$doc": path}` read as one sample id,
  so the desk can check its fields and operators before any document opens.
  """
  @spec sample_filter(map()) :: {:ok, map()} | {:error, String.t()}
  def sample_filter(filter) do
    case filter |> substitute(fn _path -> "sample" end) |> expand_any() do
      :empty -> {:ok, %{}}
      result -> result
    end
  end

  defp substitute(%{"$doc" => path} = value, reader)
       when map_size(value) == 1 and is_binary(path),
       do: reader.(path)

  defp substitute(%{} = map, reader),
    do: Map.new(map, fn {k, v} -> {k, substitute(v, reader)} end)

  defp substitute(list, reader) when is_list(list), do: Enum.map(list, &substitute(&1, reader))
  defp substitute(value, _reader), do: value

  defp expand_any(filter) do
    case Enum.filter(filter, &match?({_field, %{"startsWithAny" => _}}, &1)) do
      [] ->
        {:ok, filter}

      [{field, %{"startsWithAny" => prefixes} = ops}] ->
        or_group(filter, field, Map.delete(ops, "startsWithAny"), prefixes)

      _several ->
        {:error, "a child filter may use startsWithAny on one field only"}
    end
  end

  defp or_group(filter, field, rest_ops, prefixes) do
    prefixes =
      prefixes |> List.wrap() |> Enum.filter(&(is_binary(&1) and &1 != "")) |> Enum.uniq()

    max = Query.max_or_branches()

    cond do
      Map.has_key?(filter, "$or") ->
        {:error, "a child filter cannot use startsWithAny beside its own $or"}

      prefixes == [] ->
        :empty

      length(prefixes) > max ->
        {:error,
         "startsWithAny on #{inspect(field)} reads #{length(prefixes)} values; " <>
           "a child list can match at most #{max}"}

      true ->
        filter =
          if rest_ops == %{},
            do: Map.delete(filter, field),
            else: Map.put(filter, field, rest_ops)

        {:ok, Map.put(filter, "$or", Enum.map(prefixes, &%{field => %{"startsWith" => &1}}))}
    end
  end
end
