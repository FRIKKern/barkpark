defmodule Barkpark.Content.PatchPath do
  @moduledoc """
  Sanity-style paths for `patch` ops (task-bfb66a2ff491f6e7).

  A patch key that contains `.` or `[` is a path into the document instead of
  a top-level field name:

      seo.metaTitle                 a key inside the `seo` object
      body[_key=="b1"].text         a field of the array item whose `_key` is b1
      tags[0]   tags[-1]            an array item by index (negative counts from the end)
      tags[1:3] tags[-2:] tags[:2]  a range of items, end excluded; either end open or
                                    negative; only as the last segment

  Keys without `.` or `[` keep the old top-level meaning, so existing patches
  are unchanged.

  Semantics follow Sanity's mutation API: `set` and `inc`/`dec` create missing
  intermediate objects; a selector that matches no array item leaves the
  document unchanged (the caller gets a `patch.path_unmatched` warning so the
  miss is visible); walking a key into a string, number or list is refused,
  as is a path that does not parse. `unset` on an array item removes the item.
  `insert` places items `before`/`after` an array item, or `replace`s it.
  A range as the last segment applies an op to each item in it: `unset`
  removes the slice; `insert` `replace` swaps the slice for the items,
  `before` anchors on its first item and `after` on its last.
  """

  @type segment ::
          {:key, String.t()}
          | {:keyed, String.t()}
          | {:index, integer()}
          | {:range, integer() | nil, integer() | nil}
  @type error :: {:error, String.t()}

  @doc "True when `key` is a path rather than a plain top-level field name."
  @spec path?(term()) :: boolean()
  def path?(key) when is_binary(key), do: String.contains?(key, [".", "["])
  def path?(_), do: false

  @doc "The first key of a path — the top-level field it writes under."
  @spec root(String.t()) :: String.t()
  def root(path), do: path |> String.split([".", "["], parts: 2) |> hd()

  @doc """
  Parse a path into segments. The first segment is always a key.
  """
  @spec parse(String.t()) :: {:ok, [segment]} | error
  def parse(path) when is_binary(path) do
    case take_key(path) do
      {:ok, key, rest} when key != "" -> parse_rest(rest, [{:key, key}], path)
      _ -> bad(path, "it must start with a field name")
    end
  end

  def parse(path), do: bad(inspect(path), "a path must be a string")

  defp parse_rest("", [_last | above] = acc, path) do
    if Enum.any?(above, &match?({:range, _, _}, &1)),
      do: bad(path, "a range selector `[from:to]` must be the last segment"),
      else: {:ok, Enum.reverse(acc)}
  end

  defp parse_rest("." <> rest, acc, path) do
    case take_key(rest) do
      {:ok, key, rest} when key != "" -> parse_rest(rest, [{:key, key} | acc], path)
      _ -> bad(path, "a `.` must be followed by a field name")
    end
  end

  defp parse_rest("[" <> rest, acc, path) do
    with [selector, rest] <- String.split(rest, "]", parts: 2),
         {:ok, seg} <- parse_selector(String.trim(selector)) do
      parse_rest(rest, [seg | acc], path)
    else
      _ ->
        bad(
          path,
          ~s(a `[...]` selector must be `_key=="…"`, an integer index or a range `from:to`)
        )
    end
  end

  defp parse_rest(_rest, _acc, path), do: bad(path, "unexpected character after a segment")

  defp take_key(str) do
    case Regex.run(~r/^([^.\[\]"'\s]*)(.*)$/s, str) do
      [_, key, rest] -> {:ok, key, rest}
      _ -> :error
    end
  end

  defp parse_selector(sel) do
    cond do
      m = Regex.run(~r/^_key\s*==\s*"([^"]*)"$/, sel) -> {:ok, {:keyed, Enum.at(m, 1)}}
      m = Regex.run(~r/^_key\s*==\s*'([^']*)'$/, sel) -> {:ok, {:keyed, Enum.at(m, 1)}}
      Regex.match?(~r/^-?\d+$/, sel) -> {:ok, {:index, String.to_integer(sel)}}
      m = Regex.run(~r/^(-?\d+)?\s*:\s*(-?\d+)?$/, sel) -> {:ok, range(m)}
      true -> :error
    end
  end

  defp range([_ | ends]) do
    [from, to] = Enum.map(ends ++ List.duplicate("", 2 - length(ends)), &range_end/1)
    {:range, from, to}
  end

  defp range_end(""), do: nil
  defp range_end(n), do: String.to_integer(n)

  defp bad(path, why), do: {:error, "path #{inspect(path)} is not valid: #{why}"}

  # ── Reads and writes ───────────────────────────────────────────────────────
  #
  # Every writer returns {:ok, data}, :unmatched (a selector found no item, or
  # an index was out of range) or {:error, message} (the path walks into a
  # value that cannot hold it).

  @doc "Read the value at `segs`; `:unmatched` when any step is absent."
  @spec get(term(), [segment]) :: {:ok, term()} | :unmatched
  def get(data, []), do: {:ok, data}

  def get(data, [seg | rest]) do
    case locate(data, seg) do
      {:ok, child} -> get(child, rest)
      _ -> :unmatched
    end
  end

  @doc """
  Apply `fun` to the value at `segs`. `fun` receives `{:ok, value}` or
  `:absent` and returns `{:put, value}`, `:delete` or `:keep`. Missing map keys
  on the way down are created as empty objects when `create?` is true. A key
  stored as null, with a key step after it, reads as a missing key: created
  when `create?` is true (Sanity's `set` builds the object there), unmatched
  when false. `:absent_only` creates missing keys but refuses a walk through
  null, as before.
  """
  @spec update(term(), [segment], boolean() | :absent_only, (term() -> term())) ::
          {:ok, term()} | :unmatched | error
  def update(data, [seg], _create?, fun), do: update_leaf(data, seg, fun)

  def update(data, [seg | rest], create?, fun) do
    case locate_for_update(data, seg, rest, create?) do
      {:ok, child} ->
        with {:ok, new_child} <- update(child, rest, create?, fun),
             do: replace_child(data, seg, new_child)

      :absent_key when create? != false ->
        with {:ok, new_child} <- update(%{}, rest, create?, fun),
             do: replace_child(data, seg, new_child)

      :absent_key ->
        :unmatched

      other ->
        other
    end
  end

  # A key stored as null reads as a missing key when a key step follows it.
  defp locate_for_update(data, seg, [{:key, _} | _], create?) when create? != :absent_only do
    case locate(data, seg) do
      {:ok, nil} -> :absent_key
      other -> other
    end
  end

  defp locate_for_update(data, seg, _rest, _create?), do: locate(data, seg)

  defp update_leaf(data, {:key, k}, fun) when is_map(data) do
    current = if Map.has_key?(data, k), do: {:ok, Map.fetch!(data, k)}, else: :absent

    case fun.(current) do
      {:put, v} -> {:ok, Map.put(data, k, v)}
      :delete -> {:ok, Map.delete(data, k)}
      :keep -> {:ok, data}
      {:error, _} = e -> e
    end
  end

  defp update_leaf(data, {tag, _} = seg, fun) when is_list(data) and tag != :key do
    case item_index(data, seg) do
      nil ->
        :unmatched

      i ->
        case fun.({:ok, Enum.at(data, i)}) do
          {:put, v} -> {:ok, List.replace_at(data, i, v)}
          :delete -> {:ok, List.delete_at(data, i)}
          :keep -> {:ok, data}
          {:error, _} = e -> e
        end
    end
  end

  defp update_leaf(data, {:range, _, _} = seg, fun) when is_list(data) do
    case range_bounds(data, seg) do
      nil ->
        :unmatched

      {from, to} ->
        {before, rest} = Enum.split(data, from)
        {slice, after_} = Enum.split(rest, to - from)

        slice
        |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
          case fun.({:ok, item}) do
            {:put, v} -> {:cont, {:ok, [v | acc]}}
            :delete -> {:cont, {:ok, acc}}
            :keep -> {:cont, {:ok, [item | acc]}}
            {:error, _} = e -> {:halt, e}
          end
        end)
        |> case do
          {:ok, kept} -> {:ok, before ++ Enum.reverse(kept) ++ after_}
          error -> error
        end
    end
  end

  defp update_leaf(data, seg, _fun), do: not_a_container(data, seg)

  @doc """
  Insert `items` relative to the array item at `segs` (`:before`, `:after`) or
  in its place (`:replace`). The last segment must select an array item or a
  range: a range swaps its slice (`:replace`) or anchors on its first
  (`:before`) or last (`:after`) item. On an empty array, `:before`/`:after`
  index 0 or -1 puts `items` in it.
  """
  @spec insert(term(), [segment], :before | :after | :replace, list()) ::
          {:ok, term()} | :unmatched | error
  def insert(data, segs, position, items) when is_list(items) do
    {parent_segs, [last]} = Enum.split(segs, -1)

    if match?({:key, _}, last) do
      {:error, "an insert path must end in an array item selector such as [_key==\"…\"] or [-1]"}
    else
      update_container(data, parent_segs, fn
        # Sanity's first append into an empty array: after [-1] or before [0].
        [] when position != :replace and last in [{:index, 0}, {:index, -1}] ->
          {:ok, items}

        list when is_list(list) ->
          case span(list, last) do
            nil ->
              :unmatched

            {from, to} ->
              {before, rest} = Enum.split(list, from)
              {slice, after_} = Enum.split(rest, to - from)

              case position do
                :before -> {:ok, before ++ items ++ slice ++ after_}
                :after -> {:ok, before ++ slice ++ items ++ after_}
                :replace -> {:ok, before ++ items ++ after_}
              end
          end

        other ->
          not_a_container(other, last)
      end)
    end
  end

  # Walk to the value at `segs` (without creating anything) and transform it.
  defp update_container(data, [], fun), do: fun.(data)

  defp update_container(data, [seg | rest], fun) do
    case locate(data, seg) do
      {:ok, child} ->
        with {:ok, new_child} <- update_container(child, rest, fun),
             do: replace_child(data, seg, new_child)

      :absent_key ->
        :unmatched

      other ->
        other
    end
  end

  defp locate(data, {:key, k}) when is_map(data) do
    case Map.fetch(data, k) do
      {:ok, v} -> {:ok, v}
      :error -> :absent_key
    end
  end

  defp locate(data, {tag, _} = seg) when is_list(data) and tag != :key do
    case item_index(data, seg) do
      nil -> :unmatched
      i -> {:ok, Enum.at(data, i)}
    end
  end

  defp locate(data, seg), do: not_a_container(data, seg)

  defp replace_child(data, {:key, k}, v) when is_map(data), do: {:ok, Map.put(data, k, v)}

  defp replace_child(data, seg, v) when is_list(data),
    do: {:ok, List.replace_at(data, item_index(data, seg), v)}

  defp item_index(list, {:keyed, key}),
    do: Enum.find_index(list, &(is_map(&1) and Map.get(&1, "_key") == key))

  defp item_index(list, {:index, i}) do
    n = length(list)
    idx = if i < 0, do: n + i, else: i
    if idx >= 0 and idx < n, do: idx, else: nil
  end

  defp item_index(_list, _seg), do: nil

  # The items a selector covers, as {first, past_last}; nil when it covers none.
  defp span(list, {:range, _, _} = seg), do: range_bounds(list, seg)

  defp span(list, seg) do
    case item_index(list, seg) do
      nil -> nil
      i -> {i, i + 1}
    end
  end

  # A range's end is excluded; a negative end counts from the end of the list,
  # and an end past either side is clamped, as in Sanity's slices.
  defp range_bounds(list, {:range, from, to}) do
    n = length(list)
    first = clamp(from || 0, n)
    past = clamp(to || n, n)
    if first < past, do: {first, past}, else: nil
  end

  defp clamp(i, n) when i < 0, do: max(n + i, 0)
  defp clamp(i, n), do: min(i, n)

  defp not_a_container(data, {:key, k}),
    do: {:error, "cannot read field #{inspect(k)} inside #{kind(data)}"}

  defp not_a_container(data, _seg),
    do: {:error, "cannot select an array item inside #{kind(data)}"}

  defp kind(v) when is_map(v), do: "an object"
  defp kind(v) when is_list(v), do: "an array"
  defp kind(v) when is_binary(v), do: "a string"
  defp kind(v) when is_number(v), do: "a number"
  defp kind(nil), do: "null"
  defp kind(v) when is_boolean(v), do: "a boolean"
  defp kind(_), do: "a value"
end
