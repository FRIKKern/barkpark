defmodule BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge do
  @moduledoc """
  Three-way map and keyed-list merging used by `ViewerRestore` when a demoted
  viewer regains write access and reloads unredacted draft content over pending
  local edits.

  Delegates unkeyed positional lists to `ViewerRestore.PositionalMerge`.
  Keyed lists identify items by `{_key, occurrence_index}` tuples so duplicate
  `"_key"` rows stay distinct, and symmetrically anchor unsaved local insertions
  and independent remote insertions relative to their surviving neighbors.
  """

  alias BarkparkWeb.Studio.Desk.ViewerRestore.PositionalMerge
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

  @doc """
  Merges pending readable edits from `old_map` (diffed against `old_base_map`)
  onto `fresh_map`, using `clamped_fresh_map` to align unkeyed list rows and
  optional `row_tags` for deterministic unkeyed row identity.
  """
  def merge_map(fresh_map, clamped_fresh_map, old_map, old_base_map, path \\ [], row_tags \\ nil)

  def merge_map(fresh_map, clamped_fresh_map, old_map, old_base_map, path, row_tags)
      when is_map(fresh_map) and is_map(old_map) do
    old_base_map = if is_map(old_base_map), do: old_base_map, else: %{}
    clamped_fresh_map = if is_map(clamped_fresh_map), do: clamped_fresh_map, else: fresh_map

    Enum.reduce(old_map, fresh_map, fn {key, old_val}, acc ->
      old_base_val = Map.get(old_base_map, key)
      fresh_val = Map.get(acc, key)
      clamped_val = Map.get(clamped_fresh_map, key, fresh_val)
      sub_path = path ++ [key]

      cond do
        old_val == old_base_val and not RowTags.has_pending_provenance?(row_tags, sub_path) ->
          acc

        is_map(fresh_val) and is_map(old_val) ->
          Map.put(
            acc,
            key,
            merge_map(fresh_val, clamped_val, old_val, old_base_val, sub_path, row_tags)
          )

        is_list(fresh_val) and is_list(old_val) ->
          Map.put(
            acc,
            key,
            merge_list(fresh_val, clamped_val, old_val, old_base_val, sub_path, row_tags)
          )

        true ->
          Map.put(acc, key, old_val)
      end
    end)
  end

  def merge_map(fresh, _clamped, _old, _old_base, _path, _row_tags), do: fresh

  @doc """
  Three-way merge of `fresh_list` and `old_list` against `old_base_list`.
  Uses occurrence-keyed merging when all items are maps carrying binary `"_key"`
  values, and `PositionalMerge.merge/6` otherwise.
  """
  def merge_list(
        fresh_list,
        clamped_fresh_list,
        old_list,
        old_base_list,
        path \\ [],
        row_tags \\ nil
      ) do
    old_base_list = if is_list(old_base_list), do: old_base_list, else: []

    if keyed_list?(fresh_list, old_list, old_base_list) do
      merge_keyed_list(fresh_list, clamped_fresh_list, old_list, old_base_list, path, row_tags)
    else
      PositionalMerge.merge(
        fresh_list,
        clamped_fresh_list,
        old_list,
        old_base_list,
        path,
        row_tags
      )
    end
  end

  defp keyed_list?(fresh_list, old_list, old_base_list) do
    lists = [fresh_list, old_list, old_base_list]
    keyed? = fn item -> match?(%{"_key" => k} when is_binary(k), item) end

    Enum.any?(lists, &Enum.any?(&1, keyed?)) and
      Enum.all?(lists, &Enum.all?(&1, keyed?)) and
      Enum.all?(lists, &unique_keys?/1)
  end

  defp unique_keys?(list) do
    keys = Enum.map(list, & &1["_key"])
    length(keys) == MapSet.size(MapSet.new(keys))
  end

  defp merge_keyed_list(fresh_list, clamped_fresh_list, old_list, old_base_list, path, row_tags) do
    fresh_tagged = Enum.map(fresh_list, &{&1["_key"], &1})
    old_tagged = Enum.map(old_list, &{&1["_key"], &1})
    base_tagged = Enum.map(old_base_list, &{&1["_key"], &1})

    fresh_by_id = Map.new(fresh_tagged)

    clamped_by_id =
      if is_list(clamped_fresh_list),
        do: Map.new(clamped_fresh_list, &{&1["_key"], &1}),
        else: fresh_by_id

    old_by_id = Map.new(old_tagged)
    base_by_id = Map.new(base_tagged)

    if locally_reordered?(old_tagged, base_tagged) do
      {before_anchor, trailing} = anchor_remote_only(fresh_tagged, old_by_id, base_by_id)

      merged_old =
        Enum.flat_map(old_tagged, fn {id, old_item} ->
          prefix = Map.get(before_anchor, id, [])

          case Map.fetch(fresh_by_id, id) do
            {:ok, fresh_item} ->
              clamped_item = Map.get(clamped_by_id, id, fresh_item)

              merged =
                merge_map(
                  fresh_item,
                  clamped_item,
                  old_item,
                  Map.get(base_by_id, id, %{}),
                  path ++ [{:key, id}],
                  row_tags
                )

              prefix ++ [merged]

            :error ->
              if Map.has_key?(base_by_id, id) and old_item == base_by_id[id],
                do: prefix,
                else: prefix ++ [old_item]
          end
        end)

      merged_old ++ trailing
    else
      {before_anchor, trailing} = anchor_local_only(old_tagged, fresh_by_id, base_by_id)

      merged_fresh =
        Enum.flat_map(fresh_tagged, fn {id, fresh_item} ->
          prefix = Map.get(before_anchor, id, [])

          cond do
            Map.has_key?(old_by_id, id) ->
              clamped_item = Map.get(clamped_by_id, id, fresh_item)

              merged =
                merge_map(
                  fresh_item,
                  clamped_item,
                  old_by_id[id],
                  Map.get(base_by_id, id, %{}),
                  path ++ [{:key, id}],
                  row_tags
                )

              prefix ++ [merged]

            Map.has_key?(base_by_id, id) ->
              prefix

            true ->
              prefix ++ [fresh_item]
          end
        end)

      merged_fresh ++ trailing
    end
  end

  defp anchor_local_only(old_tagged, fresh_by_id, base_by_id) do
    anchor_by_neighbor(old_tagged, fresh_by_id, fn id, item ->
      not Map.has_key?(base_by_id, id) or item != base_by_id[id]
    end)
  end

  defp anchor_remote_only(fresh_tagged, old_by_id, base_by_id) do
    anchor_by_neighbor(fresh_tagged, old_by_id, fn id, _item ->
      not Map.has_key?(base_by_id, id)
    end)
  end

  defp anchor_by_neighbor(tagged, present_by_id, keep_fn) do
    {anchors, tail, _next} =
      tagged
      |> Enum.reverse()
      |> Enum.reduce({%{}, [], :end}, fn {id, item}, {anchors, tail, next_anchor} ->
        cond do
          Map.has_key?(present_by_id, id) -> {anchors, tail, id}
          keep_fn.(id, item) -> put_anchored(anchors, tail, next_anchor, item)
          true -> {anchors, tail, next_anchor}
        end
      end)

    {anchors, tail}
  end

  defp put_anchored(anchors, tail, :end, item), do: {anchors, [item | tail], :end}

  defp put_anchored(anchors, tail, anchor, item),
    do: {Map.update(anchors, anchor, [item], &[item | &1]), tail, anchor}

  defp locally_reordered?(old_tagged, base_tagged) do
    old_ids = Enum.map(old_tagged, &elem(&1, 0))
    base_ids = Enum.map(base_tagged, &elem(&1, 0))
    shared = MapSet.intersection(MapSet.new(old_ids), MapSet.new(base_ids))

    Enum.filter(old_ids, &MapSet.member?(shared, &1)) !=
      Enum.filter(base_ids, &MapSet.member?(shared, &1))
  end
end
