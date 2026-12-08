defmodule BarkparkWeb.Studio.DeskSharedNavbarTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Tenancy}
  alias Barkpark.Plugins.Registry
  alias BarkparkWeb.Studio.Desk.Navbar

  defmodule ToolExtension do
    def default_enabled?, do: false
    def structure_placement, do: :top_menu

    def top_menu_entries do
      [
        %{label: "Example tool", path: "/studio/example-tool", desk_tool?: true},
        %{label: "Example settings", path: "/studio/example-settings"}
      ]
    end
  end

  setup %{conn: conn} do
    {workspace, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-nav-" <> Ecto.UUID.generate()

    {:ok, _} =
      Auth.create_token(raw, "desk-nav", "production", ~w(read write admin), workspace.id)

    prefix = "/w/#{workspace.slug}/p/#{project.slug}"

    %{
      conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
      workspace: workspace,
      project: project,
      prefix: prefix,
      studio: prefix <> "/d/production/studio"
    }
  end

  @tag :requires_plugins
  test "Desk and the seven sibling routes share the navbar on direct loads and in both directions",
       %{conn: conn, prefix: prefix, studio: studio} do
    previous = Application.get_env(:barkpark, :claude_chat)
    demo = Application.fetch_env!(:barkpark, :public_demo_studio)
    Application.put_env(:barkpark, :claude_chat, enabled: true, command: {"cat", []})

    Application.put_env(:barkpark, :public_demo_studio, false)

    on_exit(fn ->
      Application.put_env(:barkpark, :public_demo_studio, demo)

      if previous,
        do: Application.put_env(:barkpark, :claude_chat, previous),
        else: Application.delete_env(:barkpark, :claude_chat)
    end)

    desk = studio <> "/_desk?perspective=published"
    {:ok, _view, desk_html} = live(conn, desk)
    assert_nav(desk_html, "Structure")
    expected = labels(desk_html)

    for {label, path} <- [
          {"Media", studio <> "/media"},
          {"API", studio <> "/api-tester"},
          {"Search", studio <> "/_search"},
          {"Settings", prefix <> "/studio/settings"},
          {"Webhooks", studio <> "/_webhooks"},
          {"Activity", studio <> "/_activity"},
          {"chat", prefix <> "/studio/chat"}
        ] do
      direct_html = conn |> get(path <> "?perspective=published") |> html_response(200)
      assert_nav(direct_html, label)

      href = href_for(desk_html, label)
      assert URI.parse(href).path == path
      assert URI.decode_query(URI.parse(href).query)["perspective"] == "published"

      {:ok, view, sibling_html} = live(conn, href)
      assert_nav(sibling_html, label)
      assert labels(sibling_html) == expected

      refute has_element?(
               view,
               "[data-desk-search-open], #dk-perspective, [data-desk-tasks-open]"
             )

      refute has_element?(view, "#studio-bar .dk-new-doc-open, .dk-toasts")
      assert href_for(sibling_html, "Structure") == desk

      {:ok, _back, back_html} = live(conn, href_for(sibling_html, "Structure"))
      assert_nav(back_html, "Structure")
    end

    {:ok, classic, classic_html} = live(conn, studio)
    assert has_element?(classic, "#studio-bar [data-test-id=try-desk]")
    refute has_element?(classic, "#studio-bar .dk-nav, #dk-nav-more")
    assert labels(classic_html) == expected
  end

  test "project-level Settings links preserve a non-default Desk dataset",
       %{conn: conn, prefix: prefix, project: project} do
    {:ok, _} = Tenancy.create_dataset(project, %{slug: "review", name: "Review"})
    desk = prefix <> "/d/review/studio/_desk?perspective=published"

    {:ok, _desk, html} = live(conn, desk)
    settings = href_for(html, "Settings")
    assert URI.parse(settings).path == prefix <> "/studio/settings"

    assert URI.decode_query(URI.parse(settings).query) == %{
             "dataset" => "review",
             "perspective" => "published"
           }

    {:ok, _settings, html} = live(conn, settings)
    assert href_for(html, "Structure") == desk
    assert URI.parse(href_for(html, "Media")).path == prefix <> "/d/review/studio/media"
  end

  test "Desk tools mount only in an enabled workspace while ordinary disabled tabs explain why",
       %{conn: conn, workspace: disabled, studio: studio, prefix: prefix} do
    Registry.reset()
    on_exit(fn -> Registry.reset() end)
    plugin = "desk-navbar-example"
    :ok = Registry.register(ToolExtension, %{"plugin_name" => plugin})

    enabled = Barkpark.TenancyFixtures.create_workspace!("desk-navbar-enabled")
    overrides = %{plugin => %{"enabled" => true}}
    {:ok, _} = Tenancy.set_workspace_plugin_settings(enabled.id, overrides)

    attrs = %{
      dataset: "production",
      admin?: true,
      desk_base: prefix <> "/d/production/studio/_desk"
    }

    html = render_component(&Navbar.tabs/1, Map.put(attrs, :workspace_id, disabled.id))
    refute html =~ "Example tool"
    refute html =~ "/studio/example-tool"

    [entry] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#dk-nav-more [data-test-id=top-menu-tab-disabled]")
      |> Enum.to_list()

    assert LazyHTML.attribute(entry, "role") == ["link"]
    assert LazyHTML.attribute(entry, "aria-disabled") == ["true"]
    assert LazyHTML.attribute(entry, "href") == []

    assert LazyHTML.attribute(entry, "title") == [
             "Example settings — Disabled in this workspace — enabled in #{enabled.name}"
           ]

    html = render_component(&Navbar.tabs/1, Map.put(attrs, :workspace_id, enabled.id))
    assert href_for(html, "Example tool") == "/studio/example-tool"

    legacy =
      render_component(&BarkparkWeb.StudioComponents.Nav.studio_tabs/1, %{
        dataset: "production",
        workspace_id: enabled.id
      })

    refute legacy =~ "Example tool"
    assert legacy =~ "Example settings"

    {:ok, view, _html} = live(conn, studio <> "/_desk")
    refute has_element?(view, "#dk-nav-more [data-desk-tool]")

    {:ok, _} = Tenancy.set_workspace_plugin_settings(disabled.id, overrides)
    {:ok, view, _html} = live(conn, studio <> "/media")

    assert has_element?(view, ~s(#dk-nav-more a[data-desk-tool][href="/studio/example-tool"]))
  end

  defp assert_nav(html, active) do
    doc = LazyHTML.from_document(html)

    assert Enum.count(LazyHTML.query(doc, "nav#studio-bar.navbar[data-perspective=published]")) ==
             1

    assert Enum.empty?(
             LazyHTML.query(doc, "#studio-bar nav, #studio-bar [data-test-id=try-desk]")
           )

    assert Enum.count(LazyHTML.query(doc, ".dk-nav > button[popovertarget=dk-nav-more]")) == 1

    assert text(LazyHTML.query(doc, ".dk-nav [data-test-id=top-menu-tab][aria-current=page]")) ==
             active

    copies = LazyHTML.query(doc, "#dk-nav-more[popover] .dk-nav-narrow")
    assert Enum.map(copies, &text/1) == ["Structure", "Vision", "Media", "API"]
  end

  defp labels(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("#studio-bar [data-test-id=top-menu-tab]")
    |> Enum.map(fn tab -> List.first(LazyHTML.attribute(tab, "aria-label")) || text(tab) end)
    |> Enum.sort()
  end

  defp href_for(html, label) do
    [tab] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(".dk-nav a:is([data-test-id=top-menu-tab], [data-desk-tool])")
      |> Enum.filter(&(text(&1) == label))

    [href] = LazyHTML.attribute(tab, "href")
    href
  end

  defp text(element), do: element |> LazyHTML.text() |> String.trim()
end
