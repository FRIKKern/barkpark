defmodule Barkpark.MigrationLocks do
  @moduledoc """
  Keeps a database change from holding up saves.

  `ALTER TABLE documents ...` needs the table to itself for an instant. If
  another session is in the middle of a long read of it, the change waits, and
  Postgres puts every later request for that table BEHIND the waiting change.
  Saves then stand still for as long as the read lasts, although neither the
  read nor the save would have blocked the other.

  So during a migration run a transaction waits at most 5 seconds for a lock.
  Then it gives up, the queued saves go through, and the run tries again after
  a pause. A change that is refused is rolled back whole. Changes finished
  before it stay finished, and the next try starts at the refused one.

  After the last try, about three minutes, the run raises the database's own
  error (`55P03`). The update stops there, before the new version is started:
  `scripts/deploy-rebuild.sh` and `deploy/instance-deploy.sh` exit 13 and leave
  the version in use running, and `api/entrypoint.sh` ends, so the container is
  started again and tries once more.

  ## Where it applies

  `run/2` wraps both migrate paths, `Barkpark.Release.migrate/1` and
  `Mix.Tasks.Barkpark.Migrate`. While it runs, `Barkpark.Repo` puts
  `SET LOCAL lock_timeout` first in every transaction it opens. No migration
  file has to ask for it. A migration that sets its own `lock_timeout` keeps
  it, because that statement comes later.

  A migration with `@disable_ddl_transaction true` is NOT limited. It exists
  for `CREATE INDEX CONCURRENTLY`, which does not block saves while it waits,
  and which leaves an invalid index behind when it is cancelled.
  """

  require Logger

  @env_key :migration_lock_timeout_ms
  @defaults [lock_timeout_ms: 5_000, pause_ms: 10_000, attempts: 12]

  @doc """
  Run `fun` with the lock limit on, and again after a pause when a lock was
  refused. `fun` must be safe to repeat, as an Ecto migration run is: it starts
  at the first change that is not recorded as done.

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
      if previous,
        do: Application.put_env(:barkpark, @env_key, previous),
        else: Application.delete_env(:barkpark, @env_key)
    end
  end

  defp attempt(fun, number, opts) do
    fun.()
  rescue
    error in Postgrex.Error ->
      cond do
        not lock_refused?(error) ->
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
  Outside a migration run it returns its argument unchanged.
  """
  @spec bound(fun() | Ecto.Multi.t(), module()) :: fun() | Ecto.Multi.t()
  def bound(fun_or_multi, repo) do
    ms = Application.get_env(:barkpark, @env_key)

    # Not in a nested transaction: the migration may have set its own limit.
    if is_integer(ms) and ms > 0 and not repo.in_transaction?(),
      do: bound(fun_or_multi, repo, ms),
      else: fun_or_multi
  end

  defp bound(fun, repo, ms) when is_function(fun, 0) do
    fn ->
      set!(repo, ms)
      fun.()
    end
  end

  defp bound(fun, repo, ms) when is_function(fun, 1) do
    fn given ->
      set!(repo, ms)
      fun.(given)
    end
  end

  defp bound(%Ecto.Multi{} = multi, repo, ms) do
    Ecto.Multi.new()
    |> Ecto.Multi.run({__MODULE__, :lock_timeout}, fn _repo, _changes ->
      {:ok, set!(repo, ms)}
    end)
    |> Ecto.Multi.append(multi)
  end

  # `SET` takes no bind parameters. The value is an integer from this module's
  # own options, never input.
  # sobelow_skip ["SQL.Query"]
  defp set!(repo, ms) when is_integer(ms) do
    repo.query!("SET LOCAL lock_timeout = '#{ms}ms'")
    :ok
  end
end
