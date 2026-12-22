defmodule BarkparkWeb.EmailLinkSignInTest do
  @moduledoc """
  The first sign-in by email link confirms the account and resets what was set
  up before the address was confirmed: the password, other sessions, passkeys,
  linked logins, two-step sign-in and personal API tokens. Content and seats
  stay. The person is told at once, and a confirmed account is not touched.

  Every rule is checked over HTTP at both doors: `POST /v1/auth/magic-login`
  and `POST /auth/magic/:token`, the button on the page the link opens.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccountsFixtures
  import Barkpark.TenancyFixtures
  import Barkpark.TotpTestHelper
  import Ecto.Query

  alias Barkpark.{Accounts, Auth, Repo, Tenancy}
  alias Barkpark.Accounts.{User, UserEmailToken, UserSession, WebauthnCredential}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content.Document
  alias Barkpark.Sso.SocialIdentity
  alias Barkpark.Tenancy.Membership
  alias BarkparkWeb.UserSocket

  @password "correct-horse-battery"
  @new_password "another-horse-battery-1"
  @doors [:api, :browser]

  # ── fixtures ───────────────────────────────────────────────────────────────

  defp uniq(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  defp post_json(conn, path, body),
    do:
      conn
      |> put_req_header("content-type", "application/json")
      |> post(path, Jason.encode!(body))

  defp bearer(raw), do: put_req_header(scoped_conn(), "authorization", "Bearer " <> raw)
  defp status(raw, path), do: get(bearer(raw), path).status

  defp password_login(email, password),
    do: post_json(scoped_conn(), "/v1/auth/login", %{email: email, password: password})

  # An account with a session, a personal API token, a passkey and a linked
  # login.
  defp account!(confirmed?) do
    email = uniq("link") <> "@example.com"
    user = if confirmed?, do: register_user(email), else: register_unconfirmed_user(email)
    session = password_login(email, @password) |> json_response(201) |> Map.fetch!("token")

    {:ok, {api_token, _row}} =
      Auth.create_personal_access_token("laptop", ["read"],
        owner_user_id: user.id,
        workspace_id: create_workspace!().id
      )

    Repo.insert!(%WebauthnCredential{
      user_id: user.id,
      credential_id: :crypto.strong_rand_bytes(16),
      cose_key: :erlang.term_to_binary(%{}),
      nickname: "key"
    })

    Repo.insert!(%SocialIdentity{user_id: user.id, provider: "github", external_id: uniq("gh")})
    %{user: user, email: email, session: session, api_token: api_token}
  end

  defp with_totp!(%{user: user} = account) do
    secret = Accounts.totp_secret()
    {:ok, user, _codes} = Accounts.enable_totp(user, secret, totp_code_stable!(secret))
    %{account | user: user}
  end

  defp seat!(user, workspace \\ create_workspace!()) do
    {:ok, _} = Tenancy.Auth.create_membership(workspace.id, user.id, "member", "user")
    workspace
  end

  defp organization!(user) do
    slug = uniq("org")
    {:ok, org} = Tenancy.create_organization(%{slug: slug, name: slug})
    {:ok, _} = Tenancy.assign_workspace_to_organization(seat!(user), org.id)
    org
  end

  defp link!(email) do
    {:ok, token, _user} = Accounts.build_login_token(email)
    token
  end

  defp open(:api, token), do: post_json(scoped_conn(), "/v1/auth/magic-login", %{token: token})
  defp open(:browser, token), do: post(scoped_conn(), "/auth/magic/" <> token)

  # The page the browser goes on to.
  defp follow(conn), do: conn |> recycle_scoped() |> get(redirected_to(conn))

  defp session(:api, conn), do: json_response(conn, 201)["token"]
  defp session(:browser, conn), do: get_session(conn, "user_session")

  # What the account can sign in with.
  defp setup_of(user) do
    owned = fn schema, field ->
      Repo.all(from r in schema, where: field(r, ^field) == ^user.id)
    end

    %{
      user:
        User
        |> Repo.get!(user.id)
        |> Map.take(~w(hashed_password confirmed_at totp_secret totp_enabled
           recovery_codes_hashed)a),
      sessions: for(s <- owned.(UserSession, :user_id), do: {s.id, s.revoked_at}) |> Enum.sort(),
      passkeys: for(c <- owned.(WebauthnCredential, :user_id), do: c.id) |> Enum.sort(),
      linked: for(i <- owned.(SocialIdentity, :user_id), do: i.id) |> Enum.sort(),
      api_tokens:
        for(t <- owned.(ApiToken, :owner_user_id), do: {t.id, t.revoked_at}) |> Enum.sort()
    }
  end

  for door <- @doors do
    @door door

    describe "the first sign-in by email link (#{door})" do
      test "confirms the account and replaces the earlier password, sessions and API tokens" do
        account = account!(false)
        assert status(account.session, "/v1/auth/me") == 200
        assert status(account.api_token, "/v1/auth/token") == 200

        session = session(@door, open(@door, link!(account.email)))

        assert Accounts.get_user(account.user.id).confirmed_at,
               "signing in by email link left the account unconfirmed"

        assert status(account.session, "/v1/auth/me") == 401
        assert status(account.api_token, "/v1/auth/token") == 401
        assert password_login(account.email, @password).status == 401

        me = bearer(session) |> get("/v1/auth/me") |> json_response(200)
        assert me["user"]["email"] == account.email
        assert me["user"]["confirmed"] == true
      end

      test "clears passkeys, linked logins and two-step sign-in" do
        account = with_totp!(account!(false))

        assert is_binary(session(@door, open(@door, link!(account.email))))

        now = setup_of(account.user)
        assert now.passkeys == []
        assert now.linked == []
        assert now.user.totp_enabled == false
        assert now.user.totp_secret == nil
        assert now.user.recovery_codes_hashed == []
      end

      test "closes what the earlier sessions and API tokens had open" do
        account = account!(false)
        [old] = Repo.all(from s in UserSession, where: s.user_id == ^account.user.id)
        [api] = Repo.all(from t in ApiToken, where: t.owner_user_id == ^account.user.id)

        topics = [
          UserSocket.session_disconnect_topic(old.id),
          UserSocket.disconnect_topic(api.id)
        ]

        Enum.each(topics, &Phoenix.PubSub.subscribe(Barkpark.PubSub, &1))

        assert is_binary(session(@door, open(@door, link!(account.email))))

        for topic <- topics do
          assert_receive %Phoenix.Socket.Broadcast{topic: ^topic, event: "disconnect"}, 1_000
        end
      end

      test "keeps content and workspace seats" do
        account = account!(false)
        workspace = seat!(account.user)
        {:ok, _} = create_document_in!(workspace, create_project!(workspace))

        rows = fn ->
          {Repo.all(from d in Document, where: d.workspace_id == ^workspace.id, order_by: d.id),
           Repo.all(from m in Membership, where: m.workspace_id == ^workspace.id, order_by: m.id)}
        end

        {[_ | _], [_ | _]} = before = rows.()
        assert is_binary(session(@door, open(@door, link!(account.email))))
        assert Accounts.get_user(account.user.id).confirmed_at
        assert rows.() == before
      end

      test "a new password can be set afterwards, and a later seat keeps it" do
        account = account!(false)
        assert is_binary(session(@door, open(@door, link!(account.email))))
        assert Accounts.get_user(account.user.id).confirmed_at

        post(scoped_conn(), "/login/reset", %{"email" => account.email})
        assert_receive {:email, %{text_body: body}}, 1_000
        [_, reset] = Regex.run(~r{/auth/reset/(\S+)}, body)

        saved = post(scoped_conn(), "/auth/reset/" <> reset, %{"password" => @new_password})
        assert redirected_to(saved) == "/login"
        session = password_login(account.email, @new_password) |> json_response(201)

        workspace = create_workspace!()
        assert {:ok, _} = Tenancy.Members.add_user_member(workspace.id, account.email, "member")

        assert status(session["token"], "/v1/auth/me") == 200
        assert password_login(account.email, @new_password).status == 201
      end

      test "a used link is refused like one that never existed" do
        account = account!(false)
        link = link!(account.email)
        assert is_binary(session(@door, open(@door, link)))

        [used, unknown] = for token <- [link, "never-issued"], do: open(@door, token)
        assert used.status == unknown.status

        case @door do
          :api -> assert json_response(used, 401)["error"]["code"] == "invalid_token"
          :browser -> assert redirected_to(used) == "/login/magic"
        end
      end

      test "an organization that does not allow email links refuses it and nothing changes" do
        account = account!(false)
        org = organization!(account.user)
        link = link!(account.email)
        {:ok, _} = Tenancy.set_organization_allowed_auth_methods(org.id, ["sso"])
        before = setup_of(account.user)

        refused = open(@door, link)

        case @door do
          :api -> assert json_response(refused, 403)["error"]["code"] == "auth_method_not_allowed"
          :browser -> assert html_response(refused, 200) =~ "Magic-link sign-in is disabled"
        end

        refute get_session(refused, "user_session")
        assert setup_of(account.user) == before
      end
    end

    describe "a confirmed account (#{door})" do
      test "signs in by email link and keeps its setup" do
        account = account!(true)
        before = setup_of(account.user)

        conn = open(@door, link!(account.email))
        assert is_binary(session(@door, conn))

        now = setup_of(account.user)
        assert Map.delete(now, :sessions) == Map.delete(before, :sessions)
        assert before.sessions -- now.sessions == []
        assert length(now.sessions) == length(before.sessions) + 1
        assert status(account.session, "/v1/auth/me") == 200
        assert status(account.api_token, "/v1/auth/token") == 200
        assert password_login(account.email, @password).status == 201

        case @door do
          :api -> refute Map.has_key?(json_response(conn, 201), "account_reset")
          :browser -> assert redirected_to(conn) == "/studio"
        end
      end

      test "is still asked for its two-step code" do
        account = with_totp!(account!(true))
        before = setup_of(account.user)

        conn = open(@door, link!(account.email))

        case @door do
          :api -> assert json_response(conn, 401)["error"]["code"] == "mfa_required"
          :browser -> assert conn |> follow() |> html_response(200) =~ "Two-step verification"
        end

        refute get_session(conn, "user_session")
        assert setup_of(account.user) == before
      end
    end
  end

  describe "what the person is told" do
    test "the page says why, links to a new password and names the API tokens (English)" do
      html = open(:browser, link!(account!(false).email)) |> follow() |> html_response(200)

      assert html =~ "Your email is confirmed"
      assert html =~ "first time this address was confirmed"
      assert html =~ "Your old password no longer works"
      assert html =~ "API tokens have stopped working"
      assert html =~ ~s(href="/login/reset")
      assert html =~ ~s(href="/studio")
    end

    test "the page is in Norwegian for a Norwegian browser" do
      html =
        scoped_conn()
        |> put_req_header("accept-language", "nb-NO,nb;q=0.9")
        |> post("/auth/magic/" <> link!(account!(false).email))
        |> follow()
        |> html_response(200)

      assert html =~ "E-postadressen din er bekreftet"
      assert html =~ "Det gamle passordet virker ikke lenger"
      assert html =~ "API-tokenene dine har sluttet å virke"
      assert html =~ ~s(href="/login/reset")
    end

    test "the page continues to where the person was going" do
      path = "/w/default/p/default/studio/ecosystem-panel"
      login = get(scoped_conn(), "/login?" <> URI.encode_query(%{"return_to" => path}))

      html =
        login
        |> recycle_scoped()
        |> post("/auth/magic/" <> link!(account!(false).email))
        |> follow()
        |> html_response(200)

      assert html =~ ~s(href="#{path}")
    end

    test "the API answer says the same" do
      body = open(:api, link!(account!(false).email)) |> json_response(201)

      assert %{"message" => message, "set_password_url" => url} = body["account_reset"]
      assert message =~ "first time this address was confirmed"
      assert message =~ "password"
      assert message =~ "API tokens"
      assert url == BarkparkWeb.Endpoint.url() <> "/login/reset"
    end
  end

  test "an organization that requires two-step sign-in: the API session is marked for enrolment" do
    account = account!(false)
    {:ok, _} = Tenancy.set_organization_require_mfa(organization!(account.user).id, true)

    # The earlier passkey is gone; this session is how the person adds a factor.
    body = open(:api, link!(account.email)) |> json_response(201)

    assert body["mfa_enrolment_required"] == true
    assert is_map(body["account_reset"])
    assert Accounts.get_user(account.user.id).confirmed_at
    assert status(body["token"], "/v1/auth/me") == 200
    assert status(body["token"], "/v1/auth/sessions") == 403
  end

  describe "operator links" do
    setup do
      raw = uniq("operator")
      {:ok, _} = Auth.create_token(raw, "operator", "production", ~w(read write admin))
      %{mint: &post_json(bearer(raw), "/v1/auth/login-links", %{email: &1})}
    end

    test "are not given out for an unconfirmed account, which stays as it is", %{mint: mint} do
      account = account!(false)
      before = setup_of(account.user)

      body = mint.(account.email) |> json_response(409)

      assert body["error"]["code"] == "account_unconfirmed"
      refute Repo.get_by(UserEmailToken, user_id: account.user.id, context: "login")
      assert setup_of(account.user) == before
    end

    test "sign a confirmed account in without a reset", %{mint: mint} do
      account = account!(true)
      before = setup_of(account.user)

      %{"url" => url} = mint.(account.email) |> json_response(201)
      conn = post(scoped_conn(), URI.parse(url).path)

      assert redirected_to(conn) == "/studio"
      assert setup_of(account.user).user == before.user
    end
  end

  test "an installation without mail keeps password sign-in for unconfirmed accounts" do
    mailer = Application.get_env(:barkpark, Barkpark.Mailer)
    Application.put_env(:barkpark, Barkpark.Mailer, [])
    on_exit(fn -> Application.put_env(:barkpark, Barkpark.Mailer, mailer) end)

    account = account!(false)
    before = setup_of(account.user)

    assert post_json(scoped_conn(), "/v1/auth/request-magic-link", %{email: account.email})
           |> json_response(200)

    assert setup_of(account.user) == before
    assert status(account.session, "/v1/auth/me") == 200
    assert status(account.api_token, "/v1/auth/token") == 200
    assert password_login(account.email, @password).status == 201
  end
end
