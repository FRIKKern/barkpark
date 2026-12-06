defmodule BarkparkWeb.Studio.DeskDefaultEntryLinksTest do
  @moduledoc """
  task-b90877907cb44663 — the ways between the two Studios.

    * The old Studio's top bar shows an admin "Try the new desk"
      (`…/studio/_desk`); a member does not see it.
    * The desk's Help menu holds "Classic Studio" (`…/studio`).
    * With the workspace's `desk_default` on, an admin's Structure tab and
      the chrome's scope switch lead to the desk. With it off, they lead to
      the old Studio root as before.
  """
  use BarkparkWeb.ConnCase, async: false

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

  defp desk_default!(ws) do
    ws |> Ecto.Changeset.change(settings: %{"desk_default" => true}) |> Repo.update!()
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
    view
    |> element(~s(a[data-test-id="top-menu-tab"][aria-label="Structure"]))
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

    test "MediaLive as a member: the Structure tab opens the old Studio", ctx do
      {:ok, view, _html} = live(member(ctx), ctx.studio <> "/media")
      assert structure_href(view) == ctx.studio
    end

    test "a dataset switch from MediaLive lands an admin on the desk", ctx do
      {:ok, view, _html} = live(admin(ctx), ctx.studio <> "/media")

      assert {:error, {:live_redirect, %{to: to}}} =
               render_hook(view, "switch-dataset", %{"dataset" => @dataset})

      assert to == ctx.desk
    end
  end

  describe "desk_default off" do
    test "MediaLive as an admin: the Structure tab opens the old Studio", ctx do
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
end
