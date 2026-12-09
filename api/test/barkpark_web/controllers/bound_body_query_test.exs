defmodule BarkparkWeb.BoundBodyQueryTest do
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Repo}
  alias Barkpark.Content.Document
  alias Barkpark.Groq.{DocumentSource, Parser}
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
        "category" => "General",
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

  test "nested filters exclude unreadable body projections", c do
    for field <- ["content.blocks.0.value", "body.html", "preview.description"] do
      assert %{"documents" => [], "total" => 0} =
               rest(c, "memo", %{"filter" => %{field => %{"contains" => @secret}}})
    end
  end

  test "REST body sorts, facets and collapse keep the matched rows", c do
    assert %{"documents" => [%{"_id" => "bound"}], "total" => 1} =
             rest(c, "memo", %{"order" => "body_html:asc"})

    assert %{"total" => 1, "facets" => %{"fields" => fields}} =
             rest(c, "memo", %{"facet" => "category,body_html"})

    assert fields["body_html"] == []

    assert fields["category"] ==
             rest(c, "memo", %{"facet" => "category"})["facets"]["fields"]["category"]

    assert %{"documents" => [%{"_id" => "bound"}], "total" => 1} =
             rest(c, "memo", %{"collapse" => "body_html"})

    assert %{"documents" => [%{"_id" => "plain"} | _], "total" => 3} =
             rest(c, "article", %{"order" => "body_html:asc"})
  end

  test "GROQ keeps prose with public bindings and unbound restricted schema fields", c do
    schema!(
      "post",
      [
        %{"name" => "editorNotes", "type" => "string", "private" => true},
        %{"name" => "caption", "type" => "string"}
      ],
      c.scope
    )

    insert!(
      "post",
      "public-prose",
      %{
        "caption" => "Public caption",
        "body_html" => "<p>Public caption</p>",
        "blocks" => [
          %{"type" => "field-string", "fieldName" => "caption", "value" => "Public caption"}
        ],
        "preview" => %{"description" => "Public caption"}
      },
      c.scope
    )

    assert groq(c, ~s(*[_id == "public-prose"][0]{body_html, preview})) ==
             %{
               "body_html" => "<p>Public caption</p>",
               "preview" => %{"description" => "Public caption"}
             }
  end

  test "GROQ treats unreadable body projections as absent", c do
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

    assert %{"documents" => [%{"_id" => "owned"} | _], "total" => 2} =
             rest(c, "ownmemo", %{"order" => "body_html:asc"}, token)

    filter = %{"filter" => %{"body_html" => %{"contains" => @secret}}}

    assert %{"documents" => [%{"_id" => "owned"}], "total" => 1} =
             rest(c, "ownmemo", filter, token)

    assert groq(c, ~s(*[_type == "ownmemo" && body_html == "#{@secret}"]._id), token) ==
             ["owned"]
  end

  test "GROQ keeps a public value reference and user-declared body keys", c do
    schema!(
      "referencepage",
      [
        %{"name" => "caption", "type" => "string"},
        %{"name" => "blocks", "type" => "string"},
        %{"name" => "body", "type" => "string"},
        %{"name" => "preview", "type" => "string"}
      ],
      c.scope
    )

    insert!("referencepage", "reference-target", %{"caption" => "Public caption"}, c.scope)

    html = ~s(<span data-valueref="reference-target" data-field="caption">Public caption</span>)

    insert!(
      "article",
      "referencing",
      %{
        "body_html" => html,
        "blocks" => [
          %{
            "type" => "valueref",
            "target" => "reference-target",
            "field" => "caption",
            "fallback" => "Public caption"
          }
        ]
      },
      c.scope
    )

    insert!(
      "referencepage",
      "custom-fields",
      %{
        "body_html" => ~s(<section data-embed="other-note">Example prose</section>),
        "body" => "Custom body",
        "blocks" => "Custom blocks",
        "preview" => "Custom preview"
      },
      c.scope
    )

    assert groq(c, ~s(*[_id == "referencing"][0].body_html)) == html

    assert groq(c, ~s(*[_id == "custom-fields"][0]{body, blocks, preview})) ==
             %{
               "body" => "Custom body",
               "blocks" => "Custom blocks",
               "preview" => "Custom preview"
             }
  end

  test "positive public GROQ body predicates can narrow before the candidate limit", c do
    schema!("guide", [], c.scope)
    insert!("guide", "rivers", %{"body_html" => "Rivers"}, c.scope)
    insert!("guide", "mountains", %{"body_html" => "Mountains"}, c.scope)

    state = %{DocumentSource.new(@dataset, :published, c.scope) | max_per_fetch: 1}

    for op <- ["==", "match"] do
      {:ok, tree} = Parser.parse(~s(*[_type == "guide" && body_html #{op} "Rivers"]._id))
      assert {{:ok, ["rivers"]}, _touched} = DocumentSource.run(tree, state, [])
    end
  end

  test "cached note embeds sort as missing while keeping their rows", c do
    insert!(
      "article",
      "embed-html",
      %{"body_html" => ~s(<section data-embed="example-note">Example prose</section>)},
      c.scope
    )

    insert!(
      "article",
      "embed-block",
      %{
        "body_html" => "Example prose",
        "blocks" => [%{"type" => "embed", "target" => "example-note"}]
      },
      c.scope
    )

    assert %{"documents" => [%{"_id" => "plain"} | _], "total" => 5} =
             rest(c, "article", %{"order" => "body_html:asc"})

    assert groq(c, ~s(*[_id in ["embed-block", "embed-html"]].body_html)) == [nil, nil]
  end

  test "REST notContains and OR use visibility on their own branches", c do
    filter = %{"body_html" => %{"notContains" => "Public"}}

    assert %{"documents" => [], "total" => 0} = rest(c, "memo", %{"filter" => filter})

    assert Content.list_documents("memo", @dataset, [filter_map: filter] ++ c.scope) == []

    assert [%{doc_id: "bound"}] =
             Content.list_documents(
               "memo",
               @dataset,
               [filter_map: %{"$or" => [filter, %{"category" => "General"}]}] ++ c.scope
             )
  end

  test "GROQ negation and inequality use the rendered value through drafts and derefs", c do
    published = insert!("article", "draft-pair", %{"body_html" => "Public prose"}, c.scope)

    draft =
      insert!(
        "article",
        "drafts.draft-pair",
        %{
          "body_html" => ~s(<section data-embed="example-note">Example prose</section>)
        },
        c.scope
      )

    draft |> Ecto.Changeset.change(status: "draft") |> Repo.update!()

    reader = reader_token(c)

    schema!("holder", [%{"name" => "article", "type" => "reference"}], c.scope)
    insert!("holder", "holder", %{"article" => published.doc_id}, c.scope)

    for predicate <- [~s|!(body_html match "Public")|, ~s(body_html != "Public prose")] do
      assert groq(
               c,
               ~s(*[_id == "draft-pair" && #{predicate}]{_originalId, body_html}),
               reader,
               %{"perspective" => "drafts"}
             ) == [%{"_originalId" => "drafts.draft-pair", "body_html" => nil}]
    end

    assert groq(c, ~s|*[_id == "holder" && defined(article->body_html)]._id|) == ["holder"]

    assert groq(
             c,
             ~s|*[_id == "holder" && !defined(article->body_html)]._id|,
             reader,
             %{"perspective" => "drafts"}
           ) == ["holder"]
  end

  test "search body sorting keeps visible hits and body filters use the same guard", c do
    params = %{"type" => "memo", "q" => "Reference", "fields" => "_id"}
    reader = reader_token(c)
    memo = Repo.get_by!(Document, doc_id: "bound", workspace_id: c.scope[:workspace_id])
    dataset_id = Content.resolve_read_dataset_id(@dataset, c.scope)
    assert is_binary(dataset_id)

    memo
    |> Ecto.Changeset.change(title: "Reference guide", dataset_id: dataset_id)
    |> Repo.update!()

    assert %{"count" => 1, "documents" => [%{"_id" => "bound"}]} =
             search(c, Map.put(params, "order", "body_html:asc"), reader)

    assert %{"count" => 0, "documents" => []} =
             search(
               c,
               Map.put(params, "filter", %{"body_html" => %{"notContains" => "Public"}}),
               reader
             )
  end

  defp reader_token(c) do
    reader = "bound-query-reader-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Auth.create_token(reader, "Bound query reader", @dataset, ["read"], c.scope[:workspace_id])

    reader
  end

  defp search(c, params, token) do
    request_conn(token)
    |> get("#{c.base}/search/#{@dataset}", params)
    |> json_response(200)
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

  defp groq(c, query, token \\ nil, params \\ %{}) do
    token
    |> request_conn()
    |> get("#{c.base}/groq/#{@dataset}", Map.put(params, "query", query))
    |> json_response(200)
    |> Map.fetch!("result")
  end

  defp request_conn(nil), do: scoped_conn()
  defp request_conn(token), do: put_req_header(scoped_conn(), "authorization", "Bearer " <> token)
end
