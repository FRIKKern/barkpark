defmodule BarkparkWeb.Studio.Desk.ViewerRestore do
  @moduledoc """
  Restores the active desk editor document and form when a restricted viewer
  regains write access (`desk_viewer` transitions from `%CallerContext{}` back
  to `nil`).

  Reloads both the active draft and published versions under the newly verified
  permissions, merges readable pending edits from `editor_form` onto the freshly
  reloaded unredacted form (including three-way list merges for both keyed and
  positional arrays so newly stored rows, local row placement, and restricted
  subfields are all preserved), and recomputes `desk_changes` even while Review
  changes is closed.
  """

  import Phoenix.Component, only: [assign: 2]

  require Logger

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Content.Envelope
  alias Barkpark.Content.TitleDerivation
  alias BarkparkWeb.ScopeHelpers
  alias BarkparkWeb.Studio.Desk.ReviewChanges
  alias BarkparkWeb.Studio.StudioLive.Handlers.TextConfirmed
  alias BarkparkWeb.Studio.StudioLive.Shared
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  @doc """
  Reloads active draft and published versions for `socket` on viewer promotion.
  Returns `{:ok, socket}` on success (with zero DB queries when no document is
  open) or `:error` if the store raises a connection/query error.
  """
  def restore(%{assigns: %{editor_doc: %{} = old_doc} = assigns} = socket, previous_viewer) do
    case active_doc_target(assigns, old_doc) do
      {dataset, type, doc_id} ->
        pub_id = Content.published_id(doc_id)

        try do
          scope_opts = reload_scope_opts(socket)
          draft_r = Content.get_document(Content.draft_id(pub_id), type, dataset, scope_opts)
          pub_r = Content.get_document(pub_id, type, dataset, scope_opts)

          {fresh_doc, is_draft, pub_doc} =
            case {draft_r, pub_r} do
              {{:ok, draft}, {:ok, pub}} -> {draft, true, pub}
              {{:ok, draft}, _} -> {draft, true, nil}
              {_, {:ok, pub}} -> {pub, false, pub}
              _ -> {nil, false, nil}
            end

          case fresh_doc do
            nil ->
              {:ok, socket |> assign(desk_viewer: nil) |> ReviewChanges.recompute_changes(nil)}

            %{} ->
              has_published = not is_nil(pub_doc)
              published_doc = if is_draft and has_published, do: pub_doc, else: nil

              desk_published =
                if is_draft and has_published,
                  do: %{key: {dataset, type, pub_id}, doc: pub_doc},
                  else: nil

              schema = assigns[:editor_schema]
              old_form = assigns[:editor_form] || %{}
              form = restore_form(old_form, old_doc, fresh_doc, schema, previous_viewer)
              form_changed? = form != old_form

              restored =
                socket
                |> assign(
                  desk_viewer: nil,
                  editor_doc: fresh_doc,
                  editor_is_draft: is_draft,
                  editor_has_published: has_published,
                  editor_form: form,
                  editor_form_gen: Shared.next_form_gen(socket, form_changed?),
                  editor_store_doc: nil,
                  editor_store_over: nil,
                  published_doc: published_doc,
                  desk_published: desk_published,
                  content_preview_rendered: nil
                )
                |> ReviewChanges.recompute_changes(nil)
                |> maybe_refresh_review_panel()
                |> TextConfirmed.redrawn(socket)

              {:ok, restored}
          end
        rescue
          error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
            Logger.warning(
              "desk viewer upgrade: active document reload failed: #{Exception.message(error)}"
            )

            :error
        end

      nil ->
        {:ok, socket |> assign(desk_viewer: nil) |> ReviewChanges.recompute_changes(nil)}
    end
  end

  def restore(socket, _previous_viewer) do
    {:ok, socket |> assign(desk_viewer: nil) |> ReviewChanges.recompute_changes(nil)}
  end

  defp active_doc_target(%{editing: {dataset, type, id}}, _doc)
       when is_binary(dataset) and is_binary(type) and is_binary(id),
       do: {dataset, type, id}

  defp active_doc_target(%{dataset: dataset, editor_type: type}, %{doc_id: id})
       when is_binary(dataset) and is_binary(type) and is_binary(id),
       do: {dataset, type, id}

  defp active_doc_target(_assigns, _doc), do: nil

  defp reload_scope_opts(%{assigns: %{current_workspace: %{}}} = socket),
    do: ScopeHelpers.scope_opts(socket)

  defp reload_scope_opts(%{assigns: assigns}), do: assigns[:scope] || []

  defp maybe_refresh_review_panel(%{assigns: %{desk_review: %{}}} = socket) do
    ReviewChanges.follow(socket)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      Logger.warning("desk: review changes was not read again: #{Exception.message(error)}")
      socket
  end

  defp maybe_refresh_review_panel(socket), do: socket

  defp restore_form(old_form, old_doc, fresh_doc, schema, previous_viewer) do
    fresh_base = Content.doc_to_form(fresh_doc, schema)
    clamped_fresh_base = clamped_form(fresh_doc, schema, previous_viewer)
    old_base = Content.doc_to_form(old_doc, schema)
    old_form = if is_map(old_form), do: old_form, else: %{}
    owner_id = Map.get(fresh_doc, :owner_id) || Map.get(old_doc, :owner_id)

    redacted_old =
      case previous_viewer do
        %CallerContext{} ->
          old_form
          |> Map.drop(["title", "status"])
          |> Envelope.redact(schema, previous_viewer, owner_id)

        _ ->
          Map.drop(old_form, ["title", "status"])
      end

    merged = merge_pending_map(fresh_base, clamped_fresh_base, redacted_old, old_base)

    preserve_restored_title(
      merged,
      old_form,
      old_base,
      fresh_doc,
      schema,
      previous_viewer,
      owner_id
    )
  end

  defp clamped_form(fresh_doc, schema, %CallerContext{} = viewer),
    do: fresh_doc |> ViewerClamp.for_viewer(schema, viewer) |> Content.doc_to_form(schema)

  defp clamped_form(fresh_doc, schema, _viewer), do: Content.doc_to_form(fresh_doc, schema)

  defp merge_pending_map(fresh_map, clamped_fresh_map, old_map, old_base_map)
       when is_map(fresh_map) and is_map(old_map) do
    old_base_map = if is_map(old_base_map), do: old_base_map, else: %{}
    clamped_fresh_map = if is_map(clamped_fresh_map), do: clamped_fresh_map, else: fresh_map

    Enum.reduce(old_map, fresh_map, fn {key, old_val}, acc ->
      old_base_val = Map.get(old_base_map, key)
      fresh_val = Map.get(acc, key)
      clamped_val = Map.get(clamped_fresh_map, key, fresh_val)

      cond do
        old_val == old_base_val ->
          acc

        is_map(fresh_val) and is_map(old_val) ->
          Map.put(acc, key, merge_pending_map(fresh_val, clamped_val, old_val, old_base_val))

        is_list(fresh_val) and is_list(old_val) ->
          Map.put(acc, key, merge_pending_list(fresh_val, clamped_val, old_val, old_base_val))

        true ->
          Map.put(acc, key, old_val)
      end
    end)
  end

  defp merge_pending_map(fresh, _clamped, _old, _old_base), do: fresh

  defp merge_pending_list(fresh_list, clamped_fresh_list, old_list, old_base_list) do
    old_base_list = if is_list(old_base_list), do: old_base_list, else: []

    if keyed_list?(fresh_list, old_list, old_base_list) do
      merge_keyed_list(fresh_list, clamped_fresh_list, old_list, old_base_list)
    else
      merge_positional_list(fresh_list, clamped_fresh_list, old_list, old_base_list)
    end
  end

  defp keyed_list?(fresh_list, old_list, old_base_list) do
    lists = [fresh_list, old_list, old_base_list]
    keyed? = fn item -> match?(%{"_key" => k} when is_binary(k), item) end
    Enum.any?(lists, &Enum.any?(&1, keyed?)) and Enum.all?(lists, &Enum.all?(&1, keyed?))
  end

  defp merge_keyed_list(fresh_list, clamped_fresh_list, old_list, old_base_list) do
    fresh_by_key = keyed_items(fresh_list)

    clamped_by_key =
      if is_list(clamped_fresh_list), do: keyed_items(clamped_fresh_list), else: fresh_by_key

    old_by_key = keyed_items(old_list)
    base_by_key = keyed_items(old_base_list)

    if locally_reordered?(old_list, old_base_list) do
      merged_old =
        Enum.flat_map(old_list, fn %{"_key" => k} = old_item ->
          case Map.fetch(fresh_by_key, k) do
            {:ok, fresh_item} ->
              clamped_item = Map.get(clamped_by_key, k, fresh_item)

              [
                merge_pending_map(
                  fresh_item,
                  clamped_item,
                  old_item,
                  Map.get(base_by_key, k, %{})
                )
              ]

            :error ->
              if Map.has_key?(base_by_key, k) and old_item == base_by_key[k],
                do: [],
                else: [old_item]
          end
        end)

      new_remote =
        Enum.filter(fresh_list, fn %{"_key" => k} ->
          not Map.has_key?(base_by_key, k) and not Map.has_key?(old_by_key, k)
        end)

      merged_old ++ new_remote
    else
      {before_anchor, trailing} = anchor_local_only(old_list, fresh_by_key, base_by_key)

      merged_fresh =
        Enum.flat_map(fresh_list, fn %{"_key" => k} = fresh_item ->
          prefix = Map.get(before_anchor, k, [])

          cond do
            Map.has_key?(old_by_key, k) ->
              clamped_item = Map.get(clamped_by_key, k, fresh_item)

              merged =
                merge_pending_map(
                  fresh_item,
                  clamped_item,
                  old_by_key[k],
                  Map.get(base_by_key, k, %{})
                )

              prefix ++ [merged]

            Map.has_key?(base_by_key, k) ->
              prefix

            true ->
              prefix ++ [fresh_item]
          end
        end)

      merged_fresh ++ trailing
    end
  end

  defp anchor_local_only(old_list, fresh_by_key, base_by_key) do
    {anchors, tail, _next} =
      old_list
      |> Enum.reverse()
      |> Enum.reduce({%{}, [], :end}, fn %{"_key" => k} = old_item,
                                         {anchors, tail, next_anchor} ->
        cond do
          Map.has_key?(fresh_by_key, k) ->
            {anchors, tail, k}

          not Map.has_key?(base_by_key, k) or old_item != base_by_key[k] ->
            case next_anchor do
              :end -> {anchors, [old_item | tail], :end}
              anchor -> {Map.update(anchors, anchor, [old_item], &[old_item | &1]), tail, anchor}
            end

          true ->
            {anchors, tail, next_anchor}
        end
      end)

    {anchors, tail}
  end

  defp locally_reordered?(old_list, old_base_list) do
    old_keys = for %{"_key" => k} <- old_list, do: k
    base_keys = for %{"_key" => k} <- old_base_list, do: k
    shared = MapSet.intersection(MapSet.new(old_keys), MapSet.new(base_keys))

    Enum.filter(old_keys, &MapSet.member?(shared, &1)) !=
      Enum.filter(base_keys, &MapSet.member?(shared, &1))
  end

  defp merge_positional_list(fresh_list, clamped_fresh_list, old_list, old_base_list) do
    base_len = length(old_base_list)
    fresh_len = length(fresh_list)

    clamped =
      if is_list(clamped_fresh_list) and length(clamped_fresh_list) == fresh_len,
        do: clamped_fresh_list,
        else: fresh_list

    anchors = positional_lcs(old_base_list, clamped)

    merged_segments =
      merge_positional_segments(
        anchors ++ [{base_len, fresh_len}],
        0,
        0,
        fresh_list,
        clamped,
        old_list,
        old_base_list,
        []
      )

    local_added = Enum.drop(old_list, base_len)
    remote_tail = Enum.drop(fresh_list, base_len)
    merged_segments ++ Enum.reject(local_added, &(&1 in remote_tail))
  end

  defp positional_lcs([], _clamped), do: []
  defp positional_lcs(_base, []), do: []

  defp positional_lcs(base_list, clamped_list) do
    m = length(base_list)
    n = length(clamped_list)

    if m * n > 40_000 do
      greedy_positional_matches(base_list, clamped_list)
    else
      base_arr = List.to_tuple(base_list)
      clamped_arr = List.to_tuple(clamped_list)

      dp =
        for bi <- (m - 1)..0//-1, fi <- (n - 1)..0//-1, reduce: %{} do
          acc ->
            val =
              if elem(base_arr, bi) == elem(clamped_arr, fi) do
                1 + Map.get(acc, {bi + 1, fi + 1}, 0)
              else
                max(Map.get(acc, {bi + 1, fi}, 0), Map.get(acc, {bi, fi + 1}, 0))
              end

            Map.put(acc, {bi, fi}, val)
        end

      backtrack_lcs(dp, base_arr, clamped_arr, 0, 0, m, n, [])
    end
  end

  defp backtrack_lcs(_dp, _base, _clamped, bi, fi, m, n, acc) when bi >= m or fi >= n,
    do: Enum.reverse(acc)

  defp backtrack_lcs(dp, base_arr, clamped_arr, bi, fi, m, n, acc) do
    cond do
      elem(base_arr, bi) == elem(clamped_arr, fi) ->
        backtrack_lcs(dp, base_arr, clamped_arr, bi + 1, fi + 1, m, n, [{bi, fi} | acc])

      Map.get(dp, {bi + 1, fi}, 0) >= Map.get(dp, {bi, fi + 1}, 0) ->
        backtrack_lcs(dp, base_arr, clamped_arr, bi + 1, fi, m, n, acc)

      true ->
        backtrack_lcs(dp, base_arr, clamped_arr, bi, fi + 1, m, n, acc)
    end
  end

  defp greedy_positional_matches(base_list, clamped_list) do
    clamped_indexed = Enum.with_index(clamped_list)

    {pairs, _next_f} =
      base_list
      |> Enum.with_index()
      |> Enum.reduce({[], 0}, fn {b_item, bi}, {acc, next_f} ->
        case Enum.find(clamped_indexed, fn {c_item, fi} -> fi >= next_f and c_item == b_item end) do
          {_, fi} -> {[{bi, fi} | acc], fi + 1}
          nil -> {acc, next_f}
        end
      end)

    Enum.reverse(pairs)
  end

  defp merge_positional_segments(
         [],
         _b_from,
         _f_from,
         _fresh_list,
         _clamped,
         _old_list,
         _old_base_list,
         acc
       ),
       do: Enum.reverse(acc)

  defp merge_positional_segments(
         [{b_to, f_to} | rest],
         b_from,
         f_from,
         fresh_list,
         clamped,
         old_list,
         old_base_list,
         acc
       ) do
    b_gap = b_to - b_from
    f_gap = f_to - f_from
    paired = min(b_gap, f_gap)

    acc =
      if paired > 0 do
        Enum.reduce(0..(paired - 1), acc, fn offset, acc ->
          bi = b_from + offset
          fi = f_from + offset
          fresh_item = Enum.at(fresh_list, fi)
          clamped_item = Enum.at(clamped, fi)
          base_item = Enum.at(old_base_list, bi)

          case Enum.fetch(old_list, bi) do
            {:ok, old_item} ->
              [merge_pending_element(fresh_item, clamped_item, old_item, base_item) | acc]

            :error ->
              acc
          end
        end)
      else
        acc
      end

    acc =
      if b_gap > paired do
        Enum.reduce(paired..(b_gap - 1), acc, fn offset, acc ->
          bi = b_from + offset
          base_item = Enum.at(old_base_list, bi)

          case Enum.fetch(old_list, bi) do
            {:ok, old_item} when old_item != base_item -> [old_item | acc]
            _ -> acc
          end
        end)
      else
        acc
      end

    acc =
      if f_gap > paired do
        Enum.reduce(paired..(f_gap - 1), acc, fn offset, acc ->
          [Enum.at(fresh_list, f_from + offset) | acc]
        end)
      else
        acc
      end

    acc =
      if b_to < length(old_base_list) and f_to < length(fresh_list) do
        case Enum.fetch(old_list, b_to) do
          {:ok, old_item} ->
            merged =
              merge_pending_element(
                Enum.at(fresh_list, f_to),
                Enum.at(clamped, f_to),
                old_item,
                Enum.at(old_base_list, b_to)
              )

            [merged | acc]

          :error ->
            acc
        end
      else
        acc
      end

    merge_positional_segments(
      rest,
      b_to + 1,
      f_to + 1,
      fresh_list,
      clamped,
      old_list,
      old_base_list,
      acc
    )
  end

  defp merge_pending_element(fresh, clamped, old, base) do
    cond do
      old == base -> fresh
      is_map(fresh) and is_map(old) -> merge_pending_map(fresh, clamped, old, base)
      is_list(fresh) and is_list(old) -> merge_pending_list(fresh, clamped, old, base)
      true -> old
    end
  end

  defp keyed_items(list) do
    for %{"_key" => k} = item <- list, is_binary(k), into: %{}, do: {k, item}
  end

  defp preserve_restored_title(
         form,
         old_form,
         old_base,
         fresh_doc,
         schema,
         previous_viewer,
         owner_id
       ) do
    old_title = Map.get(old_form, "title")
    old_base_title = Map.get(old_base, "title") || ""

    derived_clamped? =
      case previous_viewer do
        %CallerContext{} ->
          clamped_fresh = ViewerClamp.for_viewer(fresh_doc, schema, previous_viewer)

          is_nil(TitleDerivation.title_field(schema)) and
            (clamped_fresh.title || "") != (Map.get(fresh_doc, :title) || "")

        _ ->
          false
      end

    title_readable? =
      case previous_viewer do
        %CallerContext{} ->
          Map.has_key?(
            Envelope.redact(%{"title" => old_title}, schema, previous_viewer, owner_id),
            "title"
          )

        _ ->
          true
      end

    if is_binary(old_title) and old_title != old_base_title and not derived_clamped? and
         title_readable? do
      Map.put(form, "title", old_title)
    else
      form
    end
  end
end
