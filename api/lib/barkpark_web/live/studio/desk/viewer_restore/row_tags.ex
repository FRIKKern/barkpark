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

  import Phoenix.Component, only: [assign: 3]

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.Envelope

  @doc """
  Opaque integer fingerprint of `editor_doc` used to detect when a save or
  reload has advanced the document baseline so stale `array_op` provenance
  cannot survive past a saved write.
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
      local_base_indices: local_indices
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
  def for_path(%{salt: salt, base_tags: base_tags, local_base_indices: local_indices}, path) do
    %{
      salt: salt,
      base_tags: Map.get(base_tags, path),
      local_base_indices: Map.get(local_indices, path)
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

  defp non_identity_provenance?(prov) when is_list(prov) do
    prov != Enum.to_list(0..(length(prov) - 1)//1)
  end

  defp non_identity_provenance?(_), do: false

  @doc """
  Updates unkeyed or duplicate-keyed array row provenance on `socket` for a
  LiveView `array_op` mutation so remove/move/insert operations preserve exact
  base-index identity if the save is held/refused before demotion.
  """
  def track_array_op(socket, key_path, action, idx, params, current_list)
      when is_list(key_path) and is_list(current_list) do
    if trackable_map_list?(current_list) do
      stamp = doc_stamp(socket.assigns[:editor_doc])

      existing =
        case socket.assigns[:desk_row_tags] do
          %{salt: _, doc_stamp: ^stamp} = map ->
            map

          %{salt: _} = map when not is_map_key(map, :doc_stamp) ->
            Map.put(map, :doc_stamp, stamp)

          _ ->
            %{
              salt: :crypto.strong_rand_bytes(32),
              doc_stamp: stamp,
              base_tags: %{},
              local_base_indices: %{}
            }
        end

      canon_path =
        canonical_path(key_path, socket.assigns[:editor_form], existing.local_base_indices)

      len = length(current_list)

      prov =
        case Map.get(existing.local_base_indices, canon_path) do
          list when is_list(list) and length(list) == len -> list
          _ -> if len > 0, do: Enum.to_list(0..(len - 1)), else: []
        end

      next_prov = apply_prov_op(prov, action, idx, params)
      next_local = Map.put(existing.local_base_indices, canon_path, next_prov)
      assign(socket, :desk_row_tags, %{existing | local_base_indices: next_local})
    else
      socket
    end
  end

  def track_array_op(socket, _key_path, _action, _idx, _params, _current_list), do: socket

  defp canonical_path(key_path, form, local_indices) do
    {rev_path, _cur} =
      Enum.reduce(key_path, {[], form}, fn seg, {acc, cur} ->
        cond do
          is_binary(seg) ->
            {[seg | acc], is_map(cur) && Map.get(cur, seg)}

          is_integer(seg) and is_list(cur) ->
            item = Enum.at(cur, seg)
            prefix = Enum.reverse(acc)

            step =
              cond do
                unique_keyed_map_list?(cur) and match?(%{"_key" => k} when is_binary(k), item) ->
                  {:key, item["_key"]}

                true ->
                  prov = Map.get(local_indices, prefix)
                  bi = if is_list(prov), do: Enum.at(prov, seg, seg), else: seg
                  {:idx, bi}
              end

            {[step | acc], item}

          true ->
            {[seg | acc], nil}
        end
      end)

    Enum.reverse(rev_path)
  end

  defp apply_prov_op(prov, "add_row", _idx, _params), do: prov ++ [:new]

  defp apply_prov_op(prov, "remove_row", idx, _params)
       when is_integer(idx) and idx >= 0 and idx < length(prov),
       do: List.delete_at(prov, idx)

  defp apply_prov_op(prov, "move_up", idx, _params)
       when is_integer(idx) and idx > 0 and idx < length(prov),
       do: move_at(prov, idx, idx - 1)

  defp apply_prov_op(prov, "move_down", idx, _params)
       when is_integer(idx) and idx >= 0 and idx + 1 < length(prov),
       do: move_at(prov, idx, idx + 1)

  defp apply_prov_op(prov, "move_row", idx, params)
       when is_integer(idx) and idx >= 0 and idx < length(prov) do
    case parse_idx(params["to"]) do
      to when is_integer(to) and to >= 0 and to < length(prov) and to != idx ->
        move_at(prov, idx, to)

      _ ->
        prov
    end
  end

  defp apply_prov_op(prov, "insert_row", idx, _params)
       when is_integer(idx) and idx >= 0 and idx <= length(prov),
       do: List.insert_at(prov, idx, :new)

  defp apply_prov_op(prov, "duplicate_row", idx, _params)
       when is_integer(idx) and idx >= 0 and idx < length(prov),
       do: List.insert_at(prov, idx + 1, :new)

  defp apply_prov_op(prov, _action, _idx, _params), do: prov

  defp move_at(prov, from, to) do
    {item, rest} = List.pop_at(prov, from)
    List.insert_at(rest, to, item)
  end

  defp parse_idx(i) when is_integer(i), do: i

  defp parse_idx(s) when is_binary(s),
    do: with({i, ""} <- Integer.parse(s), do: i, else: (_ -> nil))

  defp parse_idx(_), do: nil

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
        clamped_by_k = keyed_by_id(clamped_v)
        old_by_k = keyed_by_id(old_v)
        redacted_by_k = keyed_by_id(redacted_old_v)

        Enum.reduce(raw_v, acc, fn %{"_key" => k} = raw_item, acc ->
          collect_map(
            raw_item,
            Map.get(clamped_by_k, k),
            Map.get(old_by_k, k),
            Map.get(redacted_by_k, k),
            path ++ [{:key, k}],
            salt,
            existing_local,
            acc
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
              nil -> {:new, used}
              bi -> {bi, MapSet.put(used, bi)}
            end
        end
      end)

    if Enum.any?(indices, &is_integer/1), do: indices, else: nil
  end

  defp match_local_by_tags(_b_tags, _clamped, _l_tags, _redacted), do: nil

  defp find_unused_exact(base_list, item, used) do
    base_list
    |> Enum.with_index()
    |> Enum.find_value(fn {b, bi} -> if b == item and not MapSet.member?(used, bi), do: bi end)
  end

  defp tag_counts(tags) do
    Enum.reduce(tags, %{}, fn
      nil, acc -> acc
      tag, acc -> Map.update(acc, tag, 1, &(&1 + 1))
    end)
  end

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

  defp unique_keyed_map_list?([]), do: false

  defp unique_keyed_map_list?(list) when is_list(list) do
    Enum.all?(list, &match?(%{"_key" => k} when is_binary(k), &1)) and
      length(list) == list |> Enum.map(& &1["_key"]) |> MapSet.new() |> MapSet.size()
  end

  defp trackable_map_list?([]), do: false

  defp trackable_map_list?(list) when is_list(list),
    do: Enum.all?(list, &is_map/1) and not unique_keyed_map_list?(list)
end
