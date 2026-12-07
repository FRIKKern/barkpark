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

    raw_base = Content.doc_to_form(raw_doc, schema)
    clamped_base = Content.doc_to_form(clamped_doc, schema)
    old_form = if is_map(old_form), do: old_form, else: %{}
    owner_id = Map.get(raw_doc, :owner_id)

    redacted_old =
      old_form
      |> Map.drop(["title", "status"])
      |> Envelope.redact(schema, viewer, owner_id)

    {base_tags, local_indices} =
      collect_map(
        raw_base,
        clamped_base,
        old_form,
        redacted_old,
        [],
        salt,
        existing_local,
        {%{}, %{}}
      )

    %{
      salt: salt,
      doc_stamp: doc_stamp(clamped_doc),
      base_tags: base_tags,
      local_base_indices: local_indices,
      remote_base_indices: existing_remote
    }
  end

  def capture(_raw_doc, _clamped_doc, _old_form, _schema, _viewer, _existing), do: nil

  @doc """
  Recomputes opaque HMAC tags for a freshly reloaded list against its clamped
  projection using `salt`.
  """
  def tag_list(fresh_list, clamped_list, <<_::binary-size(32)>> = salt)
      when is_list(fresh_list) and is_list(clamped_list) and
             length(fresh_list) == length(clamped_list) do
    Enum.zip_with(fresh_list, clamped_list, fn fresh_item, clamped_item ->
      tag_item(fresh_item, clamped_item, salt)
    end)
  end

  def tag_list(_fresh_list, _clamped_list, _salt), do: nil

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
        {tags_acc, local_acc} = acc
        b_tags = tag_list(raw_v, clamped_v, salt)

        tags_acc =
          if is_list(b_tags) and Enum.any?(b_tags, &(not is_nil(&1))),
            do: Map.put(tags_acc, path, b_tags),
            else: tags_acc

        local_acc =
          if trackable_map_list?(old_v) or Map.has_key?(existing_local, path) do
            derived =
              derive_local_indices(
                path,
                b_tags,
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

        Enum.reduce(raw_v, {tags_acc, local_acc}, fn %{"_key" => k} = raw_item, sub_acc ->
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
        {tags_acc, local_acc} = acc
        b_tags = tag_list(raw_v, clamped_v, salt)
        tags_acc = if is_list(b_tags), do: Map.put(tags_acc, path, b_tags), else: tags_acc

        derived =
          derive_local_indices(
            path,
            b_tags,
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
        |> Enum.reduce({tags_acc, local_acc}, fn {raw_item, bi}, sub_acc ->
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

  defp tag_item(raw_item, clamped_item, salt) when is_map(raw_item) and is_map(clamped_item) do
    diff = restricted_diff(raw_item, clamped_item)

    if map_size(diff) == 0 do
      nil
    else
      :crypto.mac(:hmac, :sha256, salt, :erlang.term_to_binary(diff))
    end
  end

  defp tag_item(_raw_item, _clamped_item, _salt), do: nil

  defp restricted_diff(raw_map, clamped_map) when is_map(raw_map) and is_map(clamped_map) do
    Enum.reduce(raw_map, %{}, fn {k, raw_v}, acc ->
      case Map.fetch(clamped_map, k) do
        :error ->
          Map.put(acc, k, raw_v)

        {:ok, clamped_v} when raw_v == clamped_v ->
          acc

        {:ok, clamped_v} when is_map(raw_v) and is_map(clamped_v) ->
          sub = restricted_diff(raw_v, clamped_v)
          if map_size(sub) == 0, do: acc, else: Map.put(acc, k, sub)

        {:ok, _clamped_v} ->
          Map.put(acc, k, raw_v)
      end
    end)
  end

  @doc false
  def find_unused_exact(base_list, item, used) do
    base_list
    |> Enum.with_index()
    |> Enum.find_value(fn {b, bi} -> if b == item and not MapSet.member?(used, bi), do: bi end)
  end

  @doc false
  def tag_counts(tags) do
    Enum.reduce(tags, %{}, fn
      nil, acc -> acc
      tag, acc -> Map.update(acc, tag, 1, &(&1 + 1))
    end)
  end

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

  defp derive_local_indices(path, b_tags, clamped_base, old_list, redacted_old, salt, existing)
       when is_list(old_list) do
    case Map.get(existing, path) do
      prov when is_list(prov) and length(prov) == length(old_list) ->
        prov

      _ ->
        if is_list(b_tags) and is_list(redacted_old) and length(redacted_old) == length(old_list) do
          l_tags = tag_list(old_list, redacted_old, salt)
          match_local_by_tags(b_tags, clamped_base, l_tags, redacted_old)
        end
    end
  end

  defp derive_local_indices(_path, _b_tags, _clamped, _old, _redacted, _salt, _existing), do: nil

  defp match_local_by_tags(b_tags, clamped_base, l_tags, redacted_old)
       when is_list(b_tags) and is_list(l_tags) do
    b_counts = tag_counts(b_tags)
    l_counts = tag_counts(l_tags)
    b_index_by_tag = for {t, bi} <- Enum.with_index(b_tags), not is_nil(t), into: %{}, do: {t, bi}

    {indices, _used} =
      l_tags
      |> Enum.zip(redacted_old)
      |> Enum.map_reduce(MapSet.new(), fn {lt, l_vis}, used ->
        cond do
          not is_nil(lt) and Map.get(b_counts, lt) == 1 and Map.get(l_counts, lt) == 1 ->
            bi = Map.fetch!(b_index_by_tag, lt)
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

  defp match_local_by_tags(_b_tags, _clamped, _l_tags, _redacted), do: nil
end
