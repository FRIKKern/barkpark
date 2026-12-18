defmodule BarkparkWeb.SearchSettingsWorkspaceScopeTest do
  @moduledoc """
  #23081 — search settings and reindex take a workspace scope like the content
  routes: `/w/:workspace_slug/p/:project_slug/v1/data/search/:dataset/settings`
  (GET/PUT) and `.../reindex` (POST).

  Before the fix these three routes existed only on the flat `/v1` tree, where
  the workspace comes from the token alone. Here two workspaces on one box share
  the dataset slug, each sets its own search settings through its own URL, and
  neither sees the other's row. Reindex through the scoped URL hands the engine
  the URL's workspace and project.

  On origin/main every scoped request below is a 404 (no route).
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures,
    only: [create_workspace!: 0, create_project!: 1, ensure_default_scope!: 0]

  alias Barkpark.Auth
  alias Barkpark.Search.{SurfaceConfig, SurfaceConfigs}
  alias Barkpark.Repo

  # The SAME dataset slug in both workspaces — the conflation vector.
  @ds "production"

  defmodule RecordingRetriever do
    @moduledoc false
    # Stands in for the Indx engine: records what the controller hands it.
    def reindex(scope, opts) do
      send(self(), {:reindex, scope, opts})
      {:ok, %{id: 4242}}
    end
  end

  setup do
    ensure_default_scope!()

    ws_a = create_workspace!()
    proj_a = create_project!(ws_a)
    ws_b = create_workspace!()
    proj_b = create_project!(ws_b)

    %{
      a: %{ws: ws_a, proj: proj_a, token: admin_token!(ws_a)},
      b: %{ws: ws_b, proj: proj_b, token: admin_token!(ws_b)}
    }
  end

  # `Auth.create_token/5` with a workspace id also seats the token as an
  # owner/admin member of that workspace.
  defp admin_token!(ws) do
    raw = "search-scope-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Auth.create_token(raw, "search scope admin", @ds, ["read", "write", "admin"], ws.id)

    raw
  end

  defp search_path(%{ws: ws, proj: proj}, tail),
    do: "/w/#{ws.slug}/p/#{proj.slug}/v1/data/search/#{@ds}/#{tail}"

  defp conn_for(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("content-type", "application/json")
  end

  test "two workspaces on one box keep separate search settings", %{a: a, b: b} do
    put_a =
      put(conn_for(a.token), search_path(a, "settings"), %{"zeroHitStrategy" => "typo_widen"})

    assert json_response(put_a, 200)["result"]["zero_hit_strategy"] == "typo_widen"

    put_b = put(conn_for(b.token), search_path(b, "settings"), %{"zeroHitStrategy" => "none"})
    assert json_response(put_b, 200)["result"]["zero_hit_strategy"] == "none"

    # Each workspace reads back its own value through its own URL.
    get_a = get(conn_for(a.token), search_path(a, "settings"))
    assert json_response(get_a, 200)["result"]["zero_hit_strategy"] == "typo_widen"

    get_b = get(conn_for(b.token), search_path(b, "settings"))
    assert json_response(get_b, 200)["result"]["zero_hit_strategy"] == "none"

    # One row per workspace, each stamped with the URL's workspace.
    for {side, strategy} <- [{a, "typo_widen"}, {b, "none"}] do
      row =
        Repo.get_by!(SurfaceConfig, workspace_id: side.ws.id, surface: "documents", scope: @ds)

      assert row.zero_hit_strategy == strategy
    end

    assert SurfaceConfigs.get("documents", @ds, a.ws.id)["zero_hit_strategy"] == "typo_widen"
    assert SurfaceConfigs.get("documents", @ds, b.ws.id)["zero_hit_strategy"] == "none"
  end

  test "a workspace's token cannot read or write another workspace's settings", %{a: a, b: b} do
    put_b = put(conn_for(b.token), search_path(b, "settings"), %{"zeroHitStrategy" => "none"})
    assert json_response(put_b, 200)

    cross_get = get(conn_for(a.token), search_path(b, "settings"))
    assert cross_get.status in [403, 404]

    cross_put =
      put(conn_for(a.token), search_path(b, "settings"), %{"zeroHitStrategy" => "drop_tokens"})

    assert cross_put.status in [403, 404]

    assert SurfaceConfigs.get("documents", @ds, b.ws.id)["zero_hit_strategy"] == "none"
    refute Repo.get_by(SurfaceConfig, workspace_id: a.ws.id, surface: "documents", scope: @ds)
  end

  describe "scoped reindex" do
    setup do
      prev = Application.get_env(:barkpark, :search_retrievers)
      Application.put_env(:barkpark, :search_retrievers, %{"indx" => RecordingRetriever})

      on_exit(fn ->
        if prev,
          do: Application.put_env(:barkpark, :search_retrievers, prev),
          else: Application.delete_env(:barkpark, :search_retrievers)
      end)
    end

    test "hands the engine the URL's workspace and project", %{a: a, b: b} do
      for side <- [a, b] do
        resp = post(conn_for(side.token), search_path(side, "reindex"), %{"types" => "post"})
        body = json_response(resp, 200)
        assert body["ok"] == true
        assert body["scope"] == @ds
        assert body["jobId"] == 4242

        assert_received {:reindex, @ds, opts}
        assert opts[:workspace_id] == side.ws.id
        assert opts[:project_id] == side.proj.id
        assert opts[:types] == ["post"]
      end
    end

    test "a workspace's token cannot reindex another workspace", %{a: a, b: b} do
      resp = post(conn_for(a.token), search_path(b, "reindex"))
      assert resp.status in [403, 404]
      refute_received {:reindex, _, _}
    end

    test "a read-only member token is refused by the write gate", %{a: a} do
      raw = "search-scope-read-#{System.unique_integer([:positive])}"
      {:ok, _} = Auth.create_token(raw, "search scope reader", @ds, ["read"], a.ws.id)

      resp = post(conn_for(raw), search_path(a, "reindex"))
      assert json_response(resp, 403)["error"]["code"] == "forbidden"
      refute_received {:reindex, _, _}
    end
  end
end
