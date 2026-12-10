defmodule Barkpark.Plugins.Barkifact.PurgeJob do
  @moduledoc """
  Deletes the asset blobs of a Barkifact removed by a core delete path, such as
  workspace or dataset deletion.

  Those paths delete through `Content.delete_document/4`, inside a transaction
  that may still roll back. The `before_delete` hook collects the keys while the
  document and its revisions still exist and inserts this job in the same
  transaction, so the blobs go only if the delete commits.
  """

  use Oban.Worker, queue: :plugins, max_attempts: 5

  alias Barkpark.Media.Blobstore
  alias Barkpark.Plugins.Barkifact.Files

  @type_name "barkifact"
  @refs_per_job 500

  @doc "The `before_delete` hook. Halts the delete if the job cannot be queued."
  def enqueue_for_delete(%{doc: %{type: @type_name, dataset_id: dataset_id} = doc})
      when is_binary(dataset_id) do
    doc
    |> Files.asset_refs()
    |> Enum.chunk_every(@refs_per_job)
    |> Enum.reduce_while(:ok, fn refs, :ok ->
      case Oban.insert(new(%{"dataset_id" => dataset_id, "refs" => refs})) do
        {:ok, _job} -> {:cont, :ok}
        {:error, _reason} -> {:halt, {:halt, "could not queue Barkifact file cleanup"}}
      end
    end)
  end

  def enqueue_for_delete(_payload), do: :ok

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"dataset_id" => dataset_id, "refs" => refs}}) do
    failed =
      for ref <- refs, Files.owned?(ref, dataset_id), Blobstore.delete(ref) != :ok, do: ref

    if failed == [], do: :ok, else: {:error, {:delete_failed, length(failed)}}
  end
end
