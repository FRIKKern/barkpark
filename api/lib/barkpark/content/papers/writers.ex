defmodule Barkpark.Content.Papers.Writers do
  @moduledoc """
  The one list of every function in `api/lib` that writes a `documents` row,
  and so could change a Paper, with whether that write leaves a revision
  (#28410).

    * `:revision` — each accepted write leaves exactly one `revisions` row of
      what it wrote. The reason names where the row is written and its action.
    * `:exempt` — the write leaves no row, and the reason says why: it never
      writes a Paper, it changes only a derived or encrypted form of what is
      already in history, or the row is written by another writer on the list.

  `WritersInventoryTest` reads the source of `api/lib` and fails when a
  function writes a document and is not here, or is here and no longer
  writes one. `WritersRevisionTest` checks the count for the recording
  writers it can drive.

  Deletes are not on the list: a delete changes no content, and the
  lifecycle's own delete writes its `"delete"` revision.
  """

  alias Barkpark.Content.Broadcast
  alias Barkpark.Content.Document
  alias Barkpark.Repo

  @type group :: :revision | :exempt
  @type writer :: %{module: module(), function: atom(), records: group(), reason: String.t()}

  # Module names are strings, made atoms in `all/0`: a bare alias here would
  # be an xref edge from content to every listed writer, plugins and seeds
  # included, though this list only names them.
  @writers [
    # ── Recording ───────────────────────────────────────────────────────────
    {"Barkpark.Content.Writer", :fenced_update, :revision,
     "the core update; its caller pipes it through Broadcast.tap_broadcast (\"update\")"},
    {"Barkpark.Content.InsertOnly", :insert, :revision,
     "the core create; Writer.upsert_document taps it (\"create\")"},
    {"Barkpark.Content.Writer.CreateDestination", :insert, :revision,
     "the core create into a new destination; Writer taps it (\"create\")"},
    {"Barkpark.Content.Lifecycle", :publish_after_gate, :revision,
     "publish; tap_broadcast after the transaction (\"publish\")"},
    {"Barkpark.Content.Lifecycle", :insert_published_if_missing, :revision,
     "the first publish of a row; publish_after_gate taps it (\"publish\")"},
    {"Barkpark.Content.Lifecycle", :do_unpublish_document, :revision,
     "unpublish; tap_broadcast (\"unpublish\")"},
    {"Barkpark.Content.Lifecycle", :stamp_superseded_by, :revision,
     "the superseded_by stamp on a predecessor; tap_broadcast (\"update\")"},
    {"Barkpark.Content.Edges", :rewrite_source, :revision,
     "a reference rewrite in the source document; tap_broadcast (\"update\")"},
    {"Barkpark.Content.Sheets", :refresh_doc_sheet_snapshots, :revision,
     "a sheet embed snapshot refresh in a Paper; tap_broadcast (\"update\")"},
    {"Barkpark.Content.Papers.BlockOps", :write_blocks_doc_row, :revision,
     "the Paper ingest/create upsert; save_upsert_revision in its transaction (\"create\"/\"update\")"},
    {"Barkpark.Content.Papers.Proposals", :write_proposed_blocks, :revision,
     "an agent proposal into drafts.<slug>; in the proposal transaction (\"proposal\")"},
    {"Barkpark.Content.Papers.CompositionMigration", :persist, :revision,
     "the composite-block migration (--apply); with the update (\"composition-migration\")"},
    {"Barkpark.Content.Papers.DoctrineBackfill", :persist, :revision,
     "the doctrine template backfill (--apply); with the update (\"doctrine-backfill\")"},
    {"Barkpark.CycleFleet", :materialize_paper_locked, :revision,
     "a release Paper; insert_candidate_revision writes one new row with its rev on every " <>
       "accepted write, a re-promotion included (\"publish\")"},
    {"Barkpark.Content.Derived.Engine", :write, :revision,
     "a derived-field recompute of a published row; tap_broadcast with " <>
       "require_revision: true in the row-lock transaction (\"update\")"},

    # ── Exempt ──────────────────────────────────────────────────────────────
    {"Barkpark.Content.Papers.BlockOps", :fenced_or_plain_paper_update, :exempt,
     "block ops are keystroke-grade autosaves; a caller that marks one as history passes " <>
       ":revision_action (ChangeEvents.save_opted_revision, one row) and a BPML push records " <>
       "its before/after pair (PushRevision)"},
    {"Barkpark.Content.Papers.BlockOps", :fenced_paper_update, :exempt,
     "the rev-fenced UPDATE inside fenced_or_plain_paper_update; that writer owns its history"},
    {"Barkpark.Content.Papers.Proposals", :get_or_seed_draft, :exempt,
     "copies the published content unchanged into drafts.<slug> in the same transaction; " <>
       "write_proposed_blocks records the change"},
    {"Barkpark.Content.Papers.CacheRefresh", :write, :exempt,
     "rewrites only the derived body_html cache from blocks that are byte-identical to the row, on a read"},
    {"Barkpark.Content.Papers.BackfillBlockIds", :persist, :exempt,
     "render-identical fill of block ids and list-item shape that keeps the row's rev; " <>
       "a row would repeat the rev of the one before"},
    {"Barkpark.Content.Reseal", :reseal_one, :exempt,
     "seals plaintext in encrypted fields in place; the value and rev are unchanged"},
    {"Barkpark.Content.Reseal", :upgrade_one, :exempt,
     "re-wraps encrypted fields under the current key; the value and rev are unchanged"},
    {"Mix.Tasks.Barkpark.Preview.Backfill", :stamp, :exempt,
     "stamps the derived preview manifest onto a published row and keeps its rev; " <>
       "a row would repeat the rev of the one before"},
    {"Barkpark.Search.PublicIndex", :reindex, :exempt,
     "fills the derived public_search_vector column; content is not written"},
    {"Barkpark.Search.SearchSlots", :fill_batches, :exempt,
     "fills the derived search fold columns; content is not written"},
    {"Barkpark.CycleFleet", :restore_release_document_in_scope, :exempt,
     "rolls a release back to the revision row it came from and points current_revision_id at it"},
    {"Barkpark.Tenancy.WorkspaceBundle.DatasetRemap", :set_revision_pointers!, :exempt,
     "sets current/released revision pointers after an import; no content"},
    {"Barkpark.Tenancy.WorkspaceBundle", :copy_into, :exempt,
     "bundle restore (clean import): COPYs the bundle's documents rows into an empty " <>
       "workspace; the bundle's own revisions member is restored beside them, so history " <>
       "arrives with the rows"},
    {"Barkpark.Tenancy.WorkspaceBundle", :merge_upsert, :exempt,
     "bundle import (merge): upserts the bundle's documents rows by key from a staging table; " <>
       "the revisions member is imported the same way, so history arrives with the rows"},
    {"Barkpark.Tenancy.WorkspaceBundle", :insert_on_conflict, :exempt,
     "bundle import of the insert_on_conflict members (E3/allowlist rows, first wins); " <>
       "never the documents member, which is copy-imported"},
    # Moving "COPY documents FROM STDIN" to @document_copy keeps the SQL outside
    # WritersInventoryTest's ±15-line scan around copy_events, which only writes events.
    {"Barkpark.Tenancy.WorkspaceBundle.DatasetRemap", :copy_in, :exempt,
     "bundle import into a new dataset: COPYs the remapped documents rows with their " <>
       "remapped revisions member in the same import; history arrives with the rows"},
    {"Barkpark.Tenancy.WorkspaceBundle.ImportConfinement.Rows", :insert!, :exempt,
     "bundle import, confined to the destination workspace: moves staged rows (documents " <>
       "with their revisions member) into place; history arrives with the rows"},
    {"Barkpark.Tenancy.WorkspaceBundle.ShareLinkStrip", :strip_where!, :exempt,
     "drops a mediaCollection's shareLink after an import (type = mediaCollection); never a Paper"},
    {"Barkpark.Tenancy.WorkspaceBundle.ShareLinkStrip", :put_back!, :exempt,
     "puts a mediaCollection's own shareLink back after an import; never a Paper"},
    {"Barkpark.Content.Writer.CollectionShare", :turn_off_draft, :exempt,
     "turns off a mediaCollection draft's share link; never a Paper"},
    {"Barkpark.Content.Sessions", :append_event, :exempt,
     "appends to a session document; never a Paper"},
    {"Barkpark.Content.Sessions", :touch_conversation, :exempt,
     "stamps a session document; never a Paper"},
    {"Barkpark.Content.SessionPublish", :keep_log, :exempt,
     "an unpublished session's draft, which the unpublish taps; never a Paper"},
    {"Barkpark.Tasks.Internal", :admitted_fenced_content_write, :exempt,
     "task documents only (claim, pulse, stamp, close); never a Paper"},
    {"Barkpark.Tasks.StrayCriterionKeys", :migrate, :exempt,
     "a data migration of task acceptance criteria; never a Paper"},
    {"Barkpark.Plugins.OnixEdit.Bokbasen.Status", :write, :exempt,
     "ONIX product status from Bokbasen; never a Paper"},
    {"Barkpark.Plugins.OnixEdit.Web.StalenessLive", :acknowledge_write, :exempt,
     "acknowledges ONIX product staleness; never a Paper"},
    {"Barkpark.Seeds.Demo", :seed_documents, :exempt,
     "seeds a new demo dataset that has no history yet"},
    {"Mix.Tasks.Frt.Seed", :seed_documents, :exempt,
     "seeds a new FRT test dataset that has no history yet"}
  ]

  @doc "Every writer of a `documents` row, in its group."
  @spec all() :: [writer()]
  def all do
    for {module, function, records, reason} <- @writers,
        do: %{
          module: Module.concat([module]),
          function: function,
          records: records,
          reason: reason
        }
  end

  @doc "The writers whose accepted writes each leave one revision."
  @spec recording() :: [writer()]
  def recording, do: Enum.filter(all(), &(&1.records == :revision))

  @doc "The writers that leave none, each with its reason."
  @spec exempt() :: [writer()]
  def exempt, do: Enum.filter(all(), &(&1.records == :exempt))

  @doc """
  The revision of a migration or proposal write that had none: one row of
  `doc` as written, under `action`. `{:ok, doc}` in, `{:ok, doc}` out; a row
  that fails to insert answers `{:error, changeset}`, and inside a
  transaction the caller rolls the write back with it. Errors pass through.
  """
  @spec record({:ok, Document.t()} | {:error, term()}, String.t(), keyword()) ::
          {:ok, Document.t()} | {:error, term()}
  def record(result, action, opts \\ [])

  def record({:ok, %Document{} = doc}, action, opts) do
    case Broadcast.save_revision(
           doc,
           doc.type,
           doc.dataset,
           action,
           Keyword.get(opts, :actor_user_id),
           Keyword.get(opts, :actor_stamp, %{})
         ) do
      {:ok, _row} -> {:ok, doc}
      {:error, _} = error -> error
    end
  end

  def record(other, _action, _opts), do: other

  @doc """
  `Repo.update/1` of `changeset` and its revision under `action` in one
  transaction: both land, or neither does.
  """
  @spec update_with_revision(Ecto.Changeset.t(), String.t(), keyword()) ::
          {:ok, Document.t()} | {:error, term()}
  def update_with_revision(%Ecto.Changeset{} = changeset, action, opts \\ []) do
    Repo.transaction(fn ->
      case changeset |> Repo.update() |> record(action, opts) do
        {:ok, saved} -> saved
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end
end
