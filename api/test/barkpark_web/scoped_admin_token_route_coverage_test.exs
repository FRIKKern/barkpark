defmodule BarkparkWeb.ScopedAdminTokenRouteCoverageTest do
  # Reads the whole tree. The group starts when every test file is loaded, so the
  # 60 s clock does not run while this lane is still compiling them.
  use ExUnit.Case, async: true, group: :whole_tree

  alias BarkparkWeb.Router

  @api Path.expand("../..", __DIR__)
  @router "lib/barkpark_web/router.ex"
  @scope "/w/:workspace_slug/p/:project_slug"
  @allowed MapSet.new([
             {:post, "/v1/schemas/:dataset"},
             {:delete, "/v1/schemas/:dataset/:name"},
             {:get, "/v1/schemas/:dataset/:name/hook-runs"},
             {:post, "/v1/schemas/:dataset/:name/recompute"},
             {:delete, "/v1/datasets/:dataset"},
             {:post, "/v1/datasets/:dataset/empty"},
             {:get, "/v1/data/search/:dataset/settings"},
             {:put, "/v1/data/search/:dataset/settings"},
             {:get, "/v1/data/search/:dataset/insights"},
             {:get, "/v1/data/search/:dataset/synonyms"},
             {:post, "/v1/data/search/:dataset/synonyms"},
             {:delete, "/v1/data/search/:dataset/synonyms/:id"},
             {:get, "/v1/media/:dataset/search/insights"},
             {:get, "/v1/media/:dataset/search/synonyms"},
             {:post, "/v1/media/:dataset/search/synonyms"},
             {:delete, "/v1/media/:dataset/search/synonyms/:id"}
           ])

  test "only the allowlisted routes admit a workspace admin seat token" do
    routes = Router.__routes__() |> Enum.uniq_by(&{&1.verb, &1.path})

    on = fn pipe ->
      for r <- routes, pipe in pipes(r), into: MapSet.new(), do: {r.verb, r.path}
    end

    allowed = on.(:scoped_seat_admin)
    expected = MapSet.new(@allowed, fn {verb, path} -> {verb, @scope <> path} end)

    assert allowed == expected,
           "unclassified routes: #{inspect(MapSet.difference(allowed, expected))}\n" <>
             "stale allowed routes: #{inspect(MapSet.difference(expected, allowed))}"

    # #36377: RequireWorkspaceRole refuses a seat token unless it is given
    # `seat: :admit`, so every other route through it refuses by default.
    for pipe <- [:scoped_admin, :scoped_action_read, :require_chat_host_admin] do
      refused = on.(pipe)
      assert refused != MapSet.new(), "#{pipe} has no routes"
      assert MapSet.disjoint?(refused, allowed), "#{pipe} overlaps the allowlist"
    end

    router = Barkpark.RawFile.read!(Path.join(@api, @router))

    assert seat_admissions(@api) == [@router]

    assert router =~
             ~r/pipeline :scoped_seat_admin do\s+plug\(BarkparkWeb\.Plugs\.RequireToken\)\s+plug\(BarkparkWeb\.Plugs\.RequireWorkspaceRole, seat: :admit\)/

    assert router =~
             ~r/pipeline :scoped_roster_admin do\s+plug\(BarkparkWeb\.Plugs\.RefuseScopedAdminToken\)/
  end

  @tag :tmp_dir
  test "the source scan finds seat admission outside the router", %{tmp_dir: api} do
    paths = ["lib/extra_plug.ex", "priv/plugins/example/lib/nested/extra_plug.ex"]

    for path <- paths do
      file = Path.join(api, path)
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, "plug(BarkparkWeb.Plugs.RequireWorkspaceRole, seat: :admit)")
    end

    assert seat_admissions(api) == paths
  end

  defp seat_admissions(api) do
    for glob <- ["lib/**/*.ex", "priv/plugins/**/lib/**/*.ex"],
        file <- Barkpark.RawPath.wildcard(Path.join(api, glob)),
        relative = Path.relative_to(file, api),
        ast = Code.string_to_quoted!(Barkpark.RawFile.read!(file), file: relative),
        {:seat, :admit} <- Macro.prewalker(ast) do
      relative
    end
  end

  defp pipes(route) do
    case Phoenix.Router.route_info(
           Router,
           String.upcase(to_string(route.verb)),
           route.path,
           "localhost"
         ) do
      %{route: path, pipe_through: pipes} when path == route.path -> pipes
      _ -> []
    end
  end
end
