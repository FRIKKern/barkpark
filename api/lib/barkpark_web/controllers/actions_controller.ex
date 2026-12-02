defmodule BarkparkWeb.ActionsController do
  @moduledoc """
  Sanity's Actions API: `POST /v<apiVersion>/data/actions/<dataset>`, which
  `@sanity/client`'s `client.action()` and Studio's document actions call.

  Each action maps onto the mutations `/v<apiVersion>/data/mutate` runs (the
  list: `docs/contracts/sanity-mutate.md`), and the whole list goes through
  `MutateController.apply_batch/4`: the same pipeline, scope, reader check and
  ONE transaction, so the actions commit together or not at all and `dryRun`
  writes nothing. The answer is Sanity's `{transactionId}`. Version and
  release actions, and any other type, answer 400.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Content
  alias Barkpark.Content.{DraftId, Query}
  alias BarkparkWeb.{ErrorResponse, MutateController}

  import BarkparkWeb.ScopeHelpers, only: [scope_opts: 1]

  @prefix "sanity.action.document."
  @supported ~w(create delete discard edit publish unpublish)

  def actions(conn, %{"dataset" => dataset, "actions" => [_ | _] = actions}) do
    with {:ok, mutations} <- to_mutations(actions, %{dataset: dataset, opts: scope_opts(conn)}),
         {:ok, body} <- MutateController.apply_batch(conn, dataset, mutations) do
      json(conn, Map.take(body, [:transactionId, :dryRun]))
    else
      {:error, {:unknown_action_type, index, type}} -> unknown_type(conn, index, type)
      {:error, reason} -> MutateController.respond_with_error(conn, reason)
    end
  end

  def actions(conn, _params), do: MutateController.respond_with_error(conn, :malformed)

  # `ctx.created` holds the type of each document an earlier `create` in this
  # request names, so a later action on it (create, then publish) needs no row.
  defp to_mutations(actions, ctx) do
    start = {:ok, [], Map.put(ctx, :created, %{})}

    case actions |> Enum.with_index() |> Enum.reduce_while(start, &step/2) do
      {:ok, mutations, _ctx} -> {:ok, mutations}
      error -> error
    end
  end

  defp step({action, index}, {:ok, acc, ctx}) do
    case to_mutation(action, ctx) do
      {:ok, mutations} -> {:cont, {:ok, acc ++ mutations, note_created(ctx, action)}}
      {:error, :unknown_action_type} -> {:halt, unknown(index, action)}
      {:error, _} = error -> {:halt, error}
    end
  end

  defp note_created(ctx, %{"actionType" => @prefix <> "create", "publishedId" => pid} = a),
    do: put_in(ctx, [:created, pid], a["attributes"]["_type"])

  defp note_created(ctx, _action), do: ctx

  defp unknown(index, %{"actionType" => type}), do: {:error, {:unknown_action_type, index, type}}
  defp unknown(index, _action), do: {:error, {:unknown_action_type, index, nil}}

  defp to_mutation(%{"actionType" => @prefix <> kind} = action, ctx) when kind in @supported,
    do: map(kind, action, ctx)

  defp to_mutation(_action, _ctx), do: {:error, :unknown_action_type}

  defp map("create", %{"publishedId" => pid, "attributes" => %{"_type" => t} = attrs} = a, _ctx)
       when is_binary(pid) and is_binary(t) do
    attrs = Map.put_new(attrs, "_id", DraftId.draft_id(pid))
    verb = if a["ifExists"] == "ignore", do: "createIfNotExists", else: "create"
    {:ok, [%{verb => attrs}]}
  end

  defp map("publish", %{"publishedId" => pid} = a, ctx) when is_binary(pid) do
    draft_id = a["draftId"] || DraftId.draft_id(pid)

    with {:ok, type} <- type_of(pid, ctx),
         :ok <- fence(draft_id, type, a["ifDraftRevisionId"], ctx),
         :ok <- fence(pid, type, a["ifPublishedRevisionId"], ctx),
         do: {:ok, [%{"publish" => %{"id" => pid, "type" => type}}]}
  end

  defp map("unpublish", %{"publishedId" => pid}, ctx) when is_binary(pid) do
    with {:ok, type} <- type_of(pid, ctx),
         do: {:ok, [%{"unpublish" => %{"id" => pid, "type" => type}}]}
  end

  defp map("discard", %{"draftId" => did}, ctx) when is_binary(did) do
    with {:ok, type} <- type_of(did, ctx),
         do: {:ok, [%{"discardDraft" => %{"id" => DraftId.published_id(did), "type" => type}}]}
  end

  defp map("delete", %{"publishedId" => pid} = a, ctx) when is_binary(pid) do
    drafts = Enum.filter(List.wrap(a["includeDrafts"]), &is_binary/1)

    with {:ok, type} <- type_of(pid, ctx),
         do: {:ok, Enum.map(drafts ++ [pid], &%{"delete" => %{"id" => &1, "type" => type}})}
  end

  defp map("edit", %{"draftId" => did, "patch" => %{} = patch}, ctx) when is_binary(did) do
    with {:ok, type} <- type_of(did, ctx),
         do: {:ok, [%{"patch" => Map.merge(patch, %{"id" => did, "type" => type})}]}
  end

  defp map(_kind, _action, _ctx), do: {:error, :malformed}

  defp type_of(id, ctx) do
    case Map.fetch(ctx.created, DraftId.published_id(id)) do
      {:ok, type} ->
        {:ok, type}

      :error ->
        case Query.document_type(id, ctx.dataset, ctx.opts) do
          {:ok, type} -> {:ok, type}
          :error -> {:error, :not_found}
        end
    end
  end

  # A revision fence named by the action: the row must exist at exactly that
  # revision. Read before the batch, not inside its transaction.
  defp fence(_id, _type, nil, _ctx), do: :ok

  defp fence(id, type, expected, ctx) do
    actual =
      case Content.get_document(id, type, ctx.dataset, ctx.opts) do
        {:ok, %{doc_id: ^id, rev: rev}} -> rev
        _ -> nil
      end

    if actual == expected,
      do: :ok,
      else: {:error, {:rev_mismatch, %{expected: expected, actual: actual, id: id}}}
  end

  # The GROQ API's Sanity-shaped 400 (`description` and `type` beside the
  # code); `Plugs.SanityErrorBody` adds the top-level `statusCode` and
  # `message` @sanity/client reads.
  defp unknown_type(conn, index, type) do
    message =
      "actions[#{index}]: unsupported actionType #{inspect(type)}; supported: " <>
        Enum.map_join(@supported, ", ", &(@prefix <> &1))

    ErrorResponse.emit_fields(conn, 400, %{
      code: "malformed",
      message: message,
      description: message,
      type: "validationError",
      index: index
    })
  end
end
