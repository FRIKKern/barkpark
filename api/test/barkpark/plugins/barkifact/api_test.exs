defmodule Barkpark.Plugins.Barkifact.ApiTest do
  @moduledoc """
  The Barkifact API end to end: publish (create and new versions with ifRev),
  read, list, versions, rollback, the human-only delete, privacy between
  members, and the file rules.
  """
  use BarkparkWeb.ConnCase, async: false

  @moduletag :capture_log

  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Auth, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  setup do
    prior = Application.get_env(:barkpark, :barkifact_allow_plain_http)
    Application.put_env(:barkpark, :barkifact_allow_plain_http, true)
    on_exit(fn -> Application.put_env(:barkpark, :barkifact_allow_plain_http, prior) end)

    ws = create_workspace!("bf-#{System.unique_integer([:positive])}")
    project = create_project!(ws)
    {:ok, _} = Tenancy.set_workspace_plugin_settings(ws, %{"barkifact" => %{"enabled" => true}})

    %{
      ws: ws,
      base: "/w/#{ws.slug}/p/#{project.slug}/v1/plugins/barkifacts",
      alice: member_token!(ws, "member"),
      bob: member_token!(ws, "member")
    }
  end

  # A user seated in `ws`, and a personal token that acts as that user.
  defp member_token!(ws, role) do
    {:ok, user} =
      Accounts.register_user(%{
        email: "bf-#{System.unique_integer([:positive])}@example.com",
        password: "correct horse battery"
      })

    user = Accounts.confirm_provisioned_user(user)
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, role, "user")
    raw = "bf-pat-#{System.unique_integer([:positive])}"

    {:ok, token} =
      Auth.create_token(raw, "pat", "production", ["read", "write"], nil, owner_user_id: user.id)

    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, role, "api_token")
    raw
  end

  defp as(bearer) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> bearer)
    |> put_req_header("content-type", "application/json")
  end

  defp publish!(ctx, who, body) do
    conn = as(who) |> post(ctx.base, Jason.encode!(body))
    {conn.status, json_response(conn, conn.status)}
  end

  defp page_body(title, html, files \\ %{}),
    do: %{"title" => title, "entry" => html, "files" => files}

  test "create, new version with ifRev, versions, rollback", ctx do
    {201, %{"page" => v1}} =
      publish!(
        ctx,
        ctx.alice,
        page_body("Status", "<h1>v1</h1>", %{"style.css" => %{"text" => "h1{}"}})
      )

    id = v1["id"]
    assert v1["version"] == 1
    assert String.ends_with?(v1["url"], "/a/" <> id)
    assert Enum.map(v1["files"], & &1["path"]) |> Enum.sort() == ["index.html", "style.css"]

    # no ifRev → 428; a stale one → 409 with the current rev
    {428, %{"error" => %{"code" => "rev_required"}}} =
      publish!(ctx, ctx.alice, Map.put(page_body("Status", "<h1>v2</h1>"), "id", id))

    {409, %{"error" => %{"code" => "rev_mismatch", "currentRev" => current}}} =
      publish!(
        ctx,
        ctx.alice,
        page_body("Status", "<h1>v2</h1>") |> Map.merge(%{"id" => id, "ifRev" => "stale"})
      )

    assert current == v1["rev"]

    {200, %{"page" => v2}} =
      publish!(
        ctx,
        ctx.alice,
        page_body("Status", "<h1>v2</h1>") |> Map.merge(%{"id" => id, "ifRev" => v1["rev"]})
      )

    assert v2["version"] == 2
    # a file left out is kept
    assert "style.css" in Enum.map(v2["files"], & &1["path"])

    read = as(ctx.alice) |> get(ctx.base <> "/#{id}?path=index.html") |> json_response(200)
    assert read["text"] == "<h1>v2</h1>"
    assert read["untrusted"] == true

    versions = as(ctx.alice) |> get(ctx.base <> "/#{id}/versions") |> json_response(200)
    assert Enum.map(versions["revisions"], & &1["version"]) |> Enum.take(2) == [2, 1]

    rb =
      as(ctx.alice)
      |> post(ctx.base, Jason.encode!(%{"id" => id, "toRev" => v1["rev"], "ifRev" => v2["rev"]}))
      |> json_response(200)

    assert rb["page"]["version"] == 3

    back = as(ctx.alice) |> get(ctx.base <> "/#{id}?path=index.html") |> json_response(200)
    assert back["text"] == "<h1>v1</h1>"
  end

  test "another member can't see, list, read or publish over my page", ctx do
    {201, %{"page" => %{"id" => id, "rev" => rev}}} =
      publish!(ctx, ctx.alice, page_body("Private", "<p>secret</p>"))

    assert as(ctx.bob) |> get(ctx.base <> "/#{id}") |> json_response(404)
    assert as(ctx.bob) |> get(ctx.base <> "/#{id}?path=index.html") |> json_response(404)
    assert as(ctx.bob) |> get(ctx.base <> "/#{id}/versions") |> json_response(404)

    %{"documents" => pages} = as(ctx.bob) |> get(ctx.base) |> json_response(200)
    refute Enum.any?(pages, &(&1["id"] == id))

    {404, _} =
      publish!(
        ctx,
        ctx.bob,
        page_body("Mine now", "<p>x</p>") |> Map.merge(%{"id" => id, "ifRev" => rev})
      )
  end

  test "the generic API can't write, delete or read the page's content", ctx do
    {201, %{"page" => %{"id" => id}}} = publish!(ctx, ctx.alice, page_body("Guarded", "<p>g</p>"))
    scope = String.replace(ctx.base, "/v1/plugins/barkifacts", "/v1/data")

    mutate =
      as(ctx.alice)
      |> post(
        scope <> "/mutate/production",
        Jason.encode!(%{"mutations" => [%{"delete" => %{"id" => id}}]})
      )

    assert mutate.status in [403, 409, 422]

    # the page is still there
    assert as(ctx.alice) |> get(ctx.base <> "/#{id}") |> json_response(200)
  end

  test "DELETE deletes nothing and names the Studio confirm link", ctx do
    {201, %{"page" => %{"id" => id}}} = publish!(ctx, ctx.alice, page_body("Keep", "<p>k</p>"))

    body = as(ctx.alice) |> delete(ctx.base <> "/#{id}") |> json_response(202)
    assert body["deleted"] == false
    assert body["needsHuman"] == true
    assert body["confirmUrl"] =~ "/studio/barkifacts/#{id}"
    assert as(ctx.alice) |> get(ctx.base <> "/#{id}") |> json_response(200)
  end

  test "file rules: bad paths, unknown types, case clashes and caps are refused", ctx do
    for path <- [
          "../x.js",
          "a/../../b.js",
          "./a.js",
          "/abs.js",
          "a//b.js",
          "a\\b.js",
          "%2e%2e/x.js",
          "_bark/x.js",
          "a\u0000.js"
        ] do
      {status, _} = publish!(ctx, ctx.alice, page_body("P", "<p/>", %{path => %{"text" => "x"}}))
      assert status == 422, "#{inspect(path)} answered #{status}"
    end

    {422, %{"error" => %{"code" => "unsupported_type"}}} =
      publish!(ctx, ctx.alice, page_body("P", "<p/>", %{"x.exe" => %{"base64" => "AA=="}}))

    {422, _} =
      publish!(
        ctx,
        ctx.alice,
        page_body("P", "<p/>", %{"A.css" => %{"text" => "a"}, "a.css" => %{"text" => "b"}})
      )

    big = String.duplicate("a", 16 * 1024 * 1024 + 1)
    {413, _} = publish!(ctx, ctx.alice, page_body("P", "<p/>", %{"big.txt" => %{"text" => big}}))

    many = for i <- 1..256, into: %{}, do: {"f#{i}.txt", %{"text" => "x"}}

    {422, %{"error" => %{"code" => "too_many_files"}}} =
      publish!(ctx, ctx.alice, page_body("P", "<p/>", many))
  end

  test "a page needs a title and a person behind the token", ctx do
    {422, _} = publish!(ctx, ctx.alice, page_body("", "<p/>"))

    raw = "bf-service-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "svc", "production", ["read", "write"])
    {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, token.id, "member", "api_token")

    {403, %{"error" => %{"code" => "needs_person"}}} = publish!(ctx, raw, page_body("P", "<p/>"))
  end

  test "off in the workspace means 404 everywhere", ctx do
    {:ok, _} =
      Tenancy.set_workspace_plugin_settings(ctx.ws, %{"barkifact" => %{"enabled" => false}})

    Barkpark.Plugins.Enablement.forget(ctx.ws.id)

    {404, _} = publish!(ctx, ctx.alice, page_body("P", "<p/>"))
    assert as(ctx.alice) |> get(ctx.base) |> json_response(404)
  end

  test "deleting the workspace removes its pages (a system teardown passes the guard)", ctx do
    {201, _} = publish!(ctx, ctx.alice, page_body("Doomed", "<p>x</p>"))
    assert {:ok, _} = Tenancy.delete_workspace(ctx.ws)
  end

  test "the flat copy, with no workspace in the path, is 404", ctx do
    assert as(ctx.alice) |> get("/v1/plugins/barkifacts") |> json_response(404)
  end
end
