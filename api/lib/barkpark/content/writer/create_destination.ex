defmodule Barkpark.Content.Writer.CreateDestination do
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{Document, DraftId, InsertOnly, Scope, WriteScope, Writer}

  def lock_batch_destinations!(mutations, dataset, refused_types, opts) do
    # Take these locks before a draft insert or audit write in the batch.
    # A publish can consume a draft created earlier in the same transaction.
    # Sort the canonical IDs so batches sharing destinations lock them in order.
    ids =
      mutations
      |> Enum.map(&batch_destination(&1, refused_types, !!opts[:exact_ids]))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    with [_ | _] <- ids,
         {:ok, {workspace_id, project_id}} <- WriteScope.resolve_write_scope(opts) do
      Enum.each(ids, &InsertOnly.lock!(&1, dataset, workspace_id, project_id))
    else
      _ -> :ok
    end
  end

  defp batch_destination(%{"publish" => %{"id" => id, "type" => type}}, _, _)
       when is_binary(id) and is_binary(type),
       do: DraftId.published_id(id)

  defp batch_destination(%{"createIfNotExists" => attrs}, _, _),
    do: canonical_id(attrs)

  defp batch_destination(mutation, refused_types, exact_ids?) do
    with %{} = attrs <- direct_publish_attrs(mutation, exact_ids?),
         type when is_binary(type) <- attrs["_type"] || attrs["type"],
         false <- type in refused_types do
      canonical_id(attrs)
    else
      _ -> nil
    end
  end

  defp canonical_id(attrs) when is_map(attrs) do
    attrs = Writer.from_envelope(attrs)
    id = attrs["doc_id"] || attrs[:doc_id]
    if is_binary(id), do: DraftId.published_id(id)
  end

  defp canonical_id(_attrs), do: nil

  defp direct_publish_attrs(%{"createOrReplace" => attrs, "publish" => true}, _exact_ids?),
    do: attrs

  # Exact-ID creates with bare IDs can be rewritten as direct publishes.
  defp direct_publish_attrs(%{"createOrReplace" => attrs} = mutation, true)
       when not is_map_key(mutation, "publish"),
       do: bare_id_attrs(attrs)

  defp direct_publish_attrs(%{"create" => attrs}, true), do: bare_id_attrs(attrs)
  defp direct_publish_attrs(_mutation, _exact_ids?), do: nil

  defp bare_id_attrs(%{"_id" => id} = attrs) when is_binary(id) do
    unless DraftId.draft?(id), do: attrs
  end

  defp bare_id_attrs(_attrs), do: nil

  def find_for_create_if_not_exists(id, type, dataset, opts) do
    case Content.get_document(DraftId.draft_id(id), type, dataset, opts) do
      {:ok, _} = found ->
        found

      _ ->
        if DraftId.draft?(id),
          do: {:error, :not_found},
          else: Content.get_document(DraftId.published_id(id), type, dataset, opts)
    end
  end

  def create_if_not_exists(type, attrs, dataset, id, opts) do
    # Other writers may skip the destination lock. Use an exclusive create so
    # a row they just committed can only turn this operation into a no-op.
    case Content.create_document(type, attrs, dataset, Keyword.put(opts, :exclusive, true)) do
      {:ok, doc} ->
        {:ok, doc, "create"}

      {:error, :conflict} = conflict when is_binary(id) ->
        case find_for_create_if_not_exists(id, type, dataset, opts) do
          {:ok, doc} -> {:ok, doc, "noop"}
          _ -> conflict
        end

      error ->
        error
    end
  end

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

    case opts[:exclusive] do
      :clone ->
        InsertOnly.lock!(
          DraftId.published_id(doc_id),
          dataset,
          attrs["workspace_id"],
          attrs["project_id"]
        )

        with :ok <- check_clone_destination(attrs, type, dataset, doc_id) do
          Repo.insert(changeset, mode: :savepoint)
        end

      true ->
        Repo.insert(changeset, mode: :savepoint)

      _ ->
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
