defmodule BarkparkWeb.Plugs.StrictCookieBounceTest do
  @moduledoc """
  A cross-site, cookie-less page load is reloaded once from this origin so the
  Strict session cookie rides it, except the GETs that act as the user, which
  run signed out and write no session. Nothing else is touched.
  """
  use BarkparkWeb.ConnCase, async: false

  alias BarkparkWeb.Endpoint
  alias BarkparkWeb.Plugs.StrictCookieBounce

  defp nav(conn, site) do
    conn
    |> put_req_header("sec-fetch-site", site)
    |> put_req_header("sec-fetch-mode", "navigate")
    |> put_req_header("sec-fetch-dest", "document")
  end

  defp landing(conn, site), do: conn |> Plug.Test.init_test_session(%{}) |> nav(site)

  defp bounced?(conn), do: conn.halted and conn.resp_body =~ "location.replace(location.href)"

  test "a cross-site landing with no session cookie is bounced, no-store, no cookie" do
    conn = build_conn(:get, "/studio") |> landing("cross-site") |> StrictCookieBounce.call([])

    assert bounced?(conn)
    assert conn.status == 200
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "default-src 'none'"
    assert csp =~ "frame-ancestors 'none'"
    assert conn.resp_cookies == %{}
  end

  test "the bounce page writes nothing from the request into the body" do
    conn =
      build_conn(:get, "/v1/auth/oidc/acme/callback?state=%3Cscript%3E&code=%22x%22")
      |> landing("cross-site")
      |> StrictCookieBounce.call([])

    assert bounced?(conn)
    refute conn.resp_body =~ "<script>alert"
    refute conn.resp_body =~ "state="
    refute conn.resp_body =~ "acme"
  end

  test "sign-in, SSO, forms, Studio and public pages are all bounced" do
    for path <- [
          "/",
          "/login",
          "/login/reset",
          "/login/magic",
          "/auth/reset/abc",
          "/auth/confirm/abc",
          "/auth/magic/abc",
          "/login/ticket/abc",
          "/invitations",
          "/studio",
          "/w/acme/p/web/studio/production",
          "/v1/auth/oidc/acme/start",
          "/v1/auth/oidc/acme/callback",
          "/v1/auth/social/github/start",
          "/v1/auth/social/github/callback",
          "/papers/some-paper",
          "/s/abc",
          "/a/abc"
        ] do
      conn = build_conn(:get, path) |> landing("cross-site") |> StrictCookieBounce.call([])
      assert bounced?(conn), "#{path} was not bounced"
    end
  end

  test "a GET that acts as the user is never bounced, and writes no session" do
    conn = build_conn(:get, "/grant/abc") |> landing("cross-site") |> StrictCookieBounce.call([])

    refute conn.halted
    assert conn.private[:plug_session_info] == :ignore
  end

  test "a request that carries the session cookie passes through" do
    conn =
      build_conn(:get, "/grant/abc")
      |> landing("cross-site")
      |> put_req_cookie(Endpoint.session_key(), "anything")
      |> StrictCookieBounce.call([])

    refute conn.halted
    refute conn.private[:plug_session_info] == :ignore
  end

  test "same-origin, same-site and typed-URL navigations pass through (no loop)" do
    for site <- ["same-origin", "same-site", "none"] do
      conn = build_conn(:get, "/studio") |> landing(site) |> StrictCookieBounce.call([])
      refute conn.halted, "#{site} was bounced"
      refute conn.private[:plug_session_info] == :ignore
    end
  end

  test "non-GET, non-navigation and header-less requests pass through" do
    post = build_conn(:post, "/login") |> landing("cross-site") |> StrictCookieBounce.call([])
    refute post.halted

    for dest <- ["iframe", "empty", "image"] do
      conn =
        build_conn(:get, "/studio")
        |> put_req_header("sec-fetch-site", "cross-site")
        |> put_req_header("sec-fetch-mode", "navigate")
        |> put_req_header("sec-fetch-dest", dest)
        |> StrictCookieBounce.call([])

      refute conn.halted, "dest=#{dest} was bounced"
    end

    bare = build_conn(:get, "/studio") |> StrictCookieBounce.call([])
    refute bare.halted
  end

  test "through the router: the browser pipelines bounce /login and the OIDC callback",
       %{conn: conn} do
    for path <- ["/login", "/v1/auth/oidc/acme/callback?state=s&code=c"] do
      assert conn |> nav("cross-site") |> get(path) |> bounced?(), "#{path} was not bounced"
    end
  end

  test "through the router: a cross-site /grant/:token sets no cookie", %{conn: conn} do
    resp = conn |> nav("cross-site") |> get("/grant/abc")

    refute bounced?(resp)
    assert get_resp_header(resp, "set-cookie") == []
  end
end
