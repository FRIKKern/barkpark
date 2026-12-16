defmodule Barkpark.Content.InsertOnly do
  @moduledoc """
  The insert-only write a history restore asks for with `ifAbsent: true`, "I
  saw no document" (task-e89ff0279fb83fc6). `Content.Writer.upsert_document/4`
  takes it as `opts[:insert_only]`: the write may birth the draft row and may
  never update one. Every way a row can already be there answers the same
  refusal, `{:error, {:rev_mismatch, %{expected: nil, actual: rev, id: id}}}`
  (412 `precondition_failed`), and writes nothing:

    1. the writer's own read finds the draft row (`refuse_existing/6`, the first
       pre-write fence, before any plugin fence or hook runs);
    2. inside the write's transaction, under a lock on the document's identity,
       a second read finds a draft or published row (`insert/4`). Two
       insert-only writes of one document take that lock in turn, so the second
       reads the first's row;
    3. the insert hits the documents unique index (a writer that took no lock
       got there first). The insert runs in its own savepoint so the
       transaction can still read the row that won. If it has disappeared,
       retry the exclusive insert once while still holding the lock.

  Other writes insert normally. A history restore uses a savepoint so a
  destination collision leaves an enclosing transaction usable.

  Test seams. The sandbox runs one process on one connection, so a race is
  driven by order, not by time: `{site, fun}` under the same `:writer_fault`
  config `Content.Writer` and `Content.BatchFault` read runs `fun` at that site.
  The sites are `:restore_after_state_check` (in `Content.Revisions`, after the
  restore's own compare), `:insert_only_before_lock`,
  `:insert_only_before_insert` and `:unpublish_after_draft_lock` (in
  `Content.Lifecycle`, once unpublish holds the draft row). `nil` outside
  tests: one `Application.get_env`.
  """

  alias Barkpark.Repo
  alias Barkpark.Content
  alias Barkpark.Content.{Document, DraftId}

  @doc "Whether this write was asked to be insert-only."
  def requested?(opts), do: Keyword.get(opts, :insert_only) == true

  @doc """
  Refuses an insert-only write whose writer already read a row. It is the first of
  `Content.Writer.upsert_document/4`'s pre-write fences, so it takes their arguments
  and runs before any plugin fence or hook.
  """
  def refuse_existing(_type, _attrs, _dataset, _doc_id, %Document{} = existing, opts) do
    if requested?(opts), do: {:error, mismatch(existing)}, else: :ok
  end

  def refuse_existing(_type, _attrs, _dataset, _doc_id, _prev_doc, _opts), do: :ok

  @doc """
  Births the document row for `attrs`: the INSERT of `Content.Writer`'s upsert
  door. An insert-only write takes the identity lock and checks for an occupant
  again. If the unique index finds a competing insert, reread under the lock
  and retry once if the destination is empty.
  """
  def insert(attrs, type, dataset, opts) do
    changeset = Document.changeset(%Document{}, attrs, opts[:forked_from])
    doc_id = Map.get(attrs, "doc_id")

    cond do
      requested?(opts) and is_binary(doc_id) ->
        seam!(:insert_only_before_lock)
        published = DraftId.published_id(doc_id)
        workspace_id = attrs["workspace_id"]
        project_id = attrs["project_id"]
        lock!(published, dataset, workspace_id)

        opts =
          Keyword.merge(opts, workspace_id: workspace_id || :shared_only, project_id: project_id)

        case current(published, type, dataset, opts) do
          %Document{} = existing -> {:error, mismatch(existing)}
          nil -> insert_or_refuse(changeset, published, type, dataset, opts)
        end

      opts[:restore_revision] ->
        Repo.insert(changeset, mode: :savepoint)

      true ->
        Repo.insert(changeset)
    end
  end

  @doc "Lock the draft and published identity in this workspace for the current transaction."
  def lock!(published_id, dataset, workspace_id) do
    # Workspace-only reads span projects. Use the workspace and dataset slug
    # so both scopes lock the same identity, including legacy rows with no dataset_id.
    workspace_id = Repo.uuid_or_nil(workspace_id) || workspace_id
    key = Jason.encode!(["document-destination", workspace_id, dataset, published_id])
    Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [key])
    :ok
  end

  @doc false
  def conflict_on_duplicate({:error, %Ecto.Changeset{} = changeset} = error) do
    if taken?(changeset), do: {:error, :conflict}, else: error
  end

  def conflict_on_duplicate(result), do: result

  @doc "Runs the test function configured for `site`, if any."
  def seam!(site) do
    case Application.get_env(:barkpark, :writer_fault) do
      {^site, fun} when is_function(fun, 0) -> fun.()
      _ -> :ok
    end
  end

  defp insert_or_refuse(changeset, published, type, dataset, opts) do
    seam!(:insert_only_before_insert)

    insert_or_refuse(changeset, published, type, dataset, opts, true)
  end

  defp insert_or_refuse(changeset, published, type, dataset, opts, retry?) do
    case Repo.insert(changeset, mode: :savepoint) do
      {:ok, doc} ->
        {:ok, doc}

      {:error, %Ecto.Changeset{} = failed} = error ->
        if taken?(failed) do
          case current(published, type, dataset, opts) do
            %Document{} = existing -> {:error, mismatch(existing)}
            nil when retry? -> insert_or_refuse(changeset, published, type, dataset, opts, false)
            nil -> error
          end
        else
          error
        end
    end
  end

  defp taken?(%Ecto.Changeset{errors: errors}) do
    Enum.any?(Keyword.get_values(errors, :doc_id), fn {_message, meta} ->
      meta[:constraint] == :unique
    end)
  end

  defp current(published, type, dataset, opts) do
    Enum.find_value([DraftId.draft_id(published), published], fn id ->
      case Content.get_document(id, type, dataset, opts) do
        {:ok, doc} -> doc
        _ -> nil
      end
    end)
  end

  defp mismatch(%Document{rev: rev, doc_id: id}),
    do: {:rev_mismatch, %{expected: nil, actual: rev, id: id}}
end
