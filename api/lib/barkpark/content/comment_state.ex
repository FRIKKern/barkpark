defmodule Barkpark.Content.CommentState do
  @moduledoc false

  alias Barkpark.Content

  alias Barkpark.Content.{
    Broadcast,
    ClientFieldChecks,
    DraftId,
    InsertOnly,
    Lifecycle,
    ReadOnlyFields,
    Writer
  }

  alias Barkpark.ManagedRuntime.WriteAdmission.Door
  alias Barkpark.Repo
  alias Ecto.Changeset

  @type_name "studioComment"

  # Resolve/reopen on a saved comment reviews the resulting state without
  # writing a patch first. The signed draft still names the unmodified row.
  def project(%{type: @type_name} = draft, opts) do
    case opts[:comment_state] do
      state when state in ~w(open resolved) ->
        content = Map.put(draft.content, "state", state)

        with :ok <- ClientFieldChecks.check(@type_name, draft, content, draft.dataset, opts),
             :ok <-
               ReadOnlyFields.check_desk(
                 @type_name,
                 draft,
                 %{"content" => content},
                 draft.dataset,
                 opts
               ) do
          {:ok, %{draft | content: content}}
        end

      nil ->
        {:ok, draft}
    end
  end

  def project(draft, _opts), do: {:ok, draft}

  @doc """
  Publish a thread state change from its live revision and copy the state to
  the stored draft while preserving its pending edits.
  """
  def publish(id, state, target, opts) when state in ~w(open resolved) do
    update(id, target, opts, fn content, _live ->
      if content["parentCommentId"] in [nil, ""], do: {:ok, %{"state" => state}}, else: :error
    end)
  end

  @doc """
  Change one comment of `target` (`{dataset, type, document_id}`) and publish
  it from its live revision, under a lock. `change` sees the live content and
  row and answers the fields to set (`{:ok, map}`) or refuses (`:error`); the
  same fields are copied to a stored draft so its pending edits survive.
  Replies, edits and reactions use it as resolve does (`Desk.CommentActions`).
  """
  def update(id, {dataset, type, document_id}, opts, change) when is_function(change, 2) do
    Door.admit(fn ->
      Broadcast.with_deferred_queue(fn ->
        Repo.transaction(fn ->
          case update_locked(id, dataset, type, DraftId.published_id(document_id), opts, change) do
            {:ok, comment} -> comment
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
      end)
    end)
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.QueryError] ->
      {:error, :unavailable}
  end

  defp update_locked(id, dataset, type, document_id, opts, change) do
    draft_id = DraftId.draft_id(id)
    lock_opts = Keyword.put(opts, :for_update, true)

    # Lock the variants in publish order so a member's publish can race safely.
    with true <- not DraftId.draft?(id),
         :ok <- InsertOnly.lock!(id, dataset, opts[:workspace_id]),
         stored_draft = Content.get_document(draft_id, @type_name, dataset, lock_opts),
         {:ok,
          %{content: %{"documentType" => ^type, "documentId" => ^document_id} = content} = live} <-
           Content.get_document(id, @type_name, dataset, lock_opts),
         true <- opts[:comment_rev] in [nil, live.rev],
         {:ok, %{} = fields} <- change.(content, live),
         content = Map.merge(content, fields),
         :ok <- ClientFieldChecks.check(@type_name, live, content, dataset, opts),
         :ok <-
           ReadOnlyFields.check_desk(@type_name, live, %{"content" => content}, dataset, opts),
         # An unsaved draft has no stored row to remove when it is published.
         draft = %{live | id: nil, doc_id: draft_id, content: content},
         {:ok, comment} <-
           Lifecycle.publish_built_draft(draft, @type_name, dataset, [incumbent: live] ++ opts),
         :ok <- sync_draft(stored_draft, fields) do
      {:ok, comment}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp sync_draft({:error, :not_found}, _fields), do: :ok

  defp sync_draft({:ok, draft}, fields) do
    changeset =
      draft
      |> Changeset.change(content: Map.merge(draft.content, fields))
      |> Changeset.optimistic_lock(:rev, fn _ -> Writer.generate_rev() end)

    case Repo.update(changeset, stale_error_field: :rev, force: true) do
      {:ok, _} -> :ok
      {:error, _} = error -> error
    end
  end
end
