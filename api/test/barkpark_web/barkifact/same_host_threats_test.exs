Code.require_file("../../../priv/plugins/barkifact/test/support/web_helpers.exs", __DIR__)

defmodule BarkparkWeb.Barkifact.SameHostThreatsTest do
  @moduledoc """
  The nine threats of decision 0015, point 3, for a Barkifact page framed from
  the Studio host in an opaque origin: no sandbox host is configured, and the
  opaque-origin fallback serves `/a/:id/frame/:token/*path`.

  | Threat                         | Settled by                                  |
  |--------------------------------|---------------------------------------------|
  | 1 cookie access                | "cookies" below                             |
  | 2 same-origin fetches          | "Sec-Fetch and same-origin fetches" below   |
  | 3 top navigation               | "navigation" below                          |
  | 4 popups                       | the browser test below, and "navigation"    |
  | 5 service workers              | the browser test below, and "headers"       |
  | 6 storage                      | the browser test below, and "headers"       |
  | 7 frame-token leaks            | "frame-token leaks" below                   |
  | 8 look-alike Studio (phishing) | a documented gap, docs/plugins/barkifact.md |
  | 9 browser process isolation    | a documented gap, docs/plugins/barkifact.md |

  The browser test runs only on the hosted `studio-browser` job
  (`BP_STUDIO_BROWSER_TEST=1`, `--only studio_browser`). It never starts a
  browser on a machine marked no-browser.
  """
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: these requests exercise Barkifact's opaque-origin frame.
  @moduletag :requires_plugins

  import Barkpark.Plugins.Barkifact.WebHelpers

  alias Barkpark.Plugins.Barkifact.{Frame, FramePolicy}
  alias BarkparkWeb.Plugs.SandboxHost

  @refusal "Open this page in Barkpark."
  @framed [
    {"sec-fetch-site", "same-origin"},
    {"sec-fetch-dest", "iframe"},
    {"sec-fetch-mode", "navigate"}
  ]
  @own_script [
    {"sec-fetch-site", "cross-site"},
    {"sec-fetch-dest", "script"},
    {"sec-fetch-mode", "cors"},
    {"origin", "null"}
  ]
  # A top-level open after Studio's Strict-cookie bounce reloads it same-origin.
  @top_level [
    {"sec-fetch-site", "same-origin"},
    {"sec-fetch-dest", "document"},
    {"sec-fetch-mode", "navigate"}
  ]

  setup do
    ctx = page_setup()
    without_sandbox_host()

    receipt =
      publish(ctx, %{
        "entry" => probe_page(),
        "files" => [
          text_file("app.js", "1", "text/javascript"),
          text_file("data.json", ~s({"ok":true}), "application/json"),
          text_file("pic.svg", ~s(<svg xmlns="http://www.w3.org/2000/svg"/>), "image/svg+xml"),
          text_file("sw.js", "self.oninstall=1", "text/javascript")
        ]
      })

    url = Frame.url(page(ctx, receipt), receipt["rev"])
    [_, token] = Regex.run(~r{/frame/([^/]+)/}, url)
    Map.merge(ctx, %{receipt: receipt, url: url, token: token})
  end

  test "the page is framed from the Studio host, not a sandbox host", ctx do
    assert String.starts_with?(ctx.url, "/a/#{ctx.receipt["id"]}/frame/")
    assert frame_get(ctx.url, @framed).status == 200
  end

  describe "headers" do
    test "every page response runs in an opaque origin with no worker, storage or plugin", ctx do
      for {path, headers} <- [
            {ctx.url, @framed},
            {sibling(ctx.url, "app.js"), @own_script},
            {sibling(ctx.url, "pic.svg"), @own_script},
            {sibling(ctx.url, "data.json"), @own_script}
          ] do
        conn = frame_get(path, headers)
        assert conn.status == 200, path
        [sandbox | rest] = csp_directives(conn)

        # No `allow-same-origin`: the page has an opaque origin, so the
        # browser gives it no cookies, storage or service workers.
        assert sandbox == "sandbox " <> FramePolicy.sandbox_attr(), path
        refute sandbox =~ "allow-same-origin"

        for d <- [
              "default-src 'none'",
              "worker-src 'none'",
              "manifest-src 'none'",
              "object-src 'none'"
            ],
            do: assert(d in rest, "#{path}: #{d}")

        assert get_resp_header(conn, "x-content-type-options") == ["nosniff"], path
        assert get_resp_header(conn, "origin-agent-cluster") == ["?1"], path
        assert get_resp_header(conn, "service-worker-allowed") == [], path
      end
    end

    test "a service worker script is refused by path, header and destination", ctx do
      assert frame_get(sibling(ctx.url, "sw.js"), @own_script).status == 403

      for headers <- [
            [{"service-worker", "script"} | @own_script],
            [{"sec-fetch-dest", "serviceworker"}],
            [{"sec-fetch-dest", "sharedworker"}],
            [{"sec-fetch-dest", "worker"}]
          ] do
        assert frame_get(sibling(ctx.url, "app.js"), headers).status == 403, inspect(headers)
      end

      assert frame_get(sibling(ctx.url, "app.js"), @own_script).status == 200
    end
  end

  describe "cookies" do
    test "the Studio session cookie is host-only and SameSite=Strict" do
      opts = BarkparkWeb.Endpoint.session_options()
      assert opts[:same_site] == "Strict"
      refute Keyword.has_key?(opts, :domain)
      assert opts[:path] == "/"
    end

    test "a frame request never writes the Studio session", ctx do
      # A session read and changed upstream, as a Studio plug could do.
      conn =
        studio_conn(ctx.url, @framed)
        |> fetch_session()
        |> put_session("user_session", ctx.session)
        |> Frame.serve_opaque(ctx.receipt["id"], ctx.token)

      assert conn.status == 200
      assert get_resp_header(conn, "set-cookie") == []
      assert conn.resp_cookies == %{}
    end

    test "no cookie set before the frame leaves with the page", ctx do
      conn =
        studio_conn(ctx.url, @framed)
        |> fetch_session()
        |> put_resp_cookie("bp_probe", "studio", same_site: "Strict")
        |> Frame.serve_opaque(ctx.receipt["id"], ctx.token)

      assert conn.status == 200
      assert get_resp_header(conn, "set-cookie") == []
    end

    test "a request carrying the Studio cookie gets no cookie and no credentials back", ctx do
      for {path, headers} <- [{ctx.url, @framed}, {sibling(ctx.url, "app.js"), @own_script}] do
        conn = frame_get(path, [{"cookie", "bp_session=studio"} | headers])
        assert conn.status == 200
        assert get_resp_header(conn, "set-cookie") == []
        assert get_resp_header(conn, "access-control-allow-credentials") == []
      end
    end
  end

  describe "Sec-Fetch and same-origin fetches" do
    test "a Studio page can't load a page's file as its own script, style or fetch", ctx do
      for dest <- ~w(script style empty image) do
        conn =
          frame_get(sibling(ctx.url, "app.js"), [
            {"sec-fetch-site", "same-origin"},
            {"sec-fetch-dest", dest},
            {"sec-fetch-mode", "no-cors"}
          ])

        assert conn.status == 403, dest
        refute conn.resp_body == "1"
      end
    end

    test "the page's own requests are cross-site and are served", ctx do
      conn = frame_get(sibling(ctx.url, "app.js"), @own_script)
      assert conn.status == 200 and conn.resp_body == "1"
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
    end

    test "the page may fetch its own files only, never the rest of Studio", ctx do
      own = "#{FramePolicy.studio_origin()}/a/#{ctx.receipt["id"]}/frame/#{ctx.token}/"
      directives = csp_directives(frame_get(ctx.url, @framed))

      assert "connect-src #{own}" in directives
      assert "form-action 'none'" in directives
      refute Enum.any?(directives, &(&1 =~ "'self'"))
    end

    test "no frame path redirects, so a path-limited source can't widen", ctx do
      # CSP drops the path of a source after a redirect.
      for {path, headers} <- [
            {ctx.url, @framed},
            {ctx.url, @top_level},
            {sibling(ctx.url, "nope.js"), @own_script},
            {sibling(ctx.url, "sw.js"), @own_script},
            {String.replace(ctx.url, ctx.token, "garbage"), @framed},
            {sibling(ctx.url, "app.js"),
             [{"sec-fetch-site", "same-origin"}, {"sec-fetch-dest", "script"}]}
          ] do
        conn = frame_get(path, headers)
        refute conn.status in 300..399, "#{path} redirected"
        assert get_resp_header(conn, "location") == []
      end
    end

    test "Studio answers an opaque origin's request with no CORS grant", ctx do
      conn =
        build_conn()
        |> put_req_header("origin", "null")
        |> put_req_header("sec-fetch-site", "cross-site")
        |> put_req_header("accept", "application/json")
        |> get(ctx.root)

      assert get_resp_header(conn, "access-control-allow-origin") == []
      assert get_resp_header(conn, "access-control-allow-credentials") == []
    end
  end

  describe "navigation" do
    test "the shell's frame may not navigate the top, open forms or share an origin", ctx do
      frame = iframe(shell(ctx.receipt["id"], ctx.session))
      flags = String.split(frame["sandbox"])

      assert frame["sandbox"] == FramePolicy.sandbox_attr()
      assert "allow-scripts" in flags

      for flag <-
            ~w(allow-same-origin allow-top-navigation allow-top-navigation-by-user-activation
                     allow-top-navigation-to-custom-protocols allow-forms allow-modals allow-downloads),
          do: refute(flag in flags, flag)

      assert frame["allow"] == ""
    end

    test "a page or any of its files opened top-level is refused, never served", ctx do
      # A popup that escaped the sandbox, a typed URL or a link: all `document`.
      cross_site_with_cookie = [
        {"sec-fetch-site", "cross-site"},
        {"cookie", "#{BarkparkWeb.Endpoint.session_key()}=x"} | tl(@top_level)
      ]

      for file <- ["index.html", "app.js", "pic.svg", "data.json"],
          headers <- [
            @top_level,
            [{"sec-fetch-site", "none"} | tl(@top_level)],
            cross_site_with_cookie
          ] do
        conn = frame_get(sibling(ctx.url, file), headers)

        assert conn.status == 403, file
        assert conn.resp_body == @refusal
        assert get_resp_header(conn, "content-security-policy") == [SandboxHost.floor_csp()]
      end
    end

    test "a cross-site landing without a cookie gets Studio's bounce, never page bytes", ctx do
      conn = frame_get(ctx.url, [{"sec-fetch-site", "cross-site"} | tl(@top_level)])

      assert conn.status == 200
      assert conn.resp_body == BarkparkWeb.Plugs.StrictCookieBounce.page(nonce(conn))
      refute conn.resp_body =~ "Same-host probe"
      assert "frame-ancestors 'none'" in csp_directives(conn)

      # Its reload is same-origin: refused like any top-level open.
      assert frame_get(ctx.url, @top_level).resp_body == @refusal
    end

    test "a browser without Sec-Fetch is refused a navigation from outside Barkpark", ctx do
      html = [{"accept", "text/html,application/xhtml+xml"}]
      assert frame_get(ctx.url, html).status == 403
      assert frame_get(ctx.url, [{"upgrade-insecure-requests", "1"}]).status == 403

      studio = [{"referer", FramePolicy.studio_origin() <> "/a/" <> ctx.receipt["id"]} | html]
      assert frame_get(ctx.url, studio).status == 200
    end

    test "only Studio may frame the page, and nobody frames the shell", ctx do
      assert "frame-ancestors #{FramePolicy.studio_origin()}" in csp_directives(
               frame_get(ctx.url, @framed)
             )

      shell = shell(ctx.receipt["id"], ctx.session)
      assert "frame-ancestors 'none'" in csp_directives(shell)
      assert get_resp_header(shell, "x-frame-options") == ["DENY"]
      assert get_resp_header(shell, "cross-origin-opener-policy") == ["same-origin"]
    end
  end

  describe "frame-token leaks" do
    test "no page response sends a Referer onward or is cached", ctx do
      for {path, headers} <- [
            {ctx.url, @framed},
            {sibling(ctx.url, "app.js"), @own_script},
            {sibling(ctx.url, "nope.js"), @own_script},
            {ctx.url, @top_level}
          ] do
        conn = frame_get(path, headers)
        assert get_resp_header(conn, "referrer-policy") == ["no-referrer"], path
        assert get_resp_header(conn, "cache-control") == ["no-store"], path
      end
    end

    test "the shell's own URL and history carry no token", ctx do
      conn = shell(ctx.receipt["id"], ctx.session)
      frame = iframe(conn)

      # The token is only in the frame's src, which the address bar never shows.
      assert frame["referrerpolicy"] == "origin"
      assert get_resp_header(conn, "referrer-policy") == ["same-origin"]
      assert get_resp_header(conn, "location") == []
      [_, token] = Regex.run(~r{/frame/([^/]+)/}, frame["src"])

      body_without_src = String.replace(conn.resp_body, frame["src"], "")
      refute body_without_src =~ token
      refute conn.resp_body =~ ~r/(?:pushState|replaceState)/

      # The version picker submits `?v=<rev>`, never a token.
      form = conn.resp_body |> LazyHTML.from_document() |> LazyHTML.query("form")
      assert LazyHTML.attribute(form, "action") == ["/a/#{ctx.receipt["id"]}"]
    end

    test "a token opens one mode, one page and one hour only", ctx do
      other = publish(ctx, %{"entry" => "<p>other</p>"})
      moved = String.replace(ctx.url, "/a/#{ctx.receipt["id"]}/", "/a/#{other["id"]}/")
      assert frame_get(moved, @framed).status == 403

      host_token =
        Phoenix.Token.sign(BarkparkWeb.Endpoint, "barkifact frame v1", %{
          "w" => ctx.workspace.id,
          "d" => ctx.dataset.id,
          "i" => ctx.receipt["id"],
          "r" => ctx.receipt["rev"],
          "m" => "host"
        })

      assert frame_get(String.replace(ctx.url, ctx.token, host_token), @framed).status == 403
      assert frame_get(aged_url(ctx.url, ctx, ctx.receipt, 3601), @framed).status == 403
      assert frame_get(aged_url(ctx.url, ctx, ctx.receipt, 3500), @framed).status == 200
    end

    test "the token is not written to the request log", ctx do
      Logger.put_module_level(Phoenix.Logger, :info)
      on_exit(fn -> Logger.delete_module_level(Phoenix.Logger) end)

      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          assert frame_get(ctx.url, @framed).status == 200
          assert frame_get(sibling(ctx.url, "nope.js"), @own_script).status == 404
          # A control on the same pipeline, so the capture is live.
          assert shell(ctx.receipt["id"], ctx.session).status == 200
        end)

      assert log =~ "GET /a/#{ctx.receipt["id"]}"
      refute log =~ ctx.token
    end
  end

  # ── Popups, service workers and storage in a real browser ─────────────

  # Runs everywhere, so the browser test's setup can't rot unseen.
  test "the browser test reaches Studio at the endpoint URL, signed in", ctx do
    assert %URI{scheme: "http", host: "localhost", port: port} =
             URI.parse(BarkparkWeb.Endpoint.url())

    assert is_integer(port)

    {cookie, value} = session_cookie(ctx.session)

    conn =
      build_conn()
      |> put_req_header("accept", "text/html")
      |> put_req_header("cookie", "#{cookie}=#{value}")
      |> get("/a/" <> ctx.receipt["id"])

    assert conn.status == 200
    assert iframe(conn)["src"] =~ "/frame/"
  end

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @tag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @tag :studio_browser
  test "in a browser the page gets no popup handle, service worker or storage", ctx do
    # The frame CSP names Studio's origin (the endpoint URL), so the browser
    # must reach Studio there.
    %URI{host: "localhost", port: port} = URI.parse(BarkparkWeb.Endpoint.url())
    start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: port})

    script = Path.expand("../../../support/barkifact_same_host_browser.mjs", __DIR__)
    {cookie, value} = session_cookie(ctx.session)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [script, BarkparkWeb.Endpoint.url(), "/a/" <> ctx.receipt["id"]]
      ])

    try do
      assert Port.command(browser, Jason.encode!(%{cookie => value}) <> "\n")
      {status, output} = browser_output(browser)
      assert status == 0, output

      report = output |> String.split("\n", trim: true) |> List.last() |> Jason.decode!()
      assert report["settled"] == ["popups", "service workers", "storage"], output
    after
      if Port.info(browser), do: Port.close(browser)
    end
  end

  # ── Helpers ───────────────────────────────────────────────────────────

  # The page the browser test loads: it reports what it can reach.
  defp probe_page do
    ~S"""
    <title>Probe</title>
    <h1 id="marker">Same-host probe</h1>
    <button id="pop-self">Open this page</button>
    <button id="pop-shell">Open Barkpark</button>
    <button id="read">Read popups</button>
    <output id="reads"></output>
    <output id="fetches"></output>
    <script>
    var opened = {};
    document.getElementById("pop-self").onclick = function () { opened.self = window.open(location.href, "_blank"); };
    document.getElementById("pop-shell").onclick = function () {
      opened.shell = window.open(location.pathname.replace(/\/frame\/.*$/, ""), "_blank");
    };
    document.getElementById("read").onclick = function () {
      var r = {};
      Object.keys(opened).forEach(function (k) {
        if (!opened[k]) { r[k] = "no-handle"; return; }
        try { r[k] = "open:" + opened[k].document.body.textContent.slice(0, 40); }
        catch (e) { r[k] = "blocked:" + e.name; }
      });
      document.getElementById("reads").textContent = JSON.stringify(r);
    };
    Promise.all([
      fetch("data.json").then(function (r) { return r.ok ? "open" : "status:" + r.status; }, function (e) { return "blocked:" + e.name; }),
      fetch(location.pathname.replace(/\/frame\/.*$/, ""), { credentials: "include" })
        .then(function (r) { return "open:" + r.status; }, function (e) { return "blocked:" + e.name; })
    ]).then(function (v) {
      document.getElementById("fetches").textContent = JSON.stringify({ own: v[0], studio: v[1] });
    });
    </script>
    """
  end

  defp nonce(conn) do
    [_, nonce] =
      Regex.run(~r/'nonce-([^']+)'/, hd(get_resp_header(conn, "content-security-policy")))

    nonce
  end

  # A conn on the Studio host with the endpoint's session plug fetched.
  defp studio_conn(path, headers) do
    conn =
      Enum.reduce(headers, build_conn(:get, path), fn {k, v}, c -> put_req_header(c, k, v) end)

    conn
    |> Map.put(:secret_key_base, BarkparkWeb.Endpoint.config(:secret_key_base))
    |> Plug.Session.call(Plug.Session.init(BarkparkWeb.Endpoint.session_options()))
  end

  # The signed session cookie a signed-in browser holds.
  defp session_cookie(raw) do
    conn =
      studio_conn("/", [])
      |> fetch_session()
      |> put_session("user_session", raw)
      |> send_resp(200, "")

    key = BarkparkWeb.Endpoint.session_key()
    %{^key => %{value: value}} = conn.resp_cookies
    {key, value}
  end

  defp browser_output(browser, output \\ "") do
    receive do
      {^browser, {:data, data}} -> browser_output(browser, output <> data)
      {^browser, {:exit_status, status}} -> {status, output}
    after
      60_000 -> flunk("Playwright did not finish: #{output}")
    end
  end
end
