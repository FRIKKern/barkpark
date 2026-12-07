defmodule BarkparkWeb.StudioCookieScopeTest do
  @moduledoc """
  Every cookie Studio sets is host-only `__Host-`, `Secure`, `Path=/` and
  `SameSite=Strict` (Barkifact decision, 2026-12-06).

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
  alias BarkparkWeb.Endpoint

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

  defp assert_host_only_strict!(raw) do
    {name, a} = attrs(raw)
    assert String.starts_with?(name, "__Host-"), "cookie #{name} has no __Host- prefix: #{raw}"
    assert a["secure"] == true, "cookie #{name} is not Secure: #{raw}"
    assert a["path"] == "/", "cookie #{name} is not Path=/: #{raw}"
    refute Map.has_key?(a, "domain"), "cookie #{name} carries a Domain: #{raw}"

    assert String.downcase(to_string(a["samesite"])) == "strict",
           "cookie #{name} is not SameSite=Strict: #{raw}"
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
    Enum.each(all, &assert_host_only_strict!/1)
  end

  test "the check can fail: a Lax or Domain cookie is caught" do
    assert_raise ExUnit.AssertionError, fn ->
      assert_host_only_strict!("__Host-bp_session=x; path=/; secure; HttpOnly; SameSite=Lax")
    end

    assert_raise ExUnit.AssertionError, fn ->
      assert_host_only_strict!(
        "__Host-bp_session=x; path=/; domain=.barkpark.cloud; secure; SameSite=Strict"
      )
    end

    assert_raise ExUnit.AssertionError, fn ->
      assert_host_only_strict!("bp_session=x; path=/; secure; SameSite=Strict")
    end
  end
end
