defmodule Barkpark.Search.PaperTitles do
  @moduledoc false

  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Content.{BoundBodyQuery, BoundValues, CallerContext, Document, Envelope}
  alias Barkpark.Content.Papers.ReaderTitle
  alias Barkpark.Content.WriteScope
  alias Barkpark.Repo

  @batch_size 100
  @projection_limit 2_000

  # Indx scores one corpus and caps it before type filtering. Even a paper
  # outside the requested type can displace another hit. A schema or target
  # may change between builds, so check the whole tenant before using it.
  def shared?(dataset, opts) do
    tenant = Keyword.take(opts, [:workspace_id, :project_id, :memoize])

    WriteScope.request_memo(opts, {:indx_titles, dataset, tenant}, fn ->
      papers = Content.Query.corpus_scope_ids_query(["paper"], dataset, tenant)

      case schema(dataset, tenant) do
        %{visibility: "public"} = schema ->
          unrestricted?(schema, CallerContext.anonymous()) and
            not Repo.exists?(where(papers, ^ReaderTitle.bindings())) and
            match?(%{stale: 0, partial: false}, ReaderTitle.saved_titles(papers))

        _ ->
          not Repo.exists?(papers)
      end
    end)
  end

  defp schema(dataset, opts) do
    case Content.Schema.get_schema_for_redaction("paper", dataset, opts) do
      {:ok, schema} -> schema
      :error -> nil
    end
  end

  defp unrestricted?(schema, caller) do
    Envelope.paper_headings_readable?(schema, caller) and
      Envelope.bound_source_readable?(schema, "title", caller, nil)
  end

  # A Studio lookup has already narrowed the candidates by title and access.
  # Its result is query-specific and must never seed the recovery-pass memo.
  def readable(query, type, dataset, opts) do
    caller = BoundBodyQuery.caller(opts[:caller_context])

    if type in [nil, "paper"] and not BoundBodyQuery.privileged?(caller) do
      {policy, _} = scoped_policy(query, dataset, opts, caller, nil)
      where(query, ^dynamic([d], not (^ReaderTitle.hidden(policy))))
    else
      query
    end
  end

  # All recovery passes share the same base before text and field filters.
  def policy(query, dataset, opts) do
    type = opts[:type]
    types = opts[:types]
    caller = BoundBodyQuery.caller(opts[:caller_context])

    cond do
      opts[:shared_index] != true ->
        ReaderTitle.policy_with_partial(type, dataset, opts)

      type not in [nil, "paper"] ->
        {:open, false}

      BoundBodyQuery.privileged?(caller) ->
        {:open, false}

      is_list(types) and types != [] and "paper" not in types ->
        {:open, false}

      true ->
        scope = Keyword.take(opts, [:workspace_id, :project_id, :dataset_id, :grant_scoped])
        limit = projection_limit()
        key = {:indx_paper_titles, dataset, scope, caller, opts[:perspective], limit}

        WriteScope.request_memo(opts, key, fn ->
          scoped_policy(query, dataset, opts, caller, limit)
        end)
    end
  end

  # Only a smaller configured budget may override the ceiling. Never accept
  # a limit from request parameters.
  defp projection_limit do
    case Application.get_env(:barkpark, :paper_title_projection_limit) do
      n when is_integer(n) and n in 1..@projection_limit -> n
      _ -> @projection_limit
    end
  end

  defp scoped_policy(query, dataset, opts, caller, limit) do
    schema = schema(dataset, opts)
    perspective = Keyword.get(opts, :perspective, :published)

    cond do
      # A visible heading can coexist with private text in cached copies.
      # Recheck every paper without those copies, as ReaderTitle.policy/3 does.
      not Envelope.paper_headings_readable?(schema, caller) ->
        {:restricted_blocks, false}

      not Envelope.content_field_readable?(schema, "title", caller, caller.user_id) ->
        {:private, false}

      Envelope.bound_source_readable?(schema, "title", caller, nil) ->
        bound = where(query, ^ReaderTitle.bindings())
        {keys, partial?} = readable_revisions(bound, schema, caller, perspective, limit)
        # Scan the tenant, never a query a title predicate already narrowed:
        # what the capped scan reaches must not depend on a stored title.
        saved = ReaderTitle.saved_titles(Content.Query.scope_as_id_read(Document, dataset, opts))
        {{:bindings, keys ++ saved.keys}, partial? or saved.partial}

      true ->
        {keys, partial?} = readable_revisions(query, schema, caller, perspective, limit)
        {{:projected, keys}, partial?}
    end
  end

  # Select only the tree the envelope uses. Keep legacy bodies under their
  # own field so promotion applies both the source and destination rules.
  defp readable_revisions(base, schema, caller, perspective, limit) do
    query =
      base
      |> where([d], d.type == "paper")
      |> order_by([d], asc: d.id)
      |> select([d], %{
        id: d.id,
        rev: d.rev,
        type: d.type,
        doc_id: d.doc_id,
        title: d.title,
        inserted_at: d.inserted_at,
        updated_at: d.updated_at,
        owner_id: d.owner_id,
        workspace_id: d.workspace_id,
        project_id: d.project_id,
        dataset: d.dataset,
        dataset_id: d.dataset_id,
        content:
          fragment(
            """
            jsonb_build_object('title', ?->'title', 'blocks', ?->'blocks', 'body', CASE
              WHEN jsonb_typeof(?->'blocks') = 'array' THEN NULL
              WHEN jsonb_typeof(?->'body') IN ('array', 'string') THEN ?->'body'
              ELSE jsonb_build_object('blocks', ?->'body'->'blocks') END)
            """,
            d.content,
            d.content,
            d.content,
            d.content,
            d.content,
            d.content
          )
      })

    collect_readable(query, schema, caller, perspective, limit, nil, [])
  end

  # The Indx scan is ordered by ID before any title-dependent predicate.
  # Fetch one extra row on the last page to distinguish exact fit from
  # overflow. Never resolve or render that row. Studio has already narrowed
  # its own lookup by title and must not displace hits based on hidden matches.
  defp collect_readable(query, schema, caller, perspective, remaining, cursor, acc) do
    page = if cursor, do: where(query, [d], d.id > ^cursor), else: query
    last? = is_integer(remaining) and remaining <= @batch_size
    size = if last?, do: remaining + 1, else: @batch_size
    page = Repo.all(limit(page, ^size))
    {rows, extra} = if last?, do: Enum.split(page, remaining), else: {page, []}

    # A target may be public in one project and private in another. Resolve
    # all targets once per tenant and batch, as in the revision reader.
    acc =
      rows
      |> Enum.group_by(&{&1.workspace_id, &1.project_id, &1.dataset_id, &1.dataset})
      |> Enum.reduce(acc, fn {_, group}, keys ->
        visible = BoundValues.visible_for_versions(group, caller, perspective)

        Enum.reduce(group, keys, fn row, keys ->
          fields = Envelope.render(row, schema, caller, perspective, visible: visible)

          if is_binary(row.rev) and ReaderTitle.readable?(row, fields) do
            [row.id <> ":" <> row.rev | keys]
          else
            keys
          end
        end)
      end)

    if last? or length(rows) < @batch_size do
      {acc, extra != []}
    else
      last = List.last(rows).id
      left = if remaining, do: remaining - @batch_size
      collect_readable(query, schema, caller, perspective, left, last, acc)
    end
  end
end
