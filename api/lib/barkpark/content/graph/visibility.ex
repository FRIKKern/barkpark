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
    {edges, _docs} = take_indexed(edges, opts, docs_query, :all, %{})
    edges
  end

  def take_indexed([], _opts, _docs_query, _limit, cached), do: {[], cached}

  def take_indexed(edges, opts, docs_query, limit, cached) do
    if caller(opts) do
      ids = Enum.flat_map(edges, &[&1.from_id, &1.to_id]) |> Enum.uniq()

      endpoints =
        docs_query
        |> where([d], d.id in ^ids)
        |> select(
          [d],
          {d.id, %{type: d.type, dataset: d.dataset, doc_id: d.doc_id, owner_id: d.owner_id}}
        )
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
      {take(edges, limit), cached}
    end
  end

  # Each candidate carries its traversal value and, for a stored edge, its
  # projection and endpoint metadata. Live edges have already been redacted.
  def take_visible(candidates, opts, docs_query, limit, cached) do
    if caller = caller(opts) do
      sources =
        for {_value, {_edge, source, _to}} <- candidates,
            uniq: true,
            do: Map.take(source, [:dataset, :type])

      opts_for = schema_prefetch_fun(sources, opts)

      schemas =
        Map.new(sources, fn source ->
          schema = source_schema(source, opts_for.(source))
          fields = if restricted?(schema, caller), do: schema.fields || [], else: []
          {schema_key(source), {schema, MapSet.new(fields, & &1["name"])}}
        end)

      # A traversal limit counts visible edges. Read payloads in candidate
      # order until the caller has enough visible edges to decide truncation.
      {values, docs, _checked, _remaining} =
        candidates
        |> Stream.chunk_every(@payload_batch_size)
        |> Enum.reduce_while({[], cached, %{}, limit}, fn batch,
                                                          {values, docs, checked, remaining} ->
          {visible, docs, checked} =
            inspect_batch(batch, docs_query, docs, checked, schemas, caller, opts_for)

          visible = take(visible, remaining)
          remaining = if remaining == :all, do: :all, else: remaining - length(visible)
          acc = {Enum.reverse(visible, values), docs, checked, remaining}
          if remaining == 0, do: {:halt, acc}, else: {:cont, acc}
        end)

      {Enum.reverse(values), docs}
    else
      {candidates |> take(limit) |> Enum.map(&elem(&1, 0)), cached}
    end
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
    batch =
      Enum.map(batch, fn
        {value, nil} ->
          {value, nil, :visible}

        {value, {_edge, source, _to} = stored} ->
          schema = Map.fetch!(schemas, schema_key(source))
          {value, stored, payload_requirement(stored, schema, caller)}
      end)

    requests =
      for {_value, {edge, _source, _to}, {:inspect, condition}} <- batch,
          not Map.has_key?(checked, edge.from_id),
          do: {edge.from_id, condition}

    docs = hydrate_payloads(requests, docs_query, cached)

    checked =
      for {id, doc} <- docs,
          {:ok, {schema, fields}} <- [Map.fetch(schemas, schema_key(doc))],
          reduce: checked do
        acc ->
          keys = readable_edge_keys(doc, schema, fields, caller, opts_for.(doc))
          Map.put(acc, id, keys)
      end

    visible =
      for {value, stored, requirement} <- batch,
          visible_candidate?(requirement, stored, checked),
          do: value

    {visible, Map.merge(cached, docs), checked}
  end

  defp hydrate_payloads(requests, docs_query, cached) do
    # Filter each source by the keys that could prove one of its edges. The
    # extractor still verifies the target and any nested visibility rules.
    by_condition = Enum.group_by(requests, &elem(&1, 1), &elem(&1, 0))

    predicate =
      Enum.reduce(by_condition, dynamic(false), fn {condition, ids}, acc ->
        matches = payload_matches(condition)
        dynamic([d], ^acc or (d.id in ^Enum.uniq(ids) and ^matches))
      end)

    ids = requests |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    hydrate_docs(ids, where(docs_query, ^predicate), cached)
  end

  defp payload_matches(:any), do: dynamic(true)
  defp payload_matches({:nonempty, []}), do: dynamic([d], d.content != ^%{})

  defp payload_matches({:nonempty, hidden}) do
    dynamic([d], fragment("? - ? <> '{}'::jsonb", d.content, type(^hidden, {:array, :string})))
  end

  defp payload_matches({:field, name}),
    do: dynamic([d], fragment("jsonb_exists(?, ?)", d.content, type(^name, :string)))

  defp visible_candidate?(:visible, _stored, _checked), do: true
  defp visible_candidate?(:hidden, _stored, _checked), do: false

  defp visible_candidate?({:inspect, _condition}, {edge, _source, to}, checked),
    do: visible_stored_edge?(edge, to, checked[edge.from_id])

  # The Tasks projector gets these two kinds from the separate task_edges
  # table. Its citation kinds come from the document and need extractor evidence.
  defp payload_requirement({%{plugin_source: "tasks", kind: kind}, %{type: "task"}, _to}, _, _)
       when kind in ["blocks", "discovered-from"],
       do: :visible

  defp payload_requirement(
         {%{plugin_source: "tasks", kind: kind}, source, _to},
         {schema, _},
         caller
       )
       when kind in ["papers", "wave_paper"],
       do: field_payload(kind, schema, caller, source.owner_id)

  defp payload_requirement(
         {%{plugin_source: nil, kind: kind}, source, _to},
         {schema, fields},
         caller
       ) do
    # Explicit edge kinds outside the schema have no payload to validate.
    if MapSet.member?(fields, kind),
      do: field_payload(kind, schema, caller, source.owner_id),
      else: :visible
  end

  defp payload_requirement({%{plugin_source: "bulldocs"}, source, _to}, {schema, _}, caller) do
    # The Bulldocs extractor walks the whole content tree. An empty tree or
    # one containing only hidden top-level fields cannot supply an edge.
    fields = if schema, do: Map.new(schema.fields || [], &{&1["name"], nil}), else: %{}
    readable = Envelope.redact(fields, schema, caller, source.owner_id)
    hidden = fields |> Map.drop(Map.keys(readable)) |> Map.keys() |> Enum.sort()
    {:inspect, {:nonempty, hidden}}
  end

  # Other collectors can use document metadata as well as content.
  defp payload_requirement(_stored, _schema, _caller), do: {:inspect, :any}

  defp field_payload(name, schema, caller, owner_id) do
    # Probe the top-level field with a value that carries no content rules.
    # Using the actual owner preserves owner_only and readable_by grants.
    if Map.has_key?(Envelope.redact(%{name => nil}, schema, caller, owner_id), name),
      do: {:inspect, {:field, name}},
      else: :hidden
  end

  defp schema_key(doc), do: {doc.dataset, doc.type}

  defp restricted?(schema, caller),
    do:
      not Envelope.renders_all_fields?(schema, caller) or
        Envelope.drops_ciphertext?(schema, caller)

  defp readable_edge_keys(doc, schema, fields, caller, opts) do
    visible = redact_source(doc, schema, caller)

    core =
      if MapSet.size(fields) > 0 do
        visible
        |> Content.extract_edges(
          opts
          |> Keyword.delete(:visible_to)
          |> Keyword.put(:dangling, :skip)
        )
        |> MapSet.new(&edge_key/1)
      end

    plugin = MapSet.new(collect_edges([], visible), &edge_key/1)
    {core, plugin}
  end

  defp visible_stored_edge?(_edge, _to, nil), do: false

  defp visible_stored_edge?(%{plugin_source: nil} = edge, to, {core, _plugin}),
    do: MapSet.member?(core, {Content.published_id(to), edge.kind, nil})

  defp visible_stored_edge?(edge, to, {_core, plugin}),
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
