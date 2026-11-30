defmodule BarkparkWeb.Studio.DeskScopeSwitchTreeTest do
  @moduledoc """
  task-15bd2128c7dbcd2a (#29492 review): `DeskLive.desk/4` keeps its tree
  while the dataset matches, so a workspace switch on the same socket could
  keep the old workspace's tree.

  The navbar's switch (`Desk.ScopeSwitch`, `desk-scope-go`) redirects: the
  new workspace's desk is a new mount, which builds its own tree. Here it is
  driven as the page does, and the page it lands on draws only the new
  workspace's types. Both workspaces use the same dataset slug, so a tree
  kept by dataset would match.

  A live patch to the other workspace's desk URL (sent by hand; the navbar
  does not send one) stays on the same socket. The tree is keyed on the
  workspace and project too, so that patch draws the new workspace's types.
  A patch inside one workspace still keeps the tree: no schema read.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Content, Tenancy}

  @alpha "ALPHA-ONLY-TYPE"
  @beta "BETA-ONLY-TYPE"

  setup %{conn: conn} do
    email = "desk-switch-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: "correct-horse-battery"})

    [a, b] =
      for {name, title} <- [{"alpha", @alpha}, {"beta", @beta}] do
        ws = create_workspace!("desk-#{name}-#{System.unique_integer([:positive])}")
        proj = create_project!(ws, "default")
        {:ok, _} = Tenancy.get_or_create_dataset(proj, "production")
        {:ok, _} = Tenancy.Auth.create_membership(ws.id, user.id, "admin", "user")

        {:ok, _} =
          Content.upsert_schema(
            %{
              "name" => "#{name}_type",
              "title" => title,
              "visibility" => "private",
              "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
            },
            "production",
            workspace_id: ws.id,
            project_id: proj.id
          )

        ws
      end

    {:ok, raw} = Accounts.create_user_session_token(user)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"user_session" => raw}),
     a: a,
     b: b,
     desk: fn ws -> "/w/#{ws.slug}/p/default/d/production/studio/_desk" end}
  end

  defp desk_html(view), do: render_async(view, 5_000)

  test "the navbar switch to another workspace redirects; the desk there draws only its types",
       ctx do
    {:ok, view, _} = live(ctx.conn, ctx.desk.(ctx.a))
    html = desk_html(view)
    assert html =~ @alpha, "the desk did not draw workspace A's type: no test"
    refute html =~ @beta

    render_click(view, "desk-scope-load", %{})

    render_click(view, "desk-scope-go", %{
      "ws" => ctx.b.slug,
      "proj" => "default",
      "ds" => "production"
    })

    # A redirect, not a patch: the socket that held A's tree is left.
    {path, _flash} = assert_redirect(view, 2_000)
    assert path =~ "/w/#{ctx.b.slug}/p/default/d/production/studio/_desk"

    {:ok, view_b, _} = live(ctx.conn, path)
    html = desk_html(view_b)
    assert html =~ @beta
    refute html =~ @alpha, "the desk in B drew workspace A's type"
  end

  test "a live patch to another workspace's desk URL draws only that workspace's types", ctx do
    {:ok, view, _} = live(ctx.conn, ctx.desk.(ctx.a))
    assert desk_html(view) =~ @alpha, "the desk did not draw workspace A's type: no test"

    html = schema_reads(fn -> render_patch(view, ctx.desk.(ctx.b)) && desk_html(view) end)
    refute html =~ @alpha, "the desk in B kept workspace A's tree"
    assert html =~ @beta, "the patched desk did not draw workspace B's type"
    # The control below counts on this probe: a rebuild is seen here.
    assert_received :schema_read, "the probe saw no schema read on a rebuild"
  end

  test "a live patch inside one workspace keeps the tree: no schema read", ctx do
    {:ok, view, _} = live(ctx.conn, ctx.desk.(ctx.a))
    assert desk_html(view) =~ @alpha

    html =
      schema_reads(fn -> render_patch(view, ctx.desk.(ctx.a) <> "?q=1") && desk_html(view) end)

    assert html =~ @alpha
    refute_received :schema_read, "a same-scope patch rebuilt the tree"
  end

  # Runs `fun`; every schema read in the meantime sends `:schema_read` here.
  defp schema_reads(fun) do
    me = self()
    id = {__MODULE__, make_ref()}

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _, _, meta, _ ->
        # Not the schema table's version check (`EditorBuild.schema_version/2`):
        # one aggregate per click, that rebuilds nothing.
        if meta[:source] == "schema_definitions" and not (meta[:query] =~ "xmin"),
          do: send(me, :schema_read)
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(id)
    end
  end
end
