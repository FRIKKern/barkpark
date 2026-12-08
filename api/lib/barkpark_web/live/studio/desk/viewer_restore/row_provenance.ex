defmodule BarkparkWeb.Studio.Desk.ViewerRestore.RowProvenance do
  @moduledoc """
  Base-index provenance tracking and rebasing for unkeyed and duplicate-keyed
  array rows across LiveView `array_op` mutations and remote frames.

  Extracted from `ViewerRestore.RowTags` to keep each `viewer_restore/` module
  focused and well under the 500-line file-size cap.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowDigest
  alias BarkparkWeb.Studio.Desk.ViewerRestore.RowMatcher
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
  def rebase(
        tags,
        old_base,
        new_base,
        schema,
        unsaved_keys,
        raw_new_base \\ nil,
        local_form \\ nil
      )

  def rebase(nil, _old_base, _new_base, _schema, _unsaved_keys, _raw_new_base, _local_form),
    do: nil

  def rebase(%{} = tags, old_base, new_base, schema, unsaved_keys, raw_new_base, local_form) do
    new_stamp = RowTags.doc_stamp(new_base)

    if tags[:doc_stamp] == new_stamp do
      tags
    else
      old_form = if is_map(old_base), do: Content.doc_to_form(old_base, schema), else: %{}
      new_form = if is_map(new_base), do: Content.doc_to_form(new_base, schema), else: %{}
      raw_form = if is_map(raw_new_base), do: Content.doc_to_form(raw_new_base, schema), else: nil
      local = if is_map(local_form), do: local_form, else: nil
      filter_unsaved? = match?(%MapSet{}, unsaved_keys) and MapSet.size(unsaved_keys) > 0
      roots = {old_form, new_form, raw_form, local}

      {next_local, next_remote, next_base_tags, next_shallow_tags, next_raw_tags} =
        rebase_all(tags, roots, unsaved_keys, filter_unsaved?)

      if map_size(next_local) == 0 and map_size(next_base_tags) == 0 and
           map_size(next_shallow_tags) == 0 and map_size(next_raw_tags) == 0 and
           map_size(next_remote) == 0 do
        nil
      else
        tags
        |> Map.put(:doc_stamp, new_stamp)
        |> Map.put(:base_tags, next_base_tags)
        |> Map.put(:shallow_tags, next_shallow_tags)
        |> Map.put(:raw_tags, next_raw_tags)
        |> Map.put(:local_base_indices, next_local)
        |> Map.put(:remote_base_indices, next_remote)
      end
    end
  end

  defp rebase_all(tags, roots, unsaved_keys, filter_unsaved?) do
    local_map = tags[:local_base_indices] || %{}
    remote_map = tags[:remote_base_indices] || %{}
    base_map = tags[:base_tags] || %{}
    shallow_map = tags[:shallow_tags] || %{}
    raw_map = tags[:raw_tags] || %{}

    paths =
      (Map.keys(local_map) ++
         Map.keys(remote_map) ++
         Map.keys(base_map) ++ Map.keys(shallow_map) ++ Map.keys(raw_map))
      |> Enum.flat_map(&[&1 | list_prefixes(&1)])
      |> Enum.uniq()
      |> Enum.sort_by(&length/1)

    Enum.reduce(paths, {%{}, %{}, %{}, %{}, %{}}, fn path,
                                                     {acc_l, acc_r, acc_b, acc_s, acc_raw} ->
      with true <- top_ok?(path, unsaved_keys, filter_unsaved?),
           {:ok, new_p, {old_v, new_v, raw_v, _local_v} = vals} <-
             rebase_path(path, roots, tags, [], []) do
        old_rem = Map.get(remote_map, path, MapSet.new())

        {acc_l, acc_r} =
          rebase_prov_entry(
            path,
            new_p,
            vals,
            Map.get(local_map, path),
            old_rem,
            tags,
            {acc_l, acc_r}
          )

        {acc_b, acc_s, acc_raw} =
          RowDigest.rebase_tag_entries(
            path,
            new_p,
            old_v,
            new_v,
            raw_v,
            tags[:salt],
            {base_map, shallow_map, raw_map},
            {acc_b, acc_s, acc_raw}
          )

        {acc_l, acc_r, acc_b, acc_s, acc_raw}
      else
        _ -> {acc_l, acc_r, acc_b, acc_s, acc_raw}
      end
    end)
  end

  defp rebase_prov_entry(
         path,
         new_p,
         {old_v, new_v, raw_v, _local_v} = vals,
         old_prov,
         old_rem,
         tags,
         {acc_l, acc_r}
       ) do
    cond do
      is_list(old_v) and is_list(new_v) ->
        if RowDigest.list_unchanged?(old_v, new_v, raw_v, path, tags) do
          {put_if_list(acc_l, new_p, old_prov), put_if_nonempty_set(acc_r, new_p, old_rem)}
        else
          case RowMatcher.rebase_list_provenance(vals, path, old_prov, old_rem, tags) do
            {:ok, new_prov, new_rem} ->
              {Map.put(acc_l, new_p, new_prov), put_if_nonempty_set(acc_r, new_p, new_rem)}

            :skip ->
              {acc_l, acc_r}
          end
        end

      old_v == new_v ->
        {put_if_list(acc_l, new_p, old_prov), put_if_nonempty_set(acc_r, new_p, old_rem)}

      true ->
        {acc_l, acc_r}
    end
  end

  defp top_ok?(path, unsaved_keys, filter_unsaved?) do
    match?([top | _] when is_binary(top), path) and
      (not filter_unsaved? or MapSet.member?(unsaved_keys, hd(path)))
  end

  defp list_prefixes(path) when is_list(path) do
    path
    |> Enum.with_index()
    |> Enum.reduce([], fn
      {{tag, _}, i}, acc when tag in [:key, :idx] and i > 0 -> [Enum.take(path, i) | acc]
      _, acc -> acc
    end)
  end

  defp list_prefixes(_), do: []

  defp put_if_list(map, key, list) when is_list(list), do: Map.put(map, key, list)
  defp put_if_list(map, _key, _other), do: map

  defp put_if_nonempty_set(map, key, %MapSet{} = set) do
    if MapSet.size(set) > 0, do: Map.put(map, key, set), else: map
  end

  defp rebase_path([], vals, _tags, _old_p, new_p), do: {:ok, Enum.reverse(new_p), vals}

  defp rebase_path([seg | rest], {%{} = old_v, %{} = new_v, raw_v, local_v}, tags, old_p, new_p)
       when is_binary(seg) do
    next_vals = {
      Map.get(old_v, seg),
      Map.get(new_v, seg),
      if(is_map(raw_v), do: Map.get(raw_v, seg)),
      if(is_map(local_v), do: Map.get(local_v, seg))
    }

    rebase_path(rest, next_vals, tags, [seg | old_p], [seg | new_p])
  end

  defp rebase_path([step | rest], {old_l, new_l, raw_l, local_l}, tags, old_p, new_p)
       when is_list(old_l) and is_list(new_l) do
    old_prefix = Enum.reverse(old_p)

    with {:ok, {old_bi, old_item, k}} <- resolve_old_step(step, old_l),
         {:ok, new_item, new_bi} <-
           RowMatcher.match_rebased_item(
             {old_l, new_l, raw_l, local_l},
             {old_bi, old_item, k},
             rest,
             old_prefix,
             tags
           ) do
      next_step =
        if RowTags.unique_keyed_map_list?(new_l) and
             match?(%{"_key" => id} when is_binary(id), new_item),
           do: {:key, new_item["_key"]},
           else: {:idx, new_bi}

      next_vals = {
        old_item,
        new_item,
        if(is_list(raw_l), do: Enum.at(raw_l, new_bi)),
        next_local_item(local_l, old_bi, k, old_prefix, tags)
      }

      rebase_path(rest, next_vals, tags, [step | old_p], [next_step | new_p])
    else
      _ -> :drop
    end
  end

  defp rebase_path(_path, _vals, _tags, _old_p, _new_p), do: :drop

  defp resolve_old_step({:key, k}, old_l) when is_binary(k) do
    case for({item, bi} <- Enum.with_index(old_l), match?(%{"_key" => ^k}, item), do: {item, bi}) do
      [{old_item, old_bi}] -> {:ok, {old_bi, old_item, k}}
      _ -> :error
    end
  end

  defp resolve_old_step({:idx, old_bi}, old_l)
       when is_integer(old_bi) and old_bi >= 0 and old_bi < length(old_l) do
    old_item = Enum.at(old_l, old_bi)
    k = if match?(%{"_key" => id} when is_binary(id), old_item), do: old_item["_key"]
    {:ok, {old_bi, old_item, k}}
  end

  defp resolve_old_step(_step, _old_l), do: :error

  defp next_local_item(local_l, old_bi, k, old_prefix, tags) when is_list(local_l) do
    case get_in(tags, [:local_base_indices, old_prefix]) do
      prov when is_list(prov) ->
        with li when is_integer(li) <- Enum.find_index(prov, &(&1 == old_bi)),
             do: Enum.at(local_l, li)

      _ ->
        if is_binary(k),
          do: Enum.find(local_l, &match?(%{"_key" => ^k}, &1)),
          else: Enum.at(local_l, old_bi)
    end
  end

  defp next_local_item(_local_l, _old_bi, _k, _old_prefix, _tags), do: nil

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
      shallow_tags: %{},
      raw_tags: %{},
      local_base_indices: %{},
      remote_base_indices: %{}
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
