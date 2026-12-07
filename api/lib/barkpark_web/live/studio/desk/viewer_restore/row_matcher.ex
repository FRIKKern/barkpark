defmodule BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher do
  @moduledoc """
  Tie-safe maximum-weight one-to-one bipartite matching for unkeyed list rows
  that could not be paired by authoritative HMAC tags or exact visible equality.

  Allows crossing pairs (so local reorders preserve restricted data) while
  refusing to guess across exact content-similarity ties on shortened lists
  unless a preference uniquely disambiguates the tie.
  """

  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowProvenance
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

  @doc """
  Rebases a single list's local provenance and unseen remote-inserted base
  indices across a remote `:doc_updated` frame. Returns `{:ok, new_prov, new_rem}`
  or `:skip` when no positional provenance is needed.
  """
  def rebase_list_provenance(
        {old_v, new_v, raw_v, local_v},
        path,
        old_prov,
        old_rem,
        tags
      ) do
    needs_prov? =
      RowTags.trackable_map_list?(new_v) or is_list(old_prov) or MapSet.size(old_rem) > 0

    cond do
      is_list(local_v) and local_v == new_v ->
        :skip

      not needs_prov? ->
        :skip

      true ->
        prov = resolve_old_prov(old_prov, old_v, local_v)
        old_to_new = map_rebased_indices(old_v, new_v, raw_v, path, tags)

        if is_list(prov) and (map_size(old_to_new) > 0 or old_v == [] or new_v == []) do
          {:ok, remap_prov(prov, old_to_new, old_v, local_v),
           compute_remote_inserted(old_to_new, old_rem, length(new_v))}
        else
          :skip
        end
    end
  end

  @doc """
  Matches a single row `old_bi` from `old_l` into `new_l` across a remote
  `:doc_updated` rebase, preferring exact equality, unique `"_key"`, unique
  HMAC tags, and finally unique content or target-subpath equality.
  """
  def match_rebased_item({old_l, new_l, raw_l}, {old_bi, old_item, key}, rest, old_prefix, tags) do
    cond do
      old_l == new_l ->
        {:ok, Enum.at(new_l, old_bi), old_bi}

      is_binary(key) and RowTags.unique_keyed_map_list?(new_l) ->
        case Enum.find_index(new_l, &match?(%{"_key" => ^key}, &1)) do
          nil -> :error
          bi -> {:ok, Enum.at(new_l, bi), bi}
        end

      true ->
        {hmac_map, _uo, _un} = match_rebased_hmac(old_l, new_l, raw_l, old_prefix, tags)

        case Map.fetch(hmac_map, old_bi) do
          {:ok, new_bi} -> {:ok, Enum.at(new_l, new_bi), new_bi}
          :error -> match_rebased_by_content(new_l, old_item, key, rest)
        end
    end
  end

  @doc """
  Computes a one-to-one mapping `%{old_index => new_index}` between `old_l` and
  `new_l` across a remote `:doc_updated` rebase, preferring authoritative unique
  HMAC tags, then unique `"_key"` matches, then unique exact visible matches.
  """
  def map_rebased_indices(old_l, new_l, raw_l, old_prefix, tags)
      when is_list(old_l) and is_list(new_l) do
    cond do
      old_l == new_l ->
        for i <- 0..(length(old_l) - 1)//1, into: %{}, do: {i, i}

      RowTags.unique_keyed_map_list?(old_l) and RowTags.unique_keyed_map_list?(new_l) ->
        new_by_k = for {%{"_key" => k}, ni} <- Enum.with_index(new_l), into: %{}, do: {k, ni}

        for {%{"_key" => k}, oi} <- Enum.with_index(old_l),
            ni = Map.get(new_by_k, k),
            is_integer(ni),
            into: %{},
            do: {oi, ni}

      true ->
        {m1, uo, un} = match_rebased_hmac(old_l, new_l, raw_l, old_prefix, tags)
        {m2, uo, un} = match_rebased_unique(old_l, new_l, m1, uo, un, &row_key/1)
        {m3, _uo, _un} = match_rebased_unique(old_l, new_l, m2, uo, un, &{:val, &1})
        m3
    end
  end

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

  defp match_rebased_by_content(new_list, old_item, key, rest) do
    indexed = Enum.with_index(new_list)

    pool =
      if is_binary(key),
        do: Enum.filter(indexed, fn {item, _} -> match?(%{"_key" => ^key}, item) end),
        else: indexed

    case Enum.filter(pool, fn {item, _} -> item == old_item end) do
      [{new_item, new_bi}] ->
        {:ok, new_item, new_bi}

      [] when rest != [] ->
        target_old = RowProvenance.value_at_canon_path(old_item, rest)

        if is_nil(target_old) do
          :error
        else
          case Enum.filter(pool, fn {item, _} ->
                 RowProvenance.value_at_canon_path(item, rest) == target_old
               end) do
            [{new_item, new_bi}] -> {:ok, new_item, new_bi}
            _ -> :error
          end
        end

      _ ->
        :error
    end
  end

  defp match_rebased_hmac(old_l, new_l, raw_l, old_prefix, tags) do
    salt = tags[:salt]
    b_tags = get_in(tags, [:base_tags, old_prefix])

    with true <- is_binary(salt) and is_list(b_tags) and length(b_tags) == length(old_l),
         true <- is_list(raw_l) and length(raw_l) == length(new_l),
         new_tags when is_list(new_tags) <- RowTags.tag_list(raw_l, new_l, salt) do
      b_counts = RowTags.tag_counts(b_tags)
      n_counts = RowTags.tag_counts(new_tags)
      n_by_tag = for {t, ni} <- Enum.with_index(new_tags), is_binary(t), into: %{}, do: {t, ni}

      b_tags
      |> Enum.with_index()
      |> Enum.reduce({%{}, MapSet.new(), MapSet.new()}, fn {bt, oi}, {m, uo, un} ->
        if is_binary(bt) and Map.get(b_counts, bt) == 1 and Map.get(n_counts, bt) == 1 do
          ni = Map.fetch!(n_by_tag, bt)
          {Map.put(m, oi, ni), MapSet.put(uo, oi), MapSet.put(un, ni)}
        else
          {m, uo, un}
        end
      end)
    else
      _ -> {%{}, MapSet.new(), MapSet.new()}
    end
  end

  defp row_key(%{"_key" => k}) when is_binary(k), do: {:key, k}
  defp row_key(_), do: nil

  defp match_rebased_unique(old_l, new_l, acc, used_o, used_n, key_fn) do
    old_by_k = group_unused_by(old_l, used_o, key_fn)
    new_by_k = group_unused_by(new_l, used_n, key_fn)

    Enum.reduce(old_by_k, {acc, used_o, used_n}, fn
      {k, [oi]}, {m, uo, un} ->
        case Map.get(new_by_k, k) do
          [ni] -> {Map.put(m, oi, ni), MapSet.put(uo, oi), MapSet.put(un, ni)}
          _ -> {m, uo, un}
        end

      _, state ->
        state
    end)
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
