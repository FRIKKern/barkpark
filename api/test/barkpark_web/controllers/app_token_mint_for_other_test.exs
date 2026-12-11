defmodule BarkparkWeb.AppTokenMintForOtherTest do
  @moduledoc """
  `POST /v1/auth/app-tokens` minting for ANOTHER user.

  The rule: a bearer may mint an app token for someone other than its own
  owner user only into a workspace it administers by its own seat, or when the
  platform operator allowlist names it (`RequirePlatformOperator.listed?/1`).
  An unset allowlist names nobody, so then only the own-seat arm is left.
  Anything else answers like an unresolvable workspace (422) and writes
  nothing. Minting for yourself is unchanged.

  Every mint also records whether its owner user minted it
  (`api_tokens.self_minted`): only a mint for the bearer's own owner user, by
  a bearer that is itself self-minted, comes out true.

  `async: false`: the allowlist is node-global Application env.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccountsFixtures, only: [register_user: 1]
  import Barkpark.RateLimiterSandbox
  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Auth, Repo}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"
  @perms ["read", "write", "admin"]

  setup :reset_rate_limiter!

  setup do
    ensure_default_scope!()
    default = Barkpark.Tenancy.get_default_workspace()
    prev_e = Application.get_env(:barkpark, :operator_emails, [])
    prev_i = Application.get_env(:barkpark, :operator_token_ids, [])
    Application.put_env(:barkpark, :operator_emails, [])
    Application.put_env(:barkpark, :operator_token_ids, [])

    on_exit(fn ->
      Application.put_env(:barkpark, :operator_emails, prev_e)
      Application.put_env(:barkpark, :operator_token_ids, prev_i)
    end)

    ws = create_workspace!()
    owner = register_user("ws-owner-#{System.unique_integer([:positive])}@example.test")
    {:ok, _} = TenancyAuth.create_membership(ws.id, owner.id, "owner", "user")

    {default_raw, default_admin} = admin!(default.id)
    {unbound_raw, unbound_admin} = admin!(nil)

    %{
      default: default,
      ws: ws,
      owner: owner,
      default_raw: default_raw,
      default_admin: default_admin,
      unbound_raw: unbound_raw,
      unbound_admin: unbound_admin
    }
  end

  defp admin!(ws_id, opts \\ []) do
    raw = "mint-other-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "admin", @dataset, @perms, ws_id, opts)
    {raw, token}
  end

  defp arm!(token_ids, emails \\ []) do
    Application.put_env(:barkpark, :operator_token_ids, token_ids)
    Application.put_env(:barkpark, :operator_emails, emails)
  end

  defp mint(raw, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("content-type", "application/json")
    |> post("/v1/auth/app-tokens", Jason.encode!(body))
  end

  defp app_tokens_for(user_id),
    do: Repo.all(from(t in ApiToken, where: t.owner_user_id == ^user_id))

  defp row!(raw), do: Repo.get_by!(ApiToken, token_hash: ApiToken.hash_token(raw))

  defp refused!(conn) do
    assert conn.status == 422, conn.resp_body
    assert Jason.decode!(conn.resp_body)["error"]["message"] == "workspace could not be resolved"
  end

  describe "another user, a workspace the caller has no seat in" do
    test "a Default admin token off the allowlist is refused and mints nothing", ctx do
      refused!(mint(ctx.default_raw, %{email: ctx.owner.email, workspace: ctx.ws.slug}))
      assert app_tokens_for(ctx.owner.id) == []
    end

    test "an unbound admin token off the allowlist is refused and mints nothing", ctx do
      refused!(mint(ctx.unbound_raw, %{email: ctx.owner.email, workspace: ctx.ws.id}))
      assert app_tokens_for(ctx.owner.id) == []
    end

    test "the member-only route refuses it the same way", ctx do
      conn =
        scoped_conn()
        |> put_req_header("authorization", "Bearer #{ctx.default_raw}")
        |> put_req_header("content-type", "application/json")
        |> post(
          "/v1/auth/app-tokens/member",
          Jason.encode!(%{email: ctx.owner.email, workspace: ctx.ws.slug})
        )

      refused!(conn)
      assert app_tokens_for(ctx.owner.id) == []
    end

    test "declaring a provisioning seat changes nothing", ctx do
      email = "fresh-#{System.unique_integer([:positive])}@example.test"

      refused!(
        mint(ctx.default_raw, %{email: email, workspace: ctx.ws.slug, provision_seat: true})
      )

      assert Barkpark.Accounts.get_user_by_email(email) == nil
    end

    test "an armed allowlist that does not name the caller still refuses", ctx do
      {_listed_raw, listed} = admin!(ctx.default.id)
      arm!([listed.id])

      refused!(mint(ctx.default_raw, %{email: ctx.owner.email, workspace: ctx.ws.slug}))
      assert app_tokens_for(ctx.owner.id) == []
    end

    test "the operator allowlist's fail-closed switch alone admits nobody", ctx do
      prev = Application.get_env(:barkpark, :operator_fail_closed)
      Application.put_env(:barkpark, :operator_fail_closed, true)

      on_exit(fn ->
        if is_nil(prev),
          do: Application.delete_env(:barkpark, :operator_fail_closed),
          else: Application.put_env(:barkpark, :operator_fail_closed, prev)
      end)

      refused!(mint(ctx.default_raw, %{email: ctx.owner.email, workspace: ctx.ws.slug}))
    end

    test "a listed operator token mints, and the token is not self-minted", ctx do
      arm!([ctx.default_admin.id])

      body =
        mint(ctx.default_raw, %{email: ctx.owner.email, workspace: ctx.ws.slug})
        |> json_response(201)

      assert body["seat"] == "existing"
      row = row!(body["token"])
      assert row.owner_user_id == ctx.owner.id
      refute row.self_minted
    end
  end

  describe "the flows that keep working" do
    test "an admin seat in the workspace still mints there for another user", ctx do
      {raw, _} = admin!(ctx.ws.id)

      body =
        mint(raw, %{email: ctx.owner.email, workspace: ctx.ws.slug}) |> json_response(201)

      refute row!(body["token"]).self_minted
    end

    test "the Default admin token still JIT-seats a new user in the Default workspace", ctx do
      email = "jit-#{System.unique_integer([:positive])}@example.test"
      body = mint(ctx.default_raw, %{email: email}) |> json_response(201)

      assert body["seat"] == "provisioned"
      assert body["workspace_id"] == ctx.default.id
      refute row!(body["token"]).self_minted
    end

    test "a user's own admin token mints for that user's own email anywhere it is seated",
         ctx do
      {raw, bearer} = admin!(ctx.default.id, owner_user_id: ctx.owner.id)
      refute bearer.self_minted

      body =
        mint(raw, %{email: String.upcase(ctx.owner.email), workspace: ctx.ws.slug})
        |> json_response(201)

      row = row!(body["token"])
      assert row.owner_user_id == ctx.owner.id
      # The bearer was minted for the owner by someone else, so its mint is not
      # self-minted either.
      refute row.self_minted
    end

    test "a mint for the bearer's own user is self-minted only when the bearer is", ctx do
      for minted_by <- [ctx.owner.id, nil] do
        {raw, bearer} =
          admin!(ctx.default.id, owner_user_id: ctx.owner.id, minted_by_user_id: minted_by)

        assert bearer.self_minted == (minted_by == ctx.owner.id)

        body =
          mint(raw, %{email: ctx.owner.email, workspace: ctx.ws.slug}) |> json_response(201)

        row = row!(body["token"])
        assert row.owner_user_id == ctx.owner.id
        assert row.self_minted == bearer.self_minted
      end
    end

    test "a user's own admin token is still refused for someone else's email", ctx do
      other = register_user("other-#{System.unique_integer([:positive])}@example.test")
      {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, other.id, "member", "user")
      {raw, _} = admin!(ctx.default.id, owner_user_id: ctx.owner.id)

      refused!(mint(raw, %{email: other.email, workspace: ctx.ws.slug}))
      assert app_tokens_for(other.id) == []
    end
  end

  describe "self_minted on rotation" do
    test "a token that rotates itself passes its value on", ctx do
      for minted_by <- [ctx.owner.id, nil] do
        {_raw, old} = admin!(ctx.ws.id, owner_user_id: ctx.owner.id, minted_by_user_id: minted_by)
        assert old.self_minted == (minted_by == ctx.owner.id)

        # The token rotates itself: the same owner, so `owner_may_rotate/2` admits it.
        {:ok, {_new_raw, successor, _old}} = Auth.rotate_token(old.id, old, grace_seconds: 0)
        assert successor.owner_user_id == ctx.owner.id
        assert successor.self_minted == old.self_minted
      end
    end

    test "a successor is self-minted only when the rotating token is too", ctx do
      for minted_by <- [nil, ctx.owner.id] do
        {_raw, actor} =
          admin!(ctx.ws.id, owner_user_id: ctx.owner.id, minted_by_user_id: minted_by)

        {_raw, old} =
          admin!(ctx.ws.id, owner_user_id: ctx.owner.id, minted_by_user_id: ctx.owner.id)

        assert old.self_minted

        {:ok, {_new_raw, successor, _old}} = Auth.rotate_token(old.id, actor, grace_seconds: 0)
        assert successor.owner_user_id == ctx.owner.id
        assert successor.self_minted == actor.self_minted
      end
    end
  end
end
