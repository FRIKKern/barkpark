defmodule Barkpark.Plugins.Barkifact.PurgeJob do
  @moduledoc """
  Removes Barkifact blobs when workspace or dataset deletion removes their
  revision history. The hook queues jobs in the same transaction as the scope
  delete. Workers also check for surviving references, including when running
  jobs queued before this hook existed.
  """

  use Oban.Worker, queue: :plugins, max_attempts: 5

  import Ecto.Query

  alias Barkpark.Content.Revision
  alias Barkpark.Media.Blobstore
  alias Barkpark.Plugins.Barkifact.Files
  alias Barkpark.Repo

  @refs_per_job 500

  def enqueue_for_scope(%{scope: {:workspace, id}}),
    do: enqueue_refs(from(r in Revision, where: r.workspace_id == ^id))

  def enqueue_for_scope(%{scope: {:dataset, id}}),
    do: enqueue_refs(from(r in Revision, where: r.dataset_id == ^id))

  defp enqueue_refs(revisions) do
    batches =
      revisions
      |> Files.revision_refs()
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    jobs =
      for {dataset_id, refs} <- batches,
          chunk <- Enum.chunk_every(refs, @refs_per_job),
          do: {dataset_id, chunk}

    Enum.reduce_while(jobs, :ok, fn {dataset_id, refs}, :ok ->
      case Oban.insert(new(%{"dataset_id" => dataset_id, "refs" => refs})) do
        {:ok, _job} -> {:cont, :ok}
        {:error, _reason} -> {:halt, {:halt, "could not queue Barkifact file cleanup"}}
      end
    end)
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"dataset_id" => dataset_id, "refs" => refs}}) do
    kept =
      from(r in Revision, where: r.dataset_id == ^dataset_id)
      |> Files.revision_refs()
      |> where([_r, file], file.ref in type(^refs, {:array, :string}))
      |> Repo.all()
      |> MapSet.new(&elem(&1, 1))

    failed =
      for ref <- refs,
          Files.owned?(ref, dataset_id),
          not MapSet.member?(kept, ref),
          Blobstore.delete(ref) != :ok,
          do: ref

    if failed == [], do: :ok, else: {:error, {:delete_failed, length(failed)}}
  end
end
