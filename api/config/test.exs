import Config

# ── Which test database (task-a0b11b3ae0cf45f0) ────────────────────────────
#
# The database is `barkpark_test<suffix>`. The suffix is chosen in this order:
#
#   1. MIX_TEST_PARTITION is SET (even to "") -> it wins, verbatim. Setting it to
#      the empty string is the explicit opt-in to the unpartitioned
#      `barkpark_test`.
#   2. CI is set (GitHub Actions always sets CI=true) -> "" — CI keeps
#      `barkpark_test`, the POSTGRES_DB of its own ephemeral postgres service
#      (.github/workflows/elixir.yml). CI's database is unchanged by this block.
#   3. Otherwise -> a per-checkout default, `_wt_<dirname>_<hash>`, derived from
#      THIS checkout's absolute path. Two worktrees therefore never share a
#      database unless one opts in.
#
# Why 3 is the default: with the variable unset every worktree on a box shared
# ONE `barkpark_test`, and each inherited the others' migrations and committed
# rows — a peer branch's unmerged migration (20260923150000) showed up as a red
# in every other worktree's SharedTestDbTest. The `test` alias in mix.exs runs
# `ecto.create` + `ecto.migrate` before `test`, so a fresh partition database is
# created and migrated on first use with no manual step.
#
# The chosen suffix and its source are recorded under `:test_db_partition` so
# test/support/shared_test_db.ex can say which database a red ran in and why.
test_db_partition =
  case System.fetch_env("MIX_TEST_PARTITION") do
    {:ok, explicit} ->
      %{suffix: explicit, source: :explicit}

    :error ->
      if System.get_env("CI") in [nil, "", "false", "0"] do
        # config/ -> api/ -> the checkout root.
        root = Path.expand("../..", __DIR__)

        slug =
          root
          |> Path.basename()
          |> String.downcase()
          |> String.replace(~r/[^a-z0-9]+/, "_")
          |> String.slice(0, 24)
          |> String.trim("_")

        # phash2 is stable across machines and ERTS versions, so the same path
        # always names the same database. The slug is for humans; the hash is
        # what keeps two checkouts with the same dirname apart.
        hash = root |> :erlang.phash2() |> Integer.to_string(36) |> String.downcase()

        %{suffix: "_wt_#{slug}_#{hash}", source: :worktree_default, root: root}
      else
        %{suffix: "", source: :ci}
      end
  end

config :barkpark, :test_db_partition, test_db_partition

