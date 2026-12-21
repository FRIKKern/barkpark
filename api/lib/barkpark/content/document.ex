defmodule Barkpark.Content.Document do
  @moduledoc """
  The Ecto schema for the `documents` table — the single physical home for every
  content type in Barkpark (posts, papers, tasks, sheets, …), discriminated by
  the `type` field. Carries tenant scope (workspace / project / dataset), the
  draft/published `status`, the freeform `content` map, and a content `rev`. Row
  identity is `(doc_id, type, dataset_id)`. `search_vector` and `task_edges` are
  virtual (never persisted) — the latter hydrated for the Tasks edge projector.
  """
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content.Envelope
  alias Barkpark.Content.Papers.ReaderTitle

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "documents" do
    field :doc_id, :string
    field :type, :string
    field :plugin_managed, :boolean, default: false
    field :dataset, :string, default: "production"
    field :title, :string
    field :status, :string, default: "draft"
    field :content, :map, default: %{}
    field :rev, :string

    # Server-owned revision metadata. Never cast it from attributes.
    field :field_revs, :map, default: %{}
    field :paper_title_attestation, :string, read_after_writes: true

    # DB-GENERATED STORED scalars mirrored out of `content` for the search path
    # (search-latency slice b, migration 20260718090000). Reading these narrow
    # text columns avoids detoasting the ~88KB `content` jsonb per candidate row
    # in the slug-ILIKE match arm + the author/category facet GROUP BYs. They are
    # `GENERATED ALWAYS AS (...) STORED` in Postgres — write-only-by-the-DB — so
    # they are intentionally ABSENT from `changeset/2`'s cast list; the write path
    # never sets them, and any attempt would be rejected by Postgres. Loaded on
    # every read; populated for existing rows by the migration's table rewrite.
    field :slug_text, :string, read_after_writes: true
    field :author_text, :string, read_after_writes: true
    field :category_text, :string, read_after_writes: true

    # DB-GENERATED STORED jsonb mirroring the doc's `content.tags` array for the
    # ranking ORDER BY's weighted-tag boost (search-latency slice d, migration
    # 20260718100000). It is the VERBATIM `CASE WHEN jsonb_typeof(content->'tags')
    # = 'array' THEN content->'tags' ELSE '[]'::jsonb END` the boost subquery used
    # to evaluate inline — materializing it lets the per-candidate boost read a
    # KB-sized array instead of DETOASTing the ~8.5KB–88KB `content` per matched
    # row (prod: 2,126 → 0 SubPlan buffers, 47 → 1.6 ms).
    #
    # `virtual: true` — like `search_vector` (also GENERATED STORED), it is a real
    # DB column that Ecto NEVER SELECTs into the struct: it is read ONLY through
    # the ORDER BY `fragment("?.tags_meta", d)`. So it ships zero payload bytes and
    # cannot trip the struct-equality parity that forced `read_after_writes` on the
    # scalar facet columns above.
    field :tags_meta, :any, virtual: true

    # Row/ownership ACL (Phase 4, core-auth). The user who owns this row on an
    # `owner_scoped: true` type. NULL = unowned (visible to everyone). Stamped on
    # the write path ONLY for owner_scoped types from the acting user's id; a
    # non-owner_scoped write leaves it NULL, so the ownership filter is a no-op
    # there. Read enforcement lives in `Barkpark.Content.Scope.scope_to_owner/2`.
    field :owner_id, :binary_id

    # SCOPE-RESOLUTION PROVENANCE (task-b389fe352e013dce). Which arm of
    # `Content.WriteScope.resolve_write_scope_with_source/1` produced the
    # `workspace_id` on this row — "explicit" | "inferred" | "instance_wide" |
    # "default_fallback" | "inherited". Stamped on every write by
    # `WriteScope.put_scope_attrs/2`, from SERVER-resolved opts; it is in that
    # module's `@client_scope_keys` drop list, so a caller can never assert its
    # own provenance.
    #
    # It describes the workspace_id BESIDE it, not the row's birth: both are
    # re-stamped by the same write, so the pair is always coherent. NULL means
    # the row predates migration 20260923120000 and is permanently UNMEASURED —
    # never fold those rows into either side of a count.
    field :scope_source, :string

    field :search_vector, :any, virtual: true

    # Carries a task doc's hydrated `task_edges` rows (resolved PK→doc_id) so
    # the PURE `Barkpark.Plugins.Tasks.extract_edges/2` callback can project the
    # authoritative dependency graph WITHOUT a DB call. Populated only by
    # `Barkpark.Plugins.Tasks.hydrate_edges/1` in the EdgeProjector worker;
    # never persisted. See that module's docstring for the purity rationale.
    field :task_edges, :any, virtual: true

    # The values the save wrote over (task-2f3af2d2f7f56811): the top-level
    # fields a caller named (`Forms.upsert_draft/6`'s `:saved_over`), as the
    # row the save merged onto held them, read under the document's lock.
    # Set only on the document that save returns; never persisted.
    field :saved_over, :any, virtual: true

    # The `mutation_events` id of the save that returned this document
    # (`Broadcast.tap_broadcast/8`): its place in commit order, which the
    # Studio compares with another editor's frame (task-52abb7dd314336e1).
    # Set only on a write's result; nil on a read. Never persisted.
    field :event_id, :integer, virtual: true

    belongs_to :workspace, Barkpark.Tenancy.Workspace, type: :binary_id
    belongs_to :project, Barkpark.Tenancy.Project, type: :binary_id
    belongs_to :current_revision, Barkpark.Content.Revision, type: :binary_id
    belongs_to :released_revision, Barkpark.Content.Revision, type: :binary_id

    # W2 additive seam. Association is `:dataset_entity` because the legacy
    # `dataset` STRING field still owns the `:dataset` name (dual presence).
    belongs_to :dataset_entity, Barkpark.Tenancy.Dataset,
      foreign_key: :dataset_id,
      type: :binary_id

    timestamps(type: :utc_datetime_usec)
  end

  # The lifecycle vocabulary shared by the row changeset and the legacy flat envelope.
  @statuses ~w(draft published archived active planning completed)

  def statuses, do: @statuses

  # The closed vocabulary for `scope_source`. Exposed as a function because the
  # provenance test and any future counting query need the SAME list — a
  # duplicated literal would drift the moment a sixth arm is added.
  @scope_sources ~w(explicit inferred instance_wide default_fallback inherited)

  def scope_sources, do: @scope_sources

  def changeset(document, attrs, forked_from \\ nil) do
    # Projection can add fields after input parsing, and publish copies stored content.
    attrs = Envelope.drop_reserved_from_content(attrs)

    document
    |> cast(attrs, [
      :doc_id,
      :type,
      :dataset,
      :title,
      :status,
      :content,
      :rev,
      :workspace_id,
      :project_id,
      :dataset_id,
      :owner_id,
      :scope_source
    ])
    |> validate_required([:doc_id, :type])
    # varchar(255) COLUMNS NEED A CHANGESET LENGTH GATE, OR POSTGRES ANSWERS 500.
    # `doc_id`, `type`, `dataset` and `title` are all Ecto `:string` in migration
    # 20260412090737_create_initial_tables — i.e. `character varying(255)`. With
    # no `validate_length/3` a longer value reaches the insert and Postgres
    # raises `Postgrex.Error ERROR 22001 (string_data_right_truncation)`, which
    # the API returns as HTTP 500. The write is handled correctly (the
    # transaction rolls back and nothing persists); the CLASSIFICATION is the
    # defect. A 500 tells the caller to retry, which fails identically forever,
    # and it books a client mistake against the server's error rate.
    #
    # All four are caller-supplied on the public write path: `_id` → doc_id,
    # `_type` → type, the `:dataset` path segment, and `title`. `status` needs no
    # length gate — `validate_inclusion` below already bounds it to six words —
    # and `rev` is server-generated (32 hex chars).
    #
    # RED vs GREEN: document_varchar_length_test.exs drops each gate in turn and
    # watches the matching arm red, and pins the raw-struct insert that PROVES
    # the column limit is 255 and that an unguarded value raises rather than
    # returning a changeset.
    |> validate_length(:doc_id, max: 255)
    |> validate_length(:type, max: 255)
    |> validate_length(:dataset, max: 255)
    |> validate_length(:title, max: 255)
    # Per-document size cap (owner ruling #39): every write door goes through
    # this changeset, so one check bounds the copies history and events keep.
    |> Barkpark.Content.DocumentSize.validate()
    # Postgres stores no NUL: one is a 422 naming the field, not a 500.
    |> Barkpark.Content.NulByte.validate()
    |> validate_inclusion(:status, @statuses)
    # `scope_source` is a CLOSED vocabulary (task-b389fe352e013dce). The write
    # path only ever produces these five literals, and the column exists to be
    # GROUPed BY — a sixth value arriving from anywhere would silently split a
    # bucket. nil is allowed (and is what every pre-migration row carries);
    # validate_inclusion only runs on a present change.
    |> validate_inclusion(:scope_source, @scope_sources)
    # W2 uniqueness flip: the row's identity leaf is now (doc_id, type,
    # dataset_id). The `dataset` STRING constraint is dropped at the DB level
    # (see migration 20260527134000); naming the flipped index here keeps the
    # changeset error mapped to the right constraint.
    |> unique_constraint([:doc_id, :type, :dataset_id],
      name: :documents_doc_id_type_dataset_id_index
    )
    # FK-abort containment (Felix W17). `workspace_id`, `project_id`, and
    # `dataset_id` are real Postgres foreign keys to
    # `:workspaces` / `:projects` / `:datasets`, with Ecto-default constraint
    # names `documents_<col>_fkey`. The COLUMNS arrived in migrations
    # 20260527110100_add_tenancy_columns and 20260527131000_add_dataset_id_columns;
    # their CURRENT delete action was set later, by
    # 20260527160000_cascade_content_on_scope_delete, to `on_delete: :delete_all`
    # (SQL `ON DELETE CASCADE`) — and nothing after it re-flips these twelve
    # content-table scope FKs, so CASCADE is what ships.
    #
    # WHAT THAT MEANS FOR A READER: deleting a workspace / project / dataset
    # DELETES this row. It does not survive with a NULLed scope column, so a
    # scope delete can never manufacture a `documents` row carrying
    # `workspace_id IS NULL` beside a non-NULL `project_id` — the writer cannot
    # produce that pair either (`Content.WriteScope.resolve_write_scope/1`;
    # task-3e3367eba8695cec). The sibling content tables (revisions,
    # media_files, schema_definitions) were flipped by the same migration; see
    # `Content.Revisions`' retention note for the same fact stated from the
    # history side.
    #
    # `owner_id` is NOT this class — it is a plain
    # `:binary_id` column with no `references()` (migration
    # 20260629150300_add_owner_id_to_documents) — so it earns no constraint.
    #
    # WHO RAISES: both public write routes — POST /v1/data/mutate/:dataset
    # (MutateController) and POST /api/documents/:type (LegacyController) — flow
    # through `Content.Writer.upsert_document`/`create_document`, which build this
    # changeset and call the NON-BANG `Repo.insert()`. On a concurrently-deleted
    # scope (an admin deletes the workspace/project/dataset between write-token
    # scope resolution and the insert — a TOCTOU race; per D87 a DB-resolved id
    # gone stale counts like raw input) the insert raises a raw
    # `Ecto.ConstraintError` (a 500) instead of returning `{:error, changeset}`.
    #
    # RED vs GREEN: without these calls a bad/stale scope ref RAISES out of the
    # writer (500); with them Ecto translates the Postgres rejection into
    # `{:error, %Ecto.Changeset{}}` carrying `{"does not exist", _}` on the col.
    |> foreign_key_constraint(:workspace_id)
    |> foreign_key_constraint(:project_id)
    |> foreign_key_constraint(:dataset_id)
    |> stamp_fields(forked_from || document)
  end

  # All Writer paths (including fenced update_all) and lifecycle copies persist
  # these changes with the row. Compare the final projection, so a nested patch
  # stamps its parent, a no-op keeps its stamp and removed keys disappear.
  defp stamp_fields(%{valid?: true, changes: %{rev: rev}} = changeset, base)
       when is_binary(rev) do
    stamps = field_revs(base, rev, get_field(changeset, :content), get_field(changeset, :title))

    changeset
    |> put_change(:field_revs, stamps)
    |> attest_paper_title()
  end

  defp stamp_fields(changeset, _base), do: changeset

  @doc "Check the final stored Paper fields after assigning the new revision."
  def attest_paper_title(changeset) do
    proof =
      ReaderTitle.attestation(
        get_field(changeset, :type),
        get_field(changeset, :doc_id),
        get_field(changeset, :rev),
        get_field(changeset, :title),
        get_field(changeset, :content)
      )

    put_change(changeset, :paper_title_attestation, proof)
  end

  @doc """
  Add field revisions to a raw document update under its existing lock or rev fence.
  Merge only changed and previously unstamped keys, dropping any removed fields.
  """
  def stamp_update(query, base, rev, content),
    do: stamp_update(query, base, rev, content, base.title)

  def stamp_update(query, base, rev, content, title) do
    proof = ReaderTitle.attestation(base.type, base.doc_id, rev, title, content)
    stamps = field_revs(base, rev, content, title)
    changed = Map.reject(stamps, fn {key, stamp} -> base.field_revs[key] == stamp end)
    removed = Map.keys(base.field_revs) |> Enum.reject(&Map.has_key?(stamps, &1))

    from d in query,
      update: [
        set: [
          paper_title_attestation: ^proof,
          field_revs:
            fragment(
              "(? || ?) - ?::text[]",
              d.field_revs,
              type(^changed, :map),
              type(^removed, {:array, :string})
            )
        ]
      ]
  end

  defp field_revs(base, rev, content, title) do
    previous = fields(base.content, base.title)

    Map.new(fields(content, title), fn {key, value} ->
      stamp =
        case Map.fetch(previous, key) do
          # Rows written before field tracking have only a document revision.
          {:ok, ^value} -> base.field_revs[key] || base.rev || rev
          _ -> rev
        end

      {key, stamp}
    end)
  end

  defp fields(content, title) do
    fields = content || %{}

    if is_nil(title),
      do: fields,
      else: Map.put(fields, "title", Envelope.emitted_title(title, fields))
  end
end
