defmodule Barkpark.Content.Papers.BlockOps.DraftBase do
  @moduledoc """
  The row a single document op builds on (`BlockOps.apply_document_block_op/5`).

  By default that is the row the caller names. With `continue_draft: true` and a
  published id, an existing `drafts.<id>` is the base instead, so an op continues
  what the op before it wrote. The published row must still exist; a draft alone
  is `:not_found`, as it is without the option. A `drafts.` id names the draft
  itself and is read as before.

  The draft is continued only while the published row is the one it was made
  from, or has since only gained events and conversations. Those are taken into
  the draft (`LogMerge`). Otherwise the answer is
  `{:error, {:published_row_changed, draft_id}}` and nothing is written.

  How that is known: `Document` keeps a revision per top-level content field
  (`field_revs`). A draft made from a published row takes over the stamps of the
  fields it did not change, and a later write to the published row gives each
  field it changes a new stamp. So the stamps are compared, not times or values.

  The fields an op on the draft writes itself (the blocks, and what
  `Projection` derives from them) carry the draft's own stamps and say nothing
  about the published row, so they are left out. A change to the published
  blocks still shows: `BlockOps.upsert_blocks_doc/3` counts `rev` up on every
  write, `Content.Sessions` changes only the two logs, and a publish removes the
  draft. `rev` is always compared.

  When the stamps cannot settle it (a draft from before `field_revs`, one
  written whole through another door, or one where an op bound a field and a
  later op removed that block), the answer is the refusal too.

  Read inside the per-document ops lock, so of two ops sent at once the second
  sees the first one's draft. The locks the session writers take
  (`Content.Sessions`, `upsert_blocks_doc/3`) are held too, for both ids, and
  the draft row is locked against the other doors. All of it lasts until the op
  has committed, so an event logged meanwhile lands after the op.
  The draft is read before the published row: a publish that lands in between is
  then read as published.
  """

  alias Barkpark.Content
  alias Barkpark.Content.{Document, DraftId}
  alias Barkpark.Content.Papers.BlockOps.LogMerge
  alias Barkpark.Content.Sessions
  alias Barkpark.PortableDoc.Projection

  @derived ~w(blocks body preview title)
  @always_compared "rev"

  @spec fetch(String.t(), String.t(), String.t(), keyword()) ::
          {:ok, %Document{}}
          | {:error, :not_found | {:published_row_changed, String.t()}}
  def fetch(doc_id, type, dataset, opts) do
    if Keyword.get(opts, :continue_draft, false) and not DraftId.draft?(doc_id),
      do: continue(doc_id, type, dataset, opts),
      else: Content.get_document(doc_id, type, dataset, opts)
  end

  defp continue(doc_id, type, dataset, opts) do
    draft_id = DraftId.draft_id(doc_id)
    # Always in this order, and before any row: see `Content.SessionPublish`.
    :ok = Sessions.lock!(doc_id, type)
    :ok = Sessions.lock!(draft_id, type)
    draft = Content.get_document(draft_id, type, dataset, [for_update: true] ++ opts)

    with {:ok, published} <- Content.get_document(doc_id, type, dataset, opts) do
      case draft do
        {:ok, draft} ->
          with true <- made_from?(draft, published),
               {:ok, draft} <- LogMerge.merge(draft, published) do
            {:ok, draft}
          else
            _ -> {:error, {:published_row_changed, draft.doc_id}}
          end

        {:error, :not_found} ->
          {:ok, published}
      end
    end
  end

  defp made_from?(draft, published) do
    skipped = own_fields(draft, published) ++ LogMerge.fields()
    compared = Enum.reject(Map.keys(published.content || %{}), &(&1 in skipped))

    compared != [] and
      Enum.all?(compared, fn field ->
        stamp = stamp(published, field)
        is_binary(stamp) and stamp(draft, field) == stamp
      end)
  end

  defp own_fields(draft, published) do
    bound =
      for row <- [draft, published],
          block <- blocks(row),
          Projection.bound?(block),
          do: block["fieldName"]

    Enum.reject(@derived ++ bound, &(&1 == @always_compared))
  end

  defp blocks(%Document{content: %{"blocks" => blocks}}) when is_list(blocks), do: blocks
  defp blocks(_row), do: []

  # A row written before field stamps has only its own revision, the same
  # fallback `Document` uses when it stamps a draft made from that row.
  defp stamp(%Document{field_revs: stamps, rev: rev}, field), do: (stamps || %{})[field] || rev
end
