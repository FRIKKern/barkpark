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
        has_prov?
      ) do
    m = length(base_list)
    n = length(target_list)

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

    tag_pairs = full_pairs ++ own_pairs ++ rest_pairs

    {exact_pairs, used_b, used_t} =
      lock_exact_matches(base_list, target_list, used_b, used_t, b_tags, t_tags)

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
        shallow_pair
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

  defp lock_exact_matches(base_list, target_list, used_b, used_t, b_tags, t_tags) do
    t_indexed = Enum.with_index(target_list)
    tagged? = is_list(b_tags) and is_list(t_tags)
    b_counts = if tagged?, do: Enum.frequencies(base_list)
    t_counts = if tagged?, do: Enum.frequencies(target_list)

    {pairs, ub, ut} =
      base_list
      |> Enum.with_index()
      |> Enum.reduce({[], used_b, used_t}, fn {b_item, bi}, {acc, ub, ut} ->
        if MapSet.member?(ub, bi) do
          {acc, ub, ut}
        else
          bt = tagged? && Enum.at(b_tags, bi)

          candidates =
            for {t_item, ti} <- t_indexed,
                t_item == b_item and not MapSet.member?(ut, ti) and
                  exact_tag_compatible?(
                    tagged?,
                    bt,
                    tagged? && Enum.at(t_tags, ti),
                    b_item,
                    b_counts,
                    t_counts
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

  defp exact_tag_compatible?(false, _bt, _tt, _item, _b_counts, _t_counts), do: true
  defp exact_tag_compatible?(true, bt, bt, _item, _b_counts, _t_counts), do: true

  defp exact_tag_compatible?(true, _bt, _tt, item, b_counts, t_counts) do
    Map.get(b_counts, item) == 1 and Map.get(t_counts, item) == 1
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
        shallow_tags \\ {nil, nil}
      )

  def match_remaining_with_ties([], _rem_t, _b, _t, _bt, _tt, _pref, _m, _n, _sh),
    do: {[], MapSet.new()}

  def match_remaining_with_ties(_rem_b, [], _b, _t, _bt, _tt, _pref, _m, _n, _sh),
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
        shallow_tags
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
        prefer_base,
        m,
        n,
        shortened?
      )

    pairs =
      cond do
        edges == [] and same_len? and m == n and
            not has_tag_conflict?(rem_b, rem_t, b_tags, t_tags) ->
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
         prefer_base,
         m,
         n,
         shortened?
       ) do
    tagged? = is_list(b_tags) and is_list(t_tags)
    b_vis_counts = if tagged?, do: Enum.frequencies(base_list)
    t_vis_counts = if tagged?, do: Enum.frequencies(target_list)
    shallow_counts = shallow_tag_counts(b_shallow, t_shallow)

    raw_by_t =
      for ti <- rem_t, into: %{} do
        t_item = Enum.at(target_list, ti)
        tt = is_list(t_tags) && Enum.at(t_tags, ti)
        ts = is_list(t_shallow) && Enum.at(t_shallow, ti)

        scored =
          Enum.flat_map(rem_b, fn bi ->
            b_item = Enum.at(base_list, bi)
            bt = is_list(b_tags) && Enum.at(b_tags, bi)
            bs = is_list(b_shallow) && Enum.at(b_shallow, bi)
            bonus = tag_match_bonus(bt, tt, bs, ts, shallow_counts)

            ambiguous_tag_mismatch? =
              tagged? and bonus == 0.0 and (is_binary(bt) or is_binary(tt)) and bt != tt and
                (Map.get(b_vis_counts, b_item, 0) > 1 or Map.get(t_vis_counts, t_item, 0) > 1 or
                   shared_shallow_tag?(bs, ts, shallow_counts))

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

  defp has_tag_conflict?(rem_b, rem_t, b_tags, t_tags)
       when is_list(b_tags) and is_list(t_tags) do
    Enum.zip(rem_b, rem_t)
    |> Enum.any?(fn {bi, ti} ->
      bt = Enum.at(b_tags, bi)
      tt = Enum.at(t_tags, ti)
      (is_binary(bt) or is_binary(tt)) and bt != tt
    end)
  end

  defp has_tag_conflict?(_rem_b, _rem_t, _b_tags, _t_tags), do: false

  defp shallow_tag_counts(b_sh, t_sh) when is_list(b_sh) and is_list(t_sh) do
    {RowDigest.tag_counts(RowDigest.extract_own_tags(b_sh)),
     RowDigest.tag_counts(RowDigest.extract_own_tags(t_sh)),
     RowDigest.tag_counts(RowDigest.extract_restricted_tags(b_sh)),
     RowDigest.tag_counts(RowDigest.extract_restricted_tags(t_sh))}
  end

  defp shallow_tag_counts(_b_sh, _t_sh), do: nil

  defp tag_match_bonus(bt, tt, _bs, _ts, _counts) when is_binary(bt) and bt == tt, do: 5000.0

  defp tag_match_bonus(_bt, _tt, {bo, br}, {to, tr}, {b_own, t_own, b_rest, t_rest}) do
    cond do
      unique_tag?(bo, to, b_own, t_own) -> 2500.0
      unique_tag?(br, tr, b_rest, t_rest) -> 2000.0
      true -> 0.0
    end
  end

  defp tag_match_bonus(_bt, _tt, _bs, _ts, _counts), do: 0.0

  defp unique_tag?(b_tag, t_tag, b_counts, t_counts),
    do: is_binary(b_tag) and b_tag == t_tag and b_counts[b_tag] == 1 and t_counts[t_tag] == 1

  defp shared_shallow_tag?({bo, br}, {to, tr}, {b_own, t_own, b_rest, t_rest}) do
    shared_tag?(bo, to, b_own, t_own) or shared_tag?(br, tr, b_rest, t_rest)
  end

  defp shared_shallow_tag?(_bs, _ts, _counts), do: false

  defp shared_tag?(b_tag, t_tag, b_counts, t_counts),
    do:
      is_binary(b_tag) and b_tag == t_tag and
        ((b_counts[b_tag] || 0) > 1 or (t_counts[t_tag] || 0) > 1)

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
