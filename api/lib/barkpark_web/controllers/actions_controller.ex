defmodule BarkparkWeb.ActionsController do
  @moduledoc """
  Sanity's Actions API: `POST /v<apiVersion>/data/actions/:dataset`, the door
  `@sanity/client`'s `client.action()` and Studio's document actions write
  through (docs/contracts/sanity-mutate.md).

  Each action becomes the mutation the `/v1/data/mutate` door already runs, and
  the request is one `Content.apply_mutations/3` batch: every action commits or
  none does, with the same gates, fences and hooks. The answer is Sanity's
  `{transactionId}`. Version and release actions are not supported (Barkpark
  has no releases yet); they answer 400 as an unknown `actionType`.

  The publish fences (`ifDraftRevisionId`, `ifPublishedRevisionId`) are read
  just before the batch, as the type of each id is.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{DraftId, Errors, Query, ReaderWrites, Warnings}
  alias Barkpark.Tenancy.{Quota, Workspace}
  alias BarkparkWeb.Plugs.{RequireWithinQuota, RequireWritePermission}

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @prefix "sanity.action.document."
  @supported ~w(create delete discard edit publish unpublish)

  def actions(conn, %{"dataset" => dataset, "actions" => [_ | _] = actions}) do
    scope = scope_opts(conn)
    Warnings.reset()

    with {:ok, dry_run} <- dry_run_flag(conn.params["dryRun"]),
         :ok <- within_quota(conn, actions),
         {:ok, mutations} <- to_mutations(actions, dataset, scope),
         :ok <- reader_check(conn, mutations, dataset, scope) do
      opts =
        [source: :api, dry_run: dry_run] ++
          scope ++ [in_transaction: &Barkpark.Idempotency.mark_committed/0]

      case Content.apply_mutations(mutations, dataset, opts) do
        {:ok, {tx_id, _results}} ->
          case Warnings.drain() do
            [] -> json(conn, %{transactionId: tx_id})
            warnings -> json(conn, %{transactionId: tx_id, warnings: warnings})
          end

        {:error, reason} ->
          error(conn, reason)
      end
    else
      {:error, reason} -> error(conn, reason)
    end
  end

  def actions(conn, _params),
    do: error(conn, {:malformed, "the body needs a non-empty `actions` list"})

  # RequireWithinQuota sizes a `mutations` body and sees one write here, so its
  # batch caps and room check run on the actions, before any is read.
  @room_consuming ~w(create publish unpublish)

  defp within_quota(conn, actions) do
    max = RequireWithinQuota.max_mutations()
    max_deletes = RequireWithinQuota.max_delete_mutations()
    deletes = Enum.count(actions, &(verb(&1) == "delete"))
    needed = Enum.count(actions, &(verb(&1) in @room_consuming))

    cond do
      length(actions) > max -> {:error, {:batch_too_large, length(actions), max}}
      deletes > max_deletes -> {:error, {:delete_batch_too_large, deletes, max_deletes}}
      true -> room(conn.assigns[:current_workspace], needed)
    end
  end

  defp room(%Workspace{} = ws, needed) do
    case Quota.check(ws, needed) do
      :ok ->
        :ok

      {:error, :suspended} ->
        {:error, {:workspace_suspended, ws.suspended_reason}}

      {:error, :quota_exceeded} ->
        Quota.emit_quota_exceeded(ws)
        {:error, {:quota_exceeded, ws.quota}}
    end
  end

  defp room(_ws, _needed), do: :ok

  defp verb(%{"actionType" => @prefix <> verb}), do: verb
  defp verb(_action), do: nil

  # Actions in order; a `create` earlier in the request names the type of the
  # id later actions in the same request act on.
  defp to_mutations(actions, dataset, scope) do
    actions
    |> Enum.with_index()
    |> Enum.reduce_while({[], %{}}, fn {action, i}, {acc, types} ->
      case to_mutation(action, types, dataset, scope) do
        {:ok, m, nil} -> {:cont, {[m | acc], types}}
        {:ok, m, {id, type}} -> {:cont, {[m | acc], Map.put(types, id, type)}}
        {:error, {:malformed, msg}} -> {:halt, {:error, {:malformed, "actions[#{i}]: " <> msg}}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:error, _} = error -> error
      {acc, _types} -> {:ok, Enum.reverse(acc)}
    end
  end

  defp to_mutation(%{"actionType" => @prefix <> "create"} = a, _types, _dataset, _scope) do
    with %{"publishedId" => id, "attributes" => %{"_type" => type} = attrs} when is_binary(type) <-
           a,
         :ok <- bare(id),
         {:ok, verb} <- create_verb(a["ifExists"]) do
      {:ok, %{verb => Map.put(attrs, "_id", id)}, {id, type}}
    else
      {:error, _} = error -> error
      _ -> missing("create", "publishedId and attributes._type")
    end
  end

  defp to_mutation(%{"actionType" => @prefix <> verb} = a, types, dataset, scope)
       when verb in ["publish", "unpublish"] do
    with id when is_binary(id) <- a["publishedId"],
         :ok <- draft_of(a["draftId"], id),
         {:ok, type} <- type_of(id, types, dataset, scope),
         :ok <- fence(DraftId.draft_id(id), a["ifDraftRevisionId"], type, dataset, scope),
         :ok <- fence(id, a["ifPublishedRevisionId"], type, dataset, scope) do
      {:ok, %{verb => %{"id" => id, "type" => type}}, nil}
    else
      {:error, _} = error -> error
      _ -> missing(verb, "publishedId")
    end
  end

  defp to_mutation(%{"actionType" => @prefix <> "discard"} = a, types, dataset, scope) do
    with "drafts." <> id <- a["draftId"],
         :ok <- bare(id),
         {:ok, type} <- type_of(id, types, dataset, scope) do
      {:ok, %{"discardDraft" => %{"id" => id, "type" => type}}, nil}
    else
      {:error, _} = error -> error
      _ -> missing("discard", "a drafts. draftId")
    end
  end

  # Sanity's delete takes the published document and the drafts it lists. A
  # stored draft the request did not list is refused, so no delete removes a
  # draft its client did not name.
  defp to_mutation(%{"actionType" => @prefix <> "delete"} = a, types, dataset, scope) do
    drafts = a["includeDrafts"] || []

    with id when is_binary(id) <- a["publishedId"],
         :ok <- bare(id),
         true <- is_list(drafts),
         :ok <- Enum.reduce_while(drafts, :ok, &listed_draft(&1, &2, id)),
         {:ok, type} <- type_of(id, types, dataset, scope),
         :ok <- draft_listed(id, drafts, type, dataset, scope) do
      {:ok, %{"delete" => %{"id" => id, "type" => type}}, nil}
    else
      {:error, _} = error -> error
      _ -> missing("delete", "publishedId and an includeDrafts list")
    end
  end

  # The patch lands on the draft, which starts from the published document
  # when there is none: the draft-first patch `/v1/data/mutate` runs.
  defp to_mutation(%{"actionType" => @prefix <> "edit"} = a, types, dataset, scope) do
    with %{"publishedId" => id, "patch" => %{} = patch} when is_binary(id) <- a,
         :ok <- draft_of(a["draftId"], id),
         {:ok, type} <- type_of(id, types, dataset, scope) do
      {:ok, %{"patch" => Map.merge(patch, %{"id" => id, "type" => type})}, nil}
    else
      {:error, _} = error -> error
      _ -> missing("edit", "publishedId and a patch object")
    end
  end

  defp to_mutation(%{"actionType" => type}, _types, _dataset, _scope) do
    {:error,
     {:malformed,
      "unknown actionType #{inspect(type)}; supported: " <>
        Enum.map_join(@supported, ", ", &(@prefix <> &1))}}
  end

  defp to_mutation(_action, _types, _dataset, _scope),
    do: {:error, {:malformed, "an action is an object with an actionType"}}

  defp missing(verb, what), do: {:error, {:malformed, "#{@prefix}#{verb} needs #{what}"}}

  defp create_verb(flag) when flag in [nil, "fail"], do: {:ok, "create"}
  defp create_verb("ignore"), do: {:ok, "createIfNotExists"}

  defp create_verb(other),
    do: {:error, {:malformed, "ifExists is fail or ignore, not #{inspect(other)}"}}

  defp bare(id) when is_binary(id) and id != "" do
    if DraftId.draft?(id) or String.starts_with?(id, "versions."),
      do: {:error, {:malformed, "publishedId #{inspect(id)} is not a published id"}},
      else: :ok
  end

  defp bare(_id), do: :malformed

  # The draft an action names is the published id's own draft; a version id
  # (a release) is not supported yet.
  defp draft_of(nil, id), do: bare(id)

  defp draft_of(draft_id, id) do
    with :ok <- bare(id) do
      if draft_id == DraftId.draft_id(id),
        do: :ok,
        else: {:error, {:malformed, "draftId #{inspect(draft_id)} is not drafts.#{id}"}}
    end
  end

  defp listed_draft(draft_id, :ok, id) do
    if draft_id == DraftId.draft_id(id),
      do: {:cont, :ok},
      else:
        {:halt,
         {:error, {:malformed, "includeDrafts names #{inspect(draft_id)}, not drafts.#{id}"}}}
  end

  defp draft_listed(id, drafts, type, dataset, scope) do
    draft_id = DraftId.draft_id(id)

    if draft_id not in drafts and
         match?({:ok, _}, Content.get_document(draft_id, type, dataset, scope)),
       do: {:error, {:conflict, "#{draft_id} exists; list it in includeDrafts to delete it"}},
       else: :ok
  end

  defp type_of(id, types, dataset, scope) do
    case Map.fetch(types, id) do
      {:ok, type} ->
        {:ok, type}

      :error ->
        case Query.document_type(id, dataset, scope) do
          {:ok, type} -> {:ok, type}
          :error -> {:error, {:not_found, "no document #{id} in #{dataset}"}}
        end
    end
  end

  defp fence(_id, nil, _type, _dataset, _scope), do: :ok

  defp fence(id, expected, type, dataset, scope) do
    actual =
      case Content.get_document(id, type, dataset, scope) do
        {:ok, doc} -> doc.rev
        _ -> nil
      end

    if actual == expected,
      do: :ok,
      else: {:error, {:rev_mismatch, %{expected: expected, actual: actual, id: id}}}
  end

  # A READ seat reached here through RequireWritePermission's reader arm: the
  # same whole-batch check the mutate door runs.
  defp reader_check(conn, mutations, dataset, scope) do
    if conn.assigns[RequireWritePermission.reader_assign()] == true,
      do: ReaderWrites.check_batch(mutations, dataset, scope),
      else: :ok
  end

  # As on the mutate door: anything but a boolean is refused, so a mistyped
  # flag never falls through to a real write.
  defp dry_run_flag(nil), do: {:ok, false}
  defp dry_run_flag(flag) when flag in [true, "true"], do: {:ok, true}
  defp dry_run_flag(flag) when flag in [false, "false"], do: {:ok, false}
  defp dry_run_flag(other), do: {:error, {:invalid_dry_run, other}}

  defp error(conn, {:malformed, message}),
    do: send_error(conn, Errors.stamp(%{code: "malformed", message: message, status: 400}, conn))

  defp error(conn, {:conflict, message}),
    do: send_error(conn, Errors.stamp(%{code: "conflict", message: message, status: 409}, conn))

  defp error(conn, reason), do: send_error(conn, Errors.to_envelope({:error, reason}, conn))

  defp send_error(conn, env) do
    conn
    |> put_status(env.status)
    |> json(%{error: Map.delete(env, :status)})
  end
end
