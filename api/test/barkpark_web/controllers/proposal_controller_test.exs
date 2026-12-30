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
            %{"name" => "note", "type" => "string"},
            %{"name" => "caption", "type" => "string"},
            %{"name" => "venue", "type" => "string"},
            %{"name" => "city", "type" => "string"},
            %{"name" => "removed", "type" => "string"},
            %{"name" => "reserved", "type" => "string", "private" => true}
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

    approval = approval(ctx, published_id(doc))
    published = action(ctx, proposal["id"], "publish", approval)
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

    replay = action(ctx, proposal["id"], "publish", %{})
    assert replay["_rev"] == published["_rev"]
  end

  test "a publish the type's field rules refuse lists each error in findings", ctx do
    doc = create_draft(ctx, "refused-publish")
    proposal = propose(ctx, doc, "Approved title")
    action(ctx, proposal["id"], "apply", %{}, idempotency_key: "apply-refused-publish")

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Proposal HTTP article",
          "fields" => [
            %{"name" => "title", "type" => "string", "validation" => %{"max" => 5}},
            %{"name" => "note", "type" => "string"}
          ]
        },
        @dataset,
        ctx.opts
      )

    approval = approval(ctx, published_id(doc))
    response = action_response(ctx, proposal["id"], "publish", approval)

    assert %{
             "code" => "validation_failed",
             "details" => %{"title" => ["Must be at most 5 characters"]},
             "findings" => [
               %{
                 "path" => "/title",
                 "message" => "Must be at most 5 characters",
                 "code" => "string_too_long",
                 "params" => %{"max" => 5}
               }
             ]
           } = json_response(response, 422)["error"]

    assert {:error, :not_found} = read(ctx, published_id(doc))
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
    approval = approval(ctx, id)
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

    response =
      action_response(
        ctx,
        proposal["id"],
        "publish",
        Map.put(approval, "ifRevisionID", later_rev)
      )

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

  import Phoenix.LiveViewTest

  defp editor_b(ctx) do
    user = Barkpark.AccountsFixtures.register_user("#{Ecto.UUID.generate()}@example.com")
    {:ok, _} = Tenancy.Auth.create_membership(ctx.workspace.id, user.id, "member", "user")
    {:ok, session} = Accounts.create_user_session_token(user)
    %{ctx | reviewer: user, reviewer_session: session}
  end

  defp mutate_as(ctx, mutation) do
    path = "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/v1/data/mutate/#{@dataset}"
    post(browser_request(ctx), path, Jason.encode!(%{"mutations" => [mutation]}))
  end

  defp ordinary(ctx, id, approval) do
    mutate_as(ctx, %{"publish" => Map.merge(%{"id" => id, "type" => @type_name}, approval)})
  end

  defp edit_as(ctx, doc, fields, unset \\ []) do
    patch = %{
      "id" => doc.doc_id,
      "type" => @type_name,
      "ifRevisionID" => doc.rev,
      "set" => fields,
      "unset" => unset
    }

    assert %{"results" => [%{"document" => %{"_rev" => rev}}]} =
             mutate_as(ctx, %{"patch" => patch}) |> json_response(200)

    {:ok, %{rev: ^rev} = draft} = read(ctx, Content.draft_id(doc.doc_id))
    draft
  end

  defp desk(ctx, id) do
    conn = Plug.Test.init_test_session(scoped_conn(), %{"user_session" => ctx.reviewer_session})

    path =
      "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/d/#{@dataset}/studio/_desk/#{@type_name};#{id}"

    {:ok, view, _} = live(conn, path)
    render_async(view)
    view
  end

  defp diff_digest(base, draft) do
    pair = {Map.take(base, [:title, :content]), Map.take(draft, [:title, :content])}
    Base.encode16(:crypto.hash(:sha256, :erlang.term_to_binary(pair, [:deterministic])))
  end

  defp review_as(ctx, id, more \\ %{}, status \\ 200) do
    path = "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/v1/data/publish-review/#{@dataset}"

    body = Map.merge(%{"id" => id, "type" => @type_name}, more)
    post(browser_request(ctx), path, Jason.encode!(body)) |> json_response(status)
  end

  test "a contributor's apply receipt is draft-only and the publisher must personally review the full diff",
       ctx do
    b = editor_b(ctx)
    seat = Tenancy.Auth.membership(b.reviewer, b.workspace.id)
    seat |> Ecto.Changeset.change(role: "contributor") |> Repo.update!()
    draft = create_draft(ctx, "handoff")
    id = published_id(draft)
    assert json_response(ordinary(ctx, id, approval(ctx, id)), 200)
    {:ok, base} = read(ctx, id)
    draft = edit_as(b, base, %{"venue" => "Sal C"})
    proposal = propose(ctx, draft, "Accepted by contributor")
    applied = action(b, proposal["id"], "apply", %{}, idempotency_key: "apply-only")
    {:ok, accepted} = read(ctx, draft.doc_id)
    assert accepted.rev == applied["_rev"]
    assert is_nil(Repo.get_by(Content.PublishApproval, draft_rev: accepted.rev))
    assert json_response(ordinary(b, id, %{}), 403)
    assert json_response(ordinary(ctx, id, %{"publishApproval" => applied}), 428)
    assert json_response(action_response(ctx, proposal["id"], "publish"), 428)
    view = desk(ctx, id)
    BarkparkWeb.EditorPost.press(view, "publish")

    assert has_element?(
             view,
             "[data-publish-diff] [data-field=title] ins",
             "Accepted by contributor"
           )

    assert has_element?(view, "[data-publish-diff] [data-field=venue] ins", "Sal C")
    assert {:ok, ^base} = read(ctx, id)
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)
    {:ok, published} = read(ctx, id)
    audit = Repo.get_by!(Content.PublishApproval, published_rev: published.rev)
    assert audit.actor_id == ctx.reviewer.id
    assert audit.draft_rev == accepted.rev
    assert audit.diff_digest == diff_digest(base, accepted)
  end

  test "a scheduled Havlys review cannot publish another editor's later Sal D edit", ctx do
    {b, base, draft, _proposal} = havlys(ctx)
    assert draft.content["venue"] == "Sal C"
    caller = Content.CallerContext.from_user(ctx.reviewer.id, load_grants: false)

    opts =
      [caller_context: caller, publish_approval: approval(ctx, base.doc_id)["publishApproval"]] ++
        ctx.opts

    {:ok, row} =
      Content.ScheduledPublishes.schedule(
        @type_name,
        base.doc_id,
        @dataset,
        DateTime.add(DateTime.utc_now(), 3600),
        opts
      )

    assert row.draft_rev == draft.rev
    edited = edit_as(b, draft, %{"venue" => "Sal D"})
    assert {:ok, %{status: "failed", reason: reason}} = Content.ScheduledPublishes.run(row.id)
    assert reason =~ "draft changed"
    assert {:ok, ^base} = read(ctx, base.doc_id)
    assert {:ok, ^edited} = read(ctx, draft.doc_id)
    assert_public(ctx, base.doc_id, base)
    refute Repo.get_by(Content.PublishApproval, draft_id: draft.id)
  end

  test "only the exact exclusive create can publish without a stored-draft review", ctx do
    draft = create_draft(ctx, "prior")
    id = published_id(draft)
    path = "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/v1/data/mutate/#{@dataset}"

    send_batch = fn ops ->
      post(browser_request(ctx), path, Jason.encode!(%{"mutations" => ops}))
    end

    create = fn id -> %{"create" => %{"_type" => @type_name, "_id" => id, "title" => "New"}} end
    publish = fn id -> %{"publish" => %{"id" => id, "type" => @type_name}} end
    fresh = "new-" <> Ecto.UUID.generate()
    assert json_response(send_batch.([create.(fresh), publish.(id)]), 428)
    assert json_response(send_batch.([create.(id), publish.(id)]), 409)
    assert {:ok, ^draft} = read(ctx, draft.doc_id)
    patch = %{"patch" => %{"id" => fresh, "type" => @type_name, "set" => %{"venue" => "Changed"}}}
    assert json_response(send_batch.([create.(fresh), patch, publish.(fresh)]), 428)
    assert {:error, :not_found} = read(ctx, Content.draft_id(fresh))
    assert json_response(send_batch.([create.(fresh), publish.(fresh)]), 200)
    {:ok, initial} = read(ctx, fresh)
    assert json_response(send_batch.([create.(fresh), publish.(fresh)]), 428)
    assert {:ok, ^initial} = read(ctx, fresh)
    assert {:error, :not_found} = read(ctx, Content.draft_id(fresh))
  end

  test "an optional signed first review still rejects substituted content", ctx do
    id = "first-" <> Ecto.UUID.generate()
    attrs = %{"_type" => @type_name, "_id" => id, "title" => "Havlys", "venue" => "Sal C"}
    op = %{"type" => @type_name, "id" => id}
    path = "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/v1/data/mutate/#{@dataset}"

    send_pair = fn create, publish ->
      post(
        browser_request(ctx),
        path,
        Jason.encode!(%{"mutations" => [%{"create" => create}, %{"publish" => publish}]})
      )
    end

    approved = BarkparkWeb.PublishReviewTestHelpers.approve(browser_request(ctx), path, op, attrs)
    assert json_response(send_pair.(Map.put(attrs, "venue", "Sal D"), approved), 409)
    assert {:error, :not_found} = read(ctx, id)
    assert {:error, :not_found} = read(ctx, Content.draft_id(id))
    assert json_response(send_pair.(attrs, approved), 200)
    {:ok, published} = read(ctx, id)
    assert published.content["venue"] == "Sal C"

    assert Repo.get_by!(Content.PublishApproval, published_rev: published.rev).actor_id ==
             ctx.reviewer.id
  end

  test "a partial reader cannot review a private deletion or receive its old value", ctx do
    b = editor_b(ctx)
    draft = create_draft(ctx, "private")
    id = published_id(draft)
    edit_as(ctx, draft, %{"reserved" => "Private booking note"})
    assert json_response(ordinary(ctx, id, approval(ctx, id)), 200)
    {:ok, base} = read(ctx, id)
    pending = edit_as(ctx, base, %{"venue" => "Sal C"}, ["reserved"])
    path = "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/v1/data/publish-review/#{@dataset}"
    denied = post(browser_request(b), path, Jason.encode!(%{"id" => id, "type" => @type_name}))
    assert json_response(denied, 403)
    refute denied.resp_body =~ "Private booking note"
    refute Map.has_key?(Jason.decode!(denied.resp_body), "review")
    assert {:ok, ^base} = read(ctx, id)
    assert {:ok, ^pending} = read(ctx, pending.doc_id)
    assert get_in(review_as(ctx, id), ["before", "content", "reserved"]) == "Private booking note"
  end

  defp havlys(ctx) do
    b = editor_b(ctx)
    draft = create_draft(ctx, "havlys")
    id = published_id(draft)

    draft =
      edit_as(b, draft, %{
        "venue" => "Sal A",
        "caption" => "19:00",
        "removed" => "Old poster",
        "city" => "Bergen"
      })

    assert json_response(ordinary(ctx, id, approval(ctx, id)), 200)
    {:ok, base} = read(ctx, id)
    assert base.content == draft.content
    draft = edit_as(b, base, %{"title" => "Havlys live", "venue" => "Sal C"}, ["removed"])
    proposal = propose(ctx, draft, "20:00", "caption")
    applied = action(ctx, proposal["id"], "apply", %{}, idempotency_key: "apply-caption")
    {:ok, draft} = read(ctx, draft.doc_id)
    assert draft.rev == applied["rev_after"]
    assert draft.content["caption"] == "20:00"
    {b, base, draft, proposal["id"]}
  end

  defp assert_public(ctx, id, expected) do
    for {surface, fields} <- [
          home: ~w(title caption),
          calendar: ~w(title venue caption),
          event: ~w(title venue caption city removed)
        ] do
      query = ~s(*[_id == "#{id}" && _type == "#{@type_name}"]{#{Enum.join(fields, ", ")}})
      path = "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/v2025-02-19/data/query/#{@dataset}"
      params = URI.encode_query(%{"query" => query, "perspective" => "published"})

      assert %{"result" => [doc]} =
               token_request(ctx, ctx.publisher_raw)
               |> get(path <> "?" <> params)
               |> json_response(200)

      values = Map.put(expected.content, "title", expected.title)

      for key <- fields,
          do: assert(doc[key] == values[key], "#{surface} projection differs for #{key}")
    end
  end

  test "two editors must confirm the entire public version again after a venue edit", ctx do
    {b, base, draft, proposal} = havlys(ctx)
    id = base.doc_id
    view = desk(ctx, id)
    BarkparkWeb.EditorPost.press(view, "publish")
    assert has_element?(view, "[data-publish-diff] [data-field=title] ins", "Havlys live")
    assert has_element?(view, "[data-publish-diff] [data-field=venue] ins", "Sal C")
    assert has_element?(view, "[data-publish-diff] [data-field=caption] ins", "20:00")
    assert has_element?(view, "[data-publish-diff] [data-field=removed] del", "Old poster")
    assert has_element?(view, "[data-publish-result]", "Bergen")
    refute has_element?(view, "[data-publish-result]", "Old poster")
    assert {:ok, ^base} = read(ctx, id)
    assert json_response(ordinary(ctx, id, %{"ifRevisionID" => draft.rev}), 428)
    assert json_response(action_response(ctx, proposal, "publish"), 428)
    approved = approval(ctx, id)
    assert json_response(ordinary(b, id, approved), 409)

    assert json_response(action_response(b, proposal, "publish", approved), 409)["error"]["code"] ==
             "proposal_stale"

    assert json_response(
             ordinary(ctx, id, put_in(approved, ["publishApproval", "confirm"], false)),
             428
           )

    assert {:ok, ^base} = read(ctx, id)
    newer = edit_as(b, draft, %{"venue" => "Sal D"})

    assert json_response(ordinary(ctx, id, approved), 409)["error"]["code"] ==
             "publish_review_stale"

    assert json_response(action_response(ctx, proposal, "publish", approved), 409)["error"][
             "code"
           ] == "proposal_stale"

    BarkparkWeb.PublishReviewTestHelpers.confirm(view)
    assert {:ok, ^base} = read(ctx, id)
    assert {:ok, ^newer} = read(ctx, draft.doc_id)
    assert_public(ctx, id, base)
    digest = diff_digest(base, newer)
    assert has_element?(view, "#publish-review article[data-diff-digest='#{digest}']")
    assert has_element?(view, "[data-publish-diff] [data-field=venue] ins", "Sal D")
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)
    {:ok, published} = read(ctx, id)
    assert published.content === newer.content
    assert published.title == newer.title
    assert {:error, :not_found} = read(ctx, draft.doc_id)
    assert_public(ctx, id, newer)
    audit = Repo.get_by!(Content.PublishApproval, published_rev: published.rev)
    assert audit.actor_id == ctx.reviewer.id
    assert audit.base_rev == base.rev
    assert audit.draft_rev == newer.rev
    assert audit.diff_digest == digest
    assert audit.draft_id == newer.id
    assert is_nil(audit.proposal_id)
  end

  test "a changed public base alone invalidates both routes and fresh proposal approval publishes the reviewed draft",
       ctx do
    {b, base, draft, proposal} = havlys(ctx)
    draft = edit_as(b, draft, %{"venue" => "Sal D"})
    old = approval(ctx, base.doc_id)
    # A separate writer advances just the public row.
    changed =
      Repo.update!(
        Ecto.Changeset.change(base, rev: Content.Writer.generate_rev(), title: "New baseline")
      )

    assert json_response(ordinary(ctx, base.doc_id, old), 409)
    assert json_response(action_response(ctx, proposal, "publish", old), 409)
    assert {:ok, ^changed} = read(ctx, base.doc_id)
    assert {:ok, ^draft} = read(ctx, draft.doc_id)

    # The public title is newer than the draft: the publisher says that it may go.
    refused = review_as(ctx, base.doc_id, %{}, 409)
    assert refused["error"]["code"] == "draft_behind_published"
    review = review_as(ctx, base.doc_id, %{"overPublished" => changed.rev})
    assert review["diffDigest"] == diff_digest(changed, draft)
    assert review["draftRevision"] == draft.rev
    assert review["publishedRevision"] == changed.rev
    approved = %{"publishApproval" => %{"review" => review["review"], "confirm" => true}}
    result = action(ctx, proposal, "publish", approved)
    assert json_response(action_response(b, proposal, "publish", approved), 409)
    assert {:ok, published} = read(ctx, base.doc_id)
    assert result["_rev"] == published.rev
    assert published.content === draft.content
    assert published.title == draft.title
    audit = Repo.get_by!(Content.PublishApproval, published_rev: result["_rev"])
    assert audit.proposal_id == proposal
    assert audit.diff_digest == review["diffDigest"]
    assert audit.draft_id == draft.id
    assert audit.base_rev == changed.rev
    assert audit.draft_rev == draft.rev
    assert audit.actor_id == ctx.reviewer.id
    assert_public(ctx, base.doc_id, draft)
  end

  test "first publication shows the entire draft and cancel invalidates the displayed confirmation",
       ctx do
    draft = create_draft(ctx, "first")
    view = desk(ctx, published_id(draft))
    BarkparkWeb.EditorPost.press(view, "publish")
    assert has_element?(view, "#publish-review", "First publication")
    assert has_element?(view, "[data-publish-result]", "Original")
    assert has_element?(view, "[data-publish-result]", "Untouched")
    assert {:error, :not_found} = read(ctx, published_id(draft))
    render_click(view, "close-publish-review", %{})
    BarkparkWeb.EditorPost.press(view, "publish", %{"confirm_review" => "forged"})
    refute has_element?(view, "#approve-publication")
    assert {:error, :not_found} = read(ctx, published_id(draft))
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

  defp propose(ctx, doc, title, field \\ "title") do
    response =
      token_request(ctx)
      |> post(
        collection_path(ctx),
        Jason.encode!(%{
          "doc_id" => doc.doc_id,
          "ifRevisionID" => doc.rev,
          "selection" => [field],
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

  defp action(ctx, proposal_id, operation, body, opts \\ []) do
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

  defp approval(ctx, id) do
    path = "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}/v1/data/mutate/#{@dataset}"

    op =
      BarkparkWeb.PublishReviewTestHelpers.approve(browser_request(ctx), path, %{
        "id" => id,
        "type" => @type_name
      })

    Map.take(op, ["publishApproval"])
  end

  defp published_id(doc), do: String.replace_prefix(doc.doc_id, "drafts.", "")

  defp maybe_idempotency_key(conn, operation, key)
       when operation in ["apply", "undo"] and is_binary(key),
       do: put_req_header(conn, "idempotency-key", key)

  defp maybe_idempotency_key(conn, _operation, _key), do: conn

  defp read(ctx, id),
    do: Content.get_document(id, @type_name, @dataset, ctx.opts)
end
