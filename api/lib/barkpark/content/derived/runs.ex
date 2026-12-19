defmodule Barkpark.Content.Derived.Runs do
  @moduledoc """
  The record of derived-field runs: the `Barkpark.Content.Derived.Worker` jobs
  in `oban_jobs`, read back for one workspace, project, dataset and type.

  Oban keeps every attempt's error on the job, its state (`retryable` while a
  retry waits, `discarded` once the attempts are spent, `cancelled` for a
  cycle or a depth overrun) and the time of each step, for the Pruner's
  `max_age` (seven days). Nothing here is a second copy that could disagree
  with what ran.

  A job's scope is its own args, written by `Barkpark.Content.Derived`, so a
  read answers only the caller's own scope's runs.
  """

  import Ecto.Query

  alias Barkpark.Content.Derived.Worker
  alias Barkpark.Repo

  @worker inspect(Worker)
  @states ~w(available scheduled executing retryable completed discarded cancelled)
  @failed ~w(retryable discarded cancelled)
  @max_limit 200

  @doc "The states a `state` filter may name, plus `failed` (retryable, discarded, cancelled)."
  def states, do: ["failed" | @states]

  @doc """
  The newest runs for `type` in `scope` (string keys `workspace_id`,
  `project_id`, `dataset`). `opts`: `:state` (one of `states/0`), `:limit`
  (default 50, at most #{@max_limit}).
  """
  @spec list(map(), String.t(), keyword()) :: {:ok, [map()]} | {:error, {:invalid_state, term()}}
  def list(scope, type, opts \\ []) do
    with {:ok, states} <- state_filter(Keyword.get(opts, :state)) do
      limit = opts |> Keyword.get(:limit, 50) |> min(@max_limit) |> max(1)

      from(j in Oban.Job,
        where: j.worker == ^@worker and j.args["type"] == ^type,
        where: j.args["dataset"] == ^scope["dataset"],
        where:
          fragment("?->>'workspace_id' IS NOT DISTINCT FROM ?", j.args, ^scope["workspace_id"]) and
            fragment("?->>'project_id' IS NOT DISTINCT FROM ?", j.args, ^scope["project_id"]),
        order_by: [desc: j.id],
        limit: ^limit
      )
      |> then(fn q -> if states, do: where(q, [j], j.state in ^states), else: q end)
      |> Repo.all()
      |> Enum.map(&serialize/1)
      |> then(&{:ok, &1})
    end
  end

  defp state_filter(nil), do: {:ok, nil}
  defp state_filter(""), do: {:ok, nil}
  defp state_filter("failed"), do: {:ok, @failed}
  defp state_filter(state) when state in @states, do: {:ok, [state]}
  defp state_filter(state), do: {:error, {:invalid_state, state}}

  @doc "One run as the API answers it."
  @spec serialize(Oban.Job.t()) :: map()
  def serialize(%Oban.Job{} = job) do
    args = job.args

    %{
      "id" => job.id,
      "mode" => args["mode"],
      "type" => args["type"],
      "docId" => args["doc_id"],
      "trigger" => args["trigger"],
      "sourceId" => args["source_id"],
      "depth" => args["depth"],
      "state" => job.state,
      "failed" => job.state in @failed,
      "attempt" => job.attempt,
      "maxAttempts" => job.max_attempts,
      "errors" =>
        Enum.map(job.errors || [], fn error ->
          %{"attempt" => error["attempt"], "at" => error["at"], "error" => error["error"]}
        end),
      "insertedAt" => iso(job.inserted_at),
      "scheduledAt" => iso(job.scheduled_at),
      "attemptedAt" => iso(job.attempted_at),
      "completedAt" => iso(job.completed_at),
      "discardedAt" => iso(job.discarded_at),
      "cancelledAt" => iso(job.cancelled_at)
    }
  end

  defp iso(nil), do: nil
  defp iso(%DateTime{} = at), do: DateTime.to_iso8601(at)
end