# CI keeps the stock postgres/postgres service creds (the defaults). The env
# overrides exist for boxes whose Postgres has real auth (e.g. the prod host),
# where tests run as a dedicated random-password role instead of downgrading
# the superuser password to a known constant.
config :barkpark, Barkpark.Repo,
  username: System.get_env("BARKPARK_TEST_DB_USER", "postgres"),
  password: System.get_env("BARKPARK_TEST_DB_PASS", "postgres"),
  hostname: System.get_env("BARKPARK_TEST_DB_HOST", "localhost"),
  port: String.to_integer(System.get_env("PGPORT", "5432")),
  database: "barkpark_test#{test_db_partition.suffix}",
  pool: Ecto.Adapters.SQL.Sandbox,
  # Flat, generous, env-overridable pool — was `System.schedulers_online() * 2`.
  # On a cgroup-throttled CI runner schedulers_online() can report 1–2, giving a
  # pool of only 2–4; a handful of legitimate boot-time holds (Indx monitor/
  # recovery, the post-boot Sharing.refresh/check_pg_trgm probes, Postgrex
  # reconnect churn) then starve it, and test_helper.exs's very first CREATE
  # SCHEMA sits in the checkout queue until it is DROPPED — reddening the whole
  # gate before a single test runs (run 29665467133: 89.7s in-queue, 0 tests).
  # postgres:15's default max_connections is 100, so 20 is comfortably safe.
  # The per-checkout database default above does NOT change this budget: a
  # connection is held by a RUNNING suite, not by a database, so N concurrent
  # suites hold ~N x pool_size whether they share one database or use N. An idle
  # partition database holds zero. Locally that means at most ~4 concurrent
  # suites at the default pool against max_connections 100.
  # DIAGNOSTIC VALUE: if the boot checkout STILL starves for ~90s at pool 20,
  # the cause is a lock/held-connection or a wedged CI Postgres service — NOT
  # pool math — and the fix belongs at the workflow/infra layer.
  pool_size: String.to_integer(System.get_env("BARKPARK_TEST_POOL_SIZE", "20")),
  # Per-hold watchdog. At the 15s default, a legitimately long single hold
  # under saturated-suite CPU (the EDItEUR/Thema codelist seed's big JSONB
  # register) gets force-disconnected mid-query — killing a pool connection
  # and starving concurrent tests' setups (same poisoning as the orphan-task
  # leak drained by DataCase.setup_sandbox). 45s stays under ExUnit's 60s
  # test timeout so a truly hung test still fails as a test, not a disconnect.
  timeout: 45_000,
  # Checkout-queue tolerance. The pool is only schedulers_online()*2 (≈8 on the
  # 4-core CI runner) yet the async suite fans out schedulers_online() concurrent
  # tests, each spawning $callers-scoped Tasks that also check out. Under that
  # contention — plus a service-container Postgres still warming at job start —
  # a checkout can miss the default 50ms target / 1000ms interval and get DROPPED
  # after ~5s ("connection not available and request was dropped from queue"),
  # reddening the WHOLE gate: at boot it kills test_helper's first CREATE SCHEMA
  # before a single test runs; mid-suite it fails a random test. Widen the wait
  # so a transient spike QUEUES instead of dropping. This never masks a real hang
  # (that still hits :timeout above / ExUnit's 60s) — it only stops declaring a
  # busy-but-healthy pool dead. Ecto's own remedy #4 for this exact error.
  #
  # DOES NOT TRANSFER TO PROD: api/config/runtime.exs deliberately does NOT carry
  # these two keys (Ecto defaults 50ms/1000ms apply there), and that is a decision,
  # not an oversight — see the note above `repo_opts` in runtime.exs for the full
  # reasoning and the open tasks (`jpf-bl-guerrilla-db-probe-arm`,
  # `jpf-bl-oban-pool-partition`) that own the production pool fix. Short version:
  # this remedy suits a healthy-but-transiently-busy CI pool where nothing is
  # actually starved for long; guerrilla prod's failures come from a structurally
  # oversubscribed pool (Oban + HTTP sharing POOL_SIZE=10) with jobs holding
  # connections 12-38s, well past even this widened target — widening the queue
  # window there would make overloaded requests wait longer before failing instead
  # of fixing the oversubscription.
  queue_target: 5_000,
  queue_interval: 30_000

# Mount the test-only /__error_test__/boom route (router.ex) so the RenderErrors
# integration tests can exercise ErrorJSON/ErrorHTML through the real endpoint.
config :barkpark, error_test_routes: true

# pds-bl-export-pool-starvation: NO dedicated export pool under the SQL sandbox.
# The sandbox owns the connection and keeps a test's rows in an uncommitted
# transaction, so a second REAL pool would dump an empty workspace and every
# existing export assertion would go vacuous. The starvation detector
# (test/barkpark/tenancy/workspace_bundle_export_pool_test.exs) turns the pool on
# for itself, against its own real pools, and is the only test that needs it.
config :barkpark, :export_pool_size, 0

# Search-intel record writes are async in prod (a keystroke must never stall on
# the event INSERT); tests run them sync so every existing "row exists after
# record" assertion stays deterministic. The async path has its own test.
config :barkpark, search_intel_record_async: false

