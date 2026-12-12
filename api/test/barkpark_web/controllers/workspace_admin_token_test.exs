defmodule BarkparkWeb.WorkspaceAdminTokenTest do
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query

  alias Barkpark.{Accounts, Auth, Repo, Tenancy}
  alias Barkpark.Audit.Event
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Tenancy.{Members, Membership}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.Plugs.{RequireAdmin, RequireChatAccess}
  alias BarkparkWeb.Router

  @password "synthetic-workspace-admin-password"
  @schema %{"name" => "ci_post", "title" => "CI Post", "visibility" => "private", "fields" => []}
  @dataset "ci-dataset"

  setup do
    ws = create_workspace!()
    project = create_project!(ws)
    user = create_user!()
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, "admin", "user")

    %{
      ws: ws,
      project: project,
      user: user,
      base: "/w/#{ws.slug}/p/#{project.slug}",
      session: session!(user),
      mint: %{
        "workspace" => ws.slug,
        "seat" => "admin",
        "name" => "CI workspace",
        "ttl_seconds" => 3600,
        "current_password" => @password
      }
    }
  end

  test "mint records the holder, scope, sole seat, expiry and workspace audit", ctx do
    {_, token, pat} = mint!(ctx)

    assert token.owner_user_id == ctx.user.id
    assert token.workspace_id == ctx.ws.id
    assert token.seat_scope == "workspace_admin"
    assert token.permissions == ~w(read write publish)
    assert pat["seat"] == "admin"
    assert pat["expires_at"] == DateTime.to_iso8601(token.expires_at)
    assert [%Membership{workspace_id: ws_id, role: "admin"}] = seats(token)
    assert ws_id == ctx.ws.id

    audit = Repo.get_by!(Event, subject: token.id, action: "workspace_admin_token_minted")
    assert audit.workspace_id == ctx.ws.id
    assert audit.actor_id == ctx.user.id
    assert audit.metadata["workspace_slug"] == ctx.ws.slug
    assert audit.metadata["seat_role"] == "admin"
    assert audit.metadata["permissions"] == ~w(read write publish)
    assert audit.metadata["expires_at"] == pat["expires_at"]

    legacy = ctx.mint |> Map.delete("seat") |> then(&mint_request(ctx.session, &1))
    legacy_id = json_response(legacy, 201)["personal_access_token"]["id"]

    assert Repo.get_by!(Event, subject: legacy_id, action: "personal_access_token_minted").workspace_id ==
             ctx.ws.id
  end

  test "a named dataset is created by schema upsert and supports normal CI writes, empty and delete",
       ctx do
    {raw, _, _} = mint!(ctx)
    assert Tenancy.get_dataset(ctx.project, @dataset) == nil

    assert %{"name" => "ci_post"} =
             post(req(raw), "#{ctx.base}/v1/schemas/#{@dataset}", @schema)
             |> json_response(201)

    assert dataset = Tenancy.get_dataset(ctx.project, @dataset)
    mutate = "#{ctx.base}/v1/data/mutate/#{@dataset}"

    assert %{"results" => [_]} =
             post(req(raw), mutate, %{
               "mutations" => [%{"create" => %{"_id" => "ci-1", "_type" => "ci_post"}}]
             })
             |> json_response(200)

    assert %{"results" => [_]} =
             post(req(raw), mutate, %{
               "mutations" => [%{"patch" => %{"id" => "ci-1", "set" => %{"title" => "updated"}}}]
             })
             |> json_response(200)

    assert %{"emptied" => true, "documents" => 1} =
             post(req(raw), "#{ctx.base}/v1/datasets/#{@dataset}/empty", %{})
             |> json_response(200)

    assert Tenancy.get_dataset(ctx.project, @dataset).id == dataset.id

    assert delete(req(raw), "#{ctx.base}/v1/schemas/#{@dataset}/ci_post").status in [200, 204]

    assert %{"deleted" => true} =
             delete(req(raw), "#{ctx.base}/v1/datasets/#{@dataset}") |> json_response(200)

    refute Tenancy.get_dataset(ctx.project, @dataset)
  end

  test "the holder's other workspace grants the token no access or second seat", ctx do
    other = create_workspace!()
    project = create_project!(other)
    {:ok, _} = TenancyAuth.create_membership(other.id, ctx.user.id, "admin", "user")
    {raw, token, _} = mint!(ctx)
    base = "/w/#{other.slug}/p/#{project.slug}"

    assert get(req(raw), "#{base}/v1/schemas/production").status in [403, 404]
    assert post(req(raw), "#{base}/v1/schemas/production", @schema).status in [403, 404]
    assert delete(req(raw), "#{base}/v1/datasets/#{@dataset}").status in [403, 404]
    assert post(req(raw), "/v1/schemas/production", @schema).status == 403
    assert get(req(raw), "/v1/schemas/production").status == 403

    assert {:error, %Ecto.Changeset{}} =
             TenancyAuth.create_membership(other.id, token.id, "member")

    assert {:error, %Ecto.Changeset{}} =
             TenancyAuth.create_membership(ctx.ws.id, token.id, "owner")

    assert post(req(raw), "/api/workspaces", %{"name" => "extra", "slug" => "extra"}).status ==
             403

    assert [%Membership{workspace_id: ws_id, role: "admin"}] = seats(token)
    assert ws_id == ctx.ws.id
  end

  test "no global chat or instance operator route admits the token", ctx do
    {raw, token, _} = mint!(ctx)
    conn = req(raw) |> assign(:api_token, token)
    assert RequireAdmin.call(conn, []).status == 403
    chat = RequireChatAccess.call(conn, [])
    assert chat.status == 403
    refute chat.assigns[:chat_scope]

    routes =
      Enum.filter(Router.__routes__(), fn route ->
        case Phoenix.Router.route_info(
               Router,
               String.upcase(to_string(route.verb)),
               route.path,
               "localhost"
             ) do
          %{route: path, pipe_through: pipes} when path == route.path ->
            :require_platform_operator in pipes

          _ ->
            false
        end
      end)
      |> Enum.uniq_by(&{&1.verb, &1.path})

    assert length(routes) >= 18

    for route <- routes do
      path = Regex.replace(~r/:[a-zA-Z_]+/, route.path, "probe")
      response = dispatch(req(raw), @endpoint, route.verb, path)

      assert response.status == 403,
             "#{route.verb} #{path} returned #{response.status} instead of 403"
    end
  end

  test "cannot manage the roster, exchange identity or delegate credentials", ctx do
    {raw, token, _} = mint!(ctx)
    target = create_user!()
    {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, target.id, "member", "user")
    base = ctx.base

    requests = [
      {:get, "#{base}/v1/members", %{}},
      {:patch, "#{base}/v1/members/user:#{target.id}", %{"role" => "admin"}},
      {:patch, "#{base}/v1/members/token:#{token.id}", %{"role" => "owner"}},
      {:post, "#{base}/v1/members", %{"email" => "invite@example.test", "role" => "member"}},
      {:get, "#{base}/v1/invitations", %{}},
      {:post, "#{base}/v1/tokens", %{"label" => "delegated"}},
      {:post, "#{base}/v1/tokens/elevated", %{"label" => "elevated"}},
      {:delete, "#{base}/v1/tokens/#{token.id}", %{}},
      {:post, "#{base}/v1/tokens/#{token.id}/rotate", %{}},
      {:post, "/v1/access", %{"workspace" => ctx.ws.slug}},
      {:post, "/v1/access/claim", %{}},
      {:post, "/v1/auth/studio-tokens", %{"workspace" => ctx.ws.slug}},
      {:post, "/v1/auth/login-tickets", %{}},
      {:post, "/v1/auth/cloud-users/deprovision", %{}},
      {:post, "#{base}/v1/preview-tokens", %{}},
      {:post, "/v1/shares/preview-links", %{}}
    ]

    for {method, path, body} <- requests do
      assert %{"error" => %{"code" => "scoped_admin_token_forbidden"}} =
               dispatch(req(raw), @endpoint, method, path, body) |> json_response(403)
    end

    assert TenancyAuth.membership_role(target, ctx.ws.id) == "member"
    assert TenancyAuth.membership_role(token, ctx.ws.id) == "admin"
  end

  # The chat routes of the two tests above, apart: they are mounted only while
  # the studio_chat capability is on.
  # Plugins-off: the studio_chat capability mounts /v1/chat and the chat hosts
  @tag :requires_plugins
  test "no chat route admits the token, nor lets it mint chat tokens or drop a chat host",
       ctx do
    {raw, _token, _} = mint!(ctx)
    assert get(req(raw), "/v1/chat/sessions").status == 403

    requests = [
      {:post, "#{ctx.base}/v1/chat/tokens", %{}},
      {:delete, "/w/#{ctx.ws.slug}/v1/chat-hosts/#{Ecto.UUID.generate()}", %{}}
    ]

    for {method, path, body} <- requests do
      assert %{"error" => %{"code" => "scoped_admin_token_forbidden"}} =
               dispatch(req(raw), @endpoint, method, path, body) |> json_response(403)
    end
  end

  test "cannot dispatch a document action", ctx do
    {raw, _, _} = mint!(ctx)
    path = "#{ctx.base}/v1/data/doc/production/ci_post/ci-1/actions/publish"

    assert %{"error" => %{"code" => "scoped_admin_token_forbidden"}} =
             post(req(raw), path, %{}) |> json_response(403)
  end

  test "cannot read instance request stats", ctx do
    {raw, _, _} = mint!(ctx)

    assert %{"error" => %{"code" => "scoped_admin_token_forbidden"}} =
             get(req(raw), "/v1/instance/request-stats") |> json_response(403)
  end

  test "deleting the owner makes their workspace admin seat unusable", ctx do
    {raw, token, _} = mint!(ctx)
    path = "#{ctx.base}/v1/schemas/production"
    assert get(req(raw), path).status == 200
    assert Auth.token_live?(token)

    Repo.delete!(ctx.user)
    assert %ApiToken{owner_user_id: nil} = Repo.get!(ApiToken, token.id)

    assert Auth.verify_token(raw) == {:error, :unauthorized}
    refute Auth.token_live?(token)
    assert get(req(raw), path).status == 401
  end

  test "revoking a credential takes effect on its next request", ctx do
    {raw, token, _} = mint!(ctx)
    assert post(req(raw), "#{ctx.base}/v1/schemas/production", @schema).status == 201

    actor_raw = Ecto.UUID.generate()

    {:ok, _} =
      Auth.create_token(actor_raw, "revoke actor", "production", ~w(read write admin), ctx.ws.id)

    assert delete(req(actor_raw), "#{ctx.base}/v1/tokens/#{token.id}").status in [200, 204]
    assert post(req(raw), "#{ctx.base}/v1/schemas/production", @schema).status == 401
  end

  test "owner demotion caps all forms of workspace admin and blocks re-promotion", ctx do
    {raw, token, _} = mint!(ctx)
    assert TenancyAuth.workspace_admin_on_seat_route?(token, ctx.ws.id)
    refute TenancyAuth.workspace_admin?(token, ctx.ws.id)
    refute TenancyAuth.workspace_admin?(token.id, ctx.ws.id)
    refute TenancyAuth.workspace_admin?(token.id, ctx.ws.id, :api_token)

    assert {:ok, _} = Members.update_role(ctx.ws.id, user_ref(ctx), "member")
    refute TenancyAuth.workspace_admin_on_seat_route?(token, ctx.ws.id)
    refute TenancyAuth.workspace_admin?(token, ctx.ws.id)
    refute TenancyAuth.workspace_admin?(token.id, ctx.ws.id)
    refute TenancyAuth.workspace_admin?(token.id, ctx.ws.id, :api_token)
    assert post(req(raw), "#{ctx.base}/v1/schemas/production", @schema).status == 403

    assert {:ok, _} = Members.update_role(ctx.ws.id, token_ref(token), "member")

    assert {:error, :role_exceeds_token} =
             Members.update_role(ctx.ws.id, token_ref(token), "admin")

    assert {:error, :role_exceeds_token} =
             Members.update_role(ctx.ws.id, token_ref(token), "owner")
  end

  test "owner removal denies the next scoped admin request", ctx do
    {raw, _, _} = mint!(ctx)
    assert post(req(raw), "#{ctx.base}/v1/schemas/production", @schema).status == 201
    assert {:ok, _} = Members.remove_member(ctx.ws.id, user_ref(ctx))
    assert post(req(raw), "#{ctx.base}/v1/schemas/production", @schema).status == 403
  end

  test "a plain owned token cannot get an admin seat and a global-admin token retains access",
       ctx do
    {:ok, {_raw, member}} =
      Auth.create_personal_access_token("ordinary", ~w(read write),
        role: "admin",
        workspace_id: ctx.ws.id,
        owner_user_id: ctx.user.id
      )

    assert {:error, :role_exceeds_token} =
             Members.update_role(ctx.ws.id, token_ref(member), "admin")

    raw = Ecto.UUID.generate()

    {:ok, global} =
      Auth.create_token(raw, "global", "production", ~w(read write admin), ctx.ws.id,
        owner_user_id: ctx.user.id
      )

    {:ok, preexisting} =
      Auth.create_token(
        Ecto.UUID.generate(),
        "older owned token",
        "production",
        ~w(read write),
        nil,
        owner_user_id: ctx.user.id
      )

    assert {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, preexisting.id, "admin")
    assert TenancyAuth.workspace_admin?(preexisting, ctx.ws.id)

    assert {:ok, _} = Members.update_role(ctx.ws.id, user_ref(ctx), "member")
    refute TenancyAuth.workspace_admin?(preexisting, ctx.ws.id)
    refute TenancyAuth.workspace_admin?(preexisting.id, ctx.ws.id, :api_token)
    assert TenancyAuth.workspace_admin?(global, ctx.ws.id)
    assert TenancyAuth.workspace_admin?(global.id, ctx.ws.id, :api_token)
    assert post(req(raw), "#{ctx.base}/v1/schemas/production", @schema).status == 201
  end

  test "only an eligible owner can grant admin to a marked token, and the seat stops at admin",
       ctx do
    {_, token, _} = mint!(ctx)
    assert {:ok, _} = Members.update_role(ctx.ws.id, token_ref(token), "member")
    assert {:ok, _} = Members.update_role(ctx.ws.id, token_ref(token), "admin")

    assert {:error, :role_exceeds_token} =
             Members.update_role(ctx.ws.id, token_ref(token), "owner")
  end

  test "rotation preserves scope, seat and expiry cap", ctx do
    {_, token, _} = mint!(ctx)

    {:ok, actor} =
      Auth.create_token(
        Ecto.UUID.generate(),
        "rotation actor",
        "production",
        ~w(read write admin),
        ctx.ws.id,
        owner_user_id: ctx.user.id
      )

    assert {:error, {:expiry_exceeds_max, :workspace_admin, 90}} =
             Auth.rotate_token(token.id, actor, expires_in_days: 91)

    assert {:ok, {raw, successor, _}} = Auth.rotate_token(token.id, actor, grace_seconds: 0)
    assert successor.seat_scope == "workspace_admin"
    assert successor.workspace_id == ctx.ws.id
    assert successor.expires_at == token.expires_at
    assert [%Membership{role: "admin"}] = seats(successor)
    assert post(req(raw), "#{ctx.base}/v1/schemas/production", @schema).status == 201
  end

  test "mint requires an admin user session and step-up", ctx do
    {raw, _, _} = mint!(ctx)
    assert mint_request(raw, ctx.mint).status == 401
    assert mint_request(ctx.session, Map.delete(ctx.mint, "current_password")).status == 401

    member = create_user!()
    {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, member.id, "member", "user")
    assert mint_request(session!(member), ctx.mint).status == 403
  end

  test "mint requires a named workspace, name and finite expiry within 90 days", ctx do
    {:ok, session} =
      Accounts.create_user_session_token(ctx.user, mfa_verified: true)

    params = Map.delete(ctx.mint, "current_password")

    for key <- ["workspace", "name", "ttl_seconds"] do
      assert mint_request(session, Map.delete(params, key)).status == 422
    end

    for changes <- [
          %{"name" => "  "},
          %{"ttl_seconds" => 90 * 86_400 + 1},
          %{"no_expiry" => true},
          %{"seat" => "owner"}
        ] do
      assert mint_request(session, Map.merge(params, changes)).status == 422
    end

    expiry = DateTime.utc_now() |> DateTime.add(90, :day) |> DateTime.truncate(:second)

    body =
      ctx.mint |> Map.delete("ttl_seconds") |> Map.put("expires_at", DateTime.to_iso8601(expiry))

    assert mint_request(session, body).status == 201
  end

  defp create_user! do
    email = "ci-#{Ecto.UUID.generate()}@example.test"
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
  defp mint_request(session, params), do: post(req(session), "/v1/auth/tokens", params)

  defp mint!(ctx) do
    %{"token" => raw, "personal_access_token" => pat} =
      mint_request(ctx.session, ctx.mint) |> json_response(201)

    {raw, Repo.get!(ApiToken, pat["id"]), pat}
  end

  defp seats(token),
    do:
      Repo.all(
        from m in Membership,
          where: m.principal_id == ^token.id and m.principal_type == "api_token"
      )

  defp user_ref(ctx), do: %{type: :user, id: ctx.user.id}
  defp token_ref(token), do: %{type: :api_token, id: token.id}
end
