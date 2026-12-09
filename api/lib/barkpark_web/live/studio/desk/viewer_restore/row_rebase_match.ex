defmodule BarkparkWeb.Studio.Desk.ViewerRestore.RowRebaseMatch do
  @moduledoc """
  Deterministic list-index matching and provenance rebasing across remote
  `:doc_updated` frames for `ViewerRestore`.

  Matches old baseline rows to new baseline rows in strict priority order:
    1. Unique full-row restricted-diff HMAC;
    2. Unique shallow own-field HMAC (all non-child-array own fields);
    3. Unique shallow restricted-diff HMAC (restricted own fields only);
    4. Child-subset similarity tie-break within shared shallow own-field groups;
    5. Exact raw-identical deterministic pairing (preferring unchanged indices
       and marking extra raw-identical copies as remote insertions);
    6. Unique `"_key"`, unique exact visible value, and (when raw rows are
       unavailable) unique shallow visible own-field fallback.
  """

  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowProvenance
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

  @doc """
  Rebases a single list's local provenance and unseen remote-inserted base
  indices across a remote `:doc_updated` frame. Returns `{:ok, new_prov, new_rem}`
  or `:skip` when no positional provenance is needed.
  """
  def rebase_list_provenance({old_v, new_v, raw_v, local_v}, path, old_prov, old_rem, tags) do
    needs_prov? =
      RowTags.trackable_map_list?(new_v) or is_list(old_prov) or MapSet.size(old_rem) > 0

    cond do
      is_list(local_v) and local_v == new_v and not RowTags.has_pending_provenance?(tags, path) ->
        :skip

      not needs_prov? ->
        :skip

      true ->
        prov = resolve_old_prov(old_prov, old_v, local_v)
        prefer_old = locally_edited_old_indices(prov, old_v, local_v)
        old_to_new = map_rebased_indices(old_v, new_v, raw_v, path, tags, prefer_old)

        if is_list(prov) and
             (map_size(old_to_new) > 0 or old_v == [] or new_v == [] or
                RowDigest.restricted_or_ambiguous_list?(old_v, new_v, raw_v, path, tags)) do
          {:ok, remap_prov(prov, old_to_new, old_v, local_v),
           compute_remote_inserted(old_to_new, old_rem, length(new_v))}
        else
          :skip
        end
    end
  end

  @doc """
  Matches a single row `old_bi` from `old_l` into `new_l` across a remote
  `:doc_updated` rebase using the same tiered matcher as `map_rebased_indices/6`,
  falling back to unique content or target-subpath equality when unmatched.
  """
  def match_rebased_item({old_l, new_l, raw_l}, item_info, rest, old_prefix, tags),
    do: match_rebased_item({old_l, new_l, raw_l, nil}, item_info, rest, old_prefix, tags)

  def match_rebased_item({old_l, new_l, raw_l, local_l}, {old_bi, _, key} = info, rest, pfx, tags) do
    cond do
      RowDigest.list_unchanged?(old_l, new_l, raw_l, pfx, tags) ->
        {:ok, Enum.at(new_l, old_bi), old_bi}

      is_binary(key) and RowTags.unique_keyed_map_list?(new_l) ->
        case Enum.find_index(new_l, &match?(%{"_key" => ^key}, &1)) do
          nil -> :error
          bi -> {:ok, Enum.at(new_l, bi), bi}
        end

      true ->
        old_prov = is_map(tags) && get_in(tags, [:local_base_indices, pfx])

        prefer_old =
          locally_edited_old_indices(resolve_old_prov(old_prov, old_l, local_l), old_l, local_l)

        rebased = map_rebased_indices(old_l, new_l, raw_l, pfx, tags, prefer_old)

        case Map.fetch(rebased, old_bi) do
          {:ok, new_bi} ->
            {:ok, Enum.at(new_l, new_bi), new_bi}

          :error ->
            match_rebased_by_content({old_l, new_l, raw_l}, info, rest, pfx, tags, rebased)
        end
    end
  end

  @doc """
  Computes a one-to-one mapping `%{old_index => new_index}` between `old_l` and
  `new_l` across a remote `:doc_updated` rebase.
  """
  def map_rebased_indices(old_l, new_l, raw_l, old_prefix, tags, prefer_old \\ MapSet.new())

  def map_rebased_indices(old_l, new_l, raw_l, old_prefix, tags, prefer_old)
      when is_list(old_l) and is_list(new_l) do
    cond do
      RowDigest.list_unchanged?(old_l, new_l, raw_l, old_prefix, tags) ->
        for i <- 0..(length(old_l) - 1)//1, into: %{}, do: {i, i}

      RowTags.unique_keyed_map_list?(old_l) and RowTags.unique_keyed_map_list?(new_l) ->
        new_by_k = for {%{"_key" => k}, ni} <- Enum.with_index(new_l), into: %{}, do: {k, ni}

        for {%{"_key" => k}, oi} <- Enum.with_index(old_l),
            ni = Map.get(new_by_k, k),
            is_integer(ni),
            into: %{},
            do: {oi, ni}

      true ->
        {old_full, new_full, old_shallow, new_shallow, old_raw, new_raw} =
          resolve_tag_lists(old_l, new_l, raw_l, old_prefix, tags)

        old_rest = RowDigest.extract_restricted_tags(old_shallow)
        new_rest = RowDigest.extract_restricted_tags(new_shallow)
        restricted_tags = {old_full, new_full, old_rest, new_rest}
        ctx = {old_l, new_l, raw_l, old_prefix, tags}

        {id_old, id_new} =
          if is_list(old_raw) and is_list(new_raw),
            do: {old_raw, new_raw},
            else: {old_full, new_full}

        {%{}, MapSet.new(), MapSet.new()}
        |> match_unique_tag_lists(old_raw, new_raw)
        |> match_unique_tag_lists(old_full, new_full)
        |> match_unique_tag_lists(
          RowDigest.extract_own_tags(old_shallow),
          RowDigest.extract_own_tags(new_shallow)
        )
        |> match_unique_tag_lists(old_rest, new_rest)
        |> match_child_subset_ties(ctx, old_shallow, new_shallow)
        |> match_raw_identical(old_l, new_l, id_old, id_new, prefer_old)
        |> match_rebased_unique(old_l, new_l, &row_key/1, nil)
        |> match_rebased_unique(old_l, new_l, &{:val, &1}, restricted_tags)
        |> maybe_match_shallow_visible(old_l, new_l, old_shallow, new_shallow, restricted_tags)
        |> elem(0)
    end
  end

  defp resolve_tag_lists(old_l, new_l, raw_l, old_prefix, tags) do
    salt = is_map(tags) && tags[:salt]
    has_raw? = is_binary(salt) and is_list(raw_l) and length(raw_l) == length(new_l)
    new_full = if has_raw?, do: RowDigest.tag_list(raw_l, new_l, salt)
    new_shallow = if has_raw?, do: RowDigest.shallow_tag_list(raw_l, new_l, salt)
    new_raw = if has_raw?, do: RowDigest.raw_tag_list(raw_l, salt)
    old_full = resolve_old_full_tags(old_l, old_prefix, tags, has_raw?)
    old_shallow = is_map(tags) && get_in(tags, [:shallow_tags, old_prefix])
    old_raw = resolve_old_raw_tags(old_l, old_prefix, tags)
    {old_full, new_full, old_shallow, new_shallow, old_raw, new_raw}
  end

  defp resolve_old_raw_tags(old_l, old_prefix, %{} = tags) do
    case get_in(tags, [:raw_tags, old_prefix]) do
      list when is_list(list) and length(list) == length(old_l) -> list
      _ -> nil
    end
  end

  defp resolve_old_raw_tags(_old_l, _old_prefix, _tags), do: nil

  defp resolve_old_full_tags(old_l, old_prefix, %{} = tags, has_raw?) do
    case get_in(tags, [:base_tags, old_prefix]) do
      list when is_list(list) and length(list) == length(old_l) ->
        list

      nil ->
        if has_raw? and is_map(tags[:base_tags]) and RowTags.unique_keyed_map_list?(old_l),
          do: List.duplicate(nil, length(old_l))

      _ ->
        nil
    end
  end

  defp resolve_old_full_tags(_old_l, _old_prefix, _tags, _has_raw?), do: nil

  defp match_unique_tag_lists(state, old_tags, new_tags)
       when is_list(old_tags) and is_list(new_tags) do
    match_rebased_unique(state, old_tags, new_tags, &if(is_binary(&1), do: &1), nil)
  end

  defp match_unique_tag_lists(state, _old_tags, _new_tags), do: state

  defp match_child_subset_ties(state, ctx, old_sh, new_sh) do
    state
    |> match_subset_by_tags(
      ctx,
      RowDigest.extract_own_tags(old_sh),
      RowDigest.extract_own_tags(new_sh)
    )
    |> match_subset_by_tags(
      ctx,
      RowDigest.extract_restricted_tags(old_sh),
      RowDigest.extract_restricted_tags(new_sh)
    )
    |> maybe_match_subset_by_visible(ctx, old_sh, new_sh)
  end

  defp match_subset_by_tags({_m, uo, un} = state, ctx, old_tags, new_tags)
       when is_list(old_tags) and is_list(new_tags) do
    key_fn = &if(is_binary(&1), do: &1)

    RowDigest.match_child_subset_groups(
      state,
      group_unused_by(old_tags, uo, key_fn),
      group_unused_by(new_tags, un, key_fn),
      ctx
    )
  end

  defp match_subset_by_tags(state, _ctx, _old_t, _new_t), do: state

  defp maybe_match_subset_by_visible(
         {_m, uo, un} = state,
         {old_l, new_l, _, _, _} = ctx,
         osh,
         nsh
       )
       when is_nil(osh) or is_nil(nsh) do
    RowDigest.match_child_subset_groups(
      state,
      group_unused_by(old_l, uo, &RowDigest.shallow_own_fields/1),
      group_unused_by(new_l, un, &RowDigest.shallow_own_fields/1),
      ctx
    )
  end

  defp maybe_match_subset_by_visible(state, _ctx, _osh, _nsh), do: state

  defp match_raw_identical({m, uo, un}, old_l, new_l, old_full, new_full, prefer_old)
       when is_list(old_full) and is_list(new_full) and
              length(old_full) == length(old_l) and length(new_full) == length(new_l) do
    o_groups = group_unused_by(Enum.zip(old_l, old_full), uo, & &1)
    n_groups = group_unused_by(Enum.zip(new_l, new_full), un, & &1)

    Enum.reduce(o_groups, {m, uo, un}, fn {sig, old_idxs}, {acc_m, acc_uo, acc_un} ->
      case Map.get(n_groups, sig) do
        new_idxs when is_list(new_idxs) and new_idxs != [] ->
          old_sorted = Enum.sort(old_idxs)
          new_sorted = Enum.sort(new_idxs)
          selected_old = select_raw_old_indices(old_sorted, new_sorted, prefer_old)
          pairs = pair_identical_positions(selected_old, new_sorted)

          Enum.reduce(pairs, {acc_m, acc_uo, acc_un}, fn {oi, ni}, {m2, uo2, un2} ->
            {Map.put(m2, oi, ni), MapSet.put(uo2, oi), MapSet.put(un2, ni)}
          end)

        _ ->
          {acc_m, acc_uo, acc_un}
      end
    end)
  end

  defp match_raw_identical(state, _old_l, _new_l, _old_full, _new_full, _prefer_old), do: state

  defp select_raw_old_indices(old_sorted, new_sorted, _prefer_old)
       when length(old_sorted) <= length(new_sorted),
       do: old_sorted

  defp select_raw_old_indices(old_sorted, new_sorted, prefer_old) do
    new_set = MapSet.new(new_sorted)

    old_sorted
    |> Enum.sort_by(fn oi ->
      {if(MapSet.member?(prefer_old, oi), do: 0, else: 1),
       if(MapSet.member?(new_set, oi), do: 0, else: 1), oi}
    end)
    |> Enum.take(length(new_sorted))
    |> Enum.sort()
  end

  defp pair_identical_positions(old_sorted, new_sorted) do
    new_set = MapSet.new(new_sorted)
    unchanged = for oi <- old_sorted, MapSet.member?(new_set, oi), do: {oi, oi}
    unchanged_set = MapSet.new(unchanged, &elem(&1, 0))
    rem_old = Enum.reject(old_sorted, &MapSet.member?(unchanged_set, &1))
    rem_new = Enum.reject(new_sorted, &MapSet.member?(unchanged_set, &1))

    {rest_pairs, _} =
      Enum.map_reduce(rem_old, rem_new, fn oi, avail ->
        ni = Enum.min_by(avail, fn candidate -> {abs(candidate - oi), candidate} end)
        {{oi, ni}, List.delete(avail, ni)}
      end)

    unchanged ++ rest_pairs
  end

  defp maybe_match_shallow_visible(state, old_l, new_l, old_sh, new_sh, rtags)
       when is_nil(old_sh) or is_nil(new_sh) do
    match_rebased_unique(
      state,
      old_l,
      new_l,
      &{:shallow_vis, RowDigest.shallow_own_fields(&1)},
      rtags
    )
  end

  defp maybe_match_shallow_visible(state, _old_l, _new_l, _old_sh, _new_sh, _rtags), do: state

  defp row_key(%{"_key" => k}) when is_binary(k), do: {:key, k}
  defp row_key(_), do: nil

  defp match_rebased_unique({acc, used_o, used_n}, old_l, new_l, key_fn, rtags) do
    old_by_k = group_unused_by(old_l, MapSet.new(), key_fn)
    new_by_k = group_unused_by(new_l, MapSet.new(), key_fn)

    Enum.reduce(old_by_k, {acc, used_o, used_n}, fn
      {k, [oi]}, {m, uo, un} ->
        case Map.get(new_by_k, k) do
          [ni] ->
            if not MapSet.member?(uo, oi) and not MapSet.member?(un, ni) and
                 not restricted_pair?(rtags, oi, ni),
               do: {Map.put(m, oi, ni), MapSet.put(uo, oi), MapSet.put(un, ni)},
               else: {m, uo, un}

          _ ->
            {m, uo, un}
        end

      _, state ->
        state
    end)
  end

  defp restricted_pair?(nil, _oi, _ni), do: false

  defp restricted_pair?({old_full, new_full, old_rest, new_rest}, oi, ni) do
    row_has_restricted_tag?(old_full, old_rest, oi) or
      row_has_restricted_tag?(new_full, new_rest, ni)
  end

  defp row_has_restricted_tag?(full_tags, rest_tags, idx) do
    (is_list(full_tags) and is_binary(Enum.at(full_tags, idx))) or
      (is_list(rest_tags) and is_binary(Enum.at(rest_tags, idx)))
  end

  defp group_unused_by(list, used, key_fn) do
    list
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {item, idx}, acc ->
      with false <- MapSet.member?(used, idx),
           k when not is_nil(k) <- key_fn.(item) do
        Map.update(acc, k, [idx], &[idx | &1])
      else
        _ -> acc
      end
    end)
  end

  defp locally_edited_old_indices(prov, old_v, local_v)
       when is_list(prov) and is_list(old_v) and is_list(local_v) do
    prov
    |> Enum.with_index()
    |> Enum.reduce(MapSet.new(), fn
      {bi, li}, acc when is_integer(bi) ->
        if Enum.at(local_v, li) != Enum.at(old_v, bi), do: MapSet.put(acc, bi), else: acc

      _, acc ->
        acc
    end)
  end

  defp locally_edited_old_indices(_prov, _old_v, _local_v), do: MapSet.new()

  defp resolve_old_prov(prov, _old_v, local_v)
       when is_list(prov) and (is_nil(local_v) or length(prov) == length(local_v)),
       do: prov

  defp resolve_old_prov(_prov, old_v, nil), do: Enum.to_list(0..(length(old_v) - 1)//1)

  defp resolve_old_prov(_prov, old_v, local_v) when is_list(local_v) do
    cond do
      RowTags.unique_keyed_map_list?(old_v) ->
        by_k = for {%{"_key" => k}, bi} <- Enum.with_index(old_v), into: %{}, do: {k, bi}

        {prov, _used} =
          Enum.map_reduce(local_v, MapSet.new(), fn item, used ->
            k = if is_map(item), do: Map.get(item, "_key")
            bi = if is_binary(k), do: Map.get(by_k, k)

            if is_integer(bi) and not MapSet.member?(used, bi),
              do: {bi, MapSet.put(used, bi)},
              else: {:new, used}
          end)

        prov

      length(local_v) == length(old_v) ->
        Enum.to_list(0..(length(old_v) - 1)//1)

      true ->
        nil
    end
  end

  defp remap_prov(prov, old_to_new, old_v, local_v) do
    prov
    |> Enum.with_index()
    |> Enum.map(fn
      {bi, li} when is_integer(bi) ->
        case Map.fetch(old_to_new, bi) do
          {:ok, new_bi} ->
            new_bi

          :error ->
            if is_list(local_v) and Enum.at(local_v, li) == Enum.at(old_v, bi),
              do: :dropped,
              else: :new
        end

      {other, _li} ->
        other
    end)
  end

  defp compute_remote_inserted(old_to_new, old_rem, new_len) do
    matched_new = old_to_new |> Map.values() |> MapSet.new()

    carried =
      for old_bi <- old_rem,
          new_bi = Map.get(old_to_new, old_bi),
          is_integer(new_bi),
          into: MapSet.new(),
          do: new_bi

    newly =
      for new_bi <- 0..(new_len - 1)//1,
          not MapSet.member?(matched_new, new_bi),
          into: MapSet.new(),
          do: new_bi

    MapSet.union(carried, newly)
  end

  defp match_rebased_by_content(
         {old_l, new_l, raw_l},
         {old_bi, old_item, key},
         rest,
         pfx,
         tags,
         rebased
       ) do
    {old_full, new_full, old_sh, new_sh, _old_raw, _new_raw} =
      resolve_tag_lists(old_l, new_l, raw_l, pfx, tags)

    old_rest = RowDigest.extract_restricted_tags(old_sh)
    new_rest = RowDigest.extract_restricted_tags(new_sh)

    if row_has_restricted_tag?(old_full, old_rest, old_bi) do
      :error
    else
      pools = {pool_by_key(old_l, key), pool_by_key(new_l, key)}
      guard = {old_bi, MapSet.new(Map.values(rebased)), new_full, new_rest}

      case match_unique_in_pools(pools, &(&1 == old_item), guard) do
        {:ok, _, _} = ok -> ok
        :none when rest != [] -> match_unique_subpath(pools, old_item, rest, guard)
        _ -> :error
      end
    end
  end

  defp match_unique_subpath(pools, old_item, rest, guard) do
    with target when not is_nil(target) <- RowProvenance.value_at_canon_path(old_item, rest),
         {:ok, _, _} = ok <-
           match_unique_in_pools(
             pools,
             &(RowProvenance.value_at_canon_path(&1, rest) == target),
             guard
           ),
         do: ok,
         else: (_ -> :error)
  end

  defp pool_by_key(list, key) when is_binary(key),
    do: for({%{"_key" => ^key} = item, i} <- Enum.with_index(list), do: {item, i})

  defp pool_by_key(list, _key), do: Enum.with_index(list)

  defp match_unique_in_pools({old_p, new_p}, pred, {old_bi, matched_new, new_full, new_rest}) do
    case {Enum.filter(old_p, &pred.(elem(&1, 0))), Enum.filter(new_p, &pred.(elem(&1, 0)))} do
      {[{_, ^old_bi}], [{item, bi}]} ->
        if not MapSet.member?(matched_new, bi) and
             not row_has_restricted_tag?(new_full, new_rest, bi),
           do: {:ok, item, bi},
           else: :error

      {_, []} ->
        :none

      _ ->
        :error
    end
  end
end
