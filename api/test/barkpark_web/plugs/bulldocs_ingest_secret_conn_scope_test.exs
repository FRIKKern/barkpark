defmodule BarkparkWeb.Plugs.BulldocsIngestSecretConnScopeTest do
  @moduledoc """
  A TEST OVER TESTS: every test file that sends the Bulldocs ingest secret
  builds its conns with `BarkparkWeb.ConnCase.scoped_conn/0` (or takes the
  `ConnCase` `conn`), never a bare `Phoenix.ConnTest.build_conn/0` (#28418).

  Why. A conn from a bare `build_conn/0` carries no
  `:barkpark_rate_limit_scope`, so `BarkparkWeb.Plugs.RateLimit` bills it to
  the ONE shared `ip:127.0.0.1` write bucket (60/min) with every other unscoped
  conn in the run. Twenty-one Bulldocs/Sheets test files did that, and hosted
  CI shards went 429 on requests that never reached the code under test
  (#28384). The fix is the conn, not the limit: nothing here raises, widens or
  switches off a limiter.

  `BarkparkWeb.Plugs.RateLimitTestConnScopeTest` keys on the routes the router
  meters without a verifiable caller. This guard keys on the CREDENTIAL instead,
  so it does not depend on how the ingest routes are piped.

  The rule is the same content search the task names, run from `api/`:

      git ls-files test | xargs rg -l '<ingest secret>' \\
        | xargs rg -l 'build_conn\\(\\)' \\
        | xargs rg --files-without-match 'reset_rate_limiter!|remote_ip:'

  A file that pins its own `remote_ip:` or resets the limiter
  (`Barkpark.RateLimiterSandbox.reset_rate_limiter!/1`) owns its bucket on
  purpose and is left alone, exactly as the search leaves it alone.

  "No violations" is also what a blind scanner reports, so `scan/2` is a pure
  function over `{path, source}` pairs and the POSITIVE CONTROL runs it over a
  planted offender. This file never writes the secret or the bare call as a
  literal — both are assembled at runtime — so it cannot match the search or
  its own scan.
  """
  use ExUnit.Case, async: true

  @test_root Path.expand("../..", __DIR__)
  @api_root Path.expand("..", @test_root)

  # Assembled, never written: a literal here would make this file match the
  # content search it enforces.
  @bare_call "build_conn" <> "()"
  @bare_call_re Regex.compile!(Regex.escape(@bare_call))
  @owns_its_bucket_re ~r/reset_rate_limiter!|remote_ip:/

  # The secret comes from the same config the ingest plug reads, so a renamed
  # secret moves this guard with it.
  defp ingest_secret, do: Application.fetch_env!(:barkpark, :ingest_token)

  @doc false
  # sources :: [{relative_path, source_text}] -> [{relative_path, bare_count}]
  def scan(sources, secret) when is_binary(secret) and secret != "" do
    for {path, src} <- sources,
        String.contains?(src, secret),
        not Regex.match?(@owns_its_bucket_re, src),
        bare = length(Regex.scan(@bare_call_re, src)),
        bare > 0,
        do: {path, bare}
  end

  defp suite_sources do
    Path.wildcard(Path.join(@test_root, "**/*.{ex,exs}"))
    |> Enum.map(&{Path.relative_to(&1, @api_root), read_raw!(&1)})
  end

  # `File.read!/1` asks the VM's one file server, which every other test uses
  # too. With thousands of files that queue alone passed the 60 s limit in CI.
  defp read_raw!(path) do
    {:ok, src} = :file.read_file(path, [:raw])
    src
  end

  defp offender(secret) do
    """
    defmodule Fixture.IngestOffenderTest do
      use BarkparkWeb.ConnCase, async: true

      test "ingests" do
        #{@bare_call}
        |> put_req_header("authorization", "Bearer #{secret}")
        |> post("/v1/plugins/bulldocs/papers", %{})
      end
    end
    """
  end

  test "the suite walk reaches the files this guard exists for" do
    secret = ingest_secret()

    senders =
      for {path, src} <- suite_sources(), String.contains?(src, secret), do: path

    # An empty walk would make the real assertion vacuously green.
    assert "test/barkpark_web/controllers/bulldocs_ingest_controller_test.exs" in senders
    assert "test/barkpark_web/controllers/bulldocs_bpml_api_test.exs" in senders
    assert "test/barkpark/plugins/sheets/web/ops_controller_test.exs" in senders

    assert length(senders) >= 20,
           "only #{length(senders)} test files send the ingest secret — the wildcard " <>
             "or the secret lookup has drifted and the scan is measuring almost nothing"
  end

  test "POSITIVE CONTROL: the scanner catches a bare conn that sends the ingest secret" do
    secret = ingest_secret()
    bad = offender(secret)

    assert scan([{"fixture/offender_test.exs", bad}], secret) ==
             [{"fixture/offender_test.exs", 1}],
           "the scanner cannot see a bare #{@bare_call} sending the ingest secret, " <>
             "so its EMPTY verdict below means nothing"

    qualified = String.replace(bad, @bare_call, "Phoenix.ConnTest." <> @bare_call)

    assert scan([{"fixture/qualified_test.exs", qualified}], secret) ==
             [{"fixture/qualified_test.exs", 1}],
           "a fully qualified Phoenix.ConnTest.#{@bare_call} is just as unscoped"

    # No false positives: the fixed shape, a file that owns its bucket, and a
    # bare conn in a file that never sends the secret.
    assert scan(
             [{"fixture/scoped_test.exs", String.replace(bad, @bare_call, "scoped_conn()")}],
             secret
           ) ==
             [],
           "the scanner flags scoped_conn/0, which would make the rule unsatisfiable"

    pinned_ip = String.replace(bad, @bare_call, "%{#{@bare_call} | remote_ip: {10, 0, 0, 1}}")

    assert scan([{"fixture/remote_ip_test.exs", pinned_ip}], secret) == [],
           "a file that pins its own remote_ip: owns its bucket"

    reset = bad <> "\n# setup :reset_rate_limiter!\n"

    assert scan([{"fixture/reset_test.exs", reset}], secret) == [],
           "a file that resets the limiter owns its bucket"

    no_secret = String.replace(bad, secret, "some-admin-api-token")

    assert scan([{"fixture/no_secret_test.exs", no_secret}], secret) == [],
           "a bare conn that never sends the ingest secret is not this guard's business"
  end

  test "every test that sends the ingest secret builds its conn with scoped_conn/0" do
    violations = scan(suite_sources(), ingest_secret())

    assert violations == [],
           """
           These test files send the Bulldocs ingest secret and build a conn with a
           bare `Phoenix.ConnTest.#{@bare_call}`:

             #{Enum.map_join(violations, "\n  ", fn {p, n} -> "#{p} (#{n} bare)" end)}

           Such a conn carries no `:barkpark_rate_limit_scope`, so it bills the ONE
           shared `ip:127.0.0.1` write bucket (60/min) with every other unscoped conn
           in the run, and hosted CI shards go 429 (#28384).

           Use `scoped_conn()` (imported by `use BarkparkWeb.ConnCase`) or the
           `ConnCase` `conn`. Do NOT raise a limit, widen a bucket or switch a meter
           off in test config.
           """
  end
end
