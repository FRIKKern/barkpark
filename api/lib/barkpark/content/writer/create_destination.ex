defmodule Barkpark.Content.Writer.CreateDestination do
  @moduledoc false

  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Content, Repo, Tenancy}
  alias Barkpark.Content.{Document, DraftId, InsertOnly, Scope, WriteScope, Writer}

  def resolve_project_scope(opts) do
    workspace_id = opts[:workspace_id]

    case {opts[:project_id], Repo.uuid_or_nil(workspace_id)} do
      {nil, nil} ->
        {:ok, opts}

      {nil, workspace_uuid} ->
        {:ok, Keyword.put(opts, :workspace_id, workspace_uuid)}

      {project_id, workspace_uuid} ->
        # A project alone identifies the workspace for both lookups and writes.
        with true <- is_binary(project_id),
             %Tenancy.Project{workspace_id: project_workspace_id} <-
               Tenancy.get_project_by_id(project_id),
             true <- is_nil(workspace_id) or workspace_uuid == project_workspace_id do
          {:ok, Keyword.put(opts, :workspace_id, project_workspace_id)}
        else
          _ -> {:error, {:not_found, "project not found"}}
        end
    end
  end

  def lock_batch_destinations!(mutations, dataset, opts) do
    # Lock every destination before the batch reads or writes any document.
    # In particular, a patch must merge onto the preceding writer's result.
    ids =
      mutations
      |> Enum.flat_map(&batch_destination_ids/1)
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&DraftId.published_id/1)
      |> Enum.uniq()
      |> Enum.sort()

    with [_ | _] <- ids,
         {:ok, {workspace_id, _project_id}} <- WriteScope.resolve_write_scope(opts) do
      Enum.each(ids, &InsertOnly.lock!(&1, dataset, workspace_id))
    else
      _ -> :ok
    end
  end

  defp batch_destination_ids(mutation) when is_map(mutation) do
    Enum.map(mutation, fn
      {verb, attrs} when verb in ~w(create createOrReplace createIfNotExists replace) ->
        requested_id(attrs)

      {verb, %{"id" => id}}
      when verb in ~w(patch publish unpublish discardDraft delete deleteExactDraft) ->
        id

      _ ->
        nil
    end)
  end

  defp batch_destination_ids(_mutation), do: []

  def requested_id(attrs) when is_map(attrs) do
    attrs = Writer.from_envelope(attrs)
    attrs["doc_id"] || attrs[:doc_id]
  end

  def requested_id(_attrs), do: nil

  # The dated route requires a bare destination to be published. Read both IDs
  # together under the batch's lock so a twin moving to published stays visible.
  def exact_create_if_not_exists(id, type, dataset, opts) do
    draft_id = DraftId.draft_id(id)
    ids = Content.resolvable_doc_ids([id, draft_id], type, dataset, opts)

    cond do
      MapSet.member?(ids, id) -> :noop
      MapSet.member?(ids, draft_id) -> {:error, {:draft_twin_exists, id}}
      true -> :publish
    end
  end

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
    create_if_not_exists(type, attrs, dataset, id, Keyword.put(opts, :exclusive, true), true)
  end

  defp create_if_not_exists(type, attrs, dataset, id, opts, retry?) do
    # Other writers may skip the destination lock. Read the winner after the
    # savepoint rolls back, and retry once if the row has disappeared.
    case Content.create_document(type, attrs, dataset, opts) do
      {:ok, doc} ->
        {:ok, doc, "create"}

      {:error, :conflict} = conflict when is_binary(id) ->
        case find_for_create_if_not_exists(id, type, dataset, opts) do
          {:ok, doc} ->
            {:ok, doc, "noop"}

          {:error, :not_found} when retry? ->
            create_if_not_exists(type, attrs, dataset, id, opts, false)

          _ ->
            conflict
        end

      error ->
        error
    end
  end

  def previous_document(type, attrs, dataset, doc_id, opts) do
    cond do
      opts[:exclusive] == :clone ->
        with :ok <- check_clone_destination(attrs, type, dataset, doc_id), do: {:ok, nil}

      InsertOnly.requested?(opts) ->
        with :ok <- check_draft_twin(doc_id, type, dataset, attrs), do: {:ok, nil}

      true ->
        # Resolve an update target in the caller's workspace and project.
        case Content.get_document(doc_id, type, dataset, opts) do
          {:ok, doc} -> {:ok, doc}
          _ -> {:ok, nil}
        end
    end
  end

  def destination_opts(attrs, opts) do
    Keyword.merge(opts,
      workspace_id: attrs["workspace_id"] || :shared_only,
      project_id: attrs["project_id"]
    )
  end

  def check_draft_twin(id, type, dataset, attrs) do
    draft_id = DraftId.draft_id(id)
    opts = destination_opts(attrs, [])

    # Any draft in the destination blocks a conditional publish.
    query =
      from(d in Document, where: d.doc_id == ^draft_id and d.type == ^type)
      |> Scope.scope_to_workspace(opts[:workspace_id], opts[:project_id])
      |> WriteScope.scope_to_dataset(dataset, opts)

    if Repo.exists?(query),
      do: {:error, {:draft_twin_exists, DraftId.published_id(id)}},
      else: :ok
  end

  def insert(attrs, type, dataset, doc_id, opts) do
    changeset = Document.changeset(%Document{}, attrs)

    # A new tag or master draft must serialize with an insert-only publish.
    if opts[:exclusive] == :clone or type in ["tag", "paper_master"] do
      InsertOnly.lock!(DraftId.published_id(doc_id), dataset, attrs["workspace_id"])
    end

    case opts[:exclusive] do
      :clone ->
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
