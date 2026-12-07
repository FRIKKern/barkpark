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
  `editor_store_doc` over `old_base`. Retains per-path provenance/tags for
  still-unsaved top-level fields whose stored baseline list did not change in
  `new_base`, remapping parent steps (`{:key, k}` <-> `{:idx, bi}`) when remote
  insertions duplicate or shift a parent row, and updating `doc_stamp` to
  `new_base`. Optional `raw_new_base` is used transiently for HMAC tag matching
  and never persisted on the socket.
  """
  def rebase(tags, old_base, new_base, schema, unsaved_keys, raw_new_base \\ nil)
  def rebase(nil, _old_base, _new_base, _schema, _unsaved_keys, _raw_new_base), do: nil

  def rebase(%{} = tags, old_base, new_base, schema, unsaved_keys, raw_new_base) do
    new_stamp = RowTags.doc_stamp(new_base)

    if tags[:doc_stamp] == new_stamp do
      tags
    else
      old_form = if is_map(old_base), do: Content.doc_to_form(old_base, schema), else: %{}
      new_form = if is_map(new_base), do: Content.doc_to_form(new_base, schema), else: %{}

      raw_new_form =
        if is_map(raw_new_base), do: Content.doc_to_form(raw_new_base, schema), else: nil

      filter_unsaved? = match?(%MapSet{}, unsaved_keys) and MapSet.size(unsaved_keys) > 0
      ctx = %{old_form: old_form, new_form: new_form, raw_new_form: raw_new_form, tags: tags}

      next_local =
        rebase_entries(
          tags[:local_base_indices] || %{},
          ctx,
          unsaved_keys,
          filter_unsaved?,
          :local
        )

      next_base_tags =
        rebase_entries(tags[:base_tags] || %{}, ctx, unsaved_keys, filter_unsaved?, :base_tags)

      if map_size(next_local) == 0 and map_size(next_base_tags) == 0 do
        nil
      else
        %{tags | doc_stamp: new_stamp, base_tags: next_base_tags, local_base_indices: next_local}
      end
    end
  end

  defp rebase_entries(entries, ctx, unsaved_keys, filter_unsaved?, kind) do
    Enum.reduce(entries, %{}, fn {path, val}, acc ->
      top_ok? =
        match?([top | _] when is_binary(top), path) and
          (not filter_unsaved? or MapSet.member?(unsaved_keys, hd(path)))

      with true <- top_ok?,
           {:ok, new_path, old_v, new_v, raw_new_v} <-
             rebase_path(path, ctx.old_form, ctx.new_form, ctx.raw_new_form, ctx.tags, [], []) do
        cond do
          old_v == new_v ->
            Map.put(acc, new_path, val)

          kind == :base_tags and is_list(new_v) and is_list(raw_new_v) and
            length(new_v) == length(raw_new_v) and is_binary(ctx.tags[:salt]) ->
            retagged = RowTags.tag_list(raw_new_v, new_v, ctx.tags[:salt])

            if is_list(retagged) and Enum.any?(retagged, &(not is_nil(&1))),
              do: Map.put(acc, new_path, retagged),
              else: acc

          true ->
            acc
        end
      else
        _ -> acc
      end
    end)
  end

  defp rebase_path([], old_val, new_val, raw_new_val, _tags, _old_p, new_p),
    do: {:ok, Enum.reverse(new_p), old_val, new_val, raw_new_val}

  defp rebase_path([seg | rest], %{} = old_val, %{} = new_val, raw_new_val, tags, old_p, new_p)
       when is_binary(seg) do
    next_raw = if is_map(raw_new_val), do: Map.get(raw_new_val, seg)

    rebase_path(
      rest,
      Map.get(old_val, seg),
      Map.get(new_val, seg),
      next_raw,
      tags,
      [seg | old_p],
      [seg | new_p]
    )
  end

  defp rebase_path([{:key, k} = step | rest], old_l, new_l, raw_l, tags, old_p, new_p)
       when is_binary(k) and is_list(old_l) and is_list(new_l) do
    case for({item, bi} <- Enum.with_index(old_l), match?(%{"_key" => ^k}, item), do: {item, bi}) do
      [{old_item, old_bi}] ->
        rebase_list_step(old_l, new_l, raw_l, old_bi, old_item, k, step, rest, tags, old_p, new_p)

      _ ->
        :drop
    end
  end

  defp rebase_path([{:idx, old_bi} = step | rest], old_l, new_l, raw_l, tags, old_p, new_p)
       when is_integer(old_bi) and old_bi >= 0 and is_list(old_l) and is_list(new_l) do
    if old_bi < length(old_l) do
      old_item = Enum.at(old_l, old_bi)
      k = if match?(%{"_key" => id} when is_binary(id), old_item), do: old_item["_key"]
      rebase_list_step(old_l, new_l, raw_l, old_bi, old_item, k, step, rest, tags, old_p, new_p)
    else
      :drop
    end
  end

  defp rebase_path(_path, _old_val, _new_val, _raw_new_val, _tags, _old_p, _new_p), do: :drop

  defp rebase_list_step(
         old_l,
         new_l,
         raw_l,
         old_bi,
         old_item,
         k,
         old_step,
         rest,
         tags,
         old_p,
         new_p
       ) do
    case match_rebased_item(
           old_l,
           new_l,
           raw_l,
           old_bi,
           old_item,
           k,
           rest,
           Enum.reverse(old_p),
           tags
         ) do
      {:ok, new_item, new_bi} ->
        next_step =
          if RowTags.unique_keyed_map_list?(new_l) and
               match?(%{"_key" => id} when is_binary(id), new_item),
             do: {:key, new_item["_key"]},
             else: {:idx, new_bi}

        next_raw = if is_list(raw_l), do: Enum.at(raw_l, new_bi)

        rebase_path(rest, old_item, new_item, next_raw, tags, [old_step | old_p], [
          next_step | new_p
        ])

      :error ->
        :drop
    end
  end

  defp match_rebased_item(old_l, new_l, raw_l, old_bi, old_item, key, rest, old_prefix, tags) do
    cond do
      old_l == new_l ->
        {:ok, Enum.at(new_l, old_bi), old_bi}

      is_binary(key) and RowTags.unique_keyed_map_list?(new_l) ->
        case Enum.find_index(new_l, &match?(%{"_key" => ^key}, &1)) do
          nil -> :error
          bi -> {:ok, Enum.at(new_l, bi), bi}
        end

      true ->
        with :error <- match_rebased_by_hmac(old_l, new_l, raw_l, old_bi, old_prefix, tags) do
          match_rebased_by_content(new_l, old_item, key, rest)
        end
    end
  end

  defp match_rebased_by_hmac(old_list, new_list, raw_new_list, old_bi, old_prefix, tags) do
    salt = tags[:salt]
    b_tags = get_in(tags, [:base_tags, old_prefix])

    with true <- is_binary(salt) and is_list(b_tags) and length(b_tags) == length(old_list),
         true <- is_list(raw_new_list) and length(raw_new_list) == length(new_list),
         old_tag when is_binary(old_tag) <- Enum.at(b_tags, old_bi),
         new_tags when is_list(new_tags) <- RowTags.tag_list(raw_new_list, new_list, salt),
         1 <- Map.get(RowTags.tag_counts(b_tags), old_tag),
         1 <- Map.get(RowTags.tag_counts(new_tags), old_tag),
         new_bi when is_integer(new_bi) <- Enum.find_index(new_tags, &(&1 == old_tag)) do
      {:ok, Enum.at(new_list, new_bi), new_bi}
    else
      _ -> :error
    end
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
        target_old = value_at_canon_path(old_item, rest)

        if is_nil(target_old) do
          :error
        else
          case Enum.filter(pool, fn {item, _} -> value_at_canon_path(item, rest) == target_old end) do
            [{new_item, new_bi}] -> {:ok, new_item, new_bi}
            _ -> :error
          end
        end

      _ ->
        :error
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
        case RowTags.find_unused_exact(old_base_list, item, used) do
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
end
