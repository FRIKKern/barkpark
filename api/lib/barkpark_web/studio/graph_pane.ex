defmodule BarkparkWeb.Studio.GraphPane do
  @moduledoc "The scoped traversal and title projection sent to the Studio's graph pane."

  alias Barkpark.Content
  alias Barkpark.Content.Graph
  alias BarkparkWeb.Studio.StudioLive.ViewerClamp

  def schema(doc, dataset, scope) do
    case Content.resolve_schema(doc.type, dataset, scope) do
      {:ok, schema} -> schema
      _ -> nil
    end
  end

  def payload(%{id: id}, dataset, scope, viewer) when is_binary(id) do
    opts =
      if viewer do
        scope
        |> Keyword.put(:caller_context, viewer)
        |> Keyword.put(:node_titles, &ViewerClamp.graph_titles(&1, viewer, scope))
      else
        scope
      end

    result = Graph.traverse(id, [dataset: dataset, direction: :both, depth: 2] ++ opts)

    %{
      nodes: result.nodes,
      edges: result.edges,
      root: result.root || id,
      corpus_truncation: Map.get(result, :corpus_truncation)
    }
  end

  def payload(_doc, _dataset, _scope, _viewer),
    do: %{nodes: [], edges: [], corpus_truncation: nil}
end
