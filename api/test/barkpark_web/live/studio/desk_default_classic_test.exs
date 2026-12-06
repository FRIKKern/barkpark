defmodule BarkparkWeb.Studio.DeskDefaultClassicTest do
  @moduledoc """
  task-2d8eff3351880280 — with the workspace's `desk_default` on, the
  "Classic Studio" link is a way out that holds. It carries `?classic=1`,
  which the browser's session keeps (`Plugs.DeskClassic`), and while the
  choice is set an old-shape document link opens in the old Studio instead
  of going to the desk. "Try the new desk" (`?classic=0`) clears the choice.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.Studio.DeskDefault

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "ddc-#{n}", name: "Desk classic #{n}"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default Project"})
    {:ok, _ds} = Tenancy.create_dataset(proj, %{slug: @dataset, name: "production"})
    ws = ws |> Ecto.Changeset.change(settings: %{"desk_default" => true}) |> Repo.update!()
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

    id = "ddc-post-#{n}"

    {:ok, _} =
      Content.upsert_document(
        "post",
        %{"doc_id" => id, "title" => "A post", "content" => %{}},
        @dataset,
        Keyword.put(scope, :source, :api)
      )

    raw = "ddc-admin-" <> Ecto.UUID.generate()
    default_ws = Tenancy.get_default_workspace()

    {:ok, token} =
      Auth.create_token(raw, "ddc-admin", @dataset, ["read", "write", "admin"], default_ws.id)

    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "admin")
    admin = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    studio = "/w/#{ws.slug}/p/default/d/#{@dataset}/studio"

    {:ok,
     admin: admin, id: id, studio: studio, doc: "#{studio}/post/#{id}", desk: studio <> "/_desk"}
  end

  # Follow a link as the browser does: a page load, then the next request
  # carries the cookie it set.
  defp follow(conn, href), do: conn |> get(href) |> recycle()

  test "after Classic Studio, an admin opening a document stays in the old Studio", ctx do
    {:ok, desk, _html} = live(ctx.admin, ctx.desk)
    classic = desk |> element("#dk-help-menu a[data-desk-classic]") |> render()
    [href] = Regex.run(~r/href="([^"]+)"/, classic, capture: :all_but_first)
    assert href == ctx.studio <> "?classic=1"

    conn = follow(ctx.admin, href)
    assert {:ok, _view, _html} = live(conn, ctx.doc)

    # The old Studio rewrites this stale list path to its own canonical one;
    # it does not send it to the desk.
    assert {:error, {:live_redirect, %{to: to}}} =
             live(conn, "#{ctx.studio}/content/post/#{ctx.id}")

    assert to == ctx.doc
  end

  test "a document URL that carries ?classic=1 opens in the old Studio", ctx do
    assert {:ok, _view, _html} = live(ctx.admin, ctx.doc <> "?classic=1")
  end

  test "Try the new desk clears the choice: the next document link goes to the desk", ctx do
    conn = ctx.admin |> follow(ctx.studio <> "?classic=1") |> follow(ctx.desk <> "?classic=0")

    assert {:error, {:live_redirect, %{to: to}}} = live(conn, ctx.doc)
    assert to == "#{ctx.desk}/post;#{ctx.id}"
  end

  test "without the choice, a document link still goes to the desk", ctx do
    conn = follow(ctx.admin, ctx.studio <> "?classic=yes")

    assert {:error, {:live_redirect, %{to: to}}} = live(conn, ctx.doc)
    assert to == "#{ctx.desk}/post;#{ctx.id}"
  end

  test "the session choice: only 1 sets it, only 0 clears it", ctx do
    set = get(ctx.admin, ctx.studio <> "?classic=1")
    assert DeskDefault.classic?(get_session(set))

    kept = set |> recycle() |> get(ctx.studio <> "?lang=nb")
    assert DeskDefault.classic?(get_session(kept))

    cleared = kept |> recycle() |> get(ctx.studio <> "?classic=0")
    refute DeskDefault.classic?(get_session(cleared))
  end
end
