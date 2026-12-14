defmodule Barkpark.Content.Mutations.CommittedRev do
  @moduledoc """
  The rev a batch 412 names after the batch rolled back.

  When an earlier mutation in the batch wrote the same document, the rev the
  412 compared was written by the batch itself and thrown away by the
  rollback, so a client retrying with it gets another 412. `on_412/4` swaps
  `details.actual` for the committed rev, read after the rollback (`nil` when
  the document does not exist). `expected`, `id` and `index` stay as they
  were. A document no earlier mutation touched answers as before.
  """

  alias Barkpark.Content
  alias Barkpark.Content.DraftId
  alias Barkpark.Repo

  @doc """
  Rewrites `details.actual` of a batch's `{:error, {:rev_mismatch, details}}`
  (or `{:error, {:field_conflict, details}}`) to the committed rev; any other result passes through unchanged. Skipped
  inside an enclosing transaction, which the rollback has already doomed.
  """
  def on_412(
        {:error, {:rev_mismatch, %{id: id, index: index} = details}} = result,
        mutations,
        dataset,
        opts
      )
      when is_binary(id) and is_integer(index) and is_list(mutations) do
    if not Repo.in_transaction?() and touched_earlier?(mutations, index, id) do
      {:error, {:rev_mismatch, Map.put(details, :actual, committed_rev(id, dataset, opts))}}
    else
      result
    end
  end

  # A 422 `field_conflict` names the same `actual` (task-826d977bfd0a6ad8).
  def on_412(
        {:error, {:field_conflict, %{id: id, index: index} = details}} = result,
        mutations,
        dataset,
        opts
      )
      when is_binary(id) and is_integer(index) and is_list(mutations) do
    if not Repo.in_transaction?() and touched_earlier?(mutations, index, id) do
      {:error, {:field_conflict, Map.put(details, :actual, committed_rev(id, dataset, opts))}}
    else
      result
    end
  end

  def on_412(result, _mutations, _dataset, _opts), do: result

  defp touched_earlier?(mutations, index, id) do
    target = DraftId.published_id(id)

    mutations
    |> Enum.take(index)
    |> Enum.any?(fn m ->
      case doc_id(m) do
        nil -> false
        other -> DraftId.published_id(other) == target
      end
    end)
  end

  defp doc_id(%{} = m) do
    Enum.find_value(m, fn
      {_verb, %{"_id" => id}} when is_binary(id) -> id
      {_verb, %{"id" => id}} when is_binary(id) -> id
      {_verb, %{"doc_id" => id}} when is_binary(id) -> id
      _ -> nil
    end)
  end

  defp doc_id(_), do: nil

  defp committed_rev(id, dataset, opts) do
    with {:ok, type} when is_binary(type) <- Content.Query.document_type(id, dataset, opts),
         {:ok, %{doc_id: ^id, rev: rev}} <- Content.get_document(id, type, dataset, opts) do
      rev
    else
      _ -> nil
    end
  end
end
