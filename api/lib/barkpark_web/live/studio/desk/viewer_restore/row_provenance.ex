defmodule BarkparkWeb.Studio.Desk.ViewerRestore.RowProvenance do
  @moduledoc """
  Base-index provenance tracking and rebasing for unkeyed and duplicate-keyed
  array rows across LiveView `array_op` mutations and remote frames.

  Extracted from `ViewerRestore.RowTags` to keep each `viewer_restore/` module
  focused and well under the 500-line file-size cap.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowTags
  alias BarkparkWeb.Studio.StudioLive.Handlers.Lifecycle

  @doc """
  Updates unkeyed or duplicate-keyed array row provenance on `socket` for a
  LiveView `array_op` mutation, anchored against the live stored baseline
  (`Lifecycle.base_doc/1`) whenever `old_base_list`, `before_list`, or
  `after_list` is trackable or pending provenance already exists at the path.
  """
  def track_array_op(socket, key_path, action, idx, params, current_list, after_list \\ nil)

  def track_array_op(socket, key_path, action, idx, params, current_list, after_list)
      when is_list(key_path) and is_list(current_list) do
    base_doc = Lifecycle.base_doc(socket)
    stamp = RowTags.doc_stamp(base_doc)
    existing = current_tags_for_stamp(socket.assigns[:desk_row_tags], stamp)

    base_form =
      if is_map(base_doc),
        do: Content.doc_to_form(base_doc, socket.assigns[:editor_schema]),
        else: nil

    canon_path =
      canonical_path(
        key_path,
        socket.assigns[:editor_form],
        base_form,
        existing.local_base_indices
      )

    old_base_list = value_at_canon_path(base_form, canon_path)

    should_track? =
      RowTags.trackable_map_list?(old_base_list) or
        RowTags.trackable_map_list?(current_list) or
        RowTags.trackable_map_list?(after_list) or
        Map.has_key?(existing.local_base_indices, canon_path)

    if should_track? do
      prov =
        initial_provenance(existing.local_base_indices, canon_path, current_list, old_base_list)

      next_prov = apply_prov_op(prov, action, idx, params)
      next_local = Map.put(existing.local_base_indices, canon_path, next_prov)
      assign(socket, :desk_row_tags, %{existing | local_base_indices: next_local})
    else
      socket
    end
  end

  def track_array_op(socket, _key_path, _action, _idx, _params, _current_list, _after_list),
    do: socket

  @doc """
  Rebases or invalidates `desk_row_tags` when another editor's frame advances
  `editor_store_doc` over `old_base`. Retains per-path provenance/tags only for
  still-unsaved top-level fields whose stored baseline list did not change in
  `new_base`, updating `doc_stamp` to `new_base`.
  """
  def rebase(nil, _old_base, _new_base, _schema, _unsaved_keys), do: nil

  def rebase(%{} = tags, old_base, new_base, schema, unsaved_keys) do
    new_stamp = RowTags.doc_stamp(new_base)

    if tags[:doc_stamp] == new_stamp do
      tags
    else
      old_form = if is_map(old_base), do: Content.doc_to_form(old_base, schema), else: %{}
      new_form = if is_map(new_base), do: Content.doc_to_form(new_base, schema), else: %{}
      filter_unsaved? = match?(%MapSet{}, unsaved_keys) and MapSet.size(unsaved_keys) > 0

      keep_path? = fn path ->
        top_ok? =
          case path do
            [top | _] when is_binary(top) ->
              not filter_unsaved? or MapSet.member?(unsaved_keys, top)

            _ ->
              false
          end

        top_ok? and
          value_at_canon_path(old_form, path) == value_at_canon_path(new_form, path)
      end

      next_local =
        (tags[:local_base_indices] || %{})
        |> Map.filter(fn {path, _prov} -> keep_path?.(path) end)

      next_base_tags =
        (tags[:base_tags] || %{})
        |> Map.filter(fn {path, _btags} -> keep_path?.(path) end)

      if map_size(next_local) == 0 and map_size(next_base_tags) == 0 do
        nil
      else
        %{tags | doc_stamp: new_stamp, base_tags: next_base_tags, local_base_indices: next_local}
      end
    end
  end

  @doc """
  Resolves a canonical `RowTags` path (string keys, `{:key, id}`, `{:idx, bi}`)
  within a form map.
  """
  def value_at_canon_path(nil, _path), do: nil
  def value_at_canon_path(value, []), do: value

  def value_at_canon_path(%{} = map, [seg | rest]) when is_binary(seg) do
    value_at_canon_path(Map.get(map, seg), rest)
  end

  def value_at_canon_path(list, [{:key, k} | rest]) when is_list(list) and is_binary(k) do
    item = Enum.find(list, &match?(%{"_key" => ^k}, &1))
    value_at_canon_path(item, rest)
  end

  def value_at_canon_path(list, [{:idx, bi} | rest])
      when is_list(list) and is_integer(bi) and bi >= 0 do
    value_at_canon_path(Enum.at(list, bi), rest)
  end

  def value_at_canon_path(list, [seg | rest])
      when is_list(list) and is_integer(seg) and seg >= 0 do
    value_at_canon_path(Enum.at(list, seg), rest)
  end

  def value_at_canon_path(_value, _path), do: nil

  @doc """
  Inverts a `local_base_indices` list into a `%{base_index => local_index}` map.
  """
  def invert_provenance(prov, _raw_len, _old_v) when is_list(prov) do
    prov
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn
      {bi, li}, acc when is_integer(bi) -> Map.put_new(acc, bi, li)
      _, acc -> acc
    end)
  end

  def invert_provenance(nil, raw_len, old_v) when is_list(old_v) and length(old_v) == raw_len do
    for i <- 0..(raw_len - 1)//1, into: %{}, do: {i, i}
  end

  def invert_provenance(_prov, _raw_len, _old_v), do: %{}

  @doc """
  Derives `local_base_indices` for `path`, preferring recorded `array_op`
  provenance when its length matches `old_list`, and otherwise matching rows
  via unique HMAC tags followed by unused exact clamped matches.
  """
  def derive_local_indices(path, b_tags, clamped_base, old_list, redacted_old, salt, existing)
      when is_list(old_list) do
    case Map.get(existing, path) do
      prov when is_list(prov) and length(prov) == length(old_list) ->
        prov

      _ ->
        if is_list(b_tags) and is_list(redacted_old) and length(redacted_old) == length(old_list) do
          l_tags = RowTags.tag_list(old_list, redacted_old, salt)
          match_local_by_tags(b_tags, clamped_base, l_tags, redacted_old)
        end
    end
  end

  def derive_local_indices(_path, _b_tags, _clamped, _old, _redacted, _salt, _existing), do: nil

  defp current_tags_for_stamp(%{salt: _, doc_stamp: stamp} = map, stamp), do: map

  defp current_tags_for_stamp(%{salt: _} = map, stamp) when not is_map_key(map, :doc_stamp),
    do: Map.put(map, :doc_stamp, stamp)

  defp current_tags_for_stamp(_existing, stamp) do
    %{
      salt: :crypto.strong_rand_bytes(32),
      doc_stamp: stamp,
      base_tags: %{},
      local_base_indices: %{}
    }
  end

  defp initial_provenance(local_indices, canon_path, current_list, old_base_list) do
    len = length(current_list)

    case Map.get(local_indices, canon_path) do
      list when is_list(list) and length(list) == len ->
        list

      _ ->
        if is_list(old_base_list) and length(old_base_list) != len do
          derive_initial_prov(current_list, old_base_list)
        else
          if len > 0, do: Enum.to_list(0..(len - 1)), else: []
        end
    end
  end

  defp derive_initial_prov(current_list, old_base_list) do
    {indices, _used} =
      Enum.map_reduce(current_list, MapSet.new(), fn item, used ->
        case find_unused_exact(old_base_list, item, used) do
          nil -> {nil, used}
          bi -> {bi, MapSet.put(used, bi)}
        end
      end)

    indices
  end

  defp canonical_path(key_path, form, base_form, local_indices) do
    {rev_path, _cur, _base_cur} =
      Enum.reduce(key_path, {[], form, base_form}, fn seg, {acc, cur, base_cur} ->
        cond do
          is_binary(seg) ->
            next_cur = if is_map(cur), do: Map.get(cur, seg)
            next_base = if is_map(base_cur), do: Map.get(base_cur, seg)
            {[seg | acc], next_cur, next_base}

          is_integer(seg) and is_list(cur) ->
            item = Enum.at(cur, seg)
            prefix = Enum.reverse(acc)

            base_unique_keyed? =
              if is_list(base_cur),
                do: RowTags.unique_keyed_map_list?(base_cur),
                else: RowTags.unique_keyed_map_list?(cur)

            {step, next_base} =
              if base_unique_keyed? and match?(%{"_key" => k} when is_binary(k), item) do
                k = item["_key"]

                found =
                  if is_list(base_cur), do: Enum.find(base_cur, &match?(%{"_key" => ^k}, &1))

                {{:key, k}, found}
              else
                prov = Map.get(local_indices, prefix)
                bi = if is_list(prov), do: Enum.at(prov, seg, seg), else: seg
                found = if is_list(base_cur) and is_integer(bi), do: Enum.at(base_cur, bi)
                {{:idx, bi}, found}
              end

            {[step | acc], item, next_base}

          true ->
            {[seg | acc], nil, nil}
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
end
