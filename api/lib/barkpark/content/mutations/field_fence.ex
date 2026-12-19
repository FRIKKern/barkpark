defmodule Barkpark.Content.Mutations.FieldFence do
  @moduledoc """
  The `"fence": "fields"` arm of a patch's revision fence (task-61e9a7d8a8b51192,
  task-826d977bfd0a6ad8, decision record 0022), for `Barkpark.Content.Mutations`.

  `"fence": "fields"` narrows a stale `ifRevisionID` to the fields the patch
  touches: when each of them reads the same at `ifRevisionID` (its revision
  snapshot) as now, the patch applies and its write is fenced on the current rev.

  Under the fence, a touched field that did change is another editor's value: 422
  `field_conflict` naming the changed fields, not a 412 the caller can only re-read
  and resend. When no snapshot of `ifRevisionID` exists (pruned history) nothing
  can be compared, so it stays the 412.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content
  alias Barkpark.Content.{Document, DraftId, PatchPath, Writer}
  alias Barkpark.PortableDoc.Projection
  alias Barkpark.Repo

  @doc """
  Resolves a patch's `{:error, {:rev_mismatch, details}}` against `expected` (its
  `ifRevisionID`). A field-fenced patch whose touched fields (roots of `paths`, and
  on a document whose block list projects the fields its write of `blocks` projects
  into) are unchanged since `expected` answers `{:ok, existing.rev}`; one with changed
  fields answers `{:error, {:field_conflict, details}}` naming them. Anything else
  answers the mismatch as it came. `written` applies the patch to a content map, as
  the write will (`{:ok, content}` or an error), and is only called under the fence.
  """
  def resolve(
        {:error, {:rev_mismatch, details}} = mismatch,
        existing,
        patch,
        expected,
        paths,
        written,
        dataset,
        opts
      ) do
    if fenced?(patch, expected) do
      case changed_fields_since(existing, patch, paths, written, expected, dataset, opts) do
        {:ok, []} -> {:ok, existing.rev}
        {:ok, changed} -> {:error, {:field_conflict, Map.put(details, :fields, changed)}}
        :no_snapshot -> mismatch
      end
    else
      mismatch
    end
  end

  defp fenced?(%{"fence" => "fields"}, expected), do: expected not in [nil, ""]
  defp fenced?(_patch, _expected), do: false

  @doc """
  A field-fenced patch compares its fields against the row it is about to write, so it
  holds that row from here to COMMIT (task-826d977bfd0a6ad8). The batch's per-document
  advisory lock (`CreateDestination.lock_batch_destinations!/3`) orders mutate batches,
  but not a writer that skips it (a core `Content.upsert_document/4`). Unheld, this patch
  read the rev both had seen, passed the field check on it, and then lost at the writer's
  `WHERE rev = expected`: a bare 412 naming no field, for a write to another field too.
  Held, it waits for that writer to commit and compares against what it wrote. The row is
  re-read by primary key, inside the batch transaction, so the caller's scope checks on the
  first read stand. A row gone in between (a publish moved the draft) resolves the base
  once more, through `refetch` (the caller's own base read).
  """
  def hold_base(existing, patch, expected, refetch, retries \\ 1) do
    if fenced?(patch, expected) do
      case Repo.one(from(d in Document, where: d.id == ^existing.id, lock: "FOR UPDATE")) do
        %Document{} = held ->
          {:ok, held}

        nil when retries > 0 ->
          with {:ok, base} <- refetch.(),
               do: hold_base(base, patch, expected, refetch, retries - 1)

        nil ->
          {:error, :not_found}
      end
    else
      {:ok, existing}
    end
  end

  # `{:ok, changed}` lists the fields the patch touches that read differently now than at
  # `expected` (its revision snapshot), sorted; `[]` means none did. `:no_snapshot` when no
  # snapshot of `expected` exists for this document.
  defp changed_fields_since(
         %{rev: rev} = existing,
         patch,
         paths,
         written,
         expected,
         dataset,
         opts
       )
       when is_binary(rev) do
    # The snapshot is read with the caller's own opts: the owner rule on history applies.
    with {:ok, %{doc_id: snap_id, content: %{} = snap} = revision} <-
           Content.get_revision_by_rev(expected, dataset, opts),
         true <- DraftId.published_id(snap_id) == DraftId.published_id(existing.doc_id) do
      now = existing.content || %{}
      fields = patch_fields(patch, paths)
      result = written_blocks(written.(now))
      projects? = result != :none and Writer.projects_blocks?(existing.type, dataset, opts)

      touched =
        Enum.reject(fields, fn field ->
          same_field?(snap, now, field, revision, existing) and
            (not projects? or same_binding?(snap, now, field))
        end)

      projected =
        if projects? and "blocks" in fields,
          do: projected_fields(snap, now, result) -- fields,
          else: []

      projected = Enum.reject(projected, &same_projected?(snap, now, &1, revision, existing))

      {:ok, Enum.sort(Enum.uniq(touched ++ projected))}
    else
      _ -> :no_snapshot
    end
  end

  defp changed_fields_since(_existing, _patch, _paths, _written, _expected, _dataset, _opts),
    do: :no_snapshot

  # The block list the write carries: `{:ok, blocks}`, `:none` when it carries none (it
  # does not project then), or `:error` when the patch does not apply (the write fails
  # on it too; until then every field a block binds is read).
  defp written_blocks({:ok, %{"blocks" => blocks}}) when is_list(blocks), do: {:ok, blocks}
  defp written_blocks({:ok, _no_list}), do: :none
  defp written_blocks(_error), do: :error

  # The title is a row column as well as a content key.
  defp same_field?(snap, now, "title", revision, existing),
    do: same?(snap, now, "title") and revision.title === existing.title

  defp same_field?(snap, now, field, _revision, _existing), do: same?(snap, now, field)

  # A missing field is not the same as a `null` one, and `1` is not `1.0`.
  defp same?(snap, now, field), do: Map.fetch(snap, field) === Map.fetch(now, field)

  # A projecting write of `blocks` is the sole writer of `body` and of every field a block
  # in the list it writes binds (the patch applied to the current content, so a
  # `fieldName` rewritten by any op, at any path, is the one read). The fields a block
  # binds now or did at the snapshot count too. Nothing else in the patch is read for it.
  defp projected_fields(snap, now, result) do
    written =
      case result do
        {:ok, blocks} -> bound_names(%{"blocks" => blocks})
        :error -> []
      end

    Enum.uniq(["body", "preview" | bound_names(snap) ++ bound_names(now) ++ written])
  end

  # Over a document's own block list the write rebuilds `body.blocks` and `body.html` and
  # keeps every other key of a body map. Without one (the write introduces `blocks`) the
  # body is the document's own value, and the write replaces it: compared whole.
  defp same_projected?(snap, now, "body", _revision, _existing),
    do: own_body(snap) === own_body(now)

  defp same_projected?(snap, now, "preview", _revision, _existing),
    do: own_preview(snap) === own_preview(now)

  defp same_projected?(snap, now, field, revision, existing),
    do: same_field?(snap, now, field, revision, existing)

  defp own_body(%{"blocks" => blocks, "body" => %{} = body}) when is_list(blocks),
    do: {:around_blocks, Map.drop(body, ["blocks", "html"])}

  defp own_body(content), do: Map.fetch(content, "body")

  defp own_preview(%{"blocks" => l}) when is_list(l), do: :projected
  defp own_preview(content), do: Map.fetch(content, "preview")

  # A touched field writes through the block bound to it (`BoundFieldSync`), so it reads
  # that block, and which blocks bind it; the free blocks and other fields' blocks it
  # does not read. `blocks` itself is compared whole.
  defp same_binding?(_snap, _now, "blocks"), do: true
  defp same_binding?(snap, now, field), do: bound_to(snap, field) === bound_to(now, field)

  defp bound_to(content, field),
    do: for(block <- top_blocks(content), block["fieldName"] == field, do: block)

  defp bound_names(content), do: for(block <- top_blocks(content), do: block["fieldName"])

  defp top_blocks(%{"blocks" => blocks}) when is_list(blocks),
    do: Enum.filter(blocks, &(is_map(&1) and Projection.bound?(&1)))

  defp top_blocks(_content), do: []

  # The top-level fields a patch reads or writes: the roots of its paths (the keys of
  # set/setIfMissing/inc/dec/append/prepend/diffMatchPatch, the paths it unsets or inserts
  # at). On a document whose block list projects, a touched field also reads the block
  # bound to it, and a write of `blocks` the fields its blocks bind (`projected_fields/3`,
  # `same_binding?/3`). A `diffMatchPatch` path counts (task-7eaa54459d6c72a5): its hunks were cut from
  # the text at `ifRevisionID`, and fuzzy context can land them inside a later rewrite of
  # that span. A caller who wants the merge sends it without the fence. `append` and
  # `prepend` write their key as it is spelled, dots and all (`"meta.tags"` is a key, not a
  # path into `meta`), so that key counts as it is and not its root: another editor's
  # `meta.lang` does not touch it. `paths` lists each op's keys once, so taking the
  # literal keys out once each leaves a path op on the same spelling (a `set` of
  # `"meta.tags"`, which does write into `meta`) rooted as before.
  defp patch_fields(patch, paths) do
    literal = Enum.flat_map(["append", "prepend"], &literal_keys(patch[&1]))
    Enum.uniq(Enum.map(paths -- literal, &PatchPath.root/1) ++ literal)
  end

  defp literal_keys(%{} = fields), do: fields |> Map.keys() |> Enum.filter(&is_binary/1)
  defp literal_keys(_fields), do: []
end
