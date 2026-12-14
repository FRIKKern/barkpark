defmodule BarkparkWeb.Plugs.TestDatasetWriteTest do
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Auth, Content, Repo, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @create %{create: %{_id: "drafts.gate-post", _type: "post", title: "Trial"}}
  @publish %{publish: %{id: "gate-post", type: "post"}}

  setup do
    ws = create_workspace!()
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
      Auth.create_claude_session_token(ctx.token, Ecto.UUID.generate())

    {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, token.id)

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
    browser |> send_json(ctx.path, %{mutations: [@publish]}) |> json_response(200)
    assert {:ok, _} = Content.get_document("gate-post", "post", "trial", ctx.scope)
  end

  test "the server-bound approver can publish a draft but cannot mix a write into the batch",
       ctx do
    user = member(ctx.ws)
    raw = "approver_" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "approver", "trial", ~w(read write publish), ctx.ws.id,
        owner_user_id: user.id
      )

    prior = Application.fetch_env(:barkpark, :test_dataset_g_approver)

    Application.put_env(:barkpark, :test_dataset_g_approver, %{
      token_id: token.id,
      user_id: user.id
    })

    on_exit(fn ->
      case prior do
        :error -> Application.delete_env(:barkpark, :test_dataset_g_approver)
        {:ok, value} -> Application.put_env(:barkpark, :test_dataset_g_approver, value)
      end
    end)

    for ops <- [[@create], [@publish, @create], [Map.merge(@publish, @create)]] do
      bearer(raw) |> send_json(ctx.path, %{mutations: ops}) |> assert_forbidden()
    end

    {:ok, _} =
      Content.create_document(
        "post",
        %{"_id" => "drafts.gate-post", "title" => "Trial"},
        "trial",
        ctx.scope
      )

    actions_path = "/w/#{ctx.ws.slug}/p/default/v2025-02-19/data/actions/trial"
    publish = %{actionType: "sanity.action.document.publish", publishedId: "gate-post"}
    edit = %{actionType: "sanity.action.document.edit", publishedId: "gate-post"}

    bearer(ctx.raw) |> send_json(actions_path, %{actions: [publish]}) |> assert_forbidden()
    bearer(raw) |> send_json(actions_path, %{actions: [publish, edit]}) |> assert_forbidden()

    bearer(raw)
    |> send_json(actions_path, %{actions: [publish], dryRun: true})
    |> json_response(200)

    bearer(raw) |> send_json(ctx.path, %{mutations: [@publish]}) |> json_response(200)
    assert {:ok, _} = Content.get_document("gate-post", "post", "trial", ctx.scope)
  end

  test "the same slug in another project keeps ordinary write access", ctx do
    project = create_project!(ctx.ws)
    {:ok, _} = Tenancy.get_or_create_dataset(project, "trial")
    path = "/w/#{ctx.ws.slug}/p/#{project.slug}/v1/data/mutate/trial"
    bearer(ctx.raw) |> send_json(path, %{mutations: [@create]}) |> json_response(200)
  end

  defp member(ws) do
    user = Barkpark.AccountsFixtures.register_user("#{Ecto.UUID.generate()}@example.com")
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")
    user
  end

  defp bearer(raw), do: put_req_header(scoped_conn(), "authorization", "Bearer " <> raw)

  defp send_json(conn, path, body) do
    conn |> put_req_header("content-type", "application/json") |> post(path, Jason.encode!(body))
  end

  defp assert_forbidden(conn) do
    assert %{"error" => %{"code" => "test_dataset_forbidden"}} = json_response(conn, 403)
  end
end