# Preview-JWT test signing secret (throwaway). Kept OUT of config.exs so Sobelow
# Config.Secrets stays clean (test.exs is in Sobelow's config skip-list). Merges
# with the ttl_seconds/issuer base set in config.exs.
config :barkpark, :preview, secret: "test-preview-secret-change-in-prod-please-32"
config :barkpark, :cycle_release_capture_hmac_secret, String.duplicate("capture-test-secret-", 2)

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :barkpark, BarkparkWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "/WlOyDI2/9z2XIW0syrE1JBZpUAiuyRHm9KLShzBXqB35t3S1Y0gP1WIrI2azToL",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

# Drive Oban manually in tests so we can drain queues from assertions.
#
# This block sets ONLY `testing: :manual` — it does NOT override `:queues`, so
# the queue list from `config/config.exs` (which now includes `edge_projector: 2`
# alongside `indx: 2`) is INHERITED here verbatim. Config import order is
# config.exs then test.exs, and Oban merges on the keys each file sets, so the
# `:edge_projector` queue flows into the test env. The EdgeProjector tests still
# drive the worker via `Oban.Testing.with_testing_mode(:inline, fn -> ... end)`
# or `perform_job/2` — `testing: :manual` means enqueued jobs do NOT auto-run.
# If a future edit adds a `:queues` key here, `edge_projector` MUST be added too.
config :barkpark, Oban, testing: :manual

# Search analytics inserts run synchronously in tests (no Task race).
config :barkpark, :search_analytics_async, false

# The post-commit audit-webhook fan-out runs SYNCHRONOUSLY in the test's process
# (no unawaited `Task.Supervisor.start_child` spawn on the shared
# `Barkpark.TaskSupervisor`). The async spawn's DataCase drain is scoped to its
# ORIGINATING test, and ExUnit gives no ordering guarantee it finishes before a
# concurrent raw-DDL test opens its window — so the leaked audit SELECT
# (AccessShareLock on webhooks/search_synonyms) deadlocks the `ALTER TABLE`
# (AccessExclusiveLock) with a Postgrex 40P01. Inline delivery joins the caller's
# sandbox connection and dies with the test. Read by
# `Barkpark.Webhooks.Dispatcher.dispatch_audit_async/1`.
config :barkpark, :audit_dispatch_async, false

# The content write's post-commit work (webhook selection, async edge upserts)
# runs inline in the test's process, for the same reason as the line above.
# Read by `Barkpark.Content.Broadcast.flush_deferred_broadcasts/1`.
config :barkpark, :post_commit_async, false

# Task transition → paper cache-bust (`Barkpark.Tasks.PaperRefresh`) is OFF by
# default in tests: its async spawn would leak queries past a test's sandbox
# owner (the audit-dispatch deadlock above), and inline it would add queries to
# every task CAS write the suite's query-count locks measure. The tests that
# own the behaviour switch it to `:sync` (paper_refresh_test.exs).
config :barkpark, :task_paper_refresh, :off

# Self-update stays OFF (no Checker in the tree) and the upstream client is
# the scripted Fake — tests prime it per-call via Application env.
config :barkpark, Barkpark.SelfUpdate,
  enabled: false,
  client: Barkpark.SelfUpdate.Client.Fake

# Core-auth mailer captured in-process during tests (assert_email).
config :barkpark, Barkpark.Mailer, adapter: Swoosh.Adapters.Test

# Cheap password hashes in tests, as argon2_elixir's own docs advise. At the
# default cost each registered test user costs 3 passes over 64 MiB, and the
# suite registers well over a thousand. The hash is still a real argon2id one.
# sso_jit_race_test.exs needs the slow hash and sets the default cost itself.
config :argon2_elixir, t_cost: 1, m_cost: 8

# The prod register ceiling is 5/HOUR/IP (BarkparkWeb.Plugs.AuthWriteRateLimit),
# and the limiter's ETS bucket is process-global with an hourly refill — so the
# suite's own anonymous registers (auth_controller_test, org_require_mfa_test,
# webauthn_controller_test, …) all bill the SAME 127.0.0.1 bucket and would trip
# it within seconds of the run starting. Effectively-off here; the real ceiling
# is pinned by test/barkpark_web/plugs/auth_write_rate_limit_test.exs, which sets
# a small budget explicitly and drives the live route until it 429s.
config :barkpark, :auth_write_rate_limits, register: 1_000_000

