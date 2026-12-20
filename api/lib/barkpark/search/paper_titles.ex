defmodule Barkpark.Search.PaperTitles do
  @moduledoc false

  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Content.{BoundBodyQuery, BoundValues, CallerContext, Envelope}
  alias Barkpark.Content.Papers.BlockOps
  alias Barkpark.Content.WriteScope
  alias Barkpark.PortableDoc.Projection
  alias Barkpark.Repo

  @batch_size 100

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
            not Repo.exists?(where(papers, ^bindings()))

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
    Enum.all?(~w(title blocks body), &Envelope.bound_source_readable?(schema, &1, caller, nil))
  end

  # A Studio lookup has already narrowed the candidates by title and access.
  # Its result is query-specific and must never seed the recovery-pass memo.
  def readable(query, type, dataset, opts) do
    caller = BoundBodyQuery.caller(opts[:caller_context])

    if type in [nil, "paper"] and not BoundBodyQuery.privileged?(caller) do
      policy = scoped_policy(query, dataset, opts, caller)
      where(query, ^dynamic([d], not (^hidden(policy))))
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
      opts[:shared_index] != true or type not in [nil, "paper"] ->
        :open

      BoundBodyQuery.privileged?(caller) ->
        :open

      is_list(types) and types != [] and "paper" not in types ->
        :open

      true ->
        scope = Keyword.take(opts, [:workspace_id, :project_id, :dataset_id, :grant_scoped])
        key = {:indx_paper_titles, dataset, scope, caller, opts[:perspective]}

        WriteScope.request_memo(opts, key, fn ->
          scoped_policy(query, dataset, opts, caller)
        end)
    end
  end

  defp scoped_policy(query, dataset, opts, caller) do
    schema = schema(dataset, opts)
    perspective = Keyword.get(opts, :perspective, :published)

    cond do
      not Envelope.content_field_readable?(schema, "title", caller, caller.user_id) ->
        :private

      unrestricted?(schema, caller) ->
        bound = where(query, ^bindings())
        {:bindings, readable_revisions(bound, schema, caller, perspective)}

      true ->
        # Even a reader-specific block rule may leave the title source intact.
        {:restricted_blocks, readable_revisions(query, schema, caller, perspective)}
    end
  end

  # Select only the tree the envelope uses. Keep legacy bodies under their
  # own field so promotion applies both the source and destination rules.
  defp readable_revisions(base, schema, caller, perspective) do
    query =
      base
      |> where([d], d.type == "paper")
      |> order_by([d], asc: d.id)
      |> limit(@batch_size)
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
            jsonb_build_object('blocks', ?->'blocks', 'body', CASE
              WHEN jsonb_typeof(?->'blocks') = 'array' THEN NULL
              WHEN jsonb_typeof(?->'body') IN ('array', 'string') THEN ?->'body'
              ELSE jsonb_build_object('blocks', ?->'body'->'blocks') END)
            """,
            d.content,
            d.content,
            d.content,
            d.content,
            d.content
          )
      })

    collect_readable(query, schema, caller, perspective, nil, [])
  end

  defp collect_readable(query, schema, caller, perspective, cursor, acc) do
    page = if cursor, do: where(query, [d], d.id > ^cursor), else: query
    rows = Repo.all(page)

    # A target may be public in one project and private in another. Resolve
    # all targets once per tenant and batch, as in the revision reader.
    acc =
      rows
      |> Enum.group_by(&{&1.workspace_id, &1.project_id, &1.dataset_id, &1.dataset})
      |> Enum.reduce(acc, fn {_, group}, keys ->
        visible = BoundValues.visible_for_versions(group, caller, perspective)

        Enum.reduce(group, keys, fn row, keys ->
          fields = Envelope.render(row, schema, caller, perspective, visible: visible)

          if is_binary(row.rev) and readable?(row, fields) do
            [row.id <> ":" <> row.rev | keys]
          else
            keys
          end
        end)
      end)

    if length(rows) == @batch_size do
      last = List.last(rows).id
      collect_readable(query, schema, caller, perspective, last, acc)
    else
      acc
    end
  end

  @doc """
  Whether a Paper's stored title is usable given its full reader envelope.
  A hidden paragraph can leave the same heading visible. A redacted title
  source stays private even if its fallback happens to equal the column.
  """
  def readable?(%{title: title, content: content}, %{"title" => title} = fields)
      when is_binary(title) do
    title_source(Projection.read_blocks(content)) === title_source(fields["blocks"])
  end

  def readable?(_, _), do: false

  defp title_source(blocks) when is_list(blocks) do
    Enum.find(blocks, &match?(%{"fieldName" => "title"}, &1)) ||
      Enum.find(blocks, &match?(%{"role" => "title"}, &1)) ||
      Enum.find(blocks, &BlockOps.heading_title([&1]))
  end

  defp title_source(_), do: nil

  def filter(query, %{"title" => _}, policy) when policy not in [nil, :open],
    do: where(query, ^dynamic([d], not (^hidden(policy))))

  def filter(query, _, _), do: query

  def order(order, :open), do: order
  def order(specs, policy) when is_list(specs), do: Enum.map(specs, &order(&1, policy))
  def order({:field, "title", dir}, policy), do: {:reader_title, dir, nil, policy}
  def order({:field, "title", dir, coll}, policy), do: {:reader_title, dir, coll, policy}
  def order(spec, _), do: spec

  def column(:open), do: dynamic([d], d.title)

  def column(policy),
    do: dynamic([d], fragment("CASE WHEN NOT ? THEN ? END", ^hidden(policy), d.title))

  # A new or concurrently edited binding has no permission from an older
  # projection. Match both the row and revision.
  def allowed({_, keys}), do: keys
  def allowed(_), do: []

  defmacro hidden_row(row, policy) do
    quote do
      fragment(
        """
        CASE WHEN ? IS DISTINCT FROM 'paper' OR ? THEN false
             WHEN ? THEN true
             WHEN ? AND NOT bp_document_has_portable_doc_bindings(?) THEN false
             ELSE NOT coalesce((?::text || ':' || ?) = ANY(?::text[]), false)
        END
        """,
        unquote(row).type,
        ^(unquote(policy) == :open),
        ^(unquote(policy) == :private),
        ^match?({:bindings, _}, unquote(policy)),
        unquote(row).content,
        unquote(row).id,
        unquote(row).rev,
        type(^Barkpark.Search.PaperTitles.allowed(unquote(policy)), {:array, :string})
      )
    end
  end

  def hidden(policy), do: dynamic([d], hidden_row(d, policy))

  def bindings, do: dynamic([d], fragment("bp_document_has_portable_doc_bindings(?)", d.content))
end
