defmodule BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher do
  @moduledoc """
  Tie-safe maximum-weight one-to-one bipartite matching for unkeyed list rows
  that could not be paired by authoritative HMAC tags or exact visible equality.

  Allows crossing pairs (so local reorders preserve restricted data) while
  refusing to guess across exact content-similarity ties on shortened lists
  unless a preference uniquely disambiguates the tie.
  """

  @doc """
  Matches remaining unmatched indices `rem_b` (into `base_list`) and `rem_t`
  (into `target_list`), returning a list of `{base_idx, target_idx}` pairs.
  """
  def match_remaining([], _rem_t, _b, _t, _bt, _tt, _pref, _m, _n), do: []
  def match_remaining(_rem_b, [], _b, _t, _bt, _tt, _pref, _m, _n), do: []

  def match_remaining(rem_b, rem_t, base_list, target_list, b_tags, t_tags, prefer_base, m, n) do
    shortened? = length(rem_b) > length(rem_t)
    same_len? = length(rem_b) == length(rem_t)

    edges =
      build_edges(
        rem_b,
        rem_t,
        base_list,
        target_list,
        b_tags,
        t_tags,
        prefer_base,
        m,
        n,
        shortened?
      )

    cond do
      edges == [] and same_len? and m == n ->
        Enum.zip(rem_b, rem_t)

      edges == [] ->
        []

      length(rem_b) <= 10 and length(rem_t) <= 10 ->
        exact_max_weight_matching(rem_b, rem_t, edges)

      true ->
        greedy_max_weight_matching(edges)
    end
  end

  defp build_edges(
         rem_b,
         rem_t,
         base_list,
         target_list,
         b_tags,
         t_tags,
         prefer_base,
         m,
         n,
         shortened?
       ) do
    raw_by_t =
      for ti <- rem_t, into: %{} do
        t_item = Enum.at(target_list, ti)
        tt = is_list(t_tags) && Enum.at(t_tags, ti)

        scored =
          for bi <- rem_b,
              b_item = Enum.at(base_list, bi),
              bt = is_list(b_tags) && Enum.at(b_tags, bi),
              tag_bonus = if(is_binary(bt) and bt == tt, do: 5000.0, else: 0.0),
              sim = content_similarity(b_item, t_item) + tag_bonus,
              sim > 0.0,
              do: {bi, sim}

        {ti, scored}
      end

    Enum.flat_map(raw_by_t, fn {ti, scored} ->
      if shortened? and ambiguous_tie?(scored, prefer_base) do
        []
      else
        for {bi, sim} <- scored do
          pref_bonus = if MapSet.member?(prefer_base, bi), do: 0.01, else: 0.0

          prox_bonus =
            if shortened?, do: 0.0, else: 0.001 * (1.0 - abs(bi - ti) / max(max(m, n), 1))

          {bi, ti, sim + pref_bonus + prox_bonus}
        end
      end
    end)
  end

  # When a list was shortened (deletion occurred), NEVER break an exact content-similarity
  # tie between multiple base rows via index bias unless a preference (locally edited base row
  # on remote deletion) uniquely disambiguates it.
  defp ambiguous_tie?([], _prefer_base), do: false

  defp ambiguous_tie?(scored, prefer_base) do
    max_sim = scored |> Enum.map(&elem(&1, 1)) |> Enum.max()
    top = Enum.filter(scored, fn {_bi, s} -> abs(s - max_sim) < 1.0e-9 end)

    if length(top) > 1 do
      preferred = Enum.filter(top, fn {bi, _s} -> MapSet.member?(prefer_base, bi) end)
      length(preferred) != 1
    else
      false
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
