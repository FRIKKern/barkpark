defmodule Barkpark.Tenancy.WorkspaceDocuments do
  @moduledoc """
  Deletes workspace documents inside the `Tenancy.delete_workspace/1`
  transaction. Each document delete fires lifecycle hooks with
  `source: :workspace_delete` so integrity hooks such as Bulldocs can let
  the workspace and all its documents go together.

  `Content.delete_document/4` deletes shared documents and their draft variants.
  Plugin-managed documents are resolved by a raw query and deleted through
  `Lifecycle.delete_resolved_document/5`, as in dataset teardown.

  After the document deletes, `:before_delete_scope` runs before the workspace
  cascade removes retained revisions. Barkifact uses this hook to queue blob
  cleanup from those revisions. If a before hook halts, the teardown rolls back.
  """

  import Ecto.Query

  alias Barkpark.Content
  alias Barkpark.Content.{Broadcast, Document, DocumentAccess, DocumentHold, Lifecycle}
  alias Barkpark.Repo
  alias Barkpark.Tenancy.{DefaultScopeCache, ScopeTeardownLock}

  @doc """
  Run `fun` in the workspace's delete transaction, with every open document of
  the workspace held (`Content.DocumentHold`) until it has committed or rolled
  back, and own the broadcasts it queues.
  """
  @spec delete_scope(binary(), (-> term())) :: {:ok, term()} | {:error, term()}
  def delete_scope(ws_id, fun) do
    DocumentHold.run([{:workspace, ws_id}], :delete, fn ->
      Broadcast.with_deferred_queue(fn -> DefaultScopeCache.transaction(fun) end)
    end)
  end

  @spec delete_all(binary()) :: :ok | {:error, term()}
  def delete_all(ws_id) do
    # #36389 item 3: a Barkifact writer in flight commits before the walk, a
    # later one waits for this transaction (`ScopeTeardownLock`).
    with :ok <- ScopeTeardownLock.exclusive!({:workspace, ws_id}),
         :ok <- delete_documents(ws_id),
         do: Lifecycle.before_delete_scope({:workspace, ws_id})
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
