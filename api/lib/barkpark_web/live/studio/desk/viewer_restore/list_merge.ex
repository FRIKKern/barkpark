defmodule BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge do
  @moduledoc """
  Three-way map and list merging used by `ViewerRestore` when a demoted viewer
  regains write access and reloads unredacted draft content over pending local
  edits.

  Handles:
    * maps (recursively merging changed local keys onto freshly loaded unredacted
      values so restricted subfields are restored);
    * keyed object lists (`"_key"`), anchoring unsaved local insertions and
      independent remote insertions relative to their surviving neighbors across
      both normal and locally reordered lists;
    * unkeyed positional lists, aligning `old_base` symmetrically against both
      `local` and `remote_clamped` via monotone DP similarity alignment so local
      and remote deletions never attach the wrong restricted subfield or split a
      surviving row in two.
  """

  @doc """
  Merges pending readable edits from `old_map` (diffed against `old_base_map`)
  onto `fresh_map`, using `clamped_fresh_map` (the `previous_viewer`-redacted
  projection of `fresh_map`) to align unkeyed list rows accurately.
  """
  def merge_map(fresh_map, clamped_fresh_map, old_map, old_base_map)
      when is_map(fresh_map) and is_map(old_map) do
    old_base_map = if is_map(old_base_map), do: old_base_map, else: %{}
    clamped_fresh_map = if is_map(clamped_fresh_map), do: clamped_fresh_map, else: fresh_map

    Enum.reduce(old_map, fresh_map, fn {key, old_val}, acc ->
      old_base_val = Map.get(old_base_map, key)
      fresh_val = Map.get(acc, key)
      clamped_val = Map.get(clamped_fresh_map, key, fresh_val)

      cond do
        old_val == old_base_val ->
          acc

        is_map(fresh_val) and is_map(old_val) ->
          Map.put(acc, key, merge_map(fresh_val, clamped_val, old_val, old_base_val))

        is_list(fresh_val) and is_list(old_val) ->
          Map.put(acc, key, merge_list(fresh_val, clamped_val, old_val, old_base_val))

        true ->
          Map.put(acc, key, old_val)
      end
    end)
  end

  def merge_map(fresh, _clamped, _old, _old_base), do: fresh

  @doc """
  Three-way merge of `fresh_list` and `old_list` against `old_base_list`.
  Uses keyed merging when all items are maps carrying binary `"_key"` values,
  and monotone similarity-aligned positional merging otherwise.
  """
  def merge_list(fresh_list, clamped_fresh_list, old_list, old_base_list) do
    old_base_list = if is_list(old_base_list), do: old_base_list, else: []

    if keyed_list?(fresh_list, old_list, old_base_list) do
      merge_keyed_list(fresh_list, clamped_fresh_list, old_list, old_base_list)
    else
      merge_positional_list(fresh_list, clamped_fresh_list, old_list, old_base_list)
    end
  end

  defp keyed_list?(fresh_list, old_list, old_base_list) do
    lists = [fresh_list, old_list, old_base_list]
    keyed? = fn item -> match?(%{"_key" => k} when is_binary(k), item) end
    Enum.any?(lists, &Enum.any?(&1, keyed?)) and Enum.all?(lists, &Enum.all?(&1, keyed?))
  end

  defp merge_keyed_list(fresh_list, clamped_fresh_list, old_list, old_base_list) do
    fresh_by_key = keyed_items(fresh_list)

    clamped_by_key =
      if is_list(clamped_fresh_list), do: keyed_items(clamped_fresh_list), else: fresh_by_key

    old_by_key = keyed_items(old_list)
    base_by_key = keyed_items(old_base_list)

    if locally_reordered?(old_list, old_base_list) do
      {before_anchor, trailing} = anchor_remote_only(fresh_list, old_by_key, base_by_key)

      merged_old =
        Enum.flat_map(old_list, fn %{"_key" => k} = old_item ->
          prefix = Map.get(before_anchor, k, [])

          case Map.fetch(fresh_by_key, k) do
            {:ok, fresh_item} ->
              clamped_item = Map.get(clamped_by_key, k, fresh_item)
              merged = merge_map(fresh_item, clamped_item, old_item, Map.get(base_by_key, k, %{}))
              prefix ++ [merged]

            :error ->
              if Map.has_key?(base_by_key, k) and old_item == base_by_key[k],
                do: prefix,
                else: prefix ++ [old_item]
          end
        end)

      merged_old ++ trailing
    else
      {before_anchor, trailing} = anchor_local_only(old_list, fresh_by_key, base_by_key)

      merged_fresh =
        Enum.flat_map(fresh_list, fn %{"_key" => k} = fresh_item ->
          prefix = Map.get(before_anchor, k, [])

          cond do
            Map.has_key?(old_by_key, k) ->
              clamped_item = Map.get(clamped_by_key, k, fresh_item)

              merged =
                merge_map(fresh_item, clamped_item, old_by_key[k], Map.get(base_by_key, k, %{}))

              prefix ++ [merged]

            Map.has_key?(base_by_key, k) ->
              prefix

            true ->
              prefix ++ [fresh_item]
          end
        end)

      merged_fresh ++ trailing
    end
  end

  defp anchor_local_only(old_list, fresh_by_key, base_by_key) do
    anchor_by_neighbor(old_list, fresh_by_key, fn k, item ->
      not Map.has_key?(base_by_key, k) or item != base_by_key[k]
    end)
  end

  defp anchor_remote_only(fresh_list, old_by_key, base_by_key) do
    anchor_by_neighbor(fresh_list, old_by_key, fn k, _item -> not Map.has_key?(base_by_key, k) end)
  end

  defp anchor_by_neighbor(list, present_by_key, keep_fn) do
    {anchors, tail, _next} =
      list
      |> Enum.reverse()
      |> Enum.reduce({%{}, [], :end}, fn %{"_key" => k} = item, {anchors, tail, next_anchor} ->
        cond do
          Map.has_key?(present_by_key, k) -> {anchors, tail, k}
          keep_fn.(k, item) -> put_anchored(anchors, tail, next_anchor, item)
          true -> {anchors, tail, next_anchor}
        end
      end)

    {anchors, tail}
  end

  defp put_anchored(anchors, tail, :end, item), do: {anchors, [item | tail], :end}

  defp put_anchored(anchors, tail, anchor, item),
    do: {Map.update(anchors, anchor, [item], &[item | &1]), tail, anchor}

  defp locally_reordered?(old_list, old_base_list) do
    old_keys = for %{"_key" => k} <- old_list, do: k
    base_keys = for %{"_key" => k} <- old_base_list, do: k
    shared = MapSet.intersection(MapSet.new(old_keys), MapSet.new(base_keys))

    Enum.filter(old_keys, &MapSet.member?(shared, &1)) !=
      Enum.filter(base_keys, &MapSet.member?(shared, &1))
  end

  defp keyed_items(list) do
    for %{"_key" => k} = item <- list, is_binary(k), into: %{}, do: {k, item}
  end

  # ── Positional (unkeyed) three-way merge ─────────────────────────────────

  defp merge_positional_list(fresh_list, clamped_fresh_list, old_list, old_base_list) do
    fresh_len = length(fresh_list)

    clamped =
      if is_list(clamped_fresh_list) and length(clamped_fresh_list) == fresh_len,
        do: clamped_fresh_list,
        else: fresh_list

    local_align = align_monotone(old_base_list, old_list)
    remote_align = align_monotone(old_base_list, clamped)

    merge_aligned_positional(
      fresh_list,
      clamped,
      old_list,
      old_base_list,
      local_align,
      remote_align
    )
  end

  defp align_monotone([], _target), do: []
  defp align_monotone(_base, []), do: []

  defp align_monotone(base_list, target_list) do
    m = length(base_list)
    n = length(target_list)

    anchors =
      if m * n > 40_000 do
        greedy_similarity_matches(base_list, target_list)
      else
        dp_similarity_matches(base_list, target_list, m, n)
      end

    fill_equal_gaps(anchors, m, n)
  end

  defp dp_similarity_matches(base_list, target_list, m, n) do
    base_arr = List.to_tuple(base_list)
    target_arr = List.to_tuple(target_list)

    scores =
      for bi <- 0..(m - 1), fi <- 0..(n - 1), reduce: %{} do
        acc ->
          s = similarity_score(elem(base_arr, bi), elem(target_arr, fi), bi, fi, m, n)
          if s > 0.0, do: Map.put(acc, {bi, fi}, s), else: acc
      end

    dp =
      for bi <- (m - 1)..0//-1, fi <- (n - 1)..0//-1, reduce: %{} do
        acc ->
          skip_b = elem(Map.get(acc, {bi + 1, fi}, {0.0, :done}), 0)
          skip_f = elem(Map.get(acc, {bi, fi + 1}, {0.0, :done}), 0)

          {best_skip, skip_dir} =
            if skip_b >= skip_f, do: {skip_b, :skip_b}, else: {skip_f, :skip_f}

          entry =
            case Map.fetch(scores, {bi, fi}) do
              {:ok, s} ->
                take = s + elem(Map.get(acc, {bi + 1, fi + 1}, {0.0, :done}), 0)
                if take >= best_skip, do: {take, :match}, else: {best_skip, skip_dir}

              :error ->
                {best_skip, skip_dir}
            end

          Map.put(acc, {bi, fi}, entry)
      end

    backtrack_dp(dp, 0, 0, m, n, [])
  end

  defp backtrack_dp(_dp, bi, fi, m, n, acc) when bi >= m or fi >= n, do: Enum.reverse(acc)

  defp backtrack_dp(dp, bi, fi, m, n, acc) do
    case elem(Map.get(dp, {bi, fi}, {0.0, :done}), 1) do
      :match -> backtrack_dp(dp, bi + 1, fi + 1, m, n, [{bi, fi} | acc])
      :skip_b -> backtrack_dp(dp, bi + 1, fi, m, n, acc)
      :skip_f -> backtrack_dp(dp, bi, fi + 1, m, n, acc)
      :done -> Enum.reverse(acc)
    end
  end

  defp greedy_similarity_matches(base_list, target_list) do
    m = length(base_list)
    n = length(target_list)
    indexed_target = Enum.with_index(target_list)

    {pairs, _next_f} =
      base_list
      |> Enum.with_index()
      |> Enum.reduce({[], 0}, fn {b_item, bi}, {acc, next_f} ->
        best =
          indexed_target
          |> Enum.drop(next_f)
          |> Enum.map(fn {t_item, fi} ->
            {similarity_score(b_item, t_item, bi, fi, m, n), fi}
          end)
          |> Enum.max_by(&elem(&1, 0), fn -> {0.0, -1} end)

        case best do
          {s, fi} when s > 0.0 -> {[{bi, fi} | acc], fi + 1}
          _ -> {acc, next_f}
        end
      end)

    Enum.reverse(pairs)
  end

  defp fill_equal_gaps(anchors, m, n) do
    {pairs, _b, _f} =
      Enum.reduce(anchors ++ [{m, n}], {[], 0, 0}, fn {b_to, f_to}, {acc, b_from, f_from} ->
        b_gap = b_to - b_from
        f_gap = f_to - f_from

        acc =
          if b_gap > 0 and b_gap == f_gap do
            Enum.reduce(0..(b_gap - 1), acc, fn off, acc ->
              [{b_from + off, f_from + off} | acc]
            end)
          else
            acc
          end

        acc = if b_to < m and f_to < n, do: [{b_to, f_to} | acc], else: acc
        {acc, b_to + 1, f_to + 1}
      end)

    Enum.reverse(pairs)
  end

  defp similarity_score(a, b, bi, fi, m, n) do
    bonus = 0.001 * (1.0 - abs(bi - fi) / max(max(m, n), 1))

    cond do
      a == b ->
        1000.0 + bonus

      is_map(a) and is_map(b) ->
        sim = map_similarity(a, b)
        if sim > 0.0, do: sim * 100.0 + bonus, else: 0.0

      is_binary(a) and is_binary(b) and a != "" and b != "" ->
        d = String.jaro_distance(a, b)
        if d >= 0.6, do: d * 100.0 + bonus, else: 0.0

      true ->
        0.0
    end
  end

  defp map_similarity(a, b) do
    keys = MapSet.union(MapSet.new(Map.keys(a)), MapSet.new(Map.keys(b)))
    total = MapSet.size(keys)

    if total == 0 do
      0.0
    else
      sum =
        Enum.reduce(keys, 0.0, fn k, acc ->
          case {Map.fetch(a, k), Map.fetch(b, k)} do
            {{:ok, av}, {:ok, bv}} -> acc + value_similarity(av, bv)
            _ -> acc
          end
        end)

      sum / total
    end
  end

  defp value_similarity(v, v), do: 1.0

  defp value_similarity(a, b) when is_binary(a) and is_binary(b) and a != "" and b != "" do
    d = String.jaro_distance(a, b)
    if d >= 0.5, do: d, else: 0.0
  end

  defp value_similarity(a, b) when is_map(a) and is_map(b), do: map_similarity(a, b)
  defp value_similarity(_a, _b), do: 0.0

  defp merge_aligned_positional(fresh_list, clamped, old_list, old_base_list, l_align, r_align) do
    base_len = length(old_base_list)
    base_to_local = Map.new(l_align)
    base_to_remote = Map.new(r_align)

    {acc, next_f, next_l} =
      Enum.reduce(0..(base_len - 1)//1, {[], 0, 0}, fn bi, {acc, next_f, next_l} ->
        r = Map.fetch(base_to_remote, bi)
        l = Map.fetch(base_to_local, bi)
        {acc, next_f} = advance_unmatched(acc, fresh_list, next_f, r)
        {acc, next_l} = advance_unmatched(acc, old_list, next_l, l)

        acc =
          case {r, l} do
            {{:ok, fi}, {:ok, li}} ->
              merged =
                merge_element(
                  Enum.at(fresh_list, fi),
                  Enum.at(clamped, fi),
                  Enum.at(old_list, li),
                  Enum.at(old_base_list, bi)
                )

              [merged | acc]

            {:error, {:ok, li}} ->
              old_item = Enum.at(old_list, li)
              if old_item != Enum.at(old_base_list, bi), do: [old_item | acc], else: acc

            _ ->
              acc
          end

        {acc, next_f, next_l}
      end)

    trailing_remote = Enum.drop(fresh_list, next_f)
    trailing_local = Enum.drop(old_list, next_l)
    Enum.reverse(acc) ++ trailing_remote ++ Enum.reject(trailing_local, &(&1 in trailing_remote))
  end

  defp advance_unmatched(acc, list, from, {:ok, to}),
    do: {prepend_slice(acc, list, from, to), to + 1}

  defp advance_unmatched(acc, _list, from, :error), do: {acc, from}

  defp prepend_slice(acc, list, from, to) when to > from do
    Enum.reduce(from..(to - 1), acc, fn idx, acc -> [Enum.at(list, idx) | acc] end)
  end

  defp prepend_slice(acc, _list, _from, _to), do: acc

  defp merge_element(fresh, clamped, old, base) do
    cond do
      old == base -> fresh
      is_map(fresh) and is_map(old) -> merge_map(fresh, clamped, old, base)
      is_list(fresh) and is_list(old) -> merge_list(fresh, clamped, old, base)
      true -> old
    end
  end
end
