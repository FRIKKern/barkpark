defmodule Barkpark.Content.ReaderWrites do
  @moduledoc """
  What a READ seat may write (task-97702b326b8bfd6d, owner decision
  2026-10-10, lead ruling "comments = A, narrowed").

  A read seat writes nothing, except on a type whose schema declares
  `reader_writes` (spelled `readerWrites` on the wire), e.g. a Studio comment
  type:

      "readerWrites": {"create": true, "patchFields": ["state", "resolvedAt", "resolvedBy"]}

  On such a type, and only there, a read seat may:

    * `create` (or `createIfNotExists`) a document, when `create` is true;
    * `patch` the listed `patchFields` on anyone's document (resolve a thread);
    * `patch` ANY field of a document it created itself. "Created" is the
      server's record, the actor on the document's first revision, never a
      field in the content such as `authorEmail`;
    * `publish` a document an allowed create or patch touched EARLIER IN THE
      SAME BATCH (create+publish, the atomic first version);
    * `publish` with a signed `publishApproval` a stored draft it may publish
      (`studio_publish_allowed?/5`), and ask the publish-review door to sign
      that draft (`check_review/5`). Under Option B a patch + publish needs
      this review (task-1226ac306d786211).

  Everything else is refused before any write: any op on an unflagged type,
  `delete`, `unpublish`, `discardDraft`, `createOrReplace`, `replace`, an
  unreviewed publish on its own, a reviewed publish of a draft that changes a
  field outside `patchFields` on someone else's document, and a patch on
  someone else's document that touches such a field.

  The mutate door reaches this only through `RequireWritePermission`'s
  reader arm, which admits a caller that can read the workspace but not
  write it. A caller with write access never comes here.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Repo
  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, DraftId, Revision}

  @create_kinds ~w(create createIfNotExists)
  @patch_value_keys ~w(set setIfMissing append prepend inc dec)
  @patch_meta_keys ~w(id type ifRevisionID)

  @doc """
  `:ok` when every mutation in the batch is a write this read seat may make,
  else `{:error, {:reader_write_refused, message}}` naming the first refusal.
  """
  @spec check_batch([map()], String.t(), keyword()) :: :ok | {:error, term()}
  def check_batch([], _dataset, _opts),
    do: {:error, {:reader_write_refused, "a read seat sends at least one mutation"}}

  def check_batch(mutations, dataset, opts) when is_list(mutations) do
    ctx = Keyword.get(opts, :caller_context)

    mutations
    |> Enum.with_index()
    |> Enum.reduce_while(MapSet.new(), fn {mutation, i}, touched ->
      case check_one(mutation, dataset, opts, ctx, touched) do
        {:ok, touched} ->
          {:cont, touched}

        {:error, message} ->
          {:halt, {:error, {:reader_write_refused, "mutation #{i}: " <> message}}}
      end
    end)
    |> case do
      {:error, _} = error -> error
      _touched -> :ok
    end
  end

  defp check_one(%{} = mutation, dataset, opts, ctx, touched) when map_size(mutation) == 1 do
    [{kind, body}] = Map.to_list(mutation)
    check_kind(kind, body, dataset, opts, ctx, touched)
  end

  defp check_one(_mutation, _dataset, _opts, _ctx, _touched),
    do: {:error, "a read seat sends one mutation per object"}

  defp check_kind(kind, %{} = body, dataset, opts, _ctx, touched) when kind in @create_kinds do
    type = body["_type"] || body["type"]
    id = body["_id"] || body["id"]

    with {:ok, rw} <- reader_writes(type, dataset, opts),
         true <-
           rw["create"] == true || {:error, "readerWrites on #{type} does not allow create"},
         true <- is_binary(id) || {:error, "a read seat must name the _id it creates"},
         :ok <- id_free(id, dataset, opts) do
      {:ok, MapSet.put(touched, {type, DraftId.published_id(id)})}
    end
  end

  defp check_kind("patch", %{"id" => id, "type" => type} = body, dataset, opts, ctx, touched)
       when is_binary(id) do
    with {:ok, rw} <- reader_writes(type, dataset, opts),
         :ok <- patch_allowed(body, rw, id, type, dataset, opts, ctx) do
      {:ok, MapSet.put(touched, {type, DraftId.published_id(id)})}
    end
  end

  defp check_kind("publish", %{"id" => id, "type" => type} = body, dataset, opts, ctx, touched)
       when is_binary(id) do
    cond do
      MapSet.member?(touched, {type, DraftId.published_id(id)}) ->
        {:ok, touched}

      is_map(body["publishApproval"]) ->
        with :ok <- reviewable(ctx, type, id, dataset, opts), do: {:ok, touched}

      true ->
        {:error,
         "a read seat may publish only a document it created in the same batch, " <>
           "or a reviewed draft it may publish"}
    end
  end

  defp check_kind(kind, _body, _dataset, _opts, _ctx, _touched),
    do: {:error, "a read seat may not #{kind}"}

  # A read seat creates NEW documents only. Over an existing id the create
  # mints a draft of someone else's document, and a publish in the same batch
  # then replaces it (task-6e14a9d3a1a815ab): the id must be free, published
  # and draft alike.
  defp id_free(id, dataset, opts) do
    case Barkpark.Content.Query.document_type(id, dataset, opts) do
      {:ok, _type} -> {:error, "a read seat may create only a new document; #{id} exists"}
      :error -> :ok
    end
  end

  @doc """
  May this read seat ask the publish-review door to sign `draft` over
  `published` (`nil` when never published)? Judged on the EXACT rows the
  review loaded and will sign, never on a second read, so a concurrent edit
  cannot slip between the judgment and the signature. Only a draft it may
  publish (`studio_publish_allowed?/5`); a missing or unsaved draft is
  refused. `:ok`, else `{:error, {:reader_write_refused, message}}`.
  """
  @spec check_review(term(), struct() | nil, struct() | nil, String.t(), keyword()) ::
          :ok | {:error, term()}
  def check_review(type, draft, published, dataset, opts) do
    ctx = Keyword.get(opts, :caller_context)

    with {:ok, rw} <- reader_writes(type, dataset, opts),
         true <-
           (match?(%{id: id, doc_id: _} when is_binary(id), draft) and
              publish_allowed?(ctx, rw, type, draft, published, dataset, opts)) ||
             {:error, refused_publish(type)} do
      :ok
    else
      {:error, message} -> {:error, {:reader_write_refused, message}}
    end
  end

  defp reviewable(ctx, type, id, dataset, opts) do
    with {:ok, _rw} <- reader_writes(type, dataset, opts) do
      if studio_publish_allowed?(ctx, type, id, dataset, opts),
        do: :ok,
        else: {:error, refused_publish(type)}
    end
  end

  defp refused_publish(type),
    do:
      "a read seat may publish only its own #{type}, or a draft of someone else's " <>
        "that changes the fields readers may change"

  # ── The LiveView twin ──────────────────────────────────────────────────────
  #
  # The Studio writes through events, not mutation batches, so it asks the
  # SAME rules in event shape. `BarkparkWeb.Studio.Caps` consults these for a
  # read seat only (a write seat never gets here), so LiveView and the API
  # agree on what a reader may write.

  @doc """
  May this read seat EDIT `doc_id` of `type` by changing `changed` (top-level
  field names)? True when the type declares `readerWrites` and either every
  changed field is in `patchFields`, or the server recorded this caller as the
  document's creator.
  """
  @spec studio_patch_allowed?(
          CallerContext.t() | nil,
          term(),
          term(),
          [String.t()],
          String.t(),
          keyword()
        ) ::
          boolean()
  def studio_patch_allowed?(ctx, type, doc_id, changed, dataset, opts)
      when is_binary(type) and is_binary(doc_id) and is_list(changed) do
    case reader_writes(type, dataset, opts) do
      {:ok, rw} ->
        changed -- (rw["patchFields"] || []) == [] or creator?(ctx, doc_id, type, dataset, opts)

      _ ->
        false
    end
  end

  def studio_patch_allowed?(_ctx, _type, _doc_id, _changed, _dataset, _opts), do: false

  @doc """
  May this read seat PUBLISH the draft of `doc_id`? Only what it may write:
  the draft differs from the published row in `patchFields` alone, or it is
  the creator (for a never-published document, `create` must be allowed too).
  """
  @spec studio_publish_allowed?(CallerContext.t() | nil, term(), term(), String.t(), keyword()) ::
          boolean()
  def studio_publish_allowed?(ctx, type, doc_id, dataset, opts)
      when is_binary(type) and is_binary(doc_id) do
    pid = DraftId.published_id(doc_id)
    scope = Keyword.take(opts, [:workspace_id, :project_id])

    with {:ok, rw} <- reader_writes(type, dataset, opts),
         {:ok, draft} <- Content.get_document(DraftId.draft_id(pid), type, dataset, scope) do
      published =
        case Content.get_document(pid, type, dataset, scope) do
          {:ok, published} -> published
          _ -> nil
        end

      publish_allowed?(ctx, rw, type, draft, published, dataset, opts)
    else
      _ -> false
    end
  end

  def studio_publish_allowed?(_ctx, _type, _doc_id, _dataset, _opts), do: false

  # The one publish judgment, on rows already in hand.
  defp publish_allowed?(ctx, rw, type, draft, nil, dataset, opts),
    do: rw["create"] == true and creator?(ctx, draft.doc_id, type, dataset, opts)

  defp publish_allowed?(ctx, rw, type, draft, published, dataset, opts) do
    changed_fields(published, draft) -- (rw["patchFields"] || []) == [] or
      creator?(ctx, published.doc_id, type, dataset, opts)
  end

  # Top-level fields whose presence or value differs between two rows (the title
  # column counts as the field "title").
  defp changed_fields(a, b) do
    ca = Map.put(a.content || %{}, "title", a.title)
    cb = Map.put(b.content || %{}, "title", b.title)

    (Map.keys(ca) ++ Map.keys(cb))
    |> Enum.uniq()
    |> Enum.reject(&(Map.fetch(ca, &1) == Map.fetch(cb, &1)))
  end

  @doc "The type's scoped readerWrites policy, or a refusal for an unflagged type."
  def reader_writes(type, dataset, opts) when is_binary(type) do
    case Content.resolve_schema(type, dataset, Keyword.take(opts, [:workspace_id, :project_id])) do
      {:ok, %{reader_writes: %{} = rw}} -> {:ok, rw}
      _ -> {:error, "type #{type} does not allow writes from a read seat"}
    end
  end

  def reader_writes(_type, _dataset, _opts), do: {:error, "the mutation names no type"}

  defp patch_allowed(body, rw, id, type, dataset, opts, ctx) do
    touched = patched_fields(body)
    allowed = rw["patchFields"] || []

    cond do
      touched == :unknown ->
        if creator?(ctx, id, type, dataset, opts),
          do: :ok,
          else:
            {:error, "a read seat may only set, unset or add to fields of someone else's #{type}"}

      touched -- allowed == [] ->
        :ok

      creator?(ctx, id, type, dataset, opts) ->
        :ok

      true ->
        {:error,
         "a read seat may change only #{Enum.join(allowed, ", ")} on someone else's #{type} " <>
           "(this patch touches #{Enum.join(touched -- allowed, ", ")})"}
    end
  end

  # The TOP-LEVEL field names a patch writes, or `:unknown` for an op whose
  # targets this reader cannot name (then only the creator may send it).
  defp patched_fields(body) do
    extra = Map.keys(body) -- (@patch_value_keys ++ @patch_meta_keys ++ ["unset"])

    if extra != [] do
      :unknown
    else
      from_maps =
        @patch_value_keys
        |> Enum.flat_map(fn key ->
          case Map.get(body, key) do
            %{} = m -> Map.keys(m)
            nil -> []
            _ -> [:bad]
          end
        end)

      from_unset =
        case Map.get(body, "unset") do
          nil -> []
          list when is_list(list) -> list
          _ -> [:bad]
        end

      paths = from_maps ++ from_unset

      if Enum.all?(paths, &is_binary/1),
        do: paths |> Enum.map(&top_segment/1) |> Enum.uniq(),
        else: :unknown
    end
  end

  defp top_segment(path), do: path |> String.split([".", "["], parts: 2) |> hd()

  # THE SERVER'S RECORD of who created the document: the actor on its earliest
  # revision, across both the draft and the published id.
  defp creator?(%CallerContext{} = ctx, id, type, dataset, opts) do
    ids = [DraftId.published_id(id), DraftId.draft_id(id)]

    first =
      from(r in Revision,
        where: r.doc_id in ^ids and r.type == ^type and r.dataset == ^dataset,
        order_by: [asc: r.inserted_at, asc: r.id],
        limit: 1,
        select: %{kind: r.actor_kind, id: r.actor_id, user_id: r.actor_user_id}
      )
      |> in_workspace(Keyword.get(opts, :workspace_id))
      |> in_project(Keyword.get(opts, :project_id))
      |> Repo.one()

    stamp = CallerContext.actor_stamp(ctx)

    case first do
      %{kind: kind, id: actor_id} when is_binary(actor_id) and kind != "anonymous" ->
        (kind == stamp.actor_kind and actor_id == stamp.actor_id) or
          same_user?(first, ctx)

      %{} ->
        same_user?(first, ctx)

      nil ->
        false
    end
  end

  defp creator?(_ctx, _id, _type, _dataset, _opts), do: false

  # Fail closed: a write with no resolved workspace matches only shared-layer
  # revisions, never another tenant's.
  defp in_workspace(query, ws) when is_binary(ws),
    do: from(r in query, where: r.workspace_id == ^ws)

  defp in_workspace(query, _ws), do: from(r in query, where: is_nil(r.workspace_id))

  defp in_project(query, project) when is_binary(project),
    do: from(r in query, where: r.project_id == ^project)

  defp in_project(query, _project), do: query

  defp same_user?(%{user_id: uid}, %CallerContext{user_id: uid}) when is_binary(uid), do: true
  defp same_user?(_first, _ctx), do: false
end
