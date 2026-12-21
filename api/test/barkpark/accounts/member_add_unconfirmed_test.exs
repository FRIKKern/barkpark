defmodule Barkpark.Accounts.MemberAddUnconfirmedTest do
  @moduledoc """
  Seating an UNCONFIRMED account with the operator's word: `keep_password`.

  By default `bp workspace member-add` reclaims an unconfirmed account before
  it seats it (owner ruling #7, pinned in
  `BarkparkWeb.MemberAddReclaimByDesignTest`): the password is replaced and
  every session signed out, because nobody proved the address. On a box with
  no mail server the person then has no way back in.

  `keep_password: true` (`bp workspace member-add <email> --keep_password`)
  is the operator vouching for the address instead, the same act as
  `mix barkpark.user.confirm`: the account is confirmed, then seated, and its
  password hash and sessions are kept. Only a platform operator may say it:
  an admin bearer that `RequirePlatformOperator.permits?/1` admits. Anyone
  else gets 403 and nothing changes.

  `async: false`: the operator allowlist is node-global Application env.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccountsFixtures
  import Barkpark.OperatorAllowlistFixtures
  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Auth, Repo}
  alias Barkpark.Accounts.User
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.Members

  @password "correct-horse-battery"

  setup do
    ws = create_workspace!("keep-pw-#{System.unique_integer([:positive])}")
    project = create_project!(ws)

    admin_raw = "keep-pw-admin-#{System.unique_integer([:positive])}"
    {:ok, admin} = Auth.create_token(admin_raw, "operator", "production", ~w(read write admin))
    {:ok, _} = TenancyAuth.create_membership(ws.id, admin.id, "admin", "api_token")

    %{ws: ws, project: project, admin: admin, admin_raw: admin_raw}
  end

  defp email, do: "viewer-#{System.unique_integer([:positive])}@example.com"

  defp hash_of(email), do: Repo.get_by!(User, email: email).hashed_password

  defp member_add(raw, ctx, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
    |> post("/w/#{ctx.ws.slug}/p/#{ctx.project.slug}/v1/members", Jason.encode!(body))
  end

  defp login(email) do
    scoped_conn()
    |> put_req_header("content-type", "application/json")
    |> post("/v1/auth/login", Jason.encode!(%{email: email, password: @password}))
  end

  defp seated?(ws, email) do
    user = Accounts.get_user_by_email(email)
    match?(%{}, TenancyAuth.membership(user.id, ws.id, :user))
  end

  describe "Members.add_user_member/4 with keep_password: true" do
    test "seating an unconfirmed account keeps its password hash", %{ws: ws, admin: admin} do
      email = email()
      user = register_unconfirmed_user(email, @password)
      before = user.hashed_password

      assert {:ok, {:kept_password, row}} =
               Members.add_user_member(ws.id, email, "member",
                 actor: admin,
                 keep_password: true
               )

      assert row.identity == email
      assert hash_of(email) == before
      assert Accounts.get_user_by_email(email).confirmed_at
      assert seated?(ws, email)
    end

    test "without it, the same seat still reclaims (ruling #7 is the default)",
         %{ws: ws, admin: admin} do
      email = email()
      before = register_unconfirmed_user(email, @password).hashed_password

      assert {:ok, {:reclaimed, _row}} =
               Members.add_user_member(ws.id, email, "member", actor: admin)

      refute hash_of(email) == before
    end

    test "a CONFIRMED account is still invited, not seated", %{ws: ws, admin: admin} do
      email = email()
      register_user(email, @password)

      assert {:ok, {:invited, _}} =
               Members.add_user_member(ws.id, email, "member",
                 actor: admin,
                 keep_password: true
               )

      refute seated?(ws, email)
    end
  end

  describe "POST /w/:ws/p/:p/v1/members with keep_password (what bp sends)" do
    test "an operator seats the account; the password and its session keep working", ctx do
      email = email()
      before = register_unconfirmed_user(email, @password).hashed_password
      session = login(email) |> json_response(201) |> Map.fetch!("token")

      body =
        member_add(ctx.admin_raw, ctx, %{email: email, role: "member", keep_password: true})
        |> json_response(201)

      assert body["member"]["identity"] == email
      assert body["password_kept"] == true
      refute Map.has_key?(body, "reclaimed")
      refute Map.has_key?(body, "warnings")

      assert hash_of(email) == before
      assert login(email) |> json_response(201)

      assert scoped_conn()
             |> put_req_header("authorization", "Bearer " <> session)
             |> get("/v1/auth/me")
             |> json_response(200)
    end

    test "armed allowlist: an admin token it does not name gets 403 and nothing changes", ctx do
      {:ok, other} =
        Auth.create_token("keep-pw-listed-#{ctx.ws.slug}", "op", "production", ~w(admin))

      list_operator!(other)

      email = email()
      before = register_unconfirmed_user(email, @password).hashed_password

      resp = member_add(ctx.admin_raw, ctx, %{email: email, keep_password: true})
      assert resp.status == 403
      error = Jason.decode!(resp.resp_body)["error"]
      assert error["code"] == "forbidden"
      assert error["required"] == "platform_operator"

      assert hash_of(email) == before
      refute Accounts.get_user_by_email(email).confirmed_at
      refute seated?(ctx.ws, email)
    end

    test "a workspace admin token without the admin permission gets 403", ctx do
      raw = "keep-pw-ws-admin-#{System.unique_integer([:positive])}"
      {:ok, token} = Auth.create_token(raw, "ws admin", "production", ~w(read write))
      {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, token.id, "admin", "api_token")

      email = email()
      before = register_unconfirmed_user(email, @password).hashed_password

      assert member_add(raw, ctx, %{email: email, keep_password: true}).status == 403
      assert hash_of(email) == before
      refute seated?(ctx.ws, email)
    end
  end
end
