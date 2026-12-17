defmodule BarkparkWeb.ProposalControllerTest do
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Accounts, Auth, Content, Repo, Tenancy}

  @dataset "production"
  @type_name "proposal_http_article"

  setup do
    workspace =
      Barkpark.TenancyFixtures.create_workspace!(
        "proposal-http-#{System.unique_integer([:positive])}"
      )

    project = Barkpark.TenancyFixtures.create_project!(workspace, "default")
    opts = [workspace_id: workspace.id, project_id: project.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Proposal HTTP article",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{"name" => "note", "type" => "string"}
          ]
        },
        @dataset,
        opts
      )

    publisher_raw = "proposal-publisher-#{Ecto.UUID.generate()}"

    {:ok, publisher} =
      Auth.create_token(
        publisher_raw,
        "Proposal publisher",
        @dataset,
        ~w(read write publish admin),
        workspace.id,
        dataset_bound: true
      )

    {:ok, {proposal_raw, _proposal_token}} =
      Auth.create_claude_session_token(publisher, Ecto.UUID.generate(),
        workspace_id: workspace.id,
        project_id: project.id,
        dataset: @dataset
      )

    email = "proposal-reviewer-#{System.unique_integer([:positive])}@example.com"
    {:ok, reviewer} = Accounts.register_user(%{email: email, password: "reviewer-password"})
    {:ok, _} = Tenancy.Auth.create_membership(workspace.id, reviewer.id, "admin", "user")
    {:ok, reviewer_session} = Accounts.create_user_session_token(reviewer)

    %{
      workspace: workspace,
      project: project,
      opts: opts,
      publisher_raw: publisher_raw,
      proposal_raw: proposal_raw,
      reviewer: reviewer,
      reviewer_session: reviewer_session
    }
  end

  test "propose, apply and explicit publish expose the approved revision through index and show",
       ctx do
    doc = create_draft(ctx, "publish")
    proposal = propose(ctx, doc, "Approved title")

    assert Enum.any?(index(ctx), &(&1["id"] == proposal["id"]))
    assert %{"id" => proposal_id, "status" => "pending"} = show(ctx, proposal["id"])
    assert proposal_id == proposal["id"]

    applied = action(ctx, proposal["id"], "apply", %{}, idempotency_key: "approve-once")
    assert applied["rev_after"] == applied["_rev"]
    assert applied["approved_by"] == ctx.reviewer.id
    assert {:ok, approved} = read(ctx, doc.doc_id)
    assert approved.rev == applied["_rev"]
    assert {:error, :not_found} = read(ctx, published_id(doc))
    assert %{"status" => "applied", "receipt" => receipt} = show(ctx, proposal_id)
    assert receipt["rev_after"] == approved.rev
    refute Map.has_key?(receipt, "apply_key")
    refute Map.has_key?(receipt, "undo_key")

    published = action(ctx, proposal["id"], "publish")
    assert is_binary(published["_rev"])

    assert {:ok, stored} = read(ctx, published_id(doc))
    assert stored.title == "Approved title"
    assert stored.rev == published["_rev"]
    assert {:error, :not_found} = read(ctx, doc.doc_id)

    assert %{
             "status" => "published",
             "receipt" => %{"rev_after" => approved_rev}
           } = show(ctx, proposal["id"])

    assert approved_rev == applied["rev_after"]

    replay = action(ctx, proposal["id"], "publish")
    assert replay["_rev"] == published["_rev"]
  end

  test "an explicit rejection records its reason and permanently blocks apply and publish", ctx do
    doc = create_draft(ctx, "reject")
    original_rev = doc.rev
    proposal = propose(ctx, doc, "Must never ship")

    rejected = action(ctx, proposal["id"], "reject", %{"reason" => "Needs revision"})
    assert rejected["rejected_by"] == ctx.reviewer.id
    assert rejected["reason"] == "Needs revision"
    assert is_binary(rejected["rejected_at"])

    for operation <- ["apply", "publish"] do
      response =
        action_response(ctx, proposal["id"], operation, %{},
          idempotency_key: "rejected-#{operation}"
        )

      assert response.status == 409
      assert json_response(response, 409)["error"]["code"] == "proposal_rejected"
    end

    assert {:ok, unchanged} = read(ctx, doc.doc_id)
    assert unchanged.rev == original_rev
    assert unchanged.title == "Original"
    assert {:error, :not_found} = read(ctx, published_id(doc))

    assert %{
             "status" => "rejected",
             "rejection" => %{"reason" => "Needs revision"}
           } = show(ctx, proposal["id"])
  end

  test "publish refuses a draft changed after approval and does not publish the newer content",
       ctx do
    initial_draft = create_draft(ctx, "stale-publish")
    id = published_id(initial_draft)
    {:ok, published_before} = Content.publish_document(id, @type_name, @dataset, ctx.opts)
    proposal = propose(ctx, published_before, "Approved title")
    applied = action(ctx, proposal["id"], "apply", %{}, idempotency_key: "approve-stale")
    draft_id = "drafts." <> id

    {:ok, {_, [%{document: %{"_rev" => later_rev}}]}} =
      Content.apply_mutations(
        [
          %{
            "patch" => %{
              "id" => draft_id,
              "type" => @type_name,
              "ifRevisionID" => applied["rev_after"],
              "set" => %{"title" => "Unapproved later edit"}
            }
          }
        ],
        @dataset,
        ctx.opts
      )

    refute later_rev == applied["rev_after"]
    response = action_response(ctx, proposal["id"], "publish", %{"ifRevisionID" => later_rev})
    assert json_response(response, 409)["error"]["code"] == "proposal_stale"
    assert {:ok, published_after} = read(ctx, id)
    assert published_after.rev == published_before.rev
    assert published_after.title == "Original"
    assert {:ok, draft} = read(ctx, draft_id)
    assert draft.rev == later_rev
    assert draft.title == "Unapproved later edit"
  end

  test "pending and undone proposals cannot publish, and a signed-in reviewer can undo", ctx do
    doc = create_draft(ctx, "undo")
    proposal = propose(ctx, doc, "Temporary approval")

    pending = action_response(ctx, proposal["id"], "publish")
    assert json_response(pending, 409)["error"]["code"] == "proposal_not_applied"

    action(ctx, proposal["id"], "apply", %{}, idempotency_key: "approve-undo")
    undone = action(ctx, proposal["id"], "undo", %{}, idempotency_key: "undo-once")
    assert is_binary(undone["_rev"])

    assert {:ok, restored} = read(ctx, doc.doc_id)
    assert restored.title == "Original"
    assert show(ctx, proposal["id"])["status"] == "undone"

    refused = action_response(ctx, proposal["id"], "publish")
    assert json_response(refused, 409)["error"]["code"] == "proposal_undone"
    assert {:error, :not_found} = read(ctx, published_id(doc))
  end

  test "API tokens get 403 for every review action, even beside a valid browser cookie", ctx do
    doc = create_draft(ctx, "token-refusal")
    proposal = propose(ctx, doc, "Reviewed title")
    action(ctx, proposal["id"], "apply", %{}, idempotency_key: "human-approval")

    for raw <- [ctx.proposal_raw, ctx.publisher_raw],
        operation <- ["apply", "reject", "undo", "publish"],
        mixed? <- [false, true] do
      response =
        token_action_response(ctx, raw, proposal["id"], operation,
          mixed_session?: mixed?,
          idempotency_key: "token-#{operation}-#{mixed?}"
        )

      assert response.status == 403
      assert json_response(response, 403)["error"]["code"] == "forbidden"
    end
  end

  test "a login-session bearer and a cookie without CSRF are refused for every review action",
       ctx do
    doc = create_draft(ctx, "browser-bound")
    proposal = propose(ctx, doc, "Browser reviewed")

    for operation <- ["apply", "reject", "undo", "publish"] do
      bearer_response =
        scoped_conn()
        |> json_request()
        |> put_req_header("authorization", "Bearer " <> ctx.reviewer_session)
        |> maybe_idempotency_key(operation, "account-bearer-#{operation}")
        |> post(proposal_path(ctx, proposal["id"]) <> "/" <> operation, Jason.encode!(%{}))

      assert bearer_response.status == 403
      assert json_response(bearer_response, 403)["error"]["code"] == "forbidden"

      csrf_response =
        scoped_conn()
        |> Plug.Test.init_test_session(%{"user_session" => ctx.reviewer_session})
        |> json_request()
        |> maybe_idempotency_key(operation, "missing-csrf-#{operation}")
        |> post(proposal_path(ctx, proposal["id"]) <> "/" <> operation, Jason.encode!(%{}))

      assert csrf_response.status == 403
      assert json_response(csrf_response, 403)["error"]["code"] == "csrf_required"
    end
  end

  test "a proposal token can create a proposal in a server-designated test dataset", ctx do
    doc = create_draft(ctx, "test-dataset")
    dataset = Tenancy.get_dataset(ctx.project, @dataset)
    dataset |> Ecto.Changeset.change(test_dataset: true) |> Repo.update!()

    assert %{"id" => id} = propose(ctx, doc, "Test edit")
    assert is_binary(id)

    assert %{"error" => %{"code" => "test_dataset_forbidden"}} =
             token_request(ctx, ctx.publisher_raw)
             |> post(collection_path(ctx), Jason.encode!(%{"actor_class" => "b3_propose"}))
             |> json_response(403)
  end

  test "browser-authored proposals are visible to reviewers but not other tokens", ctx do
    doc = create_draft(ctx, "scoping")

    body = %{
      "doc_id" => doc.doc_id,
      "ifRevisionID" => doc.rev,
      "selection" => ["title"],
      "instruction" => "Reviewer edit",
      "actor_class" => "agent"
    }

    response = browser_request(ctx) |> post(collection_path(ctx), Jason.encode!(body))
    assert %{"result" => %{"id" => id, "actor" => actor}} = json_response(response, 201)
    assert actor == %{"class" => "human", "id" => ctx.reviewer.id}
    assert [] == index(ctx)

    assert %{"error" => %{"code" => "not_found"}} =
             token_request(ctx) |> get(proposal_path(ctx, id)) |> json_response(404)

    assert %{"result" => %{"rows" => [%{"after" => "Reviewer edit"}]}} =
             browser_request(ctx) |> get(proposal_path(ctx, id)) |> json_response(200)

    assert %{"error" => %{"code" => "missing_idempotency_key", "request_id" => _}} =
             action_response(ctx, id, "apply") |> json_response(400)

    assert %{"error" => %{"code" => "forbidden", "reason" => "dataset_not_bound"}} =
             token_request(ctx) |> get(collection_path(ctx, "elsewhere")) |> json_response(403)
  end

  test "a contributor may approve a draft but lacks permission to publish it", ctx do
    seat = Tenancy.Auth.membership(ctx.reviewer, ctx.workspace.id)
    seat |> Ecto.Changeset.change(role: "contributor") |> Repo.update!()
    doc = create_draft(ctx, "contributor")
    proposal = propose(ctx, doc, "Draft only")
    applied = action(ctx, proposal["id"], "apply", %{}, idempotency_key: "contributor")

    assert %{"error" => %{"code" => "forbidden"}} =
             action_response(ctx, proposal["id"], "publish") |> json_response(403)

    assert {:ok, draft} = read(ctx, doc.doc_id)
    assert draft.rev == applied["_rev"]
    assert {:error, :not_found} = read(ctx, published_id(doc))
  end

  defp create_draft(ctx, suffix) do
    id = "drafts.proposal-http-#{suffix}-#{Ecto.UUID.generate()}"

    {:ok, {_, [%{document: %{"_rev" => rev}}]}} =
      Content.apply_mutations(
        [
          %{
            "createOrReplace" => %{
              "_id" => id,
              "_type" => @type_name,
              "title" => "Original",
              "note" => "Untouched"
            }
          }
        ],
        @dataset,
        ctx.opts
      )

    {:ok, doc} = read(ctx, id)
    assert doc.rev == rev
    doc
  end

  defp propose(ctx, doc, title) do
    response =
      token_request(ctx)
      |> post(
        collection_path(ctx),
        Jason.encode!(%{
          "doc_id" => doc.doc_id,
          "ifRevisionID" => doc.rev,
          "selection" => ["title"],
          "instruction" => title
        })
      )

    json_response(response, 201)["result"]
  end

  defp index(ctx) do
    token_request(ctx)
    |> get(collection_path(ctx))
    |> json_response(200)
    |> Map.fetch!("result")
  end

  defp show(ctx, proposal_id) do
    token_request(ctx)
    |> get(proposal_path(ctx, proposal_id))
    |> json_response(200)
    |> Map.fetch!("result")
  end

  defp action(ctx, proposal_id, operation, body \\ %{}, opts \\ []) do
    ctx
    |> action_response(proposal_id, operation, body, opts)
    |> json_response(200)
    |> Map.fetch!("result")
  end

  defp action_response(ctx, proposal_id, operation, body \\ %{}, opts \\ []) do
    conn =
      ctx
      |> browser_request()
      |> maybe_idempotency_key(operation, Keyword.get(opts, :idempotency_key))

    post(
      conn,
      proposal_path(ctx, proposal_id) <> "/" <> operation,
      Jason.encode!(body)
    )
  end

  defp token_action_response(ctx, raw, proposal_id, operation, opts) do
    conn =
      if Keyword.fetch!(opts, :mixed_session?) do
        browser_request(ctx)
      else
        scoped_conn()
        |> json_request()
      end

    conn
    |> maybe_idempotency_key(operation, Keyword.get(opts, :idempotency_key))
    |> put_req_header("authorization", "Bearer " <> raw)
    |> post(proposal_path(ctx, proposal_id) <> "/" <> operation, Jason.encode!(%{}))
  end

  defp browser_request(ctx) do
    scoped_conn()
    |> Plug.Test.init_test_session(%{"user_session" => ctx.reviewer_session})
    |> json_request()
    |> put_req_header("x-requested-with", "bp-studio")
  end

  defp token_request(ctx, raw \\ nil) do
    scoped_conn()
    |> json_request()
    |> put_req_header("authorization", "Bearer " <> (raw || ctx.proposal_raw))
  end

  defp json_request(conn), do: put_req_header(conn, "content-type", "application/json")

  defp collection_path(ctx, dataset \\ @dataset) do
    "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/v1/data/proposals/#{dataset}/#{@type_name}"
  end

  defp proposal_path(ctx, proposal_id), do: collection_path(ctx) <> "/" <> proposal_id

  defp published_id(doc), do: String.replace_prefix(doc.doc_id, "drafts.", "")

  defp maybe_idempotency_key(conn, operation, key)
       when operation in ["apply", "undo"] and is_binary(key),
       do: put_req_header(conn, "idempotency-key", key)

  defp maybe_idempotency_key(conn, _operation, _key), do: conn

  defp read(ctx, id),
    do: Content.get_document(id, @type_name, @dataset, ctx.opts)
end
