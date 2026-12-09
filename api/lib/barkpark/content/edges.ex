defmodule Barkpark.Content.Edges do
  @moduledoc """
  The content-graph EDGE concern (I) — reference discovery / disconnect plus
  the content-edge CRUD that sits ABOVE the `Content.Edge`/`Content.Graph`
  schema modules: `extract_edges/2` (schema-driven reference-field walk),
  `add_edge`/`add_edges` (slug→`documents.id` resolution + upsert),
  `list_outbound_edges`/`list_inbound_edges`, and `corpus_edges`.

  Extracted from `Barkpark.Content` (decomposition Step 13, concern I).
  `Barkpark.Content` keeps facade delegations so every external caller is
  unchanged; reads (`get_document`/`get_schema`/`list_schemas`/
  `list_documents`) are called back through `Barkpark.Content.*`, rev
  generation through `Content.Writer`.
  """

  import Ecto.Query
  alias Barkpark.Repo
  alias Barkpark.Content
  alias Barkpark.ManagedRuntime.WriteAdmission.Door
  alias Barkpark.Content.Papers.BlockOps

  alias Barkpark.Content.{
    Broadcast,
    Document,
    DocumentAccess,
    DraftId,
    Forms,
    Labels,
    PortableText,
    Query,
    RichTextFormat,
    SchemaDefinition,
    Validation,
    WriteScope
  }

  alias Barkpark.Content.Writer
  alias Barkpark.PortableDoc.{BodyWalk, Projection, Render}

  import Barkpark.Content.Scope,
    only: [
      scope_to_workspace_or_global: 3,
      scope_to_workspace: 3,
      scope_to_owner: 2,
      maybe_scope_to_grants: 2
    ]

  @doc """
  Find all documents that reference a given document ID.

  `opts` may carry `:workspace_id` / `:project_id`; when present the schema
  scan and the per-type document scan are scoped to that tenant so the
  reference search never crosses the workspace boundary (barkpark-af50).
  Callers that pass no scope keep the explicit-global behaviour.
  """
  def find_referencing_docs(doc_id, dataset, opts \\ []) do
    pub_id = DraftId.published_id(doc_id)
    schemas = Content.list_schemas(dataset, opts)

    # Find all schema fields that are references
    ref_fields =
      for schema <- schemas,
          field <- schema.fields,
          field["type"] == "reference",
          do: {schema.name, field["name"]}

    # Search each type for docs that reference this ID. The predicate
    # (`content->>field == pub_id`) is pushed into SQL via the `:filter_map`
    # eq op so the DB returns ONLY the referencing rows — was a full
    # load-all-of-type per reference field followed by an in-memory
    # Enum.filter (barkpark-sji2). Scope opts (workspace/project/dataset) stay
    # threaded as before. limit: 1000 so a high fan-in reference is not
    # truncated by the default 100-row cap. A caller needing EVERY referencer
    # past 1000 (the unpublish/delete disconnect) pages the scan —
    # `disconnect_references/3` drains it batch-by-batch until empty.
    #
    # BOTH value shapes are scanned (task-37ee0fed8f9b0de1): a bare id matches
    # `content->>field`, a `{"_ref": id}` object matches `content->field->>_ref`.
    # Which shape is canonical is an open owner ruling; until then every reader
    # of a reference sees both, so the guard and the disconnect miss neither.
    Enum.flat_map(ref_fields, fn {type_name, field_name} ->
      field_name
      |> ref_paths(opts)
      |> Enum.flat_map(fn path ->
        ref_opts =
          opts
          |> Keyword.delete(:bare_only)
          |> Keyword.put(:perspective, :raw)
          |> Keyword.put(:filter_map, %{path => pub_id})
          |> Keyword.put_new(:limit, 1000)

        Content.list_documents(type_name, dataset, ref_opts)
      end)
      |> Enum.uniq_by(& &1.doc_id)
      |> Enum.map(fn doc ->
        %{doc_id: doc.doc_id, type: type_name, title: doc.title, field: field_name}
      end)
    end)
  end

  @doc """
  Batched sibling of `find_referencing_docs/3` (task-6b5e4b3e572d38c9): the
  SAME bare-id/`._ref` referencer scan, but for a WHOLE SET of ids in ONE
  pass -- one query per `(type, reference field, shape)`, same count as a
  SINGLE call, instead of that count MULTIPLIED by `length(doc_ids)`.

  Returns `%{published_id => [%{doc_id:, type:, title:, field:}]}` keyed by
  the id each referencer actually points at (the batched WHERE only proves
  "this row matches ONE of the ids", never which one, so each matching
  row's own stored value is re-read in Elixir to attribute it -- cheap,
  since the SQL filter already narrowed the row set to genuine matches).

  Callers that pass no scope keep the explicit-global behaviour, same as
  `find_referencing_docs/3`.
  """
  @spec find_referencing_docs_for_ids([String.t()], String.t(), keyword()) :: %{
          optional(String.t()) => [
            %{doc_id: String.t(), type: String.t(), title: term(), field: String.t()}
          ]
        }
  def find_referencing_docs_for_ids(doc_ids, dataset, opts \\ []) when is_list(doc_ids) do
    pub_ids = doc_ids |> Enum.map(&DraftId.published_id/1) |> Enum.uniq()
    schemas = Content.list_schemas(dataset, opts)

    ref_fields =
      for schema <- schemas,
          field <- schema.fields,
          field["type"] == "reference",
          do: {schema.name, field["name"]}

    Enum.reduce(ref_fields, %{}, fn {type_name, field_name}, acc ->
      field_name
      |> ref_paths(opts)
      |> Enum.reduce(acc, fn path, acc2 ->
        ref_opts =
          opts
          |> Keyword.delete(:bare_only)
          |> Keyword.put(:perspective, :raw)
          |> Keyword.put(:filter_map, %{path => %{"in" => pub_ids}})
          |> Keyword.put_new(:limit, 1000)

        type_name
        |> Content.list_documents(dataset, ref_opts)
        |> Enum.reduce(acc2, fn doc, acc3 ->
          case matched_target(doc.content, path, pub_ids) do
            nil ->
              acc3

            target ->
              entry = %{doc_id: doc.doc_id, type: type_name, title: doc.title, field: field_name}
              Map.update(acc3, target, [entry], &[entry | &1])
          end
        end)
      end)
    end)
  end

  # The value shapes a referencer scan matches in one reference field: the bare
  # id and the `{"_ref": id}` object. `bare_only: true` keeps the bare id only,
  # for `ReferenceIntegrity`: its own scan reads every `_ref` object and skips
  # `_weak: true` ones, which this `._ref` path cannot see.
  defp ref_paths(field_name, opts) do
    if Keyword.get(opts, :bare_only, false),
      do: [field_name],
      else: [field_name, field_name <> "._ref"]
  end

  # Re-reads the stored value AT `path` from the already-fetched `content` map
  # to learn WHICH of `pub_ids` this row's own batched-query match was for --
  # the WHERE clause (`= ANY(pub_ids)`) proves membership, not identity.
  defp matched_target(content, path, pub_ids) do
    value = get_in(content, String.split(path, "."))
    if is_binary(value) and value in pub_ids, do: value, else: nil
  end

  @doc """
  The target id a stored reference VALUE points at, or `nil`.

  A reference is stored either as a bare id string (what Studio writes) or as a
  Sanity-style `%{"_ref" => id}` object (what the SDK, the starters and
  `?expand` use). Which shape is canonical is an open owner ruling
  (task-37ee0fed8f9b0de1); this reader accepts both so edge extraction, the
  referencer scan and the disconnect strip agree with `?expand`. It never
  changes what is stored.
  """
  @spec reference_target(term()) :: String.t() | nil
  def reference_target(value) when is_binary(value) and value != "", do: value
  def reference_target(%{"_ref" => ref}) when is_binary(ref) and ref != "", do: ref
  def reference_target(_), do: nil

  @doc """
  Remove all references to a document ID from other documents.

  `opts` may carry `:workspace_id` / `:project_id` — threaded into both the
  referencing-doc scan and the per-doc read so the disconnect stays inside the
  tenant boundary (barkpark-af50).

  Find sources through the inbound edge index and stored content. The stored
  rows include drafts and writes that the edge projector has yet to index.
  Clear matching references and media values in declared fields, including
  nested fields and arrays. In rich text, remove matching media, reference
  objects, and marks, and keep the text of matching wikilinks.

  `opts[:source_guard]`, when given, is `fun(type, doc_id) -> boolean` — may the
  caller write that referencing document? If any referencer fails it, nothing is
  stripped and the call returns `{:error, {:outside_write_grant, [{doc_id, type}]}}`.
  A failed rewrite rolls back the disconnect and returns its error.
  """
  def disconnect_references(doc_id, dataset, opts \\ []),
    do: Door.admit!(fn -> admitted_disconnect_references(doc_id, dataset, opts) end)

  # C083: the referencer strip is a door; it runs before the Lifecycle door in the
  # Studio delete and unpublish handlers, so a hold must refuse it on its own.
  defp admitted_disconnect_references(doc_id, dataset, opts) do
    {source_guard, opts} = Keyword.pop(opts, :source_guard)
    pub_id = DraftId.published_id(doc_id)
    sources = indexed_and_structural_sources(pub_id, dataset, opts)

    # `:source_guard` (r4a Q8): `fun(type, doc_id) -> boolean`, true when the
    # caller may WRITE that referencing document. A grant-graded Studio socket
    # passes one, because its write gate checked only the target, not the
    # documents a disconnect rewrites. Refuse as a whole BEFORE any write when a
    # referencer is outside it — a partial strip would leave the caller's delete
    # with dangling references it cannot see.
    with :ok <- live_referencers_allowed(sources, doc_id, pub_id, dataset, opts),
         :ok <- writable_references(sources, doc_id, pub_id, dataset, opts) do
      case denied_sources(source_guard, sources, doc_id, pub_id, dataset, opts) do
        [] -> strip_all_referencers(sources, doc_id, pub_id, dataset, opts, source_guard)
        denied -> {:error, {:outside_write_grant, denied}}
      end
    end
  end

  # A disconnect rewrites OTHER documents in place, published ones included.
  # A draft-only seat (`contributor`) may not change a live row, so the whole
  # disconnect is refused before any write when one referencer is live
  # (task-348a4fbe24feede6). Anyone else skips the probe entirely.
  defp live_referencers_allowed(sources, doc_id, pub_id, dataset, opts) do
    case Barkpark.Content.LiveWriteGate.check_seat(opts) do
      :ok ->
        :ok

      refused ->
        sources
        |> referencing_sources(doc_id, pub_id, dataset, opts)
        |> Enum.any?(fn {id, _type} -> Barkpark.Content.LiveWriteGate.live_row?(id) end)
        |> if(do: refused, else: :ok)
    end
  end

  defp writable_references(sources, doc_id, pub_id, dataset, opts) do
    if opts[:desk_field_locks] do
      sources
      |> referencing_sources(doc_id, pub_id, dataset, opts)
      |> Enum.reduce_while(:ok, fn {id, type}, :ok ->
        check =
          with {:ok, doc} <- Content.get_document(id, type, dataset, opts),
               {:ok, schema} <- doc_scoped_schema(doc, type, dataset) do
            updated = strip_document_references(doc.content, schema.fields, pub_id)

            Barkpark.Content.ReadOnlyFields.check_desk(
              type,
              doc,
              %{"content" => updated},
              dataset,
              opts
            )
          end

        case check do
          {:error, {:read_only_fields, _}} = error -> {:halt, error}
          _ -> {:cont, :ok}
        end
      end)
    else
      :ok
    end
  end

  defp denied_sources(nil, _sources, _doc_id, _pub_id, _dataset, _opts), do: []

  defp denied_sources(guard, sources, doc_id, pub_id, dataset, opts) when is_function(guard, 2) do
    sources
    |> referencing_sources(doc_id, pub_id, dataset, opts)
    |> Enum.reject(fn {id, type} -> guard.(type, id) end)
  end

  defp indexed_and_structural_sources(pub_id, dataset, opts) do
    indexed =
      Barkpark.Content.Graph.reverse_referencers(pub_id, [dataset: dataset] ++ opts)
      |> Enum.map(fn ref -> {ref.from_doc_id, ref.type} end)

    # Check each indexed source's sibling too. The projector indexes one
    # version, and the SQL probe covers the common wikilink spellings.
    twins =
      Enum.map(indexed, fn {id, type} ->
        twin = if DraftId.draft?(id), do: DraftId.published_id(id), else: DraftId.draft_id(id)
        {twin, type}
      end)

    candidates = Query.structural_reference_candidates(pub_id, dataset, opts) ++ twins

    matching =
      for {id, type} <- Enum.uniq(candidates),
          {:ok, doc} <- [Content.get_document(id, type, dataset, opts)],
          {:ok, schema} <- [doc_scoped_schema(doc, type, dataset)],
          content = doc.content || %{},
          strip_document_references(content, schema.fields, pub_id) != content,
          do: {id, type}

    Enum.uniq(indexed ++ matching)
  end

  defp referencing_sources(sources, doc_id, pub_id, dataset, opts) do
    scalar_refs =
      doc_id |> find_referencing_docs(dataset, opts) |> Enum.map(&{&1.doc_id, &1.type})

    (sources ++ scalar_refs ++ find_array_referencing_docs(pub_id, dataset, opts))
    |> Enum.reject(fn {id, type} -> is_nil(id) or is_nil(type) end)
    |> Enum.uniq()
  end

  @doc """
  The documents that reference `doc_id`, each with the fields that hold the
  reference — what `disconnect_references/3` would rewrite
  (task-0bc05ce5cdefd8dc). Read before the disconnect so the HTTP door can say
  which documents and fields changed. The scalar scan shares
  `find_referencing_docs/3`'s 1,000-row cap.
  """
  @spec referencing_fields(String.t(), String.t(), keyword()) :: [
          %{id: String.t(), type: String.t(), fields: [String.t()]}
        ]
  def referencing_fields(doc_id, dataset, opts \\ []) do
    pub_id = DraftId.published_id(doc_id)
    sources = indexed_and_structural_sources(pub_id, dataset, opts)

    for {id, type} <- referencing_sources(sources, doc_id, pub_id, dataset, opts),
        {:ok, doc} <- [Content.get_document(id, type, dataset, opts)],
        {:ok, schema} <- [doc_scoped_schema(doc, type, dataset)],
        content = doc.content || %{},
        updated = strip_document_references(content, schema.fields, pub_id),
        fields = changed_fields(content, updated, schema.fields),
        fields != [] do
      %{id: id, type: type, fields: fields}
    end
  end

  defp changed_fields(content, updated, schema_fields) do
    declared = Enum.map(schema_fields, & &1["name"])

    fields =
      for name <- Enum.uniq(declared ++ ~w(blocks body)),
          content[name] !== updated[name],
          do: name

    # The body projection and canonical blocks can carry the same wikilink.
    if "body" in fields and "blocks" not in declared,
      do: List.delete(fields, "blocks"),
      else: fields
  end

  defp strip_all_referencers(sources, doc_id, pub_id, dataset, opts, source_guard) do
    opts = if source_guard, do: Keyword.put(opts, :source_guard, source_guard), else: opts

    # The indexed pass and both fallback scans commit together. A refusal
    # discovered on a locked row rolls back earlier rewrites and their events.
    Broadcast.with_deferred_queue(fn ->
      Repo.transaction(fn ->
        with :ok <- disconnect_sources(sources, pub_id, dataset, opts),
             :ok <- drain_scalar_referencers(doc_id, pub_id, dataset, opts, MapSet.new()),
             :ok <- drain_array_referencers(pub_id, dataset, opts, MapSet.new()) do
          :ok
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end)
    |> case do
      {:ok, :ok} -> :ok
      {:error, _} = error -> error
    end
  end

  defp disconnect_sources(sources, pub_id, dataset, opts) do
    Enum.reduce_while(sources, :ok, fn {id, type}, :ok ->
      case disconnect_one_source(id, type, pub_id, dataset, opts) do
        {:ok, _} -> {:cont, :ok}
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp drain_array_referencers(pub_id, dataset, opts, attempted) do
    fresh =
      pub_id
      |> find_array_referencing_docs(dataset, opts)
      |> Enum.reject(fn key -> MapSet.member?(attempted, key) end)

    case fresh do
      [] ->
        :ok

      _ ->
        with :ok <- disconnect_sources(fresh, pub_id, dataset, opts) do
          drain_array_referencers(
            pub_id,
            dataset,
            opts,
            Enum.reduce(fresh, attempted, &MapSet.put(&2, &1))
          )
        end
    end
  end

  # `{doc_id, type}` of every stored row (draft or published) holding `pub_id`
  # in an arrayOf-of-reference field, under the caller's scope.
  defp find_array_referencing_docs(pub_id, dataset, opts) do
    for schema <- Content.list_schemas(dataset, opts),
        field <- schema.fields || [],
        reference_array?(field),
        doc <-
          Barkpark.Content.Query.list_array_reference_holders(
            schema.name,
            dataset,
            field["name"],
            pub_id,
            opts
          ),
        uniq: true,
        do: {doc.doc_id, schema.name}
  end

  # An arrayOf whose element is a reference. `of` is a map, or — Sanity's
  # shape — a list of element types; `get_in/2` on the list raised, so a schema
  # declared that way crashed every disconnect (and the unpublish guard).
  defp reference_array?(%{"of" => %{"type" => "reference"}}), do: true

  defp reference_array?(%{"of" => of}) when is_list(of),
    do: Enum.any?(of, &match?(%{"type" => "reference"}, &1))

  defp reference_array?(_field), do: false

  # Repeatedly scan + disconnect scalar referencers until none remain. Bounded:
  # `attempted` tracks every {doc_id, type} we have already tried to strip, and
  # each iteration only processes FRESH sources, so the loop makes strict
  # progress and terminates even if a source is genuinely non-strippable (e.g.
  # unreadable under the caller's lens — the same rows the previous
  # single-pass code also left untouched), rather than spinning forever.
  defp drain_scalar_referencers(doc_id, pub_id, dataset, opts, attempted) do
    fresh =
      find_referencing_docs(doc_id, dataset, opts)
      |> Enum.map(fn ref -> {ref.doc_id, ref.type} end)
      |> Enum.reject(fn {ref_doc_id, type} -> is_nil(ref_doc_id) or is_nil(type) end)
      |> Enum.uniq()
      |> Enum.reject(fn key -> MapSet.member?(attempted, key) end)

    case fresh do
      [] ->
        :ok

      _ ->
        with :ok <- disconnect_sources(fresh, pub_id, dataset, opts) do
          drain_scalar_referencers(
            doc_id,
            pub_id,
            dataset,
            opts,
            Enum.reduce(fresh, attempted, &MapSet.put(&2, &1))
          )
        end
    end
  end

  defp disconnect_one_source(ref_doc_id, type, target_pub_id, dataset, opts) do
    {source_guard, opts} = Keyword.pop(opts, :source_guard)

    with true <- is_nil(source_guard) or source_guard.(type, ref_doc_id),
         {:ok, source} <- Content.get_document(ref_doc_id, type, dataset, opts),
         {:ok, schema} <- doc_scoped_schema(source, type, dataset) do
      # The transaction holds this row until every referrer has been processed.
      case Repo.one(from d in Document, where: d.id == ^source.id, lock: "FOR UPDATE") do
        %Document{} = doc -> rewrite_source(doc, schema.fields, target_pub_id, dataset, opts)
        nil -> :ok
      end
    else
      false -> {:error, {:outside_write_grant, [{ref_doc_id, type}]}}
      {:error, :not_found} -> :ok
      {:error, _} = error -> error
    end
  end

  defp rewrite_source(doc, fields, target_pub_id, dataset, opts) do
    content = doc.content || %{}
    scope = [workspace_id: doc.workspace_id || :shared_only, project_id: doc.project_id]
    render_opts = Labels.paper_render_opts(dataset, content["style"], scope)
    updated = strip_document_references(content, fields, target_pub_id, render_opts)

    if updated == content do
      {:ok, doc}
    else
      attrs = %{"content" => updated, "rev" => Writer.generate_rev()}

      with :ok <- Barkpark.Content.ReadOnlyFields.check_desk(doc.type, doc, attrs, dataset, opts) do
        doc
        |> Document.changeset(attrs)
        |> Repo.update()
        |> Broadcast.tap_broadcast(dataset, doc.type, "update", doc.rev)
      end
    end
  end

  # The source document's own scope, then its workspace, then the shared
  # global layer; a document with no scope keeps the historical global read.
  defp doc_scoped_schema(%Document{workspace_id: ws, project_id: proj}, type, dataset) do
    case Enum.reject([workspace_id: ws, project_id: proj], fn {_k, v} -> is_nil(v) end) do
      [] ->
        Content.get_schema(type, dataset)

      scope ->
        case Content.resolve_schema(type, dataset, scope) do
          {:ok, schema} -> {:ok, schema}
          :error -> {:error, :not_found}
        end
    end
  end

  defp strip_document_references(content, fields, target, render_opts \\ nil) do
    content = content || %{}
    declared = Map.new(fields, &{&1["name"], &1})

    # PortableDoc also stores a canonical block list and a body projection on
    # types whose schemas omit both fields, including papers.
    reserved =
      for name <- ~w(blocks body), not Map.has_key?(declared, name) do
        %{"name" => name, "type" => "richText"}
      end

    content
    |> strip_bound_references(declared, target, render_opts)
    |> strip_reference_fields(fields ++ reserved, target, render_opts)
    |> refresh_body_html(content, render_opts)
  end

  defp strip_bound_references(%{"blocks" => blocks} = content, fields, target, opts)
       when is_list(blocks) and not is_map_key(fields, "blocks") do
    updated =
      Enum.map(blocks, fn
        %{"fieldName" => name, "value" => _} = block when is_map_key(fields, name) ->
          value = Projection.projected_value(block)

          case strip_reference_value(value, fields[name], target, opts) do
            :remove -> Map.delete(block, "value")
            ^value -> block
            rewritten -> Map.put(block, "value", rewritten)
          end

        block ->
          block
      end)

    %{content | "blocks" => updated}
  end

  defp strip_bound_references(content, _fields, _target, _opts), do: content

  defp strip_reference_fields(content, fields, target, opts) do
    Enum.reduce(fields, content, fn %{"name" => name} = field, acc ->
      case Map.fetch(acc, name) do
        {:ok, value} ->
          case strip_reference_value(value, field, target, opts) do
            :remove -> Map.delete(acc, name)
            rewritten -> Map.put(acc, name, rewritten)
          end

        :error ->
          acc
      end
    end)
  end

  defp strip_reference_value(value, %{"type" => "reference"}, target, _opts) do
    if targets?(value, target), do: :remove, else: value
  end

  defp strip_reference_value(%{} = value, %{"type" => type} = field, target, opts)
       when type in ["image", "file"] do
    case value do
      %{"asset" => %{"_ref" => _} = asset} ->
        if targets?(asset, target),
          do: :remove,
          else: strip_reference_fields(value, field["fields"] || [], target, opts)

      _ ->
        strip_reference_fields(value, field["fields"] || [], target, opts)
    end
  end

  defp strip_reference_value(%{} = value, %{"type" => type} = field, target, opts)
       when type in ["object", "composite"] do
    strip_reference_fields(value, field["fields"] || [], target, opts)
  end

  defp strip_reference_value(items, %{"type" => "arrayOf", "of" => of}, target, opts)
       when is_list(items) do
    Enum.flat_map(items, fn item ->
      case strip_reference_value(item, array_member(item, of), target, opts) do
        :remove -> []
        rewritten -> [rewritten]
      end
    end)
  end

  defp strip_reference_value(
         %{"blocks" => blocks} = value,
         %{"type" => "richText"} = field,
         target,
         opts
       )
       when is_list(blocks) do
    updated = strip_rich_blocks(blocks, field, target, opts)

    if opts && updated != blocks && Map.has_key?(value, "html"),
      do: Map.merge(value, Projection.project_body(updated, opts)),
      else: %{value | "blocks" => updated}
  end

  defp strip_reference_value(blocks, %{"type" => "richText"} = field, target, opts)
       when is_list(blocks),
       do: strip_rich_blocks(blocks, field, target, opts)

  defp strip_reference_value(value, _field, _target, _opts), do: value

  defp array_member(_item, %{} = member), do: member

  defp array_member(item, members) when is_list(members) do
    name = if is_map(item), do: item["_type"]
    Forms.member_for(members, name) || untyped_array_member(item, members)
  end

  defp array_member(_item, _of), do: nil

  # Legacy media and reference members can be stored without a discriminator.
  defp untyped_array_member(%{"asset" => %{"_ref" => _}}, members),
    do: Enum.find(members, &(&1["type"] in ["image", "file"]))

  defp untyped_array_member(_item, members),
    do: Enum.find(members, &(&1["type"] == "reference"))

  defp strip_rich_blocks(blocks, field, target, opts) do
    context = %{
      field: field,
      objects: Validation.object_block_types(field),
      target: target,
      opts: opts
    }

    strip_rich_nodes(blocks, context, fn block, label ->
      [Map.merge(Map.take(block, ["id"]), %{"type" => "paragraph", "content" => label})]
    end)
  end

  defp strip_rich_node(%{} = node, %{target: target} = context) do
    if targets?(node, target) or rich_media_target?(node, target) do
      :remove
    else
      fields = object_block_fields(node, context.objects, context.field)

      node
      |> strip_reference_fields(fields, target, context.opts)
      |> strip_mark_defs(target)
      |> Enum.reduce(%{}, fn
        {"marks", marks}, acc when is_list(marks) ->
          Map.put(acc, "marks", Enum.reject(marks, &reference_mark?(&1, target)))

        {key, value}, acc ->
          case strip_rich_node(value, context) do
            :remove -> acc
            rewritten -> Map.put(acc, key, rewritten)
          end
      end)
    end
  end

  defp strip_rich_node(nodes, context) when is_list(nodes),
    do: strip_rich_nodes(nodes, context, fn _node, label -> label end)

  defp strip_rich_node(value, _context), do: value

  defp strip_rich_nodes(nodes, context, unwrap) do
    Enum.flat_map(nodes, fn node ->
      if wikilink_to?(node, context.target) do
        unwrap.(node, wikilink_label(node, context))
      else
        case strip_rich_node(node, context) do
          :remove -> []
          rewritten -> [rewritten]
        end
      end
    end)
  end

  defp rich_media_target?(%{"asset" => %{"_ref" => _} = asset} = node, target),
    do: (node["_type"] || node["type"]) in ["image", "file"] and targets?(asset, target)

  defp rich_media_target?(_node, _target), do: false

  defp wikilink_to?(%{"type" => "wikilink"} = node, target),
    do: targets?(wikilink_target(node), target)

  defp wikilink_to?(_node, _target), do: false

  defp strip_mark_defs(%{"markDefs" => defs} = block, target) when is_list(defs) do
    Enum.reduce(defs, block, fn
      %{"_key" => key} = definition, acc ->
        if reference_mark?(definition, target),
          do: hd(PortableText.drop_def([acc], key)),
          else: acc

      _, acc ->
        acc
    end)
  end

  defp strip_mark_defs(block, _target), do: block

  defp reference_mark?(%{} = mark, target) do
    mark
    |> BodyWalk.collect(&structural_ref_targets/1)
    |> Enum.any?(&targets?(&1, target))
  end

  defp reference_mark?(_, _target), do: false

  defp wikilink_label(%{"children" => [_ | _] = children}, context),
    do: strip_rich_node(children, context)

  defp wikilink_label(%{"content" => [_ | _] = content}, context),
    do: strip_rich_node(content, context)

  defp wikilink_label(node, _context) do
    attrs = wikilink_attrs(node)
    label = Enum.find([attrs["alias"], attrs["target"]], &nonempty_string?/1)
    if label, do: [%{"type" => "text", "value" => label}], else: []
  end

  defp wikilink_target(node) do
    attrs = wikilink_attrs(node)
    Enum.find([attrs["docId"], attrs["doc_id"], attrs["target"]], &nonempty_string?/1)
  end

  defp wikilink_attrs(%{"attrs" => %{} = attrs}), do: attrs
  defp wikilink_attrs(node), do: node

  defp nonempty_string?(value), do: is_binary(value) and value != ""

  defp refresh_body_html(%{"body_html" => _} = content, original, opts) when is_map(opts) do
    blocks = Projection.read_blocks(content)

    if is_list(blocks) and blocks != Projection.read_blocks(original) do
      content
      |> Map.put("body_html", Render.render_blocks(blocks, opts))
      |> Map.put("body_html_sv", Render.body_html_render_version())
    else
      content
    end
  end

  defp refresh_body_html(content, _original, _opts), do: content

  # Either stored shape (bare id or `{"_ref": id}`) pointing at the target.
  defp targets?(value, target_pub_id) do
    case reference_target(value) do
      nil -> false
      ref -> DraftId.published_id(ref) == target_pub_id
    end
  end

  # ── Content graph edges (reference-field extraction + CRUD) ─────────────────
  #
  # extract_edges/2 walks a document's schema reference fields (scalar AND
  # arrayOf-of-reference) and emits one raw edge per target. from_id/to_id are
  # ALWAYS published-coalesced (published_id/1) so keys are publish-stable and a
  # draft is never a from_id. Dangling is computed here at READ time — there is
  # no dangling column (the to_id FK makes a dangling edge unstorable; see
  # `Barkpark.Content.Edge` moduledoc). The closest live precedents are the
  # scalar-only find_referencing_docs/3 and the untyped reference_title/4.

  @doc """
  Extract the outbound reference-field edges of a document.

  For the doc's schema (`list_schemas/2` → matched by `doc.type`) enumerate
  BOTH:

    * scalar fields where `f["type"] == "reference"` — value is
      `doc.content[field]`, refType `f["refType"]` (MAY be nil); and
    * arrayOf fields where `get_in(f, ["of", "type"]) == "reference"` — value is
      `List.wrap(doc.content[field])` (one edge per element), refType
      `get_in(f, ["of", "refType"])` (MAY be nil).

  Each raw target value becomes one edge map with `from_id` =
  `published_id(doc.doc_id)`, `to_id` = `published_id(target)`. `dangling` is
  resolved per target via `resolve_target_existence/4` (typed `get_document/4`
  when refType is a non-empty binary; type-agnostic `Repo.exists?` when refType
  is nil/empty — NEVER `get_document` with a nil type, which would short-circuit
  to `:not_found` and false-flag every untyped ref). Resolution runs under the
  `:published` lens (mirrors anonymous reads); a target whose published twin
  does not yet exist is reported dangling.

  Pure of plugins — reads only core schema reference fields, so it still emits
  core edges with `Application.put_env(:barkpark, :plugins, [])` (fresh-install
  invariant). Resolves EACH target → O(edges) DB round-trips; the Phase-3
  projector runs it off the request path.

  ## `dangling: :skip` — the OPT-IN escape from O(edges) round-trips

  Dangling resolution is ONE un-batched DB round-trip per reference value per
  document. `/v1/graph`'s corpus derivation discards the boolean entirely (it
  maps raw edges to `%{from_id, to_id, kind, weight, plugin_source}`), so on a
  4096-document corpus it paid ~1,300 serial queries — and held a pool
  connection for all of them — to produce a value nobody read. A caller that
  does not read `dangling` passes `dangling: :skip`; the edge then carries
  `dangling: nil`, meaning NOT COMPUTED (never "not dangling"), and no
  existence query is issued.

  The DEFAULT is `:resolve` and is unchanged — `Graph.dangling/1` (the
  `/v1/graph/dangling` report), `EdgeProjector` and `corpus_edges/3` all read
  through the default and must keep resolving. A default flip here would
  silently EMPTY the dangling report, since it filters on `& &1.dangling` and
  `nil` is falsy.

  Returns `[%{from_id, to_id, kind, field, refType, dangling}]`. `kind` is the
  source reference field's NAME (e.g. `"dependencies"`, `"intentions"`,
  `"related"`) so distinct reference fields become distinct edge kinds in
  /v1/graph; plugin-projected kinds (Phase 3) arrive via the registry
  collector, not this function.
  """
  @spec extract_edges(map() | Document.t(), keyword()) :: [
          %{
            from_id: String.t(),
            to_id: String.t(),
            kind: String.t(),
            field: String.t(),
            refType: String.t() | nil,
            dangling: boolean() | nil
          }
        ]
  def extract_edges(doc, opts \\ []) do
    doc_id = Map.get(doc, :doc_id) || Map.get(doc, "doc_id")
    type = Map.get(doc, :type) || Map.get(doc, "type")
    dataset = Map.get(doc, :dataset) || Map.get(doc, "dataset")
    content = Map.get(doc, :content) || Map.get(doc, "content") || %{}

    from_id = DraftId.published_id(doc_id)

    # `:schemas` is a caller-supplied PREFETCH of this dataset's schema list —
    # the exact value `Content.list_schemas(dataset, opts)` would return. It
    # exists because this function is called once PER DOCUMENT while the schema
    # list is invariant across the whole fold: a 4096-document corpus issued
    # 4096 identical schema queries (the dominant cost in the /v1/graph
    # derivation — measured live: a 34s first paint on the flagship demo).
    # Absent, the read happens exactly as before, so every existing caller keeps
    # its semantics; `corpus_edges/3` supplies it.
    schema =
      opts
      |> Keyword.get_lazy(:schemas, fn -> Content.list_schemas(dataset, opts) end)
      |> Enum.find(fn s -> s.name == type end)

    # `:dangling` is the OPT-IN round-trip escape (see the `dangling: :skip`
    # section of this function's doc). DEFAULT `:resolve` — every existing
    # caller keeps its per-target existence query and its boolean.
    dangling_mode = Keyword.get(opts, :dangling, :resolve)

    case schema do
      nil ->
        []

      %SchemaDefinition{fields: fields} = schema ->
        fields
        |> readable_fields(schema, Keyword.fetch(opts, :visible_to))
        |> Enum.flat_map(fn field -> extract_field_edges(field, content) end)
        |> Enum.map(fn {raw_target, field_name, ref_type} ->
          to_id = DraftId.published_id(raw_target)

          dangling =
            case dangling_mode do
              :skip -> nil
              _ -> not resolve_target_existence(to_id, ref_type, dataset, opts)
            end

          %{
            from_id: from_id,
            to_id: to_id,
            # kind IS the source reference field's name (graph-edge-seam): a
            # `dependencies` ref → kind "dependencies", `intentions` → "intentions",
            # `related` → "related". This makes distinct reference fields distinct
            # edge kinds in /v1/graph (bp-graph.js colours by kind) WITHOUT a
            # via_field column or API change — the kind column already surfaces.
            # Was the generic "references" for every field. Plugin-projected kinds
            # (Phase 3) arrive via the registry collector, not this function.
            kind: field_name,
            field: field_name,
            refType: ref_type,
            dangling: dangling
          }
        end)
    end
  end

  # ── `"refTypeTolerant" => true` — a declared refType that does NOT gate
  # dangling.
  #
  # `refType` does two jobs at once: it tells `expand.ex` / the Studio typeahead
  # which type to offer, and it picks the TYPED arm of
  # `resolve_target_existence/4` (a `get_document(to_id, refType, …)`), so a
  # target of any OTHER type is reported dangling even though the document
  # exists. The task schema's `parent_id` is the measured case: it declares
  # `refType: "task"` and is legitimately used to hang a task off a PAPER as an
  # epic anchor. On the live corpus (2026-09-18) `GET /v1/graph/dangling`
  # returned 54 rows with `via_field: "parent_id"` over 11 distinct targets,
  # every one of them an existing document of another type.
  #
  # A field may therefore declare `"refTypeTolerant" => true`: the refType is
  # kept for expand/typeahead, but the emitted edge carries `ref_type = nil`, so
  # BOTH resolution paths — the per-target `resolve_target_existence/4` and the
  # batched `resolvable_targets/3` — take their type-AGNOSTIC arm and the edge
  # resolves against any published document with that id. Absent or false,
  # nothing changes.
  #
  # ── WHAT THE TYPE-AGNOSTIC ARM NARROWS BY (task-8f5938e3ba4d98c7) ────────
  #
  # RETRACTED, and named here so the claim cannot come back: this comment used
  # to end “The two arms share the `:published` lens, so the gap-#2 contract (a
  # typed and an untyped ref to the same target never disagree) is unaffected.”
  # The lens half was true and the CONCLUSION was false. The typed arm
  # (`Content.Query.resolvable_doc_ids/4`) stacks FOUR clauses — dataset,
  # workspace-or-global, `maybe_scope_to_owner/4`, `maybe_scope_to_grants/2` —
  # and the type-agnostic arm ran only the first two. So a `refTypeTolerant`
  # field, or any wikilink carrying no refType, resolved an `owner_scoped` row
  # belonging to ANOTHER user, and a grant-scoped caller's untyped ref resolved
  # outside its grant ladder: the two arms disagreed for exactly the caller
  # kinds the clamps exist for. Latent on today's routes only because the sole
  # HTTP door to this pipeline is bearer-only and every bearer is the
  # `:api_token` principal `Scope.scope_to_owner/2` deliberately exempts — an
  # accident of routing, not a property of this code.
  #
  # `untyped_present_ids/3` now applies BOTH clamps, and the per-target fallback
  # clause of `resolve_target_existence/4` DELEGATES to `untyped_resolvable/3`,
  # so the two type-agnostic paths are one implementation and cannot drift by
  # editing one of them:
  #
  #   * GRANTS — `maybe_scope_to_grants/2` verbatim. It is type-independent, and
  #     a no-op unless `opts[:grant_scoped]` is set, so a member / token /
  #     anonymous read stays byte-identical.
  #   * OWNERSHIP — the untyped arm has no `type` to hand
  #     `Content.owner_scoped?/3`, so the clamp is decided per CANDIDATE ROW: the
  #     candidates' distinct types are split on `Content.owner_scoped?/3` (the
  #     same predicate `maybe_scope_to_owner/4` gates on — `get_schema/3`, which
  #     applies no grant narrowing of its own, so a grantee cannot make a type
  #     look un-owner_scoped), rows of open types are kept as read, and rows of
  #     owner_scoped types are RE-READ through `Scope.scope_to_owner/2` — the
  #     canonical clause, never a local copy of its decision table. A nil
  #     caller_context therefore fails CLOSED here exactly as it does typed.
  #
  # Pinned by `test/barkpark/content/edges_untyped_arm_parity_test.exs`, which
  # asserts the gap-#2 contract DIRECTLY: for one caller and one target, the
  # typed arm and the type-agnostic arm return the same visibility.
  defp dangling_ref_type(field) do
    if field["refTypeTolerant"] == true, do: nil, else: field["refType"]
  end

  # `:visible_to` — a `%CallerContext{}` — narrows the walk to the reference
  # fields that caller may READ (task-855e091e60d5c008). An edge's `kind` IS the source
  # field's name and its target IS the field's value, so an edge over a field
  # declared `private` / `owner_only` / `readable_by` told a public-read
  # `/v1/graph` caller (and the anonymous `/finder`) what `/v1/data/doc` redacts
  # from the same document. Same predicate as the filter/order gate
  # (`Envelope.field_readable?/3`). ABSENT ⇒ every field: the EdgeProjector
  # stores the full graph for internal reads and passes no caller.
  defp readable_fields(fields, _schema, :error), do: fields

  defp readable_fields(fields, schema, {:ok, ctx}) do
    Enum.filter(fields, fn field ->
      Barkpark.Content.Envelope.field_readable?(schema, field["name"] || "", ctx)
    end)
  end

  # Scalar reference field → at most one {raw_target, field_name, ref_type}.
  defp extract_field_edges(%{"type" => "reference"} = field, content) do
    field_name = field["name"]
    ref_type = dangling_ref_type(field)

    case reference_target(Map.get(content, field_name)) do
      nil -> []
      target -> [{target, field_name, ref_type}]
    end
  end

  # arrayOf-of-reference field → one entry per non-blank element, bare id (the
  # task.attachments shape) or `{"_ref": id}` object alike.
  defp extract_field_edges(
         %{"type" => "arrayOf", "of" => %{"type" => "reference"} = of} = field,
         content
       ) do
    field_name = field["name"]
    # Tolerance may be declared on the arrayOf wrapper or on its `of` leaf.
    ref_type =
      if field["refTypeTolerant"] == true,
        do: dangling_ref_type(Map.put(of, "refTypeTolerant", true)),
        else: dangling_ref_type(of)

    content
    |> Map.get(field_name)
    |> List.wrap()
    |> Enum.flat_map(fn v -> List.wrap(reference_target(v)) end)
    |> Enum.map(fn value -> {value, field_name, ref_type} end)
  end

  # richText field → every STRUCTURAL reference inside its block tree
  # (task-e13285602dccceca, ruled: a markDef/annotation, inline object, or
  # custom object block carrying a `_ref` — self-describing, no schema
  # needed — OR a declared reference-typed field inside a custom object
  # block's OWN schema, which may store a bare string id (the field's type
  # tells us, `_ref` does not) — PLUS a wikilink resolving to a doc id. NOT
  # a plain URL link: nothing here ever reads `"href"`.
  #
  # `BlockOps.field_blocks/1` resolves EITHER live shape a richText value
  # holds (a bare list, or the block-editor's `%{"blocks", "html"}` wrapper
  # — task-839f9bebf5628c03/#22575/#22576) before the walk ever starts, so
  # this clause does not need its own shape test. `BodyWalk.collect/2` is
  # the shared deep walker (wire §7.3) — generic over maps/lists, so it
  # does not care about shape EITHER; it just needs the blocks `field_blocks/1`
  # already found.
  defp extract_field_edges(%{"type" => "richText", "name" => field_name} = field, content)
       when is_binary(field_name) do
    objects = Validation.object_block_types(field)

    content
    |> Map.get(field_name)
    |> BlockOps.field_blocks()
    |> BodyWalk.collect(&richtext_node_targets(&1, objects, field))
    |> Enum.map(fn {target, ref_type} -> {target, field_name, ref_type} end)
  end

  defp extract_field_edges(_field, _content), do: []

  defp richtext_node_targets(node, objects, field) do
    Enum.map(structural_ref_targets(node), &{&1, nil}) ++
      typed_block_field_targets(node, objects, field)
  end

  # Self-describing: a bare `_ref` map, wherever it occurs — a markDef, an
  # inline object, or a custom block's reference field that happens to use
  # the wrapped convention. No schema lookup needed; `_ref` already says
  # what it is.
  defp structural_ref_targets(%{"_ref" => ref}) when is_binary(ref) and ref != "", do: [ref]

  defp structural_ref_targets(%{"type" => "wikilink"} = node),
    do: List.wrap(wikilink_target(node))

  defp structural_ref_targets(_node), do: []

  # A custom object block's OWN declared field of `"type" => "reference"`
  # may store a BARE STRING id (the legacy v1 convention `reference_target/1`
  # already accepts for a top-level scalar reference field) — no `_ref`
  # wrapper to self-describe it, so only the block's OWN schema (`objects`,
  # from `Validation.object_block_types/1`) can tell a reference field from
  # an ordinary string field of the same shape.
  #
  # The block's type is read with the key its field's format uses: `type` on
  # a PortableDoc block, `_type` on a Portable Text custom block
  # (`RichTextFormat.node_type/2`). Matching `type` alone never found a
  # Portable Text block's reference field.
  defp typed_block_field_targets(node, objects, field) when is_map(node) do
    node
    |> object_block_fields(objects, field)
    |> Enum.filter(&(&1["type"] == "reference"))
    |> Enum.flat_map(fn field_def ->
      case node |> Map.get(field_def["name"]) |> reference_target() do
        nil -> []
        target -> [{target, dangling_ref_type(field_def)}]
      end
    end)
  end

  defp typed_block_field_targets(_node, _objects, _field), do: []

  defp object_block_fields(node, objects, field),
    do: Map.get(objects, RichTextFormat.node_type(field, node), [])

  # The SHARED resolve-and-dangling helper (gap #2). TWO branches that MUST
  # agree on lens (:published) + scope so a typed and an untyped ref to the same
  # target never disagree:
  #
  #   (i)  refType is a non-empty binary → typed get_document/4; resolvable
  #        unless it returns {:error, :not_found}.
  #   (ii) refType is nil OR "" → DO NOT call get_document with a nil type
  #        (get_document/4 short-circuits to :not_found on a nil type and would
  #        false-positive EVERY untyped ref). Instead run a type-agnostic
  #        existence query — present? under the :published lens means
  #        resolvable.
  #
  # BOTH branches share the :published lens: the typed branch resolves only the
  # published row (get_document/4 matches `doc_id == to_id` where to_id is
  # already published-coalesced), and the untyped branch matches the published
  # id ONLY — NOT the `drafts.` twin. A draft-only target (no published twin)
  # is therefore dangling under EITHER branch. This is why we do NOT copy
  # reference_title/4's `or doc_id == draft` clause — reference_title
  # intentionally falls back to the draft twin for a cosmetic title, which is
  # the WRONG lens for published-dangling.
  #
  # THE LENS IS HALF THE CONTRACT, NOT THE WHOLE OF IT (task-8f5938e3ba4d98c7).
  # This block used to conclude from the shared lens alone that “a typed ref and
  # an untyped ref to the same target never disagree on dangling”. They also have
  # to agree on the ROW CLAMPS — ownership and grants — and for a non-admin
  # `:user` caller on an `owner_scoped` type, or a `grant_scoped: true` caller,
  # they did not. Branch (ii) now delegates to `untyped_resolvable/3`, which
  # applies both; the refTypeTolerant block above is the canonical account.
  #
  # Returns true when the target is resolvable (NOT dangling).
  @spec resolve_target_existence(String.t(), String.t() | nil, String.t() | nil, keyword()) ::
          boolean()
  defp resolve_target_existence(to_id, ref_type, dataset, opts)
       when is_binary(ref_type) and ref_type != "" do
    case Content.get_document(to_id, ref_type, dataset, opts) do
      {:ok, _doc} -> true
      {:error, :not_found} -> false
    end
  end

  # The type-agnostic branch is NOT a second copy of the untyped presence query:
  # it delegates to the batched arm with a one-pair list, so the per-target and
  # the batched type-agnostic paths share one set of scope clauses by
  # construction (see the refTypeTolerant block above for which clauses and why).
  defp resolve_target_existence(to_id, _ref_type, dataset, opts) do
    untyped_resolvable([{to_id, nil}], dataset, opts) != []
  end

  @doc """
  BATCHED dangling resolution — the `{to_id, ref_type}` pairs that RESOLVE.

  Give it the distinct target pairs of a whole fold and it answers, in a bounded
  number of queries (one per distinct non-empty `ref_type`, plus one for the
  untyped pairs), the exact set `resolve_target_existence/4` would have answered
  `true` for one target at a time. Pairs are `{to_id, ref_type}` with `ref_type`
  a binary or nil; the returned `MapSet` holds the pairs that resolve, so a
  caller computes `dangling` as `not MapSet.member?(set, {to_id, ref_type})`.

  SAME LENS *AND* SAME ROW CLAMPS — the typed arm delegates to
  `Content.Query.resolvable_doc_ids/4`, which is `get_document/4`'s own scoping
  pipeline with `in` instead of `==`; the untyped arm is this module's own
  type-agnostic `:published` existence query with `in` instead of `==`. Both
  keep the published lens (`to_id` is published-coalesced and no `drafts.` twin
  is matched), AND both apply the ownership and grant clamps — the lens alone
  was never enough to make the arms agree, and for a non-admin `:user` caller on
  an `owner_scoped` type, or a `grant_scoped: true` caller, it did not (the
  retraction in the `refTypeTolerant` block above). With both halves in place a
  typed and an untyped ref to the same target do not disagree for any caller;
  `test/barkpark/content/edges_untyped_arm_parity_test.exs` is what says so.

  WHY IT EXISTS: `extract_edges/2`'s default `dangling: :resolve` is ONE
  un-batched round-trip per reference value per document. `Content.Graph`'s
  drafts fold runs `extract_edges/2` over the WHOLE dataset corpus on every
  `?drafts=true` request, so that per-value round-trip is unbounded by depth, by
  the node budget and by the fan-out alike — the shape that made
  `GET /v1/graph/:id?drafts=true` stop returning on guerrilla
  (task-051a87de9a085e4d). `dangling: :skip` plus this one pass is the same
  answer in bounded work.
  """
  @spec resolvable_targets([{String.t(), String.t() | nil}], String.t() | nil, keyword()) ::
          MapSet.t({String.t(), String.t() | nil})
  def resolvable_targets(pairs, dataset, opts \\ []) when is_list(pairs) do
    pairs = Enum.uniq(pairs)

    {typed, untyped} =
      Enum.split_with(pairs, fn {_to_id, ref_type} ->
        is_binary(ref_type) and ref_type != ""
      end)

    typed_hits =
      typed
      |> Enum.group_by(fn {_to_id, ref_type} -> ref_type end, fn {to_id, _} -> to_id end)
      |> Enum.flat_map(fn {ref_type, to_ids} ->
        resolved = Content.resolvable_doc_ids(Enum.uniq(to_ids), ref_type, dataset, opts)

        Enum.flat_map(to_ids, fn to_id ->
          if MapSet.member?(resolved, to_id), do: [{to_id, ref_type}], else: []
        end)
      end)

    untyped_hits = untyped_resolvable(untyped, dataset, opts)

    MapSet.new(typed_hits ++ untyped_hits)
  end

  defp untyped_resolvable([], _dataset, _opts), do: []

  defp untyped_resolvable(pairs, dataset, opts) do
    pub_ids = pairs |> Enum.map(fn {to_id, _} -> DraftId.published_id(to_id) end) |> Enum.uniq()
    present = untyped_present_ids(pub_ids, dataset, opts)

    Enum.filter(pairs, fn {to_id, _} ->
      MapSet.member?(present, DraftId.published_id(to_id))
    end)
  end

  # The published doc_ids among `pub_ids` this caller may actually SEE — the
  # type-agnostic half of the gap-#2 contract. Bounded at two queries: one for
  # the candidates, one re-read of the owner_scoped slice through the canonical
  # owner clause. The refTypeTolerant block above carries the full rationale.
  defp untyped_present_ids(pub_ids, dataset, opts) do
    base =
      Document
      |> where([d], d.doc_id in ^pub_ids)
      |> WriteScope.scope_to_dataset(dataset, opts)
      # global-read: untyped_resolvable/3 is the untyped arm of the SAME presence question resolvable_targets/3 asks typed via Content.resolvable_doc_ids/4. Since #19709 it is this module's ONLY type-agnostic presence query: the non-binary-ref_type clause of resolve_target_existence/4 delegates here with a one-pair list rather than keeping a second copy, so per-target and batched reads share these clauses by construction. This comment is what admits the read past scripts/tenant-scope-check.sh; it holds no line in scripts/tenant-scope-baseline.txt (that slot was retired so it cannot absorb a future unjustified read). Its callers are resolvable_targets/3 <- Content.Graph.build_drafts_index/1 and that delegating clause; :workspace_id comes from BarkparkWeb.ScopeHelpers.scope_opts/1 — a binary id or the :shared_only sentinel on every HTTP request (GET /v1/graph/:id -> TasksController.graph_show/2), never nil. nil here means a Studio LiveView socket (the :legacy arm omits the key) or a direct internal caller; failing closed would drop every untyped reference to a phantom in that pane while the typed arm, reading through get_document/4's fail-open pipeline, still resolved them.
      |> scope_to_workspace_or_global(
        Keyword.get(opts, :workspace_id),
        Keyword.get(opts, :project_id)
      )
      # Type-INDEPENDENT, so it rides the base query: a grant names a doc_id
      # rung regardless of how the referring field declared its refType. No-op
      # unless `opts[:grant_scoped]` — members, tokens and anonymous reads are
      # byte-identical to the pre-clamp query.
      |> maybe_scope_to_grants(opts)

    candidates = base |> select([d], {d.doc_id, d.type}) |> Repo.all()

    {owner_scoped_types, open_types} =
      candidates
      |> Enum.map(fn {_doc_id, type} -> type end)
      |> Enum.uniq()
      |> Enum.split_with(&Content.owner_scoped?(&1, dataset, opts))

    open_set = MapSet.new(open_types)

    open_hits =
      for {doc_id, type} <- candidates, MapSet.member?(open_set, type), do: doc_id

    owned_hits =
      case owner_scoped_types do
        [] ->
          []

        types ->
          base
          |> where([d], d.type in ^types)
          |> scope_to_owner(Keyword.get(opts, :caller_context))
          |> select([d], d.doc_id)
          |> Repo.all()
      end

    MapSet.new(open_hits ++ owned_hits)
  end

  @doc """
  Insert (or REPLACE) a single content edge by its `(from_id, to_id, kind)`
  triple.

  ## Id model — slug `doc_id` IN, `documents.id` UUID stored

  `extract_edges/2` emits `from_id`/`to_id` as STRING slug `doc_id`s (e.g.
  `"art-1"`), but the `content_edges` FKs reference `documents.id` — the
  binary_id UUID PK, NOT the `doc_id` slug (same contract as `task_edges`,
  whose `Tasks.add_dep/3` is called with `child.id`/`parent.id` UUIDs). So
  `add_edge/4` RESOLVES each endpoint slug to its `documents.id` before
  inserting, preferring the published row (mirroring `reference_title/4`'s
  published-before-draft pick). A value that is already a UUID for an existing
  `documents.id` is used as-is. An unresolvable endpoint → `{:error, :no_target}`
  (a dangling edge is UNSTORABLE — the read-time `extract_edges/2` dangling
  signal is the place that surfaces it, not this writer).

  Resolution scope is read from `attrs` (`dataset`, optional `workspace_id` /
  `project_id`) — `extract_edges/2`'s slugs are scope-relative, so a caller
  MUST pass the same `dataset` it extracted under.

  `on_conflict: {:replace, [:weight, :plugin_source, :updated_at]}` with
  `conflict_target: [:from_id, :to_id, :kind]` — REPLACE (not `:nothing`) so a
  re-extracted edge with changed `weight`/`plugin_source` UPDATES rather than
  keeping stale values (gap #9). `updated_at` exists per the schema divergence
  so it is bumped on conflict. The row is reloaded by its unique triple so
  callers always get the canonical struct (same shape as `Tasks.add_dep/3`).

  Returns `{:ok, %Edge{}}` on success, `{:error, :no_target}` when an endpoint
  cannot be resolved to a `documents.id`, or `{:error, %Ecto.Changeset{}}` on
  validation failure (self-edge, unknown kind).
  """
  @spec add_edge(binary(), binary(), String.t(), map()) ::
          {:ok, Barkpark.Content.Edge.t()}
          | {:error, :no_target}
          | {:error, Ecto.Changeset.t()}
  def add_edge(from_id, to_id, kind, attrs \\ %{}) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    dataset = attrs["dataset"]
    scope_opts = edge_scope_opts(attrs)

    with from_pk when is_binary(from_pk) <- resolve_doc_pk(from_id, dataset, scope_opts),
         to_pk when is_binary(to_pk) <- resolve_doc_pk(to_id, dataset, scope_opts) do
      base = %{"from_id" => from_pk, "to_id" => to_pk, "kind" => to_string(kind)}

      changeset =
        Barkpark.Content.Edge.changeset(
          %Barkpark.Content.Edge{},
          Map.merge(base, %{
            "weight" => attrs["weight"],
            "plugin_source" => attrs["plugin_source"]
          })
        )

      if changeset.valid? do
        case Repo.insert(changeset,
               on_conflict: {:replace, [:weight, :plugin_source, :updated_at]},
               conflict_target: [:from_id, :to_id, :kind]
             ) do
          {:ok, %Barkpark.Content.Edge{}} ->
            {:ok, fetch_content_edge!(from_pk, to_pk, to_string(kind))}

          {:error, %Ecto.Changeset{} = cs} ->
            {:error, cs}
        end
      else
        {:error, changeset}
      end
    else
      _ -> {:error, :no_target}
    end
  end

  # Resolve a slug `doc_id` (or an already-resolved `documents.id` UUID) to the
  # `documents.id` binary_id PK the content_edges FKs reference. Published row
  # preferred over its `drafts.` twin (CASE-ordered, mirroring reference_title/4)
  # so the stored edge is publish-stable. Returns the UUID string, or nil when
  # nothing in scope matches (caller turns that into {:error, :no_target} — a
  # dangling edge is unstorable).
  defp resolve_doc_pk(nil, _dataset, _scope_opts), do: nil

  defp resolve_doc_pk(id, dataset, scope_opts) when is_binary(id) do
    pub_id = DraftId.published_id(id)
    draft = DraftId.draft_id(pub_id)

    query =
      Document
      |> where([d], d.doc_id == ^pub_id or d.doc_id == ^draft or d.id == ^id)
      |> scope_edge_endpoint(scope_opts)
      |> order_by([d], asc: fragment("CASE WHEN ? LIKE 'drafts.%' THEN 1 ELSE 0 END", d.doc_id))

    query =
      if is_binary(dataset) and dataset != "" do
        WriteScope.scope_to_dataset(query, dataset, scope_opts)
      else
        query
      end

    case query |> Repo.all() |> List.first() do
      %Document{id: pk} -> pk
      _ -> nil
    end
  rescue
    # An `id` that is not a valid binary_id makes `d.id == ^id` raise on cast.
    # Fall back to the slug-only match (drop the `d.id == ^id` disjunct).
    Ecto.Query.CastError -> resolve_doc_pk_by_slug(id, dataset, scope_opts)
  end

  defp resolve_doc_pk_by_slug(id, dataset, scope_opts) do
    pub_id = DraftId.published_id(id)
    draft = DraftId.draft_id(pub_id)

    query =
      Document
      |> where([d], d.doc_id == ^pub_id or d.doc_id == ^draft)
      |> scope_edge_endpoint(scope_opts)
      |> order_by([d], asc: fragment("CASE WHEN ? LIKE 'drafts.%' THEN 1 ELSE 0 END", d.doc_id))

    query =
      if is_binary(dataset) and dataset != "" do
        WriteScope.scope_to_dataset(query, dataset, scope_opts)
      else
        query
      end

    case query |> Repo.all() |> List.first() do
      %Document{id: pk} -> pk
      _ -> nil
    end
  end

  # Tenancy scope for an edge endpoint resolution. With `require_workspace:
  # true` (the multi-tenant projector, FIX 3) the STRICT `scope_to_workspace/3`
  # is used — a nil workspace_id FAILS CLOSED (where: false), so a nil-scope
  # endpoint resolves to NOTHING and add_edge/4 returns {:error, :no_target}
  # rather than crossing into another tenant's colliding-slug doc. Without the
  # flag (single-tenant / unflagged callers) it is the documented or-global
  # back-compat resolution, byte-identical to before.
  defp scope_edge_endpoint(query, scope_opts) do
    ws = Keyword.get(scope_opts, :workspace_id)
    proj = Keyword.get(scope_opts, :project_id)

    if Keyword.get(scope_opts, :require_workspace, false) do
      scope_to_workspace(query, ws, proj)
    else
      scope_to_workspace_or_global(query, ws, proj)
    end
  end

  defp edge_scope_opts(attrs) do
    []
    |> maybe_put_kw(:dataset_id, attrs["dataset_id"])
    |> maybe_put_kw(:workspace_id, attrs["workspace_id"])
    |> maybe_put_kw(:project_id, attrs["project_id"])
    # FAIL-CLOSED flag (FIX 3) — carried so resolve_doc_pk/3 can refuse a
    # cross-tenant slug match when the multi-tenant projector demands a
    # resolved workspace. Only put when truthy so single-tenant callers keep
    # the default or-global resolution.
    |> maybe_put_kw(:require_workspace, truthy(attrs["require_workspace"]))
  end

  # Keep only a genuinely-true flag (drop nil/false) so `maybe_put_kw` leaves
  # the default resolution untouched on a single-tenant / unflagged caller.
  defp truthy(true), do: true
  defp truthy(_), do: nil

  defp maybe_put_kw(opts, _key, nil), do: opts
  defp maybe_put_kw(opts, key, value), do: Keyword.put(opts, key, value)

  @doc """
  Insert/replace a batch of edge maps (the `extract_edges/2` shape, or any map
  carrying `from_id`/`to_id`/`kind` + optional `weight`/`plugin_source`).
  Returns the list of CRUD results in order. `dangling`/`field`/`refType` keys
  on the input maps are ignored (they are read-time signals, not stored).

  Because `extract_edges/2` emits scope-relative slug `doc_id`s, the resolution
  `dataset` (and optional `workspace_id`/`project_id`) MUST be passed via
  `opts` so the endpoints resolve to `documents.id` UUIDs in the SAME scope
  they were extracted under. A per-edge `dataset` key wins over the batch
  `opts` default.

  ## Batched (the projector's write path)

  This is a BATCHED write, not N sequential `add_edge/4` calls (which cost 4
  queries per edge — 2x endpoint resolve + insert + canonical reload — ~70% of
  the projector's rebuild budget): ONE endpoint-resolve query per resolution
  dataset, chunked `Repo.insert_all` with the same
  `on_conflict: {:replace, [:weight, :plugin_source, :updated_at]}` /
  `conflict_target: [:from_id, :to_id, :kind]` upsert, then ONE reload of the
  surviving rows by triple. The `add_edge/4` contract is preserved per entry:
  same result shapes, canonical-row identity (the same triple upserted twice
  returns the SAME row id — charter D12), and the same fail-closed
  `require_workspace` tenancy resolution. `add_edge/4` itself is untouched for
  single-edge callers.
  """
  @spec add_edges([map()], keyword()) ::
          [
            {:ok, Barkpark.Content.Edge.t()}
            | {:error, :no_target}
            | {:error, Ecto.Changeset.t()}
          ]
  def add_edges(edges, opts \\ []) when is_list(edges) do
    scope_opts =
      []
      |> maybe_put_kw(:dataset_id, Keyword.get(opts, :dataset_id))
      |> maybe_put_kw(:workspace_id, Keyword.get(opts, :workspace_id))
      |> maybe_put_kw(:project_id, Keyword.get(opts, :project_id))
      # FAIL-CLOSED tenancy (Goal ges/graph-edge-seam, FIX 3). When the
      # projector runs in a multi-tenant install it sets this so a nil-workspace
      # endpoint is REFUSED across tenants (→ {:error, :no_target}) instead of
      # resolving a colliding-slug doc in another tenant and storing a
      # cross-tenant content_edges row. Absent/false = the documented
      # single-tenant or-global back-compat resolution.
      |> maybe_put_kw(:require_workspace, truthy(Keyword.get(opts, :require_workspace, false)))

    batch_dataset = Keyword.get(opts, :dataset)

    items =
      Enum.map(edges, fn e ->
        %{
          from: e[:from_id] || e["from_id"],
          to: e[:to_id] || e["to_id"],
          # to_string(kind) mirrors add_edge/4; nil → "" → rejected by the
          # changeset's non-empty validation, same as before.
          kind: to_string(e[:kind] || e["kind"] || ""),
          weight: e[:weight] || e["weight"],
          plugin_source: e[:plugin_source] || e["plugin_source"],
          dataset: e[:dataset] || e["dataset"] || batch_dataset
        }
      end)

    # ONE endpoint-resolve query per resolution dataset (in practice one — the
    # projector extracts a whole corpus under a single dataset; a per-edge
    # `dataset` override gets its own resolve query, keeping the documented
    # per-edge-dataset-wins contract).
    pks_by_dataset =
      items
      |> Enum.group_by(& &1.dataset)
      |> Map.new(fn {dataset, group} ->
        ids =
          group
          |> Enum.flat_map(fn item -> [item.from, item.to] end)
          |> Enum.filter(&is_binary/1)
          |> Enum.uniq()

        {dataset, resolve_doc_pks(ids, dataset, scope_opts)}
      end)

    items
    |> Enum.map(fn item ->
      pks = Map.fetch!(pks_by_dataset, item.dataset)
      from_pk = if is_binary(item.from), do: Map.get(pks, item.from)
      to_pk = if is_binary(item.to), do: Map.get(pks, item.to)

      if is_binary(from_pk) and is_binary(to_pk) do
        changeset =
          Barkpark.Content.Edge.changeset(%Barkpark.Content.Edge{}, %{
            "from_id" => from_pk,
            "to_id" => to_pk,
            "kind" => item.kind,
            "weight" => item.weight,
            "plugin_source" => item.plugin_source
          })

        if changeset.valid? do
          # Changeset-cast values (so e.g. an integer weight lands as the
          # schema's :float, exactly as Repo.insert would have cast it).
          applied = Ecto.Changeset.apply_changes(changeset)

          {:insert,
           %{
             from_id: applied.from_id,
             to_id: applied.to_id,
             kind: applied.kind,
             weight: applied.weight,
             plugin_source: applied.plugin_source
           }}
        else
          {:error, changeset}
        end
      else
        {:error, :no_target}
      end
    end)
    |> insert_and_reload_edges()
  end

  # Keep each insert_all statement well under Postgres's 65_535 bind-parameter
  # cap (7 params per row → ~9k rows max; 5k leaves headroom).
  @edge_insert_chunk 5_000

  # BATCHED resolve_doc_pk/3 — ONE query resolving EVERY endpoint id of an
  # add_edges/2 batch to its `documents.id` PK. Same resolution contract per
  # id: match the published slug, its `drafts.` twin, or a raw `documents.id`
  # UUID; the same tenancy scope (`scope_edge_endpoint/2` — strict under
  # `require_workspace`) and dataset scope; published row preferred over the
  # draft twin, the raw-UUID match last. Returns %{input_id => pk} (unresolved
  # ids are absent — the caller turns that into {:error, :no_target}).
  @doc false
  @spec resolve_doc_pks([String.t()], String.t() | nil, keyword()) :: %{
          String.t() => Ecto.UUID.t()
        }
  def resolve_doc_pks([], _dataset, _scope_opts), do: %{}

  def resolve_doc_pks(ids, dataset, scope_opts) do
    pub_by_id = Map.new(ids, fn id -> {id, DraftId.published_id(id)} end)

    slugs =
      pub_by_id
      |> Enum.flat_map(fn {_id, pub} -> [pub, DraftId.draft_id(pub)] end)
      |> Enum.uniq()

    # Only well-formed UUIDs join the `d.id` disjunct (mirrors add_edge/4's
    # CastError rescue, without the raise).
    #
    # THE PREDICATE MUST BE `dump/1`, NOT `cast/1`, AND THE DIFFERENCE IS A LIVE
    # CRASH. `Ecto.UUID.cast/1` has a second clause — `def cast(<<_::128>> =
    # raw_uuid), do: {:ok, encode(raw_uuid)}` — that accepts ANY 16-BYTE binary
    # as a raw UUID. `dump/1` has no such clause: it only accepts the 36-char
    # hyphenated form. So a `cast`-guarded filter that then passes the RAW id to
    # the query is asymmetric — it tests one function and feeds another. Any
    # doc_id exactly 16 characters long (e.g. `wire-loop-186755`) passes `cast`,
    # joins this disjunct, and blows up at dump time with
    # `Ecto.Query.CastError: value ... cannot be dumped to type {:in, :binary_id}`,
    # taking the whole projector job with it. Re-derive the clauses with
    # `grep -n 'def cast(<<_::128>>' deps/ecto/lib/ecto/uuid.ex`.
    uuids = Enum.filter(ids, fn id -> match?({:ok, _}, Ecto.UUID.dump(id)) end)

    query =
      Document
      |> where([d], d.doc_id in ^slugs or d.id in ^uuids)
      |> scope_edge_endpoint(scope_opts)

    query =
      if is_binary(dataset) and dataset != "" do
        WriteScope.scope_to_dataset(query, dataset, scope_opts)
      else
        query
      end

    rows = query |> select([d], %{id: d.id, doc_id: d.doc_id}) |> Repo.all()
    by_slug = Enum.group_by(rows, & &1.doc_id)
    by_pk = Map.new(rows, fn row -> {row.id, row} end)

    Enum.reduce(ids, %{}, fn id, acc ->
      pub = Map.fetch!(pub_by_id, id)
      draft = DraftId.draft_id(pub)

      resolved =
        List.first(Map.get(by_slug, pub, [])) ||
          List.first(Map.get(by_slug, draft, [])) ||
          Map.get(by_pk, id)

      case resolved do
        %{id: pk} -> Map.put(acc, id, pk)
        _ -> acc
      end
    end)
  end

  # The write half of the batched add_edges/2: chunked insert_all with the
  # add_edge/4 upsert (replace weight/plugin_source/updated_at on the triple),
  # then ONE reload of the surviving rows by triple, results re-zipped onto the
  # input order. `resolved` entries are {:insert, row} | {:error, _}.
  defp insert_and_reload_edges(resolved) do
    rows =
      resolved
      |> Enum.flat_map(fn
        {:insert, row} -> [row]
        _ -> []
      end)
      # A batch may repeat a triple; ON CONFLICT DO UPDATE cannot touch the
      # same row twice in one statement, so dedup keeping the LAST occurrence —
      # the same final metadata the sequential per-edge upserts converged on.
      |> Enum.reverse()
      |> Enum.uniq_by(fn r -> {r.from_id, r.to_id, r.kind} end)
      |> Enum.reverse()

    now = DateTime.utc_now()

    rows
    |> Enum.map(&Map.merge(&1, %{inserted_at: now, updated_at: now}))
    |> Enum.chunk_every(@edge_insert_chunk)
    |> Enum.each(fn chunk ->
      Repo.insert_all(Barkpark.Content.Edge, chunk,
        on_conflict: {:replace, [:weight, :plugin_source, :updated_at]},
        conflict_target: [:from_id, :to_id, :kind]
      )
    end)

    by_triple = reload_edges_by_triples(rows)

    Enum.map(resolved, fn
      {:insert, r} ->
        case Map.get(by_triple, {r.from_id, r.to_id, r.kind}) do
          %Barkpark.Content.Edge{} = edge -> {:ok, edge}
          # Unreachable short of a concurrent delete between insert and reload;
          # shaped as the resolve failure it amounts to.
          _ -> {:error, :no_target}
        end

      other ->
        other
    end)
  end

  # ONE reload of the batch's canonical rows. The query narrows by the three
  # id-lists (indexed) and the exact-triple filter happens in memory — the
  # over-fetch is bounded and avoids a composite-tuple IN clause.
  defp reload_edges_by_triples([]), do: %{}

  defp reload_edges_by_triples(rows) do
    triples = MapSet.new(rows, fn r -> {r.from_id, r.to_id, r.kind} end)
    from_ids = rows |> Enum.map(& &1.from_id) |> Enum.uniq()
    to_ids = rows |> Enum.map(& &1.to_id) |> Enum.uniq()
    kinds = rows |> Enum.map(& &1.kind) |> Enum.uniq()

    Barkpark.Content.Edge
    |> where([e], e.from_id in ^from_ids and e.to_id in ^to_ids and e.kind in ^kinds)
    |> Repo.all()
    |> Enum.filter(fn e -> MapSet.member?(triples, {e.from_id, e.to_id, e.kind}) end)
    |> Map.new(fn e -> {{e.from_id, e.to_id, e.kind}, e} end)
  end

  @doc """
  Outbound edges of one or more document ids (indexed `(from_id, kind)` scan). Ordered by
  `inserted_at` ASC — the forward-BFS input for Phase 4. `:kind` opt narrows to
  one kind.

  `:workspace_id` is an OPTIONAL tenant bind (see `maybe_scope_edges_to_workspace/2`):
  supplied, the scan returns only edges BOTH of whose endpoint documents sit in
  that workspace; omitted, the scan is unchanged (explicit global read).
  """
  @spec list_outbound_edges(binary() | [binary()], keyword()) :: [Barkpark.Content.Edge.t()]
  def list_outbound_edges(ids, opts \\ []),
    do: list_adjacent_edges(:from_id, ids, opts)

  @doc """
  Inbound edges of one or more document ids (indexed `(to_id, kind)` scan). Ordered by
  `inserted_at` ASC — the reverse-walk input for the Studio unpublish guard
  (Phase 4/5). `:kind` opt narrows to one kind.

  `:workspace_id` is an OPTIONAL tenant bind (see `maybe_scope_edges_to_workspace/2`):
  supplied, the scan returns only edges BOTH of whose endpoint documents sit in
  that workspace; omitted, the scan is unchanged (explicit global read).
  """
  @spec list_inbound_edges(binary() | [binary()], keyword()) :: [Barkpark.Content.Edge.t()]
  def list_inbound_edges(ids, opts \\ []),
    do: list_adjacent_edges(:to_id, ids, opts)

  defp list_adjacent_edges(endpoint, ids, opts) do
    Barkpark.Content.Edge
    |> match_endpoints(endpoint, ids)
    |> maybe_filter_edge_kind(opts)
    |> maybe_scope_edges_to_workspace(opts)
    |> maybe_scope_generic_endpoints(opts)
    |> order_by([e], asc: e.inserted_at, asc: e.id)
    |> Repo.all()
  end

  defp match_endpoints(query, endpoint, ids) when is_list(ids),
    do: where(query, [e], field(e, ^endpoint) in ^ids)

  defp match_endpoints(query, endpoint, id), do: where(query, [e], field(e, ^endpoint) == ^id)

  defp maybe_scope_generic_endpoints(query, opts) do
    ids = Keyword.get(opts, :endpoint_scope)

    cond do
      ids ->
        where(query, [e], e.from_id in subquery(ids) and e.to_id in subquery(ids))

      Keyword.get(opts, :generic_only, false) ->
        ids = DocumentAccess.scope_generic(from d in Document, select: d.id)
        where(query, [e], e.from_id in subquery(ids) and e.to_id in subquery(ids))

      true ->
        query
    end
  end

  defp maybe_filter_edge_kind(query, opts) do
    case Keyword.get(opts, :kind) do
      nil -> query
      kind -> where(query, [e], e.kind == ^to_string(kind))
    end
  end

  # THE EDGE-SCAN TENANT BIND (task-4b942de098205a47), defence-in-depth.
  #
  # `content_edges` carries NO tenancy column of its own — an edge's tenancy is
  # its two endpoint DOCUMENTS' (`documents.workspace_id`). So the bind is a
  # join on both endpoints, not a column filter.
  #
  # OMITTED BIND IS PERMITTED, NOT REFUSED. With no `:workspace_id` in `opts`
  # the query is returned UNTOUCHED — the same explicit-global read the
  # pre-bind code always did. This mirrors the nil arm of
  # `Content.Scope.scope_to_workspace_or_global/3` and is deliberate: the
  # existing callers (`Content.Graph.neighbor_edges/4`,
  # `Content.Graph.backlinks`, `EdgeProjector.Projector`) seed `from_id`/`to_id`
  # from a scoped `documents.id` PK resolution, so they are structurally safe
  # today; refusing an omitted bind would be a NEW contract across all of them
  # with no defect to justify it. The bind adds a second fence for callers that
  # resolve a pk by any other route.
  #
  # BOTH endpoints are bound, not just the far one: the near endpoint fences a
  # caller that arrived with an unscoped pk, the far endpoint fences the walk
  # from expanding into another tenant. The joins are INNER on `documents.id`
  # (an FK-enforced, non-null PK on both sides — `Content.Edge`'s "dangling
  # targets are NEVER stored"), so they can drop no row a bound scan should
  # return.
  #
  # `:shared_only` (what `BarkparkWeb.ScopeHelpers.scope_opts/1` emits for a
  # request that resolved no workspace) means the shared layer —
  # `workspace_id IS NULL` — and never "every tenant", matching
  # `Content.Scope.scope_to_workspace/3`'s sentinel arm.
  defp maybe_scope_edges_to_workspace(query, opts) do
    case Keyword.get(opts, :workspace_id) do
      nil -> query
      workspace_id -> scope_edges_to_workspace(query, workspace_id)
    end
  end

  defp scope_edges_to_workspace(query, workspace_id) do
    query
    |> join(:inner, [e], f in Document, on: f.id == e.from_id, as: :edge_from_doc)
    |> join(:inner, [e], t in Document, on: t.id == e.to_id, as: :edge_to_doc)
    |> edge_workspace_clause(workspace_id)
  end

  defp edge_workspace_clause(query, :shared_only) do
    where(
      query,
      [edge_from_doc: f, edge_to_doc: t],
      is_nil(f.workspace_id) and is_nil(t.workspace_id)
    )
  end

  defp edge_workspace_clause(query, workspace_id) do
    where(
      query,
      [edge_from_doc: f, edge_to_doc: t],
      f.workspace_id == ^workspace_id and t.workspace_id == ^workspace_id
    )
  end

  defp fetch_content_edge!(from_id, to_id, kind) do
    Repo.one!(
      from(e in Barkpark.Content.Edge,
        where: e.from_id == ^from_id and e.to_id == ^to_id and e.kind == ^kind
      )
    )
  end

  @doc """
  The projection SOURCE corpus — fold `extract_edges/2` over every published
  document of the given `type` in `dataset`. `perspective: :published` so no
  `drafts.<id>` is ever a from_id (drafts decision guard a). The Phase-3
  projector folds this across all types to build the materialised graph.
  """
  @spec corpus_edges(String.t(), String.t(), keyword()) :: [map()]
  def corpus_edges(type, dataset, opts \\ []) do
    list_opts = Keyword.put(opts, :perspective, :published)

    type
    |> Content.list_documents(dataset, list_opts)
    |> corpus_edges_for_docs(dataset, opts)
  end

  @doc """
  `corpus_edges/3` over documents the caller ALREADY holds — same edges, same
  order, without re-reading the type's documents.

  `/v1/graph` reads every type's published documents to build its node list and
  then called `corpus_edges/3`, which read them a second time; the corpus graph
  paid two full document scans per type. The schema list is prefetched ONCE here
  and threaded into `extract_edges/2` (see its `:schemas` note) instead of being
  re-queried per document.
  """
  @spec corpus_edges_for_docs([map() | Document.t()], String.t(), keyword()) :: [map()]
  def corpus_edges_for_docs(docs, dataset, opts \\ []) do
    edge_opts =
      Keyword.put_new_lazy(opts, :schemas, fn -> Content.list_schemas(dataset, opts) end)

    Enum.flat_map(docs, fn doc -> extract_edges(doc, edge_opts) end)
  end
end
