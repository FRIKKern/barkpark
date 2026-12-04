defmodule BarkparkWeb.MutateArrayKeys do
  @moduledoc """
  Sanity's `autoGenerateArrayKeys`: @sanity/client sends it (query or body) and
  expects every object item of an array in the written values to carry a
  `_key`. This pass gives each keyless object item a random one before the
  batch runs. An existing `_key` is kept; a scalar item is never keyed.

  It reads the documents of `create`, `createOrReplace` and
  `createIfNotExists`, and a `patch`'s `set`, `setIfMissing` and `insert`
  items. Every other verb and field passes through unchanged.
  """

  @doc_verbs ~w(create createOrReplace createIfNotExists)
  @patch_value_ops ~w(set setIfMissing)

  @doc "Fills keys when `flag` is on (`true` or `\"true\"`); otherwise returns the batch as is."
  def maybe_fill(mutations, flag) when flag in [true, "true"] and is_list(mutations),
    do: Enum.map(mutations, &fill_mutation/1)

  def maybe_fill(mutations, _flag), do: mutations

  defp fill_mutation(%{} = mutation) do
    Map.new(mutation, fn
      {verb, %{} = doc} when verb in @doc_verbs -> {verb, fill(doc)}
      {"patch", %{} = patch} -> {"patch", fill_patch(patch)}
      pair -> pair
    end)
  end

  defp fill_mutation(other), do: other

  defp fill_patch(patch) do
    Map.new(patch, fn
      {op, %{} = values} when op in @patch_value_ops ->
        {op, Map.new(values, fn {path, value} -> {path, fill(value)} end)}

      {"insert", %{"items" => items} = insert} when is_list(items) ->
        {"insert", Map.put(insert, "items", fill(items))}

      pair ->
        pair
    end)
  end

  # Walks maps and lists; an object item of a list without a `_key` gets one.
  defp fill(list) when is_list(list) do
    Enum.map(list, fn
      %{"_key" => _} = item -> fill(item)
      %{} = item -> item |> fill() |> Map.put("_key", new_key())
      item -> fill(item)
    end)
  end

  defp fill(%{} = map), do: Map.new(map, fn {k, v} -> {k, fill(v)} end)
  defp fill(scalar), do: scalar

  defp new_key, do: :crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower)
end
