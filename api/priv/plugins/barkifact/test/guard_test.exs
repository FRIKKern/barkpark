defmodule Barkpark.Plugins.Barkifact.GuardTest do
  @moduledoc """
  The sandbox guard: page bytes never run on the Studio origin and never see a
  Studio cookie, and a token minted for one page, one host mode or one version
  opens nothing else.
  """
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: these requests exercise Barkifact's sandbox host handler.
  @moduletag :requires_plugins

  import Barkpark.Plugins.Barkifact.WebHelpers

  alias Barkpark.Plugins.Barkifact
  alias Barkpark.Plugins.Barkifact.Frame

  setup do
    ctx = page_setup()

    receipt =
      publish(ctx, %{
        "entry" => "<h1>Hi</h1>",
        "files" => [text_file("app.js", "1", "text/javascript")]
      })

    Map.put(ctx, :receipt, receipt)
  end

  test "the plugin declares its frame as the sandbox host handler" do
    assert Barkifact.sandbox_host_handler() == Frame
  end

  test "a page host answers before Studio: no Studio route, no session, no cookie", ctx do
    url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
    host = URI.parse(url).host

    for path <- ["/studio", "/login", "/a/" <> ctx.receipt["id"], "/v1/health"] do
      conn =
        build_conn()
        |> Map.put(:host, host)
        |> put_req_header("cookie", "_barkpark_key=stolen")
        |> get(path)

      assert conn.status == 404, path
      assert get_resp_header(conn, "set-cookie") == []
      refute Map.has_key?(conn.private, :plug_session)
    end
  end

  test "a page served on its host never fetched the Studio session", ctx do
    conn =
      Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
      |> frame_get([{"sec-fetch-dest", "iframe"}, {"cookie", "_barkpark_key=studio"}])

    assert conn.status == 200
    refute Map.has_key?(conn.private, :plug_session)
    refute Map.has_key?(conn.assigns, :current_user)
    assert get_resp_header(conn, "set-cookie") == []
  end

  test "a token for one page does not open another page's host", ctx do
    other = publish(ctx, %{"entry" => "<p>other</p>"})
    url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
    other_host = URI.parse(Frame.url(page(ctx, other), other["rev"])).host

    moved = %{URI.parse(url) | host: other_host} |> URI.to_string()
    assert frame_get(moved).status == 403
  end

  test "the frame path on the Studio host is not a page", ctx do
    path = URI.parse(Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])).path
    assert frame_get(path).status == 404
  end

  describe "the opaque-origin fallback" do
    test "is used only when no sandbox host is configured", ctx do
      host_url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
      host_token = Regex.run(~r{/t/([^/]+)/}, host_url) |> List.last()

      without_sandbox_host()
      url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
      assert url =~ ~r{\A/a/#{ctx.receipt["id"]}/frame/[^/]+/index\.html\z}

      conn = frame_get(url, [{"sec-fetch-dest", "iframe"}, {"cookie", "_barkpark_key=x"}])
      assert conn.status == 200
      assert conn.resp_body =~ "<h1>Hi</h1>"
      assert get_resp_header(conn, "set-cookie") == []
      refute Map.has_key?(conn.assigns, :current_user)

      # The opaque origin: sandbox first, never same-origin, and the page's
      # sources are its own frame path, not all of Studio.
      [first | rest] = csp_directives(conn)
      assert first == "sandbox allow-scripts allow-popups allow-popups-to-escape-sandbox"
      refute Enum.any?(rest, &(&1 =~ "allow-same-origin" or &1 =~ "'self'"))
      own = Enum.find(rest, &String.starts_with?(&1, "connect-src "))
      assert own =~ "/a/#{ctx.receipt["id"]}/frame/"
      assert get_resp_header(conn, "x-frame-options") == []
      assert get_resp_header(conn, "cache-control") == ["no-store"]

      # A token minted for the sandbox host does not open the fallback.
      swapped = Regex.replace(~r{/frame/[^/]+/}, url, "/frame/#{host_token}/")
      assert frame_get(swapped).status == 403
    end

    test "is closed while a sandbox host is configured", ctx do
      without_sandbox_host()
      url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
      Application.put_env(:barkpark, :sandbox_host, "{label}.media.localhost")
      assert frame_get(url).status == 404
    end

    test "is off without the opt-in: the shell answers 503 and the frame route 404", ctx do
      without_sandbox_host()
      url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
      without_opaque_fallback()

      refute Frame.servable?()
      conn = shell(ctx.receipt["id"], ctx.session)
      assert conn.status == 503
      assert conn.resp_body =~ "Barkifact pages need the sandbox host"
      assert get_resp_header(conn, "cache-control") == ["no-store"]

      assert frame_get(url).status == 404
      assert frame_get(sibling(url, "app.js"), [{"sec-fetch-dest", "script"}]).status == 404

      # A viewer who may not see the page still gets 404, not the 503.
      {_user, other} = member!(ctx.workspace, "member")
      assert shell(ctx.receipt["id"], other).status == 404
    end

    test "refuses a same-origin subresource: only the shell's frame loads from Studio", ctx do
      without_sandbox_host()
      url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
      js = sibling(url, "app.js")

      # A `<script src>` injected into a Studio page.
      for dest <- ~w(script style empty image document) do
        conn =
          frame_get(js, [
            {"sec-fetch-site", "same-origin"},
            {"sec-fetch-dest", dest},
            {"sec-fetch-mode", "no-cors"}
          ])

        assert conn.status == 403, dest
        refute conn.resp_body == "1"

        assert get_resp_header(conn, "content-security-policy") == [
                 BarkparkWeb.Plugs.SandboxHost.floor_csp()
               ]
      end

      # The opaque frame's own script: cross-site (Origin: null).
      served =
        frame_get(js, [
          {"sec-fetch-site", "cross-site"},
          {"sec-fetch-dest", "script"},
          {"sec-fetch-mode", "cors"},
          {"origin", "null"}
        ])

      assert served.status == 200 and served.resp_body == "1"

      # The shell's iframe navigation is same-origin and is served.
      for dest <- ~w(iframe frame) do
        frame =
          frame_get(url, [
            {"sec-fetch-site", "same-origin"},
            {"sec-fetch-dest", dest},
            {"sec-fetch-mode", "navigate"}
          ])

        assert frame.status == 200, dest
        assert frame.resp_body =~ "<h1>Hi</h1>"
      end
    end

    test "keeps the token out of the GET and HEAD request logs", ctx do
      without_sandbox_host()
      url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
      [_, token] = Regex.run(~r{/frame/([^/]+)/}, url)

      # Phoenix's request log lines come from Phoenix.Logger; test config
      # logs warnings only, so let that module log at info for this test.
      Logger.put_module_level(Phoenix.Logger, :info)
      on_exit(fn -> Logger.delete_module_level(Phoenix.Logger) end)

      log =
        ExUnit.CaptureLog.capture_log([level: :info], fn ->
          assert frame_get(url).status == 200

          conn =
            build_conn()
            |> put_req_header("sec-fetch-dest", "iframe")
            |> put_req_header("sec-fetch-mode", "navigate")
            |> head(url)

          assert conn.status == 200

          # A control request on the same pipeline, so the capture is live.
          assert shell(ctx.receipt["id"], ctx.session).status == 200
        end)

      logged_shell? = log =~ "GET /a/#{ctx.receipt["id"]}"
      logged_token? = log =~ token
      logged_frame_path? = log =~ "/frame/"

      assert logged_shell?
      refute logged_token?
      refute logged_frame_path?
    end

    test "uses the route log level for both GET and HEAD" do
      for {method, path, level} <- [
            {"GET", "/a/x/frame/t/index.html", false},
            {"HEAD", "/a/x/frame/t/index.html", false},
            {"GET", "/a/x", :info}
          ] do
        conn = Phoenix.ConnTest.build_conn(method, path)
        assert BarkparkWeb.Endpoint.request_log_level(conn) == level, "#{method} #{path}"
      end
    end

    test "names one page: its token does not open another id", ctx do
      without_sandbox_host()
      other = publish(ctx, %{"entry" => "<p>other</p>"})
      url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
      moved = String.replace(url, "/a/#{ctx.receipt["id"]}/", "/a/#{other["id"]}/")
      assert frame_get(moved).status == 403
    end
  end
end
