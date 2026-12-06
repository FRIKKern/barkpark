defmodule Barkpark.Search.IndxRetrieverTypeOffsetTest do
  @moduledoc """
  The Indx retriever honours `:type`, `:types` and `:offset` the way
  `DocumentsRetriever` does.

  `QueryPipeline.search_documents/5` hands every retriever the caller's type,
  type allowlist and offset. The Indx retriever read none of them, so
  `?engine=indx&type=post` returned every type and `offset=50` served page 1
  again. The engine is faked (no Indx runs in test) to return three posts and
  two pages, interleaved, in a fixed ranked order.
  """
  use Barkpark.DataCase, async: false

  alias Barkpark.Content
  alias Barkpark.Content.CallerContext
  alias Barkpark.Plugins.Indx.Indexer
  alias Barkpark.Plugins.Indx.Retriever, as: IndxRetriever
  alias Barkpark.Search.{QueryParser, SurfaceConfigs}

  @ds "indx_type_offset"
  @term "medlar"
  @pointer_term {Indexer, :live_dataset}

  # Engine rank order: post-1, page-1, post-2, page-2, post-3.
  @ranked [
    {"post-1", "post"},
    {"page-1", "page"},
    {"post-2", "post"},
    {"page-2", "page"},
    {"post-3", "post"}
  ]

  defmodule FivePostsAndPagesClient do
    def search_full(_dataset, _text, _opts) do
      {:ok,
       %{
         records: Enum.map(1..5, &%{"documentKey" => &1}),
         facets: %{},
         truncation_index: nil
       }}
    end

    def get_json(_dataset, _keys, _opts) do
      {:ok,
       [
         %{"_id" => "post-1", "_type" => "post"},
         %{"_id" => "page-1", "_type" => "page"},
         %{"_id" => "post-2", "_type" => "post"},
         %{"_id" => "page-2", "_type" => "page"},
         %{"_id" => "post-3", "_type" => "post"}
       ]}
    end
  end

  setup do
    ws = Barkpark.Tenancy.get_default_workspace()
    project = Barkpark.Tenancy.get_default_project()
    scope = [workspace_id: ws.id, project_id: project.id]

    prior = :persistent_term.get(@pointer_term, %{})
    on_exit(fn -> :persistent_term.put(@pointer_term, prior) end)
    key = Indexer.index_key(@ds, scope)
    :persistent_term.put(@pointer_term, Map.put(prior, key, %{dataset: "indx-type-offset-live"}))

    SurfaceConfigs.seed_defaults!()

    for type <- ["post", "page"] do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => type, "title" => type, "visibility" => "public"},
          @ds,
          scope
        )
    end

    # Every title starts with the query term, so the title re-rank puts all
    # five in one tier and keeps the engine's order.
    for {id, type} <- @ranked do
      {:ok, _} =
        Content.create_document(type, %{"doc_id" => id, "title" => "#{@term} #{id}"}, @ds, scope)

      {:ok, _} = Content.publish_document(id, type, @ds, scope)
    end

    %{scope: scope}
  end

  defp search(scope, opts) do
    {hits, total, _meta} =
      IndxRetriever.search(
        @ds,
        QueryParser.parse(@term),
        SurfaceConfigs.get("documents", @ds),
        opts ++
          [
            perspective: :published,
            caller_context: CallerContext.anonymous(),
            client: FivePostsAndPagesClient
          ] ++ scope
      )

    {Enum.map(hits, & &1.doc_id), total}
  end

  test "with no type, offset or limit every hit comes back in rank order", %{scope: scope} do
    assert search(scope, []) == {Enum.map(@ranked, &elem(&1, 0)), 5}
  end

  test "type post returns only posts, and the total counts only posts", %{scope: scope} do
    assert search(scope, type: "post") == {["post-1", "post-2", "post-3"], 3}
  end

  test "a types allowlist keeps only the listed types", %{scope: scope} do
    assert search(scope, types: ["page"]) == {["page-1", "page-2"], 2}
  end

  test "limit 2 offset 2 returns the third ranked hit onwards", %{scope: scope} do
    assert search(scope, limit: 2, offset: 2) == {["post-2", "page-2"], 5}
  end

  test "type post with limit 2 offset 2 returns the third ranked post", %{scope: scope} do
    assert search(scope, type: "post", limit: 2, offset: 2) == {["post-3"], 3}
  end

  test "a negative offset reads as 0", %{scope: scope} do
    assert search(scope, type: "post", limit: 1, offset: -5) == {["post-1"], 3}
  end
end
