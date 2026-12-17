defmodule BarkparkWeb.Studio.PaneBuilder.DocChild do
  @moduledoc """
  The pane a declared type list's `child` opens (task-1d6a6fb3ddcfdebc), as
  Sanity's `S.documentTypeList('series').child(id => S.documentList()
  .filter(...))` built from the opened document's own values.

  Like a tree level, the opened document sits on top (openable), then a
  divider naming the child list and its count, then the `child.type`
  documents its `filter` matches once every `{"$doc": path}` is read from the
  opened document (`Barkpark.Structure.DocValues`). The next segment opens
  the document itself when it names it, otherwise the child it names.
  """

  alias Barkpark.Content
  alias Barkpark.Structure.DocValues
  alias BarkparkWeb.Studio.PaneBuilder
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  @spec walk([String.t()], [map()], String.t(), map() | nil, map(), String.t(), keyword()) ::
          {[map()], map() | nil}
  def walk([id | rest], panes, type_name, schema, node, dataset, opts) do
    pub_id = Content.published_id(id)
    scope = PaneBuilder.scope(opts)

    case Content.fetch_doc_with_draft(type_name, pub_id, dataset, scope) do
      {nil, _is_draft, _has_pub} ->
        {panes, nil}

      {doc, _is_draft, _has_pub} ->
        child = node.doc_child
        child_type = child["type"]

        child_schema =
          case ViewerClamp.list_schema(child_type, dataset, scope, opts[:desk_viewer]) do
            {:ok, s} -> s
            _ -> nil
          end

        # The filter reads the document as the viewer may: a value the viewer
        # may not read matches nothing, so neither rows nor count disclose it.
        {children, filter_error} =
          case viewer_doc(doc, type_name, dataset, scope, opts[:desk_viewer]) do
            nil -> {[], nil}
            seen -> children(child, seen, child_schema, dataset, opts)
          end

        top = PaneBuilder.doc_items([doc], schema, dataset, opts)
        # Counted after the viewer's clamp, so the count names only visible rows.
        rows = PaneBuilder.doc_items(children, child_schema, dataset, opts)

        divider = %{
          type: :divider,
          id: "#{pub_id}-children",
          label:
            "#{child["title"] || (child_schema && child_schema.title) || child_type} (#{length(rows)})"
        }

        title = if opts[:desk_viewer], do: List.first(top)[:header_title], else: doc.title

        pane = %{
          title: title || (schema && schema.title) || type_name,
          icon: node.icon || (schema && schema.icon),
          type_name: child_type,
          role: :list,
          priority: :active,
          desk_groups: [],
          active_desk: nil,
          filter_error: filter_error,
          items: top ++ [divider | rows],
          selected: rest |> Enum.at(0) |> then(&(&1 && Content.published_id(&1)))
        }

        {panes ++ [pane],
         editor(rest, pub_id, type_name, schema, child_schema, node, dataset, opts)}
    end
  end

  # The opened document projected for the Desk viewer (`ViewerClamp`), or nil
  # when the viewer's schema for it cannot be read (fails closed).
  defp viewer_doc(doc, _type_name, _dataset, _scope, nil), do: doc

  defp viewer_doc(doc, type_name, dataset, scope, viewer) do
    case ViewerClamp.list_schema(type_name, dataset, scope, viewer) do
      {:ok, schema} -> ViewerClamp.for_viewer(doc, schema, viewer)
      _ -> nil
    end
  end

  defp children(child, doc, child_schema, dataset, opts) do
    case DocValues.resolve_filter(child["filter"] || %{}, doc) do
      :empty ->
        {[], nil}

      {:error, reason} ->
        {[], "This list's child filter could not be applied (#{reason})."}

      {:ok, filter} ->
        list_opts = [filter_map: filter] ++ PaneBuilder.list_scope(opts)

        list_opts =
          case PaneBuilder.desk_order(nil, child_schema, child["orderings"]) do
            [] -> list_opts
            order -> Keyword.put(list_opts, :order, order)
          end

        PaneBuilder.list_documents_preflighted(child["type"], dataset, list_opts)
    end
  end

  defp editor([], _pub_id, _type, _schema, _child_schema, _node, _dataset, _opts), do: nil

  defp editor([next | _] = rest, pub_id, type, schema, child_schema, node, dataset, opts) do
    if Content.published_id(next) == pub_id do
      type
      |> PaneBuilder.build_editor(schema, rest, dataset, opts, nil)
      |> PaneBuilder.with_node_views(node)
    else
      PaneBuilder.build_editor(node.doc_child["type"], child_schema, rest, dataset, opts, nil)
    end
  end
end
