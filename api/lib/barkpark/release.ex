defmodule Barkpark.Release do
  @moduledoc "Release tasks (run migrations without Mix)."

  @app :barkpark

  @doc """
  Run every pending migration in the enabled directory set
  (`run_migrations/2`) against each repo, started repo-only by
  `Ecto.Migrator.with_repo/3`.

  `bin/barkpark eval "Barkpark.Release.migrate()"` calls it with no options.
  The options exist for the fixture-plugin test: `:with_repo` replaces
  `Ecto.Migrator.with_repo/3` (a running test repo must not be restarted), and
  the rest goes to `run_migrations/2`.

  A change that runs in a transaction waits at most 5 seconds for a table
  another session is using, and is then tried again (`Barkpark.MigrationLocks`).
  """
  def migrate(opts \\ []) do
    load_app()
    {with_repo, run_opts} = Keyword.pop(opts, :with_repo, &Ecto.Migrator.with_repo/3)

    for repo <- repos() do
      {:ok, _, _} =
        Barkpark.MigrationLocks.run(fn ->
          with_statement_timeout_lifted(repo, fn ->
            with_repo.(
              repo,
              fn repo ->
                check_release_capture_secret!(repo)
                run_migrations(repo, run_opts)
              end,
              []
            )
          end)
        end)
    end
  end

  @release_capture_migration 20_260_719_020_100

  @doc """
  Stop before any migration runs when the database still needs migration
  20260719020100 and BARKPARK_RELEASE_CAPTURE_HMAC_SECRET is missing or
  shorter than 32 bytes.

  That migration stores a hash of the secret and raises without it.
  runtime.exs only warns about the secret, so on a fresh database the
  container used to apply every earlier migration, then crash on that one
  with a message that does not name the setting. A database that already
  applied the migration does not need the secret to migrate, so this returns
  `:ok` there and an existing instance keeps booting.

  `:secret` and `:migrated_versions` exist for tests. The database is read
  only when the secret is unusable.
  """
  @spec check_release_capture_secret!(Ecto.Repo.t(), keyword()) :: :ok
  def check_release_capture_secret!(repo, opts \\ []) do
    secret =
      Keyword.get_lazy(opts, :secret, fn ->
        Application.get_env(@app, :cycle_release_capture_hmac_secret)
      end)

    if is_binary(secret) and byte_size(secret) >= 32 do
      :ok
    else
      versions =
        Keyword.get_lazy(opts, :migrated_versions, fn -> Ecto.Migrator.migrated_versions(repo) end)

      if @release_capture_migration in versions do
        :ok
      else
        raise """
        required settings are missing:
          BARKPARK_RELEASE_CAPTURE_HMAC_SECRET is not set or is shorter than 32 bytes
        This database has not applied migration 20260719020100, which needs it, \
        so no migration ran. Generate one with openssl rand -base64 32, set it, \
        and restart. bp instance init writes it. #{Barkpark.SetupDocs.see(:settings_file)}
        """
      end
    end
  end

  @doc """
  Run `fun` with `statement_timeout` lifted to `"0"` in the startup parameters
  of `repo` (or of each repo in a list), then restore the previous app env.

  Both migrate paths go through it: `migrate/1` here, and
  `Mix.Tasks.Barkpark.Migrate` (what `mix ecto.migrate` is aliased to, and what
  `make migrate` / `scripts/deploy-rebuild.sh` run on the prod box).

  WHY: prod's repo config (config/runtime.exs) sends
  `parameters: [statement_timeout: "30s"]` as a Postgrex startup parameter,
  and `Ecto.Migrator.with_repo/3` starts the repo from that same config — so
  without this a backfill or a `CREATE INDEX CONCURRENTLY` that Postgres
  CANCELS at 30 s leaves an INVALID index behind. A migration is an
  operator-supervised, offline-shaped step: its bound is the deploy window,
  not a request budget.

  WHY THE APP ENV, not a `with_repo/3` option: ecto_sql 3.13.5's
  `with_repo/3` reads only `:mode` and `:pool_size` from its third argument
  and starts the repo as `repo.start_link(pool_size: pool_size)`
  (deps/ecto_sql/lib/ecto/migrator.ex, `ensure_repo_started/2`). A
  `parameters:` passed there was silently dropped, and migrations ran under
  the 30 s wall (measured: "30s", test/barkpark/release/
  migrate_statement_timeout_test.exs). `repo.start_link/1` DOES read the
  repo's app env, so the override is merged into it for the duration of the
  call — `statement_timeout` only; any other startup parameter is kept — and
  the previous env is restored afterwards, raise or not.

  It also sets the repo's `:timeout` to `:infinity` for the same call.
  `repo().checkout/1` with no options takes its `:timeout` from the repo
  config (`Ecto.Adapters.SQL` appends the adapter meta's
  `Keyword.take(config, [:timeout, ...])` to the caller's options), and
  DBConnection disconnects a connection held past it (`DBConnection.Holder`,
  default 15_000 ms). A `timeout: :infinity` on each query inside the checkout
  does not move that deadline. On 2026-10-30 gyl's deploy failed with exit 13
  when `20261027020000_add_revisions_doc_history_index` was cut off after
  15 s while it built an index on a 1.9 GB `revisions` table
  (test/barkpark/release/migrate_checkout_timeout_test.exs).

  Scope: it only reaches a repo that `fun` STARTS. A repo already running
  (the test node's sandbox repo) keeps the connections it has.
  """
  @spec with_statement_timeout_lifted(module() | [module()], (-> result)) :: result
        when result: term()
  def with_statement_timeout_lifted(repos, fun) when is_list(repos) do
    repos
    |> Enum.reduce(fun, fn repo, inner -> fn -> with_statement_timeout_lifted(repo, inner) end end)
    |> then(& &1.())
  end

  def with_statement_timeout_lifted(repo, fun) when is_atom(repo) and is_function(fun, 0) do
    previous = Application.get_env(@app, repo)
    config = previous || []
    parameters = Keyword.put(config[:parameters] || [], :statement_timeout, "0")

    Application.put_env(
      @app,
      repo,
      config |> Keyword.put(:parameters, parameters) |> Keyword.put(:timeout, :infinity)
    )

    try do
      fun.()
    after
      if previous == nil,
        do: Application.delete_env(@app, repo),
        else: Application.put_env(@app, repo, previous)
    end
  end

  @doc """
  Apply every pending migration in `Barkpark.MigrationPaths.enabled/1` to
  `repo`: the core directory plus the migrations folder of each plugin and
  capability switched on by `BARKPARK_PLUGINS` and `BARKPARK_CAPABILITIES_OFF`.

  `migrate/1` runs this inside `Ecto.Migrator.with_repo/3`. With no plugin or
  capability folder holding migrations the list is the core directory alone,
  `Ecto.Migrator.migrations_path(repo)`, which is exactly what
  `Ecto.Migrator.run(repo, :up, all: true)` reads.

  `opts` takes the `Barkpark.MigrationPaths` options (`:priv_root`, `:plugins`,
  `:capability_enabled?`); anything else goes to `Ecto.Migrator.run/4`. Tests
  use both; `bin/barkpark eval "Barkpark.Release.migrate()"` passes none.
  """
  @spec run_migrations(Ecto.Repo.t(), keyword()) :: [integer()]
  def run_migrations(repo, opts \\ []) do
    {path_opts, migrator_opts} = Keyword.split(opts, [:priv_root, :plugins, :capability_enabled?])

    Ecto.Migrator.run(
      repo,
      Barkpark.MigrationPaths.enabled(path_opts),
      :up,
      Keyword.put(migrator_opts, :all, true)
    )
  end

  @doc """
  Assert the migrate step actually applied the tree: every migration version in
  the directories `Barkpark.MigrationPaths.enabled/1` returns (the release's
  `priv/repo/migrations` plus any enabled plugin or capability folder) is
  present in `schema_migrations`, and no two files claim the same version.
  Raises, naming the version, otherwise.

  The same `Barkpark.MigrationIntegrity.check/1` the test suite runs — a release
  has no `mix test` alias to migrate for it, so an operator runs this after
  `bin/barkpark eval 'Barkpark.Release.migrate()'`. It is NOT wired into boot:
  a node refusing to start is a worse outcome than a named failure an operator
  reads. Returns the checked/applied counts so the denominator is visible.
  """
  def verify_migrations! do
    load_app()

    for repo <- repos() do
      {:ok, counts, _} =
        Ecto.Migrator.with_repo(repo, fn started ->
          Barkpark.MigrationIntegrity.check!(repo: started)
        end)

      counts
    end
  end

  # `seed_script` is `priv_path_for/2`: the OTP app's own `:code.priv_dir`
  # joined with the compile-time literals "repo" and "seeds.exs". No runtime
  # input reaches `Code.eval_file/1`, and `seed/0` is an operator-invoked
  # release task (`bin/barkpark eval`), never a request path.
  #
  # Inline rather than a `.sobelow-skips` row on purpose: a baseline entry is
  # pinned to a LINE, so any edit above the call silently kills the waiver and
  # the finding returns as new — which is exactly how the row this replaces
  # (the `RCE.CodeModule` row for `seed/0`) died. The annotation binds by AST adjacency
  # and survives line moves.
  # sobelow_skip ["RCE.CodeModule"]
  def seed do
    # DELIBERATELY a booted tree, not `load_app/0`. Unlike migrate, the seed
    # bodies are ordinary application code: `Barkpark.Seeds.run/0` reaches
    # `Plugins.Bootstrap.register_all_schemas/0` (needs the live
    # `Plugins.Registry` GenServer, populated by the `SchemaBootstrap` boot
    # child), `Content.upsert_schema/2` and `Tenancy`/`Auth` writes (PubSub +
    # `Barkpark.TaskSupervisor` + `Barkpark.Vault`), and the codelist seeders.
    # Starting a hand-picked subset HERE would fork the boot order away from
    # `Barkpark.Application.child_specs/4` and silently change what a seeded
    # instance contains. api/** is auto-deploy-exposed (charter D9): the seed
    # RESULT must not move.
    #
    # `seed_boot!/0` is the NARROWING that comment used to defer ("tracked
    # separately"): it does not hand-pick children, it sets the boot mode and
    # lets the composition root FILTER its own canonical list — same children,
    # same order, minus the listener, with Oban inert. The crash storm this
    # module was filed for belongs entirely to `migrate/0`, which runs FIRST
    # and is what a first-ever boot hits against an empty schema.
    seed_boot!()

    for repo <- repos() do
      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn _repo ->
          seed_script = priv_path_for(repo, "seeds.exs")

          if File.regular?(seed_script) do
            Code.eval_file(seed_script)
          end
        end)
    end
  end

  @doc """
  Boot the tree the way a SEED eval must: everything `Barkpark.Seeds.run/0`
  reaches, and neither a listener nor a queue consumer.

  Sets `:barkpark, :boot_mode` to `:seed` BEFORE starting the app, so
  `Barkpark.Application.start/2` builds its children from
  `Barkpark.Application.child_specs/5` in `:seed` mode — the canonical list
  minus `BarkparkWeb.Endpoint`, with Oban started inert (`queues: false,
  plugins: false`). The seam lives in the composition root on purpose: picking
  a child subset HERE would fork the boot order from the canonical list and
  can silently change what a seeded instance contains (charter D9 — `api/**`
  is auto-deploy-exposed).

  Why not repo-only, the way `migrate/0` is: the seed bodies are ordinary
  application code. `Barkpark.Seeds.run/0` reaches
  `Plugins.Bootstrap.register_all_schemas/0` (needs the live `Plugins.Registry`
  GenServer, populated by the `SchemaBootstrap` boot child),
  `Content.upsert_schema/2` and `Tenancy`/`Auth` writes (PubSub +
  `Barkpark.TaskSupervisor` + `Barkpark.Vault` + the validation registries),
  and document mutations that call `Oban.insert/1`, which raises with no Oban
  instance running. An INERT Oban still accepts those inserts — the jobs stay
  queued for the serving node — while starting no producer and no plugin.

  `persistent: true` matters: `Application.load/1` (which
  `ensure_all_started/1` performs) re-applies the `.app` file's env over
  non-persistent values.
  """
  @spec seed_boot!() :: {:ok, [atom()]}
  def seed_boot! do
    Application.put_env(@app, :boot_mode, :seed, persistent: true)
    {:ok, _apps} = Application.ensure_all_started(@app)
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  @doc """
  Confirm a user's email on the operator's word, for an account whose
  confirmation mail cannot arrive (a seeded editor, a box with no SMTP):

      bin/barkpark eval 'Barkpark.Release.confirm_email("editor@example.com")'

  The release twin of `mix barkpark.user.confirm`. Boots the narrowed
  one-shot tree (`Barkpark.OneShot.boot!/0`: no listener, no Oban), so it runs
  beside the serving node. A confirmed account is invited, not reclaimed, when
  an admin seats it (owner ruling #7), so its password survives member-add.
  The password is kept: only confirm an account you created or whose owner
  you know. Delegates to `Barkpark.Accounts.confirm_user_by_operator/1`.
  """
  @spec confirm_email(String.t(), keyword()) ::
          {:ok, String.t()} | {:ok, String.t(), :already_confirmed} | {:error, :not_found}
  def confirm_email(email, opts \\ []) when is_binary(email) do
    Keyword.get(opts, :boot, &Barkpark.OneShot.boot!/0).()

    case Barkpark.Accounts.confirm_user_by_operator(email) do
      {:ok, user} -> {:ok, user.email}
      {:ok, user, :already_confirmed} -> {:ok, user.email, :already_confirmed}
      {:error, :not_found} = err -> err
    end
  end

  @doc """
  Mint an admin token from inside the release when the token file is lost.
  `bin/admin-token` (a release overlay) calls it:

      /app/bin/admin-token --label "admin (recovered)" --file /tmp/admin-token

  The release twin of `mix barkpark.admin_token`. `bin/barkpark eval` passes
  no arguments, so the overlay puts them in `BARKPARK_ADMIN_TOKEN_ARGV`, one
  per line. Boots the narrowed one-shot tree, then halts with the exit status
  of `Barkpark.Auth.AdminTokenRecovery.cli/1`.

  `:argv`, `:boot` and `:halt` exist for tests.
  """
  def admin_token(opts \\ []) do
    argv =
      Keyword.get_lazy(opts, :argv, fn ->
        System.get_env("BARKPARK_ADMIN_TOKEN_ARGV", "") |> String.split("\n", trim: true)
      end)

    Keyword.get(opts, :boot, &Barkpark.OneShot.boot!/0).()
    status = Barkpark.Auth.AdminTokenRecovery.cli(argv)
    Keyword.get(opts, :halt, &System.halt/1).(status)
  end

  @doc """
  Hash the media files born before `media_files.sha1` (task-b6e57c37f6928344),
  so upload dedupe and `GET /v1/media/:ds?sha1=` cover them too:

      bin/barkpark eval 'Barkpark.Release.backfill_media_sha1(dry_run: true)'
      bin/barkpark eval 'Barkpark.Release.backfill_media_sha1()'

  The release twin of `mix barkpark.media.backfill_sha1` (mix tasks are not in
  a release). Boots the narrowed one-shot tree like `confirm_email/2`, then
  delegates to `Barkpark.Media.backfill_sha1/1`: re-runnable, writes only
  `sha1`, counts an unreadable blob instead of failing. Options: `:dry_run`,
  `:batch`. Prints and returns `%{hashed:, missing:, remaining:}`.
  """
  @spec backfill_media_sha1(keyword()) :: %{
          hashed: non_neg_integer(),
          missing: non_neg_integer(),
          remaining: non_neg_integer()
        }
  def backfill_media_sha1(opts \\ []) do
    {boot, opts} = Keyword.pop(opts, :boot, &Barkpark.OneShot.boot!/0)
    boot.()

    stats = Barkpark.Media.backfill_sha1(opts)
    IO.puts("media sha1 backfill: #{inspect(stats)}")
    stats
  end

  @doc """
  Re-encrypt every Cloak field under the current `BARKPARK_CLOAK_KEY`, after a
  rotation that set `BARKPARK_CLOAK_KEY_PREVIOUS` and raised
  `BARKPARK_CLOAK_KEY_VERSION`
  (docs/setup/SELF-HOST-OPERATIONS.md#cloak-key):

      bin/barkpark eval 'Barkpark.Release.recloak()'

  Boots the narrowed one-shot tree like `backfill_media_sha1/1`, then runs
  `Barkpark.Release.Recloak.run/1` over the tables `Recloak.fields/0` lists.
  Prints and returns `{:ok, counts}` when every row opened, else
  `{:error, counts}`; remove the previous key only after `{:ok, _}`.
  """
  @spec recloak(keyword()) :: {:ok | :error, map()}
  def recloak(opts \\ []) do
    {boot, opts} = Keyword.pop(opts, :boot, &Barkpark.OneShot.boot!/0)
    boot.()

    result = Barkpark.Release.Recloak.run(opts)
    IO.puts("cloak re-encrypt: #{inspect(result)}")
    result
  end

  @doc """
  Store the title search folds of rows written before migration 20261016190000
  (`Barkpark.Search.SearchSlots.fill_title_folds/1`). An operator step: a dry
  run (the default) counts, `apply: true` writes in batches.

      bin/barkpark eval 'Barkpark.Release.fill_title_folds()'
      bin/barkpark eval 'Barkpark.Release.fill_title_folds(apply: true)'
  """
  def fill_title_folds(opts \\ []) do
    {boot, opts} = Keyword.pop(opts, :boot, &Barkpark.OneShot.boot!/0)
    boot.()

    stats = Barkpark.Search.SearchSlots.fill_title_folds(opts)
    IO.puts("title search folds: #{inspect(stats)}")
    stats
  end

  @doc """
  The prepared data step for task-fa5ccc714ad4a939: stamp `media_files.dataset_id`
  on legacy unstamped blobs (`Barkpark.Media.DatasetIdBackfill`). The OWNER runs
  it; a dry run (the default) writes nothing and prints the census.

      bin/barkpark eval 'Barkpark.Release.backfill_media_dataset_id()'
      bin/barkpark eval 'Barkpark.Release.backfill_media_dataset_id(apply: true, journal: "/var/tmp/media-ds.json")'

  Undo with `undo_media_dataset_id_backfill/1` and the same journal path.
  """
  def backfill_media_dataset_id(opts \\ []) do
    {boot, opts} = Keyword.pop(opts, :boot, &Barkpark.OneShot.boot!/0)
    boot.()

    report = Barkpark.Media.DatasetIdBackfill.run(opts)
    mode = if opts[:apply], do: "APPLIED (journal #{opts[:journal]})", else: "dry run"

    IO.puts(
      "media dataset_id backfill, #{mode}: null_rows=#{report.null_rows} " <>
        "groups=#{length(report.groups)} datasets_to_create=#{length(report.to_create)} " <>
        "unresolvable=#{length(report.unresolvable)} " <>
        "split_readers=#{length(report.split_readers)} (rows=#{Enum.sum(Enum.map(report.split_readers, & &1.rows))}, left unstamped) " <>
        "stamped=#{report.stamped} created=#{report.created}"
    )

    IO.puts("  positive control (one unstamped row): #{inspect(report.control)}")

    Enum.each(report.groups, fn g ->
      IO.puts(
        "  ws=#{g.workspace_id} project=#{g.project_id} dataset=#{inspect(g.dataset)} rows=#{g.rows} " <>
          "-> project=#{g.target_project_id} dataset_id=#{g.dataset_id || if(g.create?, do: "CREATE", else: "none")}" <>
          if(g.split_readers?, do: " SPLIT-READERS (left unstamped)", else: "")
      )
    end)

    Enum.each(report.skipped, &IO.puts("  skipped: #{inspect(&1)}"))
    report
  end

  @doc "Reverse `backfill_media_dataset_id(apply: true, journal: path)` from its journal."
  def undo_media_dataset_id_backfill(journal, opts \\ []) do
    {boot, opts} = Keyword.pop(opts, :boot, &Barkpark.OneShot.boot!/0)
    boot.()

    result = Barkpark.Media.DatasetIdBackfill.undo(journal, opts)
    IO.puts("media dataset_id backfill undone: #{inspect(result)}")
    result
  end

  @doc """
  The release twin of `mix barkpark.media.share_sweep` (#36425, item 3):
  `Barkpark.Media.Storage.ShareSweep.run/2` behind the one-shot boot. A dry
  run (the default) writes nothing; the report names folders, never tokens.
  Run it bare first and read the report, then with `apply: true`.

      bin/barkpark eval 'Barkpark.Release.media_share_sweep()'
      bin/barkpark eval 'Barkpark.Release.media_share_sweep(dataset: "production")'
      bin/barkpark eval 'Barkpark.Release.media_share_sweep(apply: true)'
  """
  def media_share_sweep(opts \\ []) do
    {boot, opts} = Keyword.pop(opts, :boot, &Barkpark.OneShot.boot!/0)
    boot.()

    result = Barkpark.Media.Storage.ShareSweep.run(opts)

    case result do
      %{stats: %{errors: [_ | _] = errors}} ->
        IO.puts("errors: " <> inspect(errors, pretty: true))

      _ ->
        :ok
    end

    result
  end

  @doc """
  The reviewed data step for pds-bl-stray-keys-on-acceptance-criteria:
  `Barkpark.Tasks.StrayCriterionKeys.run/1` behind the one-shot boot.

      bin/barkpark eval 'Barkpark.Release.clean_stray_criterion_keys()'             # dry run
      bin/barkpark eval 'Barkpark.Release.clean_stray_criterion_keys(apply: true)'

  Prints the counts and every action (dropped, folded, moved, reported).
  """
  def clean_stray_criterion_keys(opts \\ []) do
    {boot, opts} = Keyword.pop(opts, :boot, &Barkpark.OneShot.boot!/0)
    boot.()

    report = Barkpark.Tasks.StrayCriterionKeys.run(opts)

    IO.puts(
      "stray criterion keys (#{if opts[:apply], do: "APPLIED", else: "dry run"}): " <>
        "scanned=#{report.scanned} changed=#{report.changed} stale=#{report.stale}"
    )

    Enum.each(report.actions, &IO.puts("  " <> inspect(&1)))
    report
  end

  @doc """
  Remove plugin-owned blobs no document or revision names (#36382): runs the
  blob sweeper of every enabled plugin that declares one
  (`Barkpark.Plugins.Registry.collect_blob_sweepers/0`; today Barkifact's).
  A dry run (the default) deletes nothing and prints what an applied run would
  remove; blobs younger than `min_age_hours` (default 24, at least 1) are
  never touched. Returns `[{plugin_name, result}]`; `[]`, with a line that
  says so, when no enabled plugin sweeps blobs.

      bin/barkpark eval 'Barkpark.Release.sweep_plugin_blobs()'
      bin/barkpark eval 'Barkpark.Release.sweep_plugin_blobs(apply: true)'
  """
  def sweep_plugin_blobs(opts \\ []) do
    {boot, opts} = Keyword.pop(opts, :boot, &Barkpark.OneShot.boot!/0)
    boot.()

    case Barkpark.Plugins.Registry.collect_blob_sweepers() do
      [] ->
        IO.puts("plugin blob sweep: no enabled plugin sweeps blobs, nothing to do")
        []

      sweepers ->
        for {name, sweeper} <- sweepers do
          result = sweeper.run(opts)
          IO.puts(sweeper.describe(result))
          {name, result}
        end
    end
  end

  @doc """
  LOAD `:barkpark` without STARTING it.

  `Application.load/1` makes the app's environment (`:ecto_repos`, every
  `repo.config()`, `:code.priv_dir`) and its modules readable; it runs no
  `start/2` callback, so no supervision tree exists afterwards. That is the
  whole point: `bin/barkpark eval "Barkpark.Release.migrate()"` is the FIRST
  thing `entrypoint.sh` runs, against a database that on a first-ever boot has
  no tables at all. The previous `Application.ensure_all_started(@app)` booted
  the entire tree there — `BarkparkWeb.Endpoint`, `Oban`, the plugin tier — so
  a stranger's first log was a crash storm (`undefined_table` on `workspaces`
  and `plugin_settings`, `DrainWorker` terminating) emitted BEFORE the
  migrations that create those tables had run.

  The repo itself is started by `Ecto.Migrator.with_repo/3` at each call site:
  it starts `:ecto_sql` (plus `:start_apps_before_migration`) and the repo
  only, and stops what it started when the function returns. Repo-only is
  exactly what a migration needs.

  Public because it is the reusable "read config, start nothing" step for any
  one-shot task that then wraps its work in `Ecto.Migrator.with_repo/3`.
  Idempotent: an already-loaded app returns `:ok`.
  """
  @spec load_app() :: :ok
  def load_app do
    case Application.load(@app) do
      :ok -> :ok
      {:error, {:already_loaded, @app}} -> :ok
      {:error, reason} -> raise "could not load #{@app}: #{inspect(reason)}"
    end
  end

  @doc """
  Load AND start `:barkpark` — the full supervision tree.

  Superseded for `seed/0` by `seed_boot!/0`, which boots the same tree in
  `:seed` mode (no `BarkparkWeb.Endpoint`, Oban inert). Kept as the plain
  "load AND start everything" step for any other one-shot task, and so the
  release steps still differ by one obvious call: `load_app/0` starts nothing,
  `start_app/0` starts the FULL tree, `seed_boot!/0` starts the seed tree.
  """
  @spec start_app() :: {:ok, [atom()]} | {:error, term()}
  def start_app do
    Application.ensure_all_started(@app)
  end

  defp priv_path_for(repo, filename) do
    app = Keyword.get(repo.config(), :otp_app)
    priv_dir = "#{:code.priv_dir(app)}"
    Path.join([priv_dir, "repo", filename])
  end
end
