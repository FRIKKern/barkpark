defmodule Barkpark.CoreBoundaryTest do
  @moduledoc """
  Plugin test 3: core never calls a plugin by name (docs/contracts/product-era.md,
  decision 0020). It answers two incidents: the Bulldocs routes mounted twice,
  and the Pulse and Quiz sockets wired into endpoint.ex by hand.

  The check is a ratchet. It measures three kinds of row and compares them with
  `test/support/core_boundary_baseline.tsv`:

    * `xref`: a core file under `lib/` has a compile, export or runtime edge in
      `mix xref graph` to a file in a plugin's tree.
    * `route`: a router route reaches a plugin's module without the kill-switch
      stamp `plugin_routes/1` puts on the routes it emits, so it was wired by hand.
    * `socket`: an endpoint socket whose module or path belongs to a plugin.

  A row that is not in the baseline fails and names the edge. A baseline row
  that is no longer found fails too, so the list is pruned as edges are cut.
  With `CORE_BOUNDARY_BASE=<git ref>` the baseline may not gain a row against
  that ref, so an edge cannot be allowed by adding it to the list.

  Who owns a file is `Barkpark.CoreBoundary`'s rule (test/support/core_boundary.ex).

  Excluded from the default `mix test`: it runs `mix xref graph`, and the PR
  gate's impacted-test selection would skip it on most PRs. Run it on purpose:

      CORE_BOUNDARY_BASE=origin/main mix test --only core_boundary test/barkpark/core_boundary_test.exs

  To print today's rows (to prune the baseline after a cut):

      CORE_BOUNDARY_PRINT=1 mix test --only core_boundary test/barkpark/core_boundary_test.exs
  """

  use ExUnit.Case, async: false

  alias Barkpark.CoreBoundary

  @moduletag :core_boundary

  describe "the live tree" do
    test "core names a plugin only where the baseline already says so" do
      measured = CoreBoundary.measure(xref_dot())
      baseline = CoreBoundary.baseline_path() |> File.read!() |> CoreBoundary.parse_baseline()

      if System.get_env("CORE_BOUNDARY_PRINT"),
        do: IO.write(CoreBoundary.format_baseline(Map.keys(measured)))

      case CoreBoundary.compare(measured, baseline) do
        {:ok, counts} ->
          assert map_size(counts) > 0, "the baseline is empty: nothing was checked"

          IO.puts(
            "core-boundary: #{map_size(measured)} rows, all in the baseline. Per plugin: " <>
              Enum.map_join(Enum.sort(counts), ", ", fn {p, n} -> "#{p} #{n}" end)
          )

        {:error, new, stale} ->
          flunk(failure_text(new, stale, measured))
      end
    end

    test "the baseline does not grow against CORE_BOUNDARY_BASE" do
      base =
        System.get_env("CORE_BOUNDARY_BASE") ||
          flunk("set CORE_BOUNDARY_BASE to a git ref, e.g. origin/main")

      head = File.read!(CoreBoundary.baseline_path())

      case System.cmd("git", ["show", "#{base}:api/#{CoreBoundary.baseline_path()}"],
             stderr_to_stdout: true
           ) do
        {base_text, 0} ->
          grown = CoreBoundary.growth(base_text, head)

          assert grown == [],
                 "the baseline gained rows against #{base}; cut the edge instead:\n" <>
                   rows_text(grown)

        {out, _} ->
          # The change that adds the baseline has no base copy to compare with.
          # Only that change: once the base has this test, a missing base copy
          # means the baseline moved, and a moved list would skip this check.
          assert out =~ ~r/does not exist|exists on disk, but not in/, "git show failed: #{out}"

          {_, guard_at_base} =
            System.cmd(
              "git",
              ["cat-file", "-e", "#{base}:api/test/barkpark/core_boundary_test.exs"],
              stderr_to_stdout: true
            )

          assert guard_at_base != 0,
                 "#{base} has this test but no api/#{CoreBoundary.baseline_path()}; " <>
                   "the baseline may not move, it may only shrink"

          IO.puts("core-boundary: #{base} has no baseline yet; this change introduces it")
      end
    end
  end

  describe "the check itself (planted violations)" do
    @plugin_tree %{
      "lib/barkpark/plugins/quiz.ex" =>
        "defmodule Barkpark.Plugins.Quiz do\n  use Barkpark.Plugin\nend\n",
      "lib/barkpark/plugins/hooks.ex" => "defmodule Barkpark.Plugins.Hooks do\nend\n"
    }

    defp owner(path), do: CoreBoundary.file_owner(path, &Map.fetch(@plugin_tree, &1))

    @dot """
    digraph "xref graph" {
      "lib/barkpark/plugins/quiz.ex" -> "lib/barkpark/plugins/quiz/room.ex"
      "lib/barkpark/tenancy.ex" -> "lib/barkpark/repo.ex" [label="(export)"]
      "lib/barkpark/plugins/hooks.ex" -> "lib/barkpark/repo.ex"
    }
    """

    test "ownership follows the plugin trees" do
      assert owner("lib/barkpark/plugins/quiz.ex") == "quiz"
      assert owner("lib/barkpark/plugins/quiz/room.ex") == "quiz"
      assert owner("lib/barkpark/plugins/indx/client.ex") == "indx"
      assert owner("priv/plugins/barkifact/lib/frame.ex") == "barkifact"
      assert owner("lib/barkpark/plugins/hooks.ex") == nil
      assert owner("lib/barkpark/plugins/registry/discovery.ex") == nil
      assert owner("lib/barkpark_web/channels/quiz_socket.ex") == nil
    end

    test "a clean graph has no rows, and the plugin system is core" do
      assert @dot |> CoreBoundary.parse_dot() |> CoreBoundary.xref_rows(&owner/1) == %{}
    end

    test "a planted core call into a plugin is a new row that names the edge" do
      planted = @dot <> ~s(  "lib/barkpark/tenancy.ex" -> "lib/barkpark/plugins/quiz/room.ex"\n)
      measured = planted |> CoreBoundary.parse_dot() |> CoreBoundary.xref_rows(&owner/1)

      assert {:error, [{"xref", "quiz", "lib/barkpark/tenancy.ex"}] = new, []} =
               CoreBoundary.compare(measured, MapSet.new())

      assert failure_text(new, [], measured) =~
               "lib/barkpark/tenancy.ex -> lib/barkpark/plugins/quiz/room.ex (runtime)"
    end

    test "a stale baseline row fails, so the list is pruned" do
      stale = MapSet.new([{"xref", "quiz", "lib/barkpark/gone.ex"}])
      assert {:error, [], [_]} = CoreBoundary.compare(%{}, stale)
    end

    test "the router reaches plugin modules through plugin_routes/1, not by xref" do
      planted =
        @dot <>
          ~s|  "lib/barkpark_web/router.ex" -> "lib/barkpark/plugins/quiz/room.ex" [label="(compile)"]\n|

      edges = CoreBoundary.parse_dot(planted)
      explained = MapSet.new(["lib/barkpark/plugins/quiz/room.ex"])

      assert CoreBoundary.xref_rows(edges, &owner/1, explained) == %{}

      assert Map.keys(CoreBoundary.xref_rows(edges, &owner/1)) == [
               {"xref", "quiz", "lib/barkpark_web/router.ex"}
             ]
    end

    test "an unstamped route to a plugin module is a hand-wired row; a stamped one is not" do
      key = BarkparkWeb.Plugs.PluginRouteGuard.private_key()
      route = %{verb: :get, path: "/v1/quiz/x", plug: QuizCtl, private: %{}, metadata: %{}}
      stamped = %{route | path: "/v1/quiz/y", private: %{key => :spec}}
      by_path = %{route | path: "/v1/plugins/quiz/z", plug: Other}

      rows =
        CoreBoundary.route_rows([route, stamped, by_path], %{QuizCtl => "quiz"}, ["quiz"], fn _ ->
          nil
        end)

      assert Map.keys(rows) |> Enum.sort() == [
               {"route", "quiz", "GET /v1/plugins/quiz/z"},
               {"route", "quiz", "GET /v1/quiz/x"}
             ]
    end

    test "a socket is a plugin's by module or by path" do
      sockets = [
        {"/quiz", QuizSocket, []},
        {"/v1/plugins/pulse/socket", PulseSocket, []},
        {"/socket", UserSocket, []}
      ]

      rows = CoreBoundary.socket_rows(sockets, ["quiz", "pulse"], fn _ -> nil end)

      assert Map.keys(rows) |> Enum.sort() == [
               {"socket", "pulse", "/v1/plugins/pulse/socket"},
               {"socket", "quiz", "/quiz"}
             ]
    end

    test "a socket the plugin declares in sockets/0 is no row" do
      sockets = [
        {"/quiz", QuizSocket, []},
        {"/v1/plugins/pulse/socket", PulseSocket, []}
      ]

      declared = MapSet.new([{"/quiz", QuizSocket}])
      rows = CoreBoundary.socket_rows(sockets, ["quiz", "pulse"], fn _ -> nil end, declared)

      assert Map.keys(rows) == [{"socket", "pulse", "/v1/plugins/pulse/socket"}]
    end

    test "nothing to check fails instead of passing" do
      assert_raise ArgumentError, ~r/no edges/, fn -> CoreBoundary.parse_dot("digraph {}\n") end

      only_core = ~s(  "lib/a.ex" -> "lib/b.ex"\n) |> CoreBoundary.parse_dot()

      assert_raise ArgumentError, ~r/nothing was checked/, fn ->
        CoreBoundary.xref_rows(only_core, &owner/1)
      end
    end

    test "a row added to the baseline is growth, a removed one is not" do
      base = "xref\tquiz\tlib/a.ex\nxref\tsheets\tlib/b.ex\n"
      assert CoreBoundary.growth(base, "xref\tquiz\tlib/a.ex\n") == []

      assert CoreBoundary.growth(base, base <> "route\tquiz\tGET /q\n") == [
               {"route", "quiz", "GET /q"}
             ]
    end
  end

  # ── Helpers ───────────────────────────────────────────────────────────

  defp xref_dot do
    case System.get_env("CORE_BOUNDARY_DOT") do
      nil ->
        path =
          Path.join(System.tmp_dir!(), "core-boundary-#{System.unique_integer([:positive])}.dot")

        {out, code} =
          System.cmd("mix", ["xref", "graph", "--format", "dot", "--output", path],
            stderr_to_stdout: true
          )

        assert code == 0, "mix xref graph failed:\n#{out}"
        dot = File.read!(path)
        File.rm(path)
        dot

      path ->
        File.read!(path)
    end
  end

  defp failure_text(new, stale, measured) do
    headline =
      if new == [],
        do: "The baseline lists edges that are gone (plugin test 3, decision 0020).",
        else: "Core names a plugin where it did not before (plugin test 3, decision 0020)."

    """
    #{headline}

    New rows (#{length(new)}):
    #{Enum.map_join(new, "\n", fn row -> rows_text([row]) <> Enum.map_join(measured[row] || [], "", &"\n      #{&1}") end)}

    Stale baseline rows, no longer found (#{length(stale)}); delete them from #{CoreBoundary.baseline_path()}:
    #{rows_text(stale)}

    Cut the new edge: reach the plugin through a hook, a resolver or a callback
    it registers. The baseline may only shrink.
    """
  end

  defp rows_text(rows), do: Enum.map_join(rows, "\n", fn {k, p, w} -> "  #{k}\t#{p}\t#{w}" end)
end
