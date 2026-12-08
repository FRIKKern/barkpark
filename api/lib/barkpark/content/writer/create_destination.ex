defmodule Barkpark.Content.Writer.CreateDestination do
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{Document, DraftId, InsertOnly, Scope, WriteScope}

  def previous_document(type, attrs, dataset, doc_id, opts) do
    if opts[:exclusive] == :clone do
      with :ok <- check_clone_destination(attrs, type, dataset, doc_id), do: {:ok, nil}
    else
      # Resolve an update target in the caller's workspace and project.
      case Content.get_document(doc_id, type, dataset, opts) do
        {:ok, doc} -> {:ok, doc}
        _ -> {:ok, nil}
      end
    end
  end

  def insert(attrs, type, dataset, doc_id, opts) do
    changeset = Document.changeset(%Document{}, attrs)

    if opts[:exclusive] == :clone do
      # Serialize insert-only writers and recheck both rows in the write
      # transaction. The unique index also covers concurrent draft writers
      # that skip the lock. A savepoint keeps their conflict local to the insert.
      InsertOnly.lock!(DraftId.published_id(doc_id), type, dataset)

      with :ok <- check_clone_destination(attrs, type, dataset, doc_id) do
        Repo.insert(changeset, mode: :savepoint)
      end
    else
      Repo.insert(changeset)
    end
  end

  defp check_clone_destination(attrs, type, dataset, doc_id) do
    ids = [doc_id, DraftId.published_id(doc_id)]
    workspace_id = attrs["workspace_id"] || :shared_only
    project_id = attrs["project_id"]

    # Use the stamped destination scope. Read both variants in one snapshot
    # so a concurrent publish or unpublish cannot move the row between reads.
    query =
      from(d in Document, where: d.type == ^type and d.doc_id in ^ids)
      |> Scope.scope_to_workspace(workspace_id, project_id)
      |> WriteScope.scope_to_dataset(dataset, workspace_id: workspace_id, project_id: project_id)

    if Repo.exists?(query), do: {:error, :conflict}, else: :ok
  end
end
