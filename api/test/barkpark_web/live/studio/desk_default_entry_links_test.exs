defmodule BarkparkWeb.Studio.DeskDefaultEntryLinksTest do
  @moduledoc """
  task-b90877907cb44663 — the ways between the two Studios.

    * Workspace admins can try Desk from Classic Studio. With Desk enabled,
      editors and viewers can also use "Try the new desk" from Media.
    * The desk's Help menu holds "Classic Studio" (`…/studio`).
    * In the shared navbar, Structure follows an explicit Desk visit or the
      workspace's default for callers with a readable seat.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccountsFixtures, only: [register_user: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Repo, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "ddl-#{n}", name: "Desk links #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default Project"})
    {:ok, _ds} = Tenancy.create_dataset(proj, %{slug: @dataset, name: "production"})

    studio = "/w/#{ws.slug}/p/default/d/#{@dataset}/studio"
    {:ok, conn: conn, ws: ws, studio: studio, desk: studio <> "/_desk"}
  end

  defp desk_default!(ws, value \\ true) do
    ws
    |> Ecto.Changeset.change(settings: Map.put(ws.settings || %{}, "desk_default", value))
    |> Repo.update!()
  end

  defp seated(ctx, permissions, role) do
    raw = "ddl-#{role}-" <> Ecto.UUID.generate()
    default_ws = Tenancy.get_default_workspace()
    {:ok, token} = Auth.create_token(raw, "ddl-#{role}", @dataset, permissions, default_ws.id)
    {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, token.id, role)
    Plug.Test.init_test_session(ctx.conn, %{"api_token" => raw})
  end

  defp admin(ctx), do: seated(ctx, ["read", "write", "admin"], "admin")
  defp member(ctx), do: seated(ctx, ["read", "write"], "member")

  defp structure_href(view) do
    classic = ~s(a[data-test-id="top-menu-tab"][aria-label="Structure"])
    desk = ~s(.dk-nav > a[data-test-id="top-menu-tab"])

    tab =
      if has_element?(view, classic),
        do: element(view, classic),
        else: element(view, desk, "Structure")

    tab
    |> render()
    |> then(&Regex.run(~r/href="([^"]+)"/, &1, capture: :all_but_first))
    |> hd()
  end

  describe "desk_default on" do
    setup ctx, do: %{ws: desk_default!(ctx.ws)}

    test "MediaLive as an admin: the Structure tab opens the desk", ctx do
      {:ok, view, _html} = live(admin(ctx), ctx.studio <> "/media")
      assert structure_href(view) == ctx.desk
    end

    test "the old Studio as an admin: the Structure tab opens the desk", ctx do
      {:ok, view, _html} = live(admin(ctx), ctx.studio)
      assert structure_href(view) == ctx.desk
    end

    test "MediaLive as an editor or viewer: Structure and Try the new desk open Desk", ctx do
      for conn <- [member(ctx), seated(ctx, ["read"], "member")] do
        {:ok, view, _html} = live(conn, ctx.studio <> "/media")
        assert structure_href(view) == ctx.desk
        assert has_element?(view, ~s(a[data-test-id="try-desk"][href="#{ctx.desk}?classic=0"]))
        refute has_element?(view, ~s(button[phx-click="shares-open"]))
      end
    end

    test "a dataset switch from MediaLive lands an admin on the desk", ctx do
      {:ok, view, _html} = live(admin(ctx), ctx.studio <> "/media")

      assert {:error, {:live_redirect, %{to: to}}} =
               render_hook(view, "switch-dataset", %{"dataset" => @dataset})

      assert to == ctx.desk
    end
  end

  describe "desk_default off" do
    test "a viewer's explicit Desk visit keeps Structure in Desk", ctx do
      conn = seated(ctx, ["read"], "member")
      {:ok, desk, _html} = live(conn, ctx.desk)

      assert structure_href(desk) == ctx.desk
      assert has_element?(desk, ~s(#dk-drawer nav a[href="#{ctx.desk}"]), "Structure")
      refute has_element?(desk, ~s(button[phx-click="shares-open"]))

      {:ok, media, _html} = live(conn, ctx.studio <> "/media?structure=desk")
      assert structure_href(media) == ctx.desk
    end

    test "MediaLive as an admin: the Structure tab opens Classic Studio", ctx do
      {:ok, view, _html} = live(admin(ctx), ctx.studio <> "/media")
      assert structure_href(view) == ctx.studio
    end

    test "a dataset switch from MediaLive lands an admin on the old Studio", ctx do
      {:ok, view, _html} = live(admin(ctx), ctx.studio <> "/media")

      assert {:error, {:live_redirect, %{to: to}}} =
               render_hook(view, "switch-dataset", %{"dataset" => @dataset})

      assert to == ctx.studio
    end
  end

  test "the old Studio shows an admin a link to the desk, and a member none", ctx do
    {:ok, view, _html} = live(admin(ctx), ctx.studio)

    assert has_element?(
             view,
             ~s(a[data-test-id="try-desk"][href="#{ctx.desk}?classic=0"]),
             "Try the new desk"
           )

    {:ok, view, _html} = live(member(ctx), ctx.studio)
    refute has_element?(view, ~s(a[data-test-id="try-desk"]))
  end

  test "the desk's Help menu links back to the old Studio", ctx do
    {:ok, view, _html} = live(admin(ctx), ctx.desk)

    assert has_element?(
             view,
             ~s(#dk-help-menu a[data-desk-classic][href="#{ctx.studio}?classic=1"]),
             "Classic Studio"
           )

    refute has_element?(view, ~s(a[data-test-id="try-desk"]))
  end

  describe "flat pages (two workspaces, opposite desk_default flags)" do
    defp dual_admin_conn(ctx) do
      n = System.unique_integer([:positive])
      password = "correct-horse-battery"
      user = register_user("ddl-dual-#{n}@example.com", password)
      default_ws = Tenancy.get_default_workspace()
      {:ok, _} = TenancyAuth.create_membership(default_ws.id, user.id, "admin", "user")
      {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, user.id, "admin", "user")

      conn =
        post(ctx.conn, "/login/account", %{"email" => user.email, "password" => password})

      {recycle(conn), default_ws}
    end

    test "flat /studio/styleguide keeps bare /studio/:dataset so Default's flag cannot bypass a second workspace's off flag",
         ctx do
      {conn, default_ws} = dual_admin_conn(ctx)
      desk_default!(default_ws, true)
      desk_default!(ctx.ws, false)

      {:ok, view, _html} = live(conn, "/studio/styleguide")
      href = structure_href(view)
      assert href == "/studio/#{@dataset}"
      assert redirected_to(get(conn, href)) == ctx.studio
    end

    test "flat /studio/styleguide bare /studio/:dataset still opens the desk when the destination workspace has desk_default on",
         ctx do
      {conn, default_ws} = dual_admin_conn(ctx)
      desk_default!(default_ws, false)
      desk_default!(ctx.ws, true)

      {:ok, view, _html} = live(conn, "/studio/styleguide")
      href = structure_href(view)
      assert href == "/studio/#{@dataset}"
      assert redirected_to(get(conn, href)) == ctx.desk
    end

    test "default_top_menu_entries/5 never appends /_desk without a canonical scope prefix" do
      [structure | _] =
        BarkparkWeb.StudioComponents.Nav.default_top_menu_entries(
          @dataset,
          "",
          true,
          "/studio/styleguide",
          true
        )

      assert structure.path == "/studio/#{@dataset}"
    end
  end
end
