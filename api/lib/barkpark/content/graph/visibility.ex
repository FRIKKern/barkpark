defmodule Barkpark.Content.Graph.Visibility do
  @moduledoc false

  import Ecto.Query
  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{BoundBodyQuery, BoundValues, CallerContext, DraftId, Envelope}
  alias Barkpark.Content.Graph.PluginEdgeVisibility
  alias Barkpark.Content.Papers.ReaderTitle

  # The composition root installs the plugin extractor collector so the
  # content graph can run the same pure extractors as the projector.
  @edge_extractor_collector_key :edge_extractor_collector
  @payload_batch_size 32

  # String.trim/1 uses Unicode White_Space, including non-breaking spaces.
  @citation_whitespace List.to_string(
                         Enum.to_list(0x09..0x0D) ++
                           [0x20, 0x85, 0xA0, 0x1680] ++
                           Enum.to_list(0x2000..0x200A) ++
                           [0x2028, 0x2029, 0x202F, 0x205F, 0x3000]
                       )

  def caller(opts) do
    case Keyword.fetch(opts, :visible_to) do
      {:ok, %CallerContext{is_admin: true}} -> nil
      {:ok, %CallerContext{} = caller} -> caller
      {:ok, :internal} -> nil
      {:ok, _} -> CallerContext.anonymous()
      :error -> nil
    end
  end

  def titles(docs, opts, opts_for \\ nil) do
    if caller = caller(opts) do
      opts_for = opts_for || schema_prefetch_fun(docs, opts)

      Content.Labels.reader_titles(docs, caller, fn doc ->
        # A workspace catalog keeps just one schema per name. Reuse it only
        # for its own project, even when another project shares the dataset slug.
        case source_schema(doc, opts_for.(doc)) do
          %{workspace_id: ws, project_id: project, dataset_id: dataset} = schema
          when ws == doc.workspace_id and project == doc.project_id and dataset == doc.dataset_id ->
            schema

          _ ->
            Content.Papers.reader_schema(doc, doc.type, doc.dataset)
        end
      end)
    else
      Map.new(docs, &{&1.id, &1.title})
    end
  end

  # Reuse the public reader's schema and render each citing paper once.
  # A graph can span datasets, so resolve bound targets per tenant.
  def referencer_fields(docs, opts) do
    public = opts[:published_only] == true
    schemas = Keyword.get(opts, :card_schemas, %{})

    caller =
      if public, do: CallerContext.anonymous(), else: BoundBodyQuery.caller(opts[:caller_context])

    papers =
      docs
      |> Map.values()
      |> Enum.filter(&(&1.type == "paper" and not BoundBodyQuery.privileged?(caller)))
      |> Enum.group_by(&{&1.workspace_id, &1.project_id, &1.dataset_id, &1.dataset})
      |> Enum.flat_map(fn {_, [first | _] = rows} ->
        schema =
          Map.get_lazy(schemas, "paper", fn ->
            Content.Papers.reader_schema(first, "paper", first.dataset)
          end)

        visible = BoundValues.visible_for_versions(rows, caller, :published)

        for doc <- rows do
          fields = Envelope.render(doc, schema, caller, :published, visible: visible)
          {doc.id, {card_title(doc, fields), Map.take(fields, ["description", "event_type"])}}
        end
      end)
      |> Map.new()

    fn doc ->
      {title, fields} = Map.get(papers, doc.id, {doc.title, nil})

      cond do
        not public -> {title, doc.content || %{}}
        not Map.has_key?(schemas, doc.type) -> {title, %{}}
        true -> {title, fields || Envelope.render(doc, schemas[doc.type], caller)}
      end
    end
  end

  # A hidden bound title prints the slug. A Paper without bindings prints the
  # title its reader envelope shows (the save-rule title for a stale column),
  # never one rebuilt from raw content, which can hold a private title.
  defp card_title(doc, fields) do
    cond do
      ReaderTitle.readable?(doc, fields) -> doc.title
      ReaderTitle.bindings?(doc.content) -> doc.doc_id
      true -> fields["title"] || doc.doc_id
    end
  end

  def extract_edges(doc, opts) do
    doc = redact_source(doc, opts)
    core = Content.extract_edges(doc, Keyword.delete(opts, :visible_to))
    collect_edges(core, doc)
  end

  def plugin_edges(doc), do: collect_edges([], doc)

  def redact_source(doc, opts) do
    if caller = caller(opts) do
      redact_source(doc, source_schema(doc, opts), caller)
    else
      doc
    end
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
  # When provided, distinct_by counts only distinct values that passed visibility.
  def take_visible(candidates, opts, docs_query, limit, cached, distinct_by \\ nil) do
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

      check_batch = fn batch, {docs, checked} ->
        {visible, docs, checked} =
          inspect_batch(batch, docs_query, docs, checked, schemas, caller, opts_for)

        {visible, {docs, checked}}
      end

      {values, {docs, _checked}} =
        candidates
        |> filter_task_dependencies()
        |> take_visible_batches(limit, {cached, %{}}, check_batch, distinct_by)

      {values, docs}
    else
      values = Stream.map(candidates, &elem(&1, 0))
      values = if distinct_by, do: Stream.uniq_by(values, distinct_by), else: values
      {take(values, limit), cached}
    end
  end

  # Read payloads in candidate order until enough visible edges prove truncation.
  # A caller can coalesce candidates by a key only after visibility is checked.
  def take_visible_batches(candidates, limit, cache, check_batch, distinct_by) do
    {values, cache, _remaining, _seen} =
      candidates
      |> Stream.chunk_every(@payload_batch_size)
      |> Enum.reduce_while({[], cache, limit, MapSet.new()}, fn batch,
                                                                {values, cache, remaining, seen} ->
        {visible, cache} = check_batch.(batch, cache)
        {visible, seen} = distinct_visible(visible, distinct_by, seen)
        visible = take(visible, remaining)
        remaining = if remaining == :all, do: :all, else: remaining - length(visible)
        acc = {Enum.reverse(visible, values), cache, remaining, seen}
        if remaining == 0, do: {:halt, acc}, else: {:cont, acc}
      end)

    {Enum.reverse(values), cache}
  end

  defp filter_task_dependencies(candidates) do
    outgoing =
      for {_, {edge, %{type: "task"}, _}} <- candidates,
          task_dependency?(edge),
          do: edge

    dependencies = PluginEdgeVisibility.task_dependencies([%{type: "task", outgoing: outgoing}])

    Enum.reject(candidates, fn
      {_, {edge, %{type: "task"}, _}} ->
        task_dependency?(edge) and
          not MapSet.member?(dependencies, {edge.from_id, edge.to_id, edge.kind})

      _ ->
        false
    end)
  end

  defp task_dependency?(%{plugin_source: "tasks", kind: kind}),
    do: kind in ["blocks", "discovered-from"]

  defp task_dependency?(_edge), do: false

  defp distinct_visible(values, nil, seen), do: {values, seen}

  defp distinct_visible(values, key, seen) do
    {kept, seen} =
      Enum.reduce(values, {[], seen}, fn value, {kept, seen} ->
        identity = key.(value)

        if MapSet.member?(seen, identity),
          do: {kept, seen},
          else: {[value | kept], MapSet.put(seen, identity)}
      end)

    {Enum.reverse(kept), seen}
  end

  defp take(items, :all), do: Enum.to_list(items)
  defp take(items, limit), do: Enum.take(items, limit)

  def stream_hydrated_doc_batches(ids, query, cached) do
    ids
    |> Stream.chunk_every(@payload_batch_size)
    |> Stream.map(fn batch ->
      docs = hydrate_docs(batch, query, cached)
      for id <- batch, doc = docs[id], do: doc
    end)
  end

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

    readable =
      for {id, doc} <- docs,
          {:ok, {schema, fields}} <- [Map.fetch(schemas, schema_key(doc))] do
        {core, citations, plugin_refs} =
          readable_edge_keys(doc, schema, fields, caller, opts_for.(doc))

        source = %{plugin_refs: plugin_refs, plugin_scopes: PluginEdgeVisibility.scopes(doc)}
        {id, core, citations, source}
      end

    targets = readable |> Enum.map(&elem(&1, 3)) |> PluginEdgeVisibility.resolve_targets()

    checked =
      Enum.reduce(readable, checked, fn {id, core, citations, source}, acc ->
        Map.put(acc, id, {core, citations, PluginEdgeVisibility.index(source, targets)})
      end)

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

  # The Tasks extractor accepts a scalar string or a list of strings. Compare
  # the decoded strings after trimming, then let the extractor verify the edge.
  defp payload_matches({:citation, name, targets}) do
    dynamic(
      [d],
      fragment(
        """
        EXISTS (
          SELECT 1
          FROM (SELECT jsonb_extract_path(?, ?) AS field) AS payload,
               jsonb_array_elements(
                 CASE jsonb_typeof(payload.field)
                   WHEN 'array' THEN payload.field
                   ELSE jsonb_build_array(payload.field)
                 END
               ) AS citation(value)
          WHERE jsonb_typeof(citation.value) = 'string'
            AND btrim(citation.value #>> '{}', ?) = ANY(?)
        )
        """,
        d.content,
        type(^name, :string),
        type(^@citation_whitespace, :string),
        type(^targets, {:array, :string})
      )
    )
  end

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
         {%{plugin_source: "tasks", kind: kind, to_id: target_id}, source, to},
         {schema, _},
         caller
       )
       when kind in ["papers", "wave_paper"] do
    published = Content.published_id(to)
    prefix = DraftId.drafts_prefix()

    # The Tasks extractor removes one draft prefix before UUID resolution.
    # For slugs, edge_key/1 can remove a second prefix.
    targets =
      Enum.uniq([
        target_id,
        prefix <> target_id,
        to,
        published,
        prefix <> published,
        prefix <> prefix <> published
      ])

    field_payload(kind, {:citation, kind, targets}, schema, caller, source.owner_id)
  end

  defp payload_requirement(
         {%{plugin_source: nil, kind: kind}, source, _to},
         {schema, fields},
         caller
       ) do
    # Explicit edge kinds outside the schema have no payload to validate.
    if MapSet.member?(fields, kind),
      do: field_payload(kind, {:field, kind}, schema, caller, source.owner_id),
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

  defp field_payload(name, condition, schema, caller, owner_id) do
    # Probe the top-level field with a value that carries no content rules.
    # Using the actual owner preserves owner_only and readable_by grants.
    if Map.has_key?(Envelope.redact(%{name => nil}, schema, caller, owner_id), name),
      do: {:inspect, condition},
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

    {citations, other_refs} =
      visible
      |> plugin_edges()
      |> Enum.split_with(
        &(Map.get(&1, :plugin_source) == "tasks" and &1.kind in ["papers", "wave_paper"])
      )

    plugin_refs =
      for %{to_id: ref, kind: kind} = edge <- other_refs,
          is_binary(ref),
          do: {Map.get(edge, :plugin_source), kind, ref}

    {core, MapSet.new(citations, &edge_key/1), plugin_refs}
  end

  defp visible_stored_edge?(_edge, _to, nil), do: false

  defp visible_stored_edge?(%{plugin_source: nil} = edge, to, {core, _citations, _plugin}),
    do: MapSet.member?(core, {Content.published_id(to), edge.kind, nil})

  defp visible_stored_edge?(
         %{plugin_source: "tasks", kind: kind, to_id: target_id},
         to,
         {_core, citations, _plugin}
       )
       when kind in ["papers", "wave_paper"] do
    MapSet.member?(citations, {Content.published_id(to), kind, "tasks"}) or
      MapSet.member?(citations, {target_id, kind, "tasks"})
  end

  defp visible_stored_edge?(edge, _to, {_core, _citations, plugin}),
    do: MapSet.member?(plugin, {edge.plugin_source, edge.kind, edge.to_id})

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
