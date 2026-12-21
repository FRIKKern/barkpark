defmodule Barkpark.Plugins.Barkifact.ShellTest do
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: these requests exercise Barkifact's `/a/:id` route.
  @moduletag :requires_plugins

  import Barkpark.Plugins.Barkifact.WebHelpers

  setup do
    ctx = page_setup()
    receipt = publish(ctx, %{"entry" => "<title>Quarterly <plan></title><h1>One</h1>"})
    Map.put(ctx, :receipt, receipt)
  end

  test "the owner sees the frame, the title bar and the version picker", ctx do
    conn = shell(ctx.receipt["id"], ctx.session)
    assert conn.status == 200
    assert hd(get_resp_header(conn, "content-type")) =~ "text/html"

    html = LazyHTML.from_document(conn.resp_body)
    assert text(html, "[data-test-id=barkifact-title]") == "Quarterly <plan>"
    refute conn.resp_body =~ "<plan>"
    assert text(html, "[data-test-id=barkifact-made-with]") =~ "Barkifact"

    frame = iframe(conn)
    assert frame["sandbox"] == "allow-scripts allow-popups allow-popups-to-escape-sandbox"
    assert frame["referrerpolicy"] == "origin"
    assert frame["allow"] == ""
    assert Map.has_key?(frame, "credentialless")
    assert frame["title"] == "Quarterly <plan>"

    uri = URI.parse(frame["src"])
    assert uri.host =~ ~r/\A[a-z0-9]+\.media\.localhost\z/
    assert frame_get(frame["src"]).resp_body =~ "<h1>One</h1>"
  end

  test "the version picker lists every published version and opens an older one", ctx do
    v1 = ctx.receipt
    v2 = update(ctx, v1, %{"entry" => "<h1>Two</h1>"})
    v3 = update(ctx, v2, %{"entry" => "<h1>Three</h1>"})

    conn = shell(v1["id"], ctx.session)
    options = options(conn)
    assert Enum.map(options, & &1.value) == [v3["rev"], v2["rev"], v1["rev"]]
    assert Enum.map(options, & &1.label) |> Enum.map(&hd(String.split(&1))) == ~w(v3 v2 v1)
    assert [%{value: selected}] = Enum.filter(options, & &1.selected)
    assert selected == v3["rev"]
    assert frame_get(iframe(conn)["src"]).resp_body =~ "<h1>Three</h1>"

    old = shell(v1["id"], ctx.session, "?v=" <> URI.encode_www_form(v1["rev"]))
    assert [%{value: selected}] = Enum.filter(options(old), & &1.selected)
    assert selected == v1["rev"]
    assert frame_get(iframe(old)["src"]).resp_body =~ "<h1>One</h1>"

    # An unknown version falls back to the current one.
    bogus = shell(v1["id"], ctx.session, "?v=nope")
    assert frame_get(iframe(bogus)["src"]).resp_body =~ "<h1>Three</h1>"
  end

  test "theme sync: the shell follows Studio's theme and tells the frame", ctx do
    conn = shell(ctx.receipt["id"], ctx.session)
    nonce = csp_nonce(conn)
    scripts = conn.resp_body |> LazyHTML.from_document() |> LazyHTML.query("script")

    assert Enum.count(scripts) >= 1
    for s <- scripts, do: assert(LazyHTML.attribute(s, "nonce") == [nonce])

    script = scripts |> Enum.map(&LazyHTML.text/1) |> Enum.join("\n")
    assert script =~ "barkpark_theme"
    assert script =~ "barkpark:theme"
    assert script =~ "postMessage"
    assert script =~ "prefers-color-scheme"
  end

  test "the shell carries its own strict headers", ctx do
    conn = shell(ctx.receipt["id"], ctx.session)
    directives = csp_directives(conn)

    assert "default-src 'none'" in directives
    assert "frame-ancestors 'none'" in directives
    assert "base-uri 'none'" in directives
    assert "object-src 'none'" in directives

    assert Enum.find(directives, &String.starts_with?(&1, "script-src ")) =~
             ~r/\Ascript-src 'nonce-[^']+'\z/

    src = iframe(conn)["src"]
    %URI{scheme: scheme, host: host} = URI.parse(src)
    frame_src = Enum.find(directives, &String.starts_with?(&1, "frame-src "))
    assert frame_src =~ "#{scheme}://#{host}"
    refute frame_src =~ "*"

    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert get_resp_header(conn, "x-frame-options") == ["DENY"]
    assert get_resp_header(conn, "referrer-policy") == ["same-origin"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(conn, "cross-origin-opener-policy") == ["same-origin"]
  end

  test "without a sandbox host the frame falls back to an opaque origin", ctx do
    without_sandbox_host()
    conn = shell(ctx.receipt["id"], ctx.session)
    frame = iframe(conn)

    refute frame["sandbox"] =~ "allow-same-origin"
    assert frame["src"] =~ ~r{\A/a/#{ctx.receipt["id"]}/frame/}

    assert Enum.find(csp_directives(conn), &String.starts_with?(&1, "frame-src ")) =~
             "/a/#{ctx.receipt["id"]}/frame/"

    assert frame_get(frame["src"]).resp_body =~ "<h1>One</h1>"
  end

  describe "who sees a page" do
    test "a signed-out browser is sent to sign in and back", ctx do
      conn = shell(ctx.receipt["id"], nil)

      assert redirected_to(conn, 302) ==
               "/login?return_to=" <> URI.encode_www_form("/a/" <> ctx.receipt["id"])
    end

    test "another member sees a private page as missing, a workspace page as a page", ctx do
      {_user, other} = member!(ctx.workspace, "member")
      assert shell(ctx.receipt["id"], other).status == 404

      shared = publish(ctx, %{"entry" => "<p>team</p>", "visibility" => "workspace"})
      assert shell(shared["id"], other).status == 200
    end

    test "a workspace admin sees every page", ctx do
      {_user, admin} = member!(ctx.workspace, "admin")
      assert shell(ctx.receipt["id"], admin).status == 200
    end

    test "someone outside the workspace, an unknown id or Barkifact off is 404", ctx do
      other_ws = Barkpark.TenancyFixtures.create_workspace!()
      {_user, outsider} = member!(other_ws, "owner")
      shared = publish(ctx, %{"entry" => "<p>team</p>", "visibility" => "workspace"})

      assert shell(shared["id"], outsider).status == 404
      assert shell("does-not-exist", ctx.session).status == 404
      assert shell("bad%00id", ctx.session).status == 404

      set_enabled!(ctx.workspace, false)
      conn = shell(ctx.receipt["id"], ctx.session)
      assert conn.status == 404
      assert get_resp_header(conn, "cache-control") == ["no-store"]
    end
  end

  defp text(html, selector),
    do: html |> LazyHTML.query(selector) |> LazyHTML.text() |> String.trim()

  defp options(conn) do
    conn.resp_body
    |> LazyHTML.from_document()
    |> LazyHTML.query("[data-test-id=barkifact-versions] option")
    |> Enum.map(fn option ->
      %{
        value: option |> LazyHTML.attribute("value") |> hd(),
        label: option |> LazyHTML.text() |> String.trim(),
        selected: LazyHTML.attribute(option, "selected") != []
      }
    end)
  end

  defp csp_nonce(conn) do
    [_, nonce] =
      Regex.run(
        ~r/script-src 'nonce-([^']+)'/,
        hd(get_resp_header(conn, "content-security-policy"))
      )

    nonce
  end
end
