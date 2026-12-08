defmodule BarkparkWeb.Studio.Desk.ViewerRestore.PositionalMerge do
  @moduledoc """
  Three-way merging for unkeyed positional lists during `ViewerRestore`.

  Aligns `old_base` symmetrically against `local` and `remote_clamped` using:
    1. Opaque HMAC row tags and `array_op` provenance (`RowTags`) when present;
    2. Exact-match-first followed by tie-safe maximum-weight one-to-one matching
       (allowing crossing pairs so unkeyed local reorders retain restricted data);
    3. Reorder-aware emission (preserving local order when locally reordered while
       anchoring remote-only insertions relative to their surviving neighbors).
  """

  alias BarkparkWeb.Studio.Desk.ViewerRestore.ListMerge
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

  @doc """
  Merges unkeyed `fresh_list` and `old_list` against `old_base_list`, using
  `clamped_fresh_list` for visible alignment and optional `row_meta` (HMAC tags
  and base-index provenance) for deterministic row identity.
  """
  def merge(fresh_list, clamped_fresh_list, old_list, old_base_list, path, row_tags) do
    fresh_len = length(fresh_list)

    clamped =
      if is_list(clamped_fresh_list) and length(clamped_fresh_list) == fresh_len,
        do: clamped_fresh_list,
        else: fresh_list

    row_meta = RowTags.for_path(row_tags, path)

    {local_align, local_tied_base} = align_local(old_base_list, old_list, row_meta)
    base_to_local = Map.new(local_align)

    edited_base =
      for {bi, li} <- local_align,
          Enum.at(old_list, li) != Enum.at(old_base_list, bi),
          into: MapSet.new(),
          do: bi

    remote_align =
      align_remote(old_base_list, clamped, fresh_list, row_meta, edited_base, path, row_tags)

    protected_base = MapSet.union(remote_base_indices(row_meta), local_tied_base)

    emit_merged(
      fresh_list,
      clamped,
      old_list,
      old_base_list,
      local_align,
      remote_align,
      base_to_local,
      row_meta,
      protected_base,
      path,
      row_tags
    )
  end

  defp align_local(base_list, old_list, %{local_base_indices: prov} = meta)
       when is_list(prov) and length(prov) == length(old_list) do
    m = length(base_list)
    remote_inserted = remote_base_indices(meta)

    {locked, used_b, used_l} =
      prov
      |> Enum.with_index()
      |> Enum.reduce({[], remote_inserted, MapSet.new()}, fn
        {bi, li}, {acc, ub, ul} when is_integer(bi) and bi >= 0 and bi < m ->
          if MapSet.member?(ub, bi),
            do: {acc, ub, ul},
            else: {[{bi, li} | acc], MapSet.put(ub, bi), MapSet.put(ul, li)}

        {tag, li}, {acc, ub, ul} when tag in [:new, :dropped] ->
          {acc, ub, MapSet.put(ul, li)}

        _, state ->
          state
      end)

    {rem_pairs, tied_base} =
      RowMatcher.align_remaining(
        base_list,
        old_list,
        used_b,
        used_l,
        nil,
        nil,
        {nil, nil},
        MapSet.new(),
        true
      )

    {Enum.sort(Enum.reverse(locked) ++ rem_pairs), tied_base}
  end

  defp align_local(base_list, old_list, meta) do
    RowMatcher.align_remaining(
      base_list,
      old_list,
      remote_base_indices(meta),
      MapSet.new(),
      nil,
      nil,
      {nil, nil},
      MapSet.new(),
      false
    )
  end

  defp remote_base_indices(%{remote_base_indices: %MapSet{} = set}), do: set
  defp remote_base_indices(_meta), do: MapSet.new()

  defp align_remote(
         base_list,
         clamped,
         fresh_list,
         %{salt: salt} = meta,
         edited_base,
         path,
         row_tags
       )
       when is_binary(salt) and
              ((is_list(meta.base_tags) and length(meta.base_tags) == length(base_list)) or
                 (is_list(meta.raw_tags) and length(meta.raw_tags) == length(base_list)) or
                 (is_list(meta.shallow_tags) and length(meta.shallow_tags) == length(base_list))) do
    b_tags = meta.base_tags
    f_tags = RowDigest.tag_list(fresh_list, clamped, salt)
    b_raw = meta.raw_tags
    f_raw = RowDigest.raw_tag_list(fresh_list, salt)
    b_shallow = meta.shallow_tags
    f_shallow = RowDigest.shallow_tag_list(fresh_list, clamped, salt)

    {pairs, _tied} =
      RowMatcher.align_remaining(
        base_list,
        clamped,
        MapSet.new(),
        MapSet.new(),
        b_tags,
        f_tags,
        {b_shallow, f_shallow},
        edited_base,
        true,
        raw_pair: {b_raw, f_raw},
        child_ctx: {base_list, clamped, fresh_list, path, row_tags}
      )

    pairs
  end

  defp align_remote(base_list, clamped, _fresh_list, _meta, edited_base, _path, _row_tags) do
    {pairs, _tied} =
      RowMatcher.align_remaining(
        base_list,
        clamped,
        MapSet.new(),
        MapSet.new(),
        nil,
        nil,
        {nil, nil},
        edited_base,
        true
      )

    pairs
  end

  # ── Emission (normal order vs local reorder) ─────────────────────────────

  defp emit_merged(
         fresh_list,
         clamped,
         old_list,
         old_base_list,
         l_align,
         r_align,
         b2l,
         row_meta,
         protected_base,
         path,
         tags
       ) do
    b2r = Map.new(r_align)
    l2b = Map.new(l_align, fn {bi, li} -> {li, bi} end)
    r2b = Map.new(r_align, fn {bi, fi} -> {fi, bi} end)

    shared_in_local =
      for li <- 0..(length(old_list) - 1)//1,
          bi = Map.get(l2b, li),
          not is_nil(bi) and Map.has_key?(b2r, bi),
          do: bi

    if shared_in_local != Enum.sort(shared_in_local) do
      emit_local_order(
        fresh_list,
        clamped,
        old_list,
        old_base_list,
        b2l,
        b2r,
        l2b,
        r2b,
        row_meta,
        protected_base,
        path,
        tags
      )
    else
      emit_remote_order(
        fresh_list,
        clamped,
        old_list,
        old_base_list,
        b2l,
        l2b,
        r2b,
        row_meta,
        protected_base,
        path,
        tags
      )
    end
  end

  defp emit_local_order(
         fresh_list,
         clamped,
         old_list,
         old_base_list,
         b2l,
         b2r,
         l2b,
         r2b,
         row_meta,
         protected_base,
         path,
         tags
       ) do
    prov = is_map(row_meta) && row_meta[:local_base_indices]
    {before_anchor, trailing} = anchor_unmatched_remote(fresh_list, r2b, b2l, protected_base)

    merged_local =
      old_list
      |> Enum.with_index()
      |> Enum.flat_map(fn {old_item, li} ->
        case Map.fetch(l2b, li) do
          {:ok, bi} ->
            prefix = Map.get(before_anchor, bi, [])

            case Map.fetch(b2r, bi) do
              {:ok, fi} ->
                merged =
                  merge_element(
                    Enum.at(fresh_list, fi),
                    Enum.at(clamped, fi),
                    old_item,
                    Enum.at(old_base_list, bi),
                    child_path(path, old_base_list, bi, tags),
                    tags
                  )

                prefix ++ [merged]

              :error ->
                if old_item != Enum.at(old_base_list, bi), do: prefix ++ [old_item], else: prefix
            end

          :error ->
            if is_list(prov) and Enum.at(prov, li) == :dropped, do: [], else: [old_item]
        end
      end)

    merged_local ++ trailing
  end

  defp emit_remote_order(
         fresh_list,
         clamped,
         old_list,
         old_base_list,
         b2l,
         l2b,
         r2b,
         row_meta,
         protected_base,
         path,
         tags
       ) do
    b2r = Map.new(r2b, fn {fi, bi} -> {bi, fi} end)
    prov = is_map(row_meta) && row_meta[:local_base_indices]
    {before_anchor, trailing} = anchor_unmatched_local(old_list, old_base_list, l2b, b2r, prov)

    merged_remote =
      fresh_list
      |> Enum.with_index()
      |> Enum.flat_map(fn {fresh_item, fi} ->
        case Map.fetch(r2b, fi) do
          {:ok, bi} ->
            prefix = Map.get(before_anchor, bi, [])

            case Map.fetch(b2l, bi) do
              {:ok, li} ->
                merged =
                  merge_element(
                    fresh_item,
                    Enum.at(clamped, fi),
                    Enum.at(old_list, li),
                    Enum.at(old_base_list, bi),
                    child_path(path, old_base_list, bi, tags),
                    tags
                  )

                prefix ++ [merged]

              :error ->
                if MapSet.member?(protected_base, bi),
                  do: prefix ++ [fresh_item],
                  else: prefix
            end

          :error ->
            [fresh_item]
        end
      end)

    trailing_remote = trailing_unmatched_remote(fresh_list, r2b)

    kept_trailing =
      trailing
      |> Enum.reject(fn {item, new?} -> not new? and item in trailing_remote end)
      |> Enum.map(&elem(&1, 0))

    merged_remote ++ kept_trailing
  end

  defp anchor_unmatched_remote(fresh_list, r2b, b2l, remote_inserted) do
    {anchors, tail, _next} =
      fresh_list
      |> Enum.with_index()
      |> Enum.reverse()
      |> Enum.reduce({%{}, [], :end}, fn {item, fi}, {anchors, tail, next_anchor} ->
        case Map.fetch(r2b, fi) do
          {:ok, bi} ->
            cond do
              Map.has_key?(b2l, bi) ->
                {anchors, tail, bi}

              MapSet.member?(remote_inserted, bi) ->
                put_anchored(anchors, tail, next_anchor, item)

              true ->
                {anchors, tail, next_anchor}
            end

          :error ->
            put_anchored(anchors, tail, next_anchor, item)
        end
      end)

    {anchors, tail}
  end

  defp anchor_unmatched_local(old_list, old_base_list, l2b, b2r, prov) do
    {anchors, tail, _next} =
      old_list
      |> Enum.with_index()
      |> Enum.reverse()
      |> Enum.reduce({%{}, [], :end}, fn {item, li}, {anchors, tail, next_anchor} ->
        tag = is_list(prov) && Enum.at(prov, li)
        new? = tag == :new

        case Map.fetch(l2b, li) do
          {:ok, bi} ->
            if Map.has_key?(b2r, bi) do
              {anchors, tail, bi}
            else
              if item != Enum.at(old_base_list, bi),
                do: put_local_anchored(anchors, tail, next_anchor, item, new?),
                else: {anchors, tail, next_anchor}
            end

          :error ->
            if tag == :dropped,
              do: {anchors, tail, next_anchor},
              else: put_local_anchored(anchors, tail, next_anchor, item, new?)
        end
      end)

    {anchors, tail}
  end

  defp put_anchored(anchors, tail, :end, item), do: {anchors, [item | tail], :end}

  defp put_anchored(anchors, tail, anchor, item),
    do: {Map.update(anchors, anchor, [item], &[item | &1]), tail, anchor}

  defp put_local_anchored(anchors, tail, :end, item, new?),
    do: {anchors, [{item, new?} | tail], :end}

  defp put_local_anchored(anchors, tail, anchor, item, _new?),
    do: {Map.update(anchors, anchor, [item], &[item | &1]), tail, anchor}

  defp trailing_unmatched_remote(fresh_list, r2b) do
    last_matched_fi =
      case Map.keys(r2b) do
        [] -> -1
        keys -> Enum.max(keys)
      end

    fresh_list
    |> Enum.with_index()
    |> Enum.filter(fn {_item, fi} -> fi > last_matched_fi and not Map.has_key?(r2b, fi) end)
    |> Enum.map(&elem(&1, 0))
  end

  defp child_path(path, old_base_list, bi, tags) do
    idx_path = path ++ [{:idx, bi}]

    case Enum.at(old_base_list, bi) do
      %{"_key" => k} when is_binary(k) ->
        key_path = path ++ [{:key, k}]

        if RowTags.unique_keyed_map_list?(old_base_list) or
             (not RowTags.has_any_path?(tags, idx_path) and RowTags.has_any_path?(tags, key_path)) do
          key_path
        else
          idx_path
        end

      _ ->
        idx_path
    end
  end

  defp merge_element(fresh, clamped, old, base, path, tags) do
    cond do
      old == base and not RowTags.has_pending_provenance?(tags, path) ->
        fresh

      is_map(fresh) and is_map(old) ->
        ListMerge.merge_map(fresh, clamped, old, base, path, tags)

      is_list(fresh) and is_list(old) ->
        ListMerge.merge_list(fresh, clamped, old, base, path, tags)

      true ->
        old
    end
  end
end
