defmodule Barkpark.Plugins.Barkifact.HeadersTest do
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: these requests exercise Barkifact's sandbox host handler.
  @moduletag :requires_plugins

  import Barkpark.Plugins.Barkifact.WebHelpers

  alias Barkpark.Plugins.Barkifact.Frame

  setup do
    ctx = page_setup()

    receipt =
      publish(ctx, %{
        "entry" => "<h1>Hi</h1>",
        "files" => [
          text_file("app.js", "1", "text/javascript"),
          text_file("sw.js", "self.oninstall=1", "text/javascript"),
          text_file("service-worker.js", "1", "text/javascript"),
          text_file("data.json", "{}", "application/json"),
          binary_file("blob.bin", <<0, 1, 2, 3>>, "application/octet-stream"),
          binary_file("doc.pdf", "%PDF-1.4" <> <<0>>, "application/pdf"),
          text_file("page.xhtml", "<html/>", "application/xhtml+xml")
        ]
      })

    url = Frame.url(page(ctx, receipt), receipt["rev"])
    Map.merge(ctx, %{receipt: receipt, url: url})
  end

  test "the entry carries the strict CSP, sandbox first and never same-origin", ctx do
    conn = frame_get(ctx.url)
    assert conn.status == 200
    [first | rest] = directives = csp_directives(conn)

    assert first == "sandbox allow-scripts allow-popups allow-popups-to-escape-sandbox"
    refute Enum.any?(directives, &(&1 =~ "allow-same-origin"))

    for d <- [
          "default-src 'none'",
          "worker-src 'none'",
          "manifest-src 'none'",
          "frame-src 'none'",
          "child-src 'none'",
          "object-src 'none'",
          "form-action 'none'",
          "base-uri 'none'"
        ] do
      assert d in rest, "missing #{d}"
    end

    studio = BarkparkWeb.Endpoint.url()
    assert "frame-ancestors #{studio}" in rest

    # 'self' and the page's own files are the page's host and token only.
    own = Enum.find(rest, &String.starts_with?(&1, "connect-src "))
    assert own =~ ~r{\Aconnect-src https?://[a-z0-9]+\.media\.localhost(:\d+)?/t/[^/ ]+/\z}
  end

  test "every response is no-store, nosniff, isolated and cookie-free", ctx do
    for {path, headers} <- [
          {ctx.url, [{"sec-fetch-dest", "iframe"}]},
          {sibling(ctx.url, "app.js"), [{"sec-fetch-dest", "script"}]},
          {sibling(ctx.url, "missing.js"), [{"sec-fetch-dest", "script"}]},
          {sibling(ctx.url, "sw.js"), [{"sec-fetch-dest", "script"}]}
        ] do
      conn = frame_get(path, [{"cookie", "_barkpark_key=studio"} | headers])

      assert get_resp_header(conn, "cache-control") == ["no-store"], path
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"], path
      assert get_resp_header(conn, "referrer-policy") == ["no-referrer"], path
      assert get_resp_header(conn, "cross-origin-opener-policy") == ["same-origin"], path
      assert get_resp_header(conn, "set-cookie") == [], path
      assert get_resp_header(conn, "service-worker-allowed") == [], path
      assert [pp] = get_resp_header(conn, "permissions-policy")
      assert pp =~ "camera=()" and pp =~ "microphone=()"
      assert [csp] = get_resp_header(conn, "content-security-policy")
      assert csp =~ ~r/\Asandbox/
    end

    # The entry document vs the files it loads from its opaque origin.
    assert get_resp_header(frame_get(ctx.url), "cross-origin-resource-policy") == ["same-site"]
    js = frame_get(sibling(ctx.url, "app.js"), [{"sec-fetch-dest", "script"}])
    assert get_resp_header(js, "cross-origin-resource-policy") == ["cross-origin"]
    assert get_resp_header(js, "access-control-allow-origin") == ["*"]
    assert get_resp_header(frame_get(ctx.url), "access-control-allow-origin") == []
  end

  test "service workers are refused by header, destination and path", ctx do
    sub = [{"sec-fetch-dest", "script"}]

    assert frame_get(sibling(ctx.url, "sw.js"), sub).status == 403
    assert frame_get(sibling(ctx.url, "service-worker.js"), sub).status == 403

    assert frame_get(sibling(ctx.url, "app.js"), [{"service-worker", "script"} | sub]).status ==
             403

    for dest <- ~w(serviceworker sharedworker worker) do
      assert frame_get(sibling(ctx.url, "app.js"), [{"sec-fetch-dest", dest}]).status == 403
    end

    assert frame_get(sibling(ctx.url, "app.js"), sub).status == 200
  end

  test "only allow-listed content types are served", ctx do
    sub = [{"sec-fetch-dest", "empty"}, {"sec-fetch-mode", "cors"}]

    json = frame_get(sibling(ctx.url, "data.json"), sub)
    assert json.status == 200
    assert hd(get_resp_header(json, "content-type")) =~ "application/json"

    for refused <- ["blob.bin", "doc.pdf", "page.xhtml"] do
      conn = frame_get(sibling(ctx.url, refused), sub)
      assert conn.status == 415, refused
      assert get_resp_header(conn, "content-type") == ["text/plain; charset=utf-8"]
    end
  end

  describe "an error inside the frame" do
    # Errors carry a short fixed text, never page bytes. Inside the shell's
    # iframe Studio may frame them, so the viewer reads the text instead of
    # the browser's "refused to connect"; they still load nothing.
    @expired "This view expired. Reload the page to see it again."

    defp error_csp do
      "sandbox; default-src 'none'; base-uri 'none'; form-action 'none'; " <>
        "frame-ancestors #{BarkparkWeb.Endpoint.url()}"
    end

    test "an expired link shows its text, framable by Studio only", ctx do
      expired = aged_url(ctx.url, ctx, ctx.receipt, 3601)
      conn = frame_get(expired)

      assert conn.status == 403
      assert conn.resp_body == @expired
      assert get_resp_header(conn, "content-security-policy") == [error_csp()]
      assert get_resp_header(conn, "content-type") == ["text/plain; charset=utf-8"]
      assert get_resp_header(conn, "x-frame-options") == []
      assert get_resp_header(conn, "cache-control") == ["no-store"]

      # Within the hour the same claims are served.
      assert frame_get(aged_url(ctx.url, ctx, ctx.receipt, 3500)).status == 200
    end

    test "a missing version, a missing file and a refused type are framable too", ctx do
      sub = [{"sec-fetch-dest", "empty"}, {"sec-fetch-mode", "cors"}]

      for conn <- [
            frame_get(Frame.url(page(ctx, ctx.receipt), "no-such-rev")),
            frame_get(sibling(ctx.url, "missing.js"), sub),
            frame_get(sibling(ctx.url, "doc.pdf"), sub)
          ] do
        assert conn.status in [404, 415]
        assert get_resp_header(conn, "content-security-policy") == [error_csp()]
        refute conn.resp_body =~ "PDF"
      end
    end

    test "the opaque-origin fallback frames its errors the same way", ctx do
      without_sandbox_host()
      url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
      conn = frame_get(aged_url(url, ctx, ctx.receipt, 3601))

      assert conn.status == 403
      assert conn.resp_body == @expired
      assert get_resp_header(conn, "content-security-policy") == [error_csp()]
    end

    test "a top-level refusal is never framed", ctx do
      conn = frame_get(ctx.url, [{"sec-fetch-dest", "document"}, {"sec-fetch-mode", "navigate"}])
      assert conn.status == 403

      assert get_resp_header(conn, "content-security-policy") == [
               BarkparkWeb.Plugs.SandboxHost.floor_csp()
             ]
    end
  end

  test "the allow-list holds no type a browser runs script in besides HTML and SVG" do
    for type <- Frame.allowed_types(), type != "image/svg+xml" do
      refute type =~ ~r/xml|xhtml|pdf|octet-stream|x-shockwave|java-archive/, type
    end
  end
end
