defmodule BarkparkWeb.Studio.StudioLive.KeyOnce do
  @moduledoc """
  A Studio save stores a `_key` once in a list (task-31d1e52f7d9ad65c,
  acceptance 1): a post that gives two rows of a list one key (a malformed
  or stale whole-list post) keeps the first of them.

  A key two rows already share in the form buffer is not the post's doing:
  those rows were stored that way (past the API's own checks), and each one
  is kept as many times as the buffer holds it. Dropping them lost a row
  of each such pair on every edit (#26263 follow-up). Rows with no key, or a
  blank one, are left as they are.
  """

  @doc "`params` (the event's params, `doc` folded) checked against `form`, the form buffer."
  def only_once(%{"doc" => %{} = doc} = params, form),
    do: Map.put(params, "doc", walk(doc, shared(form)))

  def only_once(params, _form), do: params

  defp walk(%{} = map, shared) when not is_struct(map) do
    map = Map.new(map, fn {k, v} -> {k, walk(v, shared)} end)

    if index_map?(map) do
      map
      |> Enum.sort_by(fn {k, _v} -> String.to_integer(k) end)
      |> once(shared, fn {_k, row} -> row end)
      |> Map.new()
    else
      map
    end
  end

  defp walk(list, shared) when is_list(list),
    do: list |> Enum.map(&walk(&1, shared)) |> once(shared, & &1)

  defp walk(value, _shared), do: value

  # The entries of one list, each `_key` kept up to the times the buffer
  # holds it in one list (at least once).
  defp once(entries, shared, row_of) do
    {kept, _seen} =
      Enum.reduce(entries, {[], %{}}, fn entry, {acc, seen} ->
        case key(row_of.(entry)) do
          nil ->
            {[entry | acc], seen}

          k ->
            n = Map.get(seen, k, 0)

            if n < max(1, Map.get(shared, k, 0)),
              do: {[entry | acc], Map.put(seen, k, n + 1)},
              else: {acc, seen}
        end
      end)

    Enum.reverse(kept)
  end

  defp key(%{"_key" => k}) when is_binary(k) and k != "", do: k
  defp key(_row), do: nil

  defp index_map?(map),
    do: map != %{} and Enum.all?(Map.keys(map), &(is_binary(&1) and &1 =~ ~r/^\d+$/))

  # The most rows any one list of the buffer gives each `_key`.
  defp shared(form), do: shared(form, %{})

  defp shared(list, acc) when is_list(list) do
    acc =
      list
      |> Enum.flat_map(&List.wrap(key(&1)))
      |> Enum.frequencies()
      |> Enum.reduce(acc, fn {k, n}, acc -> Map.update(acc, k, n, &max(&1, n)) end)

    Enum.reduce(list, acc, &shared/2)
  end

  defp shared(%{} = map, acc) when not is_struct(map),
    do: Enum.reduce(map, acc, fn {_k, v}, acc -> shared(v, acc) end)

  defp shared(_value, acc), do: acc
end
