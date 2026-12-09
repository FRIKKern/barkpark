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

    {:ok, _} =
      Tenancy.Auth.create_membership(Tenancy.get_default_workspace().id, owner, "member", "user")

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

    {:ok, reader} = Auth.create_token("binding-reader", "Binding reader", @dataset, ["read"])

    {:ok, _} =
      Auth.create_token("binding-owner", "Binding owner", @dataset, ["read"], nil,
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

    refute api_doc(build_conn())["body_html"] =~ @fallback
    assert api_doc(bearer("binding-owner"))["body_html"] =~ @fallback
  end

  defp bearer(token), do: put_req_header(build_conn(), "authorization", "Bearer " <> token)

  defp restrict(schema, owner) do
    schema
    |> put_in(["fields", Access.at(0), "private"], true)
    |> put_in(["fields", Access.at(0), "readable_by"], [owner])
    |> Content.upsert_schema(@dataset)
  end

  defp api_doc(conn) do
    conn
    |> get("/v1/data/doc/#{@dataset}/paper/binding-host")
    |> json_response(200)
    |> Map.fetch!("result")
  end
end
