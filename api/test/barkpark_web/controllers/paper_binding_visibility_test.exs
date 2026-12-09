defmodule BarkparkWeb.PaperBindingVisibilityTest do
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccountsFixtures

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.{BoundValues, CallerContext, Envelope, Papers}

  @dataset "test"
  @bound "quixotical"
  @fallback "zephyrine"

  setup do
    owner = register_user("binding-owner@example.com").id
    workspace = Tenancy.get_default_workspace()

    {:ok, _} =
      Tenancy.Auth.create_membership(workspace.id, owner, "member", "user")

    paper_schema = %{
      "name" => "paper",
      "title" => "Paper",
      "visibility" => "public",
      "fields" => [%{"name" => "note", "type" => "string"}]
    }

    metric_schema = %{
      "name" => "binding_metric",
      "title" => "Metric",
      "visibility" => "public",
      "fields" => [%{"name" => "reading", "type" => "string"}]
    }

    {:ok, _} = Content.upsert_schema(paper_schema, @dataset)
    {:ok, _} = Content.upsert_schema(metric_schema, @dataset)

    {:ok, _} =
      Content.create_document(
        "binding_metric",
        %{"doc_id" => "binding-target", "title" => "Metric", "reading" => ""},
        @dataset
      )

    {:ok, _} = Content.publish_document("binding-target", "binding_metric", @dataset)

    blocks = [
      %{"id" => "bound", "type" => "field-string", "fieldName" => "note", "value" => @bound},
      %{
        "id" => "inline",
        "type" => "paragraph",
        "content" => [
          %{"type" => "text", "value" => "Ordinary paper prose "},
          %{
            "type" => "valueref",
            "target" => "binding-target",
            "field" => "reading",
            "fallback" => @fallback,
            "children" => [%{"type" => "text", "value" => @fallback}]
          }
        ]
      }
    ]

    {:ok, paper} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          slug: "binding-host",
          dataset: @dataset,
          blocks: blocks
        })
      )

    {:ok, reader} =
      Auth.create_token("binding-reader", "Binding reader", @dataset, ["read"], workspace.id)

    {:ok, _} =
      Auth.create_token("binding-owner", "Binding owner", @dataset, ["read"], workspace.id,
        owner_user_id: owner
      )

    %{
      paper: paper,
      paper_schema: paper_schema,
      metric_schema: metric_schema,
      owner: owner,
      reader: CallerContext.from_token(reader)
    }
  end

  test "a field restriction hides the old bound value in the API, reader and public index",
       %{conn: conn, paper: paper, paper_schema: schema, owner: owner, reader: reader} do
    assert api_doc(conn)["body_html"] =~ @bound
    refute Jason.encode!(BoundValues.for_index(paper.content)) =~ @bound
    {:ok, schema} = restrict(schema, owner)

    hidden = api_doc(conn)
    assert [%{"value" => ""}, _] = hidden["blocks"]
    refute hidden["body_html"] =~ @bound

    hidden = api_doc(bearer("binding-reader"))
    refute Jason.encode!(hidden) =~ @bound

    assert {:ok, html} = Papers.reader_html(paper, @dataset)
    refute html =~ @bound
    assert html =~ "Ordinary paper prose"

    assert {[], 0, _} = Content.search_documents(@bound, @dataset, caller_context: reader)

    authorized = api_doc(bearer("binding-owner"))
    assert [%{"value" => @bound}, _] = authorized["blocks"]
    assert authorized["body_html"] =~ @bound

    owner_only = put_in(schema.fields, [Access.at(0), "visibility"], "owner_only")
    owner_only = Enum.map(owner_only, &Map.drop(&1, ~w(private readable_by)))
    schema = %{schema | fields: owner_only}
    paper = %{paper | owner_id: owner}
    owner_context = %CallerContext{principal_type: :user, user_id: owner}
    assert [%{"value" => @bound}, _] = Envelope.render(paper, schema, owner_context)["blocks"]
    assert [%{"value" => ""}, _] = Envelope.render(paper, schema, reader)["blocks"]
  end

  test "a target field restriction hides both copies of the pinned fallback",
       %{conn: conn, paper: paper, paper_schema: schema, metric_schema: target, owner: owner} do
    assert api_doc(conn)["body_html"] =~ @fallback
    refute Jason.encode!(BoundValues.for_index(paper.content)) =~ @fallback
    {:ok, _} = restrict(target, owner)

    anonymous = api_doc(conn)
    assert get_in(anonymous, ["blocks", Access.at(1), "content", Access.at(1), "fallback"]) == ""
    refute Jason.encode!(anonymous) =~ @fallback

    reader = api_doc(bearer("binding-reader"))
    refute Jason.encode!(reader) =~ @fallback

    export = get(bearer("binding-reader"), "/v1/data/export/#{@dataset}?type=paper")
    assert response(export, 200) =~ "binding-host"
    refute response(export, 200) =~ @fallback

    assert {:ok, html} = Papers.reader_html(paper, @dataset)
    refute html =~ @fallback
    assert html =~ "Ordinary paper prose"

    assert {[], 0, _} =
             Content.search_documents(@fallback, @dataset,
               type: "paper",
               caller_context: CallerContext.anonymous()
             )

    assert {[_], 1, _} = Content.search_documents("ordinary", @dataset)

    authorized = api_doc(bearer("binding-owner"))
    assert authorized["body_html"] =~ @fallback
    assert get_in(authorized, ["body", "html"]) =~ @fallback

    {:ok, schema} = Content.upsert_schema(schema, @dataset)

    content =
      paper.content
      |> Map.drop(~w(excerpt description summary))
      |> Map.put("preview", %{"description" => "Ordinary paper prose " <> @fallback})

    anonymous = Envelope.render(%{paper | content: content}, schema)
    assert get_in(anonymous, ["preview", "description"]) == "Ordinary paper prose"

    {:ok, metric} = Content.get_document("binding-target", "binding_metric", @dataset)
    Repo.update!(Ecto.Changeset.change(metric, owner_id: owner))

    {:ok, _} =
      target
      |> put_in(["fields", Access.at(0), "visibility"], "owner_only")
      |> Content.upsert_schema(@dataset)

    refute api_doc(scoped_conn())["body_html"] =~ @fallback
    assert api_doc(bearer("binding-owner"))["body_html"] =~ @fallback
  end

  test "GROQ redacts pinned text for anonymous readers", %{metric_schema: target, owner: owner} do
    assert groq(scoped_conn())["body_html"] =~ @fallback
    {:ok, _} = restrict(target, owner)

    assert_body_hidden(groq(scoped_conn()))
    assert groq(bearer("binding-owner"))["body_html"] =~ @fallback
  end

  test "GROQ retains the source needed to redact a sliced HTML projection", %{
    metric_schema: target,
    owner: owner
  } do
    query = ~s'*[_type == "paper"] | order(_id asc)[0...1]{body_html}'
    assert groq(scoped_conn(), %{"query" => query})["body_html"] =~ @fallback
    {:ok, _} = restrict(target, owner)

    assert_body_hidden(groq(scoped_conn(), %{"query" => query}))
  end

  test "the drafts perspective keeps a readable draft target's fallback", %{
    metric_schema: target,
    owner: owner
  } do
    {:ok, _} = Content.unpublish_document("binding-target", "binding_metric", @dataset)
    {:ok, _} = restrict(target, owner)

    assert_redacted(api_doc(bearer("binding-owner")))
    assert_redacted(api_doc(bearer("binding-reader"), %{"perspective" => "drafts"}))

    assert api_doc(bearer("binding-owner"), %{"perspective" => "drafts"})["body_html"] =~
             @fallback

    assert_body_hidden(groq(bearer("binding-owner")))
    assert_body_hidden(groq(bearer("binding-reader"), %{"perspective" => "drafts"}))
    assert groq(bearer("binding-owner"), %{"perspective" => "drafts"})["body_html"] =~ @fallback
  end

  test "historical documents use current target visibility", %{
    metric_schema: target,
    owner: owner,
    paper: paper
  } do
    assert historical_doc("binding-reader", paper.rev)["body_html"] =~ @fallback
    {:ok, _} = restrict(target, owner)

    assert_redacted(historical_doc("binding-reader", paper.rev))
    assert historical_doc("binding-owner", paper.rev)["body_html"] =~ @fallback
  end

  test "transaction snapshots use current target visibility", %{
    metric_schema: target,
    owner: owner
  } do
    assert transaction_doc("binding-reader")["body_html"] =~ @fallback
    {:ok, _} = restrict(target, owner)

    assert_redacted(transaction_doc("binding-reader"))
    assert transaction_doc("binding-owner")["body_html"] =~ @fallback
  end

  test "an envelope with unknown scope clears pinned text", %{paper: paper} do
    for field <- [:dataset, :workspace_id] do
      assert_redacted(Envelope.render(Map.put(paper, field, nil)))
    end
  end

  test "search redacts a preview-only projection", %{
    paper: paper,
    metric_schema: target,
    owner: owner
  } do
    preview = %{"description" => "Ordinary paper prose " <> @fallback}

    content =
      paper.content
      |> Map.drop(~w(excerpt description summary))
      |> Map.put("preview", preview)

    Repo.update!(Ecto.Changeset.change(paper, content: content))
    assert preview_hit(scoped_conn())["preview"] == preview
    {:ok, _} = restrict(target, owner)

    assert preview_hit(scoped_conn())["preview"]["description"] == "Ordinary paper prose"
    assert preview_hit(bearer("binding-owner"))["preview"] == preview
  end

  test "the reader changes its ETag when the target field becomes private", %{
    metric_schema: target,
    owner: owner
  } do
    path = "/d/#{@dataset}/papers/binding-host"
    first = get(scoped_conn(), path)
    assert html_response(first, 200) =~ @fallback
    assert [etag] = get_resp_header(first, "etag")
    {:ok, _} = restrict(target, owner)

    refreshed = scoped_conn() |> put_req_header("if-none-match", etag) |> get(path)
    refute html_response(refreshed, 200) =~ @fallback
    assert [new_etag] = get_resp_header(refreshed, "etag")
    refute new_etag == etag
  end

  defp bearer(token), do: put_req_header(scoped_conn(), "authorization", "Bearer " <> token)

  defp groq(conn, params \\ %{}) do
    params = Map.put_new(params, "query", ~s(*[_type == "paper"]{blocks, body_html}))

    assert %{"result" => [doc]} =
             conn
             |> get("/v1/data/groq/#{@dataset}", params)
             |> json_response(200)

    doc
  end

  defp historical_doc(token, revision) do
    assert %{"documents" => [doc]} =
             bearer(token)
             |> get(history_path("documents"), %{"revision" => revision})
             |> json_response(200)

    doc
  end

  defp transaction_doc(token) do
    [line | _] =
      bearer(token)
      |> get(history_path("transactions"), %{"reverse" => "true", "limit" => "1"})
      |> response(200)
      |> String.split("\n", trim: true)

    assert %{"mutations" => [%{"createOrReplace" => doc}]} = Jason.decode!(line)
    doc
  end

  defp history_path(kind),
    do: scoped_studio("/v2025-02-19/data/history/#{@dataset}/#{kind}/binding-host")

  defp preview_hit(conn) do
    assert %{"documents" => [doc]} =
             conn
             |> get("/v1/data/search/#{@dataset}", %{
               "q" => "ordinary",
               "type" => "paper",
               "fields" => "preview"
             })
             |> json_response(200)

    doc
  end

  defp assert_redacted(doc) do
    assert get_in(doc, ["blocks", Access.at(1), "content", Access.at(1), "fallback"]) == ""
    assert doc["body_html"] =~ "Ordinary paper prose"
    refute Jason.encode!(doc) =~ @fallback
  end

  # GROQ renders through BoundBodyRender, which hides the whole body (#36293).
  defp assert_body_hidden(doc) do
    assert doc["body_html"] == nil
    assert doc["blocks"] == nil
    refute Jason.encode!(doc) =~ @fallback
  end

  defp restrict(schema, owner) do
    schema
    |> put_in(["fields", Access.at(0), "private"], true)
    |> put_in(["fields", Access.at(0), "readable_by"], [owner])
    |> Content.upsert_schema(@dataset)
  end

  defp api_doc(conn, params \\ %{}) do
    conn
    |> get("/v1/data/doc/#{@dataset}/paper/binding-host", params)
    |> json_response(200)
    |> Map.fetch!("result")
  end
end
