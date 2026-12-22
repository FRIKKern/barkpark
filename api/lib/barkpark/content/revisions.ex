defmodule Barkpark.Content.Revisions do
  @moduledoc """
  Revision history reads + restore.

  Leaf concern — lists/fetches `Barkpark.Content.Revision` rows and restores a
  document to a prior revision. Read-only except `restore_revision/4`, which
  funnels back through the write path via the still-on-facade
  `Barkpark.Content.upsert_document/4` (concern E).

  Extracted from `Barkpark.Content`, which keeps a thin delegating facade so
  every external caller (`barkpark_web/contract/history`) is unchanged.

  Dataset scope mirrors `Barkpark.Content`'s private `scope_to_dataset/3`
  (concern K, still on the facade): resolved via the still-on-facade public
  `Barkpark.Content.resolve_read_dataset_id/2`, then the NULL-tolerant
  legacy-string OR. Workspace scope rides the shared
  `Barkpark.Content.Scope.scope_to_workspace_or_global/3`. Published-id
  normalization rides the public `Barkpark.Content.published_id/1`.

  ## Grant row narrowing (task-5fa8c834e1afa197)

  Both READ entry points — `list_revisions/4` and `get_revision/3` — thread the
  shared `Barkpark.Content.Scope.maybe_scope_to_grants/2` after the workspace
  clause, exactly as `Content.Query.get_document/4` and the analytics aggregates
  do. Without it these builders dropped `opts[:grant_scoped]`, and because the
  gate DEFAULTS that flag to false the absent call meant "do not narrow", not
  "narrow to nothing": a non-member admitted by `ResolveWorkspace`'s grant arm on
  `/w/:ws/p/:proj/v1/data/history/:dataset/:type/:doc_id` and
  `/w/:ws/p/:proj/v1/data/revision/:dataset/:id` read every revision of every
  document in the dataset — the stored snapshot's title, status and content —
  when her grant covered a single type.

  NO JOIN IS NEEDED, and none is introduced. `Scope.scope_to_grants/3` binds the
  ladder `project_id → dataset → type → doc_id` against the FIRST binding, and
  `Barkpark.Content.Revision` carries all four columns natively (stamped from the
  source document by `Broadcast.save_revision/5`, which also stamps
  `workspace_id`). The one asymmetry with `documents` is deliberate and
  tightening-only: `revisions.doc_id` is always the PUBLISHED id
  (`DraftId.published_id/1` at write time), so a grant pinned to the `doc_id`
  rung matches a revision by its published id — the same id `list_revisions/4`
  already normalizes its own lookup to.

  A MEMBER never carries the flag, so the gate is a provable no-op and both
  reads are byte-identical for her (grants only ADD access). `restore_revision/4`
  resolves through `get_revision/3` and so inherits the narrowing — a strict
  tightening on a write path. Pinned by
  `test/barkpark_web/integration/export_revision_grant_narrowing_test.exs`.

  ## Retention: INDEFINITE, and deliberately so (loop-low-history-offset-retention)

  There is no age sweep, no per-document cap, and no archival tier. A revision
  row lives until the SCOPE that owns it is deleted. That is the whole policy,
  and it is written here because "how long is history kept" had no answer
  anywhere and the compactor had already guessed at one.

  The enumeration behind that claim: every `Repo.delete_all/1` and
  `Repo.delete/1` call site in `api/lib` was listed, and none names
  `Barkpark.Content.Revision` or the `revisions` table. The only paths that
  remove a revision row are the three scope foreign keys — `workspace_id` /
  `project_id` / `dataset_id` — flipped to `ON DELETE CASCADE` by migration
  `20260527160000_cascade_content_on_scope_delete`. So deleting a workspace,
  project or dataset takes its revisions along with its documents, and nothing
  else ever does.

  Two consequences worth stating, because they are what a caller actually needs:

    * Deleting a DOCUMENT does not delete its revisions. `revisions.doc_id` is
      a plain string with no FK to `documents`, so the history of a deleted
      document stays listable and `restore_revision/4` can bring it back. The
      `action: "delete"` entry is itself a revision.
    * The compaction snapshot written by `Barkpark.Tasks.Compactor` (action
      `"compaction_snapshot"`) is an ordinary revision row and inherits exactly
      this retention. Nothing prunes it. That module's note about "the existing
      revision-pruning sweep" described a sweep that has never existed; it has
      been corrected.

  A bounded policy, if one is ever wanted, is a NEW decision with a NEW
  migration — never a behaviour to assume is already running. Pinned by
  `test/barkpark/content/revision_retention_and_paging_test.exs`.
  """

  import Ecto.Query

  alias Barkpark.Repo
  alias Barkpark.Content
  alias Barkpark.Content.{DocumentHold, InsertOnly, Revision, Writer}
  alias Barkpark.Content.Papers.PushRevision

  import Barkpark.Content.WriteScope, only: [scope_to_dataset: 3]

  import Barkpark.Content.Scope,
    only: [scope_to_workspace: 3, scope_to_workspace_or_global: 3, maybe_scope_to_grants: 2]

  @doc """
  List revisions for a document, newest first.

  ## Options

    * `:limit` — page size (default 50).
    * `:offset` — how many of the newest revisions to skip (default 0).
      Negative values clamp to 0.

  ### Why the order key is a PAIR (loop-low-history-offset-retention)

  `revisions.inserted_at` is NOT unique: `Broadcast.save_revision/5` stamps it
  from the write, and a single mutation batch (or two writers landing in the
  same microsecond) produces rows that tie. Postgres gives no stable order
  among tied rows, so a bare `desc: inserted_at` + OFFSET can return the SAME
  row on two consecutive pages and never return another — a caller paging the
  whole history silently loses restorable evidence it was never told about.

  Ordering by `{inserted_at, id}` makes the sort total (`id` is the primary
  key, so the pair is unique by construction), which is what makes OFFSET a
  contract rather than a suggestion. The first page is unchanged for any
  document whose revisions have distinct timestamps.
  """
  def list_revisions(doc_id, type, dataset, opts \\ []) do
    limit = Keyword.get(opts, :limit, 50)
    offset = opts |> Keyword.get(:offset, 0) |> max(0)
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    if owner_may_read?(doc_id, type, dataset, opts) do
      Revision
      |> where([r], r.doc_id == ^Content.published_id(doc_id) and r.type == ^type)
      |> scope_to_dataset(dataset, opts)
      |> scope_to_workspace_or_global(workspace_id, project_id)
      |> maybe_scope_to_grants(opts)
      |> order_by([r], desc: r.inserted_at, desc: r.id)
      |> limit(^limit)
      |> offset(^offset)
      |> Repo.all()
    else
      []
    end
  end

  @uuid_text ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

  @doc """
  The document's revisions AFTER the one that captured `rev`, oldest first —
  the per-paper history pull of offline sync (barkpark#36447, barkdown#7).

  Same row scope as `list_revisions/4` (owner check, dataset, workspace or
  global, grants), and the same total order `{inserted_at, id}`. `rev` is a
  revision id (exact; how a page continues) or a `_rev` hash. A hash anchors
  on the OLDEST revision that captured it, skipping BPML push rows as
  `get_revision_by_rev/3` does: a delete, publish or discard snapshot repeats
  the document's last `_rev`, and a client holding that `_rev` has not seen it.

    * `{:error, :not_found}` — no revision of this document is visible here:
      an unknown id, another tenant's, out of grant or another owner's row.
    * `{:error, :rev_not_found}` — the document is visible but `rev` is not in
      its history.
    * `{:ok, revisions}` — at most `opts[:limit]` (default 50).
  """
  def revisions_since(doc_id, type, dataset, rev, opts \\ []) when is_binary(rev) do
    base =
      Revision
      |> where([r], r.doc_id == ^Content.published_id(doc_id) and r.type == ^type)
      |> scope_to_dataset(dataset, opts)
      # global-read: same clauses as list_revisions/4; a since-rev window on the same listing
      |> scope_to_workspace_or_global(
        Keyword.get(opts, :workspace_id),
        Keyword.get(opts, :project_id)
      )
      |> maybe_scope_to_grants(opts)

    # Only the canonical 36-character form names a revision id. `Ecto.UUID.cast/1`
    # also takes any 16-byte binary as a raw UUID, which would read a
    # 16-character `_rev` as an id.
    anchor =
      case Regex.match?(@uuid_text, rev) and Ecto.UUID.cast(rev) do
        {:ok, id} ->
          where(base, [r], r.id == ^id)

        _ ->
          base
          |> where([r], r.rev == ^rev)
          |> where([r], is_nil(r.action) or r.action not in ^PushRevision.actions())
          |> order_by([r], asc: r.inserted_at, asc: r.id)
          |> limit(1)
      end

    if owner_may_read?(doc_id, type, dataset, opts) and Repo.exists?(base) do
      case Repo.one(anchor) do
        nil ->
          {:error, :rev_not_found}

        a ->
          {:ok,
           base
           |> where(
             [r],
             r.inserted_at > ^a.inserted_at or
               (r.inserted_at == ^a.inserted_at and r.id > ^a.id)
           )
           |> order_by([r], asc: r.inserted_at, asc: r.id)
           |> limit(^Keyword.get(opts, :limit, 50))
           |> Repo.all()}
      end
    else
      {:error, :not_found}
    end
  end

  @doc """
  Whether any revision of the document, in the same scope as
  `list_revisions/4`, holds `value` at `key` (a field name, or a path into a
  `composite`; `"title"` is the title column; `{:row, field, _key, sub}` a
  row's subfield by the row's `_key`). One `EXISTS` over the
  document's revisions (index `doc_id, type, dataset`), never capped by a
  count: a rejoin's stale field may be many saves old
  (task-727f65fc259d0c7b, #28850 r1 review).
  """
  def revision_holds?(doc_id, type, dataset, key, value, opts \\ []) when is_binary(value) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    owner_may_read?(doc_id, type, dataset, opts) and
      Revision
      |> where([r], r.doc_id == ^Content.published_id(doc_id) and r.type == ^type)
      |> scope_to_dataset(dataset, opts)
      # global-read: same clauses as list_revisions/4 (owner check, dataset, grants); answers only a yes/no for one document the caller has open
      |> scope_to_workspace_or_global(workspace_id, project_id)
      |> maybe_scope_to_grants(opts)
      |> holds(List.wrap(key), value)
      |> Repo.exists?()
  end

  @revision_values_max 200

  @doc """
  Each distinct value the document's newest #{@revision_values_max}
  revisions held in the title or top-level content field `key`, in the scope of
  `revision_holds?/6`: a rejoin's rich text is matched by its drawing,
  which SQL cannot compare (task-07fd5760c3512580). Bounded, as it runs on
  a Save (#29392 review).
  """
  def revision_values(doc_id, type, dataset, key, opts \\ []) when is_binary(key) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    if owner_may_read?(doc_id, type, dataset, opts) do
      Revision
      |> where([r], r.doc_id == ^Content.published_id(doc_id) and r.type == ^type)
      |> scope_to_dataset(dataset, opts)
      # global-read: same clauses as revision_holds?/6; the values of one field of one document the caller has open
      |> scope_to_workspace_or_global(workspace_id, project_id)
      |> maybe_scope_to_grants(opts)
      |> select_values(key)
      |> order_by([r], desc: r.inserted_at, desc: r.id)
      |> limit(@revision_values_max)
      |> Repo.all()
      |> Enum.uniq()
    else
      []
    end
  end

  defp select_values(query, "title"), do: select(query, [r], r.title)

  defp select_values(query, key) do
    query
    |> where([r], fragment("(? -> ?) IS NOT NULL", r.content, ^key))
    |> select([r], fragment("? -> ?", r.content, ^key))
  end

  defp holds(query, ["title"], value), do: where(query, [r], r.title == ^value)

  # A row's subfield, by the row's `_key` (`{:row, field, key, sub}`): rows
  # move, so the index a row has now names another row in an older revision.
  defp holds(query, [{:row, field, k, sub}], value)
       when is_binary(field) and is_binary(k) and is_binary(sub),
       do:
         where(
           query,
           [r],
           fragment(
             "EXISTS (SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(? -> ?) = 'array' THEN ? -> ? ELSE '[]'::jsonb END) AS e WHERE e ->> '_key' = ? AND e ->> ? = ?)",
             r.content,
             ^field,
             r.content,
             ^field,
             ^k,
             ^sub,
             ^value
           )
         )

  defp holds(query, [{:row, _field, _k, _sub}], _value), do: where(query, false)

  defp holds(query, path, value),
    do:
      where(
        query,
        [r],
        fragment("(? #>> ?) = ?", r.content, type(^path, {:array, :string}), ^value)
      )

  @doc """
  Get a single revision by ID, scoped to a dataset and (optionally)
  workspace/project.

  Dataset scoping closes an intra-workspace IDOR: without it a member can read
  ANY revision in their workspace by UUID regardless of the dataset named in the
  URL. Workspace/project scoping additionally prevents cross-workspace reads of
  a guessed/leaked id. `scope_to_dataset` is NULL-tolerant (matches rows whose
  `dataset_id` is NULL but whose `dataset` STRING equals the requested one).
  Grant narrowing (module doc) closes the same IDOR across a GRANT boundary: a
  grant-admitted non-member could otherwise read any revision in the workspace
  by UUID, whatever her grant's ladder.
  """
  def get_revision(id, dataset, opts \\ []) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    # Guard the :binary_id cast: the revision `:id` is a raw path param
    # (GET /v1/data/revision/:dataset/:id, and restore_revision/4 delegates here),
    # so a non-UUID would raise Ecto.Query.CastError → an opaque 400. Malformed
    # id → not_found.
    case Repo.uuid_or_nil(id) do
      nil ->
        {:error, :not_found}

      uuid ->
        Revision
        |> where([r], r.id == ^uuid)
        |> scope_to_dataset(dataset, opts)
        |> scope_to_workspace_or_global(workspace_id, project_id)
        |> maybe_scope_to_grants(opts)
        |> Repo.one()
        |> owner_filtered(dataset, opts)
    end
  end

  @doc """
  Resolve a document `_rev` HASH to the revision that captured it.

  [rev-hash-has-no-read] The envelope publishes `"_rev" => doc.rev` on every
  document read, and acceptance criteria cite that hash to name the exact
  revision they sealed. Until `revisions.rev` existed there was no path —
  surfaced or un-surfaced — from the hash to the content it names: this table is
  keyed by its own UUID and `get_revision/3` rejects a non-UUID outright. A
  revision a seal cited was therefore neither live nor retrievable.

  Scoping is IDENTICAL to `get_revision/3` — the same dataset clause, the same
  workspace/project clause, the same grant narrowing — so this is a new KEY on
  the existing read, never a wider one. A `_rev` a caller may not read by UUID
  stays unreadable by hash.

  Takes the NEWEST match: `revisions.rev` is not unique (the same document rev
  can be snapshotted by more than one action, e.g. a provenance tap alongside
  the write), and the newest row is the one that describes the settled state.

  LIMIT: history written before the `rev` column existed carries a NULL `rev`
  and cannot be resolved this way — the hash was never recorded, so it cannot be
  recovered. Those rows stay readable by UUID exactly as before.

  A BPML push's rows (`Papers.PushRevision.actions/0`: before and after) are
  never the answer: every by-rev reader (the revision API by `_rev` and the
  "unchanged since ifRev" checks in `BlockOps` and `Mutations`) answers as it
  would without them. Listing, `get_revision/3` and restore read them as any
  revision.
  """
  def get_revision_by_rev(rev, dataset, opts \\ [])

  def get_revision_by_rev(rev, _dataset, _opts) when not is_binary(rev) or rev == "",
    do: {:error, :not_found}

  def get_revision_by_rev(rev, dataset, opts) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    Revision
    |> where([r], r.rev == ^rev)
    |> where([r], is_nil(r.action) or r.action not in ^PushRevision.actions())
    |> scope_to_dataset(dataset, opts)
    # WHY THIS ARM IS THE SAME ARM, not a new opening. `get_revision/3` (:103)
    # and `list_revisions/4` (:68) already apply these exact three clauses —
    # dataset, workspace-or-global, grants — verified line by line. This adds a
    # new KEY (the rev hash) to an existing read; it widens nothing.
    #
    # NARROWING ONLY THIS ARM WOULD CLOSE NOTHING. Its only caller is
    # `history_controller.ex:99`, which falls back here when the id is not a
    # UUID, passing the SAME `opts` it hands `get_revision/3` five lines above.
    # Fail-closing the hash path alone would make one controller answer one
    # request shape two ways depending on whether the caller typed a UUID or a
    # hash, while the UUID door stayed global — so anything made unreadable by
    # hash stays readable by id. The confidentiality boundary is set by
    # `get_revision/3`, not here.
    #
    # If the fail-open arm is wrong, it is wrong at all THREE call sites and at
    # the UUID door too. That is a reachability review of its own, filed as a
    # row rather than smuggled in behind the newest line.
    # global-read: same clauses as get_revision/3; a new key on an existing read, and its one caller shares opts with the UUID door
    |> scope_to_workspace_or_global(workspace_id, project_id)
    |> maybe_scope_to_grants(opts)
    |> order_by([r], desc: r.inserted_at)
    |> limit(1)
    |> Repo.one()
    |> owner_filtered(dataset, opts)
  end

  @doc """
  Document `id` as it was at its revision `rev` (Sanity's history API,
  `?revision=`): `{:ok, revision, created_at}` or `{:error, :not_found}`.

  Resolves through `get_revision_by_rev/3`, so its scope and owner rule hold.
  The revision must be of `id`'s own twin: a `drafts.` id answers only the
  draft's revisions (`status: "draft"`), a published id only the others.
  `created_at` is the twin's oldest revision.
  """
  def document_at_rev(id, rev, dataset, opts \\ []) when is_binary(id) do
    with {:ok, %Revision{} = r} <- get_revision_by_rev(rev, dataset, opts),
         true <- r.doc_id == Content.published_id(id) and draft_row?(r) == Content.draft?(id) do
      {:ok, r, created_at(id, r, dataset, opts)}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Document `id` as it was at `at` (Sanity's history API, `?time=`): the newest
  revision of `id`'s twin at or before `at`, as `{:ok, revision, created_at}`,
  or `{:error, :not_found}` when the twin had no revision by then or its newest
  one ended it (a delete; a discard or publish for a draft; an unpublish for a
  published document).

  A draft's revisions are the rows with `status: "draft"`, plus the `publish`
  that ends it; a published document's are the others, plus the `unpublish`
  that ends it. BPML push rows are skipped, as by `get_revision_by_rev/3`.
  """
  def document_at_time(id, %DateTime{} = at, dataset, opts \\ []) when is_binary(id) do
    id
    |> twin_revisions(dataset, opts)
    |> where([r], r.inserted_at <= ^at)
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> limit(1)
    |> Repo.one()
    |> present_in(Content.draft?(id))
    |> owner_filtered(dataset, opts)
    |> case do
      {:ok, r} -> {:ok, r, created_at(id, r, dataset, opts)}
      error -> error
    end
  end

  defp created_at(id, %Revision{inserted_at: at}, dataset, opts) do
    id
    |> twin_revisions(dataset, opts)
    |> where([r], r.inserted_at <= ^at)
    |> select([r], min(r.inserted_at))
    |> Repo.one()
  end

  defp twin_revisions(id, dataset, opts) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    Revision
    |> where([r], r.doc_id == ^Content.published_id(id))
    |> where([r], is_nil(r.action) or r.action not in ^PushRevision.actions())
    |> of_twin(Content.draft?(id))
    |> scope_to_dataset(dataset, opts)
    # global-read: same dataset, workspace and grant clauses as get_revision_by_rev/3; one document's history
    |> scope_to_workspace_or_global(workspace_id, project_id)
    |> maybe_scope_to_grants(opts)
  end

  defp of_twin(query, true),
    do: where(query, [r], r.status == "draft" or r.action == "publish")

  defp of_twin(query, false),
    do:
      where(
        query,
        [r],
        is_nil(r.status) or r.status != "draft" or r.action == "unpublish"
      )

  defp draft_row?(%Revision{status: status}), do: status == "draft"

  @draft_ends ~w(delete discardDraft publish)
  @published_ends ~w(delete unpublish)

  defp present_in(%Revision{action: action}, true) when action in @draft_ends, do: nil
  defp present_in(%Revision{action: action}, false) when action in @published_ends, do: nil
  defp present_in(rev, _draft?), do: rev

  # ── The owner rule on history (OWNER RULING 2026-10-03 #9) ─────────────────
  #
  # A revision carries no `owner_id`, so on an `owner_scoped` type its
  # visibility is its DOCUMENT's: a caller that may not read the document
  # (published or draft twin) under the same opts — the same `scope_to_owner`
  # decision every document read makes — gets no history and no revision, and
  # so cannot restore one either (`restore_revision/4` loads through
  # `get_revision/3`). Admins and service tokens see all, as on documents;
  # non-owner-scoped types are untouched (no extra read).
  defp owner_filtered(nil, _dataset, _opts), do: {:error, :not_found}

  defp owner_filtered(%Revision{} = rev, dataset, opts) do
    if owner_may_read?(rev.doc_id, rev.type, dataset, opts),
      do: {:ok, rev},
      else: {:error, :not_found}
  end

  defp owner_may_read?(doc_id, type, dataset, opts) do
    cond do
      sees_all_owners?(Keyword.get(opts, :caller_context)) -> true
      not Content.owner_scoped?(type, dataset, opts) -> true
      true -> document_readable?(doc_id, type, dataset, opts)
    end
  end

  defp sees_all_owners?(%Barkpark.Content.CallerContext{is_admin: true}), do: true

  defp sees_all_owners?(%Barkpark.Content.CallerContext{
         principal_type: :api_token,
         user_id: nil
       }),
       do: true

  defp sees_all_owners?(_ctx), do: false

  defp document_readable?(doc_id, type, dataset, opts) do
    published = Content.published_id(doc_id)

    Enum.any?([published, Content.draft_id(published)], fn id ->
      match?({:ok, _}, Content.get_document(id, type, dataset, opts))
    end)
  end

  @doc """
  Restore a document to a specific revision.

  Restore the saved content to the `drafts.`-prefixed row. Papers derive their
  title from that snapshot, even for an admin restore. An existing row keeps
  its current lifecycle. A new row starts as a draft. Publishing remains a
  separate action.

  `opts` is forwarded to `Barkpark.Content.upsert_document/4` so callers can
  supply lifecycle-hook context (`:source`, `:user_id`).

  A restore can name the state it was asked against (task-e89ff0279fb83fc6),
  and is refused when the document has moved on since, writing nothing:
  `{:error, {:rev_mismatch, %{expected, actual, id}}}` (412
  `precondition_failed`). The document's current state is its draft row, or its
  published row when it has no draft, or none when it has neither.

    * `opts[:if_rev]`: "I saw this rev", named like a `/v1` mutate patch's
      `ifRevisionID`. It must equal the current rev. On a match the
      upsert fences its UPDATE of the draft row on that rev as well.
    * `opts[:if_absent]` (`true`): "I saw no document". There must be no draft
      and no published row; `expected` is then `nil`. The write is then insert
      only (`Content.InsertOnly`), so a row born after this compare is refused
      the same way.

  With neither, nothing is compared. The HTTP door refuses a call that names
  both.

  Whoever has the document open outside the database is held meanwhile
  (`Content.DocumentHold`), so the restored version is not saved over. Edits
  waiting there are saved first and are then a version in the history. A call
  that names a rev is compared after that, so it is refused if there were any.
  """
  def restore_revision(revision_id, type, dataset, opts \\ []) do
    with {:ok, rev} <- restorable(revision_id, type, dataset, opts) do
      target = DocumentHold.document(type, rev.doc_id, dataset, opts)

      DocumentHold.run([target], :restore, fn ->
        with :ok <- assert_current_rev(rev.doc_id, type, dataset, opts),
             do: write_restored(rev, type, dataset, opts)
      end)
    end
  end

  defp write_restored(rev, type, dataset, opts) do
    # A writer can project the column into a preview or a seeded title block.
    rev = Content.Envelope.revision_source(rev, :restore)

    attrs = %{
      "doc_id" => Content.draft_id(rev.doc_id),
      "title" => rev.title,
      "content" => rev.content
    }

    InsertOnly.seam!(:restore_after_state_check)
    # It puts back what was stored: the link-href fence does not re-check
    # it (`LinkHrefFence`, task-b923a915151d2038 r2).
    opts = Keyword.put(opts, :restore_revision, true)
    opts = if type == "paper", do: paper_restore_floor(opts, rev, dataset), else: opts

    type
    |> Content.upsert_document(attrs, dataset, write_opts(opts))
    |> InsertOnly.conflict_on_duplicate()
  end

  # The draft may have been discarded or the document deleted. Include
  # saved revisions as well as the live row so restoring cannot recycle a token.
  defp paper_restore_floor(opts, rev, dataset) do
    highest =
      Revision
      |> where([r], r.doc_id == ^rev.doc_id and r.type == "paper")
      |> scope_to_dataset(dataset, opts)
      # Fail closed: a global (nil-workspace) revision reads only the
      # global layer, never every tenant's rows.
      |> scope_to_workspace(rev.workspace_id || :shared_only, rev.project_id)
      |> select(
        [r],
        fragment(
          "MAX(CASE WHEN (?->>'rev') ~ '^[0-9]+$' THEN (?->>'rev')::numeric END)",
          r.content,
          r.content
        )
      )
      |> Repo.one()

    current = current_row(rev.doc_id, "paper", dataset, opts)
    floor = if highest, do: Decimal.to_integer(highest) + 1, else: 1
    Keyword.put(opts, :paper_rev_floor, max(floor, Content.Papers.next_rev(current)))
  end

  @doc """
  `restore_revision/4`'s checks, writing nothing: `:ok` when that call would
  go on to write, else the same error. For a caller that must know before it
  gives up state of its own, as the sheet's restore gives up its live session
  (task-5b74471e6a2d6de8). It is the same compare, not a second one; the
  write still makes it again, so a write landing between the two is refused
  there.
  """
  def check_restore(revision_id, type, dataset, opts \\ []) do
    with {:ok, _rev} <- restorable(revision_id, type, dataset, opts), do: :ok
  end

  defp restorable(revision_id, type, dataset, opts) do
    with {:ok, rev} <- get_revision(revision_id, dataset, opts),
         :ok <- assert_revision_dataset(rev, dataset),
         :ok <- assert_revision_type(rev, type),
         :ok <- Writer.refuse_repeated_draft_prefix(rev.doc_id),
         :ok <- assert_current_rev(rev.doc_id, type, dataset, opts),
         do: {:ok, rev}
  end

  # `:if_absent` becomes an insert-only write, so a row born after the compare
  # above is refused by the writer too (`Content.InsertOnly`).
  defp write_opts(opts) do
    if Keyword.get(opts, :if_absent) == true,
      do: opts |> Keyword.delete(:if_absent) |> Keyword.put(:insert_only, true),
      else: opts
  end

  # Defence-in-depth on top of get_revision's dataset scoping: refuse to restore
  # a revision whose own `dataset` does not match the requested one, so a rev
  # from dataset A can never be re-upserted into dataset B within a workspace.
  defp assert_revision_dataset(%Revision{dataset: rev_dataset}, dataset)
       when rev_dataset == dataset,
       do: :ok

  defp assert_revision_dataset(_rev, _dataset), do: {:error, :not_found}

  # The state a restore was asked against (`:if_rev` or `:if_absent`) against
  # the document's current one. A delete removes the row, so a document deleted
  # since a named rev has moved on, and one made again since `:if_absent` has too.
  defp assert_current_rev(doc_id, type, dataset, opts) do
    case expected_state(opts) do
      :any -> :ok
      expected -> compare_state(expected, current_row(doc_id, type, dataset, opts), doc_id)
    end
  end

  defp expected_state(opts) do
    case {Keyword.get(opts, :if_rev), Keyword.get(opts, :if_absent)} do
      {rev, _} when is_binary(rev) and rev != "" -> rev
      {_, true} -> nil
      _ -> :any
    end
  end

  defp current_row(doc_id, type, dataset, opts) do
    published = Content.published_id(doc_id)

    Enum.find_value([Content.draft_id(published), published], fn id ->
      case Content.get_document(id, type, dataset, opts) do
        {:ok, doc} -> doc
        _ -> nil
      end
    end)
  end

  defp compare_state(nil, nil, _doc_id), do: :ok
  defp compare_state(expected, %{rev: expected}, _doc_id) when is_binary(expected), do: :ok

  defp compare_state(expected, %{rev: actual, doc_id: id}, _doc_id),
    do: {:error, {:rev_mismatch, %{expected: expected, actual: actual, id: id}}}

  defp compare_state(expected, nil, doc_id),
    do:
      {:error,
       {:rev_mismatch, %{expected: expected, actual: nil, id: Content.published_id(doc_id)}}}

  # The restore writes `drafts.<rev.doc_id>` under the CALLER's `type`. A
  # revision of one type restored under another created or overwrote a draft
  # of the wrong type with that snapshot's content, skipping the type's own
  # create path (task-1f6aff0371027b5c). Studio already refuses this
  # (`revision_of_open_doc?`); the REST door now does too.
  defp assert_revision_type(%Revision{type: rev_type}, type) when rev_type == type, do: :ok
  defp assert_revision_type(_rev, _type), do: {:error, :not_found}
end
