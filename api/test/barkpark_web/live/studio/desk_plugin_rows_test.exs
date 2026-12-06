defmodule BarkparkWeb.Studio.DeskPluginRowsTest do
  @moduledoc """
  The desk draws the plugin rows the old Studio draws (owner 2026-12-06:
  the desk becomes the Studio people land on). A plugin list (Tickets,
  Tasks, Quiz, Forms) opens a list pane of its type; a plugin link (Media
  Library, Projects, Fleet, GitHub Sync) is a plain link to the plugin's
  page, the same href the old Studio's row has. With every plugin off the
  desk has no plugin row at all.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"

  setup %{conn: conn} do
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    ws_id = Tenancy.get_default_workspace().id
    raw = "desk-plugin-rows-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-plugin-rows", @dataset, ~w(read write admin), ws_id)
    studio = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     ws_id: ws_id,
     studio: studio,
     desk: studio <> "/_desk",
     n: System.unique_integer([:positive])}
  end

  defp ticket_schema! do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "ticket",
          "title" => "Ticket",
          "visibility" => "private",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )
  end

  defp hrefs(html, selector) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("href")
    |> Enum.sort()
  end

  # The row that names `title` in the pane `index`, followed: the path it patches to.
  defp follow_row(view, index, title) do
    view
    |> element(~s([data-pane-index="#{index}"] a[data-desk-row]), title)
    |> render_click()

    assert_patch(view)
  end

  # Plugins-off: needs the Tickets plugin to contribute its desk list.
  @tag :requires_plugins
  test "with Tickets on, the desk has a Tickets row that opens its documents", c do
    {:ok, _} =
      Tenancy.set_workspace_plugin_settings(c.ws_id, %{"tickets" => %{"enabled" => true}})

    ticket_schema!()

    {:ok, _} =
      Content.create_document(
        "ticket",
        %{"doc_id" => "dpr-ticket-#{c.n}", "title" => "Printer is on fire"},
        @dataset
      )

    {:ok, view, _html} = live(c.conn, c.desk)

    # As the old Studio: Plugins, then the plugin's own group, then its list.
    follow_row(view, 0, "Plugins")
    follow_row(view, 1, "Tickets")
    path = follow_row(view, 2, "Tickets")
    assert path =~ c.desk <> "/plugins;plugin-grp-tickets;plugin-doclist-"
    render_async(view)

    assert has_element?(
             view,
             ~s([data-testid="pane-item"][data-desk-opens="doc"]),
             "Printer is on fire"
           )
  end

  # Plugins-off: needs plugin links (Tasks' Projects and Fleet) on the root.
  @tag :requires_plugins
  test "the desk root has the old Studio root's plugin links, with the same hrefs", c do
    {:ok, _old, old_html} = live(c.conn, c.studio)
    {:ok, _desk, desk_html} = live(c.conn, c.desk)

    # The old Studio's root pane is `#pane-structure`; the desk's is pane 0.
    old = hrefs(old_html, ~s(#pane-structure a.nav-plugin-entry))
    assert old != [], "the old Studio's root shows no plugin link: nothing is compared"
    assert hrefs(desk_html, ~s([data-pane-index="0"] a[data-desk-plugin-link])) == old
  end

  test "with every plugin off, the desk has no plugin row", c do
    off =
      for %{name: name} <- Barkpark.Plugins.Registry.all(),
          into: %{},
          do: {name, %{"enabled" => false}}

    {:ok, _} = Tenancy.set_workspace_plugin_settings(c.ws_id, off)
    ticket_schema!()

    {:ok, view, html} = live(c.conn, c.desk)

    refute html =~ "data-desk-plugin-link"
    refute has_element?(view, ~s([data-pane-index="0"] a[data-desk-row]), "Plugins")
    refute has_element?(view, ~s([data-pane-index="0"] a[data-desk-row]), "Tickets")
  end
end
