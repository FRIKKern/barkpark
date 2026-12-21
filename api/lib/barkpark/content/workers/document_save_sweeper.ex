defmodule Barkpark.Content.Workers.DocumentSaveSweeper do
  @moduledoc "Reclaim abandoned save slots even if nobody ever opens the document again."

  use Oban.Worker, queue: :default, max_attempts: 3
  import Ecto.Query

  alias Barkpark.Content.{DocumentOpsLock, DocumentSaveRequest}
  alias Barkpark.Repo

  @impl Oban.Worker
  def perform(_job) do
    sweep(DocumentSaveRequest.now())
  end

  # Bound each scan and release the lock after each document. A decision
  # made between discovery and lock acquisition may have renewed the slot.
  defp sweep(cutoff) do
    candidates =
      Repo.all(
        from r in DocumentSaveRequest,
          where: r.expires_at <= ^cutoff,
          order_by: r.expires_at,
          limit: 500,
          select: {r.lock_key, r.document}
      )

    for {key, document} <- Enum.uniq(candidates) do
      {:ok, _} =
        Repo.transaction(fn ->
          DocumentOpsLock.lock!(key)
          time = DocumentSaveRequest.now()

          Repo.delete_all(
            from r in DocumentSaveRequest,
              where: r.document == ^document and r.expires_at <= ^time
          )
        end)
    end

    if length(candidates) == 500, do: sweep(cutoff), else: :ok
  end
end
