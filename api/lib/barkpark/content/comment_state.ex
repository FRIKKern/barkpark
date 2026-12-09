defmodule Barkpark.Content.CommentState do
  @moduledoc false

  alias Barkpark.Content

  alias Barkpark.Content.{
    Broadcast,
    ClientFieldChecks,
    DraftId,
    InsertOnly,
    Lifecycle,
    ReadOnlyFields
  }

  alias Barkpark.ManagedRuntime.WriteAdmission.Door
  alias Barkpark.Repo

  @type_name "studioComment"

  @doc """
  Publish a thread state change from its live revision. A stored draft can
  contain edits made by another seat, so it is left intact.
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
    with true <- not DraftId.draft?(id),
         :ok <- InsertOnly.lock!(id, dataset, opts[:workspace_id]),
         {:ok,
          %{content: %{"documentType" => ^type, "documentId" => ^document_id} = content} = live} <-
           Content.get_document(id, @type_name, dataset, [for_update: true] ++ opts),
         true <- content["parentCommentId"] in [nil, ""],
         content = Map.put(content, "state", state),
         :ok <- ClientFieldChecks.check(@type_name, live, content, dataset, opts),
         :ok <-
           ReadOnlyFields.check_desk(@type_name, live, %{"content" => content}, dataset, opts) do
      # An unsaved draft has no stored row to remove when it is published.
      draft = %{live | id: nil, doc_id: DraftId.draft_id(id), content: content}
      Lifecycle.publish_built_draft(draft, @type_name, dataset, [incumbent: live] ++ opts)
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end
end
