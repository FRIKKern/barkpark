defmodule BarkparkWeb.ReaderThemeEtagTest do
  @moduledoc """
  Both paper readers stamp the workspace theme into `<html data-bp-theme>`,
  and `PaperRevisionHeaders` keys that same theme in the reader's ETag. A
  browser that cached a reader before the workspace theme changed gets a 200
  with the new skin, not a 304 that keeps the old one; an unchanged theme
  still 304s.

  The flat door reads its workspace through `DefaultScopeCache`, which
  `config/test.exs` turns off. These tests turn it on at the production TTL
  (as `capabilities_no_db_test.exs` does), so the flat door runs with the cache
  it has in production.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Barkpark.TenancyFixtures

  alias Barkpark.{Content, Repo, Tenancy}
  alias Barkpark.Tenancy.{DefaultScopeCache, Workspace}

  @dataset "production"
  @theme "fjord"
  @other_theme "ember"
  @ttl_key :tenancy_default_scope_cache_ttl_ms

  setup do
    previous = Application.get_env(:barkpark, @ttl_key)

    on_exit(fn ->
      DefaultScopeCache.invalidate()

      case previous do
        nil -> Application.delete_env(:barkpark, @ttl_key)
        value -> Application.put_env(:barkpark, @ttl_key, value)
      end
    end)

    Application.put_env(:barkpark, @ttl_key, 60_000)
    DefaultScopeCache.invalidate()
    :ok
  end

  defp paper!(ws, project, slug) do
    {:ok, _paper} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          "slug" => slug,
          "dataset" => @dataset,
          "body_html" => "<h1>Themed Paper</h1><p>reader body</p>",
          "workspace_id" => ws.id,
          "project_id" => project.id
        })
      )

    :ok
  end

  defp set_theme!(ws, theme), do: {:ok, _} = Tenancy.set_workspace_theme(ws.id, theme)

  # A write that skips `Tenancy`, so nothing busts the cache: a script's
  # `Repo.update`, a `psql` session, another node.
  defp set_theme_past_tenancy!(ws, theme) do
    {1, _} =
      Repo.update_all(from(w in Workspace, where: w.id == ^ws.id),
        set: [settings: Map.put(Repo.reload!(ws).settings || %{}, "theme", theme)]
      )
  end

  defp stamped_theme(conn) do
    case Regex.run(~r/<html[^>]*\sdata-bp-theme="([^"]*)"/, html_response(conn, 200)) do
      [_, theme] -> theme
      nil -> nil
    end
  end

  defp etag(conn) do
    [etag] = get_resp_header(conn, "etag")
    etag
  end

  defp revisit(path, etag) do
    scoped_conn()
    |> put_req_header("if-none-match", etag)
    |> get(path)
  end

  describe "flat /papers/:slug (Default workspace, cache on)" do
    setup do
      {ws, project} = ensure_default_scope!()
      :ok = paper!(ws, project, "themed-flat")
      %{ws: ws, path: "/papers/themed-flat"}
    end

    test "stamps the Default workspace's theme", %{conn: conn, ws: ws, path: path} do
      set_theme!(ws, @theme)

      assert stamped_theme(get(conn, path)) == @theme
    end

    test "a theme change turns the old ETag into a 200 with the new theme; no change still 304s",
         %{conn: conn, ws: ws, path: path} do
      set_theme!(ws, @theme)
      first = get(conn, path)
      assert stamped_theme(first) == @theme
      old = etag(first)

      assert revisit(path, old).status == 304

      set_theme!(ws, @other_theme)
      after_change = revisit(path, old)

      assert stamped_theme(after_change) == @other_theme
      new = etag(after_change)
      refute new == old
      assert revisit(path, new).status == 304
    end

    test "a theme written past Tenancy shows once the cached seat goes, header and body together",
         %{conn: conn, ws: ws, path: path} do
      set_theme!(ws, @theme)
      old = etag(get(conn, path))

      # The cache still holds the seat: the body would paint the old theme,
      # so the old ETag is still the right answer.
      set_theme_past_tenancy!(ws, @other_theme)
      assert revisit(path, old).status == 304

      # What the 60 s TTL does in production.
      DefaultScopeCache.invalidate()
      after_expiry = revisit(path, old)

      assert stamped_theme(after_expiry) == @other_theme
      refute etag(after_expiry) == old
    end
  end

  describe "scoped /w/:ws/p/:project/papers/:slug (shared scope)" do
    setup do
      ws = create_workspace!()
      project = create_project!(ws)
      :ok = paper!(ws, project, "themed-scoped")
      Barkpark.SharingFixtures.plant_shares!("#{ws.slug}/#{project.slug}/#{@dataset}:papers:read")
      %{ws: ws, path: "/w/#{ws.slug}/p/#{project.slug}/papers/themed-scoped"}
    end

    test "stamps the paper's workspace theme", %{conn: conn, ws: ws, path: path} do
      set_theme!(ws, @theme)

      assert stamped_theme(get(conn, path)) == @theme
    end

    test "a theme change turns the old ETag into a 200 with the new theme; no change still 304s",
         %{conn: conn, ws: ws, path: path} do
      set_theme!(ws, @theme)
      first = get(conn, path)
      assert stamped_theme(first) == @theme
      old = etag(first)

      assert revisit(path, old).status == 304

      set_theme!(ws, @other_theme)
      after_change = revisit(path, old)

      assert stamped_theme(after_change) == @other_theme
      new = etag(after_change)
      refute new == old
      assert revisit(path, new).status == 304
    end
  end
end
