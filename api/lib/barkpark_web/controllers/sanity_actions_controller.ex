defmodule BarkparkWeb.SanityActionsController do
  @moduledoc """
  Sanity's Actions API: `POST /w/:ws/p/:project/v<apiVersion>/data/actions/:dataset`
  (`client.action()`, Studio's document actions). Each action becomes the
  mutation `data/mutate` already applies, and the list runs as ONE
  `Content.apply_mutations/3` batch: every action commits or none does. The
  action-to-mutation table is docs/contracts/sanity-mutate.md. The answer is
  `{transactionId}`, minted here, as on `data/mutate`.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{DraftId, Warnings}
  alias BarkparkWeb.ErrorResponse

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @prefix "sanity.action.document."
  @actions ~w(create delete discard edit publish replaceDraft unpublish)
  @supported Enum.map(@actions, &(@prefix <> &1))

  def create(conn, %{"dataset" => dataset} = params) do
    opts = scope_opts(conn)

    with {:ok, dry_run} <- dry_run_flag(params["dryRun"]),
         {:ok, actions} <- action_list(params["actions"]),
         {:ok, mutations} <- to_mutations(actions, dataset, opts) do
      opts =
        [source: :api, api_shape_checks: true, dry_run: dry_run] ++
          opts ++ [in_transaction: &Barkpark.Idempotency.mark_committed/0]

      # The publish wall queues advisories in this process; this answer has no
      # field for them, so they are cleared before and after the batch.
      Warnings.reset()
      result = Content.apply_mutations(mutations, dataset, opts)
      Warnings.reset()

      case result do
        {:ok, {tx_id, _results}} ->
          body = %{transactionId: tx_id}
          json(conn, if(dry_run, do: Map.put(body, :dryRun, true), else: body))

        {:error, reason} ->
          error(conn, reason)
      end
    else
      {:error, reason} -> error(conn, reason)
    end
  end

  defp error(conn, {:bad_action, index, message}) do
    ErrorResponse.emit_custom(conn, 400, "malformed", message, %{
      index: index,
      supported: @supported
    })
  end

  defp error(conn, reason), do: ErrorResponse.emit(conn, {:error, reason})

  # As `data/mutate`: anything but a boolean is refused, never read as false.
  defp dry_run_flag(nil), do: {:ok, false}
  defp dry_run_flag(flag) when flag in [true, "true"], do: {:ok, true}
  defp dry_run_flag(flag) when flag in [false, "false"], do: {:ok, false}
  defp dry_run_flag(other), do: {:error, {:invalid_dry_run, other}}

  defp action_list([_ | _] = actions), do: {:ok, actions}
  defp action_list(_), do: {:error, {:bad_action, nil, "actions must be a non-empty list"}}

  # Types are read before the batch; a document an earlier `create` in the
  # same request makes is typed from its attributes.
  defp to_mutations(actions, dataset, opts) do
    actions
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], %{}}, fn {action, i}, {:ok, acc, types} ->
      case action(action, dataset, opts, types) do
        {:ok, mutation, types} -> {:cont, {:ok, [mutation | acc], types}}
        {:error, reason} -> {:halt, {:error, at(reason, i)}}
      end
    end)
    |> case do
      {:ok, mutations, _types} -> {:ok, Enum.reverse(mutations)}
      error -> error
    end
  end

  defp at({:bad_action, nil, message}, i), do: {:bad_action, i, "actions[#{i}]: " <> message}
  defp at({:rev_mismatch, %{} = details}, i), do: {:rev_mismatch, Map.put(details, :index, i)}
  defp at(reason, _i), do: reason

  defp action(%{"actionType" => @prefix <> "create", "attributes" => %{} = attrs} = a, _, _, ts) do
    with {:ok, did, ts} <- draft_target(a, attrs, ts),
         {:ok, verb} <- if_exists(a["ifExists"]),
         do: {:ok, %{verb => Map.put(attrs, "_id", did)}, ts}
  end

  # The draft's content becomes exactly `attributes`; a missing draft is made.
  defp action(
         %{"actionType" => @prefix <> "replaceDraft", "attributes" => %{} = attrs} = a,
         _,
         _,
         ts
       ) do
    with {:ok, did, ts} <- draft_target(a, attrs, ts),
         do: {:ok, %{"createOrReplace" => Map.put(attrs, "_id", did)}, ts}
  end

  defp action(%{"actionType" => @prefix <> "publish"} = a, dataset, opts, ts) do
    with {:ok, pid} <- published_id(a),
         :ok <- same_id(Map.get(a, "draftId", DraftId.draft_id(pid)), DraftId.draft_id(pid)),
         {:ok, type} <- type_of(pid, dataset, opts, ts),
         :ok <- fence(DraftId.draft_id(pid), type, a["ifDraftRevisionId"], dataset, opts),
         :ok <- fence(pid, type, a["ifPublishedRevisionId"], dataset, opts) do
      {:ok,
       %{"publish" => %{"id" => pid, "type" => type, "publishApproval" => a["publishApproval"]}},
       ts}
    end
  end

  defp action(%{"actionType" => @prefix <> "unpublish"} = a, dataset, opts, ts) do
    with {:ok, pid} <- published_id(a),
         :ok <- same_id(Map.get(a, "draftId", DraftId.draft_id(pid)), DraftId.draft_id(pid)),
         {:ok, type} <- type_of(pid, dataset, opts, ts) do
      op = a |> Map.take(["force"]) |> Map.merge(%{"id" => pid, "type" => type})
      {:ok, %{"unpublish" => op}, ts}
    end
  end

  defp action(%{"actionType" => @prefix <> "discard", "draftId" => "drafts." <> pid}, d, o, ts)
       when pid != "" do
    with {:ok, type} <- type_of(pid, d, o, ts),
         do: {:ok, %{"discardDraft" => %{"id" => pid, "type" => type}}, ts}
  end

  defp action(%{"actionType" => @prefix <> "delete"} = a, dataset, opts, ts) do
    with {:ok, pid} <- published_id(a),
         {:ok, drafts} <- include_drafts(a["includeDrafts"], pid) do
      op = a |> Map.take(["force"]) |> Map.put("id", pid)

      cond do
        DraftId.draft_id(pid) in drafts ->
          {:ok, %{"delete" => op}, ts}

        row?(DraftId.draft_id(pid), dataset, opts, ts) ->
          with {:ok, type} <- type_of(pid, dataset, opts, ts),
               do: {:ok, %{"unpublish" => Map.put(op, "type", type)}, ts}

        true ->
          {:ok, %{"delete" => op}, ts}
      end
    end
  end

  defp action(%{"actionType" => @prefix <> "edit", "patch" => %{} = patch} = a, _, _, ts) do
    with {:ok, pid} <- published_id(a),
         :ok <- same_id(Map.get(a, "draftId", DraftId.draft_id(pid)), DraftId.draft_id(pid)) do
      {:ok, %{"patch" => patch |> Map.drop(["id", "type"]) |> Map.put("id", pid)}, ts}
    end
  end

  defp action(%{"actionType" => type}, _dataset, _opts, _ts) when type in @supported,
    do:
      {:error,
       {:bad_action, nil, "#{type} is missing a required field or has one of the wrong shape"}}

  defp action(%{"actionType" => type}, _dataset, _opts, _ts),
    do: {:error, {:bad_action, nil, "unknown actionType #{inspect(type)}"}}

  defp action(_action, _dataset, _opts, _ts),
    do: {:error, {:bad_action, nil, "an action must be an object with an actionType"}}

  defp published_id(%{"publishedId" => "" <> pid}) when pid != "" do
    if DraftId.draft?(pid) or String.starts_with?(pid, "versions."),
      do: {:error, {:bad_action, nil, "publishedId must be a published id, got #{inspect(pid)}"}},
      else: {:ok, pid}
  end

  defp published_id(_), do: {:error, {:bad_action, nil, "publishedId is required"}}

  # `create` and `replaceDraft` write `drafts.<publishedId>`; an `attributes._id`
  # must name it. Their `_type` types the document for later actions.
  defp draft_target(a, attrs, ts) do
    with {:ok, pid} <- published_id(a),
         did = DraftId.draft_id(pid),
         :ok <- same_id(Map.get(attrs, "_id", did), did, "attributes._id") do
      {:ok, did, if(is_binary(attrs["_type"]), do: Map.put(ts, pid, attrs["_type"]), else: ts)}
    end
  end

  defp same_id(id, id, _field), do: :ok

  defp same_id(got, want, field),
    do: {:error, {:bad_action, nil, "#{field} must be #{inspect(want)}, got #{inspect(got)}"}}

  defp same_id(got, want), do: same_id(got, want, "draftId")

  defp if_exists(v) when v in [nil, "fail"], do: {:ok, "create"}
  defp if_exists("ignore"), do: {:ok, "createIfNotExists"}

  defp if_exists(v),
    do: {:error, {:bad_action, nil, "ifExists must be fail or ignore, got #{inspect(v)}"}}

  defp include_drafts(nil, _pid), do: {:ok, []}

  defp include_drafts(ids, pid) when is_list(ids) do
    if Enum.all?(ids, &(&1 == DraftId.draft_id(pid))),
      do: {:ok, ids},
      else: {:error, {:bad_action, nil, "includeDrafts may name only #{DraftId.draft_id(pid)}"}}
  end

  defp include_drafts(_ids, _pid),
    do: {:error, {:bad_action, nil, "includeDrafts must be a list of draft ids"}}

  defp type_of(pid, dataset, opts, types) do
    case Map.fetch(types, pid) do
      {:ok, type} ->
        {:ok, type}

      :error ->
        case Content.Query.document_type(pid, dataset, opts) do
          {:ok, type} -> {:ok, type}
          :error -> {:error, {:not_found, "document #{pid} not found"}}
        end
    end
  end

  defp row(id, dataset, opts, types) do
    with {:ok, type} <- type_of(DraftId.published_id(id), dataset, opts, types),
         {:ok, %{doc_id: ^id} = doc} <- Content.get_document(id, type, dataset, opts) do
      doc
    else
      _ -> nil
    end
  end

  defp row?(id, dataset, opts, types), do: row(id, dataset, opts, types) != nil

  # A revision fence on one row, read before the batch runs: a stale or
  # missing row answers 412, as a stale `ifRevisionID` does on `data/mutate`.
  defp fence(_id, _type, nil, _dataset, _opts), do: :ok

  defp fence(id, type, expected, dataset, opts) do
    actual =
      case Content.get_document(id, type, dataset, opts) do
        {:ok, %{doc_id: ^id, rev: rev}} -> rev
        _ -> nil
      end

    if actual == expected,
      do: :ok,
      else: {:error, {:rev_mismatch, %{expected: expected, actual: actual, id: id}}}
  end
end