# task-7943350f12d1d5e1: UserNotifier's per-recipient auth-mail budget keys on
# the ADDRESS and a mailer has no conn to carry the per-test scope, so fixture
# addresses shared across the suite would drain one bucket. Effectively-off
# here; user_notifier_budget_test.exs pins the production burst (3) itself.
config :barkpark, :auth_mail_burst, 1_000_000

# Fixed paper-ingest secret for tests.
config :barkpark, :ingest_token, "barkpark-test-ingest-token"
config :barkpark, :media_signing_secret, "test-media-signing-secret"
config :barkpark, :media_processing_callback_token, "test-media-processing-callback-token"

# SSRF guard escape hatch (Barkpark.Net.SafeOutbound). Tests dispatch webhooks
# at Bypass on 127.0.0.1, which the guard would otherwise refuse. Prod/runtime
# leaves this false so tenant webhook URLs cannot reach internal hosts.
config :barkpark, :allow_private_outbound, true

# The boot-time codelist seeders do DB writes from the SchemaBootstrap process
# before any test owns an Ecto sandbox connection ("cannot find ownership
# process"), which intermittently cascades into unrelated test setups. Tests that
# need codelist data seed it explicitly, so skip the boot pass here.
config :barkpark, run_boot_codelist_seeders: false

# Same corpus, the OTHER door. `run_boot_codelist_seeders: false` above only
# silences the BOOT pass; a test that calls `Registry.run_all_codelist_seeders/0`
# (or the admin LV's reload-all / reload-plugin buttons) still walked OnixEdit's
# two bundled seeders and re-parsed 1.4 MB of ONIX XML + 3.5 MB of Thema JSON,
# writing each list back as one big JSONB row. On the 2-core CI runner under the
# saturated suite that pair hit the sandbox's 120_000 ms :ownership_timeout —
# and because seeder failures are LOGGED, not raised, the triggering test still
# passed. It was the single largest gap in the Elixir Test job on main:
# 120068.2 ms in `plugins_live_test.exs:115 reload-all flashes the aggregate
# result` (run 34429809804) and 119877.8 ms in `registry_collect_test.exs:186
# run_all_codelist_seeders/0 invokes each plugin's zero-arg seeder functions`
# (run 34429840562), per scripts/ci-log-gap-census.sh.
#
# NO test asserts on the bundled corpus (nothing under api/test/ so much as
# names onix-issue-73.xml or thema-v1.6-en.json; editeur_test.exs drives a small
# fixture through parse_xml/2 + seed/2), so turning the bundled pair off costs
# no coverage — the seeder WALK, which is what those tests assert, still runs
# over every plugin and still invokes OnixEdit's two seeder funs; they take the
# already-existing "no snapshot" exit. Defaults TRUE, so dev/prod/boot and
# priv/repo/seeds.exs keep seeding the real snapshots. A test that wants the
# real corpus flips it on for its own duration.
config :barkpark, :seed_bundled_codelist_snapshots, false

# Same sandbox constraint for the core tag-schema registration (charter D12):
# SchemaBootstrap would upsert the `tag` schema before any test owns a
# connection. Tests prove the registration path by calling
# `Content.TagRegistry.register!/1` directly (tag_registry_test.exs).
config :barkpark, run_boot_core_schema_registration: false

