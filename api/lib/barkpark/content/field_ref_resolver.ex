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
  alias Barkpark.Content.{FieldVisibility, ScheduledPublish, Schema, SchemaDefinition}
  alias Barkpark.Content.Papers.ReaderTitle
  alias Barkpark.Content.{Scope, TitleDerivation}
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
      rows = public_rows(wanted, scope)
      objects = Enum.find_value(rows, %{}, &elem(&1, 2))

      resolved =
        Map.new(objects, fn {name, fields} ->
          {name, {:ok, %SchemaDefinition{name: name, kind: "object", fields: fields}}}
        end)

      rows = Enum.group_by(rows, fn {doc, _, _} -> {doc.doc_id, doc.type} end)

      Enum.reduce(wanted, sources, fn {id, type}, sources ->
        case rows[{id, type}] do
          [{doc, schema, _}] ->
            Map.put(sources, id, public_source(doc, schema, resolved, scope.now))

          _ ->
            fail({:unavailable, id})
        end
      end)
    end
  end

  defp public_rows(wanted, scope) do
    pairs = for {id, type} <- wanted, do: %{doc_id: id, type: type}
    objects = object_fields(scope)

    from(doc in Document,
      join: pair in values(pairs, %{doc_id: :string, type: :string}),
      on: pair.doc_id == doc.doc_id and pair.type == doc.type,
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
      where: doc.status == "published" and is_nil(schedule.id),
      select:
        {map(doc, [:doc_id, :type, :rev, :title, :content, :inserted_at, :updated_at]),
         struct(schema, [:name, :visibility, :fields, :list_preview]),
         fragment("CASE WHEN row_number() OVER () = 1 THEN ? END", subquery(objects))}
    )
    |> Scope.scope_to_workspace(scope.workspace, scope.project)
    |> Scope.scope_to_owner(nil)
    |> DocumentAccess.scope_generic()
    |> Repo.all()
  end

  # Return the scoped object fields once per batch, on just one document row.
  # jsonb_object_agg keeps the last entry for a name, so the project's own
  # definition wins over workspace and shared defaults.
  defp object_fields(scope) do
    from(obj in SchemaDefinition,
      left_join: dataset in Dataset,
      on: dataset.project_id == ^scope.project and dataset.slug == ^scope.dataset,
      where: obj.kind == "object" and obj.dataset == ^scope.dataset and not is_nil(obj.fields),
      where: is_nil(obj.dataset_id) or obj.dataset_id == dataset.id,
      where:
        (obj.workspace_id == ^scope.workspace and
           (obj.project_id == ^scope.project or is_nil(obj.project_id))) or
          (is_nil(obj.workspace_id) and is_nil(obj.project_id)),
      select:
        fragment(
          "jsonb_object_agg(?, ? ORDER BY ? NULLS FIRST, ? NULLS FIRST, ? NULLS FIRST)",
          obj.name,
          obj.fields,
          obj.workspace_id,
          obj.project_id,
          obj.dataset_id
        )
    )
  end

  defp public_source(doc, schema, resolved, now) do
    unless Schema.public_schema?(schema) and is_list(schema.fields) and
             is_binary(doc.rev) and String.trim(doc.rev) != "" and is_map(doc.content) and
             public_content?(doc.content, now),
           do: fail({:unavailable, doc.doc_id})

    schema = Schema.inline_named_types(schema, resolved)

    schema = %{
      schema
      | fields: public_fields(schema.fields, doc.doc_id, resolved, Envelope.max_nested_depth())
    }

    caller = CallerContext.anonymous()
    content = Map.drop(doc.content, Envelope.reserved_keys())
    content = if doc.title in [nil, ""], do: content, else: Map.put(content, "title", doc.title)

    # Preserve the raw source for the pointer equality check. In particular,
    # never turn the column into an authored Paper title before redaction.
    fields = Envelope.render(doc, schema, caller, :published, visible: MapSet.new())
    visible = Map.take(fields, Map.keys(content))

    # A hidden heading can equal the public slug. Check the source blocks
    # before accepting an exact match on the title column.
    hidden_heading =
      doc.type == "paper" and not ReaderTitle.readable?(%{doc | title: content["title"]}, fields)

    preview = TitleDerivation.preview_title_field(schema)

    hidden_preview =
      is_binary(preview) and not Envelope.content_field_readable?(schema, preview, caller)

    visible = if hidden_heading or hidden_preview, do: Map.delete(visible, "title"), else: visible

    %{type: doc.type, rev: doc.rev, content: content, visible: visible, id: doc.doc_id}
  end

  # Apply the stricter hidden-field policy only to this anonymous projection.
  # A missing or cyclic type stays a leaf in the editor. Public reads must
  # fail closed there and wherever the schema exceeds Envelope's walk.
  defp public_fields(list, id, resolved, depth) when is_list(list),
    do: Enum.map(list, &public_fields(&1, id, resolved, depth))

  defp public_fields(%{} = field, id, resolved, depth) do
    if depth < 1 or
         (is_binary(field["type"]) and field["type"] not in Schema.builtin_field_types()),
       do: fail({:unavailable, id})

    field = if FieldVisibility.hidden?(field), do: Map.put(field, "private", true), else: field

    field = expand_vocabulary(field, resolved)

    Map.new(field, fn
      {key, children} when key in ~w(fields of blocks inline annotations) ->
        {key, public_fields(children, id, resolved, depth - 1)}

      entry ->
        entry
    end)
  end

  defp public_fields(value, _id, _resolved, _depth), do: value

  # Schema inlines just the first rich-text vocabulary. Resolve subsequent
  # entries by name as we descend, so cycles hit the same depth guard as fields.
  defp expand_vocabulary(%{"type" => "richText", "blocks" => %{} = blocks} = field, resolved) do
    blocks =
      Map.new(blocks, fn
        {key, entries} when key in ~w(of inline annotations) and is_list(entries) ->
          {key, Enum.map(entries, &expand_entry(&1, resolved))}

        entry ->
          entry
      end)

    %{field | "blocks" => blocks}
  end

  defp expand_vocabulary(field, _resolved), do: field

  defp expand_entry(name, resolved) when is_binary(name) and is_map_key(resolved, name),
    do: expand_entry(%{"name" => name}, resolved)

  defp expand_entry(%{"name" => name} = entry, resolved) do
    with true <- entry["fields"] in [nil, []],
         {:ok, object} <- Map.get(resolved, name) do
      Map.put(entry, "fields", Schema.inline_named_types(object, resolved).fields)
    else
      _ -> entry
    end
  end

  defp expand_entry(entry, _resolved), do: entry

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
