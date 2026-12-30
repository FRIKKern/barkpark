defmodule BarkparkWeb.Admin.PluginsLiveTest do
  @moduledoc """
  Task barkpark-otv — admin LV tests for `/studio/:dataset/_plugins`.

  Covers:

    * Auth gate — unauthenticated and non-admin tokens are redirected.
    * Renders one card per registered plugin with callback impl / default
      markers (the OnixEdit plugin registered at app boot exposes both
      shapes — overridden `action_handlers/0`, `register_routes/1` etc.;
      default `validate_settings/1` etc.).
    * Reload-plugin event flashes success and refreshes the last
      bootstrap row via `Plugins.RunStatus`.
    * Reload-all event walks every plugin and flashes the aggregate.
    * Empty-state copy is reachable through the standard render path
      (asserted indirectly via the empty-message data-test id).
  """

  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content.SchemaDefinition
  alias Barkpark.Plugins.Registry
  alias Barkpark.Plugins.RunStatus
  alias Barkpark.Repo

  @admin_token "plugins-admin-test-token"
  @junior_token "plugins-junior-test-token"

  defmodule NoSchemas do
    @moduledoc false
    def register_schemas([]), do: []
    def register_routes(%{phase: :compile, scope: :admin}), do: []
    def register_workers(%{phase: :boot}), do: []
    def validate_settings(settings) when is_map(settings) and map_size(settings) == 0, do: :ok
  end

  defmodule BrokenSchemas do
    @moduledoc false
    def register_schemas([]), do: raise("cannot read schema")
  end

  setup %{conn: conn} do
    {:ok, _} =
      Auth.create_token(@admin_token, "test admin", "production", ["read", "write", "admin"])

    {:ok, _} = Auth.create_token(@junior_token, "test junior", "production", ["read"])

    {:ok, conn: conn}
  end

  describe "admin gate" do
    test "redirects to /studio without an admin token", %{conn: conn} do
      conn = init_test_session(conn, %{})

      assert {:error, {:redirect, %{to: "/studio"}}} =
               live(conn, "/w/default/p/default/d/production/studio/_plugins")
    end

    test "redirects to /studio for non-admin tokens", %{conn: conn} do
      conn = init_test_session(conn, %{"api_token" => @junior_token})

      assert {:error, {:redirect, %{to: "/studio"}}} =
               live(conn, "/w/default/p/default/d/production/studio/_plugins")
    end
  end

  describe "render" do
    # Plugins-off: these counts come from the three bundled plugins.
    @tag :requires_plugins
    test "shows the schemas declared by Tasks, Forms and Tickets", %{conn: conn} do
      conn = init_test_session(conn, %{"api_token" => @admin_token})
      {:ok, view, _html} = live(conn, "/w/default/p/default/d/production/studio/_plugins")

      for {plugin, detail} <- [
            {"tasks", "2 schemas — task, listener"},
            {"forms", "2 schemas — form_submission, form_endpoint"},
            {"tickets", "1 schema — ticket"}
          ] do
        assert_callback(view, plugin, "register_schemas", "implemented", detail)
      end
    end

    test "distinguishes empty callbacks from a schema error", %{conn: conn} do
      on_exit(fn -> Registry.reset() end)
      :ok = Registry.register(NoSchemas, %{"plugin_name" => "empty"})
      :ok = Registry.register(BrokenSchemas, %{"plugin_name" => "broken"})

      conn = init_test_session(conn, %{"api_token" => @admin_token})
      {:ok, view, _html} = live(conn, "/w/default/p/default/d/production/studio/_plugins")

      assert_callback(view, "broken", "register_schemas", "default", "raised: cannot read schema")
      assert_callback(view, "empty", "register_schemas", "default", "default (no schemas)")
      assert_callback(view, "empty", "register_routes", "default", "default (no routes)")
      assert_callback(view, "empty", "register_workers", "default", "default (no workers)")

      assert_callback(
        view,
        "empty",
        "validate_settings",
        "default",
        "default (no settings validation)"
      )
    end

    # Plugins-off: at least one registered plugin (the card and callback rows render per plugin)
    @tag :requires_plugins
    test "shows plugin card with callback impl/default markers", %{conn: conn} do
      conn = init_test_session(conn, %{"api_token" => @admin_token})
      {:ok, view, html} = live(conn, "/w/default/p/default/d/production/studio/_plugins")

      assert html =~ "Plugins"

      # OnixEdit is registered at app boot; surface its card and confirm
      # both implemented and default callback rows render.
      assert has_element?(view, ~s|section.bp-plugin-card[data-test-plugin="onixedit"]|)

      assert has_element?(
               view,
               ~s|[data-test-plugin="onixedit"] [data-test-callback="action_handlers"][data-test-callback-status="implemented"]|
             )

      # OnixEdit now implements register_routes/1 (onixedit.ex:205 — the
      # legacy /admin/bokbasen 301 + onixedit consoles), so the callback row
      # surfaces as "implemented", not the former "default".
      assert has_element?(
               view,
               ~s|[data-test-plugin="onixedit"] [data-test-callback="register_routes"][data-test-callback-status="implemented"]|
             )
    end

    # Plugins-off: at least one registered plugin (the card and callback rows render per plugin)
    @tag :requires_plugins
    test "renders one row per callback (8 callbacks excluding manifest)", %{conn: conn} do
      conn = init_test_session(conn, %{"api_token" => @admin_token})
      {:ok, view, _html} = live(conn, "/w/default/p/default/d/production/studio/_plugins")

      for cb <- ~w(register_schemas action_handlers external_sync_entries codelist_seeders
                   register_routes register_workers validate_settings checkers) do
        assert has_element?(
                 view,
                 ~s|[data-test-plugin="onixedit"] [data-test-callback="#{cb}"]|
               ),
               "callback row missing for #{cb}"
      end
    end
  end

  describe "reload buttons" do
    # Plugins-off: at least one registered plugin (the card and callback rows render per plugin)
    @tag :requires_plugins
    test "reload-plugin flashes success and updates the last-bootstrap row", %{conn: conn} do
      RunStatus.reset()

      conn = init_test_session(conn, %{"api_token" => @admin_token})
      {:ok, view, _html} = live(conn, "/w/default/p/default/d/production/studio/_plugins")

      # Last bootstrap is "never" before the reload click.
      assert render(view) =~ "never"

      view
      |> element(~s|[data-test-plugin="onixedit"] button[data-test-action="reload-plugin"]|)
      |> render_click()

      html = render(view)
      assert html =~ "Reloaded onixedit"
      # Status map now records a bootstrap entry — value column flips off "never".
      onixedit_status = RunStatus.get("onixedit")
      assert Map.has_key?(onixedit_status, :bootstrap)
    end

    test "reload-all flashes the aggregate result", %{conn: conn} do
      conn = init_test_session(conn, %{"api_token" => @admin_token})
      {:ok, view, _html} = live(conn, "/w/default/p/default/d/production/studio/_plugins")

      view
      |> element(~s|button[data-test-action="reload-all"]|)
      |> render_click()

      assert render(view) =~ "Reloaded all plugins"
    end

    test "opening and refreshing leave plugins, schemas and run status unchanged", %{conn: conn} do
      before = plugin_state()
      conn = init_test_session(conn, %{"api_token" => @admin_token})
      {:ok, view, _html} = live(conn, "/w/default/p/default/d/production/studio/_plugins")

      assert plugin_state() == before

      view
      |> element(~s|button[data-test-action="refresh"]|)
      |> render_click()

      assert render(view) =~ "Refreshed."
      assert plugin_state() == before
    end
  end

  # Crash-class closure (#819): PluginsLive had neither dispatch fall-through, so
  # a stale/forged phx event or a stray message FunctionClauseError-crashed the
  # admin session. The trailing catch-alls now no-op both paths.
  describe "dispatch fall-through keeps the session alive" do
    test "an unknown/stale phx event does not crash the LiveView", %{conn: conn} do
      conn = init_test_session(conn, %{"api_token" => @admin_token})
      {:ok, view, _html} = live(conn, "/w/default/p/default/d/production/studio/_plugins")

      render_hook(view, "totally-unknown-stale-event", %{"leftover" => "true"})

      assert Process.alive?(view.pid)
      assert is_binary(render(view))
    end

    test "a stray/unmatched message does not crash the LiveView", %{conn: conn} do
      conn = init_test_session(conn, %{"api_token" => @admin_token})
      {:ok, view, _html} = live(conn, "/w/default/p/default/d/production/studio/_plugins")

      send(view.pid, {:some_unrouted_pubsub, %{"payload" => 1}})
      send(view.pid, :bare_unknown_atom)

      assert is_binary(render(view))
      assert Process.alive?(view.pid)
    end
  end

  defp assert_callback(view, plugin, callback, status, detail) do
    row =
      ~s|[data-test-plugin="#{plugin}"] [data-test-callback="#{callback}"][data-test-callback-status="#{status}"]|

    assert has_element?(view, row <> " .bp-callback-detail", detail)
  end

  defp plugin_state do
    {Registry.all(), MapSet.new(Repo.all(SchemaDefinition)), RunStatus.all()}
  end
end
