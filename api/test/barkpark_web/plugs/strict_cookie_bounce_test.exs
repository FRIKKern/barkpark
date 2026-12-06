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
    |> Plug.Test.init_test_session(%{})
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
          "/grant/abc",
          "/s/abc",
          "/papers/some-paper",
          "/dev/dashboard",
          "/w/acme/p/web/media/production/share/tok",
          "/w/acme/p/web/v1/data/query/production"
        ] do
      conn = build_conn(:get, path) |> landing("cross-site") |> StrictCookieBounce.call([])
      refute conn.halted, "#{path} was bounced"
    end
  end

  test "the read-only allowlist: allowlisted path AND a LiveView or reviewed action" do
    for path <- [
          "/",
          "/login",
          "/login/magic",
          "/invitations",
          "/auth/reset/abc",
          "/auth/confirm/abc",
          "/studio",
          "/studio/production/post",
          "/w/acme/p/web/studio/production",
          "/a/abc"
        ] do
      conn = build_conn(:get, path) |> landing("cross-site") |> StrictCookieBounce.call([])
      assert bounced?(conn), "#{path} was not bounced"
    end
  end

  test "an allowlisted path whose route is not a reviewed read-only action is not bounced" do
    # The ecosystem panel's frame is a controller GET under /studio that is not
    # on the reviewed list, so the route gate refuses it although its path is
    # allowlisted. A new controller GET under /studio starts the same way.
    refute StrictCookieBounce.bounceable?(build_conn(:get, "/studio/ecosystem-panel/frame"))

    assert MapSet.member?(
             StrictCookieBounce.read_only_actions(),
             {BarkparkWeb.SessionController, :new}
           )

    refute MapSet.member?(
             StrictCookieBounce.read_only_actions(),
             {BarkparkWeb.SessionController, :ticket}
           )
  end

  test "an unbounced cross-site landing never writes the session (no sign-out by link)" do
    for path <- ["/papers/some-paper", "/grant/abc", "/status"] do
      conn = build_conn(:get, path) |> landing("cross-site") |> StrictCookieBounce.call([])
      assert conn.private[:plug_session_info] == :ignore, "#{path} may write the session"
    end
  end

  test "the two sign-in GETs keep their session write" do
    for path <- ["/login/ticket/abc", "/auth/magic/abc"] do
      conn = build_conn(:get, path) |> landing("cross-site") |> StrictCookieBounce.call([])
      refute conn.halted
      refute conn.private[:plug_session_info] == :ignore, "#{path} lost its session write"
    end
  end

  test "through the router: a cross-site GET of a public page sends no Set-Cookie", %{conn: conn} do
    for path <- ["/status", "/finder"] do
      resp =
        conn
        |> put_req_header("sec-fetch-site", "cross-site")
        |> put_req_header("sec-fetch-mode", "navigate")
        |> put_req_header("sec-fetch-dest", "document")
        |> get(path)

      assert get_resp_header(resp, "set-cookie") == [],
             "#{path} wrote a session on a cookie-less cross-site landing: " <>
               "that cookie would replace a signed-in one"
    end
  end

  test "the router runs it on the browser pipelines: a cross-site OIDC callback is bounced",
       %{conn: conn} do
    conn =
      conn
      |> put_req_header("sec-fetch-site", "cross-site")
      |> put_req_header("sec-fetch-mode", "navigate")
      |> put_req_header("sec-fetch-dest", "document")
      |> get("/v1/auth/oidc/acme/callback?state=s&code=c")

    assert bounced?(conn)
  end

  test "the router runs it on Studio: a cross-site landing on /login is bounced", %{conn: conn} do
    conn =
      conn
      |> put_req_header("sec-fetch-site", "cross-site")
      |> put_req_header("sec-fetch-mode", "navigate")
      |> put_req_header("sec-fetch-dest", "document")
      |> get("/login")

    assert bounced?(conn)
  end
end
