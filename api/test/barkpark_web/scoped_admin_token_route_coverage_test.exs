defmodule BarkparkWeb.ScopedAdminTokenRouteCoverageTest do
  use ExUnit.Case, async: true

  alias BarkparkWeb.Router

  @scope "/w/:workspace_slug/p/:project_slug"
  @allowed MapSet.new([
             {:post, "/v1/schemas/:dataset"},
             {:delete, "/v1/schemas/:dataset/:name"},
             {:delete, "/v1/datasets/:dataset"},
             {:post, "/v1/datasets/:dataset/empty"},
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

    router = File.read!(Path.expand("../../lib/barkpark_web/router.ex", __DIR__))

    assert [_] = Regex.scan(~r/seat: :admit/, router)

    assert router =~
             ~r/pipeline :scoped_seat_admin do\s+plug\(BarkparkWeb\.Plugs\.RequireToken\)\s+plug\(BarkparkWeb\.Plugs\.RequireWorkspaceRole, seat: :admit\)/

    assert router =~
             ~r/pipeline :scoped_roster_admin do\s+plug\(BarkparkWeb\.Plugs\.RefuseScopedAdminToken\)/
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
