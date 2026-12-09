defmodule BarkparkWeb.DeskDefaultLandingTest do
  @moduledoc """
  task-34f60ddf297915bf — with the workspace's `desk_default` setting on, a
  workspace admin lands on the desk (`…/studio/_desk`) from every landing:
  `/`, `/studio`, `/studio/:dataset`, post-login, `/w/:ws`, a grant claim and
  an invitation accept. An editor or viewer with a readable seat lands on Desk. With the
  setting off, every landing is the old Studio root, as before.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccountsFixtures, only: [register_user: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.{Access, Accounts, Repo, Tenancy}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.Invitation

  @password "correct-horse-battery"

  setup do
    prev = Application.get_env(:barkpark, :public_demo_studio)
    Application.put_env(:barkpark, :public_demo_studio, false)
    on_exit(fn -> Application.put_env(:barkpark, :public_demo_studio, prev) end)

    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "dd-#{n}", name: "Desk #{n}"})
    {:ok, project} = Tenancy.create_project(ws, %{slug: "site", name: "Site"})
    {:ok, _} = Tenancy.create_dataset(project, %{slug: "production", name: "production"})

    studio = "/w/#{ws.slug}/p/site/d/production/studio"
    %{ws: ws, project: project, n: n, studio: studio, desk: studio <> "/_desk"}
  end

  defp desk_default!(ws, value) do
    ws
    |> Ecto.Changeset.change(settings: Map.put(ws.settings || %{}, "desk_default", value))
    |> Repo.update!()
  end

  # Confirmed, as a grant claim requires; signs in with @password.
  defp register!(email), do: register_user(email, @password)

  defp signed_in(conn, user) do
    conn = post(conn, "/login/account", %{"email" => user.email, "password" => @password})
    recycle(conn)
  end

  defp seated(ctx, role) do
    user = register!("dd-#{role}-#{ctx.n}@example.com")
    {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, user.id, role, "user")
    {signed_in(ctx.conn, user), user}
  end

  describe "desk_default on" do
    setup ctx, do: %{ws: desk_default!(ctx.ws, true)}

    test "GET /studio: admins and editors land on Desk", ctx do
      {admin, _} = seated(ctx, "admin")
      assert redirected_to(get(admin, "/studio")) == ctx.desk

      {member, _} = seated(ctx, "member")
      assert redirected_to(get(member, "/studio")) == ctx.desk
    end

    test "an owner is an admin too, and GET / lands on the desk", ctx do
      {owner, _} = seated(ctx, "owner")
      assert redirected_to(get(owner, "/")) == ctx.desk
    end

    test "/studio/:dataset lands on the desk; a path under it keeps its target", ctx do
      {admin, _} = seated(ctx, "admin")

      assert redirected_to(get(admin, "/studio/production")) == ctx.desk
      assert redirected_to(get(admin, "/studio/production?lang=nb")) == ctx.desk <> "?lang=nb"

      assert redirected_to(get(admin, "/studio/production/post/p1")) ==
               ctx.studio <> "/post/p1"
    end

    test "/studio/:dataset passes the Classic choice and printable query through the scoped hop",
         ctx do
      {admin, _} = seated(ctx, "admin")
      raw_query = "classic=1&structure=desk&label=chapter/%09notes&keep=a%20b"
      flat = get(admin, "/studio/production?" <> raw_query)
      assert redirected_to(flat) == ctx.studio <> "?" <> raw_query

      scoped = get(recycle(flat), redirected_to(flat))
      assert redirected_to(scoped) == ctx.studio <> "?label=chapter/%09notes&keep=a%20b"
      assert BarkparkWeb.Studio.DeskDefault.classic?(get_session(scoped), ctx.ws)

      classic = get(recycle(scoped), redirected_to(scoped))
      assert html_response(classic, 200) =~ "Try the new desk"
    end

    test "post-login: sign-in returns to /studio, which lands an admin on the desk", ctx do
      user = register!("dd-login-#{ctx.n}@example.com")
      {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, user.id, "admin", "user")

      login = post(ctx.conn, "/login/account", %{"email" => user.email, "password" => @password})
      assert redirected_to(login) == "/studio"
      assert redirected_to(get(recycle(login), "/studio")) == ctx.desk
    end

    test "GET /w/:ws: a readable seat lands on Desk and keeps the query",
         ctx do
      {admin, _} = seated(ctx, "admin")
      assert redirected_to(get(admin, "/w/#{ctx.ws.slug}?lang=nb")) == ctx.desk <> "?lang=nb"

      {member, _} = seated(ctx, "member")
      assert redirected_to(get(member, "/w/#{ctx.ws.slug}")) == ctx.desk
    end

    test "the landing opens: the desk mounts for the admin it sent there", ctx do
      {admin, _} = seated(ctx, "admin")
      target = redirected_to(get(admin, "/studio"))
      assert {:ok, _view, _html} = live(admin, target)
    end

    test "admin, write and read tokens land on Desk", ctx do
      admin = token_conn(ctx, ["read", "write", "admin"], "admin")
      assert redirected_to(get(admin, "/studio")) == ctx.desk

      writer = token_conn(ctx, ["read", "write"], "member")
      assert redirected_to(get(writer, "/studio")) == ctx.desk

      viewer = token_conn(ctx, ["read"], "member")
      assert redirected_to(get(viewer, "/studio")) == ctx.desk
    end

    test "invitation accept: admins and editors land on Desk",
         ctx do
      {admin_conn, admin} = home_signed_in(ctx, "inv-admin")
      inv = Repo.insert!(%Invitation{workspace_id: ctx.ws.id, user_id: admin.id, role: "admin"})
      assert redirected_to(post(admin_conn, "/invitations/#{inv.id}/accept")) == ctx.desk

      {member_conn, member} = home_signed_in(ctx, "inv-member")

      inv =
        Repo.insert!(%Invitation{workspace_id: ctx.ws.id, user_id: member.id, role: "member"})

      assert redirected_to(post(member_conn, "/invitations/#{inv.id}/accept")) == ctx.desk
    end

    test "grant claim: a claimant with an admin seat lands on the desk, a plain grantee does not",
         ctx do
      admin = register!("dd-grant-admin-#{ctx.n}@example.com")
      {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, admin.id, "admin", "user")
      raw = mint_grant(ctx, admin.email)
      assert redirected_to(get(log_in(ctx.conn, admin), "/grant/#{raw}")) == ctx.desk

      grantee = register!("dd-grantee-#{ctx.n}@example.com")
      raw = mint_grant(ctx, grantee.email)
      conn = log_in(ctx.conn, grantee)
      assert redirected_to(get(conn, "/grant/#{raw}")) == ctx.studio
      assert {:error, {:redirect, %{to: "/login" <> _}}} = live(conn, ctx.desk)
    end
  end

  describe "desk_default off: every landing is the old Studio root" do
    test "unset, false, or anything but the JSON true", ctx do
      for value <- [:unset, false, "true", 1] do
        ws = if value == :unset, do: ctx.ws, else: desk_default!(ctx.ws, value)
        refute BarkparkWeb.Studio.DeskDefault.on?(ws)

        {admin, _} = seated(%{ctx | n: "#{ctx.n}-#{inspect(value)}"}, "admin")
        assert redirected_to(get(admin, "/studio")) == ctx.studio
        assert redirected_to(get(admin, "/")) == ctx.studio
        assert redirected_to(get(admin, "/studio/production")) == ctx.studio
        assert redirected_to(get(admin, "/w/#{ctx.ws.slug}")) == ctx.studio
      end
    end

    test "invitation accept and grant claim, as an admin", ctx do
      {admin_conn, admin} = home_signed_in(ctx, "off-inv")
      inv = Repo.insert!(%Invitation{workspace_id: ctx.ws.id, user_id: admin.id, role: "admin"})
      assert redirected_to(post(admin_conn, "/invitations/#{inv.id}/accept")) == ctx.studio

      claimant = register!("dd-off-grant-#{ctx.n}@example.com")
      {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, claimant.id, "admin", "user")
      raw = mint_grant(ctx, claimant.email)
      assert redirected_to(get(log_in(ctx.conn, claimant), "/grant/#{raw}")) == ctx.studio
    end

    test "an admin token in the session", ctx do
      admin = token_conn(ctx, ["read", "write", "admin"], "admin")
      assert redirected_to(get(admin, "/studio")) == ctx.studio
    end
  end

  # A user signed in with a seat in another workspace, so the invited
  # workspace is not theirs yet.
  defp home_signed_in(ctx, tag) do
    {:ok, home} = Tenancy.create_workspace(%{slug: "dd-home-#{tag}-#{ctx.n}", name: "Home"})
    {:ok, _} = Tenancy.create_project(home, %{slug: "default", name: "Default"})
    user = register!("dd-#{tag}-#{ctx.n}@example.com")
    {:ok, _} = TenancyAuth.create_membership(home.id, user.id, "admin", "user")
    {signed_in(ctx.conn, user), user}
  end

  defp token_conn(ctx, permissions, role) do
    raw = "dd-token-#{role}-#{ctx.n}-#{System.unique_integer([:positive])}"

    {:ok, token} =
      %ApiToken{}
      |> ApiToken.changeset(%{
        token_hash: ApiToken.hash_token(raw),
        label: "dd-#{role}",
        dataset: "production",
        permissions: permissions
      })
      |> Repo.insert()

    {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, token.id, role, "api_token")
    Plug.Test.init_test_session(ctx.conn, %{"api_token" => raw})
  end

  defp log_in(conn, user) do
    {:ok, token} =
      Accounts.create_user_session_token(user, ip_address: "127.0.0.1", user_agent: "test")

    init_test_session(conn, %{"user_session" => token})
  end

  defp mint_grant(ctx, grantee_email) do
    raw = "g-" <> Ecto.UUID.generate()

    {:ok, grantor} =
      %ApiToken{}
      |> ApiToken.changeset(%{
        token_hash: ApiToken.hash_token(raw),
        label: "grantor",
        dataset: "test",
        permissions: ["admin"]
      })
      |> Repo.insert()

    {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, grantor.id, "admin", "api_token")

    {:ok, %{token: token}} =
      Access.mint(grantor, %{
        grantee_email: grantee_email,
        workspace_id: ctx.ws.id,
        project_id: ctx.project.id,
        dataset: "production",
        capabilities: ["read"]
      })

    token
  end
end
