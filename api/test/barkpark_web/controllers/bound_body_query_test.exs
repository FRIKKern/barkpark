defmodule BarkparkWeb.BoundBodyQueryTest do
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Repo}
  alias Barkpark.Content.Document
  import Barkpark.TenancyFixtures

  @dataset "production"
  @secret "fixtureboundvalue"
  @fallback "fixturepinnedvalue"

  setup do
    ws = create_workspace!("bound-query")
    project = create_project!(ws, "site")
    scope = [workspace_id: ws.id, project_id: project.id]
    Barkpark.SharingFixtures.plant_shares!("#{ws.slug}/#{project.slug}/#{@dataset}:docs:read")

    schema!("memo", [%{"name" => "secret", "type" => "string", "private" => true}], scope)
    schema!("article", [], scope)

    block = %{"type" => "field-string", "fieldName" => "secret", "value" => @secret}

    # Persist the shape that existed before BoundFieldGuard rejected these writes.
    insert!(
      "memo",
      "bound",
      %{
        "secret" => @secret,
        "body_html" => @secret,
        "blocks" => [block],
        "body" => %{"html" => @secret},
        "preview" => %{"description" => @secret}
      },
      scope
    )

    insert!(
      "article",
      "pinned",
      %{
        "body_html" => @fallback,
        "blocks" => [
          %{
            "type" => "paragraph",
            "children" => [
              %{
                "type" => "valueref",
                "target" => "bound",
                "field" => "secret",
                "fallback" => @fallback
              }
            ]
          }
        ]
      },
      scope
    )

    insert!(
      "article",
      "cached",
      %{
        "body_html" => ~s(<span data-valueref="removed" data-field="secret">#{@fallback}</span>)
      },
      scope
    )

    insert!("article", "plain", %{"body_html" => "Public prose"}, scope)

    admin = "bound-query-admin-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(admin, "Bound query admin", @dataset, ["read", "admin"], ws.id)

    %{base: "/w/#{ws.slug}/p/#{project.slug}/v1/data", admin: admin, scope: scope}
  end

  test "anonymous REST contains filters cannot distinguish a bound value from a missing value",
       c do
    for {type, secret} <- [{"memo", @secret}, {"article", @fallback}],
        value <- [secret, "missing"] do
      assert %{"documents" => [], "total" => 0} =
               rest(c, type, %{"filter" => %{"body_html" => %{"contains" => value}}})
    end
  end

  test "anonymous GROQ equality and match cannot distinguish bound or pinned text from missing text",
       c do
    for {type, secret} <- [{"memo", @secret}, {"article", @fallback}],
        op <- ["==", "match"],
        value <- [secret, "missing"] do
      query = ~s(*[_type == "#{type}" && body_html #{op} "#{value}"])
      assert groq(c, query <> "._id") == []
      assert groq(c, "count(" <> query <> ")") == 0
    end
  end

  test "admins and anonymous readers of plain public prose can still filter", c do
    assert %{"documents" => [%{"_id" => "bound"}], "total" => 1} =
             rest(c, "memo", %{"filter" => %{"body_html" => %{"contains" => @secret}}}, c.admin)

    assert %{"documents" => [%{"_id" => "plain"}], "total" => 1} =
             rest(c, "article", %{"filter" => %{"body_html" => %{"contains" => "Public"}}})

    for op <- ["==", "match"] do
      assert groq(c, ~s(*[_type == "memo" && body_html #{op} "#{@secret}"]._id), c.admin) ==
               ["bound"]
    end

    assert groq(c, ~s(*[_type == "article" && body_html == "Public prose"]._id)) == ["plain"]
  end

  test "nested paths, sorts and facets exclude unreadable body projections", c do
    for field <- ["content.blocks.0.value", "body.html", "preview.description"] do
      assert %{"documents" => [], "total" => 0} =
               rest(c, "memo", %{"filter" => %{field => %{"contains" => @secret}}})
    end

    assert %{"documents" => [%{"_id" => "plain"}], "total" => 1} =
             rest(c, "article", %{"order" => "body_html:asc"})

    assert %{"facets" => %{"fields" => %{"body_html" => []}}} =
             rest(c, "memo", %{"facet" => "body_html"})

    assert groq(c, ~s'*[_type == "article" && defined(body_html)]._id') == ["plain"]

    assert groq(c, ~s'*[_type == "article"] | order(body_html asc)[0]._id') == "plain"

    assert groq(c, ~s(*[_type == "article"]{_id, body_html})) == [
             %{"_id" => "cached", "body_html" => nil},
             %{"_id" => "pinned", "body_html" => nil},
             %{"_id" => "plain", "body_html" => "Public prose"}
           ]
  end

  test "a non-admin owner can filter on a projection of their own owner-only field", c do
    user = Barkpark.AccountsFixtures.register_user("bound-body-owner@example.com")
    token = "bound-query-owner-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Barkpark.Tenancy.Auth.create_membership(c.scope[:workspace_id], user.id, "member", "user")

    {:ok, _} =
      Auth.create_token(token, "Bound query owner", @dataset, ["read"], c.scope[:workspace_id],
        owner_user_id: user.id
      )

    schema!(
      "ownmemo",
      [%{"name" => "note", "type" => "string", "visibility" => "owner_only"}],
      c.scope
    )

    block = %{"type" => "field-string", "fieldName" => "note", "value" => @secret}
    content = %{"body_html" => @secret, "blocks" => [block]}
    owned = insert!("ownmemo", "owned", content, c.scope)
    owned |> Ecto.Changeset.change(owner_id: user.id) |> Repo.update!()
    insert!("ownmemo", "unowned", content, c.scope)

    filter = %{"filter" => %{"body_html" => %{"contains" => @secret}}}

    assert %{"documents" => [%{"_id" => "owned"}], "total" => 1} =
             rest(c, "ownmemo", filter, token)

    assert groq(c, ~s(*[_type == "ownmemo" && body_html == "#{@secret}"]._id), token) ==
             ["owned"]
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

  defp rest(c, type, params, token \\ nil) do
    token
    |> request_conn()
    |> get(
      "#{c.base}/query/#{@dataset}/#{type}",
      Map.merge(%{"fields" => "_id", "count" => "true"}, params)
    )
    |> json_response(200)
    |> Map.fetch!("result")
  end

  defp groq(c, query, token \\ nil) do
    token
    |> request_conn()
    |> get("#{c.base}/groq/#{@dataset}", %{"query" => query})
    |> json_response(200)
    |> Map.fetch!("result")
  end

  defp request_conn(nil), do: scoped_conn()
  defp request_conn(token), do: put_req_header(scoped_conn(), "authorization", "Bearer " <> token)
end
