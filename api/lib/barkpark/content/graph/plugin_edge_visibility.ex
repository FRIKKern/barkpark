defmodule Barkpark.Content.Graph.PluginEdgeVisibility do
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Repo, Tenancy}
  alias Barkpark.Content.Edges
  alias Barkpark.Tasks.Edge, as: TaskEdge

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
        %{plugin_refs: []}, groups ->
          groups

        %{plugin_refs: visible, plugin_scopes: scopes}, groups ->
          refs = MapSet.new(visible, fn {_, _, ref} -> ref end)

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

  def index(%{plugin_refs: visible, plugin_scopes: scopes}, targets) do
    pks = Enum.map(scopes, &Map.get(targets, &1, %{}))

    for {plugin, kind, ref} <- visible, lookup <- pks, pk = lookup[ref], into: MapSet.new() do
      {plugin, kind, pk}
    end
  end

  # Tasks projects dependencies from task_edges and citations from content.
  # Confirm the exact dependency still exists before exempting it from extraction.
  def task_dependencies(sources) do
    kinds = TaskEdge.kinds()

    candidates =
      for %{type: "task", outgoing: edges} <- sources,
          %{plugin_source: "tasks", kind: kind} = edge <- edges,
          kind in kinds,
          do: edge

    case candidates do
      [] ->
        MapSet.new()

      edges ->
        from_ids = edges |> Enum.map(& &1.from_id) |> Enum.uniq()
        to_ids = edges |> Enum.map(& &1.to_id) |> Enum.uniq()

        from(e in TaskEdge,
          where: e.from_id in ^from_ids and e.to_id in ^to_ids and e.kind in ^kinds,
          select: {e.from_id, e.to_id, e.kind}
        )
        |> Repo.all()
        |> MapSet.new()
    end
  end

  def readable?(edge, visible, dependencies) do
    MapSet.member?(visible, {edge.plugin_source, edge.kind, edge.to_id}) or
      (edge.plugin_source == "tasks" and
         MapSet.member?(dependencies, {edge.from_id, edge.to_id, edge.kind}))
  end
end
