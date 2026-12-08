defmodule BarkparkWeb.Studio.Desk.ViewerRestore.RowChildSubset do
  @moduledoc """
  Child-subset similarity tie-breaking for `ViewerRestore` when multiple parent
  rows share identical shallow own-field HMACs.

  Enforces two fail-closed invariants:
    1. A child (whether an opaque child HMAC tag or a visible child map on
       unrestricted rows) only contributes evidence when it uniquely identifies
       ONE parent in the full pre-match `old_l` AND ONE parent in the full
       pre-match `new_l` (parent-ownership count == 1 in both full lists).
    2. Visible child-overlap fallback is NEVER allowed when either the old row
       or the new row carries any restricted tag (full HMAC, shallow restricted
       HMAC, or restricted child tag) without an exact full-HMAC match.
  """

  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

  @doc """
  Computes child-subset overlap between an old parent row at `old_bi` in `old_l`
  and a candidate `(new_item, raw_item)` when parents tie on shallow own-fields.
  """
  def child_subset_score(old_l, old_bi, new_item, raw_item, old_prefix, tags, ownership \\ nil)

  def child_subset_score(old_l, old_bi, new_item, raw_item, old_prefix, tags, ownership)
      when is_list(old_l) and is_map(new_item) do
    ownership =
      ownership ||
        build_ownership_index(
          old_l,
          [new_item],
          if(is_map(raw_item), do: [raw_item]),
          old_prefix,
          tags
        )

    old_item = Enum.at(old_l, old_bi)
    salt = is_map(tags) && tags[:salt]
    base_tags = if is_map(tags), do: tags[:base_tags] || %{}, else: %{}
    raw_tags = if is_map(tags), do: tags[:raw_tags] || %{}, else: %{}
    parent_prefixes = candidate_parent_prefixes(old_l, old_item, old_bi, old_prefix)

    child_tag_groups = collect_child_tag_groups(base_tags, raw_tags, parent_prefixes)

    {has_hmac?, hmac_overlap} =
      Enum.reduce(child_tag_groups, {false, 0}, fn {rel_path, {old_base, old_raw}},
                                                   {seen_hmac, total} ->
        if old_base == [] and old_raw == [] do
          {seen_hmac, total}
        else
          base_ov =
            child_hmac_overlap(
              old_base,
              new_item,
              raw_item,
              rel_path,
              :base,
              salt,
              ownership.hmac
            )

          raw_ov =
            child_hmac_overlap(
              old_raw,
              new_item,
              raw_item,
              rel_path,
              :raw,
              salt,
              ownership.hmac
            )

          overlap = max(base_ov, raw_ov)
          {seen_hmac or old_base != [] or raw_ov > 0, total + overlap}
        end
      end)

    cond do
      has_hmac? ->
        {:hmac, hmac_overlap}

      restricted_tag_mismatch?(old_bi, old_prefix, new_item, raw_item, tags) ->
        {:hmac, 0}

      true ->
        {:visible, visible_child_overlap(old_item, new_item, [], ownership.visible)}
    end
  end

  def child_subset_score(_old_l, _old_bi, _new_item, _raw_item, _old_prefix, _tags, _ownership),
    do: {:visible, 0}

  @doc """
  Breaks ties within `{key => old_idxs}` / `{key => new_idxs}` shallow-field
  groups using `child_subset_score/7` with full pre-match parent-ownership
  counts, adding mutually-unique strict winners to `{m, uo, un}`.
  """
  def match_child_subset_groups(state, o_groups, n_groups, {old_l, new_l, raw_l, prefix, tags}) do
    ownership = build_ownership_index(old_l, new_l, raw_l, prefix, tags)

    Enum.reduce(o_groups, state, fn {k, old_idxs}, {acc_m, acc_uo, acc_un} ->
      case Map.get(n_groups, k) do
        new_idxs when is_list(new_idxs) and new_idxs != [] ->
          picks =
            for oi <- old_idxs,
                best_ni =
                  unique_best_child(oi, new_idxs, old_l, new_l, raw_l, prefix, tags, ownership),
                is_integer(best_ni),
                do: {oi, best_ni}

          ni_counts = Enum.frequencies_by(picks, &elem(&1, 1))

          Enum.reduce(picks, {acc_m, acc_uo, acc_un}, fn {oi, ni}, {m, uo, un} ->
            if Map.get(ni_counts, ni) == 1 and not MapSet.member?(uo, oi) and
                 not MapSet.member?(un, ni) do
              {Map.put(m, oi, ni), MapSet.put(uo, oi), MapSet.put(un, ni)}
            else
              {m, uo, un}
            end
          end)

        _ ->
          {acc_m, acc_uo, acc_un}
      end
    end)
  end

  defp unique_best_child(oi, new_idxs, old_l, new_l, raw_l, old_prefix, tags, ownership) do
    scored =
      for ni <- new_idxs do
        raw_item = if is_list(raw_l), do: Enum.at(raw_l, ni)

        {_kind, count} =
          child_subset_score(old_l, oi, Enum.at(new_l, ni), raw_item, old_prefix, tags, ownership)

        {ni, count}
      end

    max_count = scored |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0 end)

    if max_count > 0 do
      case Enum.filter(scored, fn {_ni, c} -> c == max_count end) do
        [{best_ni, _}] -> best_ni
        _ -> nil
      end
    else
      nil
    end
  end

  defp build_ownership_index(old_l, new_l, raw_l, old_prefix, tags) do
    salt = is_map(tags) && tags[:salt]
    base_tags = if is_map(tags), do: tags[:base_tags] || %{}, else: %{}
    raw_tags = if is_map(tags), do: tags[:raw_tags] || %{}, else: %{}
    {old_hmac, rel_paths} = old_hmac_parent_counts(old_l, old_prefix, base_tags, raw_tags)
    new_hmac = new_hmac_parent_counts(new_l, raw_l, rel_paths, salt)

    %{
      hmac: {old_hmac, new_hmac},
      visible: {visible_child_parent_counts(old_l), visible_child_parent_counts(new_l)}
    }
  end

  defp collect_child_tag_groups(base_tags, raw_tags, parent_prefixes) do
    groups =
      Enum.reduce(base_tags, %{}, fn
        {path, child_tags}, acc when is_list(child_tags) ->
          case relative_child_path(path, parent_prefixes) do
            {:ok, rel_path} ->
              bins = Enum.filter(child_tags, &is_binary/1)
              Map.update(acc, rel_path, {bins, []}, fn {_b, r} -> {bins, r} end)

            :error ->
              acc
          end

        _, acc ->
          acc
      end)

    Enum.reduce(raw_tags, groups, fn
      {path, child_tags}, acc when is_list(child_tags) ->
        case relative_child_path(path, parent_prefixes) do
          {:ok, rel_path} ->
            bins = Enum.filter(child_tags, &is_binary/1)
            Map.update(acc, rel_path, {[], bins}, fn {b, _r} -> {b, bins} end)

          :error ->
            acc
        end

      _, acc ->
        acc
    end)
  end

  defp old_hmac_parent_counts(old_l, old_prefix, base_tags, raw_tags) when is_list(old_l) do
    old_l
    |> Enum.with_index()
    |> Enum.reduce({%{}, MapSet.new()}, fn {old_item, oi}, {owners, paths} ->
      prefixes = candidate_parent_prefixes(old_l, old_item, oi, old_prefix)

      {parent_keys, paths} =
        collect_old_tag_map_keys(base_tags, :base, prefixes, {MapSet.new(), paths})

      {parent_keys, paths} =
        collect_old_tag_map_keys(raw_tags, :raw, prefixes, {parent_keys, paths})

      {increment_owners(owners, parent_keys), paths}
    end)
  end

  defp old_hmac_parent_counts(_old_l, _old_prefix, _base_tags, _raw_tags),
    do: {%{}, MapSet.new()}

  defp collect_old_tag_map_keys(tag_map, kind, prefixes, init) do
    Enum.reduce(tag_map, init, fn
      {path, child_tags}, {pkeys, p_acc} when is_list(child_tags) ->
        case relative_child_path(path, prefixes) do
          {:ok, rel_path} ->
            pkeys =
              Enum.reduce(child_tags, pkeys, fn
                tag, acc when is_binary(tag) -> MapSet.put(acc, {kind, rel_path, tag})
                _, acc -> acc
              end)

            {pkeys, MapSet.put(p_acc, rel_path)}

          :error ->
            {pkeys, p_acc}
        end

      _, acc ->
        acc
    end)
  end

  defp new_hmac_parent_counts(new_l, raw_l, rel_paths, salt)
       when is_binary(salt) and is_list(new_l) and is_list(raw_l) and
              length(raw_l) == length(new_l) do
    if MapSet.size(rel_paths) == 0 do
      %{}
    else
      Enum.zip(new_l, raw_l)
      |> Enum.reduce(%{}, fn {new_item, raw_item}, owners ->
        parent_keys =
          Enum.reduce(rel_paths, MapSet.new(), fn rel_path, pkeys ->
            new_child = map_path_get(new_item, rel_path)
            raw_child = map_path_get(raw_item, rel_path)

            pkeys =
              add_new_child_keys(
                pkeys,
                RowDigest.tag_list(raw_child, new_child, salt),
                :base,
                rel_path
              )

            add_new_child_keys(
              pkeys,
              restricted_raw_child_tags(raw_child, new_child, salt),
              :raw,
              rel_path
            )
          end)

        increment_owners(owners, parent_keys)
      end)
    end
  end

  defp new_hmac_parent_counts(_new_l, _raw_l, _rel_paths, _salt), do: %{}

  defp add_new_child_keys(pkeys, tags, kind, rel_path) when is_list(tags) do
    Enum.reduce(tags, pkeys, fn
      tag, acc when is_binary(tag) -> MapSet.put(acc, {kind, rel_path, tag})
      _, acc -> acc
    end)
  end

  defp add_new_child_keys(pkeys, _tags, _kind, _rel_path), do: pkeys

  defp visible_child_parent_counts(list) when is_list(list) do
    Enum.reduce(list, %{}, fn item, owners ->
      increment_owners(owners, collect_visible_children(item, [], MapSet.new()))
    end)
  end

  defp visible_child_parent_counts(_other), do: %{}

  defp collect_visible_children(map, path, acc) when is_map(map) do
    Enum.reduce(map, acc, fn {k, v}, set ->
      sub_path = path ++ [k]

      cond do
        is_list(v) ->
          v
          |> extract_child_maps()
          |> Enum.reduce(set, &MapSet.put(&2, {sub_path, &1}))

        is_map(v) ->
          collect_visible_children(v, sub_path, set)

        true ->
          set
      end
    end)
  end

  defp collect_visible_children(_other, _path, acc), do: acc

  defp increment_owners(owners, parent_keys) do
    Enum.reduce(parent_keys, owners, fn key, acc -> Map.update(acc, key, 1, &(&1 + 1)) end)
  end

  defp restricted_tag_mismatch?(old_bi, old_prefix, new_item, raw_item, tags) do
    salt = is_map(tags) && tags[:salt]
    old_full = list_at(is_map(tags) && get_in(tags, [:base_tags, old_prefix]), old_bi)

    old_rest =
      list_at(
        is_map(tags) &&
          RowDigest.extract_restricted_tags(get_in(tags, [:shallow_tags, old_prefix])),
        old_bi
      )

    new_full =
      if is_binary(salt) and is_map(raw_item), do: RowDigest.tag_item(raw_item, new_item, salt)

    new_rest =
      case (is_binary(salt) and is_map(raw_item)) &&
             RowDigest.shallow_tag_item(raw_item, new_item, salt) do
        {_own, rest} -> rest
        _ -> nil
      end

    old_raw = list_at(is_map(tags) && get_in(tags, [:raw_tags, old_prefix]), old_bi)

    new_raw =
      if is_binary(salt) and is_map(raw_item), do: RowDigest.raw_tag_item(raw_item, salt)

    has_restricted? =
      is_binary(old_full) or is_binary(old_rest) or is_binary(new_full) or is_binary(new_rest)

    full_match? =
      (is_binary(old_full) and old_full == new_full) or
        (is_binary(old_raw) and old_raw == new_raw)

    has_restricted? and not full_match?
  end

  defp list_at(list, idx) when is_list(list) and is_integer(idx) and idx >= 0,
    do: Enum.at(list, idx)

  defp list_at(_list, _idx), do: nil

  defp candidate_parent_prefixes(old_l, old_item, old_bi, old_prefix) do
    idx_prefix = old_prefix ++ [{:idx, old_bi}]

    case old_item do
      %{"_key" => k} when is_binary(k) ->
        key_prefix = old_prefix ++ [{:key, k}]

        if RowTags.unique_keyed_map_list?(old_l),
          do: [key_prefix, idx_prefix],
          else: [idx_prefix, key_prefix]

      _ ->
        [idx_prefix]
    end
  end

  defp relative_child_path(path, parent_prefixes) when is_list(path) do
    Enum.find_value(parent_prefixes, :error, fn prefix ->
      if List.starts_with?(path, prefix) do
        rel = Enum.drop(path, length(prefix))
        if rel != [] and Enum.all?(rel, &is_binary/1), do: {:ok, rel}
      end
    end)
  end

  defp relative_child_path(_path, _prefixes), do: :error

  defp child_hmac_overlap(
         old_non_nil,
         new_item,
         raw_item,
         rel_path,
         kind,
         salt,
         {old_owners, new_owners}
       )
       when old_non_nil != [] and is_binary(salt) and is_map(raw_item) do
    new_child = map_path_get(new_item, rel_path)
    raw_child = map_path_get(raw_item, rel_path)

    new_tags =
      case kind do
        :base -> RowDigest.tag_list(raw_child, new_child, salt)
        :raw -> restricted_raw_child_tags(raw_child, new_child, salt)
      end

    case new_tags do
      list when is_list(list) ->
        unique? = fn tag ->
          Map.get(old_owners, {kind, rel_path, tag}) == 1 and
            Map.get(new_owners, {kind, rel_path, tag}) == 1
        end

        multiset_overlap(
          Enum.filter(old_non_nil, unique?),
          Enum.filter(list, &(is_binary(&1) and unique?.(&1)))
        )

      _ ->
        0
    end
  end

  defp child_hmac_overlap(_old_non_nil, _new_item, _raw_item, _rel_path, _kind, _salt, _owners),
    do: 0

  # Only child rows that actually carry hidden/restricted fields under the
  # current viewer may contribute `:raw` child HMAC evidence; purely public
  # child rows must stay subject to `restricted_tag_mismatch?/5` fail-closed
  # checks (P2 #36c).
  defp restricted_raw_child_tags(raw_child, new_child, salt)
       when is_list(raw_child) and is_list(new_child) and length(raw_child) == length(new_child) do
    Enum.zip_with(raw_child, new_child, fn r_item, n_item ->
      if is_binary(RowDigest.tag_item(r_item, n_item, salt)),
        do: RowDigest.raw_tag_item(r_item, salt)
    end)
  end

  defp restricted_raw_child_tags(_raw_child, _new_child, _salt), do: nil

  defp map_path_get(val, []), do: val
  defp map_path_get(%{} = map, [k | rest]), do: map_path_get(Map.get(map, k), rest)
  defp map_path_get(_val, _path), do: nil

  defp visible_child_overlap(old_item, new_item, path, {old_owners, new_owners} = vis_owners)
       when is_map(old_item) and is_map(new_item) do
    Enum.reduce(old_item, 0, fn {k, old_v}, acc ->
      new_v = Map.get(new_item, k)
      sub_path = path ++ [k]

      cond do
        is_list(old_v) and is_list(new_v) ->
          old_maps = extract_child_maps(old_v)
          new_maps = extract_child_maps(new_v)

          if old_maps != [] and new_maps != [] do
            unique? = fn child ->
              Map.get(old_owners, {sub_path, child}) == 1 and
                Map.get(new_owners, {sub_path, child}) == 1
            end

            acc + multiset_overlap(Enum.filter(old_maps, unique?), Enum.filter(new_maps, unique?))
          else
            acc
          end

        is_map(old_v) and is_map(new_v) ->
          acc + visible_child_overlap(old_v, new_v, sub_path, vis_owners)

        true ->
          acc
      end
    end)
  end

  defp visible_child_overlap(_old_item, _new_item, _path, _vis_owners), do: 0

  defp extract_child_maps(list) when is_list(list) do
    Enum.flat_map(list, fn
      item when is_map(item) -> [item]
      nested when is_list(nested) -> extract_child_maps(nested)
      _other -> []
    end)
  end

  defp multiset_overlap(list_a, list_b) do
    counts_a = Enum.frequencies(list_a)
    counts_b = Enum.frequencies(list_b)

    Enum.reduce(counts_a, 0, fn {val, ca}, acc ->
      acc + min(ca, Map.get(counts_b, val, 0))
    end)
  end
end
