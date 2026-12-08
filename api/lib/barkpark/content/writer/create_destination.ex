defmodule Barkpark.Content.Writer.CreateDestination do
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{Document, DraftId, InsertOnly, Scope, WriteScope, Writer}

  def lock_direct_publishes!(mutations, dataset, refused_types, exact_ids?) do
    # Take explicit destination locks before the batch takes any audit locks.
    # A clone takes its destination lock before it writes to the audit chain.
    # Sort the destinations so batches that share several lock them in the same order.
    destinations =
      for mutation <- mutations,
          attrs = direct_publish_attrs(mutation, exact_ids?),
          is_map(attrs),
          type = attrs["_type"] || attrs["type"],
          is_binary(type) and type not in refused_types,
          attrs = Writer.from_envelope(attrs),
          id = attrs["doc_id"] || attrs[:doc_id],
          is_binary(id) do
        {type, DraftId.published_id(id)}
      end

    destinations
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.each(fn {type, id} -> InsertOnly.lock!(id, type, dataset) end)
  end

  defp direct_publish_attrs(%{"createOrReplace" => attrs, "publish" => true}, _exact_ids?),
    do: attrs

  # Exact-ID creates with bare IDs can be rewritten as direct publishes.
  defp direct_publish_attrs(%{"createOrReplace" => attrs} = mutation, true)
       when not is_map_key(mutation, "publish"),
       do: bare_id_attrs(attrs)

  defp direct_publish_attrs(%{"create" => attrs}, true), do: bare_id_attrs(attrs)
  defp direct_publish_attrs(%{"createIfNotExists" => attrs}, true), do: bare_id_attrs(attrs)
  defp direct_publish_attrs(_mutation, _exact_ids?), do: nil

  defp bare_id_attrs(%{"_id" => id} = attrs) when is_binary(id) do
    unless DraftId.draft?(id), do: attrs
  end

  defp bare_id_attrs(_attrs), do: nil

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
