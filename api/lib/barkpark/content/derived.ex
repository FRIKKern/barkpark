defmodule Barkpark.Content.Derived do
  @moduledoc """
  Server-side publish hooks for derived fields (gh-23013).

  A schema field may declare a `derived` rule (`Barkpark.Content.Derived.Rules`:
  a `urlPath`, a category's ancestors, a field inherited from a referenced
  document). After every publish, unpublish or delete in a dataset whose
  schemas declare one, a `Barkpark.Content.Derived.Worker` job recomputes the
  published document and every document whose rules read it, and writes the
  values onto the published rows, so reads stay flat.

    * `enqueue_after/1`: the after-write listener (`config :barkpark,
      :after_write_listeners`), post-commit.
    * `recompute_type/3`: the recompute command, a whole type
      (`POST …/v1/schemas/:dataset/:name/recompute`, `bp schema recompute`).
    * `Barkpark.Content.Derived.Runs`: every run and failure
      (`GET …/v1/schemas/:dataset/:name/hook-runs`, `bp schema hook-runs`).

  Everything is bound to the document's own workspace, project and dataset.

  A publish copies the draft, so between the publish and its run (one Oban
  job, normally well under a second) the published row carries the draft's
  values for the derived fields. Only the run writes them.
  """

  require Logger

  alias Barkpark.Content.Derived.{Engine, Worker}
  alias Barkpark.Content.{Document, DraftId}

  @events %{after_publish: "publish", after_unpublish: "unpublish", after_delete: "delete"}

  @doc """
  The after-write listener. On a publish, unpublish or delete in a dataset
  whose schemas declare a derived rule, enqueue a run for the document.
  Always `:ok`: the write already committed. A failed enqueue is logged at
  error level, never dropped quietly.
  """
  @spec enqueue_after(map()) :: :ok
  def enqueue_after(%{event: event, doc: %Document{} = doc} = payload)
      when is_map_key(@events, event) do
    scope = scope(doc, payload[:dataset])

    if get_in(payload, [:ctx, :source]) != :derived and is_binary(scope["dataset"]) and
         Engine.any_rules?(scope) do
      scope
      |> Worker.doc_args(DraftId.published_id(doc.doc_id), doc.type, trigger: @events[event])
      |> Worker.new()
      |> Oban.insert()
      |> case do
        {:ok, _job} ->
          :ok

        {:error, reason} ->
          Logger.error(
            "derived fields: could not enqueue the run for #{doc.type} #{doc.doc_id}: " <>
              inspect(reason)
          )
      end
    end

    :ok
  end

  def enqueue_after(_payload), do: :ok

  @doc """
  Enqueue the rebuild of every published document of `type` in `scope`
  (string keys `workspace_id`, `project_id`, `dataset`). Returns the job and
  the number of published documents it will visit, or `{:error, :no_rules}`
  when the type declares none.
  """
  @spec recompute_type(map(), String.t()) ::
          {:ok, %{job: Oban.Job.t(), documents: non_neg_integer()}} | {:error, term()}
  def recompute_type(scope, type) do
    case Engine.rules(scope, type) do
      [] ->
        {:error, :no_rules}

      _rules ->
        with {:ok, job} <- scope |> Worker.type_args(type) |> Worker.new() |> Oban.insert() do
          {:ok, %{job: job, documents: Engine.count(scope, type)}}
        end
    end
  end

  defp scope(%Document{} = doc, dataset) do
    %{
      "workspace_id" => doc.workspace_id,
      "project_id" => doc.project_id,
      "dataset" => doc.dataset || dataset
    }
  end
end
