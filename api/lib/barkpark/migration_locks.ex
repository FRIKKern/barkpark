defmodule Barkpark.MigrationLocks do
  @moduledoc """
  Keeps a database change from holding up saves.

  `ALTER TABLE documents ...` needs the table to itself for an instant. If
  another session is in the middle of a long read of it, the change waits, and
  Postgres puts every later request for that table BEHIND the waiting change.
  Saves then stand still for as long as the read lasts, although neither the
  read nor the save would have blocked the other.

  So a change that runs in a transaction, as they do by default, waits at most
  5 seconds for a lock. Then it gives up, the queued saves go through, and the
  run tries again after a pause. A change that is refused is rolled back whole.
  Changes finished before it stay finished, and the next try starts at the
  refused one.

  After the last try, about three minutes, the run raises the database's own
  error (`55P03`). The update stops there, before the new version is started:
  `scripts/deploy-rebuild.sh` and `deploy/instance-deploy.sh` exit 13 and leave
  the version in use running, and `api/entrypoint.sh` ends, so the container is
  started again and tries once more.

  ## Where it applies

  `run/2` wraps both migrate paths, `Barkpark.Release.migrate/1` and
  `Mix.Tasks.Barkpark.Migrate`. While it runs, `Barkpark.Repo` puts
  `SET LOCAL lock_timeout` first in the transaction Ecto opens for a migration.
  No migration file has to ask for it. A migration that sets its own
  `lock_timeout` keeps it, because that statement comes later.

  ## Where it does not

  A migration with `@disable_ddl_transaction true` is left alone: no limit, and
  no new try. Nothing rolls it back whole, so a new try would run its first
  steps twice. That is right for an index build that runs beside the saves
  (`CONCURRENTLY`), which does not hold them up while it waits. It is wrong for
  anything else, so `test/barkpark/migration_outside_transaction_test.exs`
  allows only such index builds there. Some older migrations also alter a table
  or a trigger outside a transaction. They are listed in that test, and a
  database that has yet to run them can still have saves wait behind them.
  """

  require Logger

  @env_key :migration_lock_timeout_ms
  @refused_key :migration_lock_refused
  @defaults [lock_timeout_ms: 5_000, pause_ms: 10_000, attempts: 12]

  @doc """
  Run `fun` with the lock limit on, and again after a pause when a change in a
  transaction was refused a lock. `fun` must be safe to repeat, as an Ecto
  migration run is: it starts at the first change that is not recorded as done.

  `opts` (`:lock_timeout_ms`, `:pause_ms`, `:attempts`) override
  `config :barkpark, Barkpark.MigrationLocks`, which tests use.
  """
  @spec run((-> result), keyword()) :: result when result: term()
  def run(fun, opts \\ []) when is_function(fun, 0) do
    opts =
      @defaults
      |> Keyword.merge(Application.get_env(:barkpark, __MODULE__, []))
      |> Keyword.merge(opts)

    previous = Application.get_env(:barkpark, @env_key)
    Application.put_env(:barkpark, @env_key, opts[:lock_timeout_ms])

    try do
      attempt(fun, 1, opts)
    after
      Application.delete_env(:barkpark, @refused_key)

      if previous,
        do: Application.put_env(:barkpark, @env_key, previous),
        else: Application.delete_env(:barkpark, @env_key)
    end
  end

  defp attempt(fun, number, opts) do
    Application.delete_env(:barkpark, @refused_key)
    fun.()
  rescue
    error in Postgrex.Error ->
      cond do
        # Only a change that `limited/3` saw refused is known to be undone whole.
        not Application.get_env(:barkpark, @refused_key, false) ->
          reraise error, __STACKTRACE__

        number >= opts[:attempts] ->
          Logger.error(
            "The database change was not made: another session held a table it needs, " <>
              "in all #{number} tries. The database is as it was before this change. " <>
              "Run the migration again when that session is done."
          )

          reraise error, __STACKTRACE__

        true ->
          Logger.warning(
            "Another session holds a table this database change needs. " <>
              "Nothing was changed. Saves go first, then try #{number + 1} of #{opts[:attempts]}."
          )

          Process.sleep(opts[:pause_ms])
          reloading(fn -> attempt(fun, number + 1, opts) end)
      end
  end

  # Ecto reads the migration files again on each try. Without this every try
  # prints "redefining module" for each file it had already read.
  defp reloading(fun) do
    previous = Code.get_compiler_option(:ignore_module_conflict)
    Code.put_compiler_option(:ignore_module_conflict, true)

    try do
      fun.()
    after
      Code.put_compiler_option(:ignore_module_conflict, previous)
    end
  end

  defp lock_refused?(%Postgrex.Error{postgres: %{code: :lock_not_available}}), do: true
  defp lock_refused?(_error), do: false

  @doc """
  Called by `Barkpark.Repo.prepare_transaction/2` for every transaction.
  Changes only the one Ecto opens around a migration, during a migration run.
  Any other comes back as it was, also one that a migration opens itself.
  """
  @spec bound(fun() | Ecto.Multi.t(), module()) :: fun() | Ecto.Multi.t()
  def bound(fun_or_multi, repo) do
    ms = Application.get_env(:barkpark, @env_key)

    if is_integer(ms) and ms > 0 and is_function(fun_or_multi, 0) and not in_a_migration?(),
      do: fn -> limited(fun_or_multi, repo, ms) end,
      else: fun_or_multi
  end

  defp limited(fun, repo, ms) do
    set!(repo, ms)
    fun.()
  rescue
    error in Postgrex.Error ->
      if lock_refused?(error), do: Application.put_env(:barkpark, @refused_key, true)
      reraise error, __STACKTRACE__
  end

  # Ecto opens a migration's transaction before it starts the migration's code.
  # A transaction opened from inside that code is the migration's own.
  defp in_a_migration? do
    is_atom(Ecto.Migration.direction())
  rescue
    RuntimeError -> false
  end

  # `SET` takes no bind parameters. The value is an integer from this module's
  # own options, never input.
  # sobelow_skip ["SQL.Query"]
  defp set!(repo, ms) when is_integer(ms) do
    repo.query!("SET LOCAL lock_timeout = '#{ms}ms'", [], log: false)
    :ok
  end
end
