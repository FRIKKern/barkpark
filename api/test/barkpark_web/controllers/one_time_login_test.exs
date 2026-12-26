defmodule BarkparkWeb.OneTimeLoginTest do
  @moduledoc """
  `bp auth login-link <email>` (`POST /v1/auth/login-links`): a platform
  operator mints a one-time sign-in link for an account and hands it over
  in person. It is the way in for a box with no mail server.

  The link is the magic-link login token (`UserEmailToken`, context
  `"login"`), so it is:

    * single-use: a second use gets the same refusal as a link that never
      existed, "This sign-in link is invalid or has expired" (`401
      invalid_token` on the JSON door);
    * expiring (`UserEmailToken.validity_seconds("login")`);
    * bound to one account, and stored only as its SHA-256 hash;
    * never written to the log: the landing route is `log: false`.

  Signing in through it still meets the account's second factor and its
  organization's sign-in policy (`SessionController.complete_sign_in/4`).

  `async: false`: the operator allowlist and the Logger level are global.
  """
  use BarkparkWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Barkpark.AccountsFixtures
  import Barkpark.OperatorAllowlistFixtures

  alias Barkpark.{Auth, Repo}
  alias Barkpark.Accounts.UserEmailToken

  @refusal "This sign-in link is invalid or has expired"

  setup do
    raw = "otl-operator-#{System.unique_integer([:positive])}"
    {:ok, operator} = Auth.create_token(raw, "operator", "production", ~w(read write admin))
    email = "reader-#{System.unique_integer([:positive])}@example.com"
    user = register_user(email)
    %{raw: raw, operator: operator, email: email, user: user}
  end

  defp mint(raw, body) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
    |> post("/v1/auth/login-links", Jason.encode!(body))
  end

  defp mint_token!(ctx) do
    body = mint(ctx.raw, %{email: ctx.email}) |> json_response(201)
    %URI{path: "/auth/magic/" <> token} = URI.parse(body["url"])
    token
  end

  defp magic_json(token) do
    scoped_conn()
    |> put_req_header("content-type", "application/json")
    |> post("/v1/auth/magic-login", Jason.encode!(%{token: token}))
  end

  defp flash_error(conn), do: Phoenix.Flash.get(conn.assigns.flash, :error)

  describe "a minted link" do
    test "signs its account in once; the second use gets the refusal", ctx do
      token = mint_token!(ctx)

      first = post(scoped_conn(), "/auth/magic/#{token}")
      assert redirected_to(first) == "/studio"
      assert is_binary(get_session(first, "user_session"))

      second = post(scoped_conn(), "/auth/magic/#{token}")
      assert redirected_to(second) == "/login/magic"
      assert flash_error(second) =~ @refusal
      refute get_session(second, "user_session")
    end

    test "the refusal does not tell a used link from one that never existed", ctx do
      token = mint_token!(ctx)
      assert magic_json(token) |> json_response(201)

      used = magic_json(token)
      never = magic_json("never-minted-" <> String.duplicate("x", 32))

      assert used.status == 401
      assert used.resp_body == never.resp_body
      assert Jason.decode!(used.resp_body)["error"]["code"] == "invalid_token"

      used_page = post(scoped_conn(), "/auth/magic/#{token}")
      never_page = post(scoped_conn(), "/auth/magic/never-minted")
      assert redirected_to(used_page) == redirected_to(never_page)
      assert flash_error(used_page) == flash_error(never_page)
    end

    test "is bound to its account", ctx do
      register_user("someone-else-#{System.unique_integer([:positive])}@example.com")
      token = mint_token!(ctx)

      assert magic_json(token) |> json_response(201) |> get_in(["user", "email"]) == ctx.email
    end

    test "expires", ctx do
      token = mint_token!(ctx)
      row = Repo.get_by!(UserEmailToken, token_hash: UserEmailToken.hash_token(token))
      past = DateTime.add(DateTime.utc_now(), -1, :second)
      Repo.update!(Ecto.Changeset.change(row, expires_at: past))

      assert magic_json(token).status == 401
    end

    test "is stored only as its hash, and the answer says when it expires", ctx do
      body = mint(ctx.raw, %{email: ctx.email}) |> json_response(201)
      "/auth/magic/" <> token = URI.parse(body["url"]).path

      row = Repo.get_by!(UserEmailToken, user_id: ctx.user.id, context: "login")
      assert row.token_hash == UserEmailToken.hash_token(token)
      refute Enum.any?(Map.values(Map.from_struct(row)), &(&1 == token))

      {:ok, expires_at, 0} = DateTime.from_iso8601(body["expires_at"])
      assert DateTime.compare(expires_at, DateTime.utc_now()) == :gt
      assert body["email"] == ctx.email
    end

    test "never reaches the log, minted or used", ctx do
      previous = Logger.level()
      Logger.configure(level: :info)
      on_exit(fn -> Logger.configure(level: previous) end)

      {token, log} =
        with_log(fn ->
          token = mint_token!(ctx)
          post(scoped_conn(), "/auth/magic/#{token}")
          post(scoped_conn(), "/auth/magic/#{token}")
          token
        end)

      assert log =~ "/v1/auth/login-links"
      refute log =~ token
      refute log =~ UserEmailToken.hash_token(token)
    end
  end

  describe "who may mint" do
    test "a token without the admin permission is refused", ctx do
      raw = "otl-writer-#{System.unique_integer([:positive])}"
      {:ok, _} = Auth.create_token(raw, "writer", "production", ~w(read write))

      assert mint(raw, %{email: ctx.email}).status == 401
      refute Repo.get_by(UserEmailToken, user_id: ctx.user.id, context: "login")
    end

    test "armed allowlist: an admin token it does not name gets 403", ctx do
      {:ok, listed} =
        Auth.create_token(
          "otl-listed-#{System.unique_integer([:positive])}",
          "op",
          "production",
          ~w(admin)
        )

      list_operator!(listed)

      resp = mint(ctx.raw, %{email: ctx.email})
      assert resp.status == 403
      assert Jason.decode!(resp.resp_body)["error"]["required"] == "platform_operator"
      refute Repo.get_by(UserEmailToken, user_id: ctx.user.id, context: "login")
    end

    test "armed allowlist: the listed operator mints", ctx do
      list_operator!(ctx.operator)
      assert mint(ctx.raw, %{email: ctx.email}) |> json_response(201)
    end

    test "an unknown address mints nothing", ctx do
      assert mint(ctx.raw, %{email: "nobody-#{ctx.email}"}).status == 404
    end

    test "an unconfirmed account mints nothing until it is seated or confirmed", ctx do
      email = "unconfirmed-#{ctx.email}"
      user = register_unconfirmed_user(email)

      resp = mint(ctx.raw, %{email: email})
      assert resp.status == 409
      assert Jason.decode!(resp.resp_body)["error"]["code"] == "account_unconfirmed"
      refute Repo.get_by(UserEmailToken, user_id: user.id, context: "login")
    end

    test "a missing address is a 422", ctx do
      assert mint(ctx.raw, %{}).status == 422
    end
  end
end
