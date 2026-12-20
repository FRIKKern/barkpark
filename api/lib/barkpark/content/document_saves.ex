defmodule Barkpark.Content.DocumentSaves do
  @moduledoc """
  Decide a frozen document or field batch under the same lock as discard.
  A receipt is the only answer a write or settlement returns. It contains
  neither document content nor a view proof.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Content, Repo}
  alias Barkpark.Content.{Document, DocumentAccess, Scope}
  alias Barkpark.Content.{Broadcast, CallerContext, DraftId, Envelope, InsertOnly}
  alias Barkpark.Content.{RequestDigest, Writer, WriteScope}
  alias Barkpark.Content.DocumentSaveRequest, as: Request
  alias Barkpark.Content.Papers.BlockOps
  alias Barkpark.ManagedRuntime.WriteAdmission.Door
  alias Barkpark.PortableDoc.FieldVocabulary

  def run(action, id, type, dataset, field, opts) do
    cond do
      Content.blocks_type?(type) ->
        {:error, :blocks_type}

      Repo.in_transaction?() ->
        # The block op helper joins a caller's transaction without locking.
        # This entry point must own the lock, savepoint and effect queues.
        {:error, :nested_save}

      true ->
        id = DraftId.published_id(id)

        Door.admit(fn ->
          BlockOps.with_document_ops_lock(id, type, dataset, opts, fn locked ->
            with {:ok, caller} <- caller(locked[:caller_context]),
                 {:ok, {ws, project}} <- WriteScope.resolve_write_scope(locked) do
              scope = Request.scope(ws, project, dataset, type, id, field, caller)

              opts =
                Keyword.merge(locked, workspace_id: ws, project_id: project, exact_project: true)

              target = %{id: id, type: type, dataset: dataset, field: field, opts: opts}
              dispatch(action, scope, target)
            end
          end)
        end)
    end
  end

  defp caller(%CallerContext{user_id: id}) when is_binary(id), do: {:ok, {:member, id}}
  defp caller(%CallerContext{token_id: id}) when is_binary(id), do: {:ok, {:token, id}}
  defp caller(_), do: {:error, :forbidden}

  defp dispatch(:open, scope, target) do
    with {:ok, _} <- readable(target, :open), do: Request.open(scope)
  end

  defp dispatch({:close, id}, scope, target) do
    case Request.lookup(scope, id) do
      {:error, :request_gone} ->
        {:ok, :closed}

      {:ok, row} ->
        with {:ok, _} <- readable(target, :close), do: Request.close(row, id)

      error ->
        error
    end
  end

  defp dispatch({:settle, id}, scope, target) do
    with {:ok, row} <- Request.lookup(scope, id),
         {:ok, _} <- readable(target, :settle) do
      if row.decided_id == id,
        do: {:ok, Request.receipt(row)},
        else: {:ok, Request.decide(row, nil, nil)}
    end
  end

  defp dispatch({:write, id, save}, scope, target) do
    with {:ok, row} <- Request.lookup(scope, id) do
      digest = RequestDigest.bound_scope("save-v1", save)
      replay? = row.decided_id == id
      mode = if replay? or row.blocked, do: :check, else: :write

      with {:ok, doc} <- readable(target, mode) do
        cond do
          replay? and not is_nil(row.digest) and row.digest != digest ->
            {:error, :request_mismatch}

          replay? and not is_nil(row.rev) ->
            {:ok, Request.receipt(row)}

          replay? ->
            {:ok, {:refused, :request_retired, Request.receipt(row)}}

          row.blocked ->
            retire(row, digest, :request_retired)

          true ->
            write(row, digest, target, doc, save)
        end
      end
    end
  end

  # The HTTP pipeline rechecks the seat or live edit share on every call.
  # Recheck row visibility and the exact destination too, even on replay.
  defp readable(%{type: type, dataset: dataset, opts: opts} = target, mode) do
    with :ok <- DocumentAccess.check_generic_write(type),
         {:ok, schema} <- Content.Schema.get_schema_for_redaction(type, dataset, opts),
         :ok <- check_field(schema, target.field),
         {:ok, doc} <- current(target, mode),
         true <- is_nil(doc) or DocumentAccess.generic?(doc) do
      field = target.field || "blocks"
      owner = doc && doc.owner_id

      if Envelope.content_field_readable?(schema, field, opts[:caller_context], owner),
        do: {:ok, doc},
        else: {:error, :forbidden}
    else
      {:error, :invalid_field} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp check_field(_schema, nil), do: :ok

  defp check_field(schema, name) do
    field = Enum.find(schema.fields || [], &(&1["name"] == name))
    if field && FieldVocabulary.blocks_field?(field), do: :ok, else: {:error, :invalid_field}
  end

  defp current(%{id: id, type: type, dataset: dataset, opts: opts}, mode) do
    if mode == :write, do: InsertOnly.lock!(id, dataset, opts[:workspace_id])
    opts = Keyword.put(opts, :for_update, mode == :write)

    draft = DraftId.draft_id(id)

    case Content.get_document(draft, type, dataset, opts) do
      {:error, :not_found} ->
        # An owner or grant fence can hide a draft. Never write from the
        # published twin over a draft this caller cannot read.
        existing =
          from d in Document,
            where: d.doc_id == ^draft and d.type == ^type and d.dataset == ^dataset

        scoped = Scope.scope_to_workspace(existing, opts[:workspace_id], opts[:project_id])

        if Repo.exists?(scoped),
          do: {:error, :not_found},
          else: published(id, type, dataset, opts, mode)

      result ->
        result
    end
  end

  defp published(id, type, dataset, opts, mode) do
    case Content.get_document(id, type, dataset, opts) do
      {:error, :not_found} when mode in [:settle, :check, :close] ->
        # An unpublished draft may have been the last row. A restricted
        # caller must still prove row access if an owner or grant gates it.
        if opts[:grant_scoped] || Content.owner_scoped?(type, dataset, opts),
          do: {:error, :not_found},
          else: {:ok, nil}

      result ->
        result
    end
  end

  defp write(row, digest, target, doc, %{"ifRev" => rev, "ops" => ops}) do
    opts = Keyword.put(target.opts, :if_rev, rev)

    result =
      Repo.write_savepoint(fn ->
        case target.field do
          nil ->
            Content.apply_document_block_ops(doc.doc_id, doc.type, ops, doc.dataset, opts)

          field ->
            Content.apply_field_block_ops(doc.doc_id, doc.type, field, ops, doc.dataset, opts)
        end
      end)

    case result do
      {:ok, saved} ->
        {:ok, Request.decide(row, digest, saved)}

      {:error, {:write_admission, _}} = transient ->
        transient

      {:error, :not_found} = missing ->
        missing

      {:error, reason} ->
        # The transaction commits only the retirement. Forget effects queued
        # before a post-write guard failed, just as on a full rollback.
        Broadcast.claim_deferred_queue()
        Writer.clear_deferred_after_save()
        reason = BlockOps.draft_forked_under(reason, doc.doc_id, doc.type, doc.dataset, opts)
        retire(row, digest, reason)
    end
  end

  defp retire(row, digest, reason) do
    {:ok, {:refused, reason, Request.decide(row, digest, nil)}}
  end
end
