defmodule Barkpark.Tenancy.WorkspaceDocuments do
  @moduledoc """
  Deletes every document of a workspace that `Tenancy.delete_workspace/1` is
  tearing down, inside its transaction, so each delete fires the plugin
  `:before_delete` / `:after_delete` hooks with `source: :workspace_delete`.
  Integrity checks step aside. Cleanup hooks still run, and a before-delete
  cleanup failure rolls back the whole teardown.

  Shared documents (BOTH drafts and published rows) go through
  `Content.delete_document/4`, which deletes both variants. That reader hides
  plugin-managed documents, so for them it answered `:not_found` and the SQL
  cascade removed the rows with no hook, leaving the plugin's own storage, such
  as Barkifact asset blobs, behind. Managed documents are resolved with a raw
  query instead and deleted through `Lifecycle.delete_resolved_document/5`, as
  dataset deletion does.
  """

  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Content.{Document, DocumentAccess, Lifecycle}
  alias Barkpark.Plugins.Hooks
  alias Barkpark.Repo

  @spec delete_all(binary()) :: :ok | {:error, term()}
  def delete_all(ws_id) do
    with :ok <- delete_documents(ws_id), do: Hooks.before_delete_scope({:workspace, ws_id})
  end

  defp delete_documents(ws_id) do
    rows =
      Document
      |> where([d], d.workspace_id == ^ws_id)
      |> select([d], %{
        doc_id: d.doc_id,
        type: d.type,
        dataset: d.dataset,
        dataset_id: d.dataset_id,
        plugin_managed: d.plugin_managed
      })
      |> Repo.all()
      # Normalise the draft prefix so a doc that exists as BOTH a draft and a
      # published row is deleted once.
      |> Enum.map(&%{&1 | doc_id: Content.published_id(&1.doc_id)})

    {managed, shared} = Enum.split_with(rows, &(not DocumentAccess.generic?(&1)))
    opts = [workspace_id: ws_id, fixed_documents: :skip, source: :workspace_delete]

    shared
    |> Enum.map(&{&1.doc_id, &1.type, &1.dataset})
    |> Enum.uniq()
    |> Enum.map(fn {id, type, dataset} ->
      fn -> Content.delete_document(id, type, dataset, opts) end
    end)
    |> Enum.concat(
      managed
      |> Enum.map(&Map.delete(&1, :plugin_managed))
      |> Enum.uniq()
      |> Enum.map(fn row -> fn -> delete_managed(row, opts) end end)
    )
    |> Enum.reduce_while(:ok, fn delete, :ok ->
      case delete.() do
        {:ok, _} -> {:cont, :ok}
        # Fixed documents go too. :not_found: both rows gone (a race, an earlier pass).
        {:error, :not_found} -> {:cont, :ok}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp delete_managed(%{doc_id: id, type: type, dataset: dataset} = row, opts) do
    ids = [id, Content.draft_id(id)]

    Document
    |> where([d], d.workspace_id == ^opts[:workspace_id] and d.type == ^type and d.doc_id in ^ids)
    |> in_dataset(row)
    |> Repo.all()
    |> Enum.sort_by(&(&1.doc_id != id))
    |> Lifecycle.delete_resolved_document(id, type, dataset, opts)
  end

  defp in_dataset(query, %{dataset_id: nil, dataset: dataset}),
    do: where(query, [d], is_nil(d.dataset_id) and d.dataset == ^dataset)

  defp in_dataset(query, %{dataset_id: dataset_id}),
    do: where(query, [d], d.dataset_id == ^dataset_id)
end
