defmodule BarkparkWeb.StudioCookieScopeTest do
  @moduledoc """
  Studio cookies are host-only `__Host-`, `Secure`, `Path=/` and
  `SameSite=Strict` (Barkifact decision,
  `docs/decisions/0012-barkifact-cookie-scope.md`). The SAML finish binding is
  the named exception with `SameSite=Lax`.

  Barkifact pages run on `<page>.media.<host>`, the same SITE as Studio. A
  cookie set wider than this (a `Domain=`, `SameSite=Lax` or `None`, a cookie
  without the `__Host-` prefix) would ride requests those pages can start, or
  could be shadowed by a cookie a page tosses onto the parent domain. This test
  drives the routes that write the session, over HTTPS settings, and reads
  every `Set-Cookie` header the server actually sent. Its static twin is
  `scripts/cookie-scope-check.sh`.
  """
  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.Auth
  alias BarkparkWeb.{Endpoint, SamlFixtures}

  @token "test-cookie-scope-token-0123456789abcdef"

  setup do
    prior = Application.get_env(:barkpark, :session_secure)
    Application.put_env(:barkpark, :session_secure, true)
    on_exit(fn -> Application.put_env(:barkpark, :session_secure, prior) end)
    {:ok, _} = Auth.create_token(@token, "cookie-scope", "test", ["read", "admin"])
    :ok
  end

  # Every raw Set-Cookie header on a sent response.
  defp set_cookies(conn), do: Plug.Conn.get_resp_header(conn, "set-cookie")

  # The attribute list of one raw Set-Cookie value, lower-cased names.
  defp attrs(raw) do
    [name_value | rest] = String.split(raw, ";")
    [name | _] = String.split(name_value, "=", parts: 2)

    pairs =
      for part <- rest, part = String.trim(part), part != "" do
        case String.split(part, "=", parts: 2) do
          [k, v] -> {String.downcase(k), v}
          [k] -> {String.downcase(k), true}
        end
      end

    {String.trim(name), Map.new(pairs)}
  end

  defp assert_studio_cookie!(raw) do
    {name, a} = attrs(raw)
    assert String.starts_with?(name, "__Host-"), "cookie #{name} has no __Host- prefix: #{raw}"
    assert a["secure"] == true, "cookie #{name} is not Secure: #{raw}"
    assert a["path"] == "/", "cookie #{name} is not Path=/: #{raw}"
    refute Map.has_key?(a, "domain"), "cookie #{name} carries a Domain: #{raw}"

    case name do
      "__Host-bp_saml_bind" ->
        assert a["max-age"] in ["0", "300"]
        assert is_binary(a["expires"])

        assert Map.drop(a, ["expires", "max-age"]) == %{
                 "path" => "/",
                 "secure" => true,
                 "httponly" => true,
                 "samesite" => "Lax"
               }

      _ ->
        assert String.downcase(to_string(a["samesite"])) == "strict",
               "cookie #{name} is not SameSite=Strict: #{raw}"
    end
  end

  test "the session options themselves are host-only and Strict over HTTPS" do
    opts = Endpoint.session_options()
    assert opts[:key] == "__Host-bp_session"
    assert opts[:secure] == true
    assert opts[:path] == "/"
    assert opts[:same_site] == "Strict"
    refute Keyword.has_key?(opts, :domain)
    refute Keyword.has_key?(opts, :extra)
  end

  test "sign-in, a Studio page, the login form and logout set only host-only Strict cookies",
       %{conn: conn} do
    signed_in = post(conn, "/login", %{"token" => @token})
    login_cookies = set_cookies(signed_in)
    assert login_cookies != [], "sign-in set no cookie at all; the test would prove nothing"

    %{value: session} = signed_in.resp_cookies[Endpoint.session_key()]

    studio =
      scoped_conn()
      |> put_req_cookie(Endpoint.session_key(), session)
      |> get("/studio/styleguide")

    login_form = get(scoped_conn(), "/login")

    logout =
      scoped_conn()
      |> put_req_cookie(Endpoint.session_key(), session)
      |> post("/logout")

    all = login_cookies ++ set_cookies(studio) ++ set_cookies(login_form) ++ set_cookies(logout)
    Enum.each(all, &assert_studio_cookie!/1)
  end

  test "a rejected SAML finish only clears the host-only binding cookie", %{conn: conn} do
    resp = get(conn, "/v1/auth/saml/no-saml-connection/finish")
    assert resp.status == 401
    assert [raw] = set_cookies(resp)
    assert {"__Host-bp_saml_bind", %{"max-age" => "0"}} = attrs(raw)
    assert_studio_cookie!(raw)
  end

  test "SAML start sets only the host-only Lax binding cookie", %{conn: conn} do
    slug = "saml-start-cookie-scope"
    idp = SamlFixtures.idp()
    SamlFixtures.setup_connection(slug, idp.cert_pem)

    resp = get(conn, "/v1/auth/saml/#{slug}/start")
    assert redirected_to(resp, 302)
    assert [raw] = set_cookies(resp)
    assert {"__Host-bp_saml_bind", %{"max-age" => "300"}} = attrs(raw)
    assert_studio_cookie!(raw)
  end

  test "successful SAML sign-in sets only the binding and Strict session cookies", %{conn: conn} do
    slug = "saml-cookie-scope"
    idp = SamlFixtures.idp()
    SamlFixtures.setup_connection(slug, idp.cert_pem, %{allow_idp_initiated: true})

    acs =
      post(conn, "/v1/auth/saml/#{slug}/acs", %{
        "SAMLResponse" =>
          SamlFixtures.signed_response(slug, "editor@example.com", idp.key, idp.cert_der)
      })

    finish_path = redirected_to(acs, 303)
    binding_name = "__Host-bp_saml_bind"

    finish =
      acs
      |> recycle_scoped()
      |> put_req_header("accept", "text/html")
      |> get(finish_path)

    assert redirected_to(finish, 302) == "/studio"

    {acs_cookies, finish_cookies} = {set_cookies(acs), set_cookies(finish)}
    Enum.each(acs_cookies ++ finish_cookies, &assert_studio_cookie!/1)

    assert [{^binding_name, %{"max-age" => "300"}}] = Enum.map(acs_cookies, &attrs/1)

    assert [
             {^binding_name, %{"max-age" => "0"}},
             {"__Host-bp_session", %{"samesite" => "Strict"}}
           ] = finish_cookies |> Enum.map(&attrs/1) |> Enum.sort()
  end

  test "the check can fail: a Lax or Domain cookie is caught" do
    assert_raise ExUnit.AssertionError, fn ->
      assert_studio_cookie!("__Host-bp_session=x; path=/; secure; HttpOnly; SameSite=Lax")
    end

    assert_raise ExUnit.AssertionError, fn ->
      assert_studio_cookie!(
        "__Host-bp_session=x; path=/; domain=.barkpark.cloud; secure; SameSite=Strict"
      )
    end

    assert_raise ExUnit.AssertionError, fn ->
      assert_studio_cookie!("bp_session=x; path=/; secure; SameSite=Strict")
    end

    for name <- ["__Host-other", "__Host-bp_saml_bind"] do
      assert_raise ExUnit.AssertionError, fn ->
        assert_studio_cookie!(
          "#{name}=x; path=/; secure; HttpOnly; SameSite=Lax; max-age=301; expires=Thu, 10 Dec 2026 00:00:00 GMT"
        )
      end
    end
  end
end
