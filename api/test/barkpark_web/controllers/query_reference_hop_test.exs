defmodule BarkparkWeb.QueryReferenceHopTest do
  @moduledoc """
  Filter and sort through ONE reference hop (task-062d72c129fae3a9, #23011):
  `?filter[author->name][eq]=Ada` and `?order=series->title:asc` read a field
  of the referenced document. A target that is missing, deleted, in another
  tenant or not visible under the active perspective reads as null.
  """
  use BarkparkWeb.ConnCase, async: true

  alias Barkpark.{Auth, Content, Repo, TenancyFixtures}

  @index "documents_doc_id_type_dataset_id_index"

  defp schemas!(dataset, opts \\ []) do
    for {name, fields} <- [
          {"author", [%{"name" => "name", "type" => "string"}]},
          {"series", [%{"name" => "title", "type" => "string"}]},
          {"post",
           [
             %{"name" => "title", "type" => "string"},
             %{"name" => "author", "type" => "reference", "refType" => "author"},
             %{"name" => "series", "type" => "reference", "to" => [%{"type" => "series"}]},
             %{
               "name" => "tags",
               "type" => "arrayOf",
               "of" => %{"type" => "reference", "refType" => "author"}
             }
           ]}
        ] do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => name, "title" => name, "visibility" => "public", "fields" => fields},
          dataset,
          opts
        )
    end
  end

  defp published!(type, attrs, dataset, opts \\ []) do
    {:ok, _} = Content.create_document(type, attrs, dataset, opts)
    {:ok, _} = Content.publish_document(attrs["_id"], type, dataset, opts)
  end

  # One dataset per test: the fixtures reuse ids, and async tests writing the
  # same unique (doc_id, type, dataset_id) keys would wait on each other.
  setup do
    ds = "qhop_#{System.unique_integer([:positive])}"
    schemas!(ds)

    published!("author", %{"_id" => "au1", "name" => "Ada"}, ds)
    published!("author", %{"_id" => "au2", "name" => "Bo"}, ds)
    # A draft edit over a published author: `Bob` under drafts, `Bo` published.
    {:ok, _} = Content.upsert_document("author", %{"_id" => "drafts.au2", "name" => "Bob"}, ds)
    # Never published: a draft only.
    {:ok, _} = Content.create_document("author", %{"_id" => "au3", "name" => "Cy"}, ds)
    # Published, then deleted.
    published!("author", %{"_id" => "au4", "name" => "Dee"}, ds)
    {:ok, _} = Content.delete_document("au4", "author", ds)

    published!("series", %{"_id" => "s1", "title" => "Alpha"}, ds)
    published!("series", %{"_id" => "s2", "title" => "Beta"}, ds)
    {:ok, _} = Content.create_document("series", %{"_id" => "s3", "title" => "Gamma"}, ds)

    posts = [
      {"p1", %{"author" => "au1", "series" => "s2"}},
      {"p2", %{"author" => "au2", "series" => "s1"}},
      {"p3", %{"author" => "au3", "series" => "s3"}},
      {"p4", %{"author" => "au4"}},
      {"p5", %{}},
      {"p6", %{"author" => %{"_ref" => "au1", "_type" => "reference"}}},
      {"p7", %{"author" => "drafts.au2"}}
    ]

    for {id, content} <- posts,
        do: published!("post", Map.merge(content, %{"_id" => id, "title" => "post #{id}"}), ds)

    raw = "qhop-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "hop token", ds, ["read", "write"])
    {:ok, raw: {raw, ds}}
  end

  defp query(conn, {raw, ds}, qs) do
    conn
    |> Plug.Conn.put_req_header("authorization", "Bearer " <> raw)
    |> get("/v1/data/query/#{ds}/post?" <> qs)
  end

  defp ids(conn, raw, qs),
    do:
      query(conn, raw, qs)
      |> json_response(200)
      |> get_in(["result", "documents"])
      |> Enum.map(& &1["_id"])

  defp sorted_ids(conn, raw, qs), do: ids(conn, raw, qs) |> Enum.sort()

  test "the query guide filters by author and sorts by series in one request",
       %{conn: conn, raw: raw} do
    guide = Path.expand("../../../../docs/contracts/query-surface-limits.md", __DIR__)
    assert [_, qs] = Regex.run(~r/^\?(filter\[\S+&order=\S+)$/m, File.read!(guide))

    # Alpha precedes Beta. Posts without a series come last, in ID order.
    assert ids(conn, raw, qs) == ["p2", "p1", "p6", "p7"]
  end

  describe "filter through one reference hop" do
    test "eq reads the referenced document, string and _ref spellings alike",
         %{conn: conn, raw: raw} do
      assert sorted_ids(conn, raw, "perspective=published&filter[author->name][eq]=Ada") ==
               ["p1", "p6"]

      # A reference spelled `drafts.au2` resolves published-first, like ?expand=.
      assert sorted_ids(conn, raw, "perspective=published&filter[author->name][eq]=Bo") ==
               ["p2", "p7"]
    end

    test "the standard ops work through the hop", %{conn: conn, raw: raw} do
      assert sorted_ids(conn, raw, "perspective=published&filter[author->name][in]=Ada,Bo") ==
               ["p1", "p2", "p6", "p7"]

      assert sorted_ids(conn, raw, "perspective=published&filter[author->name][startsWith]=a") ==
               ["p1", "p6"]

      assert sorted_ids(conn, raw, "perspective=published&filter[author->name][neq]=Ada") ==
               ["p2", "p7"]

      assert sorted_ids(conn, raw, "perspective=published&filter[series->title][gt]=Alpha") ==
               ["p1"]

      assert sorted_ids(conn, raw, "perspective=published&filter[author->_id][eq]=au1") ==
               ["p1", "p6"]
    end

    test "a hop composes with a plain filter and inside $or", %{conn: conn, raw: raw} do
      assert sorted_ids(
               conn,
               raw,
               "perspective=published&filter[author->name][eq]=Ada&filter[title]=post%20p6"
             ) == ["p6"]

      assert sorted_ids(
               conn,
               raw,
               "perspective=published&filter[$or][0][author->name][eq]=Ada" <>
                 "&filter[$or][1][series->title][eq]=Alpha"
             ) == ["p1", "p2", "p6"]
    end

    # The planner picks the lookup on its own: with thousands of authors and
    # fresh statistics, reading the target type whole costs more than one
    # `doc_id` probe per listed post. No `enable_*` switch is touched.
    test "a filter through one hop probes the (doc_id, type, dataset_id) index",
         %{raw: {_raw, ds}} do
      seed_authors!(ds, 3_000)
      Repo.query!("ANALYZE documents")

      query =
        Content.Query.matched_query("post", ds,
          perspective: :published,
          filter_map: %{"author->name" => %{"eq" => "Ada"}}
        )

      assert query |> Repo.all() |> Enum.map(& &1.doc_id) |> Enum.sort() == ["p1", "p6"]

      nodes = explain_nodes(query)
      index_names = nodes |> Enum.map(& &1["Index Name"]) |> Enum.reject(&is_nil/1)

      probes =
        for %{"Index Name" => @index, "Index Cond" => cond} <- nodes,
            cond =~ "doc_id" and cond =~ "regexp_replace",
            do: cond

      assert probes != [],
             "the hop does not probe #{@index} on the target doc_id " <>
               "(indexes in plan: #{inspect(index_names)})"
    end
  end

  describe "sort through one reference hop" do
    test "asc and desc order by the target's field, nulls as a missing field sorts",
         %{conn: conn, raw: raw} do
      asc = ids(conn, raw, "perspective=published&order=series->title:asc,_id:asc")
      assert Enum.take(asc, 2) == ["p2", "p1"]
      assert Enum.drop(asc, 2) == ["p3", "p4", "p5", "p6", "p7"]

      desc = ids(conn, raw, "perspective=published&order=series->title:desc,_id:asc")
      assert Enum.take(desc, 5) == ["p3", "p4", "p5", "p6", "p7"]
      assert Enum.drop(desc, 5) == ["p1", "p2"]
    end

    test "a bare hop spec sorts ascending", %{conn: conn, raw: raw} do
      assert conn |> ids(raw, "perspective=published&order=series->title") |> Enum.take(2) ==
               ["p2", "p1"]
    end

    test "drafts perspective sorts by the draft target", %{conn: conn, raw: raw} do
      asc = ids(conn, raw, "perspective=drafts&order=series->title:asc,_id:asc")
      assert Enum.take(asc, 3) == ["p2", "p1", "p3"]
    end
  end

  describe "missing or unpublished targets behave as null" do
    test "is null holds for missing, deleted and unpublished targets", %{conn: conn, raw: raw} do
      assert sorted_ids(conn, raw, "perspective=published&filter[author->name][is]=null") ==
               ["p3", "p4", "p5"]

      assert sorted_ids(conn, raw, "perspective=published&filter[author->name][is]=notnull") ==
               ["p1", "p2", "p6", "p7"]
    end

    test "neqOrMissing keeps them, eq never matches them", %{conn: conn, raw: raw} do
      assert sorted_ids(conn, raw, "perspective=published&filter[author->name][neqOrMissing]=Ada") ==
               ["p2", "p3", "p4", "p5", "p7"]

      assert sorted_ids(conn, raw, "perspective=published&filter[author->name][eq]=Cy") == []
      assert sorted_ids(conn, raw, "perspective=published&filter[author->name][eq]=Dee") == []
    end

    test "under drafts the draft target is read", %{conn: conn, raw: raw} do
      assert sorted_ids(conn, raw, "perspective=drafts&filter[author->name][eq]=Cy") == ["p3"]

      assert sorted_ids(conn, raw, "perspective=drafts&filter[author->name][eq]=Bob") == [
               "p2",
               "p7"
             ]

      assert sorted_ids(conn, raw, "perspective=drafts&filter[author->name][eq]=Bo") == []
    end

    test "a target in another workspace is null" do
      ws_a = TenancyFixtures.create_workspace!()
      ws_b = TenancyFixtures.create_workspace!()
      ds = "qhop_tenant_ds"
      a = [workspace_id: ws_a.id]
      b = [workspace_id: ws_b.id]

      schemas!(ds, a)
      schemas!(ds, b)
      published!("author", %{"_id" => "auX", "name" => "Eve"}, ds, b)
      published!("author", %{"_id" => "auA", "name" => "Eve"}, ds, a)
      published!("post", %{"_id" => "pa1", "title" => "x", "author" => "auX"}, ds, a)
      published!("post", %{"_id" => "pa2", "title" => "y", "author" => "auA"}, ds, a)

      read = fn ops ->
        "post"
        |> Content.list_documents(
          ds,
          a ++ [perspective: :published, filter_map: %{"author->name" => ops}]
        )
        |> Enum.map(& &1.doc_id)
        |> Enum.sort()
      end

      assert read.(%{"eq" => "Eve"}) == ["pa2"]
      assert read.(%{"is" => "null"}) == ["pa1"]
    end
  end

  describe "refusals" do
    test "more than one hop is a 400 on filter and a 422 on order", %{conn: conn, raw: raw} do
      body = query(conn, raw, "filter[author->name->x][eq]=1") |> json_response(400)
      assert body["error"]["code"] == "invalid_filter"
      assert body["error"]["message"] =~ "one hop"

      body = query(conn, raw, "order=author->name->x:asc") |> json_response(422)
      assert inspect(body) =~ "one hop"
    end

    test "a field that is not a single reference is refused", %{conn: conn, raw: raw} do
      for field <- ["title->x", "tags->name", "nope->x"] do
        body = query(conn, raw, "filter[#{field}][eq]=1") |> json_response(400)
        assert body["error"]["code"] == "invalid_filter", field
      end

      query(conn, raw, "order=title->x:asc") |> json_response(422)
    end

    test "a malformed target path or an op without a hop arm is refused",
         %{conn: conn, raw: raw} do
      query(conn, raw, "filter[author->][eq]=1") |> json_response(400)
      query(conn, raw, "filter[author->na%20me][eq]=1") |> json_response(400)
      query(conn, raw, "filter[author->name][has]=x") |> json_response(400)
    end
  end

  describe "R1 review regressions" do
    # P1: `_references` (and any other `_` pseudo-field) reads the target's
    # whole stored content, hidden reference fields included.
    test "a whole-document pseudo-field is refused on a hop", %{conn: conn, raw: raw} do
      for field <- ["author->_references", "author->_all", "author->content._references"] do
        body = query(conn, raw, "filter[#{field}][eq]=secret-id") |> json_response(400)
        assert body["error"]["code"] == "invalid_filter", field
        query(conn, raw, "order=#{field}:asc") |> json_response(422)
      end

      # The promoted columns stay readable.
      assert sorted_ids(conn, raw, "perspective=published&filter[author->_type][eq]=author") ==
               ["p1", "p2", "p6", "p7"]
    end

    # P1: `content.body` is the bound body `body`; the gate must see it so.
    test "a bound body behind content. reads as null to an unprivileged caller",
         %{conn: conn, raw: {_, ds} = raw} do
      {:ok, _} =
        Content.upsert_document("author", %{"_id" => "au1", "name" => "Ada", "body" => "zzz"}, ds)

      {:ok, _} =
        Content.upsert_document("author", %{"_id" => "au2", "name" => "Bo", "body" => "aaa"}, ds)

      {:ok, _} = Content.publish_document("au1", "author", ds)
      {:ok, _} = Content.publish_document("au2", "author", ds)

      for path <- ["content.body", "body"] do
        assert sorted_ids(conn, raw, "perspective=published&filter[author->#{path}][eq]=aaa") ==
                 [],
               path

        assert ids(conn, raw, "perspective=published&order=author->#{path}:asc,_id:desc") ==
                 ids(conn, raw, "perspective=published&order=_id:desc"),
               path
      end
    end

    # P1: a stored `drafts.drafts.au2` must not reach the draft `drafts.au2`
    # under the published perspective.
    test "published never resolves a draft row, however the ref is prefixed",
         %{conn: conn, raw: {_, ds} = raw} do
      published!(
        "post",
        %{"_id" => "p8", "title" => "post p8", "author" => "drafts.drafts.au2"},
        ds
      )

      assert sorted_ids(conn, raw, "perspective=published&filter[author->name][eq]=Bob") == []
      assert "p8" in ids(conn, raw, "perspective=published&filter[author->name][is]=null")
    end

    # P2: one id in two target types must not repeat the listing row.
    test "a polymorphic reference keeps one row per document", %{conn: conn, raw: {tok, ds}} do
      fields = [
        %{"name" => "title", "type" => "string"},
        %{
          "name" => "who",
          "type" => "reference",
          "to" => [%{"type" => "author"}, %{"type" => "series"}]
        }
      ]

      {:ok, _} =
        Content.upsert_schema(
          %{"name" => "note", "title" => "note", "visibility" => "public", "fields" => fields},
          ds,
          []
        )

      published!("author", %{"_id" => "dup", "name" => "Same"}, ds)
      published!("series", %{"_id" => "dup", "title" => "x", "name" => "Same"}, ds)
      published!("note", %{"_id" => "n1", "title" => "n1", "who" => "dup"}, ds)
      published!("note", %{"_id" => "n2", "title" => "n2", "who" => "au1"}, ds)

      note_ids = fn qs ->
        conn
        |> Plug.Conn.put_req_header("authorization", "Bearer " <> tok)
        |> get("/v1/data/query/#{ds}/note?perspective=published&" <> qs)
        |> json_response(200)
        |> get_in(["result", "documents"])
        |> Enum.map(& &1["_id"])
      end

      assert note_ids.("order=who->name:asc,_id:asc") == ["n2", "n1"]
      assert note_ids.("order=who->name:asc,_id:asc&limit=1") |> length() == 1
      assert Enum.sort(note_ids.("filter[who->name][eq]=Same")) == ["n1"]
    end

    # P2: a hop order the grammar cannot parse is a 422, never a crash.
    test "an unparseable hop order is a 422", %{conn: conn, raw: raw} do
      query(conn, raw, "order=author->na%0Ame") |> json_response(422)
      query(conn, raw, "order=author->name%0A") |> json_response(422)
      query(conn, raw, "filter[author->name%0A][eq]=x") |> json_response(400)
    end
  end

  describe "R2 review regressions" do
    # P1: `content.status` is authored JSON, not the public lifecycle column.
    test "a private authored content.status is not observable through a hop",
         %{conn: conn, raw: {_, ds} = raw} do
      fields = [
        %{"name" => "name", "type" => "string"},
        %{"name" => "status", "type" => "string", "private" => true}
      ]

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "author",
            "title" => "author",
            "visibility" => "public",
            "fields" => fields
          },
          ds,
          []
        )

      {:ok, _} =
        Content.upsert_document(
          "author",
          %{"_id" => "au1", "name" => "Ada", "status" => "zzz"},
          ds
        )

      {:ok, _} =
        Content.upsert_document(
          "author",
          %{"_id" => "au2", "name" => "Bo", "status" => "aaa"},
          ds
        )

      {:ok, _} = Content.publish_document("au1", "author", ds)
      {:ok, _} = Content.publish_document("au2", "author", ds)

      assert sorted_ids(conn, raw, "perspective=published&filter[author->content.status][eq]=aaa") ==
               []

      assert ids(conn, raw, "perspective=published&order=author->content.status:asc,_id:desc") ==
               ids(conn, raw, "perspective=published&order=_id:desc")
    end

    # P2: every promoted column sorts by its selected column, like `_id`.
    test "_type, _createdAt and _updatedAt sort by the target's columns",
         %{conn: conn, raw: {_, ds} = raw} do
      # Touch au1 so it is updated last; au2 stays the older edit.
      Process.sleep(5)
      {:ok, _} = Content.upsert_document("author", %{"_id" => "au1", "name" => "Ada!"}, ds)
      {:ok, _} = Content.publish_document("au1", "author", ds)

      base = "perspective=published&filter[author->_type][eq]=author"

      assert ids(conn, raw, base <> "&order=author->_updatedAt:desc,_id:asc") ==
               ["p1", "p6", "p2", "p7"]

      assert ids(conn, raw, base <> "&order=author->_createdAt:asc,_id:asc") ==
               ["p1", "p6", "p2", "p7"]

      assert ids(conn, raw, base <> "&order=author->_type:asc,_id:desc") ==
               ["p7", "p6", "p2", "p1"]
    end
  end

  defp seed_authors!(ds, n) do
    like = Repo.get_by!(Content.Document, doc_id: "au1", type: "author", dataset: ds)
    now = DateTime.utc_now()

    rows =
      for i <- 1..n do
        like
        |> Map.take([:type, :dataset, :dataset_id, :workspace_id, :project_id, :status])
        |> Map.merge(%{
          id: Ecto.UUID.generate(),
          doc_id: "bulk-au-#{i}",
          rev: "bulk-#{i}",
          title: "bulk #{i}",
          content: %{"name" => "bulk #{i}"},
          inserted_at: now,
          updated_at: now
        })
      end

    rows |> Enum.chunk_every(1_000) |> Enum.each(&Repo.insert_all(Content.Document, &1))
  end

  defp explain_nodes(query) do
    {sql, params} = Ecto.Adapters.SQL.to_sql(:all, Repo, query)
    %{rows: [[[plan]]]} = Repo.query!("EXPLAIN (FORMAT JSON) " <> sql, params)
    plan_nodes(plan)
  end

  defp plan_nodes(value) when is_list(value), do: Enum.flat_map(value, &plan_nodes/1)

  defp plan_nodes(value) when is_map(value),
    do: [value | value |> Map.values() |> Enum.flat_map(&plan_nodes/1)]

  defp plan_nodes(_value), do: []
end
