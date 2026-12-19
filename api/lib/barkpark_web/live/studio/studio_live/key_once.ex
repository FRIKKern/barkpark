defmodule BarkparkWeb.Studio.StudioLive.KeyOnce do
  @moduledoc """
  A Studio save stores a `_key` once in a list (task-31d1e52f7d9ad65c,
  acceptance 1): a post that gives two rows of a list one key (a malformed
  or stale whole-list post) keeps the first of them.

  A key two rows already share in the form buffer is not the post's doing:
  those rows were stored that way (past the API's own checks), and each one
  is kept as many times as the buffer's list at the same place holds it.
  Dropping them lost a row of each such pair on every edit (#26263
  follow-up). Rows with no key, or a blank one, are left as they are.

  Each posted list is read against the buffer's list at the same field. A
  list inside a row is read against the buffer row with that row's `_key`
  (the post may have moved it), or the buffer row at its index when the key
  is missing or shared. So one list's shared keys allow nothing in another.

  The rows are read as `Forms.coerce_params/2` will store them: LiveView's
  `_unused_*` keys do not make an index map a plain map, and a kept row's
  `_json` counts with the `_key` it decodes to. Run after
  `KeptRows.only_stored/2`, which may post a buffer row in a `_json`'s place.
  """

  @doc "`params` (the event's params, `doc` folded) checked against `form`, the form buffer."
  def only_once(%{"doc" => %{} = doc} = params, form),
    do: Map.put(params, "doc", walk(doc, form))

  def only_once(params, _form), do: params

  defp walk(%{} = map, stored) when not is_struct(map) do
    {unused, rest} = Map.split_with(map, fn {k, _v} -> unused?(k) end)

    if index_map?(rest) do
      rest
      |> Enum.map(fn {k, row} -> {String.to_integer(k), k, row} end)
      |> Enum.sort()
      |> rows(stored)
      |> Map.new(fn {_index, k, row} -> {k, row} end)
      |> Map.merge(unused)
    else
      Map.new(map, fn {k, v} -> {k, walk(v, field(stored, k))} end)
    end
  end

  defp walk(list, stored) when is_list(list) do
    list
    |> Enum.with_index(fn row, index -> {index, index, row} end)
    |> rows(stored)
    |> Enum.map(fn {_index, _k, row} -> row end)
  end

  defp walk(value, _stored), do: value

  # The rows of one posted list (`{index, key, row}`), each read against its
  # buffer row and each `_key` kept up to the times the buffer's list holds
  # it (at least once).
  defp rows(entries, stored) do
    stored = if is_list(stored), do: stored, else: []
    allowed = stored |> Enum.flat_map(&List.wrap(key(&1))) |> Enum.frequencies()

    {kept, _seen} =
      Enum.reduce(entries, {[], %{}}, fn {index, k, row}, {acc, seen} ->
        entry = {index, k, walk(row, stored_row(stored, row, index, allowed))}

        case key(row) do
          nil ->
            {[entry | acc], seen}

          key ->
            n = Map.get(seen, key, 0)

            if n < max(1, Map.get(allowed, key, 0)),
              do: {[entry | acc], Map.put(seen, key, n + 1)},
              else: {acc, seen}
        end
      end)

    Enum.reverse(kept)
  end

  # The buffer row a posted row is read against: the one with its `_key`,
  # `nil` when a nonblank key is new (not in the buffer), or the one at its
  # index when the key is missing or shared.
  defp stored_row(stored, row, index, allowed) do
    case key(row) do
      nil ->
        Enum.at(stored, index)

      key ->
        case Map.get(allowed, key, 0) do
          0 -> nil
          1 -> Enum.find(stored, &(key(&1) == key))
          _ -> Enum.at(stored, index)
        end
    end
  end

  defp field(%{} = stored, k) when not is_struct(stored), do: Map.get(stored, k)
  defp field(_stored, _k), do: nil

  # A kept row's `_json` is the row `Forms` stores (`Forms.kept_row/2`).
  defp key(%{"_json" => json} = row) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{} = decoded} -> key(decoded)
      _ -> key(Map.delete(row, "_json"))
    end
  end

  defp key(%{"_key" => k}) when is_binary(k) and k != "", do: k
  defp key(_row), do: nil

  defp unused?(k), do: is_binary(k) and String.starts_with?(k, "_unused_")

  defp index_map?(map),
    do: map != %{} and Enum.all?(Map.keys(map), &(is_binary(&1) and &1 =~ ~r/^\d+$/))
end
