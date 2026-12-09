defmodule BarkparkWeb.Studio.DeskDefaultDocRedirectTest do
  @moduledoc """
  task-ff162f76d0116ae5 — with the workspace's `desk_default` on, an admin
  opening an old-shape document URL (`…/studio/<type>/<id>`,
  `…/studio/<list>/<type>/<id>`, `…/studio/open/<type>/<id>`) is sent to the
  same document on the desk (`…/studio/_desk/<type>;<id>`), query kept. With
  the setting off, the old Studio opens it as before.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.Studio.StudioLive.Paths

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "ddr-#{n}", name: "Desk redirect #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default Project"})
    {:ok, _ds} = Tenancy.create_dataset(proj, %{slug: @dataset, name: "production"})
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "post",
          "title" => "Post",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset,
        scope
      )

    id = "ddr-post-#{n}"

    {:ok, _} =
      Content.upsert_document(
        "post",
        %{"doc_id" => id, "title" => "A post", "content" => %{}},
        @dataset,
        Keyword.put(scope, :source, :api)
      )

    studio = "/w/#{ws.slug}/p/default/d/#{@dataset}/studio"
    {:ok, conn: conn, ws: ws, n: n, id: id, studio: studio, desk: studio <> "/_desk"}
  end

  defp desk_default!(ws) do
    ws |> Ecto.Changeset.change(settings: %{"desk_default" => true}) |> Repo.update!()
  end

  defp seated(ctx, permissions, role) do
    raw = "ddr-#{role}-" <> Ecto.UUID.generate()
    default_ws = Tenancy.get_default_workspace()
    {:ok, token} = Auth.create_token(raw, "ddr-#{role}", @dataset, permissions, default_ws.id)
    {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, token.id, role)
    Plug.Test.init_test_session(ctx.conn, %{"api_token" => raw})
  end

  defp admin(ctx), do: seated(ctx, ["read", "write", "admin"], "admin")
  defp member(ctx), do: seated(ctx, ["read", "write"], "member")

  describe "desk_default on" do
    setup ctx, do: %{ws: desk_default!(ctx.ws)}

    test "an admin opening .../studio/post/<id> goes to .../_desk/post;<id>", ctx do
      assert {:error, {:live_redirect, %{to: to}}} =
               live(admin(ctx), "#{ctx.studio}/post/#{ctx.id}")

      assert to == "#{ctx.desk}/post;#{ctx.id}"
    end

    test "the query is kept as it came", ctx do
      assert {:error, {:live_redirect, %{to: to}}} =
               live(admin(ctx), "#{ctx.studio}/post/#{ctx.id}?b=2&a=1&a=3")

      assert to == "#{ctx.desk}/post;#{ctx.id}?b=2&a=1&a=3"
    end

    test "the list shape and the open shape go to the same desk document", ctx do
      for old <- ["content/post/#{ctx.id}", "open/post/#{ctx.id}"] do
        assert {:error, {:live_redirect, %{to: to}}} = live(admin(ctx), "#{ctx.studio}/#{old}")
        assert to == "#{ctx.desk}/post;#{ctx.id}"
      end
    end

    test "the desk opens the document it was sent to", ctx do
      conn = admin(ctx)
      {:error, {:live_redirect, %{to: to}}} = live(conn, "#{ctx.studio}/post/#{ctx.id}")
      {:ok, view, _html} = live(conn, to)
      render_async(view, 5_000)
      assert has_element?(view, ~s([data-pane-kind="doc"]))
    end

    test "the root, a list, a graph, and a path through no type stay in the old Studio", ctx do
      conn = admin(ctx)

      for path <- ["", "/post", "/graph/#{ctx.id}", "/nope/#{ctx.id}"] do
        result = live(conn, ctx.studio <> path)
        assert match?({:ok, _view, _html}, result), "redirected: #{path}"
      end
    end

    test "an editor and a viewer open the same document on Desk", ctx do
      for conn <- [member(ctx), seated(ctx, ["read"], "member")] do
        assert {:error, {:live_redirect, %{to: target}}} =
                 live(conn, "#{ctx.studio}/post/#{ctx.id}")

        assert target == "#{ctx.studio}/_desk/post;#{ctx.id}"
        assert {:ok, view, _html} = live(conn, target)
        assert render_async(view, 5_000) =~ "data-pane-editing"
      end
    end

    test "a move inside the old Studio stays there", ctx do
      {:ok, view, _html} = live(admin(ctx), ctx.studio)
      render_patch(view, "#{ctx.studio}/post/#{ctx.id}")
      assert_patched(view, "#{ctx.studio}/post/#{ctx.id}")
    end
  end

  test "desk_default off: an admin opens the document in the old Studio", ctx do
    assert {:ok, _view, _html} = live(admin(ctx), "#{ctx.studio}/post/#{ctx.id}")
  end

  describe "Paths.desk_doc_path/4" do
    test "the document shapes, and what is not one" do
      type? = &(&1 in ["post", "author"])
      p = "/w/a/p/b"

      assert Paths.desk_doc_path(p, ["post", "p1"], "production", type?) ==
               {:ok, "/w/a/p/b/d/production/studio/_desk/post;p1"}

      assert Paths.desk_doc_path(p, ["authors", "author", "a1"], "production", type?) ==
               {:ok, "/w/a/p/b/d/production/studio/_desk/author;a1"}

      assert Paths.desk_doc_path(p, ["open", "post", "p1"], "production", type?) ==
               {:ok, "/w/a/p/b/d/production/studio/_desk/post;p1"}

      for no <- [[], ["post"], ["plugins", "tickets"], ["graph", "p1"], ["graph", "post", "p1"]] do
        assert Paths.desk_doc_path(p, no, "production", type?) == :error, inspect(no)
      end

      for no <- [["post", "p1", "p1"], ["post", "a", "b", "c"]] do
        assert Paths.desk_doc_path(p, no, "production", type?) == :error, inspect(no)
      end
    end
  end
end
