defmodule Barkpark.Plugins.Barkifact.FrameTest do
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: these requests exercise Barkifact's sandbox host handler.
  @moduletag :requires_plugins

  import Barkpark.Plugins.Barkifact.WebHelpers

  alias Barkpark.Plugins.Barkifact.Frame

  setup do
    ctx = page_setup()

    receipt =
      publish(ctx, %{
        "entry" => "<title>Hello</title><h1>Hello</h1>",
        "files" => [
          text_file("app.js", "console.log(1)", "text/javascript"),
          text_file("style.css", "h1{color:red}", "text/css"),
          binary_file("img/dot.png", <<137, 80, 78, 71, 0, 255>>, "image/png")
        ]
      })

    Map.put(ctx, :receipt, receipt)
  end

  test "a frame URL names one page host under the sandbox host family", ctx do
    url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
    uri = URI.parse(url)

    label = Frame.label(ctx.dataset.id, ctx.receipt["id"])
    assert uri.host == label <> ".media.localhost"
    assert {:page, ^label} = BarkparkWeb.SandboxHost.match(uri.host)
    assert String.ends_with?(uri.path, "/index.html")
  end

  test "the page host serves the entry wrapped in the skeleton", ctx do
    conn = frame_get(Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"]))

    assert conn.status == 200
    assert conn.halted
    assert [type] = get_resp_header(conn, "content-type")
    assert type =~ "text/html"
    body = conn.resp_body
    assert body =~ ~r/\A<!doctype html>/
    assert body =~ ~s(<meta charset="utf-8">)
    assert body =~ ~s(<meta name="viewport")
    assert body =~ ~s(<link rel="stylesheet" href="_bark/barkui.css">)
    assert body =~ "<h1>Hello</h1>"
    assert body =~ "barkpark:theme"
  end

  test "a full document is served as written", ctx do
    html = "<!DOCTYPE html><html><head><title>Full</title></head><body>x</body></html>"
    receipt = publish(ctx, %{"entry" => html})
    conn = frame_get(Frame.url(page(ctx, receipt), receipt["rev"]))
    assert conn.status == 200
    assert conn.resp_body == html
  end

  test "the page's other files and the BarkUI sheet are served by exact path", ctx do
    url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
    sub = [{"sec-fetch-dest", "script"}, {"sec-fetch-mode", "cors"}]

    js = frame_get(sibling(url, "app.js"), sub)
    assert js.status == 200 and js.resp_body == "console.log(1)"
    assert hd(get_resp_header(js, "content-type")) =~ "text/javascript"

    css = frame_get(sibling(url, "style.css"), [{"sec-fetch-dest", "style"}])
    assert css.status == 200 and css.resp_body == "h1{color:red}"

    png = frame_get(sibling(url, "img/dot.png"), [{"sec-fetch-dest", "image"}])
    assert png.status == 200 and png.resp_body == <<137, 80, 78, 71, 0, 255>>
    assert get_resp_header(png, "content-type") == ["image/png"]

    sheet = frame_get(sibling(url, "_bark/barkui.css"), [{"sec-fetch-dest", "style"}])
    assert sheet.status == 200 and sheet.resp_body =~ "--bark-base-background"

    for missing <- ["nope.js", "img/../app.js", "IMG/dot.png", "img//dot.png"] do
      assert frame_get(sibling(url, missing), sub).status == 404, missing
    end
  end

  test "each URL serves the version it names, and only that version", ctx do
    v1 = ctx.receipt
    v2 = update(ctx, v1, %{"entry" => "<h1>Second</h1>"})

    assert frame_get(Frame.url(page(ctx, v1), v1["rev"])).resp_body =~ "<h1>Hello</h1>"
    assert frame_get(Frame.url(page(ctx, v2), v2["rev"])).resp_body =~ "<h1>Second</h1>"

    assert Frame.url(page(ctx, v1), "no-such-rev") |> frame_get() |> Map.get(:status) == 404
  end

  test "a bad, foreign or tampered token is refused", ctx do
    url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
    other = publish(ctx, %{"entry" => "<p>other</p>"})
    other_url = Frame.url(page(ctx, other), other["rev"])

    # The other page's token on this page's host.
    [_, other_token] = Regex.run(~r{/t/([^/]+)/}, other_url)
    swapped = Regex.replace(~r{/t/[^/]+/}, url, "/t/#{other_token}/")
    assert frame_get(swapped).status == 403

    assert frame_get(Regex.replace(~r{/t/[^/]+/}, url, "/t/garbage/")).status == 403
    assert frame_get(String.replace(url, "/t/", "/x/")).status == 404
  end

  test "a page in a workspace with Barkifact off, or a deleted page, is not served", ctx do
    url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
    set_enabled!(ctx.workspace, false)
    assert frame_get(url).status == 404

    set_enabled!(ctx.workspace, true)
    assert frame_get(url).status == 200

    assert confirm_delete(ctx, ctx.receipt, ctx.session) |> html_response(200) =~
             "Barkifact deleted"

    assert frame_get(url).status == 404
  end

  test "only GET and HEAD are answered", ctx do
    url = Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])
    uri = URI.parse(url)

    conn =
      build_conn()
      |> Map.put(:host, uri.host)
      |> put_req_header("sec-fetch-dest", "iframe")
      |> put_req_header("content-type", "text/plain")
      |> post(uri.path, "x")

    assert conn.status == 405
  end

  describe "the stored files[] shape" do
    test "an inline index.html in files[0] is served in full", ctx do
      content = stored(ctx, ctx.receipt).content
      refute Map.has_key?(content, "entry")

      assert [%{"path" => "index.html", "text" => "<title>Hello</title><h1>Hello</h1>"} | _] =
               content["files"]

      body = frame_get(Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"])).resp_body
      assert body =~ "<title>Hello</title><h1>Hello</h1>"
    end

    test "an index.html over 64 KB, kept in the blobstore, is served in full", ctx do
      html = "<!doctype html><h1>Big</h1>" <> String.duplicate("<p>x</p>", 9000)
      assert byte_size(html) > 65_536
      receipt = publish(ctx, %{"entry" => html})

      assert [%{"path" => "index.html", "assetRef" => ref} = index] =
               stored(ctx, receipt).content["files"]

      assert is_binary(ref) and not Map.has_key?(index, "text")

      conn = frame_get(Frame.url(page(ctx, receipt), receipt["rev"]))
      assert conn.status == 200
      assert conn.resp_body == html
    end

    test "a legacy document with only an entry is still served", ctx do
      doc = stored(ctx, ctx.receipt)

      legacy =
        doc.content |> Map.delete("files") |> Map.put("entry", "<h1>Legacy</h1>")

      doc |> Ecto.Changeset.change(content: legacy) |> Barkpark.Repo.update!()

      conn = frame_get(Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"]))
      assert conn.status == 200
      assert conn.resp_body =~ "<h1>Legacy</h1>"

      assert frame_get(sibling(Frame.url(page(ctx, ctx.receipt), ctx.receipt["rev"]), "app.js"), [
               {"sec-fetch-dest", "script"}
             ]).status == 404
    end
  end

  describe "the skeleton" do
    test "leaves a full document alone and can drop the sheet" do
      assert Frame.skeleton("<!doctype html><p>x</p>") == "<!doctype html><p>x</p>"
      assert Frame.skeleton("  <HTML><p>x</p></HTML>") == "  <HTML><p>x</p></HTML>"

      off = Frame.skeleton(~s(<meta name="bark:barkui" content="off"><p>x</p>))
      refute off =~ "_bark/barkui.css"
      assert off =~ "<!doctype html>"
    end
  end

  defp stored(ctx, receipt),
    do:
      Barkpark.Repo.get_by!(Barkpark.Content.Document,
        doc_id: receipt["id"],
        dataset_id: ctx.dataset.id
      )
end
