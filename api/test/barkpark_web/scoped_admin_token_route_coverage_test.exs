defmodule BarkparkWeb.ScopedAdminTokenRouteCoverageTest do
  use ExUnit.Case, async: true

  alias BarkparkWeb.Router

  @scope "/w/:workspace_slug/p/:project_slug"
  @allowed MapSet.new([
             {:post, "/v1/schemas/:dataset"},
             {:delete, "/v1/schemas/:dataset/:name"},
             {:delete, "/v1/datasets/:dataset"},
             {:post, "/v1/datasets/:dataset/empty"},
             {:post, "/v1/data/doc/:dataset/:type/:doc_id/actions/:name"},
             {:get, "/v1/data/search/:dataset/insights"},
             {:get, "/v1/data/search/:dataset/synonyms"},
             {:post, "/v1/data/search/:dataset/synonyms"},
             {:delete, "/v1/data/search/:dataset/synonyms/:id"},
             {:get, "/v1/media/:dataset/search/insights"},
             {:get, "/v1/media/:dataset/search/synonyms"},
             {:post, "/v1/media/:dataset/search/synonyms"},
             {:delete, "/v1/media/:dataset/search/synonyms/:id"}
           ])

  test "each scoped admin route either permits content administration or refuses scoped admin tokens" do
    routes =
      Router.__routes__()
      |> Enum.filter(&(:scoped_admin in pipes(&1)))
      |> Enum.uniq_by(&{&1.verb, &1.path})

    {blocked, allowed} = Enum.split_with(routes, &(:scoped_roster_admin in pipes(&1)))
    assert blocked != []

    actual = MapSet.new(allowed, &{&1.verb, &1.path})
    expected = MapSet.new(@allowed, fn {verb, path} -> {verb, @scope <> path} end)

    assert actual == expected,
           "unclassified routes: #{inspect(MapSet.difference(actual, expected))}\n" <>
             "stale allowed routes: #{inspect(MapSet.difference(expected, actual))}"

    router = File.read!(Path.expand("../../lib/barkpark_web/router.ex", __DIR__))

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
