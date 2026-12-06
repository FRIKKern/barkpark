defmodule BarkparkWeb.Plugs.StrictCookieBounceTest do
  @moduledoc """
  A cross-site landing with no Strict session cookie gets one same-origin
  reload; nothing else is touched.
  """
  use BarkparkWeb.ConnCase, async: false

  alias BarkparkWeb.Endpoint
  alias BarkparkWeb.Plugs.StrictCookieBounce

  defp landing(conn, site) do
    conn
    |> put_req_header("sec-fetch-site", site)
    |> put_req_header("sec-fetch-mode", "navigate")
    |> put_req_header("sec-fetch-dest", "document")
  end

  defp bounced?(conn), do: conn.halted and conn.resp_body =~ "location.replace(location.href)"

  test "a cross-site landing with no session cookie is bounced, no-store" do
    conn = build_conn(:get, "/studio") |> landing("cross-site") |> StrictCookieBounce.call([])

    assert bounced?(conn)
    assert conn.status == 200
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    [csp] = get_resp_header(conn, "content-security-policy")
    assert csp =~ "default-src 'none'"
    assert csp =~ "frame-ancestors 'none'"
    # No cookie is set by the bounce itself.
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

  test "a request that carries the session cookie passes through" do
    conn =
      build_conn(:get, "/studio")
      |> landing("cross-site")
      |> put_req_cookie(Endpoint.session_key(), "anything")
      |> StrictCookieBounce.call([])

    refute conn.halted
  end

  test "same-origin, same-site and typed-URL navigations pass through (no loop)" do
    for site <- ["same-origin", "same-site", "none"] do
      conn = build_conn(:get, "/studio") |> landing(site) |> StrictCookieBounce.call([])
      refute conn.halted, "#{site} was bounced"
    end
  end

  test "non-GET, non-navigation and header-less requests pass through" do
    post = build_conn(:post, "/login") |> landing("cross-site") |> StrictCookieBounce.call([])
    refute post.halted

    fetch =
      build_conn(:get, "/studio")
      |> put_req_header("sec-fetch-site", "cross-site")
      |> put_req_header("sec-fetch-mode", "cors")
      |> put_req_header("sec-fetch-dest", "empty")
      |> StrictCookieBounce.call([])

    refute fetch.halted

    frame =
      build_conn(:get, "/studio")
      |> put_req_header("sec-fetch-site", "cross-site")
      |> put_req_header("sec-fetch-mode", "navigate")
      |> put_req_header("sec-fetch-dest", "iframe")
      |> StrictCookieBounce.call([])

    refute frame.halted

    bare = build_conn(:get, "/studio") |> StrictCookieBounce.call([])
    refute bare.halted
  end

  test "consume-type GETs are never bounced: they stay signed out under Strict" do
    for path <- [
          "/login/ticket/abc",
          "/auth/magic/abc",
          "/auth/reset/abc",
          "/auth/confirm/abc",
          "/papers/some-paper",
          "/dev/dashboard",
          "/w/acme/p/web/media/production/share/tok",
          "/w/acme/p/web/v1/data/query/production"
        ] do
      conn = build_conn(:get, path) |> landing("cross-site") |> StrictCookieBounce.call([])
      refute conn.halted, "#{path} was bounced"
    end
  end

  test "the read-only allowlist" do
    for path <- [
          "/",
          "/login",
          "/studio",
          "/studio/production/post",
          "/w/acme/p/web/studio",
          "/w/acme/p/web/d/production/studio/post",
          "/a/abc"
        ] do
      conn = build_conn(:get, path) |> landing("cross-site") |> StrictCookieBounce.call([])
      assert bounced?(conn), "#{path} was not bounced"
    end
  end

  test "the router runs it on the browser pipelines: a cross-site OIDC callback is bounced",
       %{conn: conn} do
    conn = conn |> landing("cross-site") |> get("/v1/auth/oidc/acme/callback?state=s&code=c")
    assert bounced?(conn)
  end

  test "the router runs it on Studio: a cross-site landing on /login is bounced", %{conn: conn} do
    conn = conn |> landing("cross-site") |> get("/login")
    assert bounced?(conn)
  end
end
