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

  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowChildSubset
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
  Computes viewer-invariant full-row HMACs over each unredacted map row in
  `raw_list` (covering own fields and nested descendants alike).
  """
  def raw_tag_list(raw_list, <<_::binary-size(32)>> = salt) when is_list(raw_list) do
    Enum.map(raw_list, &raw_tag_item(&1, salt))
  end

  def raw_tag_list(_raw_list, _salt), do: nil

  @doc """
  Computes a viewer-invariant full-row HMAC over the entire unredacted map
  `raw_item`, or `nil` for non-map entries.
  """
  def raw_tag_item(raw_item, salt) when is_map(raw_item) do
    :crypto.mac(:hmac, :sha256, salt, :erlang.term_to_binary({:raw_row, raw_item}))
  end

  def raw_tag_item(_raw_item, _salt), do: nil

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
  Computes frequency maps `{b_own, t_own, b_rest, t_rest}` across full shallow
  tag lists so matchers can distinguish unique vs shared shallow tags.
  """
  def shallow_tag_counts(b_sh, t_sh) when is_list(b_sh) and is_list(t_sh) do
    {tag_counts(extract_own_tags(b_sh)), tag_counts(extract_own_tags(t_sh)),
     tag_counts(extract_restricted_tags(b_sh)), tag_counts(extract_restricted_tags(t_sh))}
  end

  def shallow_tag_counts(_b_sh, _t_sh), do: nil

  @doc """
  Returns `true` when either row's shallow own-field or shallow restricted-field
  tag occurs more than once in the full base or target list.
  """
  def shared_shallow_tag?({bo, br}, {to, tr}, {b_own, t_own, b_rest, t_rest}) do
    shared_tag?(bo, to, b_own, t_own) or shared_tag?(br, tr, b_rest, t_rest)
  end

  def shared_shallow_tag?(_bs, _ts, _counts), do: false

  defdelegate child_subset_score(old_l, old_bi, new_item, raw_item, old_prefix, tags),
    to: RowChildSubset

  defdelegate match_child_subset_groups(state, o_groups, n_groups, ctx), to: RowChildSubset

  @doc "Returns `true` when `old_l == new_l` and underlying hidden fields are provably unchanged."
  def list_unchanged?(old_l, new_l, raw_l, path, tags)
      when is_list(old_l) and is_list(new_l) and old_l == new_l do
    if old_l == [] or RowTags.unique_keyed_map_list?(old_l) do
      true
    else
      salt = is_map(tags) && tags[:salt]
      old_full = is_map(tags) && get_in(tags, [:base_tags, path])
      old_shallow = is_map(tags) && get_in(tags, [:shallow_tags, path])
      old_raw = is_map(tags) && get_in(tags, [:raw_tags, path])

      if is_binary(salt) and is_list(raw_l) and length(raw_l) == length(new_l) do
        new_full = tag_list(raw_l, new_l, salt)
        new_shallow = shallow_tag_list(raw_l, new_l, salt)
        new_raw = raw_tag_list(raw_l, salt)

        cond do
          is_list(old_raw) and length(old_raw) == length(new_raw) ->
            old_raw == new_raw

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
  Rebases stored `base_tags`, `shallow_tags`, and `raw_tags` entries for
  `path` -> `new_p` across a remote frame, recomputing from `(raw_v, new_v, salt)`
  whenever the raw baseline list is available.
  """
  def rebase_tag_entries(
        path,
        new_p,
        old_v,
        new_v,
        raw_v,
        salt,
        {base_map, shallow_map, raw_map},
        {b, s, r}
      ) do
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

    next_r =
      case Map.fetch(raw_map, path) do
        {:ok, val} ->
          rebase_raw_entry(
            new_p,
            val,
            old_v,
            new_v,
            raw_v,
            salt,
            {Map.get(base_map, path), Map.get(shallow_map, path)},
            next_b,
            r
          )

        :error ->
          r
      end

    {next_b, next_s, next_r}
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

  defp rebase_raw_entry(new_p, _val, _old_v, new_v, raw_v, salt, _orig, acc_b, acc_r)
       when is_list(new_v) and is_list(raw_v) and length(new_v) == length(raw_v) and
              is_binary(salt) do
    if RowTags.trackable_map_list?(new_v) or Map.has_key?(acc_b, new_p) do
      case raw_tag_list(raw_v, salt) do
        retagged when is_list(retagged) -> Map.put(acc_r, new_p, retagged)
        _ -> acc_r
      end
    else
      acc_r
    end
  end

  defp rebase_raw_entry(new_p, val, old_v, new_v, _raw_v, _salt, {orig_b, orig_s}, _acc_b, acc_r)
       when old_v == new_v do
    if safe_blind_carry?(old_v, orig_b, orig_s), do: Map.put(acc_r, new_p, val), else: acc_r
  end

  defp rebase_raw_entry(_new_p, _val, _ov, _nv, _rv, _salt, _orig, _acc_b, acc_r), do: acc_r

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

  defp shared_tag?(b_tag, t_tag, b_counts, t_counts) do
    (b_tag != nil and Map.get(b_counts, b_tag, 0) > 1) or
      (t_tag != nil and Map.get(t_counts, t_tag, 0) > 1)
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
end
