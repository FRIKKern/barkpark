defmodule BarkparkWeb.Plugs.RateLimitTestConnScopeTest do
  @moduledoc """
  THE SECOND TRIPWIRE — and it is a TEST OVER TESTS, on purpose.

  `RateLimitPrincipalCoverageTest` reads the router and refuses a credential
  plug the limiter cannot resolve. It could not see the defect that reverted
  #15677, because THERE WAS NOTHING TO SEE IN `lib/`: the production behaviour
  was correct. A router-derived guard catches production gaps; this one lives in
  test construction, which is why this second guard has to be a test over tests.

  What went wrong. `pipeline :user_auth` mounts `Plugs.RateLimit` BEFORE
  `:fetch_session`, so every caller on `/v1/auth/*` and `/v1/access/claim` is
  metered with no verifiable identity — by design, because the shared per-IP
  budget IS the brute-force control on login. `RateLimit.bucket_key/3` suffixes
  the WHOLE key (the `token:` branch AND the `ip:` fallback) with
  `conn.private[:barkpark_rate_limit_scope]`, which only `ConnCase` stamps. A
  conn from a bare `Phoenix.ConnTest.build_conn/0` carries no scope, so every
  such conn in the run shares ONE `ip:127.0.0.1` bucket. 19 of them across two
  files exhausted the 60/min write budget and 8 tests went 429 on main for 2.5
  hours.

  So: a test module that requests a route metered with no verifiable caller must
  obtain its conns from `BarkparkWeb.ConnCase.scoped_conn/0`. This file reads the
  router's own AST (scope -> pipe_through -> path, no hand-written path list),
  derives that route set from the pipelines themselves, and scans the suite.

  The scan's verdict is "the violation list is EMPTY", and a scanner that had
  gone blind would return that verdict too — the same vacuous green that let the
  original gap survive. `scan/2` is therefore a pure function over
  `{path, source}` pairs, and the POSITIVE CONTROL below runs the REAL scanner
  over a synthetic module that does the wrong thing and asserts it is caught by
  name.
  """
  # Reads the whole tree. The group starts when every test file is loaded, so the
  # 60 s clock does not run while this lane is still compiling them.
  use ExUnit.Case, async: true, group: :whole_tree

  @router_source Path.expand("../../../lib/barkpark_web/router.ex", __DIR__)
  @test_root Path.expand("../..", __DIR__)

  # A bare `build_conn()` here is the SUBJECT of the test, not a caller of a
  # metered route: this list must SHRINK, never grow. Adding an entry means you
  # are asserting the conn deliberately carries no scope; say why.
  @exempt %{
    # Defines scoped_conn/0 itself — the one legitimate build_conn/0 in the tree.
    "test/support/conn_case.ex" => "the definition of scoped_conn/0",
    # This file's POSITIVE CONTROL is a synthetic source that MUST contain a
    # bare build_conn/0 on a metered path; the scanner is required to flag it,
    # so the scanner must not flag the file that carries it.
    "test/barkpark_web/plugs/rate_limit_test_conn_scope_test.exs" =>
      "carries the offender fixture the positive control feeds to scan/2"
  }

  # ── router-derived: which pipelines meter a caller they cannot identify ──

  # THE REGISTRY, and it is the half this guard got wrong for months.
  #
  # The original derivation asked "does this pipeline contain a plug whose NAME
  # looks like a credential?" and excluded it if so. That is the wrong question
  # twice over, and BOTH errors let a real offender through:
  #
  #   * `OptionalToken` / `OptionalSessionToken` NEVER halt. Their own moduledocs
  #     say so ("anonymous is a supported surface on EVERY mount, strict arm
  #     included"). A pipeline whose only credential plug is optional still
  #     reaches `Plugs.RateLimit`'s `ip:` fallback for an anonymous caller — the
  #     exact shared bucket this file exists to keep out of the suite. That is
  #     how `pipeline :api`, the single largest metered surface in the tree,
  #     scored as "identified" and 16 bare `build_conn()` calls in
  #     `media_flat_decayed_bearer_test.exs` escaped.
  #   * `DeriveWorkspaceFromToken` is not a credential gate AT ALL. It is a
  #     tenancy derivation that returns the conn untouched when there is no
  #     token. It matched the vocabulary purely on the substring "Token" and
  #     excluded `:api` and `:session_token_root` a SECOND time, so removing the
  #     Optional* error alone would not have fixed either pipeline.
  #
  # The right question is "does a caller presenting NO credential get halted
  # before this pipeline ends?", and no regex over a plug name answers it. So it
  # is a registry, keyed on the plug, each entry grounded in that plug's `call/2`
  # — the same shape `Plugs.RateLimit`'s own `@principal_resolvers` uses, and
  # `every credential plug in a metered pipeline is classified` below reds until
  # a newly-mounted one is added here.
  @dispositions %{
    # :required — halts a caller who presents nothing. Identity is resolved or
    # the request is refused, so the IP bucket is unreachable on this pipeline.
    "RequireToken" => {:required, "deny(conn, {:error, :unauthorized}) on a missing bearer"},
    "RequireScimToken" => {:required, "401 + halt() on a missing/unresolvable SCIM bearer"},
    "RequireIngestToken" =>
      {:required, "reject(conn) when no bearer is the ingest secret or an admin api_token"},
    "RequireBearerOrSessionToken" =>
      {:required, "unauthorized/1 -> halt_with/2 when neither bearer nor session resolves"},
    "PreviewToken" => {:required, "deny(conn, :unauthorized) when no Preview JWT extracts"},
    "RequireChatHost" => {:required, "unauthorized/1 when the Host credential does not resolve"},

    # :optional — returns the conn unchanged for an anonymous caller, which then
    # reaches the shared `ip:` bucket. These do NOT protect a pipeline.
    "OptionalToken" =>
      {:optional,
       "no bearer (or a non-Bearer scheme) falls straight through, strict arm included"},
    "OptionalSessionToken" => {:optional, "moduledoc: \"Never halts\"; anon passes through"},
    "RequireShareEditToken" =>
      {:optional,
       "despite the name: no grant simply returns the conn — the HALT on that " <>
         "pipeline comes from a later Require* plug, which has its own entry"},
    "scoped_api_optional_credential" =>
      {:optional, "router-local soft credential resolution for :scoped_api; anon passes through"},

    # :not_a_credential_gate — matched the name vocabulary, resolves no
    # credential and halts nobody.
    "DeriveWorkspaceFromToken" =>
      {:not_a_credential_gate, "tenancy derivation; `else -> conn` when there is no api_token"}
  }

  # Same vocabulary the original used, plus `Key`, and case-insensitive so a
  # router-local function plug (`:scoped_api_optional_credential`) is seen too.
  @credential_vocabulary ~r/plug\((?:BarkparkWeb\.Plugs\.)?:?(\w*(?:token|credential|host|auth|key)\w*)[\),]/i

  defp metered_pipelines do
    src = Barkpark.RawFile.read!(@router_source)

    Regex.scan(~r/\n  pipeline (:\w+) do\n(.*?)\n  end\n/s, src)
    |> Enum.map(fn [_, name, body] -> {name, body} end)
    |> Enum.filter(fn {_name, body} -> String.contains?(body, "Plugs.RateLimit)") end)
  end

  defp credential_plugs(body) do
    @credential_vocabulary |> Regex.scan(body) |> Enum.map(&Enum.at(&1, 1)) |> Enum.uniq()
  end

  # A metered pipeline with no :required credential plug meters callers whose
  # identity nothing has resolved — the IP-fallback surface.
  defp unidentified_metered_pipelines do
    for {name, body} <- metered_pipelines(),
        not Enum.any?(credential_plugs(body), fn plug ->
          match?({:required, _}, Map.get(@dispositions, plug))
        end),
        do: String.trim_leading(name, ":") |> String.to_atom()
  end

  @verbs [:get, :post, :put, :patch, :delete, :options, :head]

  # `Phoenix.Router.__routes__/0` does NOT carry `pipe_through` (it is compiled
  # away), so the scope->pipeline->path chain is read from the router's own AST.
  # That is still the router deriving the set, not a hand-written list here.
  defp unidentified_metered_paths do
    pipelines = unidentified_metered_pipelines()

    @router_source
    |> Barkpark.RawFile.read!()
    |> Code.string_to_quoted!()
    |> walk_routes("", [])
    |> Enum.filter(fn {_path, pipes} -> Enum.any?(pipes, &(&1 in pipelines)) end)
    |> Enum.map(&elem(&1, 0))
    # THE SECOND BLINDNESS. This used to DROP every parameterised route
    # (`Enum.reject(&String.contains?(&1, ":"))`), and the scan below then
    # required the path to appear as a whole quoted string. A test writes
    # `get("/v1/media/\#{@dataset}")`, so BOTH halves missed it: the route is
    # parameterised, and the literal in the source ends at the interpolation.
    # `media_flat_decayed_bearer_test.exs` requests nothing but interpolated
    # paths and was invisible to this guard with 16 bare `build_conn()` calls.
    #
    # Keep the LITERAL PREFIX instead — `/v1/media/:dataset` -> `/v1/media` —
    # and let `requests_metered_path?/2` match whatever follows.
    |> Enum.map(&(&1 |> String.split("/:") |> hd()))
    |> Enum.reject(&(&1 in ["", "/"]))
    |> Enum.uniq()
  end

  # The prefix is only a hit at a SEGMENT boundary: `"/v1/media"` matches
  # `"/v1/media"`, `"/v1/media/..."`, `"/v1/media?..."` and
  # `"/v1/media/\#{...}"`, and does NOT match `"/v1/mediafoo"`.
  defp requests_metered_path?(src, path) do
    Regex.match?(Regex.compile!("\"" <> Regex.escape(path) <> "([\"/?]|\#\{)"), src)
  end

  defp walk_routes({:defmodule, _, [_, [do: body]]}, prefix, pipes),
    do: walk_routes(body, prefix, pipes)

  defp walk_routes({:__block__, _, stmts}, prefix, pipes),
    do: Enum.flat_map(stmts, &walk_routes(&1, prefix, pipes))

  defp walk_routes({:scope, _, args}, prefix, pipes) do
    case List.last(args) do
      [{:do, body}] ->
        seg = Enum.find(args, "", &is_binary/1)
        walk_routes(body, join(prefix, seg), pipes ++ scope_pipes(body))

      _ ->
        []
    end
  end

  defp walk_routes({verb, _, [path | _]}, prefix, pipes)
       when verb in @verbs and is_binary(path),
       do: [{join(prefix, path), pipes}]

  defp walk_routes(_other, _prefix, _pipes), do: []

  # `pipe_through` declared directly in THIS scope's block (not a nested one).
  defp scope_pipes({:__block__, _, stmts}), do: Enum.flat_map(stmts, &scope_pipes/1)
  defp scope_pipes({:pipe_through, _, [arg]}), do: List.wrap(pipe_atoms(arg))
  defp scope_pipes(_), do: []

  defp pipe_atoms(list) when is_list(list), do: Enum.filter(list, &is_atom/1)
  defp pipe_atoms(atom) when is_atom(atom), do: [atom]
  defp pipe_atoms(_), do: []

  defp join(prefix, seg), do: String.replace(prefix <> seg, ~r{//+}, "/")

  # ── the scanner, as a pure function so the positive control can run it ──

  @doc false
  # sources :: [{relative_path, source_text}]; paths :: [route path literal]
  def scan(sources, paths) do
    for {path, src} <- sources,
        not Map.has_key?(@exempt, path),
        Enum.any?(paths, &requests_metered_path?(src, &1)),
        bare = length(Regex.scan(~r/(?<![\w.])build_conn\(\)/, src)),
        bare > 0,
        do: {path, bare}
  end

  defp suite_sources do
    Barkpark.RawPath.wildcard(Path.join(@test_root, "**/*.exs"))
    |> Enum.map(fn abs ->
      {Path.relative_to(abs, Path.expand("..", @test_root)), Barkpark.RawFile.read!(abs)}
    end)
  end

  # ── positive controls: prove every stage can SEE what it is looking for ──

  test "every credential plug in a metered pipeline is classified" do
    unclassified =
      for {name, body} <- metered_pipelines(),
          plug <- credential_plugs(body),
          not Map.has_key?(@dispositions, plug),
          do: "#{name}: #{plug}"

    assert unclassified == [],
           """
           These plugs are mounted in a RATE-LIMITED pipeline and match the credential
           vocabulary, but @dispositions does not say whether they halt an anonymous
           caller:

             #{Enum.join(unclassified, "\n  ")}

           Read the plug's `call/2` and answer the only question that matters: does a
           caller presenting NO credential get halted before the pipeline ends?

             * it halts         -> {:required, "<the clause that halts>"}
             * it falls through -> {:optional, "<why>"}. The pipeline is then an
               IP-bucket surface and every test hitting it needs `scoped_conn/0`.
             * it resolves no credential at all -> {:not_a_credential_gate, "<why>"}

           Guessing from the NAME is what shipped the hole this file exists to close:
           `DeriveWorkspaceFromToken` reads required and halts nobody, and
           `RequireShareEditToken` reads required and returns the conn unchanged.
           """
  end

  test "the router parse finds the unidentified-metered pipelines and their paths" do
    pipelines = unidentified_metered_pipelines()

    assert :api in pipelines,
           "pipeline :api mounts RateLimit and then OptionalToken, which NEVER halts — " <>
             "so an anonymous caller on the whole flat /v1 surface lands in the shared " <>
             "`ip:127.0.0.1` bucket. It scored as identified before this fix and is the " <>
             "largest metered surface in the tree. Parsed: #{inspect(pipelines)}"

    assert :session_token_root in pipelines,
           "OptionalSessionToken never halts either, so this pipeline was excluded " <>
             "TWICE — once for it, once for DeriveWorkspaceFromToken"

    assert :user_auth in pipelines,
           "pipeline :user_auth mounts RateLimit ahead of :fetch_session and is THE " <>
             "unidentified-metered pipeline; it fell out of the parse, so this file " <>
             "is measuring nothing. Parsed: #{inspect(pipelines)}"

    paths = unidentified_metered_paths()

    assert "/v1/auth/login" in paths
    assert "/v1/auth/register" in paths

    assert "/v1/access/claim" in paths,
           "POST /v1/access/claim is one of the two routes that reddened main; " <>
             "if it is not in the derived set the scan below cannot see its callers"

    assert "/v1/media" in paths,
           "the flat media read is metered by :api and every request to it in the suite " <>
             "is interpolated; without the literal PREFIX in the derived set the scan " <>
             "cannot see those callers"

    assert length(paths) >= 40, "only #{length(paths)} paths derived — the parse has drifted"
  end

  test "the suite walk reaches the files this guard exists for" do
    sources = suite_sources()
    paths = unidentified_metered_paths()

    in_scope =
      for {p, src} <- sources,
          Enum.any?(paths, &requests_metered_path?(src, &1)),
          do: p

    # An empty or tiny walk would make the real assertion vacuously green.
    assert "test/barkpark_web/controllers/webauthn_controller_test.exs" in in_scope
    assert "test/barkpark_web/controllers/access_controller_test.exs" in in_scope

    assert "test/barkpark_web/media_flat_decayed_bearer_test.exs" in in_scope,
           "the file this widening exists for: 16 bare build_conn/0 on interpolated " <>
             ":api paths, invisible to BOTH the old pipeline filter and the old " <>
             "whole-string path match"

    assert length(in_scope) >= 90,
           "only #{length(in_scope)} in-scope test files found — the wildcard or the " <>
             "path match has drifted and the scan is measuring almost nothing"
  end

  test "POSITIVE CONTROL: the scanner catches a bare build_conn() on a metered route" do
    paths = unidentified_metered_paths()

    offender = """
    defmodule Fixture.OffenderTest do
      use BarkparkWeb.ConnCase, async: false

      test "logs in" do
        build_conn() |> post("/v1/auth/login", "{}")
      end
    end
    """

    clean = String.replace(offender, "build_conn()", "scoped_conn()")

    # The SAME function the real assertion calls, over a source it must flag.
    assert scan([{"fixture/offender_test.exs", offender}], paths) ==
             [{"fixture/offender_test.exs", 1}],
           "the scanner cannot see a bare build_conn() on a metered anonymous route, " <>
             "so its EMPTY verdict below means nothing"

    assert scan([{"fixture/clean_test.exs", clean}], paths) == [],
           "the scanner flags scoped_conn/0, which would make the rule unsatisfiable"

    # And it must not fire on a file that never touches a metered anonymous route.
    # `/v1/preview/*` is `pipeline :api_preview`, whose `PreviewToken` DENIES a
    # caller carrying no Preview JWT — so nothing anonymous ever reaches the
    # shared IP bucket there. (The old control here used `/v1/data/query/...`,
    # which is `:api` — genuinely metered-anonymous, and only passed because the
    # pipeline filter was wrong.)
    unrelated = String.replace(offender, "/v1/auth/login", "/v1/preview/query/production/post")

    assert scan([{"fixture/unrelated_test.exs", unrelated}], paths) == [],
           "the control path is metered-anonymous after all, so this arm proves nothing"
  end

  # ── the assertion ──

  test "every test module hitting a route metered without a verifiable caller uses ConnCase conns" do
    violations = scan(suite_sources(), unidentified_metered_paths())

    assert violations == [],
           """
           These test modules request a route that `BarkparkWeb.Plugs.RateLimit`
           meters BEFORE any credential plug runs, using a conn from a bare
           `Phoenix.ConnTest.build_conn/0`:

             #{Enum.map_join(violations, "\n  ", fn {p, n} -> "#{p} (#{n} bare build_conn/0)" end)}

           Such a conn carries no `:barkpark_rate_limit_scope`, so it shares ONE
           `ip:127.0.0.1` bucket with every other unscoped conn in the run. That
           is not a limiter bug — the shared per-IP budget IS the brute-force
           control on `/v1/auth/*` and `/v1/access/claim`, and giving those
           callers their own resolver would hand every attacker a private budget
           on exactly the routes where sharing is the defence.

           Use `BarkparkWeb.ConnCase.scoped_conn/0` (imported by `use
           BarkparkWeb.ConnCase`) instead of `build_conn/0`. It is per test
           process, so two conns inside ONE test still share a bucket and a test
           can still prove the limiter limits.

           This exact omission reverted #15677 and held main red for 2.5 hours.
           """
  end
end
