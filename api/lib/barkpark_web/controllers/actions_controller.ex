defmodule BarkparkWeb.ActionsController do
  @moduledoc """
  Sanity's Actions API: `POST /v<apiVersion>/data/actions/:dataset` with
  `{actions: [...], dryRun?, transactionId?}`, what `client.action()` and
  Sanity Studio's document actions send.

  Each action becomes the mutations the `/v1/data/mutate` door already applies,
  and the whole request is ONE `Content.apply_mutations/3` batch: the actions
  commit together or not at all, and every gate of that door runs. The answer
  is Sanity's `{transactionId}`; the client's own `transactionId` is ignored,
  as on the mutate door. Version and release actions are not supported
  (releases are not yet): 400, as for any unknown `actionType`.

  `ifDraftRevisionId` / `ifPublishedRevisionId` on a publish are checked
  against the stored rows as the request is read, before the batch runs.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{DraftId, Errors, Query, ReaderWrites}
  alias BarkparkWeb.Plugs.RequireWritePermission

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @prefix "sanity.action.document."
  @supported Enum.map(~w(create delete discard edit publish unpublish), &(@prefix <> &1))

  def actions(conn, %{"dataset" => dataset, "actions" => [_ | _] = actions}) do
    scope = scope_opts(conn)

    opts =
      [source: :api] ++ scope ++ [in_transaction: &Barkpark.Idempotency.mark_committed/0]

    with {:ok, dry_run} <- dry_run_flag(conn.params["dryRun"]),
         {:ok, mutations} <- translate_all(actions, dataset, scope),
         :ok <- reader_check(conn, mutations, dataset, opts),
         {:ok, {tx_id, _results}} <-
           Content.apply_mutations(mutations, dataset, [dry_run: dry_run] ++ opts) do
      json(conn, %{transactionId: tx_id})
    else
      {:error, reason} -> respond_error(conn, reason)
    end
  end

  def actions(conn, _params), do: respond_error(conn, :malformed)

  # Earlier actions of the request may create the document a later one names,
  # so the types a `create` declares are carried forward.
  defp translate_all(actions, dataset, scope) do
    actions
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], %{}}, fn {action, i}, {:ok, acc, known} ->
      case translate(action, dataset, scope, known) do
        {:ok, mutation, known} -> {:cont, {:ok, [mutation | acc], known}}
        {:error, {:bad_action, why}} -> {:halt, {:error, bad_request("actions[#{i}]: " <> why)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, mutations, _known} -> {:ok, Enum.reverse(mutations)}
      error -> error
    end
  end

  defp translate(%{"actionType" => @prefix <> "publish"} = a, dataset, scope, known) do
    with {:ok, pub, draft} <- ids(a),
         {:ok, type} <- type_of(pub, dataset, scope, known),
         :ok <- fence(draft, a["ifDraftRevisionId"], type, dataset, scope),
         :ok <- fence(pub, a["ifPublishedRevisionId"], type, dataset, scope),
         do: {:ok, %{"publish" => %{"id" => pub, "type" => type}}, known}
  end

  defp translate(%{"actionType" => @prefix <> "unpublish"} = a, dataset, scope, known) do
    with {:ok, pub, _draft} <- ids(a),
         {:ok, type} <- type_of(pub, dataset, scope, known),
         do: {:ok, %{"unpublish" => %{"id" => pub, "type" => type}}, known}
  end

  defp translate(%{"actionType" => @prefix <> "discard"} = a, dataset, scope, known) do
    with {:ok, pub, _draft} <- ids(a),
         {:ok, type} <- type_of(pub, dataset, scope, known),
         do: {:ok, %{"discardDraft" => %{"id" => pub, "type" => type}}, known}
  end

  # A bare delete takes the published row and its draft, so a draft the
  # caller did not name in `includeDrafts` is refused rather than lost.
  defp translate(%{"actionType" => @prefix <> "delete"} = a, dataset, scope, known) do
    named = List.wrap(a["includeDrafts"])

    with {:ok, pub, draft} <- ids(a),
         {:ok, type} <- type_of(pub, dataset, scope, known) do
      cond do
        row?(draft, type, dataset, scope) and draft not in named ->
          {:error, {:draft_not_named, draft}}

        row?(pub, type, dataset, scope) ->
          {:ok, %{"delete" => %{"id" => pub, "type" => type}}, known}

        true ->
          {:ok, %{"delete" => %{"id" => draft, "type" => type}}, known}
      end
    end
  end

  defp translate(%{"actionType" => @prefix <> "create"} = a, _dataset, _scope, known) do
    attrs = a["attributes"]
    pub = a["publishedId"]

    cond do
      not (is_map(attrs) and is_binary(pub) and is_binary(attrs["_type"])) or
          DraftId.draft?(pub) ->
        {:error, {:bad_action, "create needs a published publishedId and attributes with _type"}}

      Map.get(attrs, "_id", DraftId.draft_id(pub)) != DraftId.draft_id(pub) ->
        {:error, {:bad_action, "attributes._id must be drafts.<publishedId>"}}

      a["ifExists"] not in [nil, "fail", "ignore"] ->
        {:error, {:bad_action, "ifExists must be fail or ignore"}}

      true ->
        verb = if a["ifExists"] == "ignore", do: "createIfNotExists", else: "create"
        attrs = Map.put(attrs, "_id", DraftId.draft_id(pub))
        {:ok, %{verb => attrs}, Map.put(known, pub, attrs["_type"])}
    end
  end

  # The bare id patches draft-first: the draft when there is one, else a new
  # draft forked from the published document, as Sanity's edit does.
  defp translate(%{"actionType" => @prefix <> "edit"} = a, dataset, scope, known) do
    with {:ok, pub, _draft} <- ids(a),
         {:ok, patch} <- patch_of(a["patch"]),
         {:ok, type} <- type_of(pub, dataset, scope, known),
         do: {:ok, %{"patch" => Map.merge(patch, %{"id" => pub, "type" => type})}, known}
  end

  defp translate(action, _dataset, _scope, _known) do
    shown = if is_map(action), do: inspect(action["actionType"]), else: "a non-object action"
    supported = Enum.join(@supported, ", ")
    {:error, {:bad_action, "unsupported actionType #{shown}; supported: #{supported}"}}
  end

  defp patch_of(%{} = patch), do: {:ok, patch}
  defp patch_of(_), do: {:error, {:bad_action, "edit needs a patch object"}}

  # `publishedId` and `draftId` (either may stand for the other); the draft
  # must be `drafts.<publishedId>`, so a version id is refused.
  defp ids(a) do
    pub = a["publishedId"] || (is_binary(a["draftId"]) && DraftId.published_id(a["draftId"]))
    draft = a["draftId"] || (is_binary(pub) && DraftId.draft_id(pub))

    cond do
      not (is_binary(pub) and is_binary(draft)) ->
        {:error, {:bad_action, "publishedId or draftId is required"}}

      DraftId.draft?(pub) or draft != DraftId.draft_id(pub) ->
        {:error, {:bad_action, "draftId must be drafts.<publishedId>"}}

      true ->
        {:ok, pub, draft}
    end
  end

  defp type_of(pub, dataset, scope, known) do
    case Map.fetch(known, pub) do
      {:ok, type} ->
        {:ok, type}

      :error ->
        case Query.document_type(pub, dataset, scope) do
          {:ok, type} -> {:ok, type}
          :error -> {:error, :not_found}
        end
    end
  end

  defp row?(id, type, dataset, scope),
    do: match?({:ok, %{doc_id: ^id}}, Content.get_document(id, type, dataset, scope))

  defp fence(_id, nil, _type, _dataset, _scope), do: :ok

  defp fence(id, expected, type, dataset, scope) do
    case Content.get_document(id, type, dataset, scope) do
      {:ok, %{doc_id: ^id, rev: ^expected}} -> :ok
      {:ok, %{doc_id: ^id, rev: actual}} -> rev_mismatch(expected, actual, id)
      _ -> rev_mismatch(expected, nil, id)
    end
  end

  defp rev_mismatch(expected, actual, id),
    do: {:error, {:rev_mismatch, %{expected: expected, actual: actual, id: id}}}

  # A READ seat reached here through RequireWritePermission's reader arm:
  # the batch must be writes its schemas open to readers, as on the mutate door.
  defp reader_check(conn, mutations, dataset, opts) do
    if conn.assigns[RequireWritePermission.reader_assign()] == true,
      do: ReaderWrites.check_batch(mutations, dataset, opts),
      else: :ok
  end

  defp dry_run_flag(nil), do: {:ok, false}
  defp dry_run_flag(flag) when flag in [true, "true"], do: {:ok, true}
  defp dry_run_flag(flag) when flag in [false, "false"], do: {:ok, false}
  defp dry_run_flag(other), do: {:error, {:invalid_dry_run, other}}

  defp bad_request(message),
    do: {:envelope, %{code: "malformed", message: message, status: 400}}

  defp respond_error(conn, {:envelope, env}), do: send_envelope(conn, Errors.stamp(env, conn))

  defp respond_error(conn, {:draft_not_named, draft}) do
    message = "#{draft} exists; name it in includeDrafts to delete it"
    respond_error(conn, {:envelope, %{code: "conflict", message: message, status: 409}})
  end

  defp respond_error(conn, reason),
    do: send_envelope(conn, Errors.to_envelope({:error, reason}, conn))

  defp send_envelope(conn, env) do
    conn
    |> put_status(env.status)
    |> json(%{error: Map.delete(env, :status)})
  end
end
