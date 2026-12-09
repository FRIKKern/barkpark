defmodule BarkparkWeb.PaperBindingFormsTest do
  # Bound values in shapes beyond a well-formed node: malformed nodes, deleted
  # targets, the mark form, the listen `previous` snapshot and the reader ETag
  # over a blank fallback. The common cases are in PaperBindingVisibilityTest.
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccountsFixtures

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.{BoundValues, CallerContext}
  alias BarkparkWeb.ListenController

  @dataset "test"
  @fallback "zephyrine"

  setup do
    owner = register_user("binding-forms-owner@example.com").id
    workspace = Tenancy.get_default_workspace()
    {:ok, _} = Tenancy.Auth.create_membership(workspace.id, owner, "member", "user")

    metric_schema = %{
      "name" => "binding_metric",
      "title" => "Metric",
      "visibility" => "public",
      "fields" => [%{"name" => "reading", "type" => "string"}]
    }

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Paper", "visibility" => "public", "fields" => []},
        @dataset
      )

    {:ok, _} = Content.upsert_schema(metric_schema, @dataset)

    {:ok, _} =
      Content.create_document(
        "binding_metric",
        %{"doc_id" => "binding-target", "title" => "Metric", "reading" => ""},
        @dataset
      )

    {:ok, _} = Content.publish_document("binding-target", "binding_metric", @dataset)

    {:ok, paper} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          slug: "binding-host",
          dataset: @dataset,
          blocks: inline_blocks(valueref("binding-target", "reading", @fallback))
        })
      )

    for {token, label, perms, opts} <- [
          {"binding-reader", "Binding reader", ["read"], []},
          {"binding-owner", "Binding owner", ["read"], [owner_user_id: owner]},
          {"binding-admin", "Binding admin", ["read", "write", "admin"], []}
        ] do
      {:ok, _} = Auth.create_token(token, label, @dataset, perms, workspace.id, opts)
    end

    %{paper: paper, metric_schema: metric_schema, owner: owner}
  end

  describe "a malformed valueref node" do
    for {name, node} <- [
          {"a null target", %{"target" => nil, "field" => "reading"}},
          {"a numeric target", %{"target" => 7, "field" => "reading"}},
          {"no target", %{"field" => "reading"}},
          {"an empty target", %{"target" => "", "field" => "reading"}},
          {"a dotted field", %{"target" => "binding-target", "field" => "reading.x"}},
          {"a map field", %{"target" => "binding-target", "field" => %{"x" => 1}}}
        ] do
      @node node
      test "with #{name} reads with a blank fallback", %{paper: paper} do
        node = Map.merge(%{"type" => "valueref", "fallback" => @fallback}, @node)
        update_inline(paper, node)

        for conn <- [scoped_conn(), bearer("binding-reader")] do
          doc = api_doc(conn)
          assert inline(doc)["fallback"] == ""
          assert doc["body_html"] =~ "Ordinary paper prose"
          refute Jason.encode!(doc) =~ @fallback
        end

        assert inline(api_doc(bearer("binding-admin")))["fallback"] == @fallback
      end
    end
  end

  test "a hard-deleted target does not bring back its fallback", %{
    metric_schema: target,
    owner: owner
  } do
    assert api_doc(scoped_conn())["body_html"] =~ @fallback
    {:ok, _} = restrict(target, owner)
    assert_redacted(api_doc(scoped_conn()))

    {:ok, _} = Content.delete_document("binding-target", "binding_metric", @dataset)
    refute match?({:ok, _}, Content.get_document("binding-target", "binding_metric", @dataset))

    assert_redacted(api_doc(scoped_conn()))
    assert_redacted(api_doc(bearer("binding-owner")))
    assert api_doc(bearer("binding-admin"))["body_html"] =~ @fallback
  end

  describe "the mark form" do
    setup %{paper: paper} do
      %{paper: update_inline(paper, marked_leaf())}
    end

    test "is redacted in the API and the reader HTML", %{metric_schema: target, owner: owner} do
      assert api_doc(scoped_conn())["body_html"] =~ @fallback
      {:ok, _} = restrict(target, owner)

      for conn <- [scoped_conn(), bearer("binding-reader")] do
        doc = api_doc(conn)
        refute Jason.encode!(doc) =~ @fallback
        assert doc["body_html"] =~ "Ordinary paper prose"
        assert %{"text" => "", "marks" => [%{"attrs" => %{"fallback" => ""}}]} = inline(doc)
      end

      html = scoped_conn() |> get("/d/#{@dataset}/papers/binding-host") |> html_response(200)
      refute html =~ @fallback

      authorized = api_doc(bearer("binding-owner"))
      assert authorized["body_html"] =~ @fallback
      assert inline(authorized) == marked_leaf()
    end

    test "is blanked when its target is missing", %{paper: paper} do
      update_inline(paper, marked_leaf("no-such-target"))
      refute Jason.encode!(api_doc(scoped_conn())) =~ @fallback
    end

    test "stays out of both search indexes", %{paper: paper} do
      indexed = Jason.encode!(BoundValues.for_index(paper.content))
      refute indexed =~ @fallback
      assert indexed =~ "Ordinary paper prose"

      assert {[], 0, _} =
               Content.search_documents(@fallback, @dataset,
                 type: "paper",
                 caller_context: CallerContext.anonymous()
               )

      assert {[_], 1, _} =
               Content.search_documents("ordinary", @dataset,
                 type: "paper",
                 caller_context: CallerContext.anonymous()
               )
    end

    test "the search-copy cleaner strips the mark's text and fallback" do
      %{rows: [[stripped]]} =
        Repo.query!("SELECT bp_strip_portable_doc_bindings($1::jsonb)", [
          inline_blocks(marked_leaf())
        ])

      refute Jason.encode!(stripped) =~ @fallback

      assert [%{"content" => [_, %{"marks" => [%{"attrs" => attrs}]} = leaf]}] = stripped
      assert attrs == %{"target" => "binding-target", "field" => "reading"}
      refute Map.has_key?(leaf, "text")
    end
  end

  test "listen previous resolves bound values in the revision's scope", %{
    paper: paper,
    metric_schema: target,
    owner: owner
  } do
    {:ok, metric} = Content.get_document("binding-target", "binding_metric", @dataset)
    Repo.update!(Ecto.Changeset.change(metric, owner_id: owner))

    {:ok, _} =
      target
      |> put_in(["fields", Access.at(0), "visibility"], "owner_only")
      |> Content.upsert_schema(@dataset)

    event = %{previous_rev: paper.rev, doc_id: paper.doc_id, type: paper.type}

    scope = [
      workspace_id: paper.workspace_id,
      project_id: paper.project_id,
      dataset_id: paper.dataset_id
    ]

    reader = CallerContext.anonymous()
    owner_context = %CallerContext{principal_type: :user, user_id: owner}

    assert_redacted(ListenController.previous_result(event, @dataset, reader, scope))

    assert ListenController.previous_result(event, @dataset, owner_context, scope)["body_html"] =~
             @fallback
  end

  test "the reader ETag changes when a live value over a blank fallback becomes private", %{
    paper: paper,
    metric_schema: target,
    owner: owner
  } do
    {:ok, metric} = Content.get_document("binding-target", "binding_metric", @dataset)
    Repo.update!(Ecto.Changeset.change(metric, content: %{"reading" => @fallback}))
    update_inline(paper, valueref("binding-target", "reading", ""))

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

  defp valueref(target, field, fallback),
    do: %{"type" => "valueref", "target" => target, "field" => field, "fallback" => fallback}

  defp marked_leaf(target \\ "binding-target") do
    attrs = %{"target" => target, "field" => "reading", "fallback" => @fallback}

    %{
      "type" => "text",
      "text" => @fallback,
      "marks" => [%{"type" => "valueref", "attrs" => attrs}]
    }
  end

  defp inline_blocks(inline) do
    [
      %{
        "id" => "inline",
        "type" => "paragraph",
        "content" => [%{"type" => "text", "value" => "Ordinary paper prose "}, inline]
      }
    ]
  end

  defp update_inline(paper, inline) do
    blocks = inline_blocks(inline)
    html = Barkpark.PortableDoc.Render.render_blocks(blocks, %{style: :article})

    content =
      Map.merge(paper.content, %{
        "blocks" => blocks,
        "body" => %{"blocks" => blocks, "html" => html},
        "body_html" => html
      })

    Repo.update!(Ecto.Changeset.change(paper, content: content))
  end

  defp inline(doc), do: get_in(doc, ["blocks", Access.at(0), "content", Access.at(1)])

  defp assert_redacted(doc) do
    assert inline(doc)["fallback"] == ""
    assert doc["body_html"] =~ "Ordinary paper prose"
    refute Jason.encode!(doc) =~ @fallback
  end

  defp restrict(schema, owner) do
    schema
    |> put_in(["fields", Access.at(0), "private"], true)
    |> put_in(["fields", Access.at(0), "readable_by"], [owner])
    |> Content.upsert_schema(@dataset)
  end

  defp bearer(token), do: put_req_header(scoped_conn(), "authorization", "Bearer " <> token)

  defp api_doc(conn) do
    conn
    |> get("/v1/data/doc/#{@dataset}/paper/binding-host")
    |> json_response(200)
    |> Map.fetch!("result")
  end
end
