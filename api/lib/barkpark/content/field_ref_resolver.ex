defmodule Barkpark.Content.FieldRefResolver do
  @moduledoc """
  Resolves a page's `field-ref` nodes before public rendering. The input stays
  unchanged. `values` is keyed by page node ID; `source_revisions` includes
  transitive sources, keyed by document ID for the release manifest.

  Pointers address the source's content, including its title. A target is a
  `{doc_type, doc_id, path}` tuple. Different nodes can share a target; a
  repeated target on the same chain is a cycle. Legacy `field-reference`
  nodes are opaque, even inside a referenced value.
  """

  import Ecto.Query

  alias Barkpark.Content.{CallerContext, Document, DocumentAccess, DraftId, Envelope}
  alias Barkpark.Content.{ScheduledPublish, Schema, SchemaDefinition, Scope}
  alias Barkpark.Repo
  alias Barkpark.Tenancy.Dataset

  @max_depth 4
  @max_targets 100

  @doc """
  Requires trusted `:workspace_id` and `:project_id` options. Public visibility
  and scheduling are checked at every hop. An error returns no partial values.
  """
  @spec resolve(map() | list(), String.t(), keyword()) ::
          {:ok, %{values: map(), source_revisions: map()}} | {:error, term()}
  def resolve(page, dataset, opts) when (is_map(page) or is_list(page)) and is_list(opts) do
    with {:ok, workspace} <- Ecto.UUID.cast(opts[:workspace_id]),
         {:ok, project} <- Ecto.UUID.cast(opts[:project_id]),
         true <- Dataset.valid_slug?(dataset) do
      scope = %{workspace: workspace, project: project, dataset: dataset, now: DateTime.utc_now()}
      roots = references(page)
      targets = MapSet.new(roots, &elem(&1, 1))
      {graph, sources} = load(targets, scope, %{}, %{}, 1)

      {values, _cache} =
        Enum.map_reduce(roots, %{}, fn {id, target}, cache ->
          {value, cache} = expand(target, graph, [], cache)
          {{id, value}, cache}
        end)

      revisions = Map.new(sources, fn {id, source} -> {id, source.rev} end)
      {:ok, %{values: Map.new(values), source_revisions: revisions}}
    else
      _ -> {:error, :invalid_scope}
    end
  catch
    {:field_ref, reason} -> {:error, reason}
  end

  def resolve(_, _, _), do: {:error, :invalid_input}

  defp fail(reason), do: throw({:field_ref, reason})

  defp references(tree) do
    {_, refs} =
      walk(tree, %{}, fn node, refs ->
        {id, target} = reference(node)
        if Map.has_key?(refs, id), do: fail({:duplicate_id, id})
        {node, Map.put(refs, id, target)}
      end)

    refs
  end

  defp reference(%{"id" => id, "doc_type" => type, "doc_id" => doc_id, "path" => path} = node)
       when map_size(node) == 5 and is_binary(id) and is_binary(type) and is_binary(doc_id) and
              is_binary(path) do
    if Enum.any?([id, type, doc_id], &(String.trim(&1) == "" or String.contains?(&1, <<0>>))),
      do: fail(:invalid_reference)

    if DraftId.draft?(doc_id), do: fail({:unavailable, doc_id})

    unless (path == "" or String.starts_with?(path, "/")) and
             not Regex.match?(~r/~(?![01])/, path),
           do: fail({:invalid_pointer, path})

    {id, {type, doc_id, path}}
  end

  defp reference(_), do: fail(:invalid_reference)

  defp walk(%{"type" => "field-reference"} = node, acc, _visit), do: {node, acc}
  defp walk(%{"type" => "field-ref"} = node, acc, visit), do: visit.(node, acc)

  defp walk(map, acc, visit) when is_map(map) do
    {pairs, acc} =
      Enum.map_reduce(map, acc, fn {key, value}, acc ->
        {value, acc} = walk(value, acc, visit)
        {{key, value}, acc}
      end)

    {Map.new(pairs), acc}
  end

  defp walk(list, acc, visit) when is_list(list),
    do: Enum.map_reduce(list, acc, &walk(&1, &2, visit))

  defp walk(value, acc, _visit), do: {value, acc}

  defp load(targets, scope, graph, sources, depth) do
    pending = Enum.reject(targets, &Map.has_key?(graph, &1))

    cond do
      pending == [] or depth > @max_depth ->
        {graph, sources}

      length(pending) + map_size(graph) > @max_targets ->
        fail({:too_many_targets, @max_targets})

      true ->
        sources = fetch_sources(pending, scope, sources)

        {graph, children} =
          Enum.reduce(pending, {graph, MapSet.new()}, fn {_, id, path} = target,
                                                         {graph, children} ->
            value = read_field(Map.fetch!(sources, id), path)
            refs = MapSet.new(references(value), &elem(&1, 1))
            {Map.put(graph, target, value), MapSet.union(children, refs)}
          end)

        load(children, scope, graph, sources, depth + 1)
    end
  end

  defp fetch_sources(targets, scope, sources) do
    known = Map.new(sources, fn {id, source} -> {id, source.type} end)

    wanted =
      Enum.reduce(targets, known, fn {type, id, _}, types ->
        if Map.get(types, id, type) != type, do: fail({:ambiguous_source, id})
        Map.put(types, id, type)
      end)
      |> Map.drop(Map.keys(known))

    if map_size(wanted) == 0 do
      sources
    else
      rows =
        public_rows(wanted, scope)
        |> Enum.group_by(fn {doc, _schema} -> {doc.doc_id, doc.type} end)

      Enum.reduce(wanted, sources, fn {id, type}, sources ->
        case rows[{id, type}] do
          [{doc, schema}] -> Map.put(sources, id, public_source(doc, schema, scope.now))
          _ -> fail({:unavailable, id})
        end
      end)
    end
  end

  defp public_rows(wanted, scope) do
    from(doc in Document,
      left_join: dataset in Dataset,
      on: dataset.project_id == doc.project_id and dataset.slug == doc.dataset,
      join: schema in SchemaDefinition,
      on:
        schema.workspace_id == doc.workspace_id and schema.project_id == doc.project_id and
          schema.dataset == doc.dataset and schema.name == doc.type and
          (is_nil(schema.dataset_id) or schema.dataset_id == dataset.id),
      left_join: schedule in ScheduledPublish,
      on:
        schedule.workspace_id == doc.workspace_id and
          (schedule.project_id == doc.project_id or is_nil(schedule.project_id)) and
          schedule.dataset == doc.dataset and schedule.type == doc.type and
          schedule.doc_id == doc.doc_id and
          schedule.status == "scheduled" and schedule.publish_at > ^scope.now,
      where:
        doc.dataset == ^scope.dataset and (is_nil(doc.dataset_id) or doc.dataset_id == dataset.id),
      where: doc.doc_id in ^Map.keys(wanted) and doc.type in ^Map.values(wanted),
      where: doc.status == "published" and is_nil(schedule.id),
      select:
        {map(doc, [:doc_id, :type, :rev, :title, :content]),
         struct(schema, [:visibility, :fields])}
    )
    |> Scope.scope_to_workspace(scope.workspace, scope.project)
    |> Scope.scope_to_owner(nil)
    |> DocumentAccess.scope_generic()
    |> Repo.all()
  end

  defp public_source(doc, schema, now) do
    unless Schema.public_schema?(schema) and is_list(schema.fields) and
             is_binary(doc.rev) and String.trim(doc.rev) != "" and is_map(doc.content) and
             public_content?(doc.content, now),
           do: fail({:unavailable, doc.doc_id})

    content = Map.drop(doc.content, Envelope.reserved_keys())
    content = if doc.title in [nil, ""], do: content, else: Map.put(content, "title", doc.title)

    visible =
      Envelope.redact_content(%{content: content}, schema, CallerContext.anonymous(),
        visible: MapSet.new()
      )

    %{type: doc.type, rev: doc.rev, content: content, visible: visible, id: doc.doc_id}
  end

  defp public_content?(content, now) do
    content["visibility"] in [nil, "public"] and content["private"] in [nil, false] and
      content["deleted"] in [nil, false] and is_nil(content["deleted_at"]) and
      content["embargoed"] in [nil, false] and
      Enum.all?(~w(embargo_until embargoUntil publish_at publishAt), &released?(content[&1], now))
  end

  defp released?(nil, _now), do: true

  defp released?(timestamp, now) when is_binary(timestamp) do
    case DateTime.from_iso8601(timestamp) do
      {:ok, at, _} -> DateTime.compare(at, now) != :gt
      _ -> false
    end
  end

  defp released?(_, _), do: false

  defp read_field(source, path) do
    segments =
      case path do
        "" ->
          []

        "/" <> rest ->
          String.split(rest, "/")
          |> Enum.map(&String.replace(String.replace(&1, "~1", "/"), "~0", "~"))
      end

    with {:ok, value} <- pointer(source.content, segments),
         {:ok, ^value} <- pointer(source.visible, segments) do
      value
    else
      _ -> fail({:unavailable_field, source.id, path})
    end
  end

  defp pointer(value, []), do: {:ok, value}

  defp pointer(value, [key | rest]) do
    result =
      cond do
        is_map(value) ->
          Map.fetch(value, key)

        is_list(value) and Regex.match?(~r/\A(?:0|[1-9][0-9]{0,17})\z/, key) ->
          Enum.fetch(value, String.to_integer(key))

        true ->
          :error
      end

    with {:ok, child} <- result, do: pointer(child, rest)
  end

  defp expand(target, graph, chain, cache) do
    if target in chain, do: fail({:cycle, Enum.reverse([target | chain])})
    if length(chain) >= @max_depth, do: fail({:max_depth, @max_depth})

    key = {target, length(chain)}

    case Map.fetch(cache, key) do
      {:ok, value} ->
        {value, cache}

      :error ->
        {value, cache} =
          walk(Map.fetch!(graph, target), cache, fn node, cache ->
            {_id, child} = reference(node)
            expand(child, graph, [target | chain], cache)
          end)

        {value, Map.put(cache, key, value)}
    end
  end
end
