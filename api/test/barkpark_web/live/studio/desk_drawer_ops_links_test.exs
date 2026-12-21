defmodule BarkparkWeb.Studio.DeskDrawerOpsLinksTest do
  @moduledoc """
  #36036: the desk's drawer (`Desk.NavDrawer`) listed links to the `:ops`
  consoles (Projects, Fleet) for an account that administers a workspace
  other than Default. That account fails the `:ops` gate
  (`LiveAuth.ops_access?/2`), so a pick bounced with "Operator access
  required". No link on the desk page may lead to an ops-gated route for such
  a viewer; an ops viewer (an admin of the Default workspace) keeps them.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Accounts
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.LiveAuth

  # Plugins-off: the tasks plugin's Projects and Fleet consoles are the ops links
  @moduletag :requires_plugins

  @dataset "production"

  defp user_conn(conn, ws_id, label) do
    n = System.unique_integer([:positive])

    {:ok, user} =
      Accounts.register_user(%{
        email: "#{label}-#{n}@example.com",
        password: "correct-horse-battery"
      })

    {:ok, _} = TenancyAuth.create_membership(ws_id, user.id, "admin", "user")
    {:ok, raw} = Accounts.create_user_session_token(user)
    {user, Plug.Test.init_test_session(conn, %{"user_session" => raw})}
  end

  defp hrefs(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("a[href]")
    |> LazyHTML.attribute("href")
  end

  defp ops_hrefs(html),
    do: Enum.filter(hrefs(html), &LiveAuth.ops_gated_path?(URI.parse(&1).path))

  defp drawer_hrefs(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("#dk-drawer a[data-desk-drawer-pick]")
    |> LazyHTML.attribute("href")
  end

  test "an admin of another workspace sees no link to an ops console on the desk", %{conn: conn} do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "ddo-#{n}", name: "Drawer ops #{n}"})
    {:ok, proj} = Tenancy.create_project_with_dataset(ws, %{name: "Drawer ops"})
    {user, conn} = user_conn(conn, ws.id, "ddo-wsadmin")
    refute LiveAuth.ops_access?(nil, user)

    {:ok, view, html} = live(conn, "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk")

    # The drawer drew its tools, so an empty list below is not a page
    # without a drawer.
    assert drawer_hrefs(html) != []
    assert ops_hrefs(html) == []
    assert ops_hrefs(render(view)) == []
  end

  test "an ops viewer still sees the ops consoles in the desk drawer", %{conn: conn} do
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    {user, conn} = user_conn(conn, ws.id, "ddo-ops")
    assert LiveAuth.ops_access?(nil, user)

    {:ok, _view, html} = live(conn, "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk")

    # The same reading of the page finds the ops links for this viewer, so
    # the empty list in the test above is the gate at work, not a reader
    # that finds nothing.
    assert ops_hrefs(html) != []

    paths = html |> drawer_hrefs() |> Enum.map(&URI.parse(&1).path)
    assert "/admin/projects" in paths
    assert "/admin/fleet" in paths
  end
end
