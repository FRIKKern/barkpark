defmodule Barkpark.Search.DocumentsRetrieverBoundedPoolTest do
  @moduledoc """
  Covers the bounded-ranking-pool refactor (Barkpark Cloud P4 / Move B).

  The contract: for a real query (anything that isn't browse), the expensive
  per-row ranking (`ts_rank` + `similarity`) runs on at MOST
  `max(ranking_pool_size, offset + limit)` rows, picked cheaply by how many
  query words start a word of the title or author, then `updated_at DESC`.
  The pool defaults to 500; tests pass a small `ranking_pool_size` and `limit`
  so the bound is observable with a tiny corpus.

  Also confirms:
    * `count` reflects the full match set, NOT the pool — the user-visible
      "matched N" is honest.
    * Browse (empty query) is NOT bounded — its only ORDER BY is cheap and
      its contract is "everything in scope".
    * `EXPLAIN` names the index on `search_vector` for the word match and a
      trigram index on `title` for the title match.
  """
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.Content
  alias Barkpark.Search.DocumentsRetriever
  alias Barkpark.Repo

  @ds "bounded-pool-test"

  defp setup_scope do
    ws = create_workspace!()
    proj = create_project!(ws)
    scope = [workspace_id: ws.id, project_id: proj.id]

    # W10 schema-visibility gate: anonymous searches (no caller_context) are
    # restricted to PUBLIC schema types — seed "post" as one, keeping the gate
    # active while the pool bound stays the behaviour under test.
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "post", "title" => "post", "visibility" => "public"},
        @ds,
        scope
      )

    scope
  end

  defp seed!(scope, title, opts \\ []) do
    doc_id = "bp-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.create_document("post", %{"doc_id" => doc_id, "title" => title}, @ds, scope)

    {:ok, _} = Content.publish_document(doc_id, "post", @ds, scope)
    # Optionally stamp updated_at to a known value so the cheap-signal ordering
    # is deterministic across docs created in the same microsecond.
    if ts = Keyword.get(opts, :updated_at) do
      from(d in Barkpark.Content.Document, where: d.doc_id == ^doc_id)
      |> Repo.update_all(set: [updated_at: ts])
    end

    doc_id
  end

  test "bound respected: pool=2 over 3 matching docs ranks only the 2 newest" do
    scope = setup_scope()

    # Three docs ALL matching "alphagrid" in the title. Stamp distinct
    # updated_at values so the cheap-signal order is deterministic.
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    older = DateTime.add(now, -3600, :second)
    middle = DateTime.add(now, -1800, :second)

    oldest_id = seed!(scope, "Alphagrid Oldest", updated_at: older)
    middle_id = seed!(scope, "Alphagrid Middle", updated_at: middle)
    newest_id = seed!(scope, "Alphagrid Newest", updated_at: now)

    parsed = %{terms: ["alphagrid"], phrases: [], prefixes: [], excludes: []}

    # The pool always holds the requested page (task-c7395e0d27e1121b), so a
    # pool of 2 binds only when the page fits inside it: limit 2, offset 0.
    opts = [ranking_pool_size: 2, limit: 2] ++ scope

    {hits, total, _meta} = DocumentsRetriever.search(@ds, parsed, %{}, opts)
    ids = Enum.map(hits, & &1.doc_id)

    # The full count reflects all 3 matches.
    assert total == 3, "count should reflect full match set, got #{total}"

    # Every title holds the word equally, so the 2 newest (middle + newest)
    # survive the pool and the oldest does not.
    assert newest_id in ids
    assert middle_id in ids
    refute oldest_id in ids, "oldest should have been excluded by the pool bound"
  end

  test "the pool keeps a document whose title holds the word over newer ones that only mention it" do
    scope = setup_scope()
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    titled =
      seed!(scope, "Poolcover handbook", updated_at: DateTime.add(now, -7200, :second))

    for n <- 1..3 do
      doc_id = "bp-body-#{n}-#{System.unique_integer([:positive])}"

      {:ok, _} =
        Content.create_document(
          "post",
          %{"doc_id" => doc_id, "title" => "Other #{n}", "content" => %{"body" => "poolcover"}},
          @ds,
          scope
        )

      {:ok, _} = Content.publish_document(doc_id, "post", @ds, scope)
    end

    parsed = %{terms: ["poolcover"], phrases: [], prefixes: [], excludes: []}

    {hits, total, _} =
      DocumentsRetriever.search(@ds, parsed, %{}, [ranking_pool_size: 1, limit: 1] ++ scope)

    assert total == 4
    assert [%{doc_id: ^titled}] = hits
  end

  test "offset pages past the pool: the pool grows to hold the requested page" do
    scope = setup_scope()

    for i <- 1..12 do
      seed!(scope, "Pagedeep doc #{String.pad_leading("#{i}", 3, "0")}")
    end

    parsed = %{terms: ["pagedeep"], phrases: [], prefixes: [], excludes: []}
    opts = [ranking_pool_size: 5] ++ scope

    pages =
      for offset <- [0, 5, 10] do
        {hits, total, _} =
          DocumentsRetriever.search(@ds, parsed, %{}, [limit: 5, offset: offset] ++ opts)

        assert total == 12
        Enum.map(hits, & &1.doc_id)
      end

    assert Enum.map(pages, &length/1) == [5, 5, 2]
    assert pages |> List.flatten() |> Enum.uniq() |> length() == 12
  end

  test "browse mode is NOT bounded — pool_size irrelevant" do
    scope = setup_scope()
    # Three docs in the dataset; browse should return all regardless of pool.
    for n <- 1..3 do
      seed!(scope, "BrowseDoc#{n}")
    end

    parsed = %{terms: [], phrases: [], prefixes: [], excludes: []}

    {_hits, total, _} =
      DocumentsRetriever.search(@ds, parsed, %{}, [ranking_pool_size: 1] ++ scope)

    assert total == 3
  end

  # The planner matches an index by expression. A test table is too small for it
  # to leave the seq scan on its own, so that is turned off; each half of the
  # match is asked for alone, with no scope beside it that another index serves.
  test "EXPLAIN gate: the word match and the title match each use their own index" do
    assert explain("search_vector @@ plainto_tsquery('english', $1)", "explainplanetary") =~
             "documents_search_vector_idx"

    # Title has two trigram indexes, and on a small table either can win the
    # plan. The one made for this match is asked for by its own name.
    assert explain("title ILIKE $1", "%explainplanetary%") =~ "documents_title_trgm"

    assert %{rows: [[indexdef]]} =
             Repo.query!(
               "SELECT indexdef FROM pg_indexes WHERE indexname = 'documents_title_trgm_idx'"
             )

    assert indexdef =~ "USING gin"
    assert indexdef =~ "gin_trgm_ops"
  end

  defp explain(where, value) do
    {:ok, plan} =
      Repo.transaction(fn ->
        Repo.query!("SET LOCAL enable_seqscan = off")
        Repo.query!("EXPLAIN SELECT id FROM documents WHERE " <> where, [value])
      end)

    plan.rows |> List.flatten() |> Enum.join("\n")
  end
end
