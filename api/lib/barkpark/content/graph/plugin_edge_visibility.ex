defmodule Barkpark.Content.Graph.PluginEdgeVisibility do
  @moduledoc false

  alias Barkpark.Content.{DraftId, Edges}
  alias Barkpark.Tenancy

  # Lifecycle projects within a project. Backfill projects across the workspace.
  def scopes(source) do
    workspace = if source.workspace_id, do: [workspace_id: source.workspace_id], else: []

    project =
      if source.project_id, do: [project_id: source.project_id] ++ workspace, else: workspace

    Enum.uniq([{source.dataset, project}, {source.dataset, workspace}])
  end

  def resolve_targets(sources) do
    groups =
      Enum.reduce(sources, %{}, fn
        %{plugin_refs: {[], _visible}}, groups ->
          groups

        %{plugin_refs: {dropped, visible}, plugin_scopes: scopes}, groups ->
          refs = MapSet.new(dropped ++ visible, fn {_, _, ref} -> ref end)

          Enum.reduce(scopes, groups, fn scope, acc ->
            Map.update(acc, scope, refs, &MapSet.union(&1, refs))
          end)
      end)

    require_workspace? =
      Enum.any?(groups, fn {{_dataset, opts}, _refs} -> is_nil(opts[:workspace_id]) end) and
        Tenancy.multi_tenant?()

    Map.new(groups, fn {{dataset, opts} = scope, refs} ->
      opts = if require_workspace?, do: Keyword.put(opts, :require_workspace, true), else: opts
      {scope, Edges.resolve_doc_pks(MapSet.to_list(refs), dataset, opts)}
    end)
  end

  def index(%{plugin_refs: {[], _visible}}, _targets), do: nil

  def index(%{plugin_refs: {dropped, visible}, plugin_scopes: scopes}, targets) do
    pks = Enum.map(scopes, &Map.get(targets, &1, %{}))
    {MapSet.new(dropped), resolved_keys(dropped, pks), resolved_keys(visible, pks)}
  end

  def readable?(_edge, _target, nil), do: true

  def readable?(edge, target, {dropped, dropped_pks, visible_pks}) do
    key = {edge.plugin_source, edge.kind, edge.to_id}

    # A readable reference must resolve to the stored endpoint. A dropped
    # reference can also name a stale endpoint whose twin now wins resolution.
    MapSet.member?(visible_pks, key) or
      (not MapSet.member?(dropped_pks, key) and not names_target?(dropped, edge, target))
  end

  defp names_target?(dropped, edge, target) do
    aliases = [
      target.id,
      target.doc_id,
      DraftId.published_id(target.doc_id),
      DraftId.draft_id(target.doc_id)
    ]

    Enum.any?(aliases, &MapSet.member?(dropped, {edge.plugin_source, edge.kind, &1}))
  end

  defp resolved_keys(refs, pks) do
    for {plugin, kind, ref} <- refs, lookup <- pks, pk = lookup[ref], into: MapSet.new() do
      {plugin, kind, pk}
    end
  end
end