# Pulse (Shared Storm): one channel fixture so the public-surface tests can
# exercise ingest/feed/caps end-to-end. Prod channels come from
# BARKPARK_PULSE_CHANNELS (runtime.exs); default everywhere is %{} = closed.
config :barkpark, :pulse_channels, %{
  "test-storm" => %{
    "fields" => %{
      "hue" => ["int", 0, 359],
      "x" => ["float", 0, 1],
      "y" => ["float", 0, 1],
      "mega" => ["bool"],
      "chg" => ["float", 0, 1, 0]
    },
    "rate_per_min" => 600,
    "daily_cap" => 100_000
  },
  # Tight-cap fixtures for the abuse drill (pulse_abuse_drill_test.exs). Each
  # isolates ONE cap so the drill can prove it holds — and go RED if neutered.
  "abuse-rate" => %{
    # slow refill (0.1/sec) so a rapid volley from one IP is bounded to the
    # burst (3) with no in-loop refill slop — the 429 boundary stays crisp.
    "fields" => %{"hue" => ["int", 0, 359]},
    "rate_per_min" => 6,
    "daily_cap" => 1_000_000
  },
  "abuse-daily" => %{
    # daily ceiling of 3, rate wide open so distinct IPs never trip the bucket.
    "fields" => %{"hue" => ["int", 0, 359]},
    "rate_per_min" => 6000,
    "daily_cap" => 3
  },
  "abuse-bytes" => %{
    # three required fields whose coerced payload (~28 B) blows a 20 B ceiling.
    "fields" => %{"hue" => ["int", 0, 359], "x" => ["float", 0, 1], "y" => ["float", 0, 1]},
    "max_bytes" => 20,
    "rate_per_min" => 6000,
    "daily_cap" => 1_000_000
  }
}

# The anonymous-Default Studio allowance stays ON in test — the P3/P4
# contract tests pin the demo posture; the lockdown tests flip it off
# per-test (async: false) to pin the prod fail-closed behavior.
config :barkpark, :public_demo_studio, true

# Claude chat stays off in tests unless a test enables it with an explicit
# fake command (no real `claude` on CI).
config :barkpark, :claude_chat, enabled: false

# The chat's mount-time readiness probe (chat-task-hands, decision 4) resolves
# to :ready by default in test — the REAL probe shells out to whatever `claude`
# the host has (present+authed on a dev Mac, absent on CI), which would make
# every chat-mounting test host-dependent and 1–2s slower. The onboarding-card
# tests override this per-test ({:static, state} or a 0-arity fun) to drive
# every named state deterministically through the same async machinery.
config :barkpark, :studio_chat_readiness_probe, {:static, :ready}

# Studio chat image attachments (charter D25) — write bytes under a temp dir in
# test so they never touch a real store. Tests that assert file lifecycle point
# it at a per-test unique dir via Application.put_env.
config :barkpark, Barkpark.StudioChat,
  attachments_dir: Path.join(System.tmp_dir!(), "bp_studio_chat_test_attachments")

# The github-bridge DrainWorker runs a periodic DB-touching drain tick. Keep the
# boot-started singleton dormant in test so it never fires against a process that
# owns no ExUnit sandbox connection (DBConnection.OwnershipError cascade). Drain
# tests start their own anonymous instance with injected seams. Mirrors the
# Sync.PushWorker `enabled?` gate. (Auth is lazy and stays boot-started.)
config :barkpark, Barkpark.Plugins.Github.DrainWorker, enabled: false

# The StudioChat BlockedSweeper runs a DB-touching sweep in `init/1` and re-arms
# it every 60s. Boot-started under test, that tick fires from a process that owns
# no ExUnit sandbox connection, so every tick raises ownership and logs a warning
# on an exact 60s period for the whole `mix test` run (CI run 33720395852:
# 05:51:06.88, 05:52:06.88, 05:53:06.88, 05:58:06.89, 06:03:06.90). Pure noise in
# every CI log, and a foreign statement inside every telemetry-counting test's
# window. Keep the boot-started singleton dormant in test — the sweeper's own
# tests drive the pure `sweep(now)` directly, and a test that WANTS the process
# starts its own instance via `start_supervised/1` under the sandbox owner.
# Same shape as the DrainWorker gate above. Defaults ON, so dev/prod are
# unaffected (`Barkpark.StudioChat.Supervisor.children/0` proves it).
config :barkpark, Barkpark.StudioChat.BlockedSweeper, enabled: false

