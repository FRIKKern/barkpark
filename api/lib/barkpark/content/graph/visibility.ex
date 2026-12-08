defmodule Barkpark.Content.Graph.Visibility do
  @moduledoc false

  import Ecto.Query
  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{CallerContext, Envelope}

  # The composition root installs the plugin extractor collector so the
  # content graph can run the same pure extractors as the projector.
  @edge_extractor_collector_key :edge_extractor_collector

  def caller(opts) do
    case Keyword.fetch(opts, :visible_to) do
      {:ok, %CallerContext{is_admin: true}} -> nil
      {:ok, %CallerContext{} = caller} -> caller
      {:ok, :internal} -> nil
      {:ok, _} -> CallerContext.anonymous()
      :error -> nil
    end
  end

  def title(doc, opts) do
    if caller = caller(opts) do
      redact_title(doc, source_schema(doc, opts), caller)
    else
      doc.title
    end
  end

  def extract_edges(doc, opts) do
    doc =
      if caller = caller(opts) do
        redact_source(doc, source_schema(doc, opts), caller)
      else
        doc
      end

    core = Content.extract_edges(doc, Keyword.delete(opts, :visible_to))
    collect_edges(core, doc)
  end

  def filter_indexed([], _opts, _docs_query), do: []

  def filter_indexed(edges, opts, docs_query) do
    if caller = caller(opts) do
      ids = Enum.flat_map(edges, &[&1.from_id, &1.to_id]) |> Enum.uniq()

      # Read only endpoint metadata until we know which source types have
      # restricted fields. The inbound frontier can exceed the fan-out limit.
      endpoints =
        docs_query
        |> where([d], d.id in ^ids)
        |> select([d], {d.id, %{doc_id: d.doc_id, type: d.type, dataset: d.dataset}})
        |> Repo.all()
        |> Map.new()

      edges
      |> Enum.flat_map(fn edge ->
        with {:ok, source} <- Map.fetch(endpoints, edge.from_id),
             {:ok, target} <- Map.fetch(endpoints, edge.to_id) do
          [{edge, source, target.doc_id}]
        else
          :error -> []
        end
      end)
      |> filter_stored(opts, docs_query, caller)
      |> Enum.map(&elem(&1, 0))
    else
      edges
    end
  end

  def filter_stored(rows, opts, docs_query) do
    if caller = caller(opts), do: filter_stored(rows, opts, docs_query, caller), else: rows
  end

  defp filter_stored([], _opts, _docs_query, _caller), do: []

  defp filter_stored(rows, opts, docs_query, caller) do
    source_types = rows |> Enum.map(&elem(&1, 1)) |> Enum.uniq_by(&schema_key/1)
    opts_for = schema_prefetch_fun(source_types, opts)

    restricted =
      for source <- source_types,
          schema = source_schema(source, opts_for.(source)),
          restricted?(schema, caller),
          into: %{},
          do: {schema_key(source), schema}

    if map_size(restricted) == 0 do
      rows
    else
      ids =
        for {edge, source, _to} <- rows,
            Map.has_key?(restricted, schema_key(source)),
            uniq: true,
            do: edge.from_id

      docs = docs_query |> where([d], d.id in ^ids) |> Repo.all()

      visibility =
        for doc <- docs, schema = restricted[schema_key(doc)], into: %{} do
          {doc.id, readable_edge_keys(doc, schema, caller, opts_for.(doc))}
        end

      Enum.filter(rows, fn {edge, source, to} ->
        not Map.has_key?(restricted, schema_key(source)) or
          visible_stored_edge?(edge, to, Map.get(visibility, edge.from_id))
      end)
    end
  end

  defp schema_key(doc), do: {doc.dataset, doc.type}

  defp restricted?(schema, caller),
    do:
      not Envelope.renders_all_fields?(schema, caller) or
        Envelope.drops_ciphertext?(schema, caller)

  defp readable_edge_keys(doc, schema, caller, opts) do
    visible = redact_source(doc, schema, caller)

    core =
      visible
      |> Content.extract_edges(
        opts
        |> Keyword.delete(:visible_to)
        |> Keyword.put(:dangling, :skip)
      )
      |> MapSet.new(&edge_key/1)

    # Some projected rows come from data outside the document, such as
    # task_edges. A plugin edge is hidden when redaction removes it from the
    # extractor output. Missing hydration makes it absent from both sets.
    dropped_plugin =
      if visible == doc do
        MapSet.new()
      else
        MapSet.difference(plugin_edge_keys(doc), plugin_edge_keys(visible))
      end

    {MapSet.new(schema.fields, & &1["name"]), core, dropped_plugin}
  end

  defp visible_stored_edge?(_edge, _to, nil), do: false

  defp visible_stored_edge?(%{plugin_source: nil} = edge, to, {fields, core, _dropped_plugin}) do
    # Explicit edges can have a kind that is neither an extractor nor a field.
    not MapSet.member?(fields, edge.kind) or
      MapSet.member?(core, {Content.published_id(to), edge.kind, nil})
  end

  defp visible_stored_edge?(edge, to, {_fields, _core, dropped_plugin}),
    do:
      not MapSet.member?(
        dropped_plugin,
        {Content.published_id(to), edge.kind, edge.plugin_source}
      )

  defp plugin_edge_keys(doc), do: MapSet.new(collect_edges([], doc), &edge_key/1)

  defp edge_key(edge),
    do: {Content.published_id(edge.to_id), edge.kind, Map.get(edge, :plugin_source)}

  defp redact_source(doc, schema, caller) do
    content = Envelope.redact(doc.content || %{}, schema, caller, doc.owner_id)
    %{doc | content: content, title: redact_title(doc, schema, caller)}
  end

  defp redact_title(doc, schema, caller),
    do: Envelope.redact(%{"title" => doc.title}, schema, caller, doc.owner_id)["title"]

  defp source_schema(doc, opts) do
    opts
    |> Keyword.get_lazy(:schemas, fn -> Content.list_schemas(doc.dataset, opts) end)
    |> Enum.find(&(&1.name == doc.type))
  end

  # Traversal can cross datasets. Prefetch each dataset's catalog once per
  # fold while honoring a caller-supplied catalog for a dataset-scoped read.
  def schema_prefetch_fun(docs, opts) do
    if Keyword.has_key?(opts, :schemas) do
      fn _doc -> opts end
    else
      by_dataset =
        docs
        |> Enum.map(& &1.dataset)
        |> Enum.uniq()
        |> Map.new(fn dataset -> {dataset, Content.list_schemas(dataset, opts)} end)

      fn doc -> Keyword.put(opts, :schemas, Map.fetch!(by_dataset, doc.dataset)) end
    end
  end

  defp collect_edges(core, doc) do
    ctx = %{doc: doc, dataset: doc.dataset}

    case Application.get_env(:barkpark, @edge_extractor_collector_key) do
      collector when is_function(collector, 1) ->
        collector.(baseline: core, ctx: ctx)

      {mod, fun} when is_atom(mod) and is_atom(fun) ->
        apply(mod, fun, [[baseline: core, ctx: ctx]])

      _ ->
        core
    end
  end
end
