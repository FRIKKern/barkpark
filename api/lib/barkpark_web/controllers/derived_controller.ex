defmodule BarkparkWeb.DerivedController do
  @moduledoc """
  Derived-field publish hooks (gh-23013), for one schema in the caller's
  workspace, project and dataset. Mounted only under
  `/w/:workspace_slug/p/:project_slug`, behind the same seat-admin gate as
  schema writes.

    * `GET …/v1/schemas/:dataset/:name/hook-runs` (`bp schema hook-runs`):
      the newest runs with their state and every attempt's error.
      `?state=failed` (retryable, discarded or cancelled) or one Oban state,
      `?limit=` up to 200.
    * `POST …/v1/schemas/:dataset/:name/recompute` (`bp schema recompute`):
      rebuild the derived fields of every published document of the type.
      Answers 202 with the job id; the work runs in pages.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content.Derived
  alias Barkpark.Content.Derived.Runs

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  action_fallback BarkparkWeb.FallbackController

  def runs(conn, %{"dataset" => dataset, "name" => name} = params) do
    case Runs.list(scope(conn, dataset), name, state: params["state"], limit: limit(params)) do
      {:ok, runs} ->
        json(conn, %{type: name, dataset: dataset, count: length(runs), runs: runs})

      {:error, {:invalid_state, state}} ->
        {:error,
         {:validation_failed, "query parameter state",
          %{"state" => ["#{inspect(state)} is not a run state"]},
          "Use one of #{Enum.join(Runs.states(), ", ")}, or leave state out for every run."}}
    end
  end

  def recompute(conn, %{"dataset" => dataset, "name" => name}) do
    case Derived.recompute_type(scope(conn, dataset), name) do
      {:ok, %{job: job, documents: documents}} ->
        conn
        |> put_status(:accepted)
        |> json(%{type: name, dataset: dataset, jobId: job.id, documents: documents})

      {:error, :no_rules} ->
        {:error,
         {:validation_failed, "schema #{name}",
          %{"fields" => ["no field of #{inspect(name)} in #{inspect(dataset)} declares derived"]},
          "Add a derived rule to a field with bp schema apply, then recompute. " <>
            "GET /v1/schemas/#{dataset}/#{name} shows the fields."}}

      {:error, _} = error ->
        error
    end
  end

  defp scope(conn, dataset) do
    opts = scope_opts(conn)

    %{
      "workspace_id" => id(opts[:workspace_id]),
      "project_id" => id(opts[:project_id]),
      "dataset" => dataset
    }
  end

  defp id(value) when is_binary(value), do: value
  defp id(_), do: nil

  defp limit(params) do
    case Integer.parse(to_string(params["limit"] || "50")) do
      {n, ""} -> n
      _ -> 50
    end
  end
end
