defmodule BarkparkWeb.Studio.Desk.ViewerRestore.RowTags do
  @moduledoc """
  Opaque server-side row identity and provenance for unkeyed (and duplicate-keyed)
  array fields — including nested arrays inside keyed or unkeyed parent groups —
  across demotion → promotion transitions.

  NEVER stores plaintext private field values on the socket while demoted:
  computes per-row HMAC-SHA256 tags keyed by a per-socket random 32-byte salt
  over each row's restricted diff, plus integer base-index provenance across
  LiveView `array_op` mutations (`remove_row`, `move_up`, `move_down`,
  `move_row`, `insert_row`, `add_row`, `duplicate_row`).
  """

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.Envelope
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowProvenance

  @doc """
  Opaque integer fingerprint of a stored document baseline (`editor_store_doc`
  or `editor_doc`) used to detect when a save or reload has advanced the
  baseline so stale `array_op` provenance cannot survive past a saved write.
  """
  def doc_stamp(%{} = doc) do
    :erlang.phash2({Map.get(doc, :doc_id), Map.get(doc, :rev), Map.get(doc, :content)})
  end

  def doc_stamp(_doc), do: nil

  @doc """
  Captures opaque HMAC tags for trackable list rows (unkeyed or duplicate-`_key`
  map lists, at top level or nested inside maps/arrays) from `raw_doc` vs
  `clamped_doc` and records local base-index provenance from `old_form` (before
  redaction) plus any matching `array_op` provenance recorded against `raw_doc`.
  """
  def capture(raw_doc, clamped_doc, old_form, schema, %CallerContext{} = viewer, existing) do
    salt =
      case existing do
        %{salt: <<_::binary-size(32)>> = s} -> s
        _ -> :crypto.strong_rand_bytes(32)
      end

    raw_stamp = doc_stamp(raw_doc)
    clamped_stamp = doc_stamp(clamped_doc)
    raw_base = Content.doc_to_form(raw_doc, schema)
    clamped_base = Content.doc_to_form(clamped_doc, schema)

    already_tagged? =
      match?(%{doc_stamp: ^raw_stamp}, existing) and
        (map_size(existing[:base_tags] || %{}) > 0 or
           map_size(existing[:shallow_tags] || %{}) > 0 or
           map_size(existing[:raw_tags] || %{}) > 0)

    if already_tagged? and clamped_stamp == raw_stamp and raw_base == clamped_base do
      existing
    else
      existing_local =
        case existing do
          %{local_base_indices: %{} = local, doc_stamp: ^raw_stamp} -> local
          %{local_base_indices: %{} = local} when not is_map_key(existing, :doc_stamp) -> local
          _ -> %{}
        end

      existing_remote =
        case existing do
          %{remote_base_indices: %{} = remote, doc_stamp: ^raw_stamp} -> remote
          %{remote_base_indices: %{} = remote} when not is_map_key(existing, :doc_stamp) -> remote
          _ -> %{}
        end

      old_form = if is_map(old_form), do: old_form, else: %{}
      owner_id = Map.get(raw_doc, :owner_id)

      redacted_old =
        old_form
        |> Map.drop(["title", "status"])
        |> Envelope.redact(schema, viewer, owner_id)

      {base_tags, shallow_tags, raw_tags, local_indices} =
        collect_map(
          raw_base,
          clamped_base,
          old_form,
          redacted_old,
          [],
          salt,
          existing_local,
          {%{}, %{}, %{}, %{}}
        )

      {base_tags, shallow_tags, raw_tags} =
        if already_tagged? do
          merge_reclamped_tags(
            existing,
            raw_base,
            clamped_base,
            base_tags,
            shallow_tags,
            raw_tags
          )
        else
          {base_tags, shallow_tags, raw_tags}
        end

      %{
        salt: salt,
        doc_stamp: clamped_stamp,
        base_tags: base_tags,
        shallow_tags: shallow_tags,
        raw_tags: raw_tags,
        local_base_indices: local_indices,
        remote_base_indices: existing_remote
      }
    end
  end

  def capture(_raw_doc, _clamped_doc, _old_form, _schema, _viewer, _existing), do: nil

  # When re-clamping an already-clamped baseline under a stricter restricted
  # viewer, preserve authoritative per-row digests rather than dropping every
  # digest for a list whenever a descendant field becomes newly hidden:
  #   * `raw_tags` hashes the entire original unredacted row (including nested
  #     child fields/arrays) and is completely viewer-invariant — keep it intact
  #     across stricter re-clamps so rows differing only in nested private child
  #     fields stay uniquely identifiable.
  #   * `shallow_tags`'s `own_tag` hashes all own non-child-array fields of the
  #     original unredacted row and is viewer-invariant — keep it intact across
  #     stricter re-clamps, preserving or XOR-combining `restricted_tag` when
  #     additional own shallow fields become hidden.
  #   * `base_tags` keeps a row's prior full digest if untouched, takes the
  #     fresh digest if no prior fields were hidden, and XOR-combines sequential
  #     disjoint restricted-diff digests (`RowDigest.combine_restricted_tags/2`)
  #     so the resulting digest stays orthogonal to mutable public fields.
  defp merge_reclamped_tags(existing, raw_base, clamped_base, base_tags, shallow_tags, raw_tags) do
    prev_base = existing[:base_tags] || %{}
    prev_shallow = existing[:shallow_tags] || %{}
    prev_raw = existing[:raw_tags] || %{}

    prev_paths =
      prev_base
      |> Map.keys()
      |> Kernel.++(Map.keys(prev_shallow))
      |> Kernel.++(Map.keys(prev_raw))
      |> MapSet.new()

    Enum.reduce(prev_paths, {base_tags, shallow_tags, raw_tags}, fn path, {b_acc, s_acc, r_acc} ->
      raw_v = RowProvenance.value_at_canon_path(raw_base, path)
      clamped_v = RowProvenance.value_at_canon_path(clamped_base, path)

      cond do
        raw_v == clamped_v ->
          {put_prev_tag(b_acc, prev_base, path), put_prev_tag(s_acc, prev_shallow, path),
           put_prev_tag(r_acc, prev_raw, path)}

        is_list(raw_v) and is_list(clamped_v) and length(raw_v) == length(clamped_v) ->
          merge_reclamped_list_path(
            path,
            raw_v,
            clamped_v,
            {Map.get(prev_base, path), Map.get(prev_shallow, path), Map.get(prev_raw, path)},
            {b_acc, s_acc, r_acc}
          )

        true ->
          {Map.delete(b_acc, path), Map.delete(s_acc, path), Map.delete(r_acc, path)}
      end
    end)
  end

  defp put_prev_tag(acc, prev_map, path) do
    case Map.fetch(prev_map, path) do
      {:ok, val} -> Map.put(acc, path, val)
      :error -> acc
    end
  end

  defp merge_reclamped_list_path(
         path,
         raw_v,
         clamped_v,
         {prev_b, prev_s, prev_r},
         {b_acc, s_acc, r_acc}
       ) do
    new_b = Map.get(b_acc, path)
    new_s = Map.get(s_acc, path)
    new_r = Map.get(r_acc, path)
    len = length(raw_v)

    merged_b =
      if is_list(prev_b) and length(prev_b) == len do
        for i <- 0..(len - 1)//1 do
          raw_item = Enum.at(raw_v, i)
          clamped_item = Enum.at(clamped_v, i)
          pb = Enum.at(prev_b, i)
          nb = if is_list(new_b), do: Enum.at(new_b, i)

          cond do
            raw_item == clamped_item -> pb
            is_nil(pb) -> nb
            is_binary(pb) and is_binary(nb) -> RowDigest.combine_restricted_tags(pb, nb)
            true -> nil
          end
        end
      else
        new_b
      end

    merged_s =
      if is_list(prev_s) and length(prev_s) == len do
        for i <- 0..(len - 1)//1 do
          raw_item = Enum.at(raw_v, i)
          clamped_item = Enum.at(clamped_v, i)
          ps = Enum.at(prev_s, i)
          ns = if is_list(new_s), do: Enum.at(new_s, i)
          merge_reclamped_shallow_item(raw_item, clamped_item, ps, ns)
        end
      else
        new_s
      end

    merged_r =
      if is_list(prev_r) and length(prev_r) == len,
        do: prev_r,
        else: new_r

    has_signal? =
      (is_list(merged_b) and Enum.any?(merged_b, &is_binary/1)) or
        (is_list(merged_r) and Enum.any?(merged_r, &is_binary/1)) or
        (is_list(merged_s) and
           Enum.any?(merged_s, fn
             {own, rest} -> is_binary(own) or is_binary(rest)
             _ -> false
           end))

    if has_signal? do
      b_acc =
        if is_list(merged_b), do: Map.put(b_acc, path, merged_b), else: Map.delete(b_acc, path)

      s_acc =
        if is_list(merged_s), do: Map.put(s_acc, path, merged_s), else: Map.delete(s_acc, path)

      r_acc =
        if is_list(merged_r), do: Map.put(r_acc, path, merged_r), else: Map.delete(r_acc, path)

      {b_acc, s_acc, r_acc}
    else
      {Map.delete(b_acc, path), Map.delete(s_acc, path), Map.delete(r_acc, path)}
    end
  end

  defp merge_reclamped_shallow_item(raw_item, clamped_item, {prev_own, prev_rest}, ns) do
    new_rest =
      case ns do
        {_own, r} -> r
        _ -> nil
      end

    rest =
      cond do
        RowDigest.shallow_own_fields(raw_item) == RowDigest.shallow_own_fields(clamped_item) ->
          prev_rest

        is_nil(prev_rest) ->
          new_rest

        is_binary(prev_rest) and is_binary(new_rest) ->
          RowDigest.combine_restricted_tags(prev_rest, new_rest)

        true ->
          nil
      end

    {prev_own, rest}
  end

  defp merge_reclamped_shallow_item(_raw_item, _clamped_item, _ps, ns), do: ns

  @doc """
  Recomputes opaque HMAC tags for a freshly reloaded list against its clamped
  projection using `salt`.
  """
  defdelegate tag_list(fresh_list, clamped_list, salt), to: RowDigest

  defdelegate shallow_tag_list(fresh_list, clamped_list, salt), to: RowDigest

  defdelegate raw_tag_list(fresh_list, salt), to: RowDigest

  @doc """
  Extracts per-path tag/provenance metadata for `path` from the socket's
  `desk_row_tags` assign.
  """
  def for_path(
        %{salt: salt, base_tags: base_tags, local_base_indices: local_indices} = tags,
        path
      ) do
    %{
      salt: salt,
      base_tags: Map.get(base_tags, path),
      shallow_tags: Map.get(Map.get(tags, :shallow_tags, %{}), path),
      raw_tags: Map.get(Map.get(tags, :raw_tags, %{}), path),
      local_base_indices: Map.get(local_indices, path),
      remote_base_indices: Map.get(Map.get(tags, :remote_base_indices, %{}), path)
    }
  end

  def for_path(_tags, _path), do: nil

  @doc """
  Returns `true` when `row_tags` holds non-identity local row provenance at
  `path` or any descendant path under `path` (e.g. a pending reorder of two
  unkeyed rows that look identical after redaction).
  """
  def has_pending_provenance?(%{local_base_indices: %{} = local_indices}, path)
      when is_list(path) do
    Enum.any?(local_indices, fn {p, prov} ->
      is_list(p) and List.starts_with?(p, path) and non_identity_provenance?(prov)
    end)
  end

  def has_pending_provenance?(_tags, _path), do: false

  @doc """
  Returns `true` when `row_tags` holds any tag or provenance entry at or beneath
  `path`. Used to bridge `{:idx, bi}` and `{:key, k}` parent path lookups when a
  remote insertion duplicates a previously unique parent `"_key"`.
  """
  def has_any_path?(%{base_tags: base_tags, local_base_indices: local_indices} = tags, path)
      when is_list(path) do
    any_prefix?(local_indices, path) or
      any_prefix?(base_tags, path) or
      any_prefix?(Map.get(tags, :shallow_tags, %{}), path) or
      any_prefix?(Map.get(tags, :raw_tags, %{}), path) or
      any_prefix?(Map.get(tags, :remote_base_indices, %{}), path)
  end

  def has_any_path?(_tags, _path), do: false

  defdelegate track_array_op(socket, key_path, action, idx, params, current_list),
    to: RowProvenance

  defdelegate track_array_op(socket, key_path, action, idx, params, current_list, after_list),
    to: RowProvenance

  defdelegate rebase(tags, old_base, new_base, schema, unsaved_keys), to: RowProvenance

  defdelegate rebase(tags, old_base, new_base, schema, unsaved_keys, raw_new_base),
    to: RowProvenance

  defdelegate rebase(tags, old_base, new_base, schema, unsaved_keys, raw_new_base, local_form),
    to: RowProvenance

  @doc false
  def unique_keyed_map_list?([]), do: false

  def unique_keyed_map_list?(list) when is_list(list) do
    Enum.all?(list, &match?(%{"_key" => k} when is_binary(k), &1)) and
      length(list) == list |> Enum.map(& &1["_key"]) |> MapSet.new() |> MapSet.size()
  end

  def unique_keyed_map_list?(_other), do: false

  @doc false
  def trackable_map_list?([]), do: false

  def trackable_map_list?(list) when is_list(list),
    do: Enum.all?(list, &is_map/1) and not unique_keyed_map_list?(list)

  def trackable_map_list?(_other), do: false

  defp any_prefix?(%{} = map, path),
    do: Enum.any?(map, fn {p, _v} -> is_list(p) and List.starts_with?(p, path) end)

  defp any_prefix?(_other, _path), do: false

  defp non_identity_provenance?(prov) when is_list(prov) do
    prov != Enum.to_list(0..(length(prov) - 1)//1)
  end

  defp non_identity_provenance?(_), do: false

  defp collect_map(raw, clamped, old, redacted_old, path, salt, existing_local, acc)
       when is_map(raw) and is_map(clamped) do
    old = if is_map(old), do: old, else: %{}
    redacted_old = if is_map(redacted_old), do: redacted_old, else: %{}

    Enum.reduce(raw, acc, fn {k, raw_v}, acc ->
      clamped_v = Map.get(clamped, k)
      old_v = Map.get(old, k)
      redacted_old_v = Map.get(redacted_old, k)
      sub_path = path ++ [k]

      cond do
        is_list(raw_v) and is_list(clamped_v) ->
          collect_list(
            raw_v,
            clamped_v,
            old_v,
            redacted_old_v,
            sub_path,
            salt,
            existing_local,
            acc
          )

        is_map(raw_v) and is_map(clamped_v) ->
          collect_map(
            raw_v,
            clamped_v,
            old_v,
            redacted_old_v,
            sub_path,
            salt,
            existing_local,
            acc
          )

        true ->
          acc
      end
    end)
  end

  defp collect_map(_raw, _clamped, _old, _redacted_old, _path, _salt, _existing_local, acc),
    do: acc

  defp collect_list(raw_v, clamped_v, old_v, redacted_old_v, path, salt, existing_local, acc) do
    cond do
      unique_keyed_map_list?(raw_v) ->
        {tags_acc, shallow_acc, raw_acc, local_acc} = acc
        b_tags = tag_list(raw_v, clamped_v, salt)
        s_tags = shallow_tag_list(raw_v, clamped_v, salt)
        r_tags = raw_tag_list(raw_v, salt)
        has_restricted? = is_list(b_tags) and Enum.any?(b_tags, &(not is_nil(&1)))
        tags_acc = if has_restricted?, do: Map.put(tags_acc, path, b_tags), else: tags_acc

        shallow_acc =
          if has_restricted? and is_list(s_tags),
            do: Map.put(shallow_acc, path, s_tags),
            else: shallow_acc

        raw_acc =
          if has_restricted? and is_list(r_tags),
            do: Map.put(raw_acc, path, r_tags),
            else: raw_acc

        local_acc =
          if trackable_map_list?(old_v) or Map.has_key?(existing_local, path) do
            derived =
              derive_local_indices(
                path,
                b_tags,
                s_tags,
                clamped_v,
                old_v,
                redacted_old_v,
                salt,
                existing_local
              )

            if is_list(derived), do: Map.put(local_acc, path, derived), else: local_acc
          else
            local_acc
          end

        clamped_by_k = keyed_by_id(clamped_v)
        old_by_k = keyed_by_id(old_v)
        redacted_by_k = keyed_by_id(redacted_old_v)

        Enum.reduce(raw_v, {tags_acc, shallow_acc, raw_acc, local_acc}, fn %{"_key" => k} =
                                                                             raw_item,
                                                                           sub_acc ->
          collect_map(
            raw_item,
            Map.get(clamped_by_k, k),
            Map.get(old_by_k, k),
            Map.get(redacted_by_k, k),
            path ++ [{:key, k}],
            salt,
            existing_local,
            sub_acc
          )
        end)

      trackable_map_list?(raw_v) ->
        {tags_acc, shallow_acc, raw_acc, local_acc} = acc
        b_tags = tag_list(raw_v, clamped_v, salt)
        s_tags = shallow_tag_list(raw_v, clamped_v, salt)
        r_tags = raw_tag_list(raw_v, salt)
        tags_acc = if is_list(b_tags), do: Map.put(tags_acc, path, b_tags), else: tags_acc

        shallow_acc =
          if is_list(s_tags), do: Map.put(shallow_acc, path, s_tags), else: shallow_acc

        raw_acc = if is_list(r_tags), do: Map.put(raw_acc, path, r_tags), else: raw_acc

        derived =
          derive_local_indices(
            path,
            b_tags,
            s_tags,
            clamped_v,
            old_v,
            redacted_old_v,
            salt,
            existing_local
          )

        local_acc = if is_list(derived), do: Map.put(local_acc, path, derived), else: local_acc
        base_to_local = invert_provenance(derived, length(raw_v), old_v)

        raw_v
        |> Enum.with_index()
        |> Enum.reduce({tags_acc, shallow_acc, raw_acc, local_acc}, fn {raw_item, bi}, sub_acc ->
          clamped_item = Enum.at(clamped_v, bi)
          li = Map.get(base_to_local, bi)
          old_item = if is_integer(li) and is_list(old_v), do: Enum.at(old_v, li)

          redacted_item =
            if is_integer(li) and is_list(redacted_old_v), do: Enum.at(redacted_old_v, li)

          collect_map(
            raw_item,
            clamped_item,
            old_item,
            redacted_item,
            path ++ [{:idx, bi}],
            salt,
            existing_local,
            sub_acc
          )
        end)

      true ->
        acc
    end
  end

  defp keyed_by_id(list) when is_list(list) do
    for %{"_key" => k} = item <- list, is_binary(k), into: %{}, do: {k, item}
  end

  defp keyed_by_id(_), do: %{}

  @doc false
  def find_unused_exact(base_list, item, used) do
    base_list
    |> Enum.with_index()
    |> Enum.find_value(fn {b, bi} -> if b == item and not MapSet.member?(used, bi), do: bi end)
  end

  @doc false
  defdelegate tag_counts(tags), to: RowDigest

  defp invert_provenance(prov, _raw_len, _old_v) when is_list(prov) do
    prov
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn
      {bi, li}, acc when is_integer(bi) -> Map.put_new(acc, bi, li)
      _, acc -> acc
    end)
  end

  defp invert_provenance(nil, raw_len, old_v) when is_list(old_v) and length(old_v) == raw_len do
    for i <- 0..(raw_len - 1)//1, into: %{}, do: {i, i}
  end

  defp invert_provenance(_prov, _raw_len, _old_v), do: %{}

  defp derive_local_indices(
         path,
         b_tags,
         b_shallow,
         clamped_base,
         old_list,
         redacted_old,
         salt,
         existing
       )
       when is_list(old_list) do
    case Map.get(existing, path) do
      prov when is_list(prov) and length(prov) == length(old_list) ->
        prov

      _ ->
        if is_list(b_tags) and is_list(redacted_old) and length(redacted_old) == length(old_list) do
          l_tags = tag_list(old_list, redacted_old, salt)
          l_shallow = shallow_tag_list(old_list, redacted_old, salt)
          match_local_by_tags(b_tags, b_shallow, clamped_base, l_tags, l_shallow, redacted_old)
        end
    end
  end

  defp derive_local_indices(_path, _bt, _bs, _clamped, _old, _redacted, _salt, _existing), do: nil

  defp match_local_by_tags(b_tags, b_shallow, clamped_base, l_tags, l_shallow, redacted_old)
       when is_list(b_tags) and is_list(l_tags) do
    b_counts = tag_counts(b_tags)
    l_counts = tag_counts(l_tags)
    b_index_by_tag = for {t, bi} <- Enum.with_index(b_tags), not is_nil(t), into: %{}, do: {t, bi}

    b_rest = RowDigest.extract_restricted_tags(b_shallow) || []
    l_rest = RowDigest.extract_restricted_tags(l_shallow) || List.duplicate(nil, length(l_tags))
    br_counts = tag_counts(b_rest)
    lr_counts = tag_counts(l_rest)
    br_by_tag = for {t, bi} <- Enum.with_index(b_rest), is_binary(t), into: %{}, do: {t, bi}

    {indices, _used} =
      l_tags
      |> Enum.zip(l_rest)
      |> Enum.zip(redacted_old)
      |> Enum.map_reduce(MapSet.new(), fn {{lt, lrt}, l_vis}, used ->
        cond do
          not is_nil(lt) and Map.get(b_counts, lt) == 1 and Map.get(l_counts, lt) == 1 ->
            bi = Map.fetch!(b_index_by_tag, lt)
            {bi, MapSet.put(used, bi)}

          is_binary(lrt) and Map.get(br_counts, lrt) == 1 and Map.get(lr_counts, lrt) == 1 and
              not MapSet.member?(used, Map.fetch!(br_by_tag, lrt)) ->
            bi = Map.fetch!(br_by_tag, lrt)
            {bi, MapSet.put(used, bi)}

          true ->
            case find_unused_exact(clamped_base, l_vis, used) do
              nil -> {nil, used}
              bi -> {bi, MapSet.put(used, bi)}
            end
        end
      end)

    if Enum.any?(indices, &is_integer/1), do: indices, else: nil
  end

  defp match_local_by_tags(_bt, _bs, _clamped, _lt, _ls, _redacted), do: nil
end
