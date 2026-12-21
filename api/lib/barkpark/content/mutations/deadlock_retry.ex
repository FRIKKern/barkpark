defmodule Barkpark.Content.Mutations.DeadlockRetry do
  @moduledoc """
  Runs a whole mutate batch again when Postgres aborted it with a deadlock
  (40P01, `deadlock_detected`): at most three attempts (task-bb3d759d9354bae9,
  PENDING-mutate-retry).

  A batch writes its document rows first and takes the workspace's audit-chain
  lock only when it flushes its audit rows, as its last statement
  (`Barkpark.Audit.defer_emits/0`). A writer that holds the chain and then
  writes one of those rows closes a cycle, and Postgres aborts one of the two.
  Taking the chain at the start would serialize every write in a workspace, so
  the loser runs again instead, after a jittered pause (20–80 ms, then
  50–200 ms).

  The batch re-runs from the top, so its transaction must leave nothing
  outside the database before commit. It doesn't: broadcasts, webhooks and
  lifecycle after-hooks are queued per process and dropped on rollback
  (`Mutations.do_apply_mutations/3`'s rescue,
  `WriteScope.with_deferred_after_hooks/1`), the deferred audit rows are
  dropped (`Audit.finish_deferred(:rolled_back)`), and the advisories the lost
  attempt queued and the process read memo are reset here.

  Only 40P01 is retried. Inside a caller's own `Repo.transaction`
  (`Repo.in_transaction?/0` at entry) the deadlock aborted that transaction
  too, so nothing can run again: the error goes up as it came. Losing all three
  attempts answers the typed `{:error, :rev_mismatch}` (409) that the single
  retry before this answered, never 500 "unknown error (Postgrex.Error)".

  Telemetry, exported by `BarkparkWeb.Telemetry.prometheus_metrics/0`:

    * `[:barkpark, :mutate, :deadlock_retry]`: one per retry; `attempt` is the
      attempt that lost (1 or 2).
    * `[:barkpark, :mutate, :deadlock_exhausted]`: one per batch that lost and
      was not re-run; `reason` is `:attempts` or `:outer_transaction`.

  Both carry `dataset` and `workspace_id` in their metadata and log a warning
  with them. No document content is logged.
  """

  require Logger

  alias Barkpark.Content.{Warnings, WriteScope}
  alias Barkpark.Repo

  @attempts 3
  @backoff_ms %{1 => {20, 80}, 2 => {50, 200}}

  @doc """
  Runs `batch`, passing it the advisories snapshot taken before the first
  attempt, and runs it again after a deadlock as described above.
  """
  @spec run(String.t(), keyword(), (term() -> result)) :: result when result: term()
  def run(dataset, opts, batch) when is_function(batch, 1) do
    meta = %{dataset: dataset, workspace_id: Keyword.get(opts, :workspace_id) || "global"}
    attempt(batch, Warnings.snapshot(), meta, Repo.in_transaction?(), 1)
  end

  defp attempt(batch, warnings, meta, outer_tx?, n) do
    batch.(warnings)
  rescue
    e in Postgrex.Error ->
      if deadlock?(e) do
        after_deadlock(e, __STACKTRACE__, {batch, warnings, meta}, outer_tx?, n)
      else
        reraise(e, __STACKTRACE__)
      end
  end

  defp after_deadlock(e, stacktrace, {batch, warnings, meta}, outer_tx?, n) do
    cond do
      outer_tx? ->
        give_up(meta, n, :outer_transaction)
        reraise(e, stacktrace)

      n >= @attempts ->
        give_up(meta, n, :attempts)
        {:error, :rev_mismatch}

      true ->
        :telemetry.execute(
          [:barkpark, :mutate, :deadlock_retry],
          %{count: 1, attempt: n},
          Map.put(meta, :attempt, n)
        )

        Logger.warning(
          "[Mutations] deadlock_detected (40P01) on attempt #{n} of #{@attempts} " <>
            "(workspace=#{meta.workspace_id}, dataset=#{inspect(meta.dataset)}); retrying the batch"
        )

        Warnings.restore(warnings)
        WriteScope.reset_request_memo()
        {low, high} = Map.fetch!(@backoff_ms, n)
        Process.sleep(low - 1 + :rand.uniform(high - low + 1))
        attempt(batch, warnings, meta, outer_tx?, n + 1)
    end
  end

  defp give_up(meta, n, reason) do
    :telemetry.execute(
      [:barkpark, :mutate, :deadlock_exhausted],
      %{count: 1, attempts: n},
      Map.put(meta, :reason, reason)
    )

    Logger.warning(
      "[Mutations] deadlock_detected (40P01) on attempt #{n}; not retrying " <>
        "(#{reason}, workspace=#{meta.workspace_id}, dataset=#{inspect(meta.dataset)})"
    )
  end

  defp deadlock?(%Postgrex.Error{postgres: %{code: :deadlock_detected}}), do: true
  defp deadlock?(_), do: false
end
