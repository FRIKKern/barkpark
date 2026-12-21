defmodule BarkparkWeb.Plugs.TestDatasetWriteTest do
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Auth, Content, Repo, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @create %{create: %{_id: "drafts.gate-post", _type: "post", title: "Trial"}}
  @publish %{publish: %{id: "gate-post", type: "post"}}

  setup do
    ws = create_workspace!()
    scope = trial_scope(ws)
    raw = "bp_cli_" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "g_approver", "trial", ~w(read write publish admin), ws.id)

    %{
      ws: ws,
      scope: scope,
      raw: raw,
      token: token,
      path: "/w/#{ws.slug}/p/default/v1/data/mutate/trial"
    }
  end

  test "a CLI token cannot choose its class or turn off the flag on scoped or flat writes", ctx do
    for path <- [ctx.path, "/v1/data/mutate/trial"], op <- [@create, @publish] do
      bearer(ctx.raw)
      |> send_json(path, %{mutations: [op], test_dataset: false, actor: "session_csrf"})
      |> assert_forbidden()
    end

    assert {:error, :not_found} =
             Content.get_document("drafts.gate-post", "post", "trial", ctx.scope)
  end

  test "a flat mutation checks the workspace inferred from the token's only seat", ctx do
    raw = "bp_unbound_" <> Ecto.UUID.generate()
    {:ok, token} = Auth.create_token(raw, "unbound", "trial", ~w(read write))
    {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, token.id)

    bearer(raw)
    |> send_json("/v1/data/mutate/trial", %{mutations: [@create]})
    |> assert_forbidden()
  end

  test "chathost credentials cannot write or publish", ctx do
    {:ok, {"bpcs_" <> _ = raw, token}} =
      Auth.create_claude_session_token(ctx.token, Ecto.UUID.generate(), dataset: "trial")

    assert TenancyAuth.member?(token, ctx.ws.id)

    for op <- [@create, @publish] do
      bearer(raw) |> send_json(ctx.path, %{mutations: [op]}) |> assert_forbidden()
    end
  end

  test "only the CSRF-checked account cookie can write, even when a bearer belongs to that user",
       ctx do
    user = member(ctx.ws)
    {:ok, session} = Accounts.create_user_session_token(user)

    bearer(session)
    |> put_req_header("x-requested-with", "XMLHttpRequest")
    |> send_json(ctx.path, %{mutations: [@create]})
    |> assert_forbidden()

    cookie = Plug.Test.init_test_session(scoped_conn(), %{"user_session" => session})

    assert %{"error" => %{"code" => "csrf_required"}} =
             cookie |> send_json(ctx.path, %{mutations: [@create]}) |> json_response(403)

    browser = put_req_header(cookie, "x-requested-with", "XMLHttpRequest")

    browser
    |> put_req_header("authorization", "Bearer " <> ctx.raw)
    |> send_json(ctx.path, %{mutations: [@create]})
    |> assert_forbidden()

    browser |> send_json(ctx.path, %{mutations: [@create]}) |> json_response(200)
    assert {:ok, _} = Content.get_document("drafts.gate-post", "post", "trial", ctx.scope)
    browser |> reviewed_publish(ctx.path) |> json_response(200)
    assert {:ok, _} = Content.get_document("gate-post", "post", "trial", ctx.scope)
  end

  test "an empty approver allow-list denies publishing on a test dataset", ctx do
    {raw, _token} = approver_token(ctx.ws, member(ctx.ws))
    configure_approver(%{})
    create_draft(ctx.scope)

    bearer(raw) |> send_json(ctx.path, %{mutations: [@publish]}) |> assert_forbidden()
  end

  test "approval in one workspace does not follow the owner to another test dataset", ctx do
    user = member(ctx.ws)
    {raw, token} = approver_token(ctx.ws, user)
    configure_approver(%{token_id: token.id, user_id: user.id})

    create_draft(ctx.scope)
    bearer(raw) |> reviewed_publish(ctx.path) |> json_response(200)

    other = create_workspace!()
    other_scope = trial_scope(other)
    create_draft(other_scope)
    path = "/w/#{other.slug}/p/default/v1/data/mutate/trial"

    assert %{"error" => %{"reason" => "not_a_member"}} =
             bearer(raw) |> send_json(path, %{mutations: [@publish]}) |> json_response(403)

    {:ok, _} = TenancyAuth.create_membership(other.id, user.id, "admin", "user")
    {other_raw, _token} = approver_token(other, user)
    bearer(other_raw) |> send_json(path, %{mutations: [@publish]}) |> assert_forbidden()

    assert {:ok, _} = Content.get_document("drafts.gate-post", "post", "trial", other_scope)
    assert {:error, :not_found} = Content.get_document("gate-post", "post", "trial", other_scope)
  end

  test "the server-bound approver can publish a draft but cannot mix a write into the batch",
       ctx do
    user = member(ctx.ws)
    {raw, token} = approver_token(ctx.ws, user)
    configure_approver(%{token_id: token.id, user_id: user.id})

    for ops <- [[@create], [@publish, @create], [Map.merge(@publish, @create)]] do
      bearer(raw) |> send_json(ctx.path, %{mutations: ops}) |> assert_forbidden()
    end

    create_draft(ctx.scope)

    actions_path = "/w/#{ctx.ws.slug}/p/default/v2025-02-19/data/actions/trial"
    publish = %{actionType: "sanity.action.document.publish", publishedId: "gate-post"}
    edit = %{actionType: "sanity.action.document.edit", publishedId: "gate-post"}

    bearer(ctx.raw) |> send_json(actions_path, %{actions: [publish]}) |> assert_forbidden()
    bearer(raw) |> send_json(actions_path, %{actions: [publish, edit]}) |> assert_forbidden()

    approval =
      BarkparkWeb.PublishReviewTestHelpers.approve(bearer(raw), ctx.path, %{
        "id" => "gate-post",
        "type" => "post"
      })

    bearer(raw)
    |> send_json(actions_path, %{
      actions: [Map.put(publish, :publishApproval, approval["publishApproval"])],
      dryRun: true
    })
    |> json_response(200)

    bearer(raw) |> reviewed_publish(ctx.path) |> json_response(200)
    assert {:ok, _} = Content.get_document("gate-post", "post", "trial", ctx.scope)
  end

  test "the same slug in another project keeps ordinary write access", ctx do
    project = create_project!(ctx.ws)
    {:ok, _} = Tenancy.get_or_create_dataset(project, "trial")
    path = "/w/#{ctx.ws.slug}/p/#{project.slug}/v1/data/mutate/trial"
    bearer(ctx.raw) |> send_json(path, %{mutations: [@create]}) |> json_response(200)
  end

  defp trial_scope(ws) do
    project = create_project!(ws, "default")
    scope = [workspace_id: ws.id, project_id: project.id]
    {:ok, dataset} = Tenancy.get_or_create_dataset(project, "trial")
    dataset |> Ecto.Changeset.change(test_dataset: true) |> Repo.update!()

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Post",
          "fields" => [%{"name" => "title", "type" => "string"}]
        },
        "trial",
        scope
      )

    scope
  end

  defp create_draft(scope) do
    {:ok, _} =
      Content.create_document(
        "post",
        %{"_id" => "drafts.gate-post", "title" => "Trial"},
        "trial",
        scope
      )
  end

  defp approver_token(ws, user) do
    raw = "approver_" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "approver", "trial", ~w(read write publish), ws.id,
        owner_user_id: user.id
      )

    {raw, token}
  end

  defp configure_approver(binding) do
    prior = Application.fetch_env(:barkpark, :test_dataset_g_approver)

    Application.put_env(:barkpark, :test_dataset_g_approver, binding)

    on_exit(fn ->
      case prior do
        :error -> Application.delete_env(:barkpark, :test_dataset_g_approver)
        {:ok, value} -> Application.put_env(:barkpark, :test_dataset_g_approver, value)
      end
    end)
  end

  defp member(ws) do
    user = Barkpark.AccountsFixtures.register_user("#{Ecto.UUID.generate()}@example.com")
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")
    user
  end

  defp bearer(raw), do: put_req_header(scoped_conn(), "authorization", "Bearer " <> raw)

  defp reviewed_publish(conn, path) do
    conn
    |> put_req_header("content-type", "application/json")
    |> BarkparkWeb.PublishReviewTestHelpers.reviewed_post(
      path,
      Jason.encode!(%{mutations: [@publish]})
    )
  end

  defp send_json(conn, path, body) do
    conn |> put_req_header("content-type", "application/json") |> post(path, Jason.encode!(body))
  end

  defp assert_forbidden(conn) do
    assert %{"error" => %{"code" => "test_dataset_forbidden"}} = json_response(conn, 403)
  end
end
