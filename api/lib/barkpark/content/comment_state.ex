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

  @doc """
  Publish a thread state change from its live revision and copy the state to
  the stored draft while preserving its pending edits.
  """
  def publish(id, state, {dataset, type, document_id}, opts) when state in ~w(open resolved) do
    Door.admit(fn ->
      Broadcast.with_deferred_queue(fn ->
        Repo.transaction(fn ->
          case publish_locked(id, state, dataset, type, DraftId.published_id(document_id), opts) do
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

  defp publish_locked(id, state, dataset, type, document_id, opts) do
    draft_id = DraftId.draft_id(id)
    lock_opts = Keyword.put(opts, :for_update, true)

    # Lock the variants in publish order so a member's publish can race safely.
    with true <- not DraftId.draft?(id),
         :ok <- InsertOnly.lock!(id, dataset, opts[:workspace_id]),
         stored_draft = Content.get_document(draft_id, @type_name, dataset, lock_opts),
         {:ok,
          %{content: %{"documentType" => ^type, "documentId" => ^document_id} = content} = live} <-
           Content.get_document(id, @type_name, dataset, lock_opts),
         true <- content["parentCommentId"] in [nil, ""],
         content = Map.put(content, "state", state),
         :ok <- ClientFieldChecks.check(@type_name, live, content, dataset, opts),
         :ok <-
           ReadOnlyFields.check_desk(@type_name, live, %{"content" => content}, dataset, opts),
         # An unsaved draft has no stored row to remove when it is published.
         draft = %{live | id: nil, doc_id: draft_id, content: content},
         {:ok, comment} <-
           Lifecycle.publish_built_draft(draft, @type_name, dataset, [incumbent: live] ++ opts),
         :ok <- sync_draft_state(stored_draft, state) do
      {:ok, comment}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp sync_draft_state({:error, :not_found}, _state), do: :ok

  defp sync_draft_state({:ok, draft}, state) do
    changeset =
      draft
      |> Changeset.change(content: Map.put(draft.content, "state", state))
      |> Changeset.optimistic_lock(:rev, fn _ -> Writer.generate_rev() end)

    case Repo.update(changeset, stale_error_field: :rev, force: true) do
      {:ok, _} -> :ok
      {:error, _} = error -> error
    end
  end
end
