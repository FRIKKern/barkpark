defmodule Barkpark.Plugins.Barkifact.FrameTest do
  @moduledoc """
  The page server on the sandbox host and the shell at `/a/:id`: capability
  tokens, the frame-only rule, the CSP, and who may open the shell.
  """
  use BarkparkWeb.ConnCase, async: false

  @moduletag :capture_log

  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Auth, Tenancy}
  alias Barkpark.Content.CallerContext
  alias Barkpark.Plugins.Barkifact.{Pages, Web.Frame, Web.ShellController}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  setup do
    prior = Application.get_env(:barkpark, :barkifact_allow_plain_http)
    Application.put_env(:barkpark, :barkifact_allow_plain_http, true)
    on_exit(fn -> Application.put_env(:barkpark, :barkifact_allow_plain_http, prior) end)

    ws = create_workspace!("bff-#{System.unique_integer([:positive])}")
    project = create_project!(ws)
    {:ok, _} = Tenancy.set_workspace_plugin_settings(ws, %{"barkifact" => %{"enabled" => true}})

    owner = user!(ws, "member")
    other = user!(ws, "member")

    scope = [
      workspace_id: ws.id,
      project_id: project.id,
      caller_context:
        CallerContext.from_user(owner.user.id, roles: ["member"], load_grants: false)
    ]

    {:ok, doc} =
      Pages.create(scope, %{
        "title" => "Frame test",
        "entry" => "<p id=v>one</p>",
        "files" => %{"app.js" => %{"text" => "1"}, "pic.svg" => %{"text" => "<svg/>"}}
      })

    %{ws: ws, project: project, doc: doc, owner: owner, other: other, scope: scope}
  end

  defp user!(ws, role) do
    {:ok, user} =
      Accounts.register_user(%{
        email: "bff-#{System.unique_integer([:positive])}@example.com",
        password: "correct horse battery"
      })

    user = Accounts.confirm_provisioned_user(user)
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, role, "user")
    {:ok, session} = Accounts.create_user_session_token(user)
    %{user: user, session: session}
  end

  defp frame_get(url, dest \\ "iframe", extra \\ []) do
    %URI{host: host, path: path} = URI.parse(url)

    conn =
      scoped_conn()
      |> Map.put(:host, host)
      |> put_req_header("sec-fetch-dest", dest)

    conn = Enum.reduce(extra, conn, fn {k, v}, c -> put_req_header(c, k, v) end)
    get(conn, path)
  end

  defp swap_file(url, file), do: String.replace(url, ~r{/[^/]+$}, "/" <> file)

  test "the entry is served in the skeleton, sandboxed, never same-origin, no cookie", ctx do
    url = Frame.url(ctx.doc, ctx.doc.rev)
    conn = frame_get(url)

    assert conn.status == 200
    assert conn.resp_body =~ "<!doctype html>"
    assert conn.resp_body =~ ~s(<link rel="stylesheet" href="_bark/barkui.css">)
    assert conn.resp_body =~ "<p id=v>one</p>"
    [csp] = get_resp_header(conn, "content-security-policy")

    assert String.starts_with?(
             csp,
             "sandbox allow-scripts allow-popups allow-popups-to-escape-sandbox;"
           )

    refute csp =~ "allow-same-origin"
    assert csp =~ "connect-src 'self'"
    assert csp =~ "form-action 'none'"
    assert csp =~ "worker-src 'none'"
    assert get_resp_header(conn, "set-cookie") == []
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert [_] = get_resp_header(conn, "permissions-policy")
  end

  test "page code runs only in a frame: a top-level HTML or SVG load is refused", ctx do
    url = Frame.url(ctx.doc, ctx.doc.rev)

    assert frame_get(url, "document").status == 403
    assert frame_get(swap_file(url, "pic.svg"), "document").status == 403
    # an SVG loaded as an image runs no script, so it is served
    assert frame_get(swap_file(url, "pic.svg"), "image").status == 200
    # a script file loaded by the page is not scriptable-by-navigation
    assert frame_get(swap_file(url, "app.js"), "script").status == 200
  end

  test "the token is bound to the page, the version and the workspace", ctx do
    {:ok, other_doc} = Pages.create(ctx.scope, %{"title" => "Other", "entry" => "<p>2</p>"})
    good = Frame.url(ctx.doc, ctx.doc.rev)
    other = Frame.url(other_doc, other_doc.rev)

    # page B's token on page A's host
    %URI{path: other_path} = URI.parse(other)
    %URI{host: a_host} = URI.parse(good)

    conn =
      scoped_conn()
      |> Map.put(:host, a_host)
      |> put_req_header("sec-fetch-dest", "iframe")
      |> get(other_path)

    assert conn.status == 403

    # the right token on another version's path
    bad_rev = String.replace(good, "/v/#{ctx.doc.rev}/", "/v/#{other_doc.rev}/")
    assert frame_get(bad_rev).status == 403

    # garbage token
    assert frame_get(String.replace(good, ~r{/t/[^/]+/}, "/t/nope/")).status == 403
  end

  test "service workers, writes, unknown files and traversal are refused", ctx do
    url = Frame.url(ctx.doc, ctx.doc.rev)

    assert frame_get(url, "iframe", [{"service-worker", "script"}]).status == 403
    assert frame_get(swap_file(url, "missing.js"), "script").status == 404
    assert frame_get(String.replace(url, "index.html", "..%2F..%2Fx.js"), "script").status == 404

    %URI{host: host, path: path} = URI.parse(url)
    post = scoped_conn() |> Map.put(:host, host) |> post(path, "")
    assert post.status == 405
  end

  test "file bytes carry CORS * (the frame's origin is opaque); the entry does not", ctx do
    url = Frame.url(ctx.doc, ctx.doc.rev)

    assert get_resp_header(
             frame_get(swap_file(url, "app.js"), "script"),
             "access-control-allow-origin"
           ) == ["*"]

    assert get_resp_header(frame_get(url), "access-control-allow-origin") == []
  end

  test "a deleted page answers 410; Barkifact off answers 404", ctx do
    url = Frame.url(ctx.doc, ctx.doc.rev)
    {:ok, _} = Pages.delete(ctx.scope, ctx.doc.doc_id, ctx.doc.doc_id)
    assert frame_get(url).status == 410

    {:ok, doc2} = Pages.create(ctx.scope, %{"title" => "Two", "entry" => "<p>2</p>"})
    url2 = Frame.url(doc2, doc2.rev)

    {:ok, _} =
      Tenancy.set_workspace_plugin_settings(ctx.ws, %{"barkifact" => %{"enabled" => false}})

    Barkpark.Plugins.Enablement.forget(ctx.ws.id)
    assert frame_get(url2).status == 404
  end

  describe "the shell at /a/:id" do
    test "the owner sees the title bar and the sandboxed frame", ctx do
      conn =
        scoped_conn()
        |> init_test_session(%{"user_session" => ctx.owner.session})
        |> get("/a/" <> ctx.doc.doc_id)

      body = html_response(conn, 200)

      assert body =~ "Frame test"
      assert body =~ "Made with Barkifact, not by Barkpark"
      assert body =~ ~s(sandbox="#{ShellController.sandbox_attr()}")
      refute body =~ "allow-same-origin"
      [csp] = get_resp_header(conn, "content-security-policy")
      assert csp =~ "frame-src " <> Frame.frame_src()
      assert csp =~ "frame-ancestors 'self'"
    end

    test "another member gets 404; a signed-out browser goes to /login", ctx do
      conn =
        scoped_conn()
        |> init_test_session(%{"user_session" => ctx.other.session})
        |> get("/a/" <> ctx.doc.doc_id)

      assert conn.status == 404

      conn = scoped_conn() |> get("/a/" <> ctx.doc.doc_id)
      assert redirected_to(conn) =~ "/login?return_to="
    end

    test "a title is escaped, never HTML", ctx do
      {:ok, doc} =
        Pages.create(ctx.scope, %{"title" => "<script>alert(1)</script>", "entry" => "<p/>"})

      body =
        scoped_conn()
        |> init_test_session(%{"user_session" => ctx.owner.session})
        |> get("/a/" <> doc.doc_id)
        |> html_response(200)

      refute body =~ "<script>alert(1)</script>"
      assert body =~ "&lt;script&gt;"
    end
  end

  test "delete needs a person who typed the id; a token caller can't", ctx do
    assert {:error, :confirmation_mismatch} = Pages.delete(ctx.scope, ctx.doc.doc_id, "wrong")

    {:ok, tok} =
      Auth.create_token(
        "bff-tok-#{System.unique_integer([:positive])}",
        "t",
        "production",
        ["read", "write"],
        nil, owner_user_id: ctx.owner.user.id)

    token_scope =
      Keyword.put(
        ctx.scope,
        :caller_context,
        CallerContext.from_token(tok, workspace_id: ctx.ws.id)
      )

    assert {:error, :needs_human} = Pages.delete(token_scope, ctx.doc.doc_id, ctx.doc.doc_id)

    assert {:ok, _} = Pages.delete(ctx.scope, ctx.doc.doc_id, ctx.doc.doc_id)
    assert {:error, :not_found} = Pages.get(ctx.scope, ctx.doc.doc_id)
  end
end
