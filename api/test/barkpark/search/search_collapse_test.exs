defmodule Barkpark.Search.SearchCollapseTest do
  @moduledoc """
  task-3bbf99d2bce8ee51 — `collapse=<field>` on search: one hit per value, the
  best-ranked, with group sizes; the total and facets count groups. With
  collapse off the hits are those of the plain search, in its order.
  """
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.Content
  alias Barkpark.Repo
  alias Barkpark.Search.DocumentsRetriever
  alias Barkpark.Search.HitEnvelope

  @ds "search-collapse-test"

  setup do
    ws = create_workspace!()
    scope = [workspace_id: ws.id, project_id: create_project!(ws).id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "book",
          "title" => "Book",
          "visibility" => "public",
          "fields" => [
            %{"name" => "displayName", "type" => "string"},
            %{"name" => "familyId", "type" => "string"},
            %{"name" => "Format", "type" => "string"}
          ]
        },
        @ds,
        scope
      )

    for {id, name, family, format} <- [
          {"b1", "Legemiddelhåndtering for sykepleiere", "f1", "Heftet"},
          {"b2", "Legemiddelhåndtering", "f1", "Lydbok"},
          {"b3", "Legemiddelhåndtering i praksis", "f2", "Heftet"},
          {"b4", "Legemiddelhåndtering og farmakologi", nil, "Ebok"},
          {"b5", "Legemiddelhåndtering legemiddelhåndtering", nil, "Heftet"}
        ] do
      content = %{"displayName" => name, "Format" => format}
      content = if family, do: Map.put(content, "familyId", family), else: content

      {:ok, _} =
        Content.create_document("book", %{"doc_id" => id, "content" => content}, @ds, scope)

      {:ok, _} = Content.publish_document(id, "book", @ds, scope)
    end

    %{scope: scope}
  end

  defp search(scope, opts) do
    Content.search_documents("legemiddelhåndtering", @ds, [type: "book"] ++ opts ++ scope)
  end

  test "the next group is reachable after 5,000 books in one format", %{scope: scope} do
    {[book], _, _} = search(scope, limit: 1)
    now = DateTime.utc_now()

    template =
      book
      |> Map.take([:workspace_id, :project_id, :dataset_id, :dataset, :type, :status])
      |> Map.merge(%{inserted_at: now, updated_at: now})

    rows =
      for i <- 1..5_001 do
        {title, format} =
          if i <= 5_000, do: {"Quillbound A", "Print"}, else: {"Quillbound Z", "Audio"}

        Map.merge(template, %{
          doc_id: "edition-#{i}",
          rev: Content.Writer.generate_rev(),
          title: title,
          content: %{"displayName" => title, "Format" => format}
        })
      end

    for batch <- Enum.chunk_every(rows, 1_000), do: Repo.insert_all(Content.Document, batch)

    opts = [type: "book", order: {{:field, "title", :asc}, nil}, collapse: "Format", limit: 1]

    page = fn offset ->
      Content.search_documents("quillbound", @ds, [offset: offset] ++ opts ++ scope)
    end

    {[first], 2, meta} = page.(0)
    assert first.content["Format"] == "Print"
    assert meta.collapse.counts == %{first.doc_id => 5_000}
    {[last], 2, meta} = page.(1)
    assert last.content["Format"] == "Audio"
    assert meta.collapse.counts == %{last.doc_id => 1}
    assert {[], 2, _} = page.(2)
  end

  test "a missing value stays separate from a group named after the row id", %{scope: scope} do
    {books, 5, _} = search(scope, [])
    missing = Enum.find(books, &(&1.doc_id == "b4"))
    content = %{"displayName" => "Legemiddelhåndtering", "familyId" => missing.id}
    attrs = %{"doc_id" => "b6", "content" => content}
    {:ok, _} = Content.create_document("book", attrs, @ds, scope)
    {:ok, _} = Content.publish_document("b6", "book", @ds, scope)

    {hits, 5, meta} = search(scope, collapse: "familyId")
    assert length(hits) == 5
    assert meta.collapse.counts["b4"] == 1
    assert meta.collapse.counts["b6"] == 1
  end

  test "grouped pages follow the ranked order beyond a two-hit pool", %{scope: scope} do
    parsed = %{terms: ["legemiddelhåndtering"], phrases: [], prefixes: [], excludes: []}
    opts = [type: "book", ranking_pool_size: 2] ++ scope
    {plain, 5, _} = DocumentsRetriever.search(@ds, parsed, %{}, opts)
    expected = Enum.uniq_by(plain, & &1.content["Format"])

    pages =
      for offset <- 0..2 do
        page = [collapse: "Format", limit: 1, offset: offset] ++ opts
        {[hit], 3, _} = DocumentsRetriever.search(@ds, parsed, %{}, page)
        hit
      end

    assert Enum.map(pages, & &1.doc_id) == Enum.map(expected, & &1.doc_id)
  end

  test "a grouped page never points back to itself", %{scope: scope} do
    {hits, _, meta} = search(scope, collapse: "Format", limit: 1)

    for {docs, offset} <- [{[], 1}, {hits, 100_000}] do
      page =
        HitEnvelope.build(docs, 100_002, "legemiddelhåndtering", meta,
          offset: offset,
          caller_context: nil,
          schema_resolver: fn _ -> nil end
        )

      assert page.hasMore == false
      assert page.nextOffset == nil
    end
  end

  test "collapse on a field no two hits share leaves the hits and their order as they were",
       %{scope: scope} do
    {plain, plain_total, _} = search(scope, [])
    # Every hit is its own group: no book holds `missing`.
    {same, same_total, meta} = search(scope, collapse: "missing")

    assert Enum.map(same, & &1.doc_id) == Enum.map(plain, & &1.doc_id)
    assert same == plain
    assert same_total == plain_total
    assert Map.values(meta.collapse.counts) |> Enum.uniq() == [1]
  end

  test "collapse keeps the best-ranked hit of each group, counts groups and sizes them",
       %{scope: scope} do
    {plain, 5, _} = search(scope, [])

    family = %{"b1" => "f1", "b2" => "f1", "b3" => "f2"}

    expected =
      plain
      |> Enum.map(& &1.doc_id)
      |> Enum.uniq_by(&Map.get(family, &1, &1))

    {hits, total, meta} = search(scope, collapse: "familyId", facet_fields: ["Format"])

    assert Enum.map(hits, & &1.doc_id) == expected
    assert total == 4
    f1 = Enum.find(expected, &(Map.get(family, &1) == "f1"))
    assert meta.collapse.counts[f1] == 2
    assert meta.collapse.field == "familyId"

    # A group with members on two formats counts once on each.
    formats = Map.new(meta.facets["fields"]["Format"], &{&1["label"], &1["count"]})
    assert formats == %{"Heftet" => 3, "Lydbok" => 1, "Ebok" => 1}

    {page, 4, _} = search(scope, collapse: "familyId", offset: 1, limit: 2)
    assert Enum.map(page, & &1.doc_id) == Enum.slice(expected, 1, 2)
  end
end
