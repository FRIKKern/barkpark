defmodule BarkparkWeb.Studio.DeskSharedNavbarTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Repo, Tenancy}
  alias Barkpark.Plugins.Registry
  alias BarkparkWeb.Studio.Desk.Navbar
  alias BarkparkWeb.Studio.DeskDefault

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

  test "saved Classic Studio wins on sibling pages whether Desk is the workspace default or not",
       %{conn: conn, studio: studio, workspace: workspace} do
    for desk_default <- [false, true] do
      workspace
      |> Ecto.Changeset.change(
        settings: Map.put(workspace.settings, "desk_default", desk_default)
      )
      |> Repo.update!()

      res = get(conn, studio <> "?classic=1")
      assert redirected_to(res) == studio
      assert DeskDefault.classic?(get_session(res), workspace)

      classic_conn = recycle(res)
      {:ok, _media, html} = live(classic_conn, studio <> "/media")
      assert href_for(html, "Structure") == studio

      {:ok, classic, _html} = live(classic_conn, href_for(html, "Structure"))
      assert has_element?(classic, "#studio-bar [data-test-id=try-desk]")
    end
  end

  test "an explicit Desk visit keeps its Structure target through a sibling page",
       %{conn: conn, studio: studio} do
    desk = studio <> "/_desk"
    media = studio <> "/media"
    classic_conn = conn |> get(studio <> "?classic=1") |> recycle()
    {:ok, _desk, html} = live(classic_conn, desk)
    assert href_for(html, "Structure") == desk
    assert URI.parse(href_for(html, "Media")).path == media
    {:ok, _media, html} = live(classic_conn, href_for(html, "Media"))
    assert href_for(html, "Structure") == desk
  end

  test "a fresh Classic choice on Media clears the stale Desk return target",
       %{conn: conn, studio: studio, workspace: workspace} do
    media = studio <> "/media"
    res = get(conn, media <> "?structure=desk&classic=1&keep=a%20b")
    assert DeskDefault.classic?(get_session(res), workspace)

    target = redirected_to(res)
    {:ok, _media, html} = live(recycle(res), target)
    assert href_for(html, "Structure") == studio
    assert target == media <> "?keep=a%20b"
  end

  test "a fresh Classic choice on a Settings live patch takes precedence over the Desk return target",
       %{conn: conn, prefix: prefix, studio: studio} do
    settings = prefix <> "/studio/settings"
    {:ok, view, html} = live(conn, settings <> "?structure=desk")
    assert href_for(html, "Structure") == studio <> "/_desk"

    html = render_patch(view, settings <> "?structure=desk&classic=1")
    assert href_for(html, "Structure") == studio
  end

  for page <- ["settings", "chat"] do
    @tag :requires_plugins
    test "a Classic choice on #{page} is saved and the next sibling links to Classic",
         %{conn: conn, prefix: prefix, studio: studio, workspace: workspace} do
      enable_chat()

      workspace =
        workspace
        |> Ecto.Changeset.change(settings: Map.put(workspace.settings, "desk_default", true))
        |> Repo.update!()

      page = prefix <> "/studio/" <> unquote(page)
      res = get(conn, page <> "?keep=a%20b&structure=desk&classic=1&keep=c+d")

      assert redirected_to(res) == page <> "?keep=a%20b&keep=c+d"
      assert DeskDefault.classic?(get_session(res), workspace)

      classic_conn = recycle(res)
      {:ok, _view, html} = live(classic_conn, redirected_to(res))
      assert href_for(html, "Structure") == studio
      {:ok, _sibling, html} = live(classic_conn, studio <> "/media")
      assert href_for(html, "Structure") == studio

      res = get(classic_conn, page <> "?classic=0")
      assert redirected_to(res) == page
      refute DeskDefault.classic?(get_session(res), workspace)
    end
  end

  defp enable_chat do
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
  end

  @tag :requires_plugins
  test "the shared navbar keeps Published when visiting sibling routes and returning to Desk",
       %{conn: conn, prefix: prefix, studio: studio} do
    enable_chat()

    desk = studio <> "/_desk"
    {:ok, _view, desk_html} = live(conn, desk <> "?perspective=published")
    assert_nav(desk_html, "Structure", :published)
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
      assert_nav(direct_html, label, :published)

      href = href_for(desk_html, label)
      assert URI.parse(href).path == path

      {:ok, view, sibling_html} = live(conn, href)
      assert_nav(sibling_html, label, :published)
      assert labels(sibling_html) == expected

      refute has_element?(
               view,
               "[data-desk-search-open], #dk-perspective, [data-desk-tasks-open]"
             )

      refute has_element?(view, "#studio-bar .dk-new-doc-open, .dk-toasts")
      assert href_for(sibling_html, "Structure") == desk <> "?perspective=published"

      assert has_element?(
               view,
               ~s(.dk-nav a[aria-label="Vision"][href="#{desk}/_tools/vision?perspective=published"])
             )

      if label == "chat" do
        assert has_element?(
                 view,
                 ~s([data-test-id="return-to-scope"][href="#{desk}?perspective=published"])
               )

        html = view |> element("aside a[data-phx-link=patch]", "New") |> render_click()
        assert href_for(html, "Structure") == desk <> "?perspective=published"
      end

      {:ok, back, back_html} = live(conn, href_for(sibling_html, "Structure"))
      assert_nav(back_html, "Structure", :published)
      assert has_element?(back, ".perspective-label", "Published")
    end

    {:ok, classic, classic_html} = live(conn, studio)
    assert has_element?(classic, "#studio-bar [data-test-id=try-desk]")
    refute has_element?(classic, "#studio-bar .dk-nav, #dk-nav-more")
    assert labels(classic_html) == expected
  end

  @tag :requires_plugins
  test "Projects opens the instance-wide board in both perspectives and keeps the Desk return", %{
    conn: conn,
    prefix: prefix,
    project: project
  } do
    {:ok, _} = Tenancy.create_dataset(project, %{slug: "review", name: "Review"})
    desk = prefix <> "/d/review/studio/_desk"

    for query <- ["?perspective=published", ""] do
      target = desk <> query
      {:ok, _desk, html} = live(conn, target)

      projects = href_for(html, "Projects")
      assert URI.parse(projects).path == "/admin/projects"

      {:ok, board, html} = live(conn, projects)
      assert return_href(html) == target

      html = render_click(board, "clear-filters", %{})
      assert return_href(html) == target

      [list_path] =
        html
        |> LazyHTML.from_document()
        |> LazyHTML.query("[data-role=list-link]")
        |> LazyHTML.attribute("href")

      assert URI.parse(list_path).path == "/admin/projects/list"
      {:ok, list, html} = live(conn, list_path)
      assert return_href(html) == target

      html = render_click(list, "toggle-no-parent", %{})
      assert return_href(html) == target
    end
  end

  for action <- ["filter", "clear", "actor"] do
    test "Activity #{action} preserves the Published return to Desk with desk_default off",
         %{conn: conn, studio: studio, workspace: workspace} do
      refute DeskDefault.on?(workspace)
      desk = studio <> "/_desk?perspective=published"
      {:ok, _desk, html} = live(conn, desk)
      activity = href_for(html, "Activity")
      actor = Ecto.UUID.generate()

      start = if unquote(action) == "clear", do: activity <> "&category=token", else: activity
      {:ok, view, _html} = live(conn, start)

      {html, filter} =
        case unquote(action) do
          "filter" ->
            {view |> form("#audit-filter", filter: %{category: "token"}) |> render_submit(),
             %{"category" => "token"}}

          "clear" ->
            {view |> element("button", "Clear filters") |> render_click(), %{}}

          "actor" ->
            {render_click(view, "actor", %{"id" => actor}), %{"actor" => actor}}
        end

      assert query(assert_patch(view)) ==
               Map.merge(filter, %{"perspective" => "published", "structure" => "desk"})

      assert href_for(html, "Structure") == desk
      {:ok, back, _html} = live(conn, href_for(html, "Structure"))
      assert has_element?(back, ".perspective-label", "Published")
    end
  end

  @tag :requires_plugins
  test "Chat returns through Settings to the Published Desk in review with desk_default off",
       %{conn: conn, prefix: prefix, project: project, workspace: workspace} do
    enable_chat()
    refute DeskDefault.on?(workspace)
    {:ok, _} = Tenancy.create_dataset(project, %{slug: "review", name: "Review"})
    desk = prefix <> "/d/review/studio/_desk?perspective=published"

    {:ok, _desk, html} = live(conn, desk)
    settings = href_for(html, "Settings")
    {:ok, _settings, html} = live(conn, settings)
    {:ok, chat, html} = live(conn, href_for(html, "chat"))
    assert return_href(html) == settings

    html = chat |> element("aside a[data-phx-link=patch]", "New") |> render_click()
    assert return_href(html) == settings

    {:ok, _settings, html} = live(conn, return_href(html))
    assert href_for(html, "Structure") == desk
    {:ok, back, _html} = live(conn, href_for(html, "Structure"))
    assert has_element?(back, ".perspective-label", "Published")
  end

  @tag :requires_plugins
  test "an unknown perspective renders Drafts and stays out of Desk and Chat links",
       %{conn: conn, prefix: prefix, studio: studio} do
    enable_chat()
    desk = studio <> "/_desk"
    {:ok, view, html} = live(conn, desk <> "?perspective=unknown")
    assert has_element?(view, ".perspective-label", "Drafts")
    refute Map.has_key?(query(href_for(html, "chat")), "perspective")
    refute Map.has_key?(query(href_for(html, "Activity")), "perspective")

    for path <- [prefix <> "/studio/chat", "/studio/chat"] do
      {:ok, chat, _html} = live(conn, path <> "?perspective=unknown")
      chat |> element("aside a[data-phx-link=patch]", "New") |> render_click()
      refute Map.has_key?(query(assert_patch(chat)), "perspective")
    end
  end

  @tag :requires_plugins
  test "flat Chat keeps only a published perspective in its return path", %{
    conn: conn,
    prefix: prefix,
    project: project
  } do
    enable_chat()
    {:ok, _} = Tenancy.create_dataset(project, %{slug: "review", name: "Review"})
    settings = prefix <> "/studio/settings"
    context = "dataset=review&structure=desk&keep=a%20b&keep=c+d"

    for {perspective, expected_query} <- [
          {"unknown", context},
          {"published", "perspective=published&" <> context}
        ] do
      return_to = settings <> "?perspective=#{perspective}&" <> context
      {:ok, chat, html} = live(conn, "/studio/chat?" <> URI.encode_query(return_to: return_to))

      chat |> element("aside a[data-phx-link=patch]", "New") |> render_click()
      patch = assert_patch(chat)
      assert URI.parse(patch).path == "/studio/chat"

      expected = settings <> "?" <> expected_query
      assert {return_href(html), query(patch)["return_to"]} == {expected, expected}
    end
  end

  test "project-level Settings links preserve a non-default Desk dataset",
       %{conn: conn, prefix: prefix, project: project} do
    {:ok, _} = Tenancy.create_dataset(project, %{slug: "review", name: "Review"})
    desk = prefix <> "/d/review/studio/_desk"

    {:ok, _desk, html} = live(conn, desk <> "?perspective=published")
    settings = href_for(html, "Settings")
    assert URI.parse(settings).path == prefix <> "/studio/settings"

    assert URI.decode_query(URI.parse(settings).query) == %{
             "dataset" => "review",
             "perspective" => "published",
             "structure" => "desk"
           }

    {:ok, _settings, html} = live(conn, settings)
    assert href_for(html, "Structure") == desk <> "?perspective=published"
    assert URI.parse(href_for(html, "Media")).path == prefix <> "/d/review/studio/media"
  end

  test "Connectors and Style links can return to the Published Desk in review",
       %{conn: conn, prefix: prefix, project: project} do
    {:ok, _} = Tenancy.create_dataset(project, %{slug: "review", name: "Review"})
    desk = prefix <> "/d/review/studio/_desk?perspective=published"
    {:ok, _desk, html} = live(conn, desk)

    connectors = href_for(html, "Connectors")
    {:ok, _connectors, html} = live(conn, connectors)
    assert href_for(html, "Structure") == desk

    {:ok, _style, html} = live(conn, href_for(html, "Style"))
    {:ok, _connectors, html} = live(conn, return_href(html))
    assert href_for(html, "Structure") == desk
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

  defp assert_nav(html, active, perspective) do
    doc = LazyHTML.from_document(html)

    [bar] = doc |> LazyHTML.query("nav#studio-bar.navbar") |> Enum.to_list()
    expected_perspective = if perspective == :published, do: ["published"], else: []
    assert LazyHTML.attribute(bar, "data-perspective") == expected_perspective

    assert Enum.empty?(
             LazyHTML.query(
               doc,
               "#studio-bar nav:not(#dk-drawer nav), #studio-bar [data-test-id=try-desk]"
             )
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

  defp query(href), do: URI.decode_query(URI.parse(href).query || "")

  defp return_href(html) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s([data-test-id="return-to-scope"]))
    |> LazyHTML.attribute("href")
    |> List.first()
  end
end