# The host-vitals sampler ticks every 3 s and every Studio LiveView re-renders
# its footer from that tick with the MACHINE's live CPU/RAM/disk/load bytes, so
# a boot-started sampler makes any two renders of one page differ by bytes no
# test caused (BoardLiveTest reddened main run 36554218282 that way). Dormant in
# test: the footer shows the honest all-nil frame; `sample/0` / `snapshot/0`
# are tested directly. Defaults ON — dev/prod unchanged (task-31dc7c0068696546).
config :barkpark, Barkpark.HostVitals.Sampler, enabled: false

# Managed-runtime admission ceiling (Barkpark.StudioChat.RuntimeAdmission).
# The cap is NODE-GLOBAL: a lease count over the single shared
# `Barkpark.StudioChat.RecorderRegistry`, with a deliberately conservative
# production default of 3. In test that default is not a policy, it is a
# CONCURRENCY CEILING BELOW THE SUITE'S OWN FAN-OUT. 44 call sites across nine
# async test files call `Recorder.ensure/1` without an explicit limit, ExUnit
# runs `schedulers_online()` cases at once (4 on the CI runner, far more on a
# dev Mac), so the moment a fourth async test holds a Recorder while three
# others still do, `acquire/2` answers `{:error, {:managed_runtime_capacity, 3}}`
# and the fourth test reds — on whatever diff happens to be under it. Measured
# on `Elixir gate` runs 35515018409 (branch cli-r21k-dedupwall, a CLI diff) and
# 35249228901 (main), both failing `chat_live_test.exs:6661` with that exact
# tuple. Raise the ceiling out of the suite's reach here; prod/dev keep the 3.
# Tests that ASSERT backpressure are unaffected: they pass an explicit
# `managed_runtime_limit` in opts (opts win over app env, and an invalid 0 still
# falls back to the module's own @default_limit 3), or they
# `Application.put_env` their own cap per-test (chat_controller_test.exs, test
# "E2E capacity: a full admission pool answers 503 runtime_capacity + Retry-After").
config :barkpark, Barkpark.StudioChat.RuntimeAdmission, max_managed_runtimes: 128

# Site-deploy EXECUTOR (Barkpark.Sites.DeployRunner). Pin the classic in-process
# Port lifecycle in test: `:auto` would flip to the systemd transient-unit path
# on any host where `systemd-run` happens to resolve (some Linux CI images),
# making the stub-command tests host-dependent. The unit-path tests opt into
# `:systemd` explicitly with a stubbed launcher + is-active probe.
config :barkpark, Barkpark.Sites.DeployRunner, runner_mode: :port

# Content.DedupWall candidate-fetch TRIPWIRE. The wall's rescue answers a
# database outage and a bug in the wall itself with the same `{:degraded, …}`;
# that laundered a live FunctionClauseError in `maybe_filter_dataset/2` into a
# green 25-test suite. In test, a CODE-class error (FunctionClauseError,
# ArgumentError, MatchError …) re-raises instead; infra errors still degrade.
# Off everywhere else — prod keeps its fail-closed refusal rather than a 500.
config :barkpark, dedup_raise_on_code_errors: true

# Default Workspace / Default Project cache (Barkpark.Tenancy.DefaultScopeCache).
# OFF in test: the Ecto sandbox rolls every test back, so an entry that survived
# one test would hand the next a `%Workspace{}` whose row no longer exists — an
# order-dependent suite that fails somewhere far from the cause. Tests that
# exercise the cache turn it on for their own duration
# (test/barkpark_web/capabilities_no_db_test.exs).
config :barkpark, tenancy_default_scope_cache_ttl_ms: 0

# OFF in test for the same reason: a schema catalog kept across requests would
# outlive the sandbox that built it. `schema_catalog_cache_test.exs` turns it on.
config :barkpark, schema_catalog_cache: false

