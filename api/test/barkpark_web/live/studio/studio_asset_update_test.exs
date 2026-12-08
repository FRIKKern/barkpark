defmodule BarkparkWeb.Studio.AssetUpdateTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias BarkparkWeb.StaticAssets
  alias BarkparkWeb.Studio.{DeskDefault, DeskLive, StudioLive}
  alias Phoenix.LiveView.Socket

  @assets ~w(bp-rich-text-editor.js bp-rt-remote.js)
  @dataset "production"

  setup %{conn: conn} do
    {workspace, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "studio-asset-update-#{Ecto.UUID.generate()}"
    {:ok, _} = Auth.create_token(raw, "asset-update", @dataset, ["read", "admin"], workspace.id)

    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    {:ok, classic} = DeskDefault.put_classic(nil, workspace)

    %{
      conn: conn,
      classic_conn: put_session(conn, DeskDefault.classic_key(), classic),
      studio: "/w/#{workspace.slug}/p/#{project.slug}/d/#{@dataset}/studio"
    }
  end

  test "the initial HTML tracks both scripts at their current content hashes", %{
    classic_conn: conn,
    studio: studio
  } do
    html = conn |> get(studio) |> html_response(200)

    urls =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query("script[phx-track-static][src]")
      |> LazyHTML.attribute("src")

    for name <- @assets do
      assert StaticAssets.path(name) in urls
    end
  end

  for stale <- @assets do
    @stale stale

    test "LiveView detects an old #{@stale} hash", %{conn: conn} do
      socket = %Socket{
        endpoint: @endpoint,
        transport_pid: self(),
        private: %{connect_params: connect_params(conn, @stale)}
      }

      assert Phoenix.LiveView.static_changed?(socket)
    end

    for {surface, conn_key, suffix, module} <- [
          {"Classic Studio", :classic_conn, "", StudioLive},
          {"Desk", :conn, "/_desk", DeskLive}
        ] do
      @conn_key conn_key
      @suffix suffix
      @module module

      test "#{surface} offers to reload for an old #{@stale} hash", %{studio: studio} = context do
        conn = Map.fetch!(context, @conn_key)
        conn = put_connect_params(conn, connect_params(conn, @stale))
        {:ok, view, _html} = live(conn, studio <> @suffix)

        assert view.module == @module

        assert has_element?(
                 view,
                 "#studio-asset-update-status[role=status] #studio-asset-update",
                 "Studio has been updated"
               )

        assert has_element?(view, ~s(#studio-asset-update a[href=""]), "Reload")
      end
    end
  end

  test "current hashes leave the editing page alone", %{conn: conn, studio: studio} do
    conn = put_connect_params(conn, connect_params(conn))
    {:ok, view, _html} = live(conn, studio <> "/_desk")

    refute has_element?(view, "#studio-asset-update")
    refute has_element?(view, "#studio-asset-update-status")
  end

  defp connect_params(conn, stale \\ nil) do
    urls =
      Enum.map(@assets, fn name ->
        path =
          if name == stale do
            hash = StaticAssets.digest("previous release of #{name}")
            "/assets/v/#{hash}/#{name}"
          else
            StaticAssets.path(name)
          end

        Plug.Conn.request_url(conn) |> URI.merge(path) |> URI.to_string()
      end)

    %{"_track_static" => urls}
  end
end
