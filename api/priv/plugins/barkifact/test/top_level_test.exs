defmodule Barkpark.Plugins.Barkifact.TopLevelTest do
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: these requests exercise Barkifact's sandbox host handler.
  @moduletag :requires_plugins

  import Barkpark.Plugins.Barkifact.WebHelpers

  alias Barkpark.Plugins.Barkifact.Frame

  @refusal "Open this page in Barkpark"

  setup do
    ctx = page_setup()

    receipt =
      publish(ctx, %{
        "entry" => "<h1>Hi</h1>",
        "files" => [
          text_file("app.js", "1", "text/javascript"),
          text_file("pic.svg", "<svg xmlns='http://www.w3.org/2000/svg'/>", "image/svg+xml")
        ]
      })

    Map.merge(ctx, %{receipt: receipt, url: Frame.url(page(ctx, receipt), receipt["rev"])})
  end

  test "a top-level navigation to the frame URL is refused with 403", ctx do
    for headers <- [
          [{"sec-fetch-dest", "document"}, {"sec-fetch-mode", "navigate"}],
          [{"sec-fetch-dest", "document"}],
          [{"sec-fetch-dest", "embed"}, {"sec-fetch-mode", "navigate"}],
          [{"sec-fetch-dest", "object"}],
          [{"sec-fetch-dest", "empty"}, {"sec-fetch-mode", "navigate"}]
        ] do
      conn = frame_get(ctx.url, headers)
      assert conn.status == 403, inspect(headers)
      assert conn.resp_body =~ @refusal
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert hd(get_resp_header(conn, "content-security-policy")) =~ ~r/\Asandbox/
    end
  end

  test "any file opened top-level is refused, not only the entry", ctx do
    nav = [{"sec-fetch-dest", "document"}, {"sec-fetch-mode", "navigate"}]
    assert frame_get(sibling(ctx.url, "app.js"), nav).status == 403
    assert frame_get(sibling(ctx.url, "pic.svg"), nav).status == 403
  end

  test "the shell's frame and the page's own subresources are served", ctx do
    assert frame_get(ctx.url, [{"sec-fetch-dest", "iframe"}, {"sec-fetch-mode", "navigate"}]).status ==
             200

    assert frame_get(ctx.url, [{"sec-fetch-dest", "frame"}]).status == 200
    assert frame_get(sibling(ctx.url, "pic.svg"), [{"sec-fetch-dest", "image"}]).status == 200
    assert frame_get(sibling(ctx.url, "app.js"), [{"sec-fetch-dest", "script"}]).status == 200
  end

  describe "a browser that sends no Sec-Fetch-* headers" do
    test "a navigation from outside Barkpark is refused", ctx do
      for headers <- [
            [{"upgrade-insecure-requests", "1"}],
            [{"accept", "text/html,application/xhtml+xml,*/*;q=0.8"}],
            [{"accept", "text/html"}, {"referer", "https://evil.example/"}],
            [{"accept", "text/html"}, {"referer", "https://localhost.evil.example/"}]
          ] do
        conn = frame_get(ctx.url, headers)
        assert conn.status == 403, inspect(headers)
        assert conn.resp_body =~ @refusal
      end
    end

    test "the shell's frame (Studio referer) and plain subresources are served", ctx do
      studio = BarkparkWeb.Endpoint.url() <> "/"

      assert frame_get(ctx.url, [{"accept", "text/html"}, {"referer", studio}]).status == 200

      assert frame_get(sibling(ctx.url, "app.js"), [{"accept", "*/*"}]).status == 200
      assert frame_get(sibling(ctx.url, "pic.svg"), [{"accept", "image/*"}]).status == 200
    end
  end

  test "the opaque-origin fallback refuses a top-level open the same way", ctx do
    without_sandbox_host()
    url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
    assert String.starts_with?(url, "/a/")

    conn = frame_get(url, [{"sec-fetch-dest", "document"}, {"sec-fetch-mode", "navigate"}])
    assert conn.status == 403
    assert conn.resp_body =~ @refusal

    assert frame_get(url).status == 200
  end
end
