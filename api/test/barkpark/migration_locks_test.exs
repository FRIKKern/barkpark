defmodule Barkpark.MigrationLocksTest do
  @moduledoc """
  A long read during an update must not stop saves.

  Real connections to a scratch database, and the migration on a FRESH BEAM
  (`:peer`), set up as `release/migrate_statement_timeout_test.exs` sets up its
  peer: the test node's own repo is the SQL sandbox. No test measures seconds.
  Each step waits for the database to say that the one before it has happened,
  so a slow machine makes the test slower and never red.

    * the reader is a transaction that has read `documents_probe` and stays open
    * the migration adds a column to that table
    * the save is an insert into it, sent while the migration waits, and seen
      standing in the queue behind it

  Without the limit the save cannot finish before the reader does.
  """

  use ExUnit.Case, async: false

  @moduletag :tmp_dir

  @repo Barkpark.Repo
  # Far longer than any step takes. Reached only when a step never happens.
  @never 30_000

  setup %{tmp_dir: tmp_dir} do
    version = System.unique_integer([:positive])

    config =
      Application.fetch_env!(:barkpark, @repo)
      |> Keyword.drop([:pool, :pool_size, :ownership_timeout, :queue_target, :queue_interval])
      |> Keyword.merge(
        database: "barkpark_migration_locks_#{version}",
        pool: DBConnection.ConnectionPool,
        priv: relative_to_app_dir(tmp_dir)
      )

    :ok = Ecto.Adapters.Postgres.storage_up(config)
    on_exit(fn -> Ecto.Adapters.Postgres.storage_down(config) end)

    [reader, saver, watcher] = for _ <- 1..3, do: connect!(config)
    Postgrex.query!(saver, "CREATE TABLE documents_probe (id bigserial, title text)", [])

    {:ok, peer, _node} =
      :peer.start_link(%{
        name: :peer.random_name(),
        connection: :standard_io,
        args: [~c"-pa" | :code.get_path()]
      })

    on_exit(fn -> try_stop(peer) end)
    seed_peer_config(peer, config)

    {:ok,
     peer: peer,
     dir: Path.join(tmp_dir, "migrations"),
     version: version,
     reader: reader,
     saver: saver,
     watcher: watcher}
  end

  for path <- [:release, :mix] do
    test "#{path}: a save sent while a change waits for a long read finishes before the read does",
         ctx do
      write_migration!(ctx, "alter table(:documents_probe), do: add(:extra, :text)")
      # Long enough to see the save in the queue before the change gives up.
      limit!(ctx.peer, lock_timeout_ms: 3_000, pause_ms: 100, attempts: 1_000)

      {read_done, migration, save} = read_then_migrate_then_save(ctx, unquote(path))

      # The reader is still open here. That is the whole point.
      assert match?({:ok, {:ok, %Postgrex.Result{num_rows: 1}}}, Task.yield(save, @never)),
             "the save waited for the long read"

      refute applied?(ctx), "the change cannot be done while the read is open"

      read_done.()
      assert Task.await(migration, @never) == :ok
      assert applied?(ctx)
      assert column?(ctx, "extra")

      assert %{rows: [["saved during the read"]]} =
               Postgrex.query!(ctx.saver, "SELECT title FROM documents_probe", [])
    end
  end

  test "gives up after the last try, and leaves the database as it was", ctx do
    write_migration!(ctx, """
    #{count_try()}
    create table(:made_before_the_wait), do: add(:x, :text)
    alter table(:documents_probe), do: add(:extra, :text)
    """)

    limit!(ctx.peer, lock_timeout_ms: 200, pause_ms: 50, attempts: 2)
    read_done = open_reader(ctx)

    assert Task.await(start_migration(ctx, :release), @never) == {:error, :lock_not_available}
    assert tries(ctx) == 2

    refute applied?(ctx)
    refute column?(ctx, "extra")
    assert table(ctx, "made_before_the_wait") == nil, "half a change was left behind"

    # Run again when the read is over, as an operator would.
    read_done.()
    assert Task.await(start_migration(ctx, :release), @never) == :ok
    assert applied?(ctx)
    assert table(ctx, "made_before_the_wait") == "made_before_the_wait"
  end

  test "another error is raised at once, not tried again", ctx do
    write_migration!(ctx, """
    #{count_try()}
    execute("SELECT no_such_column FROM documents_probe", "SELECT 1")
    """)

    limit!(ctx.peer, lock_timeout_ms: 200, pause_ms: 50, attempts: 5)

    assert Task.await(start_migration(ctx, :release), @never) == {:error, :undefined_column}
    assert tries(ctx) == 1
  end

  test "a change outside a transaction is left alone: no limit, and no new try", ctx do
    write_migration!(
      ctx,
      """
      #{count_try()}
      execute("CREATE TABLE first_step (id int)", "SELECT 1")
      execute(fn ->
        repo().transaction(fn ->
          :persistent_term.put(:inner, repo().query!("SHOW lock_timeout").rows)
          # Refused by a limit of its own. What came before it still stands.
          repo().query!("SET LOCAL lock_timeout = '200ms'")
          repo().query!("ALTER TABLE documents_probe ADD COLUMN extra text")
        end)
      end, fn -> :ok end)
      """,
      attributes: "@disable_ddl_transaction true\n@disable_migration_lock true"
    )

    limit!(ctx.peer, lock_timeout_ms: 200, pause_ms: 50, attempts: 5)
    read_done = open_reader(ctx)

    # A second try would fail on `first_step`, which the first one left behind.
    assert Task.await(start_migration(ctx, :release), @never) == {:error, :lock_not_available}
    assert tries(ctx) == 1
    assert :peer.call(ctx.peer, :persistent_term, :get, [:inner, :not_run]) == [["0"]]
    assert table(ctx, "first_step") == "first_step"
    refute applied?(ctx)
    read_done.()
  end

  test "the limit is 5 seconds, a migration may set its own, and an index build has none", ctx do
    show = fn key ->
      "execute(fn -> :persistent_term.put(#{inspect(key)}, repo().query!(\"SHOW lock_timeout\").rows) end, fn -> :ok end)"
    end

    write_migration!(ctx, show.(:usual), name: "Usual", offset: 0)

    # Also after a transaction inside the migration's own.
    write_migration!(
      ctx,
      ~s|execute("SET LOCAL lock_timeout = '9s'", "SELECT 1")\n| <>
        ~s|execute(fn -> repo().transaction(fn -> repo().query!("SELECT 1") end) end, fn -> :ok end)\n| <>
        show.(:its_own),
      name: "ItsOwn",
      offset: 1
    )

    write_migration!(ctx, show.(:index_build),
      name: "IndexBuild",
      offset: 2,
      attributes: "@disable_ddl_transaction true\n@disable_migration_lock true"
    )

    assert Task.await(start_migration(ctx, :release), @never) == :ok

    read = fn key -> :peer.call(ctx.peer, :persistent_term, :get, [key, :not_run]) end
    assert read.(:usual) == [["5s"]]
    assert read.(:its_own) == [["9s"]]
    assert read.(:index_build) == [["0"]]

    assert :peer.call(ctx.peer, Application, :get_env, [:barkpark, :migration_lock_timeout_ms]) ==
             nil,
           "the limit outlived the migration run"
  end

  test "a transaction such a change opens in another process is left alone too", ctx do
    write_migration!(
      ctx,
      """
      #{count_try()}
      execute("CREATE TABLE first_step (id int)", "SELECT 1")
      execute(fn ->
        task = Task.async(fn ->
          try do
            Barkpark.Repo.transaction(fn ->
              :persistent_term.put(:inner, Barkpark.Repo.query!("SHOW lock_timeout").rows)
              Barkpark.Repo.query!("LOCK TABLE documents_probe IN ACCESS EXCLUSIVE MODE NOWAIT")
            end)
          rescue
            error in Postgrex.Error -> error.postgres.code
          end
        end)
        # Refused there, and taken care of. What fails is something else.
        :lock_not_available = Task.await(task)
        repo().query!("SELECT no_such_column FROM documents_probe")
      end, fn -> :ok end)
      """,
      attributes: "@disable_ddl_transaction true\n@disable_migration_lock true"
    )

    limit!(ctx.peer, lock_timeout_ms: 200, pause_ms: 50, attempts: 5)
    read_done = open_reader(ctx)

    assert Task.await(start_migration(ctx, :release), @never) == {:error, :undefined_column}
    assert tries(ctx) == 1
    assert :peer.call(ctx.peer, :persistent_term, :get, [:inner, :not_run]) == [["0"]]
    read_done.()
  end

  describe "a new try" do
    # A refused lock in Ecto's own transaction leaves this mark.
    @mark :migration_lock_refused

    test "comes after a refused lock in Ecto's own transaction" do
      assert runs(:lock_not_available, true) == 3
    end

    test "does not come after another error, whatever was refused before it" do
      assert runs(:undefined_column, true) == 1
    end

    test "does not come after a lock refused elsewhere" do
      assert runs(:lock_not_available, false) == 1
    end

    defp runs(code, mark) do
      counter = :counters.new(1, [])
      before = Application.fetch_env(:barkpark, @mark)

      on_exit(fn ->
        case before do
          {:ok, value} -> Application.put_env(:barkpark, @mark, value)
          :error -> Application.delete_env(:barkpark, @mark)
        end
      end)

      assert_raise Postgrex.Error, fn ->
        ExUnit.CaptureLog.capture_log(fn ->
          Barkpark.MigrationLocks.run(
            fn ->
              :counters.add(counter, 1, 1)
              if mark, do: Application.put_env(:barkpark, @mark, true)

              raise %Postgrex.Error{
                postgres: %{code: code, pg_code: "x", severity: "ERROR", message: "refused"}
              }
            end,
            pause_ms: 1,
            attempts: 3
          )
        end)
      end

      assert Application.get_env(:barkpark, @mark) == nil
      :counters.get(counter, 1)
    end
  end

  test "outside a migration run a transaction keeps the server's own lock limit" do
    fun = fn -> :unchanged end
    assert Barkpark.MigrationLocks.bound(fun, @repo) == fun
  end

  # ── the three sessions ──────────────────────────────────────────────────

  defp read_then_migrate_then_save(ctx, path) do
    read_done = open_reader(ctx)
    migration = start_migration(ctx, path)

    wait_until(ctx, "SELECT count(*) > 0 FROM pg_locks l JOIN pg_class c ON c.oid = l.relation
      WHERE c.relname = 'documents_probe' AND l.mode = 'AccessExclusiveLock' AND NOT l.granted")

    save =
      Task.async(fn ->
        Postgrex.query(
          ctx.saver,
          "INSERT INTO documents_probe (title) VALUES ('saved during the read')",
          [],
          timeout: :infinity
        )
      end)

    wait_until(ctx, "SELECT count(*) > 0 FROM pg_locks l JOIN pg_class c ON c.oid = l.relation
      WHERE c.relname = 'documents_probe' AND l.mode = 'RowExclusiveLock' AND NOT l.granted")

    {read_done, migration, save}
  end

  defp count_try do
    "execute(fn -> :persistent_term.put(:tries, :persistent_term.get(:tries, 0) + 1) end, fn -> :ok end)"
  end

  defp tries(ctx), do: :peer.call(ctx.peer, :persistent_term, :get, [:tries, 0])

  # Returns a function that ends the read.
  defp open_reader(%{reader: reader}) do
    test = self()

    task =
      Task.async(fn ->
        Postgrex.transaction(
          reader,
          fn conn ->
            Postgrex.query!(conn, "SELECT count(*) FROM documents_probe", [])
            send(test, :reading)

            receive do
              :done -> :ok
            end
          end,
          timeout: :infinity
        )
      end)

    assert_receive :reading, @never

    fn ->
      send(task.pid, :done)
      Task.await(task, @never)
    end
  end

  defp start_migration(%{peer: peer, dir: dir}, path) do
    Task.async(fn ->
      try do
        migrate(peer, dir, path)
        :ok
      catch
        :error, %Postgrex.Error{postgres: %{code: code}} -> {:error, code}
        :error, {:exception, %Postgrex.Error{postgres: %{code: code}}, _} -> {:error, code}
      end
    end)
  end

  defp migrate(peer, _dir, :release),
    do: :peer.call(peer, Barkpark.Release, :migrate, [], :infinity)

  defp migrate(peer, dir, :mix) do
    {:ok, _} = :peer.call(peer, Application, :ensure_all_started, [:mix])
    :ok = :peer.call(peer, Mix.TasksServer, :put, [{:task, "app.config", nil}])
    args = ["-r", "Barkpark.Repo", "--quiet", "--migrations-path", dir]

    :peer.call(
      peer,
      Mix.Tasks.Barkpark.Migrate,
      :run,
      [args, &Mix.Tasks.Ecto.Migrate.run/1, [priv_root: Path.dirname(dir)]],
      :infinity
    )
  end

  # ── reading the database ────────────────────────────────────────────────

  defp wait_until(ctx, sql, deadline \\ System.monotonic_time(:millisecond) + @never) do
    case Postgrex.query!(ctx.watcher, sql, []).rows do
      [[true]] ->
        :ok

      _ ->
        assert System.monotonic_time(:millisecond) < deadline, "this never became true: #{sql}"
        Process.sleep(20)
        wait_until(ctx, sql, deadline)
    end
  end

  defp applied?(ctx) do
    table(ctx, "schema_migrations") != nil and
      Postgrex.query!(ctx.watcher, "SELECT count(*) FROM schema_migrations", []).rows == [[1]]
  end

  defp table(ctx, name),
    do: Postgrex.query!(ctx.watcher, "SELECT to_regclass($1)::text", [name]).rows |> hd() |> hd()

  defp column?(ctx, name) do
    sql =
      "SELECT count(*) = 1 FROM information_schema.columns WHERE table_name = 'documents_probe' AND column_name = $1"

    Postgrex.query!(ctx.watcher, sql, [name]).rows == [[true]]
  end

  # ── set-up ──────────────────────────────────────────────────────────────

  defp connect!(config) do
    {:ok, conn} =
      config
      |> Keyword.take([:hostname, :port, :username, :password, :database, :socket_dir])
      |> Postgrex.start_link()

    conn
  end

  defp limit!(peer, opts),
    do: :ok = :peer.call(peer, Application, :put_env, [:barkpark, Barkpark.MigrationLocks, opts])

  defp write_migration!(%{dir: dir, version: version}, body, opts \\ []) do
    name = Keyword.get(opts, :name, "Change")
    version = version + Keyword.get(opts, :offset, 0)
    File.mkdir_p!(dir)

    File.write!(Path.join(dir, "#{version}_#{Macro.underscore(name)}.exs"), """
    defmodule Barkpark.MigrationLocksProbe.#{name}#{version} do
      use Ecto.Migration
      #{Keyword.get(opts, :attributes, "")}

      def change do
        #{body}
      end
    end
    """)
  end

  # `Ecto.Migrator.migrations_path/2` joins `:priv` UNDER the app dir, so an
  # absolute tmp path has to be spelled relative to it.
  defp relative_to_app_dir(abs) do
    ups = Application.app_dir(:barkpark) |> Path.split() |> tl() |> Enum.map(fn _ -> ".." end)
    Path.join(ups ++ tl(Path.split(abs)))
  end

  defp seed_peer_config(peer, repo_config) do
    for {app, _, _} <- Application.loaded_applications() do
      _ = :peer.call(peer, :application, :load, [app])
    end

    env =
      for {app, _, _} <- Application.loaded_applications(),
          do: {app, Application.get_all_env(app)}

    :ok = :peer.call(peer, Application, :put_all_env, [env])
    :ok = :peer.call(peer, Application, :put_env, [:barkpark, @repo, repo_config])
  end

  defp try_stop(peer) do
    :peer.stop(peer)
  catch
    _, _ -> :ok
  end
end
