defmodule BarkparkWeb.Integration.V1MediaWorkspaceAdminLockTest do
  @moduledoc """
  #24159 — overriding another editor's checkout lock is a WORKSPACE admin
  power, for tokens as well as account sessions.

  Force-release (`V1.MediaController.admin?/1`) and editing metadata through
  the lock (`Media.Storage.Access.admin?/1`) read the token's GLOBAL `admin`
  permission. The membership rule says the role is the grant, whatever the
  token's global permissions (`Tenancy.Auth.create_membership/4`). So a
  global-admin token seated as `member` in workspace B could take another
  editor's lock in B, and a token seated `admin` in B without the global bit
  could not.

  Each case first proves the lock is held by someone else, so a 200 means an
  override and a 403/409 means a refusal.
  """
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: the media plugin owns mediaAsset, its processing and the media routes
  @moduletag :requires_plugins

  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Media, Tenancy}
  alias Barkpark.Plugins.Media.Assets

  @png_b64 "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNgAAIAAAUAAeImBZsAAAAASUVORK5CYII="
  @ds "production"

  setup do
    n = System.unique_integer([:positive])
    home = create_workspace!("lock-home-#{n}")
    ws_b = create_workspace!("lock-b-#{n}")
    proj = create_project!(ws_b, "lock-b-p-#{n}")
    ensure_default_scope!()

    # The lock holder: an ordinary editor homed in B.
    holder = "lock-holder-#{n}"
    {:ok, _} = Auth.create_token(holder, "holder", @ds, ["read", "write"], ws_b.id)

    # Global admin, but only a MEMBER of B.
    global_admin = "lock-global-admin-#{n}"

    {:ok, ga} =
      Auth.create_token(global_admin, "global-admin", @ds, ["read", "write", "admin"], home.id)

    {:ok, _} = Tenancy.Auth.create_membership(ws_b.id, ga.id, "member")

    # No global admin, but seated ADMIN of B.
    ws_admin = "lock-ws-admin-#{n}"
    {:ok, wa} = Auth.create_token(ws_admin, "ws-admin", @ds, ["read", "write"], home.id)
    {:ok, _} = Tenancy.Auth.create_membership(ws_b.id, wa.id, "admin")

    {:ok,
     ws: ws_b,
     proj: proj,
     holder: holder,
     global_admin: global_admin,
     ws_admin: ws_admin,
     global_admin_token: ga,
     ws_admin_token: wa}
  end

  defp as(conn, raw), do: put_req_header(conn, "authorization", "Bearer #{raw}")

  defp url_for(%{ws: ws, proj: proj}, suffix),
    do: "/w/#{ws.slug}/p/#{proj.slug}/v1/media/#{@ds}#{suffix}"

  defp png_upload do
    file = Path.join(System.tmp_dir!(), "lock-#{System.unique_integer([:positive])}.png")
    File.write!(file, Base.decode64!(@png_b64))
    on_exit(fn -> File.rm(file) end)
    %Plug.Upload{path: file, filename: "a.png", content_type: "image/png"}
  end

  # Upload and check out as the holder; return the asset id.
  defp held_asset!(conn, ctx) do
    up = conn |> as(ctx.holder) |> post(url_for(ctx, "/upload"), %{"file" => png_upload()})
    assert up.status in [200, 201], up.resp_body
    body = Jason.decode!(up.resp_body)
    id = body["result"]["id"]

    on_exit(fn ->
      if p = get_in(body, ["result", "path"]), do: File.rm(Path.join(Media.upload_dir(), p))
      Assets.delete_for_blob(id, @ds)
    end)

    held = conn |> as(ctx.holder) |> post(url_for(ctx, "/#{id}/checkout"))
    assert held.status == 200, held.resp_body
    assert lock(conn, ctx, id) == "holder"
    id
  end

  defp lock(conn, ctx, id) do
    conn
    |> as(ctx.holder)
    |> get(url_for(ctx, "/#{id}"))
    |> json_response(200)
    |> get_in(["result", "asset", "checkedOutBy"])
  end

  describe "a global-admin token seated as member in B" do
    test "the seat is real and the token is a global admin", ctx do
      assert Auth.has_permission?(ctx.global_admin_token, "admin")
      assert Tenancy.Auth.membership_role(ctx.global_admin_token, ctx.ws.id) == "member"
      refute Tenancy.Auth.workspace_admin?(ctx.global_admin_token, ctx.ws.id)
    end

    test "is REFUSED force-release of another editor's lock", %{conn: conn} = ctx do
      id = held_asset!(conn, ctx)

      refused = conn |> as(ctx.global_admin) |> post(url_for(ctx, "/#{id}/undo-checkout"))

      assert refused.status == 403,
             "a member-seated global-admin token released another editor's lock: " <>
               "#{refused.status} #{refused.resp_body}"

      assert lock(conn, ctx, id) == "holder"
    end

    test "is REFUSED a metadata edit through another editor's lock", %{conn: conn} = ctx do
      id = held_asset!(conn, ctx)

      refused =
        conn |> as(ctx.global_admin) |> patch(url_for(ctx, "/#{id}"), %{"title" => "Through"})

      assert refused.status in [403, 409],
             "a member-seated global-admin token edited through another editor's lock: " <>
               "#{refused.status} #{refused.resp_body}"
    end
  end

  describe "a token seated admin in B without the global admin permission" do
    test "the seat is real and the token is not a global admin", ctx do
      refute Auth.has_permission?(ctx.ws_admin_token, "admin")
      assert Tenancy.Auth.workspace_admin?(ctx.ws_admin_token, ctx.ws.id)
    end

    test "force-releases another editor's lock", %{conn: conn} = ctx do
      id = held_asset!(conn, ctx)

      released = conn |> as(ctx.ws_admin) |> post(url_for(ctx, "/#{id}/undo-checkout"))
      assert released.status == 200, released.resp_body
      assert lock(conn, ctx, id) in [nil, ""]
    end

    test "edits metadata through another editor's lock", %{conn: conn} = ctx do
      id = held_asset!(conn, ctx)

      edited = conn |> as(ctx.ws_admin) |> patch(url_for(ctx, "/#{id}"), %{"title" => "Through"})
      assert edited.status == 200, edited.resp_body
      assert lock(conn, ctx, id) == "holder"
    end
  end
end
