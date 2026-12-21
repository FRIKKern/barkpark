defmodule BarkparkWeb.SocialControllerTest do
  @moduledoc "Social login HTTP surface — start redirect + callback session mint."
  use BarkparkWeb.ConnCase, async: false

  import BarkparkWeb.BrowserTokenSessionFixtures
  import Ecto.Query

  alias Barkpark.{Accounts, Repo, Tenancy, Sso.Social}

  defmodule MockHTTP do
    @behaviour Barkpark.Sso.Social.HTTP
    @impl true
    def post_form(_url, _params), do: {:ok, %{"access_token" => "at"}}
    @impl true
    def get_bearer(_url, _token), do: {:ok, Application.get_env(:barkpark, :social_test)}
  end

  setup do
    prev = Application.get_env(:barkpark, :social_http)
    Application.put_env(:barkpark, :social_http, MockHTTP)
    {:ok, _} = Social.enable_provider("google", "cid", "secret")

    on_exit(fn ->
      if prev,
        do: Application.put_env(:barkpark, :social_http, prev),
        else: Application.delete_env(:barkpark, :social_http)

      Application.delete_env(:barkpark, :social_test)
    end)

    :ok
  end

  test "GET start redirects to the provider authorize endpoint", %{conn: conn} do
    conn = get(conn, "/v1/auth/social/google/start")
    loc = redirected_to(conn, 302)
    assert loc =~ "https://accounts.google.com/o/oauth2/v2/auth?"
    assert loc =~ "client_id=cid"
    assert [_state] = get_session(conn, :sso_states)
  end

  test "GET callback with matching state mints a session", %{conn: conn} do
    Application.put_env(:barkpark, :social_test, %{
      "email" => "dave@example.com",
      "sub" => "g-1",
      "id" => "g-1"
    })

    conn =
      conn
      |> init_test_session(%{social_state: "s1"})
      |> get("/v1/auth/social/google/callback?code=abc&state=s1")

    body = json_response(conn, 201)
    assert body["user"]["email"] == "dave@example.com"
    assert body["token"]
    assert Accounts.verify_user_session_token(body["token"])
  end

  test "GET callback whose email the account rules refuse is a 4xx, not a crash", %{conn: conn} do
    email = "new user@example.com"
    Application.put_env(:barkpark, :social_test, %{"email" => email, "sub" => "g-refused"})

    resp =
      conn
      |> init_test_session(%{social_state: "s-refused"})
      |> get("/v1/auth/social/google/callback?code=abc&state=s-refused")

    body = json_response(resp, 422)
    assert body["error"]["code"] == "validation_failed"
    refute body["token"]
    refute Accounts.get_user_by_email(email)

    refute Repo.exists?(
             from(i in Barkpark.Sso.SocialIdentity, where: i.external_id == "g-refused")
           )
  end

  test "a browser whose provider email is refused gets the sign-in page, 4xx", %{conn: conn} do
    Application.put_env(:barkpark, :social_test, %{"email" => "a b@example.com", "sub" => "g-r2"})

    resp =
      conn
      |> put_req_header("accept", "text/html")
      |> init_test_session(%{social_state: "s-r2"})
      |> get("/v1/auth/social/google/callback?code=abc&state=s-r2")

    assert resp.status == 422
    assert resp.resp_body =~ "Sign-in failed"
  end

  test "social sign-in revokes the browser's API token session", %{conn: conn} do
    {conn, token_session} = sign_in_with_browser_token(conn)
    email = "switch@example.com"
    Application.put_env(:barkpark, :social_test, %{"email" => email, "sub" => "g-switch"})

    started = get(conn, "/v1/auth/social/google/start")
    location = URI.parse(redirected_to(started, 302))
    %{"state" => state} = URI.decode_query(location.query)

    signed_in =
      started
      |> recycle_scoped()
      |> get("/v1/auth/social/google/callback?code=abc&state=#{state}")

    assert json_response(signed_in, 201)
    assert_browser_signed_in_as_user(signed_in, token_session, email)
  end

  test "GET callback with a mismatched state is rejected and audited", %{conn: conn} do
    conn =
      conn
      |> init_test_session(%{social_state: "real"})
      |> get("/v1/auth/social/google/callback?code=abc&state=forged")

    assert json_response(conn, 400)

    # era-w8: the failed callback is on the audit trail.
    assert Repo.exists?(
             from e in Barkpark.Audit.Event,
               where: e.action == "sso_login_failed"
           )
  end

  # acpc-w1-sso-list-param-guard. NOT a vacuous green: the shared `setup`
  # enables a real "google" provider row and the session state below MATCHES,
  # so this request clears both cond arms and would reach
  # Social.handle_callback/3 — whose own `when is_binary(code)` guard would
  # raise BELOW the action frame (500). The action-head guard turns it into the
  # same 400 the missing-param fallback clause already returned.
  test "GET callback with a LIST-valued code is 400, not a 500", %{conn: conn} do
    Application.put_env(:barkpark, :social_test, %{
      "email" => "listy@example.com",
      "sub" => "g-9",
      "id" => "g-9"
    })

    conn =
      conn
      |> init_test_session(%{social_state: "s1"})
      |> get("/v1/auth/social/google/callback?code[]=abc&state=s1")

    assert json_response(conn, 400)
    # Fail closed: no user was created and no session minted off the bad request.
    refute Accounts.get_user_by_email("listy@example.com")
  end

  # The missing-param fallback clause (social_controller.ex callback/2 second
  # head) is what the guarded head falls through to — pin it.
  test "GET callback with no code at all is still 400", %{conn: conn} do
    body =
      conn
      |> init_test_session(%{social_state: "s1"})
      |> get("/v1/auth/social/google/callback?state=s1")
      |> json_response(400)

    # §9 envelope, not the bare string this used to answer.
    assert body["error"]["code"] == "malformed"
    assert body["error"]["message"] == "code and state are required"
    assert is_binary(body["error"]["request_id"])
  end

  test "start for an unconfigured provider is 404", %{conn: conn} do
    assert conn |> get("/v1/auth/social/github/start") |> json_response(404)
  end

  # The HTTP half of the account-takeover fix: an anonymous caller who reaches
  # the callback with an UNVERIFIED provider email that matches an existing
  # Barkpark user gets a 401, not that user's session token.
  test "callback REFUSES to mint a session for an existing user on an UNVERIFIED email",
       %{conn: conn} do
    {:ok, victim} =
      Accounts.register_user(%{email: "victim@example.com", password: "correct-horse-battery"})

    Application.put_env(:barkpark, :social_test, %{
      "email" => "victim@example.com",
      "sub" => "not-the-victim",
      "id" => "not-the-victim",
      "email_verified" => false
    })

    conn =
      conn
      |> init_test_session(%{social_state: "s1"})
      |> get("/v1/auth/social/google/callback?code=abc&state=s1")

    body = json_response(conn, 401)
    refute body["token"]
    assert body["error"]["details"]["reason"] == "email_unverified"

    # Fail closed: no session for the victim, and no lingering identity link.
    refute Repo.exists?(from s in Barkpark.Accounts.UserSession, where: s.user_id == ^victim.id)

    refute Repo.exists?(from si in Barkpark.Sso.SocialIdentity, where: si.user_id == ^victim.id)
  end

  test "org-require-MFA: a governed factor-less user is refused a session at the callback (era-w8)",
       %{conn: conn} do
    # A user already governed via workspace membership in a require_mfa org —
    # social login is app-level (no org of its own), so governance comes from
    # the user's existing memberships.
    {:ok, user} =
      Accounts.register_user(%{email: "governed@example.com", password: "correct-horse-battery"})

    {:ok, org} = Tenancy.create_organization(%{slug: "social-strict", name: "social-strict"})
    {:ok, _} = Tenancy.set_organization_require_mfa(org.id, true)
    {:ok, ws} = Tenancy.create_workspace(%{slug: "social-strict-ws", name: "social-strict-ws"})
    {:ok, ws} = Tenancy.assign_workspace_to_organization(ws, org.id)
    {:ok, _} = Tenancy.Auth.create_membership(ws.id, user.id, "member", "user")

    # Google ASSERTS the address is verified, so adoption of the existing
    # account is legitimate — the refusal under test here is the MFA one.
    Application.put_env(:barkpark, :social_test, %{
      "email" => "governed@example.com",
      "sub" => "g-7",
      "id" => "g-7",
      "email_verified" => true
    })

    conn =
      conn
      |> init_test_session(%{social_state: "s1"})
      |> get("/v1/auth/social/google/callback?code=abc&state=s1")

    body = json_response(conn, 403)
    assert body["error"]["code"] == "mfa_enrolment_required"
    refute body["token"]

    # Fail closed: NO session was minted.
    refute Repo.exists?(from s in Barkpark.Accounts.UserSession, where: s.user_id == ^user.id)
  end

  test "a callback without the session cookie shows a browser a page to start again" do
    conn =
      build_conn()
      |> put_req_header("accept", "text/html")
      |> init_test_session(%{})
      |> get("/v1/auth/social/google/callback?code=abc&state=s1")

    body = html_response(conn, 400)
    assert body =~ "started in another browser or tab"
    assert body =~ ~s(href="/v1/auth/social/google/start")
  end

  test "a provider error in a list-valued param is a 401, not a 500" do
    conn =
      build_conn()
      |> init_test_session(%{social_state: "s1"})
      |> get("/v1/auth/social/google/callback?error[]=x&state=s1")

    assert json_response(conn, 401)
  end

  test "after two starts, the callback for the first one signs in; its state works once" do
    Application.put_env(:barkpark, :social_test, %{
      "email" => "two@example.com",
      "sub" => "g-two",
      "id" => "g-two"
    })

    first = get(build_conn(), "/v1/auth/social/google/start")
    %{"state" => state} = URI.decode_query(URI.parse(redirected_to(first, 302)).query)
    second = get(recycle(first), "/v1/auth/social/google/start")

    assert second
           |> recycle()
           |> get("/v1/auth/social/google/callback?code=abc&state=#{state}")
           |> json_response(201)

    assert second
           |> recycle()
           |> get("/v1/auth/social/google/callback?code=abc&state=#{state}")
           |> json_response(400)
  end
end
