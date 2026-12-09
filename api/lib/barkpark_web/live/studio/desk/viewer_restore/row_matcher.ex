defmodule BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher do
  @moduledoc """
  Tie-safe maximum-weight one-to-one bipartite matching for unkeyed list rows
  that could not be paired by authoritative HMAC tags or exact visible equality.

  Allows crossing pairs (so local reorders preserve restricted data) while
  refusing to guess across exact content-similarity ties on shortened lists
  unless a preference uniquely disambiguates the tie, and reports tied base
  indices so promotion never drops unmapped stored rows on a tie.
  """

  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowRebaseMatch

  defdelegate rebase_list_provenance(vals, path, old_prov, old_rem, tags), to: RowRebaseMatch
  defdelegate match_rebased_item(lists, item_info, rest, old_prefix, tags), to: RowRebaseMatch
  defdelegate map_rebased_indices(old_l, new_l, raw_l, old_prefix, tags), to: RowRebaseMatch

  defdelegate map_rebased_indices(old_l, new_l, raw_l, old_prefix, tags, prefer_old),
    to: RowRebaseMatch

  @doc """
  Aligns remaining unmatched indices between `base_list` and `target_list`
  using unique full-row and shallow HMAC tags, exact visible matches, and
  tie-safe maximum-weight bipartite matching. Returns `{pairs, tied_base}`.
  """
  def align_remaining(
        base_list,
        target_list,
        used_b,
        used_t,
        b_tags,
        t_tags,
        {b_shallow, t_shallow} = shallow_pair,
        prefer_base,
        has_prov?,
        opts \\ []
      ) do
    m = length(base_list)
    n = length(target_list)
    {b_raw, t_raw} = raw_pair = Keyword.get(opts, :raw_pair, {nil, nil})
    child_ctx = Keyword.get(opts, :child_ctx)

    {raw_pairs, used_b, used_t} = lock_unique_tags(b_raw, t_raw, used_b, used_t)
    {full_pairs, used_b, used_t} = lock_unique_tags(b_tags, t_tags, used_b, used_t)

    {own_pairs, used_b, used_t} =
      lock_unique_tags(
        RowDigest.extract_own_tags(b_shallow),
        RowDigest.extract_own_tags(t_shallow),
        used_b,
        used_t
      )

    {rest_pairs, used_b, used_t} =
      lock_unique_tags(
        RowDigest.extract_restricted_tags(b_shallow),
        RowDigest.extract_restricted_tags(t_shallow),
        used_b,
        used_t
      )

    {child_pairs, used_b, used_t} =
      lock_child_subset_ties(used_b, used_t, b_shallow, t_shallow, child_ctx)

    tag_pairs = raw_pairs ++ full_pairs ++ own_pairs ++ rest_pairs ++ child_pairs

    {exact_pairs, used_b, used_t} =
      lock_exact_matches(
        base_list,
        target_list,
        used_b,
        used_t,
        b_tags,
        t_tags,
        shallow_pair,
        raw_pair
      )

    rem_b = for bi <- 0..(m - 1)//1, not MapSet.member?(used_b, bi), do: bi
    rem_t = for ti <- 0..(n - 1)//1, not MapSet.member?(used_t, ti), do: ti

    {sim_pairs, tied_base} =
      match_remaining_with_ties(
        rem_b,
        rem_t,
        base_list,
        target_list,
        b_tags,
        t_tags,
        prefer_base,
        m,
        n,
        shallow_pair,
        raw_pair
      )

    tied_base =
      if length(rem_b) > length(rem_t) and rem_t != [] and not has_prov? and
           Enum.any?(rem_t, fn ti -> not Enum.any?(sim_pairs, &(elem(&1, 1) == ti)) end) do
        matched_b = MapSet.new(sim_pairs, &elem(&1, 0))
        extra = rem_b |> Enum.reject(&MapSet.member?(matched_b, &1)) |> MapSet.new()
        MapSet.union(tied_base, extra)
      else
        tied_base
      end

    {Enum.sort(tag_pairs ++ exact_pairs ++ sim_pairs), tied_base}
  end

  defp lock_unique_tags(b_tags, t_tags, used_b, used_t)
       when is_list(b_tags) and is_list(t_tags) do
    b_counts = RowDigest.tag_counts(b_tags)
    t_counts = RowDigest.tag_counts(t_tags)

    t_by_tag =
      for {t, ti} <- Enum.with_index(t_tags),
          not is_nil(t) and not MapSet.member?(used_t, ti),
          into: %{},
          do: {t, ti}

    {pairs, ub, ut} =
      b_tags
      |> Enum.with_index()
      |> Enum.reduce({[], used_b, used_t}, fn {bt, bi}, {acc, ub, ut} ->
        with true <- not is_nil(bt) and not MapSet.member?(ub, bi),
             true <- Map.get(b_counts, bt) == 1 and Map.get(t_counts, bt) == 1,
             {:ok, ti} <- Map.fetch(t_by_tag, bt),
             false <- MapSet.member?(ut, ti) do
          {[{bi, ti} | acc], MapSet.put(ub, bi), MapSet.put(ut, ti)}
        else
          _ -> {acc, ub, ut}
        end
      end)

    {Enum.reverse(pairs), ub, ut}
  end

  defp lock_unique_tags(_b_tags, _t_tags, used_b, used_t), do: {[], used_b, used_t}

  defp lock_child_subset_ties(used_b, used_t, b_shallow, t_shallow, {_b, _t, _r, _p, tags} = ctx)
       when is_map(tags) and is_list(b_shallow) and is_list(t_shallow) do
    {matched_map, next_ub, next_ut} =
      {%{}, used_b, used_t}
      |> match_subset_by_tags(
        ctx,
        RowDigest.extract_own_tags(b_shallow),
        RowDigest.extract_own_tags(t_shallow)
      )
      |> match_subset_by_tags(
        ctx,
        RowDigest.extract_restricted_tags(b_shallow),
        RowDigest.extract_restricted_tags(t_shallow)
      )

    {Map.to_list(matched_map), next_ub, next_ut}
  end

  defp lock_child_subset_ties(used_b, used_t, _b_shallow, _t_shallow, _ctx),
    do: {[], used_b, used_t}

  defp match_subset_by_tags({_m, ub, ut} = state, ctx, b_tags, t_tags)
       when is_list(b_tags) and is_list(t_tags) do
    RowDigest.match_child_subset_groups(
      state,
      group_unused_binaries(b_tags, ub),
      group_unused_binaries(t_tags, ut),
      ctx
    )
  end

  defp match_subset_by_tags(state, _ctx, _b_tags, _t_tags), do: state

  defp group_unused_binaries(list, used) do
    list
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn
      {tag, idx}, acc when is_binary(tag) ->
        if MapSet.member?(used, idx),
          do: acc,
          else: Map.update(acc, tag, [idx], &[idx | &1])

      _, acc ->
        acc
    end)
  end

  defp lock_exact_matches(
         base_list,
         target_list,
         used_b,
         used_t,
         b_tags,
         t_tags,
         {b_shallow, t_shallow},
         {b_raw, t_raw}
       ) do
    t_indexed = Enum.with_index(target_list)
    tagged? = (is_list(b_tags) and is_list(t_tags)) or (is_list(b_raw) and is_list(t_raw))
    b_counts = if tagged?, do: Enum.frequencies(base_list)
    t_counts = if tagged?, do: Enum.frequencies(target_list)
    sh_counts = if tagged?, do: RowDigest.shallow_tag_counts(b_shallow, t_shallow)

    {pairs, ub, ut} =
      base_list
      |> Enum.with_index()
      |> Enum.reduce({[], used_b, used_t}, fn {b_item, bi}, {acc, ub, ut} ->
        if MapSet.member?(ub, bi) do
          {acc, ub, ut}
        else
          bt = is_list(b_tags) && Enum.at(b_tags, bi)
          br = is_list(b_raw) && Enum.at(b_raw, bi)
          bs = (tagged? and is_list(b_shallow)) && Enum.at(b_shallow, bi)

          candidates =
            for {t_item, ti} <- t_indexed,
                t_item == b_item and not MapSet.member?(ut, ti) and
                  exact_tag_compatible?(
                    tagged?,
                    {bt, is_list(t_tags) && Enum.at(t_tags, ti)},
                    {br, is_list(t_raw) && Enum.at(t_raw, ti)},
                    {bs, (tagged? and is_list(t_shallow)) && Enum.at(t_shallow, ti)},
                    b_item,
                    {b_counts, t_counts, sh_counts}
                  ),
                do: ti

          case Enum.min_by(candidates, &abs(&1 - bi), fn -> nil end) do
            nil -> {acc, ub, ut}
            ti -> {[{bi, ti} | acc], MapSet.put(ub, bi), MapSet.put(ut, ti)}
          end
        end
      end)

    {Enum.reverse(pairs), ub, ut}
  end

  defp exact_tag_compatible?(false, _tags, _raw, _sh, _item, _counts), do: true

  defp exact_tag_compatible?(true, _tags, {br, br}, _sh, _item, _counts) when is_binary(br),
    do: true

  defp exact_tag_compatible?(true, {bt, bt}, _raw, _sh, _item, _counts), do: true

  defp exact_tag_compatible?(true, _tags, _raw, {bs, ts}, item, {b_counts, t_counts, sh_counts}) do
    Map.get(b_counts, item) == 1 and Map.get(t_counts, item) == 1 and
      not RowDigest.shared_shallow_tag?(bs, ts, sh_counts)
  end

  @doc """
  Matches remaining unmatched indices `rem_b` (into `base_list`) and `rem_t`
  (into `target_list`), returning a list of `{base_idx, target_idx}` pairs.
  """
  def match_remaining(rem_b, rem_t, base_list, target_list, b_tags, t_tags, prefer_base, m, n) do
    {pairs, _tied} =
      match_remaining_with_ties(
        rem_b,
        rem_t,
        base_list,
        target_list,
        b_tags,
        t_tags,
        prefer_base,
        m,
        n
      )

    pairs
  end

  @doc """
  Like `match_remaining/9`, returning `{pairs, tied_base}` where `tied_base` is
  the `MapSet` of base indices involved in any refused shortened-list tie.
  """
  def match_remaining_with_ties(
        rem_b,
        rem_t,
        base_list,
        target_list,
        b_tags,
        t_tags,
        prefer_base,
        m,
        n,
        shallow_tags \\ {nil, nil},
        raw_tags \\ {nil, nil}
      )

  def match_remaining_with_ties([], _rem_t, _b, _t, _bt, _tt, _pref, _m, _n, _sh, _raw),
    do: {[], MapSet.new()}

  def match_remaining_with_ties(_rem_b, [], _b, _t, _bt, _tt, _pref, _m, _n, _sh, _raw),
    do: {[], MapSet.new()}

  def match_remaining_with_ties(
        rem_b,
        rem_t,
        base_list,
        target_list,
        b_tags,
        t_tags,
        prefer_base,
        m,
        n,
        shallow_tags,
        raw_tags
      ) do
    shortened? = length(rem_b) > length(rem_t)
    same_len? = length(rem_b) == length(rem_t)

    {edges, tied_base} =
      build_edges(
        rem_b,
        rem_t,
        base_list,
        target_list,
        b_tags,
        t_tags,
        shallow_tags,
        raw_tags,
        prefer_base,
        m,
        n,
        shortened?
      )

    pairs =
      cond do
        edges == [] and same_len? and m == n and
            not has_tag_conflict?(rem_b, rem_t, b_tags, t_tags, raw_tags) ->
          Enum.zip(rem_b, rem_t)

        edges == [] ->
          []

        length(rem_b) <= 10 and length(rem_t) <= 10 ->
          exact_max_weight_matching(rem_b, rem_t, edges)

        true ->
          greedy_max_weight_matching(edges)
      end

    {pairs, tied_base}
  end

  defp build_edges(
         rem_b,
         rem_t,
         base_list,
         target_list,
         b_tags,
         t_tags,
         {b_shallow, t_shallow},
         {b_raw, t_raw},
         prefer_base,
         m,
         n,
         shortened?
       ) do
    tagged? = (is_list(b_tags) and is_list(t_tags)) or (is_list(b_raw) and is_list(t_raw))
    b_vis_counts = if tagged?, do: Enum.frequencies(base_list)
    t_vis_counts = if tagged?, do: Enum.frequencies(target_list)
    shallow_counts = RowDigest.shallow_tag_counts(b_shallow, t_shallow)

    raw_by_t =
      for ti <- rem_t, into: %{} do
        t_item = Enum.at(target_list, ti)
        tt = is_list(t_tags) && Enum.at(t_tags, ti)
        tr = is_list(t_raw) && Enum.at(t_raw, ti)
        ts = is_list(t_shallow) && Enum.at(t_shallow, ti)

        scored =
          Enum.flat_map(rem_b, fn bi ->
            b_item = Enum.at(base_list, bi)
            bt = is_list(b_tags) && Enum.at(b_tags, bi)
            br = is_list(b_raw) && Enum.at(b_raw, bi)
            bs = is_list(b_shallow) && Enum.at(b_shallow, bi)
            bonus = tag_match_bonus(bt, tt, br, tr, bs, ts, shallow_counts)

            ambiguous_tag_mismatch? =
              tagged? and bonus == 0.0 and (is_binary(bt) or is_binary(tt)) and bt != tt and
                (Map.get(b_vis_counts, b_item, 0) > 1 or Map.get(t_vis_counts, t_item, 0) > 1 or
                   RowDigest.shared_shallow_tag?(bs, ts, shallow_counts))

            sim =
              if ambiguous_tag_mismatch?,
                do: 0.0,
                else: content_similarity(b_item, t_item) + bonus

            if sim > 0.0, do: [{bi, sim}], else: []
          end)

        {ti, scored}
      end

    Enum.reduce(raw_by_t, {[], MapSet.new()}, fn {ti, scored}, {edges_acc, tied_acc} ->
      case shortened_tie_indices(shortened?, scored, prefer_base) do
        {:tie, tied_bis} ->
          {edges_acc, MapSet.union(tied_acc, tied_bis)}

        :ok ->
          new_edges =
            for {bi, sim} <- scored do
              pref_bonus = if MapSet.member?(prefer_base, bi), do: 0.01, else: 0.0

              prox_bonus =
                if shortened?, do: 0.0, else: 0.001 * (1.0 - abs(bi - ti) / max(max(m, n), 1))

              {bi, ti, sim + pref_bonus + prox_bonus}
            end

          {edges_acc ++ new_edges, tied_acc}
      end
    end)
  end

  defp has_tag_conflict?(rem_b, rem_t, b_tags, t_tags, {b_raw, t_raw})
       when is_list(b_tags) and is_list(t_tags) do
    Enum.zip(rem_b, rem_t)
    |> Enum.any?(fn {bi, ti} ->
      br = is_list(b_raw) && Enum.at(b_raw, bi)
      tr = is_list(t_raw) && Enum.at(t_raw, ti)

      if is_binary(br) and br == tr do
        false
      else
        bt = Enum.at(b_tags, bi)
        tt = Enum.at(t_tags, ti)
        (is_binary(bt) or is_binary(tt)) and bt != tt
      end
    end)
  end

  defp has_tag_conflict?(_rem_b, _rem_t, _b_tags, _t_tags, _raw_tags), do: false

  defp tag_match_bonus(_bt, _tt, br, tr, _bs, _ts, _counts) when is_binary(br) and br == tr,
    do: 5000.0

  defp tag_match_bonus(bt, tt, _br, _tr, _bs, _ts, _counts) when is_binary(bt) and bt == tt,
    do: 5000.0

  defp tag_match_bonus(_bt, _tt, _br, _tr, {bo, br}, {to, tr}, {b_own, t_own, b_rest, t_rest}) do
    cond do
      unique_tag?(bo, to, b_own, t_own) -> 2500.0
      unique_tag?(br, tr, b_rest, t_rest) -> 2000.0
      true -> 0.0
    end
  end

  defp tag_match_bonus(_bt, _tt, _br, _tr, _bs, _ts, _counts), do: 0.0

  defp unique_tag?(b_tag, t_tag, b_counts, t_counts),
    do: is_binary(b_tag) and b_tag == t_tag and b_counts[b_tag] == 1 and t_counts[t_tag] == 1

  # When a list was shortened (deletion occurred), NEVER break an exact content-similarity
  # tie between multiple base rows via index bias unless a preference (locally edited base row
  # on remote deletion) uniquely disambiguates it. Report the tied base indices so callers
  # never drop them as local deletions.
  defp shortened_tie_indices(false, _scored, _prefer_base), do: :ok
  defp shortened_tie_indices(true, [], _prefer_base), do: :ok

  defp shortened_tie_indices(true, scored, prefer_base) do
    max_sim = scored |> Enum.map(&elem(&1, 1)) |> Enum.max()
    top = Enum.filter(scored, fn {_bi, s} -> abs(s - max_sim) < 1.0e-9 end)

    if length(top) > 1 do
      preferred = Enum.filter(top, fn {bi, _s} -> MapSet.member?(prefer_base, bi) end)

      if length(preferred) != 1,
        do: {:tie, MapSet.new(top, &elem(&1, 0))},
        else: :ok
    else
      :ok
    end
  end

  defp exact_max_weight_matching(rem_b, rem_t, edges) do
    edge_map = Map.new(edges, fn {bi, ti, w} -> {{bi, ti}, w} end)
    t_index = rem_t |> Enum.with_index() |> Map.new()
    {_score, pairs, _memo} = solve_matching(rem_b, 0, rem_t, t_index, edge_map, %{})
    pairs
  end

  defp solve_matching([], _mask, _rem_t, _t_index, _edge_map, memo), do: {0.0, [], memo}

  defp solve_matching([bi | rest] = bs, mask, rem_t, t_index, edge_map, memo) do
    key = {length(bs), mask}

    case Map.fetch(memo, key) do
      {:ok, {score, pairs}} ->
        {score, pairs, memo}

      :error ->
        {best_s, best_p, memo} = solve_matching(rest, mask, rem_t, t_index, edge_map, memo)

        {best_s, best_p, memo} =
          Enum.reduce(rem_t, {best_s, best_p, memo}, fn ti, {bs_acc, bp_acc, m_acc} ->
            bit = Bitwise.bsl(1, Map.fetch!(t_index, ti))

            with 0 <- Bitwise.band(mask, bit),
                 {:ok, w} <- Map.fetch(edge_map, {bi, ti}) do
              {sub_s, sub_p, m_acc} =
                solve_matching(rest, Bitwise.bor(mask, bit), rem_t, t_index, edge_map, m_acc)

              if w + sub_s > bs_acc,
                do: {w + sub_s, [{bi, ti} | sub_p], m_acc},
                else: {bs_acc, bp_acc, m_acc}
            else
              _ -> {bs_acc, bp_acc, m_acc}
            end
          end)

        {best_s, best_p, Map.put(memo, key, {best_s, best_p})}
    end
  end

  defp greedy_max_weight_matching(edges) do
    {pairs, _ub, _ut} =
      edges
      |> Enum.sort_by(&elem(&1, 2), :desc)
      |> Enum.reduce({[], MapSet.new(), MapSet.new()}, fn {bi, ti, _w}, {acc, ub, ut} ->
        if MapSet.member?(ub, bi) or MapSet.member?(ut, ti),
          do: {acc, ub, ut},
          else: {[{bi, ti} | acc], MapSet.put(ub, bi), MapSet.put(ut, ti)}
      end)

    pairs
  end

  defp content_similarity(a, b) do
    cond do
      a == b ->
        1000.0

      is_map(a) and is_map(b) ->
        map_similarity(a, b) * 100.0

      is_binary(a) and is_binary(b) and a != "" and b != "" ->
        d = String.jaro_distance(a, b)
        if d >= 0.6, do: d * 100.0, else: 0.0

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
end
