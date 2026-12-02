defmodule BarkparkWeb.ActionsController do
  @moduledoc """
  Sanity's Actions API: `POST /w/:ws/p/:project/v{apiVersion}/data/actions/:dataset`
  with `{"actions": [...], "dryRun"?, "transactionId"?}`, what `@sanity/client`'s
  `client.action()` and Sanity Studio's document actions send.

  Each action becomes the verbs `/v1/data/mutate` already runs
  (`Barkpark.Content.Mutations`), and the whole request is ONE batch on the
  `:scoped_mutate` pipeline: it commits together or not at all, with every gate
  and fence a mutate batch has. The answer is Sanity's `{transactionId}`;
  `dryRun` runs the batch and writes nothing. The supported actions are listed
  in docs/contracts/sanity-mutate.md. Version and release actions are refused:
  releases are not supported yet.

  The publish rev fences (`ifDraftRevisionId`, `ifPublishedRevisionId`) are
  compared with the stored rows when the request is read, before the batch
  opens; a write landing between that read and the batch is not caught by them.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{DraftId, Query, Warnings}
  alias BarkparkWeb.{ErrorResponse, MutateController}
  alias BarkparkWeb.Plugs.RequireWithinQuota

  @prefix "sanity.action.document."

  def actions(conn, %{"dataset" => dataset, "actions" => [_ | _] = actions}) do
    with {:ok, dry_run} <- MutateController.dry_run_flag(conn.params["dryRun"]),
         {:ok, scope, _resolved} <- MutateController.resolve_write_scope(conn),
         opts =
           [source: :api, dry_run: dry_run] ++
             scope ++ [in_transaction: &Barkpark.Idempotency.mark_committed/0],
         {:ok, mutations} <- translate_all(actions, dataset, opts),
         :ok <- within_cap(mutations) do
      Warnings.reset()

      case Content.apply_mutations(mutations, dataset, opts) do
        {:ok, {tx_id, _results}} ->
          body = %{transactionId: tx_id}
          body = if dry_run, do: Map.put(body, :dryRun, true), else: body

          body =
            case Warnings.drain() do
              [] -> body
              warnings -> Map.put(body, :warnings, warnings)
            end

          json(conn, body)

        {:error, reason} ->
          MutateController.respond_with_error(conn, reason)
      end
    else
      {:refuse, status, fields} -> ErrorResponse.emit_fields(conn, status, fields)
      {:error, reason} -> MutateController.respond_with_error(conn, reason)
    end
  end

  def actions(conn, _params) do
    {:refuse, status, fields} = invalid("the body must carry a non-empty actions list")
    ErrorResponse.emit_fields(conn, status, fields)
  end

  # The mutate batch's caps (`RequireWithinQuota` reads them off a `mutations`
  # body only): one action can become several mutations.
  defp within_cap(mutations) do
    max = RequireWithinQuota.max_mutations()
    max_deletes = RequireWithinQuota.max_delete_mutations()
    deletes = Enum.count(mutations, &Map.has_key?(&1, "delete"))

    cond do
      length(mutations) > max -> {:error, {:batch_too_large, length(mutations), max}}
      deletes > max_deletes -> {:error, {:delete_batch_too_large, deletes, max_deletes}}
      true -> :ok
    end
  end

  defp translate_all(actions, dataset, opts) do
    actions
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {action, i}, {:ok, acc} ->
      case translate(action, dataset, opts) do
        {:ok, mutations} -> {:cont, {:ok, acc ++ mutations}}
        {:refuse, status, fields} -> {:halt, {:refuse, status, Map.put(fields, :index, i)}}
        {:error, {:rev_mismatch, d}} -> {:halt, {:error, {:rev_mismatch, Map.put(d, :index, i)}}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @verbs ~w(create delete discard edit publish unpublish)

  defp translate(%{"actionType" => @prefix <> verb} = a, dataset, opts) when verb in @verbs,
    do: translate(verb, a, dataset, opts)

  defp translate(%{"actionType" => "sanity.action." <> rest}, _dataset, _opts) do
    if String.starts_with?(rest, ["release.", "document.version."]),
      do: invalid("sanity.action.#{rest} is not supported: releases are not supported yet"),
      else: unknown("sanity.action." <> rest)
  end

  defp translate(%{"actionType" => type}, _dataset, _opts), do: unknown(type)

  defp translate(_action, _dataset, _opts),
    do: invalid("an action must be an object with actionType")

  defp translate("publish", a, dataset, opts) do
    with {:ok, pub, draft} <- pair(a),
         {:ok, type} <- type_of([draft, pub], dataset, opts),
         :ok <- fence(draft, type, a["ifDraftRevisionId"], dataset, opts),
         :ok <- fence(pub, type, a["ifPublishedRevisionId"], dataset, opts),
         do: {:ok, [%{"publish" => %{"id" => pub, "type" => type}}]}
  end

  defp translate("unpublish", a, dataset, opts) do
    with {:ok, pub, draft} <- pair(a),
         {:ok, type} <- type_of([pub, draft], dataset, opts),
         do: {:ok, [%{"unpublish" => %{"id" => pub, "type" => type}}]}
  end

  defp translate("discard", %{"draftId" => "drafts." <> _ = draft}, dataset, opts) do
    with {:ok, type} <- type_of([draft], dataset, opts),
         do: {:ok, [%{"discardDraft" => %{"id" => draft, "type" => type}}]}
  end

  defp translate("discard", _a, _dataset, _opts), do: invalid("discard needs a drafts. draftId")

  # Deletes the published document and the draft named in `includeDrafts`. A
  # draft the request does not name is never deleted by it: 409 instead.
  defp translate("delete", %{"publishedId" => pub} = a, dataset, opts) when is_binary(pub) do
    drafts = a["includeDrafts"] || []
    draft = DraftId.draft_id(pub)

    if DraftId.draft?(pub) or not is_list(drafts) or drafts -- [draft] != [] do
      invalid("publishedId must be a bare id and includeDrafts may name only #{draft}")
    else
      with {:ok, type} <- type_of([pub | drafts], dataset, opts) do
        if draft not in drafts and row?(draft, type, dataset, opts) do
          {:refuse, 409,
           %{code: "conflict", message: "#{draft} exists: name it in includeDrafts to delete it"}}
        else
          {:ok, Enum.map(drafts ++ [pub], &delete_mutation(&1, type))}
        end
      end
    end
  end

  # Creates the draft `drafts.<publishedId>`. `ifExists` decides what happens
  # when the document (its draft or its published version) is already there.
  defp translate("create", %{"publishedId" => pub, "attributes" => %{} = attrs} = a, ds, opts)
       when is_binary(pub) do
    draft = DraftId.draft_id(pub)

    cond do
      DraftId.draft?(pub) or Map.get(attrs, "_id", draft) != draft ->
        invalid("create needs a bare publishedId and attributes whose _id, if any, is #{draft}")

      a["ifExists"] not in ["fail", "ignore"] ->
        invalid("ifExists must be \"fail\" or \"ignore\"")

      true ->
        case {type_of([draft, pub], ds, opts), a["ifExists"]} do
          {{:error, :not_found}, _} -> {:ok, [%{"create" => Map.put(attrs, "_id", draft)}]}
          {{:ok, _}, "fail"} -> {:error, :conflict}
          {{:ok, _}, "ignore"} -> {:ok, []}
        end
    end
  end

  # Patches the draft; a document with no draft gets one from its published
  # version first, as a `/v1` patch on the bare id does.
  defp translate("edit", %{"patch" => %{} = patch} = a, dataset, opts) do
    with {:ok, pub, draft} <- pair(a),
         {:ok, type} <- type_of([draft, pub], dataset, opts),
         do: {:ok, [%{"patch" => Map.merge(patch, %{"id" => pub, "type" => type})}]}
  end

  defp translate(verb, _a, _dataset, _opts),
    do:
      invalid("#{@prefix}#{verb} is missing a field it needs (publishedId, attributes or patch)")

  # `ifExists`: a draft already deleted by the same batch, or never there, is done.
  defp delete_mutation(id, type),
    do: %{"delete" => %{"id" => id, "type" => type, "ifExists" => true}}

  defp unknown(type) when is_binary(type) do
    known = Enum.map_join(@verbs, ", ", &(@prefix <> &1))
    invalid("unknown actionType #{inspect(type)}; this server takes #{known}")
  end

  defp unknown(_type), do: invalid("actionType must be a string")

  # `publishedId` is the bare id; `draftId`, when sent, is its `drafts.` twin.
  defp pair(%{"publishedId" => pub} = a) when is_binary(pub) do
    draft = DraftId.draft_id(pub)

    if not DraftId.draft?(pub) and Map.get(a, "draftId", draft) == draft,
      do: {:ok, pub, draft},
      else: invalid("publishedId must be a bare id and draftId, if sent, #{draft}")
  end

  defp pair(_a), do: invalid("this action needs publishedId")

  defp type_of(ids, dataset, opts) do
    Enum.find_value(ids, {:error, :not_found}, fn id ->
      case Query.document_type(id, dataset, opts) do
        {:ok, type} -> {:ok, type}
        :error -> nil
      end
    end)
  end

  defp row?(id, type, dataset, opts),
    do: match?({:ok, _}, Content.get_document(id, type, dataset, opts))

  defp fence(_id, _type, nil, _dataset, _opts), do: :ok

  defp fence(id, type, expected, dataset, opts) do
    case Content.get_document(id, type, dataset, opts) do
      {:ok, %{rev: ^expected}} -> :ok
      {:ok, doc} -> {:error, {:rev_mismatch, %{expected: expected, actual: doc.rev, id: id}}}
      _ -> {:error, {:rev_mismatch, %{expected: expected, actual: nil, id: id}}}
    end
  end

  defp invalid(message),
    do:
      {:refuse, 400,
       %{code: "malformed", message: message, description: message, type: "validationError"}}
end
