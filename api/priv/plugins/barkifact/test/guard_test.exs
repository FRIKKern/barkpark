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

    test "names one page: its token does not open another id", ctx do
      without_sandbox_host()
      other = publish(ctx, %{"entry" => "<p>other</p>"})
      url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
      moved = String.replace(url, "/a/#{ctx.receipt["id"]}/", "/a/#{other["id"]}/")
      assert frame_get(moved).status == 403
    end
  end
end
