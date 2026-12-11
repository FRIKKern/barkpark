defmodule BarkparkWeb.WorkspaceAdminTokenDenyDefaultTest do
  @moduledoc """
  #36377: a workspace admin seat token is an admin only where a caller admits
  it. `Tenancy.Auth.workspace_admin?/2,/3` and every scoped admin gate without
  `seat: :admit` refuse it; the allowlisted routes still work.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Auth, Repo}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Sharing.{Links, PreviewLinks}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.HostExecutionGate
  alias BarkparkWeb.Plugs.RequireWorkspaceRole

  @password "synthetic-deny-default-password"
  @schema %{"name" => "ci_post", "title" => "CI Post", "visibility" => "private", "fields" => []}

  setup do
    ws = create_workspace!()
    project = create_project!(ws)
    user = create_user!()
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")

    %{"token" => raw, "personal_access_token" => pat} =
      post(req(session!(user)), "/v1/auth/tokens", %{
        "workspace" => ws.slug,
        "seat" => "admin",
        "name" => "CI deny-default",
        "ttl_seconds" => 3600,
        "current_password" => @password
      })
      |> json_response(201)

    token = Repo.get!(ApiToken, pat["id"])
    assert token.seat_scope == "workspace_admin"

    %{ws: ws, user: user, raw: raw, token: token, base: "/w/#{ws.slug}/p/#{project.slug}"}
  end

  test "the admin predicates and their wrappers deny a seat token", ctx do
    %{token: token, ws: ws} = ctx

    refute TenancyAuth.workspace_admin?(token, ws.id)
    refute TenancyAuth.workspace_admin?(token.id, ws.id)
    refute TenancyAuth.workspace_admin?(token.id, ws.id, :api_token)
    refute Links.workspace_admin?(token, ws.id)
    refute PreviewLinks.workspace_admin?(token, ws.id)

    host_session = %{execution_target: "registered_host", owner_workspace_id: ws.id}
    refute HostExecutionGate.may_see_session?(token, host_session)
    assert HostExecutionGate.authorize_turn(token, host_session) == {:error, :host_admin_required}

    assert TenancyAuth.workspace_admin_on_seat_route?(token, ws.id)
    assert TenancyAuth.workspace_admin?(ctx.user, ws.id)
  end

  test "an admin token without a seat scope keeps its workspace admin authority", ctx do
    {:ok, plain} =
      Auth.create_token(
        Ecto.UUID.generate(),
        "plain",
        "production",
        ~w(read write admin),
        ctx.ws.id,
        owner_user_id: ctx.user.id
      )

    assert TenancyAuth.workspace_admin?(plain, ctx.ws.id)
    assert TenancyAuth.workspace_admin?(plain.id, ctx.ws.id, :api_token)
    assert TenancyAuth.workspace_admin_on_seat_route?(plain, ctx.ws.id)
  end

  test "a scoped admin gate refuses a seat token unless it was given seat: :admit", ctx do
    conn =
      scoped_conn()
      |> Map.put(:method, "POST")
      |> assign(:api_token, ctx.token)
      |> assign(:current_workspace, ctx.ws)

    refused = RequireWorkspaceRole.call(conn, RequireWorkspaceRole.init([]))
    assert refused.halted
    assert %{"error" => %{"code" => "scoped_admin_token_forbidden"}} = json_response(refused, 403)

    admitted = RequireWorkspaceRole.call(conn, RequireWorkspaceRole.init(seat: :admit))
    refute admitted.halted

    assert_raise ArgumentError, fn -> RequireWorkspaceRole.init(seat: :yes) end
  end

  test "the document action list, a scoped admin read off the allowlist, refuses it", ctx do
    path = "#{ctx.base}/v1/data/doc/production/ci_post/ci-1/actions"

    assert %{"error" => %{"code" => "scoped_admin_token_forbidden"}} =
             get(req(ctx.raw), path) |> json_response(403)
  end

  test "the allowlisted routes still admit the seat token", ctx do
    assert post(req(ctx.raw), "#{ctx.base}/v1/schemas/production", @schema).status == 201

    for path <- [
          "/v1/data/search/production/insights",
          "/v1/data/search/production/synonyms",
          "/v1/media/production/search/insights",
          "/v1/media/production/search/synonyms"
        ] do
      assert get(req(ctx.raw), ctx.base <> path).status == 200, path
    end
  end

  defp create_user! do
    email = "deny-default-#{Ecto.UUID.generate()}@example.test"
    {:ok, user} = Accounts.register_user(%{email: email, password: @password})
    Accounts.confirm_provisioned_user(user)
    user
  end

  defp session!(user) do
    post(scoped_conn(), "/v1/auth/login", %{"email" => user.email, "password" => @password})
    |> json_response(201)
    |> Map.fetch!("token")
  end

  defp req(token), do: put_req_header(scoped_conn(), "authorization", "Bearer #{token}")
end