# OFF in test for the same reason: a connected mount must not take panes a
# dead render built inside another test's sandbox. `connect_handoff_test.exs`
# turns it on.
config :barkpark, studio_connect_handoff: false

# OFF in test: fixtures write documents without an announcement, and a census
# kept across tests would outlive its sandbox. `type_census_cache_test.exs`
# turns it on.
config :barkpark, type_census_cache: false

# OFF in test for the same reason: a GROQ result kept across tests would
# outlive its sandbox. `groq_result_cache_test.exs` turns it on.
config :barkpark, groq_result_cache: false

# Dedup candidate-fetch EXIT SEAM (Barkpark.Dedup.ScanSeam). Compiles a
# one-verb (`exit/1`) fault injector into the candidate fetch of BOTH dedup
# surfaces so the `catch :exit` arm — pool-checkout death, which arrives as an
# exit and not an exception — is falsifiable from a test. Read via
# `Application.compile_env/3`, so this key is the ONLY thing that can put that
# code in a build: nothing at runtime can turn it on, and no other config file
# sets it. See the module's moduledoc and
# test/barkpark/dedup/scan_seam_inertness_test.exs.
config :barkpark, dedup_scan_seam: true

# Quiz room join rate (owner ruling #59, `Barkpark.Quiz.Room`). Production
# defaults to a burst of 50 new players refilled at 5/s. The load and
# crossover tests join hundreds of players in a tight loop to exercise the
# cursor and heatmap paths, not the limiter, so the suite runs with the
# limiter effectively open. test/barkpark/quiz/room_flood_test.exs sets real
# values for its own (synchronous) duration.
config :barkpark, Barkpark.Quiz.Room, join_burst: 1_000_000, join_rate_per_sec: 1_000_000

# The canonical value-shape writes (#42/#43/#44) are ON in tests so the shape
# suites exercise them; the flag-off behaviour is pinned by synchronous tests
# that switch it off for their own duration (canonical_shape_writes_flag_test).
config :barkpark, canonical_shape_writes: true

# The finder's shared graph derivation keeps its result for 0 ms in tests:
# every test seeds its own corpus in a sandboxed transaction, and a result
# cached by one test must never be served to the next. Concurrent mounts
# still share one derivation (Barkpark.SingleFlight); the TTL itself is
# pinned in finder_graph_single_flight_test.exs.
config :barkpark, :finder_graph_ttl_ms, 0

# Barkpark's own test runs the publish wall, as every instance we run does
# (task-8edd8e147c648a36; the library default in config.exs is off).
config :barkpark, :authoring_wall, true

# Document view counts: no flush timer in tests. A test calls
# `Barkpark.Search.Views.flush/0` in its own process, which owns the sandbox
# connection the timer's process would not have.
config :barkpark, Barkpark.Search.Views, flush_interval_ms: nil

# The sandbox host family (BarkparkWeb.SandboxHost): hosts that serve untrusted
# bytes (Barkifact pages) and never Studio. Dev and test reserve
# `<label>.media.localhost`. Prod sets nothing here: it derives
# `{label}.media.<endpoint url host>` at runtime, and BARKPARK_SANDBOX_HOST
# overrides it in any env.
config :barkpark, :sandbox_host, "{label}.media.localhost"

# Barkifact's opaque-origin fallback (`Barkpark.Plugins.Barkifact.Frame`):
# with no sandbox host, serve a page's frame from Studio's own host in an
# opaque origin. A development aid only; unset elsewhere, so an instance
# without a sandbox host answers 503 instead of serving pages on Studio.
config :barkpark, :barkifact_opaque_fallback, true

# The publish-permission cutover (gh-36046), far out: the suite's fixtures mint
# `read,write` tokens and publish with them, and a suite that followed the
# calendar would turn red on the cutover day. Tests of the cutover set the
# date they need (`publish_permission_test.exs`).
config :barkpark, :publish_permission_cutover, ~U[2999-01-01 00:00:00Z]
