defmodule Barkpark.Search.PaperTitles do
  @moduledoc false

  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Content.{BoundBodyQuery, BoundValues, CallerContext, Document, Envelope}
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
            not Repo.exists?(bound(papers))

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

  defp bound(query),
    do: where(query, [d], fragment("bp_document_has_portable_doc_bindings(?)", d.content))

  # A missing or unsuitable index and a zero-hit retry all use Postgres.
  # Until it can score a paper without its hidden title, admit only papers
  # whose stored title survives the reader projection. Apply before paging.
  def scope(query, dataset, opts) do
    types = opts[:types] || []

    if opts[:shared_index] == true and (types == [] or "paper" in types),
      do: readable(query, opts[:type], dataset, opts),
      else: query
  end

  def readable(query, type, dataset, opts) do
    caller = BoundBodyQuery.caller(opts[:caller_context])

    if type in [nil, "paper"] and not BoundBodyQuery.privileged?(caller) do
      restrict(query, schema(dataset, opts), caller, dataset, opts)
    else
      query
    end
  end

  defp restrict(query, schema, caller, dataset, opts) do
    if unrestricted?(schema, caller) do
      perspective = Keyword.get(opts, :perspective, :published)
      tenant = Keyword.take(opts, [:workspace_id, :project_id, :grant_scoped])
      key = {:readable_paper_titles, dataset, tenant, caller, perspective}

      allowed =
        WriteScope.request_memo(opts, key, fn ->
          Document
          |> Content.Query.scope_as_id_read(dataset, opts)
          |> where([d], d.type == "paper")
          |> bound()
          |> order_by([d], asc: d.id)
          |> limit(@batch_size)
          |> readable_revisions(schema, caller, perspective, [])
        end)

      where(
        query,
        [d],
        d.type != "paper" or
          not fragment("bp_document_has_portable_doc_bindings(?)", d.content) or
          fragment(
            "(?::text || ':' || ?) = ANY(?::text[])",
            d.id,
            d.rev,
            type(^allowed, {:array, :string})
          )
      )
    else
      where(query, [d], d.type != "paper")
    end
  end

  # A revision that changed since projection has no permission from the old
  # blocks. Resolve targets once per tenant per page, never once per hit.
  defp readable_revisions(query, schema, caller, perspective, acc, cursor \\ nil) do
    page = if cursor, do: where(query, [d], d.id > ^cursor), else: query
    rows = Repo.all(page)

    keys =
      rows
      |> Enum.group_by(&{&1.workspace_id, &1.project_id, &1.dataset_id})
      |> Enum.reduce(acc, fn {_, papers}, keys ->
        visible = BoundValues.visible_for_versions(papers, caller, perspective)

        Enum.reduce(papers, keys, fn paper, keys ->
          fields = Envelope.render(paper, schema, caller, perspective, visible: visible)

          if is_binary(paper.rev) and Map.has_key?(fields, "title") and
               fields["blocks"] === Projection.read_blocks(paper.content),
            do: [paper.id <> ":" <> paper.rev | keys],
            else: keys
        end)
      end)

    if length(rows) == @batch_size do
      readable_revisions(query, schema, caller, perspective, keys, List.last(rows).id)
    else
      keys
    end
  end
end
