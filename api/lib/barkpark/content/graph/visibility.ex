defmodule Barkpark.Content.Graph.Visibility do
  @moduledoc false

  import Ecto.Query
  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{CallerContext, Envelope}

  # The composition root installs the plugin extractor collector so the
  # content graph can run the same pure extractors as the projector.
  @edge_extractor_collector_key :edge_extractor_collector
  @payload_batch_size 32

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

  def filter_indexed(edges, opts, docs_query) do
    {edges, _docs, _capped?} = take_indexed(edges, opts, docs_query, :all, %{})
    edges
  end

  def take_indexed([], _opts, _docs_query, _limit, cached), do: {[], cached, false}

  def take_indexed(edges, opts, docs_query, limit, cached) do
    if caller(opts) do
      ids = Enum.flat_map(edges, &[&1.from_id, &1.to_id]) |> Enum.uniq()

      endpoints =
        docs_query
        |> where([d], d.id in ^ids)
        |> select([d], {d.id, %{type: d.type, dataset: d.dataset, doc_id: d.doc_id}})
        |> Repo.all()
        |> Map.new()

      candidates =
        for edge <- edges,
            {:ok, source} <- [Map.fetch(endpoints, edge.from_id)],
            {:ok, target} <- [Map.fetch(endpoints, edge.to_id)] do
          {edge, {edge, source, target.doc_id}}
        end

      take_visible(candidates, opts, docs_query, limit, cached)
    else
      {take(edges, limit), cached, false}
    end
  end

  # Each candidate carries its traversal value and, for a stored edge, its
  # projection and endpoint metadata. Live edges have already been redacted.
  def take_visible(candidates, opts, docs_query, limit, cached) do
    if caller = caller(opts) do
      {candidates, capped?} = candidate_prefix(candidates, limit)

      sources =
        for {_value, {_edge, source, _to}} <- candidates,
            uniq: true,
            do: Map.take(source, [:dataset, :type])

      opts_for = schema_prefetch_fun(sources, opts)

      schemas =
        Map.new(sources, fn source ->
          schema = source_schema(source, opts_for.(source))
          {schema_key(source), {schema, restricted?(schema, caller)}}
        end)

      # Read the candidates in traversal order. The extra visible edge used
      # for truncation can stop the stream within a batch.
      {values, docs} =
        candidates
        |> Stream.chunk_every(@payload_batch_size)
        |> Stream.transform(%{}, fn batch, checked ->
          inspect_batch(batch, docs_query, cached, checked, schemas, caller, opts_for)
        end)
        |> take(limit)
        |> Enum.unzip()

      docs =
        Enum.reduce(docs, cached, fn doc, acc ->
          if doc, do: Map.put(acc, doc.id, doc), else: acc
        end)

      {values, docs, capped?}
    else
      {candidates |> take(limit) |> Enum.map(&elem(&1, 0)), cached, false}
    end
  end

  defp candidate_prefix(candidates, :all), do: {candidates, false}

  defp candidate_prefix(candidates, limit) do
    # Keep the visible-edge probe and up to one batch of extra candidates.
    # Every candidate may cost a full source row, even if visibility drops it.
    {prefix, rest} = Enum.split(candidates, limit + @payload_batch_size - 1)
    {prefix, rest != []}
  end

  defp take(items, :all), do: Enum.to_list(items)
  defp take(items, limit), do: Enum.take(items, limit)

  def hydrate_docs(ids, docs_query, cached) do
    cached = Map.take(cached, ids)
    missing = Enum.reject(ids, &Map.has_key?(cached, &1))

    case missing do
      [] ->
        cached

      _ ->
        docs_query
        |> where([d], d.id in ^missing)
        |> Repo.all()
        |> Enum.reduce(cached, fn doc, acc -> Map.put(acc, doc.id, doc) end)
    end
  end

  defp inspect_batch(batch, docs_query, cached, checked, schemas, caller, opts_for) do
    ids =
      for {_value, {edge, _source, _to} = stored} <- batch,
          needs_payload?(stored, schemas),
          not Map.has_key?(checked, edge.from_id),
          uniq: true,
          do: edge.from_id

    docs = hydrate_docs(ids, docs_query, cached)

    checked =
      for {id, doc} <- docs,
          {schema, restricted?} <- [schemas[schema_key(doc)]],
          reduce: checked do
        checked ->
          keys = readable_edge_keys(doc, schema, restricted?, caller, opts_for.(doc))
          Map.put(checked, id, keys)
      end

    visible =
      Enum.flat_map(batch, fn
        {value, nil} ->
          [{value, nil}]

        {value, {edge, _source, to} = stored} ->
          if not needs_payload?(stored, schemas) or
               visible_stored_edge?(edge, to, checked[edge.from_id]) do
            [{value, docs[edge.from_id]}]
          else
            []
          end
      end)

    {visible, checked}
  end

  # The Tasks projector gets these two kinds from the separate task_edges
  # table. Its citation kinds come from the document and need extractor evidence.
  defp needs_payload?({%{plugin_source: "tasks", kind: kind}, %{type: "task"}, _to}, _schemas)
       when kind in ["blocks", "discovered-from"],
       do: false

  defp needs_payload?({%{plugin_source: nil}, source, _to}, schemas) do
    {_schema, restricted?} = Map.fetch!(schemas, schema_key(source))
    restricted?
  end

  defp needs_payload?(_stored, _schemas), do: true

  defp schema_key(doc), do: {doc.dataset, doc.type}

  defp restricted?(schema, caller),
    do:
      not Envelope.renders_all_fields?(schema, caller) or
        Envelope.drops_ciphertext?(schema, caller)

  defp readable_edge_keys(doc, schema, restricted?, caller, opts) do
    visible = redact_source(doc, schema, caller)

    core =
      if restricted? do
        visible
        |> Content.extract_edges(
          opts
          |> Keyword.delete(:visible_to)
          |> Keyword.put(:dangling, :skip)
        )
        |> MapSet.new(&edge_key/1)
      end

    fields = if schema, do: MapSet.new(schema.fields || [], & &1["name"]), else: MapSet.new()
    plugin = MapSet.new(collect_edges([], visible), &edge_key/1)
    {fields, core, plugin}
  end

  defp visible_stored_edge?(_edge, _to, nil), do: false

  defp visible_stored_edge?(%{plugin_source: nil} = edge, to, {fields, core, _plugin}) do
    # Explicit edges can have a kind that is neither an extractor nor a field.
    not MapSet.member?(fields, edge.kind) or
      MapSet.member?(core, {Content.published_id(to), edge.kind, nil})
  end

  defp visible_stored_edge?(edge, to, {_fields, _core, plugin}),
    do: MapSet.member?(plugin, {Content.published_id(to), edge.kind, edge.plugin_source})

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
