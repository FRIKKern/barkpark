defmodule Barkpark.Content.LiveEdit do
  @moduledoc """
  Live-edit and deprecated document types (gh-27014), as Sanity spells them.

  ## `liveEdit: true`

  The schema key `live_edit` (`liveEdit` on the wire) says a type has no
  drafts: every write lands on the published document at once. At the mutate
  door (`Content.Mutations`, every API, SDK, CLI and studio write):

    * `create`, `createOrReplace`, `createIfNotExists`, `replace` and `patch`
      on a live-edit type write the PUBLISHED id, whatever id they name. A
      `drafts.<id>` is read as `<id>`. Each is mapped onto the exact-id doors
      the Sanity-shaped route already uses (`Mutations.exact_id/3`): the create
      family becomes the direct publish, a patch takes the published row as its
      base and lands there, and `ifRevisionID` is checked against the published
      row. Every publish gate runs on each write, the draft-only seat gate
      included: a seat that may not publish may not write a live-edit type.
    * `replace` of an id with no published row is a 404, as for any type.
    * a `publish` with no draft is a no-op that answers with the published
      document, so a client that always sends a publish after its write keeps
      working.
    * `unpublish` is refused (409 `halted`): a live-edit document has no draft
      to fall back to. Delete it instead.
    * a draft left over from before the type turned live (or written by
      another door) keeps its row: a write that would replace the published row
      past it answers 409 `draft_twin_exists`, as on the Sanity route, and
      `publish` or `discardDraft` settles it.

  The Desk's writes (save, "+", Duplicate, Restore) publish what they write in
  the same transaction, under the same gates (`write/4`).

  Not changed: `delete`, `discardDraft`, `deleteExactDraft`, and the sync
  mirror, which passes `live_edit: :skip` to write what the remote holds. The
  types that refuse the direct publish (papers and system types) are never
  live, whatever their schema says.

  ## `deprecated: {reason}`

  Stored and served back by `GET /v1/schemas`. Nothing on the server refuses a
  write to a deprecated type; a studio shows the reason and leaves the type out
  of "Create new". The changeset refuses any other shape.
  """

  alias Barkpark.Content
  alias Barkpark.Content.{DraftId, Writer}

  @never_live ["paper" | Writer.system_types()]

  @doc "`liveEdit` (the wire spelling) is accepted for `live_edit`."
  def alias_key(%{"liveEdit" => v} = attrs) when not is_map_key(attrs, "live_edit"),
    do: Map.put(attrs, "live_edit", v)

  def alias_key(attrs), do: attrs

  @doc "Whether writes to `type` land on the published document."
  @spec live_edit?(term(), term(), keyword()) :: boolean()
  def live_edit?(type, dataset, opts)
      when is_binary(type) and is_binary(dataset) and type not in @never_live do
    Keyword.get(opts, :live_edit) != :skip and
      match?({:ok, %{live_edit: true}}, Content.resolve_schema(type, dataset, opts))
  end

  def live_edit?(_type, _dataset, _opts), do: false

  @doc """
  A mutation on a live-edit type, rewritten to name the published id, or
  `:not_live`. The caller runs the result through the exact-id doors.
  """
  @spec for_mutation(map(), String.t(), keyword()) ::
          {:live, map()} | :not_live | {:error, :not_found}
  def for_mutation(%{"createOrReplace" => %{} = attrs}, dataset, opts),
    do: live(attrs, dataset, opts, &%{"createOrReplace" => &1})

  def for_mutation(%{"create" => %{} = attrs}, dataset, opts),
    do: live(attrs, dataset, opts, &%{"create" => &1})

  def for_mutation(%{"createIfNotExists" => %{} = attrs}, dataset, opts),
    do: live(attrs, dataset, opts, &%{"createIfNotExists" => &1})

  # `replace` overwrites an existing document; on a live-edit type that is the
  # published row, so it is a createOrReplace of a row that must exist.
  def for_mutation(%{"replace" => %{} = attrs}, dataset, opts) do
    live(attrs, dataset, opts, fn attrs ->
      id = attrs["_id"] || attrs["doc_id"]
      type = attrs["_type"] || attrs["type"]

      if is_binary(id) and
           match?({:ok, %{doc_id: ^id}}, Content.get_document(id, type, dataset, opts)),
         do: %{"createOrReplace" => attrs},
         else: {:error, :not_found}
    end)
  end

  def for_mutation(%{"patch" => %{"id" => id} = patch} = m, dataset, opts) when is_binary(id) do
    id = DraftId.published_id(id)
    type = patch["type"] || document_type(id, dataset, opts)

    if live_edit?(type, dataset, opts),
      do: {:live, %{m | "patch" => Map.merge(patch, %{"id" => id, "type" => type})}},
      else: :not_live
  end

  def for_mutation(_m, _dataset, _opts), do: :not_live

  defp live(attrs, dataset, opts, build) do
    if live_edit?(attrs["_type"] || attrs["type"], dataset, opts) do
      case build.(published_ids(attrs)) do
        {:error, _} = error -> error
        m -> {:live, m}
      end
    else
      :not_live
    end
  end

  defp published_ids(attrs) do
    Enum.reduce(["_id", "doc_id"], attrs, fn key, acc ->
      case acc do
        %{^key => id} when is_binary(id) -> Map.put(acc, key, DraftId.published_id(id))
        _ -> acc
      end
    end)
  end

  defp document_type(id, dataset, opts) do
    case Content.Query.document_type(id, dataset, opts) do
      {:ok, type} -> type
      :error -> nil
    end
  end

  @doc """
  The Desk's write of a document (`Forms.upsert_draft/6`, the "+" create):
  `write` as it is for a type with drafts; for a live-edit type the draft
  it writes is published in the same transaction
  (`Lifecycle.save_and_publish/4`), so the Desk leaves no draft behind for
  the next API write to answer `draft_twin_exists` on. Every publish gate
  runs, the draft-only seat gate included: a refused publish rolls the
  write back and is the Desk's answer.

  `write` returns `{:ok, draft}` or `{:ok, draft, extra}`; the answer
  carries the published document in the draft's place (with the draft's
  `saved_over`), and the same `extra`.
  """
  @spec write(term(), term(), keyword(), (-> term())) :: term()
  def write(type, dataset, opts, write) when is_function(write, 0) do
    if live_edit?(type, dataset, opts),
      do: write_through(type, dataset, opts, write),
      else: write.()
  end

  defp write_through(type, dataset, opts, write) do
    key = {__MODULE__, :written, make_ref()}

    result =
      Barkpark.Content.Lifecycle.save_and_publish(type, dataset, opts, fn ->
        case write.() do
          {:ok, %Barkpark.Content.Document{} = draft, extra} ->
            Process.put(key, {draft, {:extra, extra}})
            {:ok, draft}

          {:ok, %Barkpark.Content.Document{} = draft} ->
            Process.put(key, {draft, :none})
            {:ok, draft}

          other ->
            other
        end
      end)

    case {result, Process.delete(key)} do
      {{:ok, published}, {draft, {:extra, extra}}} ->
        {:ok, %{published | saved_over: draft.saved_over}, extra}

      {{:ok, published}, _} ->
        {:ok, published}

      {other, _} ->
        other
    end
  end

  @doc "`:ok`, or the 409 `halted` refusal for unpublishing a live-edit document."
  @spec check_unpublish(term(), term(), keyword()) :: :ok | {:error, {:halted, String.t()}}
  def check_unpublish(type, dataset, opts) do
    if live_edit?(type, dataset, opts) do
      {:error,
       {:halted,
        "type #{inspect(type)} is liveEdit: its documents have no draft to fall back to, " <>
          "so they cannot be unpublished. Delete the document instead."}}
    else
      :ok
    end
  end

  @doc """
  Schema changeset check: `deprecated` is `%{"reason" => text}` with a
  non-blank reason, as Sanity spells it. Only a changed value is checked.
  """
  @spec validate_deprecated(Ecto.Changeset.t()) :: Ecto.Changeset.t()
  def validate_deprecated(changeset) do
    case Ecto.Changeset.get_change(changeset, :deprecated) do
      nil ->
        changeset

      %{} = value ->
        case Map.new(value, fn {k, v} -> {to_string(k), v} end) do
          %{"reason" => reason} = value when is_binary(reason) and map_size(value) == 1 ->
            if String.trim(reason) == "",
              do: refuse_deprecated(changeset),
              else: Ecto.Changeset.put_change(changeset, :deprecated, value)

          _ ->
            refuse_deprecated(changeset)
        end
    end
  end

  defp refuse_deprecated(changeset),
    do:
      Ecto.Changeset.add_error(
        changeset,
        :deprecated,
        ~s(must be {"reason": "<why the type is deprecated>"})
      )
end
