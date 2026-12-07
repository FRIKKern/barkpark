defmodule BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest do
  @moduledoc """
  Opaque per-row HMAC-SHA256 digests and child-subset similarity scoring for
  `ViewerRestore`.

  Computes both:
    * Full-row restricted-diff HMACs (covering a row's entire restricted diff,
      including nested child arrays);
    * Shallow own-field HMACs (`{own_tag, restricted_tag}`), hashing a row's
      own non-list-of-map fields while excluding nested child arrays so a
      parent row still matches across remote child insertions/deletions.

  NEVER stores plaintext private field values — every emitted digest is an
  opaque 32-byte HMAC-SHA256 keyed by the per-socket random salt.
  """

  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags

  @doc """
  Computes full-row restricted-diff HMACs for `raw_list` against `clamped_list`.
  """
  def tag_list(raw_list, clamped_list, <<_::binary-size(32)>> = salt)
      when is_list(raw_list) and is_list(clamped_list) and
             length(raw_list) == length(clamped_list) do
    Enum.zip_with(raw_list, clamped_list, &tag_item(&1, &2, salt))
  end

  def tag_list(_raw_list, _clamped_list, _salt), do: nil

  @doc """
  Computes a single row's full-row restricted-diff HMAC, or `nil` when `raw_item`
  and `clamped_item` have no restricted diff.
  """
  def tag_item(raw_item, clamped_item, salt) when is_map(raw_item) and is_map(clamped_item) do
    diff = restricted_diff(raw_item, clamped_item)

    if map_size(diff) == 0 do
      nil
    else
      :crypto.mac(:hmac, :sha256, salt, :erlang.term_to_binary(diff))
    end
  end

  def tag_item(_raw_item, _clamped_item, _salt), do: nil

  @doc """
  Computes shallow own-field HMAC pairs `{own_tag, restricted_tag}` for each
  map row in `raw_list` against `clamped_list`, excluding nested child arrays.
  """
  def shallow_tag_list(raw_list, clamped_list, <<_::binary-size(32)>> = salt)
      when is_list(raw_list) and is_list(clamped_list) and
             length(raw_list) == length(clamped_list) do
    Enum.zip_with(raw_list, clamped_list, &shallow_tag_item(&1, &2, salt))
  end

  def shallow_tag_list(_raw_list, _clamped_list, _salt), do: nil

  @doc """
  Computes `{own_tag, restricted_tag}` for a single row:
    * `own_tag` hashes all non-list-of-map own fields of `raw_item`;
    * `restricted_tag` hashes only restricted non-list-of-map own fields of
      `raw_item` vs `clamped_item` (or `nil` when none differ).
  """
  def shallow_tag_item(raw_item, clamped_item, salt)
      when is_map(raw_item) and is_map(clamped_item) do
    own_payload = {:shallow_own, shallow_own_fields(raw_item)}
    own_tag = :crypto.mac(:hmac, :sha256, salt, :erlang.term_to_binary(own_payload))
    diff = shallow_restricted_diff(raw_item, clamped_item)

    restricted_tag =
      if map_size(diff) == 0 do
        nil
      else
        :crypto.mac(:hmac, :sha256, salt, :erlang.term_to_binary({:shallow_restricted, diff}))
      end

    {own_tag, restricted_tag}
  end

  def shallow_tag_item(_raw_item, _clamped_item, _salt), do: nil

  @doc """
  Projects a `shallow_tag_list/3` result to its list of `own_tag` binaries.
  """
  def extract_own_tags(list) when is_list(list) do
    Enum.map(list, fn
      {own, _restricted} -> own
      _ -> nil
    end)
  end

  def extract_own_tags(_other), do: nil

  @doc """
  Projects a `shallow_tag_list/3` result to its list of `restricted_tag` values.
  """
  def extract_restricted_tags(list) when is_list(list) do
    Enum.map(list, fn
      {_own, restricted} -> restricted
      _ -> nil
    end)
  end

  def extract_restricted_tags(_other), do: nil

  @doc """
  Returns a map with nested child arrays (empty lists or lists of maps) removed
  recursively, leaving only a row's own scalar/object/primitive-list fields.
  """
  def shallow_own_fields(map) when is_map(map) do
    Enum.reduce(map, %{}, fn {k, v}, acc ->
      cond do
        child_array?(v) -> acc
        is_map(v) -> Map.put(acc, k, shallow_own_fields(v))
        true -> Map.put(acc, k, v)
      end
    end)
  end

  def shallow_own_fields(other), do: other

  @doc """
  Counts occurrences of non-nil tags in `tags`, optionally skipping indices in
  `used`.
  """
  def tag_counts(tags, used \\ nil)

  def tag_counts(tags, nil) when is_list(tags) do
    Enum.reduce(tags, %{}, fn
      nil, acc -> acc
      tag, acc -> Map.update(acc, tag, 1, &(&1 + 1))
    end)
  end

  def tag_counts(tags, %MapSet{} = used) when is_list(tags) do
    tags
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn
      {nil, _i}, acc ->
        acc

      {tag, i}, acc ->
        if MapSet.member?(used, i), do: acc, else: Map.update(acc, tag, 1, &(&1 + 1))
    end)
  end

  @doc """
  Computes child-subset overlap between an old parent row at `old_bi` in `old_l`
  and a candidate `(new_item, raw_item)` when two parents tie on shallow
  own-fields. Prefers authoritative child HMAC multiset overlap when the old
  parent has private child tags; falls back to visible child multiset overlap
  only when the old parent has no private child tags.
  """
  def child_subset_score(old_l, old_bi, new_item, raw_item, old_prefix, tags)
      when is_list(old_l) and is_map(new_item) do
    old_item = Enum.at(old_l, old_bi)
    salt = is_map(tags) && tags[:salt]
    base_tags = if is_map(tags), do: tags[:base_tags] || %{}, else: %{}
    parent_prefixes = candidate_parent_prefixes(old_l, old_item, old_bi, old_prefix)

    {has_hmac?, hmac_overlap} =
      Enum.reduce(base_tags, {false, 0}, fn {path, old_child_tags}, {seen_hmac, total} ->
        case relative_child_path(path, parent_prefixes) do
          {:ok, rel_path} when is_list(old_child_tags) ->
            old_non_nil = Enum.filter(old_child_tags, &is_binary/1)

            if old_non_nil == [] do
              {seen_hmac, total}
            else
              overlap =
                child_hmac_overlap(old_non_nil, new_item, raw_item, rel_path, salt)

              {true, total + overlap}
            end

          _ ->
            {seen_hmac, total}
        end
      end)

    cond do
      has_hmac? -> {:hmac, hmac_overlap}
      restricted_child_diff?(old_bi, old_prefix, new_item, raw_item, tags) -> {:hmac, 0}
      true -> {:visible, visible_child_overlap(old_item, new_item)}
    end
  end

  def child_subset_score(_old_l, _old_bi, _new_item, _raw_item, _old_prefix, _tags),
    do: {:visible, 0}

  @doc """
  Breaks ties within `{key => old_idxs}` / `{key => new_idxs}` shallow-field
  groups using `child_subset_score/6`, adding mutually-unique strict winners to
  `{m, uo, un}`.
  """
  def match_child_subset_groups(state, o_groups, n_groups, {old_l, new_l, raw_l, prefix, tags}) do
    Enum.reduce(o_groups, state, fn {k, old_idxs}, {acc_m, acc_uo, acc_un} ->
      case Map.get(n_groups, k) do
        new_idxs when is_list(new_idxs) and new_idxs != [] ->
          picks =
            for oi <- old_idxs,
                best_ni = unique_best_child(oi, new_idxs, old_l, new_l, raw_l, prefix, tags),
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

  @doc "Returns `true` when `old_l == new_l` and underlying hidden fields are provably unchanged."
  def list_unchanged?(old_l, new_l, raw_l, path, tags)
      when is_list(old_l) and is_list(new_l) and old_l == new_l do
    if old_l == [] or RowTags.unique_keyed_map_list?(old_l) do
      true
    else
      salt = is_map(tags) && tags[:salt]
      old_full = is_map(tags) && get_in(tags, [:base_tags, path])
      old_shallow = is_map(tags) && get_in(tags, [:shallow_tags, path])

      if is_binary(salt) and is_list(raw_l) and length(raw_l) == length(new_l) do
        new_full = tag_list(raw_l, new_l, salt)
        new_shallow = shallow_tag_list(raw_l, new_l, salt)

        cond do
          is_list(old_full) ->
            old_full == new_full and (is_nil(old_shallow) or old_shallow == new_shallow)

          is_list(new_full) ->
            Enum.all?(new_full, &is_nil/1)

          true ->
            false
        end
      else
        not restricted_tags?(old_full, old_shallow) or length(Enum.uniq(old_l)) == length(old_l)
      end
    end
  end

  def list_unchanged?(_old_l, _new_l, _raw_l, _path, _tags), do: false

  @doc "Returns `true` when `old_v`/`new_v` has restricted HMAC tags or duplicate visible rows."
  def restricted_or_ambiguous_list?(old_v, new_v, raw_v, path, tags)
      when is_list(old_v) and is_list(new_v) do
    salt = is_map(tags) && tags[:salt]
    old_full = is_map(tags) && get_in(tags, [:base_tags, path])
    old_shallow = is_map(tags) && get_in(tags, [:shallow_tags, path])

    new_full =
      if is_binary(salt) and is_list(raw_v) and length(raw_v) == length(new_v),
        do: tag_list(raw_v, new_v, salt)

    restricted_tags?(old_full, old_shallow) or restricted_tags?(new_full, nil) or
      length(Enum.uniq(old_v)) < length(old_v) or length(Enum.uniq(new_v)) < length(new_v)
  end

  def restricted_or_ambiguous_list?(_old_v, _new_v, _raw_v, _path, _tags), do: false

  @doc """
  Rebases stored `base_tags` and `shallow_tags` entries for `path` -> `new_p`
  across a remote frame, recomputing from `(raw_v, new_v, salt)` whenever the
  raw baseline list is available.
  """
  def rebase_tag_entries(path, new_p, old_v, new_v, raw_v, salt, {base_map, shallow_map}, {b, s}) do
    next_b =
      case Map.fetch(base_map, path) do
        {:ok, val} -> rebase_base_entry(new_p, val, old_v, new_v, raw_v, salt, b)
        :error -> b
      end

    next_s =
      case Map.fetch(shallow_map, path) do
        {:ok, val} -> rebase_shallow_entry(new_p, val, old_v, new_v, raw_v, salt, next_b, s)
        :error -> s
      end

    {next_b, next_s}
  end

  defp unique_best_child(oi, new_idxs, old_l, new_l, raw_l, old_prefix, tags) do
    scored =
      for ni <- new_idxs do
        raw_item = if is_list(raw_l), do: Enum.at(raw_l, ni)

        {_kind, count} =
          child_subset_score(old_l, oi, Enum.at(new_l, ni), raw_item, old_prefix, tags)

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

  defp rebase_base_entry(new_p, _val, _old_v, new_v, raw_v, salt, acc_b)
       when is_list(new_v) and is_list(raw_v) and length(new_v) == length(raw_v) and
              is_binary(salt) do
    retagged = tag_list(raw_v, new_v, salt)

    if is_list(retagged) and
         (RowTags.trackable_map_list?(new_v) or Enum.any?(retagged, &(not is_nil(&1)))),
       do: Map.put(acc_b, new_p, retagged),
       else: acc_b
  end

  defp rebase_base_entry(new_p, val, old_v, new_v, _raw_v, _salt, acc_b) when old_v == new_v do
    if safe_blind_carry?(old_v, val, nil), do: Map.put(acc_b, new_p, val), else: acc_b
  end

  defp rebase_base_entry(_new_p, _val, _old_v, _new_v, _raw_v, _salt, acc_b), do: acc_b

  defp rebase_shallow_entry(new_p, _val, _old_v, new_v, raw_v, salt, acc_b, acc_s)
       when is_list(new_v) and is_list(raw_v) and length(new_v) == length(raw_v) and
              is_binary(salt) do
    if RowTags.trackable_map_list?(new_v) or Map.has_key?(acc_b, new_p) do
      case shallow_tag_list(raw_v, new_v, salt) do
        retagged when is_list(retagged) -> Map.put(acc_s, new_p, retagged)
        _ -> acc_s
      end
    else
      acc_s
    end
  end

  defp rebase_shallow_entry(new_p, val, old_v, new_v, _raw_v, _salt, _acc_b, acc_s)
       when old_v == new_v do
    if safe_blind_carry?(old_v, nil, val), do: Map.put(acc_s, new_p, val), else: acc_s
  end

  defp rebase_shallow_entry(_new_p, _val, _ov, _nv, _rv, _salt, _acc_b, acc_s), do: acc_s

  defp safe_blind_carry?(old_v, full_tags, shallow_tags) when is_list(old_v) do
    RowTags.unique_keyed_map_list?(old_v) or not restricted_tags?(full_tags, shallow_tags) or
      length(Enum.uniq(old_v)) == length(old_v)
  end

  defp safe_blind_carry?(_old_v, _full_tags, _shallow_tags), do: true

  defp restricted_tags?(full_tags, shallow_tags) do
    (is_list(full_tags) and Enum.any?(full_tags, &is_binary/1)) or
      (is_list(shallow_tags) and
         Enum.any?(extract_restricted_tags(shallow_tags) || [], &is_binary/1))
  end

  defp restricted_child_diff?(old_bi, old_prefix, new_item, raw_item, tags) do
    old_full = is_map(tags) && get_in(tags, [:base_tags, old_prefix])
    old_rest = is_map(tags) && extract_restricted_tags(get_in(tags, [:shallow_tags, old_prefix]))

    old_child? =
      is_list(old_full) and is_binary(Enum.at(old_full, old_bi)) and
        not (is_list(old_rest) and is_binary(Enum.at(old_rest, old_bi)))

    new_child? =
      is_map(raw_item) and
        restricted_diff(raw_item, new_item) != shallow_restricted_diff(raw_item, new_item)

    old_child? or new_child?
  end

  defp restricted_diff(raw_map, clamped_map, skip_children? \\ false)
       when is_map(raw_map) and is_map(clamped_map) do
    Enum.reduce(raw_map, %{}, fn {k, raw_v}, acc ->
      if skip_children? and child_array?(raw_v) do
        acc
      else
        case Map.fetch(clamped_map, k) do
          :error ->
            Map.put(acc, k, raw_v)

          {:ok, clamped_v} when raw_v == clamped_v ->
            acc

          {:ok, clamped_v} when is_map(raw_v) and is_map(clamped_v) ->
            sub = restricted_diff(raw_v, clamped_v, skip_children?)
            if map_size(sub) == 0, do: acc, else: Map.put(acc, k, sub)

          {:ok, _clamped_v} ->
            Map.put(acc, k, raw_v)
        end
      end
    end)
  end

  defp shallow_restricted_diff(raw_map, clamped_map),
    do: restricted_diff(raw_map, clamped_map, true)

  defp child_array?([]), do: true
  defp child_array?(list) when is_list(list), do: Enum.all?(list, &is_map/1)
  defp child_array?(_other), do: false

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

  defp child_hmac_overlap(old_non_nil, new_item, raw_item, rel_path, salt)
       when is_binary(salt) and is_map(raw_item) do
    new_child = map_path_get(new_item, rel_path)
    raw_child = map_path_get(raw_item, rel_path)

    case tag_list(raw_child, new_child, salt) do
      new_tags when is_list(new_tags) ->
        multiset_overlap(old_non_nil, Enum.filter(new_tags, &is_binary/1))

      _ ->
        0
    end
  end

  defp child_hmac_overlap(_old_non_nil, _new_item, _raw_item, _rel_path, _salt), do: 0

  defp map_path_get(val, []), do: val
  defp map_path_get(%{} = map, [k | rest]), do: map_path_get(Map.get(map, k), rest)
  defp map_path_get(_val, _path), do: nil

  defp visible_child_overlap(old_item, new_item) when is_map(old_item) and is_map(new_item) do
    Enum.reduce(old_item, 0, fn {k, old_v}, acc ->
      new_v = Map.get(new_item, k)

      cond do
        is_list(old_v) and old_v != [] and Enum.all?(old_v, &is_map/1) and is_list(new_v) ->
          acc + multiset_overlap(old_v, new_v)

        is_map(old_v) and is_map(new_v) ->
          acc + visible_child_overlap(old_v, new_v)

        true ->
          acc
      end
    end)
  end

  defp visible_child_overlap(_old_item, _new_item), do: 0

  defp multiset_overlap(list_a, list_b) do
    counts_a = Enum.frequencies(list_a)
    counts_b = Enum.frequencies(list_b)

    Enum.reduce(counts_a, 0, fn {val, ca}, acc ->
      acc + min(ca, Map.get(counts_b, val, 0))
    end)
  end
end
