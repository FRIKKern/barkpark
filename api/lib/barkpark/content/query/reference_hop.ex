defmodule Barkpark.Content.Query.ReferenceHop do
  @moduledoc """
  Filter and sort through ONE reference hop (task-062d72c129fae3a9, #23011).

      ?filter[author->name][eq]=Ada      the referenced author's name
      ?order=series->title:desc          the referenced series' title

  The left side names a single `reference` field of the listed type, the
  right side a field (or dot-path) of the referenced document. A second hop, a
  reference array, a field that is no reference, and a malformed path are
  refused; the HTTP door answers 400 for a filter and 422 for an order.

  ## Which target a row reads

  `rows/4` gives every row of the listed type the ONE target document it reads:

  | perspective | target |
  |---|---|
  | `:published` | the published row; a draft-only target is null |
  | `:drafts` | the draft when there is one, else the published row |
  | `:raw` | the published row, else the draft (as `?expand=`) |

  A stored `drafts.<id>` is read through its published id first, as
  `?expand=` does. The published side only ever holds rows outside `drafts.`
  (Core's published predicate), so no prefix spelling reaches a draft under
  `:published`. A polymorphic reference that matches one id in two target
  types reads the first type by name: one target per listing row, always.

  The right of `->` is a concrete field: a promoted column (`_id`, `_type`,
  `_createdAt`, `_updatedAt`) or a content path. Pseudo-fields over the whole
  document (`_references`, ...) are refused. The candidates are the rows `Query.scope_as_id_read/3`
  admits (dataset, workspace, project, owner, grants, private types), so a
  target in another tenant, a deleted one or one the caller may not read is
  null. So is a target field the caller may not read: a hidden field reads as
  null for every row, which tells the caller nothing.

  ## Filters reuse every content op

  `rows/4` exposes the target's columns under the names a `Document` row has,
  plus `src_id`, the listing row it belongs to. A hop clause is the ordinary
  clause on the target field, applied to those rows by the query builder the
  caller passes in, so `eq`, `in`, ranges and the rest mean what they mean on
  a plain field, and a null target is a null field (`is=null`,
  `neqOrMissing`). The listing keeps the rows whose `id` is one of the
  matching `src_id`s.

  ## Index

  The target is joined on `doc_id = <the stored id, drafts. prefix removed>`
  plus its type, which `documents_doc_id_type_dataset_id_index` answers. The
  candidate set is a plain subquery, so the planner probes the index once per
  listing row instead of reading every document of the target type.
  """

  import Ecto.Query
  import Barkpark.Content.WriteScope, only: [scope_to_dataset: 3]

  alias Barkpark.Content.{BoundBodyQuery, CallerContext, Document, Envelope, InvalidFilterError}
  alias Barkpark.Content.{DraftId, Query, Schema}
  alias Barkpark.Content.Query.Order
  require Barkpark.Content.Papers.ReaderTitle, as: ReaderTitle

  @arrow "->"
  @ops ~w(eq neq neqOrMissing in nin contains notContains startsWith endsWith gt gte lt lte is nbetween)
  @ref_field ~r/\A[a-zA-Z][a-zA-Z0-9_]*\z/
  @target_path ~r/\A[a-zA-Z_][a-zA-Z0-9_]*(?:\.[a-zA-Z0-9_]+)*\z/
  # The `_`-named fields a hop may read: promoted columns of ONE document. Any
  # other `_` name (`_references`, `_rev`, ...) is a pseudo-field over the
  # whole stored document, hidden reference fields included, and is refused.
  @system_fields ~w(_id _type _createdAt _updatedAt)

  # The source's stored reference, as an id: a bare string or a `{"_ref": id}`.
  @ref_id "CASE jsonb_typeof(?->?) WHEN 'string' THEN ?->>? WHEN 'object' THEN ?->?->>'_ref' END"
  @published_ref "regexp_replace(" <> @ref_id <> ", '^drafts\\.', '')"
  @draft_ref "'drafts.' || " <> @published_ref

  @doc "Whether `field` is a reference-hop path (`author->name`)."
  def hop?(field) when is_binary(field), do: String.contains?(field, @arrow)
  def hop?(_field), do: false

  @doc "The ops a hop clause takes."
  def ops, do: @ops

  @doc "The listing-side field a hop reads, for the field-visibility gate."
  def source_field(field) when is_binary(field), do: field |> String.split(@arrow) |> hd()
  def source_field(field), do: field

  @doc "`{hops, rest}`: the hop clauses of a filter map and the rest of it."
  def split(map), do: map |> Map.split_with(fn {field, _} -> hop?(field) end)

  @doc """
  The schema-free check of `Query.validate_filter_map/1`: `{field, op}` for a
  hop clause whose path is malformed (op `"->"`) or whose op has no hop form,
  else nil. A field that is no hop is not judged here.
  """
  def offending({field, value}) do
    cond do
      not hop?(field) ->
        nil

      match?({:error, _}, split_path(field)) ->
        {field, @arrow}

      is_map(value) ->
        value |> Map.keys() |> Enum.find(&(&1 not in @ops)) |> then(&(&1 && {field, &1}))

      true ->
        nil
    end
  end

  @doc "A list read's `:order`, collation applied and hop terms resolved."
  def list_order(type, dataset, opts) do
    opts
    |> Keyword.get(:order, :updated_at_desc)
    |> Order.with_collation(opts[:collation])
    |> resolve_order(type, dataset, opts)
  end

  @doc """
  `{:hop, path, dir}` for an `?order=` spec through a reference
  (`series->title`, `series->title:asc|desc`), else nil. The path is checked
  against the schema later (`refusal/3`, `resolve_order/4`).
  """
  def parse_order(spec) when is_binary(spec) do
    if hop?(spec) do
      case Regex.run(~r/\A(.*?)(?::(asc|desc))?\z/s, spec) do
        [_, path] -> {:hop, path, :asc}
        [_, path, dir] -> {:hop, path, String.to_existing_atom(dir)}
        nil -> nil
      end
    end
  end

  @doc """
  The HTTP door's refusal for the hop clauses of `filter_map` and the hop terms
  of `order`, checked against the listed type's `schema`, or nil. Same
  envelopes as the door's other filter and order refusals.
  """
  def refusal(filter_map, order, schema) do
    filter_refusal(filter_map, schema) || order_refusal(order, schema)
  end

  defp filter_refusal(%{} = filter_map, schema) do
    Enum.find_value(filter_map, fn
      {"$or", groups} when is_list(groups) -> Enum.find_value(groups, &filter_refusal(&1, schema))
      {field, value} -> if hop?(field), do: clause_refusal(field, value, schema)
    end)
  end

  defp filter_refusal(_other, _schema), do: nil

  defp clause_refusal(field, value, schema) do
    ops = if is_map(value), do: Map.keys(value), else: ["eq"]

    case {targets(field, schema), Enum.find(ops, &(&1 not in @ops))} do
      {{:error, why}, _} ->
        {:error, {:invalid_filter_clause, "filter[#{field}]: #{why}", %{field: field}}}

      {_, nil} ->
        nil

      {_, op} ->
        {:error,
         {:invalid_filter_clause,
          "filter[#{field}][#{op}] has no form through a reference; use one of " <>
            Enum.join(@ops, ", "), %{field: field, op: op}}}
    end
  end

  defp order_refusal(order, schema) do
    order
    |> List.wrap()
    |> Enum.find_value(fn
      {:hop, path, _dir} ->
        case targets(path, schema) do
          {:error, why} ->
            {:error,
             {:validation_failed, "query parameter order", %{"order" => ["#{path}: #{why}"]},
              "Order through one reference as <reference>-><field>:asc|desc, then resend."}}

          _ ->
            nil
        end

      _ ->
        nil
    end)
  end

  @doc """
  Narrow `query` (a list of `type`) to the rows whose hop clauses in `hops`
  hold. `apply_filter` is the query builder's own filter chokepoint
  (`(query, map, type, dataset, opts) -> query`), run on the target rows.
  """
  def filter(query, hops, _type, _dataset, _opts, _apply_filter) when map_size(hops) == 0,
    do: query

  def filter(query, hops, type, dataset, opts, apply_filter) do
    schema = schema!(type, dataset, opts)

    Enum.reduce(hops, query, fn {field, value}, acc ->
      {ref, path, targets} = resolve!(field, schema)
      ops = if is_map(value), do: value, else: %{"eq" => value}

      if bad = Enum.find(Map.keys(ops), &(&1 not in @ops)),
        do: raise(InvalidFilterError.new(field, bad))

      target_type = with [one] <- targets, do: one, else: (_ -> nil)

      matching =
        from(h in subquery(rows(type, {ref, path, targets}, dataset, opts)))
        |> apply_filter.(%{path => ops}, target_type, dataset, opts)
        |> select([h], h.src_id)

      where(acc, [d], d.id in subquery(matching))
    end)
  end

  @doc """
  `order` with every `{:hop, path, dir[, collation]}` term replaced by
  `{:hop_rows, rows, target_path, dir, collation}`, which `Query.Order` sorts by.
  """
  def resolve_order(order, type, dataset, opts) when is_list(order),
    do: Enum.map(order, &resolve_order(&1, type, dataset, opts))

  def resolve_order({:hop, field, dir}, type, dataset, opts),
    do: resolve_order({:hop, field, dir, nil}, type, dataset, opts)

  def resolve_order({:hop, field, dir, collation}, type, dataset, opts) do
    {ref, path, targets} = resolve!(field, schema!(type, dataset, opts))
    {:hop_rows, rows(type, {ref, path, targets}, dataset, opts), path, dir, collation}
  end

  def resolve_order(other, _type, _dataset, _opts), do: other

  @doc "Whether an order holds a term through a reference."
  def order_hop?(order), do: order |> List.wrap() |> Enum.any?(&match?({:hop, _, _}, &1))

  # Every row of `type` in `dataset` with the target it reads (see the
  # moduledoc), as `Document`-named columns plus `src_id`.
  defp rows(type, {ref, path, targets}, dataset, opts) do
    perspective = Keyword.get(opts, :perspective, :raw)

    types = readable_targets(targets, path, dataset, opts)

    policy =
      if path == "title" and "paper" in types,
        do: ReaderTitle.policy("paper", dataset, opts),
        else: :open

    candidates =
      Document
      |> where([t], t.type in ^types)
      |> Query.scope_as_id_read(dataset, opts)
      |> select([t], %{id: t.id, doc_id: t.doc_id})

    drafts = DraftId.drafts_prefix() <> "%"
    # The published side is Core's published predicate (`apply_perspective`):
    # a `drafts.` row never answers it, whatever the stored ref spells.
    published = where(candidates, [t], not like(t.doc_id, ^drafts))
    draft = where(candidates, [t], like(t.doc_id, ^drafts))

    Document
    |> where([s], s.type == ^type)
    |> scope_to_dataset(dataset, opts)
    |> join(:left, [s], p in subquery(published),
      on:
        p.doc_id ==
          fragment(@published_ref, s.content, ^ref, s.content, ^ref, s.content, ^ref)
    )
    |> join(:left, [s], dr in subquery(draft),
      on:
        ^(perspective != :published) and
          dr.doc_id == fragment(@draft_ref, s.content, ^ref, s.content, ^ref, s.content, ^ref)
    )
    |> join(:left, [s, p, dr], t in Document, on: ^chosen(perspective))
    # A polymorphic reference may match the same id in two target types: keep
    # ONE target per listing row (the first type by name), so a row is never
    # repeated and pagination never skips or doubles.
    |> distinct([s], asc: s.id)
    |> order_by([s, p, dr, t], asc: t.type)
    |> select([s, p, dr, t], %{
      src_id: s.id,
      id: t.id,
      doc_id: t.doc_id,
      type: t.type,
      dataset: t.dataset,
      dataset_id: t.dataset_id,
      workspace_id: t.workspace_id,
      project_id: t.project_id,
      owner_id: t.owner_id,
      rev: t.rev,
      title: fragment("CASE WHEN NOT ? THEN ? END", ReaderTitle.hidden_row(t, policy), t.title),
      status: t.status,
      content: t.content,
      inserted_at: t.inserted_at,
      updated_at: t.updated_at
    })
  end

  defp chosen(:drafts), do: dynamic([s, p, dr, t], t.id == coalesce(dr.id, p.id))
  defp chosen(_published_or_raw), do: dynamic([s, p, dr, t], t.id == coalesce(p.id, dr.id))

  # The target types whose `path` this caller may read. A hidden field (or a
  # bound body for an unprivileged caller) drops the type, so it reads as null.
  defp readable_targets(targets, path, dataset, opts) do
    ctx = Keyword.get(opts, :caller_context)

    Enum.filter(targets, fn target ->
      case ctx do
        %CallerContext{} ->
          schema = target_schema(target, dataset, opts)

          path_readable?(schema, path, ctx) and
            (BoundBodyQuery.privileged?(ctx) or
               not BoundBodyQuery.path?(path, BoundBodyQuery.projection_keys(schema)))

        _internal ->
          true
      end
    end)
  end

  defp content_path(path), do: String.replace_prefix(path, "content.", "")

  # Read and sort both drop one `content.` prefix; so does the gate. But
  # `content.status` reads authored JSON, never the public lifecycle column,
  # so it skips `rest_field_readable?/3`'s bare-`status` pass.
  defp path_readable?(schema, "content." <> _ = path, ctx),
    do: Envelope.field_readable?(schema, content_path(path), ctx)

  defp path_readable?(schema, path, ctx), do: Envelope.rest_field_readable?(schema, path, ctx)

  defp target_schema(target, dataset, opts) do
    case Schema.get_schema_for_redaction(target, dataset, opts) do
      {:ok, schema} -> schema
      :error -> nil
    end
  end

  defp schema!(type, dataset, opts) when is_binary(type) do
    case Schema.get_schema_for_redaction(type, dataset, opts) do
      {:ok, schema} -> schema
      :error -> raise refusal!("the listed type declares no schema")
    end
  end

  defp schema!(_type, _dataset, _opts), do: raise(refusal!("it needs a single listed type"))

  defp resolve!(field, schema) do
    case targets(field, schema) do
      {:ok, ref, path, targets} -> {ref, path, targets}
      {:error, why} -> raise refusal!(why)
    end
  end

  # The builder-side refusal never echoes the field (see InvalidFilterError).
  defp refusal!(why),
    do: %InvalidFilterError{field: nil, op: "->", message: "filter through a reference: #{why}"}

  # `{:ok, ref, target_path, target_types}` or `{:error, why}`.
  defp targets(field, schema) do
    with {:ok, ref, path} <- split_path(field),
         {:ok, types} <- reference_targets(schema, ref) do
      {:ok, ref, path, types}
    end
  end

  defp split_path(field) do
    case String.split(field, @arrow) do
      [ref, path] ->
        cond do
          not Regex.match?(@ref_field, ref) ->
            {:error, "the left of -> must name a top-level reference field"}

          not Regex.match?(@target_path, path) ->
            {:error, "the right of -> must name a field of the referenced document"}

          pseudo_field?(path) ->
            {:error, "the right of -> must name a concrete field of the referenced document"}

          true ->
            {:ok, ref, path}
        end

      parts ->
        {:error, "one hop only (<reference>-><field>); #{length(parts) - 1} hops were given"}
    end
  end

  # A `_` name other than a promoted column, also behind `content.`.
  defp pseudo_field?(path) do
    root = path |> content_path() |> String.split(".") |> hd()

    String.starts_with?(root, "_") and
      (String.starts_with?(path, "content.") or root not in @system_fields)
  end

  defp reference_targets(schema, ref) do
    fields = if is_map(schema), do: Map.get(schema, :fields) || [], else: []

    case Enum.find(fields, &(&1["name"] == ref)) do
      %{"type" => "reference"} = field ->
        case reference_types(field) do
          [] -> {:error, "#{inspect(ref)} names no target type"}
          types -> {:ok, types}
        end

      nil ->
        {:error, "#{inspect(ref)} is not a field of this type"}

      _other ->
        {:error, "#{inspect(ref)} is not a single reference field"}
    end
  end

  # The target vocabulary `?expand=` reads: `refType`, `to` and `refTypes`.
  defp reference_types(field) do
    ([field["refType"]] ++ type_names(field["to"]) ++ type_names(field["refTypes"]))
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.uniq()
  end

  defp type_names(list) when is_list(list),
    do:
      Enum.map(list, fn
        %{"type" => t} -> t
        t -> t
      end)

  defp type_names(t) when is_binary(t), do: [t]
  defp type_names(_), do: []
end
