defmodule BarkparkWeb.ActionsController do
  @moduledoc """
  Sanity's Actions API (`client.action()`, Studio document actions):
  `POST /w/:ws/p/:project/v{apiVersion}/data/actions/:dataset` with
  `{actions, dryRun?}`. Each action becomes the mutation `/v1/data/mutate` runs
  (publish, unpublish, discardDraft, delete, create / createIfNotExists, patch)
  and the list goes through `Content.apply_mutations/3` as one batch: it
  commits whole or not at all, behind every gate of the mutate door. The list
  is in docs/contracts/sanity-mutate.md. Version and release actions are not
  supported; an unknown `actionType` is a 400. The answer is `{transactionId}`.
  """
  use BarkparkWeb, :controller

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  alias Barkpark.Content
  alias Barkpark.Content.{DraftId, Warnings}
  alias BarkparkWeb.ErrorResponse
  alias BarkparkWeb.Plugs.RequireWritePermission

  @prefix "sanity.action.document."

  def actions(conn, %{"dataset" => dataset, "actions" => [_ | _] = actions}) do
    scope = scope_opts(conn)

    with {:ok, dry_run} <- dry_run_flag(conn.params["dryRun"]),
         {:ok, mutations} <- to_mutations(actions, dataset, scope),
         :ok <- reader_check(conn, mutations, dataset, scope) do
      opts =
        [source: :api, dry_run: dry_run] ++
          scope ++ [in_transaction: &Barkpark.Idempotency.mark_committed/0]

      Warnings.reset()
      result = Content.apply_mutations(mutations, dataset, opts)
      Warnings.drain()

      case result do
        {:ok, {tx_id, _results}} -> json(conn, %{transactionId: tx_id})
        {:error, _} = error -> ErrorResponse.emit(conn, error)
      end
    else
      {:bad_request, message} -> bad_request(conn, message)
      {:error, _} = error -> ErrorResponse.emit(conn, error)
    end
  end

  def actions(conn, _params),
    do: bad_request(conn, "the body must carry a non-empty \"actions\" list")

  defp dry_run_flag(nil), do: {:ok, false}
  defp dry_run_flag(flag) when flag in [true, "true"], do: {:ok, true}
  defp dry_run_flag(flag) when flag in [false, "false"], do: {:ok, false}
  defp dry_run_flag(other), do: {:error, {:invalid_dry_run, other}}

  # A read seat that reached here through RequireWritePermission's reader arm
  # is held to the same batch check as on the mutate door.
  defp reader_check(conn, mutations, dataset, opts) do
    if conn.assigns[RequireWritePermission.reader_assign()] == true,
      do: Barkpark.Content.ReaderWrites.check_batch(mutations, dataset, opts),
      else: :ok
  end

  defp to_mutations(actions, dataset, opts) do
    actions
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {action, i}, {:ok, acc} ->
      case to_mutation(action, dataset, opts) do
        {:ok, m} -> {:cont, {:ok, [m | acc]}}
        {:bad_request, message} -> {:halt, {:bad_request, "actions[#{i}]: #{message}"}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      other -> other
    end
  end

  defp to_mutation(%{"actionType" => @prefix <> kind} = a, dataset, opts)
       when kind in ~w(publish unpublish discard delete edit) do
    with {:ok, pid} <- ids(a, kind),
         {:ok, type} <- type_of(pid, dataset, opts) do
      action(kind, a, pid, type, dataset, opts)
    end
  end

  defp to_mutation(%{"actionType" => @prefix <> "create"} = a, _dataset, _opts) do
    with {:ok, pid} <- ids(a, "create") do
      case a["attributes"] do
        %{"_type" => type} = attrs when is_binary(type) ->
          attrs = Map.put(attrs, "_id", pid)

          case Map.get(a, "ifExists", "fail") do
            "fail" ->
              {:ok, %{"create" => attrs}}

            "ignore" ->
              {:ok, %{"createIfNotExists" => attrs}}

            other ->
              {:bad_request, "ifExists must be \"fail\" or \"ignore\", got #{inspect(other)}"}
          end

        _ ->
          {:bad_request, "attributes must be an object with a _type"}
      end
    end
  end

  defp to_mutation(%{"actionType" => type}, _dataset, _opts) when is_binary(type),
    do: {:bad_request, "unsupported actionType #{inspect(type)}"}

  defp to_mutation(_action, _dataset, _opts),
    do: {:bad_request, "each action must be an object with an actionType"}

  defp action("publish", a, pid, type, dataset, opts) do
    with :ok <- rev_fence(DraftId.draft_id(pid), a["ifDraftRevisionId"], type, dataset, opts),
         :ok <- rev_fence(pid, a["ifPublishedRevisionId"], type, dataset, opts),
         do: {:ok, %{"publish" => %{"id" => pid, "type" => type}}}
  end

  defp action("unpublish", _a, pid, type, _dataset, _opts),
    do: {:ok, %{"unpublish" => %{"id" => pid, "type" => type}}}

  defp action("discard", _a, pid, type, _dataset, _opts),
    do: {:ok, %{"discardDraft" => %{"id" => pid, "type" => type}}}

  defp action("delete", a, pid, type, dataset, opts) do
    case Map.get(a, "includeDrafts", []) do
      drafts when is_list(drafts) ->
        cond do
          Enum.any?(drafts, &(&1 != DraftId.draft_id(pid))) ->
            {:bad_request, "includeDrafts may name only #{DraftId.draft_id(pid)}"}

          drafts == [] and row?(DraftId.draft_id(pid), type, dataset, opts) ->
            {:ok, %{"unpublish" => %{"id" => pid, "type" => type}}}

          true ->
            {:ok, %{"delete" => %{"id" => pid, "type" => type}}}
        end

      _ ->
        {:bad_request, "includeDrafts must be a list of draft ids"}
    end
  end

  defp action("edit", a, pid, type, _dataset, _opts) do
    case a["patch"] do
      %{} = patch -> {:ok, %{"patch" => Map.merge(patch, %{"id" => pid, "type" => type})}}
      _ -> {:bad_request, "patch must be an object"}
    end
  end

  # The bare published id the action addresses. `draftId`, when sent, must be
  # its `drafts.` twin (a version id such as `versions.<release>.<id>` is not).
  defp ids(a, kind) do
    pid =
      a["publishedId"] ||
        (kind == "discard" && is_binary(a["draftId"]) && DraftId.published_id(a["draftId"]))

    did = a["draftId"]

    cond do
      not is_binary(pid) or pid == "" or DraftId.draft?(pid) ->
        {:bad_request, "publishedId must be a document id without the drafts. prefix"}

      not is_nil(did) and did != DraftId.draft_id(pid) ->
        {:bad_request, "draftId must be drafts.#{pid}"}

      true ->
        {:ok, pid}
    end
  end

  defp type_of(pid, dataset, opts) do
    case Barkpark.Content.Query.document_type(pid, dataset, opts) do
      {:ok, type} -> {:ok, type}
      :error -> {:error, :not_found}
    end
  end

  # `ifDraftRevisionId` / `ifPublishedRevisionId`: checked against the stored
  # row before the batch runs; a stale rev (or a missing row) is a 412.
  defp rev_fence(_id, nil, _type, _dataset, _opts), do: :ok

  defp rev_fence(id, expected, type, dataset, opts) do
    actual =
      case Content.get_document(id, type, dataset, opts) do
        {:ok, %{doc_id: ^id, rev: rev}} -> rev
        _ -> nil
      end

    if actual == expected,
      do: :ok,
      else: {:error, {:rev_mismatch, %{expected: expected, actual: actual, id: id}}}
  end

  defp row?(id, type, dataset, opts),
    do: match?({:ok, %{doc_id: ^id}}, Content.get_document(id, type, dataset, opts))

  defp bad_request(conn, message) do
    ErrorResponse.emit_fields(conn, 400, %{
      code: "bad_request",
      message: message,
      description: message,
      type: "validationError"
    })
  end
end
