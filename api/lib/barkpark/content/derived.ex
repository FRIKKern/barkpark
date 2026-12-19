defmodule Barkpark.Content.Derived do
  @moduledoc """
  Server-side publish hooks for derived fields (gh-23013).

  A schema field may declare a `derived` rule (`Barkpark.Content.Derived.Rules`:
  a `urlPath`, a category's ancestors, a field inherited from a referenced
  document). The server owns those fields:

    * `stamp/1`: inside the publish transaction, the published row gets the
      computed values. A value the draft carries for a derived field never
      reaches the published row, a reader or a webhook.
    * `enqueue!/4`: inside the same transaction as a publish, unpublish or
      delete (called from `Barkpark.Content.Broadcast.tap_broadcast/8`), a
      `Barkpark.Content.Derived.Worker` job is inserted. It recomputes the
      document and every document whose rules read it. The job commits with
      the write or not at all.
    * `recompute_type/2`: the recompute command, a whole type
      (`POST …/v1/schemas/:dataset/:name/recompute`, `bp schema recompute`).
    * `Barkpark.Content.Derived.Runs`: every run and failure
      (`GET …/v1/schemas/:dataset/:name/hook-runs`, `bp schema hook-runs`).

  Everything is bound to the document's own workspace, project and dataset,
  and to the schema stored for exactly that scope.
  """

  alias Barkpark.Content.Derived.{Engine, Worker}
  alias Barkpark.Content.{Document, DraftId}

  @actions ~w(publish unpublish delete)

  @doc """
  Publish attrs (`"doc_id"`, `"type"`, `"dataset"`, `"workspace_id"`,
  `"project_id"`, `"content"`) with every derived field of the type set by
  the server. Called inside the publish transaction, after its locks.
  """
  @spec stamp(map()) :: map()
  def stamp(%{"type" => type, "doc_id" => doc_id, "dataset" => dataset} = attrs)
      when is_binary(type) and is_binary(dataset) do
    scope = %{
      "workspace_id" => attrs["workspace_id"],
      "project_id" => attrs["project_id"],
      "dataset" => dataset
    }

    Map.put(attrs, "content", Engine.stamp(scope, doc_id, type, attrs["content"]))
  end

  def stamp(attrs), do: attrs

  @doc """
  Insert the run for a publish, unpublish or delete of `doc`, in the caller's
  transaction. A no-op for any other action, for the run's own writes
  (`source` `:derived`) and in a dataset whose schemas declare no rule. A
  failed insert raises, so the write rolls back with it.
  """
  @spec enqueue!(Document.t(), String.t() | nil, String.t(), term()) :: :ok
  def enqueue!(%Document{} = doc, dataset, action, source)
      when action in @actions and source != :derived do
    scope = %{
      "workspace_id" => doc.workspace_id,
      "project_id" => doc.project_id,
      "dataset" => doc.dataset || dataset
    }

    if is_binary(scope["dataset"]) and Engine.any_rules?(scope) do
      scope
      |> Worker.doc_args(DraftId.published_id(doc.doc_id), doc.type, trigger: action)
      |> Worker.new()
      |> Oban.insert()
      |> case do
        {:ok, _job} ->
          :ok

        {:error, reason} ->
          raise "derived fields: could not enqueue the run for #{doc.type} " <>
                  "#{doc.doc_id}: #{inspect(reason)}"
      end
    end

    :ok
  end

  def enqueue!(_doc, _dataset, _action, _source), do: :ok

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
end
