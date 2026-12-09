defmodule BarkparkWeb.BoundBodyDriftTest do
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Repo}
  alias Barkpark.Content.Document
  import Barkpark.TenancyFixtures

  @dataset "production"

  setup do
    ws = create_workspace!("bound-drift")
    project = create_project!(ws, "site")
    scope = [workspace_id: ws.id, project_id: project.id]
    Barkpark.SharingFixtures.plant_shares!("#{ws.slug}/#{project.slug}/#{@dataset}:docs:read")

    schema!("product", [%{"name" => "price", "type" => "string"}], scope)
    schema!("vault", [%{"name" => "price", "type" => "string", "private" => true}], scope)
    schema!("article", [], scope)

    # Both targets moved from the pinned "100" to "120" after the articles were written.
    insert!("product", "drift-product", %{"price" => "120"}, scope)
    insert!("vault", "drift-vault", %{"price" => "120"}, scope)
    insert!("article", "drift-public", body("drift-product"), scope)
    insert!("article", "drift-restricted", body("drift-vault"), scope)

    %{base: "/w/#{ws.slug}/p/#{project.slug}/v1/data", scope: scope}
  end

  test "a drifted binding to a field the reader can see keeps the body", c do
    assert groq(c, ~s(*[_id == "drift-public"][0]{body_html, blocks, preview})) ==
             Map.take(body("drift-product"), ["body_html", "blocks", "preview"])
  end

  test "a drifted binding to a field the reader cannot see still redacts the body", c do
    assert groq(c, ~s(*[_id == "drift-restricted"][0]{body_html, blocks, preview})) ==
             %{"body_html" => nil, "blocks" => nil, "preview" => nil}

    assert groq(c, ~s'*[_type == "article" && body_html match "100"]._id') == ["drift-public"]
  end

  test "GROQ subqueries render bodies through the same guard", c do
    query = ~s'''
    *[_id == "drift-public"][0]{
      "bodies": *[_type == "article"] | order(_id asc){_id, body_html},
      "matches": count(*[_type == "article" && defined(preview)])
    }
    '''

    assert groq(c, query) == %{
             "bodies" => [
               %{"_id" => "drift-public", "body_html" => body("drift-product")["body_html"]},
               %{"_id" => "drift-restricted", "body_html" => nil}
             ],
             "matches" => 1
           }
  end

  test "a draft-only binding target is used only for callers that can see drafts", c do
    "product"
    |> insert!("drafts.draft-product", %{"price" => "100"}, c.scope)
    |> Ecto.Changeset.change(status: "draft")
    |> Repo.update!()

    insert!("article", "draft-bound", body("draft-product"), c.scope)

    reader = "bound-drift-reader-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Auth.create_token(reader, "Drift reader", @dataset, ["read"], c.scope[:workspace_id])

    query = ~s(*[_id == "draft-bound"][0]{body_html, blocks, preview})
    hidden = %{"body_html" => nil, "blocks" => nil, "preview" => nil}

    assert groq(c, query, reader, %{"perspective" => "drafts"}) ==
             Map.take(body("draft-product"), ["body_html", "blocks", "preview"])

    assert groq(c, query, reader, %{"perspective" => "published"}) == hidden
    # Anonymous readers are pinned to the published perspective.
    assert groq(c, query, nil, %{"perspective" => "drafts"}) == hidden
  end

  defp body(target) do
    %{
      "body_html" =>
        ~s(<p>Costs <span data-valueref="#{target}" data-field="price">100</span></p>),
      "blocks" => [
        %{
          "type" => "paragraph",
          "children" => [
            %{"type" => "text", "text" => "Costs "},
            %{"type" => "valueref", "target" => target, "field" => "price", "fallback" => "100"}
          ]
        }
      ],
      "preview" => %{"description" => "Costs 100"}
    }
  end

  defp schema!(type, fields, scope) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => type, "title" => type, "visibility" => "public", "fields" => fields},
        @dataset,
        scope
      )
  end

  defp insert!(type, id, content, scope) do
    Repo.insert!(%Document{
      doc_id: id,
      type: type,
      dataset: @dataset,
      status: "published",
      content: content,
      rev: Content.Writer.generate_rev(),
      workspace_id: scope[:workspace_id],
      project_id: scope[:project_id]
    })
  end

  defp groq(c, query, token \\ nil, params \\ %{}) do
    conn = scoped_conn()
    conn = if token, do: put_req_header(conn, "authorization", "Bearer " <> token), else: conn

    conn
    |> get("#{c.base}/groq/#{@dataset}", Map.put(params, "query", query))
    |> json_response(200)
    |> Map.fetch!("result")
  end
end
