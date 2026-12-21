defmodule BarkparkWeb.ProposalSessionSecurityTest do
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query

  alias Barkpark.{Auth, ChatHosts, Content, Repo}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content.{CallerContext, Document, MutationEvent, Revision, ScheduledPublish}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.Studio.Caps

  @dataset "production"
  @type_name "proposal_notice"

  setup do
    {workspace, project} = ensure_default_scope!()
    publisher_raw = Ecto.UUID.generate()
    writer_raw = Ecto.UUID.generate()

    {:ok, publisher} =
      Auth.create_token(
        publisher_raw,
        "publisher",
        @dataset,
        ~w(read write publish),
        workspace.id
      )

    {:ok, writer} =
      Auth.create_token(writer_raw, "writer", @dataset, ~w(read write), workspace.id)

    {:ok, {raw, session}} =
      Auth.create_claude_session_token(publisher, Ecto.UUID.generate(),
        workspace_id: workspace.id,
        project_id: project.id,
        dataset: @dataset,
        permissions: ~w(write publish admin)
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Notice",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    draft = Ecto.UUID.generate()
    live = Ecto.UUID.generate()

    for id <- [draft, live] do
      {:ok, _} =
        Content.create_document(@type_name, %{"doc_id" => id, "title" => "Original"}, @dataset)
    end

    {:ok, _} = Content.publish_document(live, @type_name, @dataset)

    %{
      workspace: workspace,
      project: project,
      publisher: publisher,
      publisher_raw: publisher_raw,
      writer: writer,
      writer_raw: writer_raw,
      session: session,
      raw: raw,
      draft: draft,
      live: live
    }
  end

  test "the stored agent class grants proposals but neither direct edits nor host access", ctx do
    assert "bpcs_" <> _ = ctx.raw
    assert {:ok, token} = Auth.verify_token(ctx.raw)
    assert token.id == ctx.session.id
    assert token.token_class == "b3_propose"
    assert token.permissions == ~w(read propose chat)
    assert token.workspace_id == ctx.workspace.id
    assert token.project_id == ctx.project.id
    assert token.dataset_bound and token.dataset == @dataset
    assert {:error, :invalid_credential} = ChatHosts.authenticate(ctx.raw)
    assert {:ok, _, chat} = Auth.create_chat_token("chat", @dataset, ctx.workspace.id)
    refute chat.token_class == token.token_class
    refute TenancyAuth.permits?(chat, :propose)

    caps =
      Caps.derive_from_assigns(%{
        api_token: token,
        current_workspace: ctx.workspace,
        current_project: ctx.project
      })

    assert caps == %{read: true, propose: true, write: false, publish: false, admin: false}

    for principal <- [token, CallerContext.from_token(token)], {action, allowed} <- caps do
      expected = if allowed, do: :ok, else: {:error, :forbidden}
      assert TenancyAuth.authorize(principal, ctx.workspace.id, action) == expected
    end

    assert TenancyAuth.authorize(ctx.publisher, ctx.workspace.id, :publish) == :ok
    assert TenancyAuth.authorize(ctx.writer, ctx.workspace.id, :write) == :ok
    assert TenancyAuth.authorize(ctx.writer, ctx.workspace.id, :publish) == {:error, :forbidden}
    assert TenancyAuth.role_permits?("contributor", ctx.workspace.id, :propose)
    refute TenancyAuth.role_permits?("contributor", ctx.workspace.id, :publish)
  end

  test "reads stay within the selected workspace, project and dataset", ctx do
    other = create_project!(ctx.workspace)
    foreign = create_project!(create_workspace!())
    path = "/v1/data/doc/#{@dataset}/#{@type_name}/#{ctx.live}"
    prefix = "/w/#{ctx.workspace.slug}/p/"
    assert json_response(get(request(ctx.raw), path), 200)
    assert json_response(get(request(ctx.raw), prefix <> ctx.project.slug <> path), 200)
    assert json_response(get(request(ctx.raw), prefix <> other.slug <> path), 403)
    assert json_response(get(request(ctx.raw), String.replace(path, @dataset, "staging")), 403)

    assert {:error, :project_binding} =
             Auth.create_claude_session_token(ctx.publisher, Ecto.UUID.generate(),
               project_id: foreign.id
             )
  end

  test "the database refuses to clear a proposal session's project", ctx do
    changeset =
      ctx.session |> ApiToken.changeset(%{}) |> Ecto.Changeset.put_change(:project_id, nil)

    assert {:error, rejected} = Repo.update(changeset, mode: :savepoint)
    assert rejected.errors[:token_class]
    assert Repo.get!(ApiToken, ctx.session.id).project_id == ctx.project.id
  end

  test "the stored class cannot be widened or supplied through ordinary token attributes", ctx do
    changeset =
      ApiToken.changeset(ctx.session, %{permissions: ~w(read propose chat write publish)})

    assert {:error, rejected} = Repo.update(changeset, mode: :savepoint)
    assert rejected.errors[:token_class]
    assert Repo.get!(ApiToken, ctx.session.id).permissions == ~w(read propose chat)

    attrs = %{token_class: "b3_propose", project_id: ctx.project.id}
    refute ApiToken.changeset(ctx.writer, attrs).changes[:token_class]
    refute ApiToken.changeset(ctx.writer, attrs).changes[:project_id]
  end

  test "a publisher's session cannot delete, publish or unpublish, alone or in a mixed batch",
       ctx do
    before = snapshot(ctx)
    assert json_response(mutate(ctx.raw, [patch_draft(ctx)]), 403)
    assert snapshot(ctx) == before
    assert_denied(ctx, ctx.raw, ~w(delete publish unpublish))
  end

  test "a regular writer cannot publish, unpublish or delete live content, even after a valid edit",
       ctx do
    assert_denied(ctx, ctx.writer_raw, ~w(delete publish unpublish))
    assert json_response(mutate(ctx.writer_raw, [patch_draft(ctx)]), 200)
    assert json_response(mutate(ctx.publisher_raw, [operation(ctx, "publish")]), 428)

    approved =
      BarkparkWeb.PublishReviewTestHelpers.approve_token(
        ctx.publisher_raw,
        @dataset,
        ctx.draft,
        @type_name
      )

    assert json_response(mutate(ctx.publisher_raw, [%{"publish" => approved}]), 200)
    assert json_response(mutate(ctx.publisher_raw, [operation(ctx, "unpublish")]), 200)
  end

  test "scheduling refuses a proposal session and a draft writer before queuing work", ctx do
    before = snapshot(ctx)
    at = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.to_iso8601()
    payload = %{"type" => @type_name, "id" => ctx.draft, "publishAt" => at}

    for raw <- [ctx.raw, ctx.writer_raw] do
      assert json_response(
               post(request(raw), "/v1/data/schedules/#{@dataset}", Jason.encode!(payload)),
               403
             )

      assert snapshot(ctx) == before
    end
  end

  defp assert_denied(ctx, raw, verbs) do
    before = snapshot(ctx)

    assert Enum.any?(
             before.documents,
             &(&1.doc_id == ctx.live and is_binary(&1.released_revision_id))
           )

    assert Enum.any?(
             before.documents,
             &(&1.doc_id == "drafts." <> ctx.draft and is_binary(&1.current_revision_id))
           )

    assert before.history != []

    scoped = "/w/#{ctx.workspace.slug}/p/#{ctx.project.slug}"

    for route <- ["", scoped], verb <- verbs, prefix <- [[], [patch_draft(ctx)]] do
      response = mutate(raw, prefix ++ [operation(ctx, verb)], route)
      assert %{"error" => %{"code" => "forbidden"}} = json_response(response, 403)
      assert snapshot(ctx) == before
    end
  end

  defp snapshot(ctx) do
    ids = [ctx.draft, ctx.live, "drafts." <> ctx.draft, "drafts." <> ctx.live]

    rows = fn schema ->
      Repo.all(from row in schema, where: row.doc_id in ^ids, order_by: row.id)
    end

    documents = rows.(Document)

    %{
      documents: documents,
      revisions: Enum.map(documents, &{&1.rev, &1.current_revision_id, &1.released_revision_id}),
      history: rows.(Revision),
      events: rows.(MutationEvent),
      schedules: rows.(ScheduledPublish),
      jobs: Repo.all(from job in Oban.Job, order_by: job.id)
    }
  end

  defp patch_draft(ctx),
    do: %{"patch" => %{"id" => ctx.draft, "type" => @type_name, "set" => %{"title" => "Changed"}}}

  defp operation(ctx, verb) do
    id = if verb == "publish", do: ctx.draft, else: ctx.live
    %{verb => %{"id" => id, "type" => @type_name}}
  end

  defp request(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
  end

  defp mutate(raw, operations, route \\ ""),
    do:
      post(
        request(raw),
        route <> "/v1/data/mutate/#{@dataset}",
        Jason.encode!(%{"mutations" => operations})
      )
end
