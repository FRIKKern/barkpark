defmodule Barkpark.Content.Schema do
  @moduledoc """
  Schema-definition reads, writes, and SDK serialization.

  Owns the `SchemaDefinition` CRUD surface (`list_schemas`, `get_schema`,
  `upsert_schema`, `delete_schema`), the public-visibility / CORS gates
  (`schema_public?`, `allowed_origins_for_dataset`), the deterministic schema
  hashes (`schema_hash_for_*`), the SDK envelope serializers
  (`serialize_schema_for_sdk`, `list_schemas_for_sdk`), the dataset catalog
  (`list_datasets`, `default_dataset`), and `resolve_expectation`.

  Extracted from `Barkpark.Content`, which keeps a thin delegating facade so
  every external caller (SchemaController, Bootstrap, SDK serialization,
  capabilities) is unchanged.

  Dataset scope mirrors `Barkpark.Content`'s private `scope_schema_to_dataset/3`
  / `scope_to_dataset/3` (concern K, not yet relocated): resolved via the
  still-on-facade public `Content.resolve_read_dataset_id/2`, then the
  NULL-tolerant legacy-string OR. Write-scope stamping (`upsert_schema`) and the
  Default-project fallback (`list_datasets/0`) call the still-on-facade
  `Content.put_scope_attrs/2` / `Content.read_default_project_id/1`. Workspace
  scope rides the shared `Barkpark.Content.Scope.scope_to_workspace_or_global/3`.
  """

  import Ecto.Query
  require Logger

  alias Barkpark.Repo
  alias Barkpark.Content
  alias Barkpark.Content.{Document, SchemaDefinition}

  import Barkpark.Content.Scope,
    only: [
      scope_to_workspace_or_global: 3,
      scope_to_workspace_including_global: 3,
      maybe_scope_schemas_to_grants: 2
    ]

  def default_dataset, do: "production"

  @doc """
  Return the dataset slugs OWNED by a project, sorted alphabetically.
  Always includes `"production"` so a brand-new project still has something to
  show.

  Datasets are project-owned (the `dataset` STRING is unique only *within* a
  project), so this scopes to a project rather than listing globally. The arity
  resolves to:

    * `list_datasets(project_id)` — the slugs of that project's datasets.
    * `list_datasets/0` — defaults to the seeded Default project (the legacy
      flat-route landing where no workspace/project is in scope). Degrades to a
      bare `"production"` when no Default project exists (fresh sandbox).

  Reads the `dataset` STRING mirror (filtered by `project_id`) rather than the
  Tenancy `datasets` table so pre-`get_or_create_dataset` fixtures still list.
  """
  def list_datasets(project_id \\ :default)

  def list_datasets(:default), do: list_datasets(Content.read_default_project_id())

  def list_datasets(nil), do: ["production"]

  def list_datasets(project_id) when is_binary(project_id) do
    from_schemas =
      from(s in SchemaDefinition,
        where: s.project_id == ^project_id,
        select: s.dataset,
        distinct: true
      )
      |> Repo.all()

    from_docs =
      from(d in Document,
        where: d.project_id == ^project_id,
        select: d.dataset,
        distinct: true
      )
      |> Repo.all()

    (from_schemas ++ from_docs ++ ["production"])
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  def list_schemas(dataset, opts \\ []) do
    # Memoized per request / per Studio callback, like `get_schema_raw/3`: one
    # connected desk callback built the SAME catalog twice (`Structure`'s
    # `scope_plugin_nodes/4`, once per attributed plugin). Keyed on the WHOLE opts — the
    # catalog reads scope, dataset pin and grant narrowing out of them — so two
    # calls share a result only when they would have run the same query. The
    # newest 4 catalogs; every schema write in this module resets the memo.
    Barkpark.Content.WriteScope.request_memo(
      opts,
      {:list_schemas, dataset, Keyword.delete(opts, :memoize)},
      # Across requests the catalog is kept per schema version
      # (task-cca3c6d48e57097e): see `SchemaCatalogCache` for the version,
      # the key and the reads it never keeps.
      fn ->
        Barkpark.Content.SchemaCatalogCache.fetch(dataset, opts, fn ->
          do_list_schemas(dataset, opts)
        end)
      end,
      4
    )
  end

  defp do_list_schemas(dataset, opts),
    do: dataset |> list_stored_schemas(opts) |> inline_catalog(dataset, opts)

  @doc """
  The dataset's schema rows as stored: the query `list_schemas/2` runs (same
  dataset and workspace scope, same grant narrowing), before named object
  types are inlined into the fields. Not cached.
  """
  def list_stored_schemas(dataset, opts) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    scope_fun = workspace_scope_fun(opts)

    SchemaDefinition
    |> scope_schema_to_dataset(dataset, opts)
    |> scope_fun.(workspace_id, project_id)
    # Grant narrowing (task-8f8a3a2e05146984). A NO-OP unless `opts[:grant_scoped]`
    # is set — only `ResolveWorkspace` / `AssignGrantScope` / `LiveScope` set it,
    # and only when they admit a grant-only caller, so a member's / token's /
    # anonymous catalog read is byte-identical. For a grantee it clamps the
    # catalog to the `type` rung of its covering grants, which is what stops the
    # Studio desk naming a content type outside the grant. See
    # `Content.Scope.maybe_scope_schemas_to_grants/2` for the full rung map.
    |> maybe_scope_schemas_to_grants(opts)
    # dataset_id-bearing rows before legacy nil-dataset_id fixtures, then dedup
    # by name — one catalog entry per type even on a backfill/fixture overlap.
    |> order_by([s], asc: s.name, asc_nulls_last: s.dataset_id)
    |> Repo.all()
    |> Enum.uniq_by(& &1.name)
  end

  # THE ARITY IS THE TENANT FENCE (task-be3b3aa6da5df3a2, instance 1). `opts`
  # defaults to `[]`, so a 2-arity call compiles and returns a schema — with
  # `workspace_id` nil the query below runs `scope_to_workspace_or_global(nil,
  # nil)` (the query untouched) and then `order_by(asc_nulls_last: dataset_id)
  # |> limit(1)`, so on a SAME-NAMED type it can hand back ANOTHER workspace's
  # `%SchemaDefinition{}` — field set, visibility flags, list_preview,
  # desk_groups — and this tenant's document is then rendered through it. Every
  # `barkpark_web` caller passes scope (`schema_controller` via
  # `scope_opts(conn)`); a new one must too. The redaction path has its OWN
  # chokepoint with a nil-workspace-only fallback: `get_schema_for_redaction/3`.
  # @canonical capability:schema-resolution-tenant-scoped aka:get_schema,schema definition lookup,type schema doc:docs/contracts/tenancy.md
  def get_schema(name, dataset, opts \\ []) do
    # The INLINED schema is memoized beside the stored row: inlining resolves
    # each named object type through up to three scope rungs, and a write path
    # asks for the same type several times per document (validation, title
    # derivation, encryption, publish). Same key shape and lifetime as
    # `get_schema_raw/3`; every schema write resets both.
    Barkpark.Content.WriteScope.request_memo(
      opts,
      {:get_schema, name, dataset, Keyword.fetch(opts, :workspace_id),
       Keyword.fetch(opts, :project_id)},
      fn ->
        case get_schema_raw(name, dataset, opts) do
          {:ok, schema} -> {:ok, inline_named_types(schema, dataset, opts)}
          other -> other
        end
      end,
      8
    )
  end

  @doc false
  # The STORED row, no named-type inlining — the read every WRITE path must use
  # as its changeset base (an inlined base would persist the expansion on the
  # next partial update) and the read the inliner itself resolves object types
  # through. Readers use `get_schema/3`.
  def get_schema_raw(name, dataset, opts \\ []) do
    # Memoized per request / per Studio callback (task-43754c756edf2af6): one
    # `GET /v1/data/query` asked for the same row FOUR times (auth, redaction,
    # owner scope, count). Every schema write in this module resets the memo in
    # the writing process — see `WriteScope.request_memo/3` for its lifetime.
    Barkpark.Content.WriteScope.request_memo(
      opts,
      # keyed on exactly what the lookup reads: the scope keys, PRESENCE
      # included (`resolve_read_dataset_id/2` treats a pinned-but-nil
      # workspace differently from an absent one); list opts riding along
      # (limit, perspective, caller context) do not change the row
      {:get_schema_raw, name, dataset, Keyword.fetch(opts, :workspace_id),
       Keyword.fetch(opts, :project_id)},
      fn -> do_get_schema_raw(name, dataset, opts) |> shared_fallback(name, dataset, opts) end,
      # the newest 8 rows: a request repeats ONE type; a corpus fold walks all
      8
    )
  end

  # THE SHARED LAYER UNDER EVERY WORKSPACE (task-be5eaec4a5b9e524, ruling A).
  # Plugin schemas are installed once as GLOBAL rows (`workspace_id IS NULL`,
  # `Plugins.Bootstrap`), so a workspace that owns no row of a type reads the
  # shared one. A tenant's own row of the same name is found by the scoped read
  # above and wins. The retry pins `:shared_only`, which filters to
  # `workspace_id IS NULL` — dropping the scope keys instead would read the
  # Default dataset slot and hand back Default's row first.
  #
  # Reads only. `upsert_schema/3`, `validate_schema/3` and `delete_schema/3`
  # stay on the strict `do_get_schema_raw/3`, so a tenant's write never updates
  # or deletes the shared row.
  defp shared_fallback({:error, :not_found}, name, dataset, opts) do
    case Keyword.get(opts, :workspace_id) do
      ws when is_binary(ws) ->
        shared = opts |> Keyword.delete(:project_id) |> Keyword.put(:workspace_id, :shared_only)
        do_get_schema_raw(name, dataset, shared)

      _ ->
        {:error, :not_found}
    end
  end

  defp shared_fallback(found, _name, _dataset, _opts), do: found

  defp do_get_schema_raw(name, dataset, opts) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    SchemaDefinition
    |> where([s], s.name == ^name)
    |> scope_schema_to_dataset(dataset, opts)
    |> scope_to_workspace_or_global(workspace_id, project_id)
    # A backfilled row (dataset_id set) and a legacy nil-dataset_id fixture of
    # the same name can both match the dataset-OR-string scope. Prefer the
    # backfilled (dataset_id-bearing) row and take exactly one — deterministic.
    |> order_by([s], asc_nulls_last: s.dataset_id)
    |> limit(1)
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      schema -> {:ok, schema}
    end
  end

  @doc """
  Resolve a type's `%SchemaDefinition{}` FOR FIELD-VISIBILITY REDACTION — the
  tenant-scoped lookup with the GLOBAL-schema fallback.

  THE ONE chokepoint every Envelope render/redact site resolves its schema
  through. `get_schema/3` with a binary `:workspace_id` now falls back to the
  shared `workspace_id IS NULL` row itself (`shared_fallback/4`), so the retry
  below mostly re-reads what the first call found; it stays because it also
  covers a project-pinned read with no workspace key. `Barkpark.Content.Envelope` is fail-OPEN on a nil schema
  (an undeclared field is public, for legacy parity), so a single scoped lookup
  that misses renders every `private` / `owner_only` / `readable_by` field of
  that type to whoever is reading. The retry — the same lookup with the tenant
  keys DROPPED — recovers the global row so the declared visibility still binds.

  TENANCY GUARD (LOAD-BEARING): the stripped-scope query reads cross-tenant rows,
  so the fallback is accepted ONLY when its `workspace_id` is nil — the genuinely
  global schema. Any non-nil `workspace_id` would substitute a FOREIGN tenant's
  same-named schema, turning a redaction fix into a cross-tenant schema leak (and,
  on the write-through paths, gating this tenant's edits on another's visibility).

  Returns `{:ok, schema}` or `:error` — `:error` (not `{:error, :not_found}`)
  precisely so a caller cannot mistake it for a bare `get_schema/3` result.

  A caller that wants the raw tenant-scoped read (schema CRUD, the schema
  endpoint, reference detection — anything that is not feeding a redaction
  boundary) still calls `get_schema/3` directly.
  """
  @spec get_schema_for_redaction(String.t(), String.t() | nil, keyword()) ::
          {:ok, SchemaDefinition.t()} | :error
  # @canonical capability:schema-resolution-for-redaction aka:get_schema fallback,global schema fallback doc:docs/cards/search-media.md
  def get_schema_for_redaction(name, dataset, opts \\ []) do
    case get_schema(name, dataset, opts) do
      {:ok, schema} ->
        {:ok, schema}

      _ ->
        case get_schema(name, dataset, Keyword.drop(opts, [:workspace_id, :project_id])) do
          {:ok, %SchemaDefinition{workspace_id: nil} = schema} -> {:ok, schema}
          _ -> :error
        end
    end
  end

  @doc """
  Resolve a type's `%SchemaDefinition{}` the way every tenant-facing SURFACE
  must — a three-rung ladder, first hit wins:

    1. the caller's exact scope (workspace + project, when a project is given);
    2. the caller's WORKSPACE, any project — the desk catalogue's own rule
       (`Scope.scope_to_workspace_including_global/3` deliberately does not
       narrow by project: a workspace's content types span its projects);
    3. the shared global layer (`workspace_id IS NULL`).

  Returns `{:ok, schema}` or `:error`. Rows owned by OTHER workspaces are never
  reached — that is the leak the old unscoped read carried.

  `get_schema_for_redaction/3` deliberately keeps its own two-step (exact scope,
  then global) and does NOT ride this ladder: redaction is a security
  chokepoint, and widening it to a workspace-wide rung changed which schema
  redacted an expanded reference in the content suite. Studio NAVIGATION may
  widen to the workspace; a REDACTION boundary may not.

  Gyldendal field report #34, the TOKEN arm (2026-09-04): the Studio pane walk
  read the DOCUMENT with the socket's scope but looked the SCHEMA up with
  `get_schema/2` — no scope at all. Without a workspace, the dataset string
  `"production"` resolves to the seeded Default workspace's dataset id, so a
  schema registered in any OTHER workspace's `production` answered
  `{:error, :not_found}`, the editor branch (`doc && schema`) produced nil, and
  the shell reported a document that demonstrably exists as "does not exist".
  Every unscoped `get_schema/2` on a request-driven path is that bug waiting
  to happen; this is the resolver those paths call instead.
  """
  @spec resolve_schema(String.t(), String.t(), keyword()) :: {:ok, SchemaDefinition.t()} | :error
  def resolve_schema(name, dataset, opts \\ []) do
    if Keyword.has_key?(opts, :workspace_id) do
      resolve_schema_scoped(name, dataset, opts)
    else
      # NO tenant scope at all — an internal / unscoped caller (a pane build
      # outside a workspace mount, a mix task, a test). This is the explicit
      # global read `get_schema/2` always was: the "global rung admits only a
      # shared row" rule below exists to stop a SCOPED caller reaching another
      # tenant's schema, and has no caller to protect here. Without this arm an
      # unscoped read of a tenant-owned schema answered :error — the pane then
      # lost its desk groups and orderings (found by E3.1's own test).
      case get_schema(name, dataset, opts) do
        {:ok, schema} -> {:ok, schema}
        _ -> :error
      end
    end
  end

  defp resolve_schema_scoped(name, dataset, opts) do
    workspace_only = Keyword.delete(opts, :project_id)
    global = Keyword.drop(opts, [:workspace_id, :project_id])

    rungs =
      [opts, workspace_only, global]
      |> Enum.uniq()

    Enum.reduce_while(rungs, :error, fn rung, acc ->
      case get_schema(name, dataset, rung) do
        # A shared row is admissible from any rung.
        {:ok, %SchemaDefinition{workspace_id: nil} = schema} -> {:halt, {:ok, schema}}
        # A tenant-owned row is admissible only from a tenant-scoped rung — the
        # global rung must never hand back another workspace's schema.
        {:ok, schema} when rung != global -> {:halt, {:ok, schema}}
        _ -> {:cont, acc}
      end
    end)
  end

  @doc """
  Resolve the full Expectation for a schema definition.

  An Expectation is the schema PLUS its SOFT `layout` (ordered field-refs +
  free-content region markers) and `prefill` (create-time scaffold). Explicit
  stored `layout`/`prefill` columns win when non-empty; otherwise a field-order
  default is derived (`SchemaDefinition.default_layout/1` + `default_prefill/1`)
  so nothing has to migrate. The layout is metadata, never a constraint — a
  document with missing or reordered fields is always valid.

  Returns `%{layout: [map()], prefill: map()}`.
  """
  @spec resolve_expectation(SchemaDefinition.t()) :: %{layout: [map()], prefill: map()}
  def resolve_expectation(%SchemaDefinition{} = schema) do
    SchemaDefinition.resolve_expectation(schema)
  end

  def upsert_schema(attrs, dataset, opts \\ []) do
    name = Map.get(attrs, "name") || Map.get(attrs, :name)

    # Fail-closed scope stamp (felix-w26): a refused dataset resolution errors
    # out of the with (SchemaController's action_fallback funnels it through
    # Errors.to_envelope) instead of silently stamping dataset_id=NULL.
    with {:ok, attrs} <-
           attrs
           |> Map.put("dataset", dataset)
           |> Content.put_scope_attrs(opts) do
      # ONE LOCK ORDER: the audit chain BEFORE the schema row, as
      # `Tenancy.create_dataset/2` does for the dataset row. A schema write
      # used to take its row (an insert's uncommitted unique key, an update's
      # row lock) with no chain lock, and its caller emitted afterwards
      # (row → audit), while a writer that already held audit(ws) — a dataset
      # creation, a publish, any earlier emit in its transaction — upserted the
      # same name (audit → row). Each waited on the other: 40P01 on the
      # Default's chain lock in unrelated async tests (#36749, #36595). Taken
      # unconditionally for the reason `create_dataset/2` gives: the sandbox
      # answers `in_transaction?` false while the row IS held to test end.
      # Re-entrant, and released at once outside a transaction.
      :ok = Barkpark.Audit.lock_chain!(attrs["workspace_id"])

      # FRESH, never the request memo: a write decides insert-vs-update on the
      # row as it is now (task-43754c756edf2af6).
      case name && do_get_schema_raw(name, dataset, opts) do
        {:ok, existing} ->
          if owned_by_other_workspace?(existing, attrs) do
            insert_or_converge(attrs, dataset, opts)
          else
            update_schema(existing, attrs, dataset, opts)
          end

        _ ->
          insert_or_converge(attrs, dataset, opts)
      end
      |> kick_search_refresh()
    end
  end

  # A write on a large type leaves its search refresh to a worker
  # (`Barkpark.Search.SearchRefresh`); queue it now rather than at the next
  # cron minute.
  defp kick_search_refresh({:ok, _} = result) do
    Barkpark.Search.SearchRefresh.kick()
    result
  end

  defp kick_search_refresh(result), do: result

  defp update_schema(existing, attrs, dataset, opts) do
    existing
    |> SchemaDefinition.changeset(attrs)
    |> check_named_types(dataset, opts)
    |> Repo.update()
    |> reset_read_memo()
  end

  # task-3748d052b83a9a2e — two first upserts of one name raced the read above:
  # both saw no row, both inserted, and the loser answered 422 "name has already
  # been taken" (58 of 60 in a real two-process race). `on_conflict: :nothing`
  # with no target skips ANY unique violation — the schema has three unique
  # indexes, two of them partial on a NULL dataset_id, so no single conflict
  # target covers them — and, unlike a raised violation, it never aborts a
  # surrounding transaction. A skipped insert still returns `{:ok, struct}`
  # carrying the id Ecto generated, so the row is re-read (the reload rule
  # `Tenancy.create_dataset/2` uses): another id means the concurrent writer's
  # row won, and this write lands on it as an update, so both writers converge
  # on one row and the later write's fields. Never onto a row another
  # workspace owns: that case keeps today's insert verdict.
  defp taken(changeset) do
    reset_read_memo(
      {:error,
       Ecto.Changeset.add_error(changeset, :name, "has already been taken",
         constraint: :unique,
         constraint_name: "schema_definitions_name_dataset_id_index"
       )}
    )
  end

  @doc false
  # Public only so a test can drive the losing racer's path (the row exists,
  # the read before it did not see it) without a real second process.
  def insert_or_converge(attrs, dataset, opts) do
    changeset =
      %SchemaDefinition{}
      |> SchemaDefinition.changeset(attrs)
      |> check_named_types(dataset, opts)

    with {:ok, %SchemaDefinition{id: id} = inserted} <-
           Repo.insert(changeset, on_conflict: :nothing) do
      name = Ecto.Changeset.get_field(changeset, :name)

      case do_get_schema_raw(name, dataset, opts) do
        {:ok, %SchemaDefinition{id: ^id}} ->
          reset_read_memo({:ok, inserted})

        {:ok, %SchemaDefinition{} = winner} ->
          if owned_by_other_workspace?(winner, attrs),
            do: taken(changeset),
            else: update_schema(winner, attrs, dataset, opts)

        # Skipped, and the row it collided with is not readable here: the same
        # 422 the raised violation used to give, never an `{:ok, _}` for a row
        # that was not written.
        _ ->
          taken(changeset)
      end
    else
      error -> reset_read_memo(error)
    end
  end

  # A schema write drops the calling process's request memo, so the same
  # request / Studio callback reads the row it just wrote, and tells the open
  # Studio sockets (`SchemaChanges`).
  defp reset_read_memo(result) do
    Barkpark.Content.WriteScope.reset_request_memo()
    Barkpark.Content.SchemaChanges.changed(result)
  end

  @doc """
  Run the FULL `upsert_schema/3` validation pipeline and return its verdict
  WITHOUT touching the store — the server side of `POST /v1/schemas/:dataset`
  with `validate_only: true` (task-19b7ca7ff92fb710 #21).

  `bp schema apply --dry-run` is a CLIENT-side preview only: the global
  `--dry-run` flag prints the resolved request and exits before the send
  (`internal/cli/run.go`), so until now there was no way to ask the SERVER
  "would this schema be accepted?" without also writing it. A caller who wanted
  the answer had to write and then undo, which is not a validation, it is a
  deploy.

  Same gates as the write, in the same order, so a verdict here binds:

    1. `Content.put_scope_attrs/2` — the fail-closed scope stamp. A refused
       dataset resolution errors out of the `with` exactly as on the write
       path, so nobody gets a green verdict for a scope the write would refuse.
    2. The same upsert TARGET selection — an existing in-scope row of that name
       becomes the changeset base, so an UPDATE is validated as an update
       (partial payloads keep the stored values they omit); a row owned by
       another workspace is not, because the write would insert there too.
    3. `SchemaDefinition.changeset/2` + `Ecto.Changeset.apply_action/2` — every
       cast / `validate_required` / `validate_inclusion` / desk-group rule the
       write runs, applied in memory.

  DELIBERATELY NOT CHECKED, because it is only knowable at the database: the
  `unique_constraint`s on `(name, dataset_id)` and `(name, dataset)`.
  `apply_action/2` never reaches Postgres, so a name collision still surfaces
  on the real write. The verdict is "this payload is well-formed and in scope",
  never "this write is guaranteed to succeed" — say so at any door that renders
  it rather than letting a caller read it as a reservation.

  Returns `{:ok, %SchemaDefinition{}}` — the unsaved struct the write WOULD
  have produced — or `{:error, %Ecto.Changeset{}}` / the scope error, both of
  which `Content.Errors` already renders in the write's own envelope shape.
  """
  @spec validate_schema(map(), String.t(), keyword()) ::
          {:ok, SchemaDefinition.t()} | {:error, term()}
  def validate_schema(attrs, dataset, opts \\ []) do
    name = Map.get(attrs, "name") || Map.get(attrs, :name)

    with {:ok, attrs} <-
           attrs
           |> Map.put("dataset", dataset)
           |> Content.put_scope_attrs(opts) do
      base =
        case name && do_get_schema_raw(name, dataset, opts) do
          {:ok, existing} ->
            if owned_by_other_workspace?(existing, attrs),
              do: %SchemaDefinition{},
              else: existing

          _ ->
            %SchemaDefinition{}
        end

      base
      |> SchemaDefinition.changeset(attrs)
      |> check_named_types(dataset, opts)
      |> Ecto.Changeset.apply_action(if base.id, do: :update, else: :insert)
    end
  end

  # The cross-tenant ownership guard (pds-bl-bootstrap-cross-tenant-theft).
  #
  # An opts-less caller (Plugins.Bootstrap, Content.TagRegistry) reads through
  # `scope_to_workspace_or_global/3` with NO workspace filter, and the nil arm
  # of `scope_schema_to_dataset/3` (`dataset_id IS NULL AND dataset = <slug>`)
  # can then match a legacy nil-dataset_id row owned by a FOREIGN workspace.
  # Updating that row would clobber its content AND — because
  # `put_scope_attrs/2` stamps the resolved (Default) scope into attrs —
  # rewrite its workspace_id/project_id: a genuine cross-tenant write, proven
  # by probe S3 in bootstrap_default_slot_probe_test.exs.
  #
  # When the matched row carries a non-nil workspace_id DIFFERENT from the
  # server-resolved write-scope workspace, the update is refused and the write
  # lands as a FRESH row in the target scope instead (get_schema's
  # dataset_id-first ordering makes subsequent upserts converge on that row).
  # Everything else is byte-identical: a same-workspace row and a legacy
  # GLOBAL row (nil workspace_id — deliberately adopted into the resolved
  # scope) still update in place, and workspace-scoped callers
  # (SchemaController, provision_schemas) already read workspace-confined rows
  # so this predicate is structurally false for them.
  defp owned_by_other_workspace?(%SchemaDefinition{workspace_id: row_ws}, attrs) do
    target_ws = Map.get(attrs, "workspace_id")
    is_binary(row_ws) and is_binary(target_ws) and row_ws != target_ws
  end

  @doc """
  Delete a schema definition — GUARDED against silently orphaning documents.

  Deleting a schema whose `visibility` is `"public"` used to succeed
  unconditionally; afterwards `schema_public?/3` returns false for the type, so
  every public read of its (now type-less) documents 404s — the docs are
  orphaned with no cascade, count, or warning. This fails CLOSED instead:

    * If ≥1 document of `name` exists in the dataset scope, refuse with
      `{:error, {:schema_has_documents, count}}` (rendered 409) UNLESS the caller
      passes `force: true`.
    * With `force: true` (or a zero-document type) the delete proceeds. When
      forcing over a non-empty type a warning is logged naming the orphan count.

  `force` is additive — existing callers (none pass it) keep the safe default,
  and an empty-type delete is byte-identical to the prior behaviour.
  """
  def delete_schema(name, dataset, opts \\ []) do
    # Strict scope: a workspace that only reads the shared row must not delete it.
    case do_get_schema_raw(name, dataset, opts) do
      {:ok, schema} ->
        force? = Keyword.get(opts, :force, false)
        doc_count = count_documents_of_type(name, dataset, opts)

        cond do
          doc_count > 0 and not force? ->
            {:error, {:schema_has_documents, doc_count}}

          true ->
            if doc_count > 0 do
              Logger.warning(
                "delete_schema: force-deleting schema #{inspect(name)} in dataset " <>
                  "#{inspect(dataset)} — orphaning #{doc_count} document(s) of this type"
              )
            end

            # A concurrent double-DELETE would raise Ecto.StaleEntryError (→ 500).
            # stale_error_field turns the race into {:error, :not_found} (rendered 404).
            case schema |> Repo.delete(stale_error_field: :id) |> reset_read_memo() do
              {:error, cs} ->
                if stale?(cs), do: schema_not_found(name, dataset), else: {:error, cs}

              ok ->
                ok
            end
        end

      # The bare `{:error, :not_found}` renders "document not found" with a hint
      # to check a document `_id`. What is missing here is a SCHEMA, the same
      # wrong noun task-8d46c1fe49954697 fixed on `GET /v1/schemas/:ds/:name`,
      # found on DELETE by the API conformance sweep (task-8bcb0d89c2a1c869's
      # sibling). Shaped here, not in SchemaController.delete/2, because that
      # action is an anchored PDS exclusion row whose body must not move.
      {:error, :not_found} ->
        schema_not_found(name, dataset)

      error ->
        error
    end
  end

  defp schema_not_found(name, dataset) do
    {:error,
     {:not_found,
      "schema not found: no schema named #{inspect(name)} in dataset #{inspect(dataset)}",
      hint:
        "Check the schema name and dataset in the URL — GET /v1/schemas/#{dataset} lists the schemas you can read here."}}
  end

  # Count every document of `name` in the dataset scope (all perspectives, all
  # owners) — the exact set that would be orphaned by deleting the schema. Reuses
  # the module's dataset + workspace/global scoping so the count reads the SAME
  # tenant the schema row resolves to.
  defp count_documents_of_type(name, dataset, opts) do
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    Document
    |> where([d], d.type == ^name)
    |> scope_to_dataset(dataset, opts)
    |> scope_to_workspace_or_global(workspace_id, project_id)
    |> Repo.aggregate(:count)
  end

  # Repo.delete(struct, stale_error_field: :id) turns a would-be
  # Ecto.StaleEntryError into a changeset error tagged `stale: true`.
  defp stale?(%Ecto.Changeset{errors: errors}) do
    Enum.any?(errors, fn
      {_field, {_msg, error_opts}} -> Keyword.get(error_opts, :stale) == true
      _ -> false
    end)
  end

  defp stale?(_), do: false

  @doc """
  Whether the schema's public-read gate is open for `type` in `dataset`.

  Threads the caller's tenancy `opts` (`[workspace_id:, project_id:]`) into
  `get_schema/3` so the visibility flag is read from the SAME tenant the row
  read resolves to — never the Default project. Without `opts` (the flat /
  legacy plug caller) it resolves against the Default scope, preserving prior
  behavior. See barkpark-su54: closing the latent split-brain where the gate
  and the row-read could read visibility from two different tenants.
  """
  def schema_public?(type, dataset, opts \\ []) do
    scoped? = is_binary(Keyword.get(opts, :workspace_id))

    case get_schema(type, dataset, opts) do
      # A workspace-scoped read only reaches a shared row through
      # `shared_fallback/4`. Its `visibility` is the plugin's, not this
      # workspace's choice, so it never opens the workspace's documents to
      # anonymous readers (task-be5eaec4a5b9e524).
      {:ok, %{workspace_id: nil}} when scoped? -> false
      {:ok, %{visibility: "public"}} -> true
      _ -> false
    end
  end

  @doc """
  The visibility invariant applied to a schema ROW (struct or map) instead of a
  `(type, dataset)` pair — `schema_public?/3` with the read already done.

  ONE predicate, four enforcement points: the query route's `schema_public?/3`,
  the anonymous search allowlist (`DocumentsRetriever.public_type_names/2`), the
  corpus graph's per-caller type list (`TasksController.graph_corpus/2`) and the
  ungated legacy schema index (`LegacyController.schemas/2`, which serves
  `fields` to anonymous readers and must show public types only).
  EXPLICITLY `"public"` only — `nil`, `"private"` and any future value are NOT
  public, so a new visibility value fails CLOSED on every surface at once.
  """
  def public_schema?(%{visibility: v}), do: v == "public"
  def public_schema?(%{"visibility" => v}), do: v == "public"
  def public_schema?(_), do: false

  @doc """
  The allowlist of schema type NAMES a public-tier caller may see, derived at
  READ TIME from `public_schema?/1`.

  Two shapes, same invariant: pass an ALREADY-READ schema list (the corpus graph
  has one in hand and must not pay a second query for it), or a dataset +
  tenancy `opts` (the search read path, which has none). Never a hardcoded type
  list — a schema flipped to private, or a private schema created seconds ago,
  must drop out of the allowlist on the very next read.

  Fails closed: an empty allowlist means the caller sees nothing, not everything.
  """
  def public_type_names(schemas) when is_list(schemas) do
    schemas
    |> Enum.filter(&public_schema?/1)
    |> Enum.map(fn
      %{name: name} -> name
      %{"name" => name} -> name
      _ -> nil
    end)
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
  end

  # No default `opts` here: `public_type_names/1` above already owns arity 1
  # (the already-read list), so a defaulted second argument would collide.
  def public_type_names(dataset, opts) when is_binary(dataset) do
    dataset
    |> list_schemas(opts)
    |> public_type_names()
  end

  @doc """
  Has this caller EARNED the unclamped view of schema visibility?

  The single owner of the "which tier is asking" half of every schema-visibility
  decision — the other half being `public_schema?/1` / `public_type_names/2`,
  which decide what the clamped tier may see. It was previously hand-written
  twice (`DocumentsRetriever.bypasses_visibility_gate?/1` and `visible_schemas/2`
  below) and, by omission, not at all on the batch document read — the hole
  `?expand=` walked through. Two copies of one visibility rule is how this
  family recurs, so there is now one.

  DEFAULT-NARROW. The widening arm matches ONLY a `%CallerContext{}` for an
  authenticated principal (`:api_token` or `:user`) outside the public-read
  tier. Anonymous, `nil`, a public-read token, a bare map, a render sentinel
  (`:internal`) and any future principal shape all land in the narrow arm by
  construction — "unrecognised" must never mean "show everything".

  The tier test is `"public-read" in roles` — MEMBERSHIP, never list equality:
  `CallerContext.from_token/1` stores the token's permission list VERBATIM and
  `TokenController` mints `["public-read", "read"]` as a real shape, so a
  `roles == ["public-read"]` pin would be escapable by construction. Same
  predicate as `PublicRead.public_read_token?/1`.
  """
  # @canonical capability:visibility-gate-tier aka:bypasses_visibility_gate,public_read_principal,anonymous type clamp,who may see private types doc:docs/cards/search-media.md
  @spec bypasses_visibility_gate?(any()) :: boolean()
  def bypasses_visibility_gate?(%Barkpark.Content.CallerContext{principal_type: p, roles: roles})
      when p in [:api_token, :user] and is_list(roles),
      do: "public-read" not in roles

  def bypasses_visibility_gate?(_), do: false

  @doc """
  The corpus-graph schema-visibility clamp, keyed on the PRINCIPAL — the ONE
  owner of the "which schemas may this caller see in a whole-corpus read"
  decision. Both corpus derivations (`TasksController.derive_graph_corpus/2`,
  the flat `/v1/graph` twin, and `FinderLive.graph_payload/2`, the public
  finder's inline payload) MUST read through this function; a hand-copied
  derivation at a call site is exactly how the anonymous /finder leak
  (task-336d22b7722ea71e) shipped.

  DEFAULT-NARROW, WIDEN ONLY WHEN EARNED. The predecessor keyed on "is this
  the one restricted tier?" (`PublicRead.public_read_token?/1`) with an
  else-arm of "show everything" — an allow-list of one tier that FAILED OPEN
  for every principal it did not recognise, including a visitor with no token
  at all. This clamp inverts the key: the widening arm matches ONLY a
  `CallerContext` that has earned the full view — an authenticated principal
  (`:api_token` or `:user`) outside the public-read tier — and the catch-all
  clamps. Anonymous, `nil`, a public-read token, a bare map, and any future
  principal shape all land in the narrow arm by construction.

  The tier test itself is `bypasses_visibility_gate?/1` above — one predicate,
  shared with the anonymous search allowlist
  (`DocumentsRetriever.restrict_anonymous_to_public_types/3`) and the batch
  document read (`Query.restrict_to_visible_types/3`).

  The narrow view is `public_schema?/1` over the already-read rows — derived
  at READ TIME, so a schema flipped to private drops out on the very next
  corpus read, and an empty allowlist means the caller sees NOTHING, not
  everything.
  """
  # The TIER half of the decision is `bypasses_visibility_gate?/1` above — the
  # one owner, shared with the anonymous search allowlist and the batch document
  # read. The narrow arm is the DEFAULT: anything that has not affirmatively
  # earned the wider view — anonymous, nil, a non-struct, an unknown future
  # principal — sees public-visibility schemas only. "Unrecognised" must never
  # fall through to "show everything" again.
  # @canonical capability:corpus-visible-schemas aka:visible_schemas,graph_payload,finder leak,private type titles,schema visibility clamp doc:docs/cards/search-media.md
  def visible_schemas(schemas, caller_context) when is_list(schemas) do
    if bypasses_visibility_gate?(caller_context) do
      schemas
    else
      Enum.filter(schemas, &public_schema?/1)
    end
  end

  @doc """
  Returns the union of CORS origin allow-lists across all schemas in the dataset.

  An empty list means "no dataset-level policy" (default-allow).
  A list containing `"*"` means "public, any origin".
  Otherwise the list is an explicit allow-list of origin strings.
  """
  @spec allowed_origins_for_dataset(String.t(), keyword()) :: [String.t()]
  def allowed_origins_for_dataset(dataset, opts \\ []) when is_binary(dataset) do
    # BOTH confinements, matching `schema_hash_for_dataset/2` below: the
    # dataset filter AND the workspace/project scope. The dataset filter alone
    # is not a fence — `scope_to_dataset/3` falls back to a bare
    # `dataset == <slug>` STRING whenever the slug resolves to no `dataset_id`
    # in the caller's project, which is precisely the case when the caller's
    # project owns no dataset of that name. A sibling project's same-named
    # dataset then answered this read and its CORS allowlist crossed tenants
    # (task-ab5da5c4faf1a04c).
    scope_fun = workspace_scope_fun(opts)
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    SchemaDefinition
    |> scope_to_dataset(dataset, opts)
    |> scope_fun.(workspace_id, project_id)
    |> select([s], s.cors_origins)
    |> Repo.all()
    |> List.flatten()
    |> Enum.uniq()
  end

  @doc """
  Deterministic 16-char hex digest of a dataset's schema CATALOG — `{row count,
  latest updated_at}` over exactly the rows `list_schemas/2` would return for
  the same `opts`. Served as `datasetSchemaHash` / `schemaHash` so an SDK can
  tell whether its generated types are stale.

  It applies BOTH confinements `list_schemas/2` applies — the dataset filter AND
  `workspace_scope_fun/1` — because either one alone leaks (task-09ea9f28764a8790).
  `scope_to_dataset/3` narrows authoritatively only when the dataset STRING
  resolves to a `dataset_id`; when it does not, it falls back to the bare
  `dataset == <slug>` STRING. That fallback is the NORMAL case on every FLAT
  route: `AssignDefaultScope` deliberately declines to pair a non-Default
  workspace with the Default project, so the opts carry a `workspace_id` with no
  `project_id` and `resolve_read_dataset_id/2` returns nil. Without the
  workspace clause the digest then spanned EVERY workspace's same-named dataset,
  making the value a cross-tenant change oracle: any tenant's admin could watch
  another tenant's schema count and mtime move.

  A nil `workspace_id` (an opts-less internal caller) still reads globally —
  `scope_to_workspace_or_global/3`'s nil arm is the explicit unscoped read, so
  in-process callers are untouched.
  """
  def schema_hash_for_dataset(dataset, opts \\ []) when is_binary(dataset) do
    scope_fun = workspace_scope_fun(opts)
    workspace_id = Keyword.get(opts, :workspace_id)
    project_id = Keyword.get(opts, :project_id)

    SchemaDefinition
    |> scope_to_dataset(dataset, opts)
    |> scope_fun.(workspace_id, project_id)
    |> select([s], {count(s.id), max(s.updated_at)})
    |> Repo.one()
    |> hash_schema_tuple()
  end

  # THE one workspace-confinement rule for the schema catalog, shared by
  # `list_schemas/2` (the rows) and `schema_hash_for_dataset/2` (their digest).
  #
  # Extracted rather than copied on purpose: this task exists because the hash
  # applied a STRICT SUBSET of the confinement its own catalog applied, and two
  # inline copies of the rule is how that gap reopens. Sharing the selector
  # makes "the hash covers exactly the rows the array covers" structural.
  #
  # `include_global: true` makes a workspace-scoped read ALSO surface shared
  # global (nil-workspace) schemas — the Studio desk wants the workspace's own
  # types plus the shared/plugin base layer (see Barkpark.Structure.build/2).
  # The default stays the strict, fail-closed workspace-or-global read.
  defp workspace_scope_fun(opts) do
    if Keyword.get(opts, :include_global, false),
      do: &scope_to_workspace_including_global/3,
      else: &scope_to_workspace_or_global/3
  end

  @doc """
  Deterministic 16-char hex content hash of a single schema definition.

  It digests the schema exactly as `GET /v1/schemas` serves it, minus
  `schemaHash` itself, encoded as JSON with every object's keys sorted. Row
  metadata (id, inserted_at, updated_at, workspace and dataset ids) never
  reaches it, and neither do keys the read path recomputes. A field stored
  with an echoed `required?`, or with an explicit `of` equal to the served
  default, therefore hashes the same as the schema it was pulled from. The
  same schema applied on two instances reports the same hash
  (task-bf1c4f2b2b930088).
  """
  def schema_hash_for_schema(%SchemaDefinition{} = schema) do
    schema |> sdk_content() |> content_hash()
  end

  @doc """
  Render a single schema in SDK envelope shape, with `schemaHash`,
  per-field `required?`, and `of`/`to` specs where applicable.
  """
  def serialize_schema_for_sdk(%SchemaDefinition{} = schema) do
    content = sdk_content(schema)
    Map.put(content, :schemaHash, content_hash(content))
  end

  defp sdk_content(%SchemaDefinition{} = schema) do
    %{
      id: schema.name,
      name: schema.name,
      title: schema.title,
      icon: schema.icon,
      visibility: schema.visibility,
      # The SOLE desk discriminant (schema_definition.ex): `singleton: true` opts
      # a type out of the generic Content bucket into the siteSettings-style
      # single-document node. The changeset CASTS it, so POST accepts it — this
      # serializer is the body of BOTH the 201 echo and every GET /v1/schemas row,
      # so omitting it made the flag WRITE-ONLY: a consumer could set it and never
      # read back what took (task-567f0fb2429086df). `|| false` normalises a nil
      # (unloaded/legacy) to the schema's own default rather than leaking nil.
      singleton: schema.singleton || false,
      kind: schema.kind || "document",
      fields: Enum.map(schema.fields || [], &serialize_field/1),
      actions: schema.actions || [],
      groups: schema.groups || [],
      fieldsets: schema.fieldsets || [],
      deskGroups: schema.desk_groups || [],
      # Gyldendal parity E3 — the schema-level desk block (orderings today).
      desk: schema.desk || %{},
      crossValidations: schema.cross_validations || [],
      # Generic list-row preview declaration (badge + meta content fields);
      # empty map == no declaration, SDK/TUI rows render unchanged.
      listPreview: schema.list_preview || %{},
      # task-28082a4cf187403d: `create` already applies `initial_values` on a
      # new document (post.featured=false lands), but the read never echoed
      # it back, so a Studio showing a brand-new doc before its first write
      # had no way to know a non-false/non-empty default existed. `layout`
      # (the Expectation) and `prefill` round-trip VERBATIM, as POSTed —
      # never through `resolve_expectation/1`'s "or synthesize a default"
      # fallback, which is a SEPARATE concern for whichever caller wants a
      # default layout/prefill when none was stored.
      initialValues: schema.initial_values || %{},
      layout: schema.layout || [],
      prefill: schema.prefill || %{}
    }
    |> put_reader_writes(schema.reader_writes)
    |> put_fixed_documents(schema.fixed_documents)
    |> put_live_edit(schema.live_edit)
    |> put_deprecated(schema.deprecated)
  end

  # sha256 over canonical JSON: object keys sorted, list order kept. Unlike
  # `:erlang.term_to_binary/1` the bytes do not depend on the OTP release or on
  # map size, so two instances agree on the digest of equal content.
  defp content_hash(term) do
    :crypto.hash(:sha256, canonical_json(term))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  defp canonical_json(%_{} = struct), do: Jason.encode_to_iodata!(struct)

  defp canonical_json(%{} = map) do
    pairs =
      map
      |> Enum.map(fn {k, v} -> {to_string(k), v} end)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(fn {k, v} -> [Jason.encode_to_iodata!(k), ?:, canonical_json(v)] end)

    [?{, Enum.intersperse(pairs, ?,), ?}]
  end

  defp canonical_json(list) when is_list(list),
    do: [?[, Enum.intersperse(Enum.map(list, &canonical_json/1), ?,), ?]]

  defp canonical_json(other), do: Jason.encode_to_iodata!(other)

  # Echoed only when set, so every schema without it serializes as before.
  defp put_reader_writes(map, rw) when is_map(rw), do: Map.put(map, :readerWrites, rw)
  defp put_reader_writes(map, _rw), do: map

  # Echoed only when set, as readerWrites: a schema without it keeps its schemaHash.
  defp put_fixed_documents(map, ids) when is_list(ids), do: Map.put(map, :fixedDocuments, ids)
  defp put_fixed_documents(map, _ids), do: map

  # Sanity's document-type keys (gh-27014), each echoed only when set, so a
  # schema without them keeps its schemaHash.
  defp put_live_edit(map, true), do: Map.put(map, :liveEdit, true)
  defp put_live_edit(map, _), do: map

  defp put_deprecated(map, %{} = deprecated), do: Map.put(map, :deprecated, deprecated)
  defp put_deprecated(map, _), do: map

  @doc """
  List every schema in a dataset in SDK envelope shape, plus a
  top-level `datasetSchemaHash` mirroring `schema_hash_for_dataset/2`.

  `opts` MUST reach BOTH calls. The hash used to be taken from the arity-1
  `schema_hash_for_dataset(dataset)` on the line right after `list_schemas/2`
  consumed the very same `opts` (task-803991319aa64189). With empty opts,
  `resolve_read_dataset_id/2` falls through to `read_default_project_id/1` — the
  SEEDED DEFAULT project — so every tenant's envelope carried a digest of the
  Default workspace's schema count and last-modified timestamp: a low-entropy
  cross-tenant change oracle, and a hash that never moved when the caller's OWN
  schemas changed (which is exactly what `js/packages/codegen` stamps into the
  generated-types banner to detect staleness).
  """
  def list_schemas_for_sdk(dataset, opts \\ []) when is_binary(dataset) do
    schemas = dataset |> list_schemas(opts) |> Enum.map(&serialize_schema_for_sdk/1)

    %{
      schemas: schemas,
      datasetSchemaHash: schema_hash_for_dataset(dataset, opts),
      datasetSchemaContentHash: dataset_content_hash(schemas)
    }
  end

  @doc """
  Deterministic 16-char hex digest of a dataset's schema CONTENT: the
  `{name, schemaHash}` pairs of the served schemas, sorted by name. Served as
  `datasetSchemaContentHash` on `GET /v1/schemas/:dataset`. Equal values on two
  instances mean the two datasets hold the same schemas. `datasetSchemaHash`
  stays a cheap change marker for HTTP caching and type staleness; it digests
  row count and last write time, so it never matches across instances.
  """
  def dataset_content_hash(serialized_schemas) when is_list(serialized_schemas) do
    serialized_schemas
    |> Enum.map(&[&1.name, &1.schemaHash])
    |> Enum.sort()
    |> content_hash()
  end

  defp serialize_field(field) do
    f = stringify_keys(field)
    type = f["type"]

    # `required?` must say what Content.Validation enforces: an ERROR-level
    # `validation` rule carrying `required: true` (the v2 shape `bp make
    # schema` scaffolds). A warning-level rule never blocks, so it does not make
    # the field required (task-b1939624d0120aca). A bare top-level `required`
    # is never checked, so it never makes `required?` true either (owner
    # ruling #48); schema apply refuses that spelling.
    required? =
      truthy?(Barkpark.Content.Validation.rules_at(f["validation"], :error)["required"])

    base = Map.put(f, "required?", required?)

    base
    |> maybe_put_of(type, f)
    |> maybe_put_to(type, f)
  end

  defp maybe_put_of(out, "array", f) do
    of =
      cond do
        is_list(f["of"]) ->
          Enum.map(f["of"], &element_spec/1)

        is_list(get_in(f, ["options", "list"])) ->
          Enum.map(f["options"]["list"], &element_spec/1)

        true ->
          [%{"type" => "string"}]
      end

    Map.put(out, "of", of)
  end

  defp maybe_put_of(out, _type, _f), do: out

  defp maybe_put_to(out, "reference", f) do
    to =
      cond do
        is_list(f["to"]) ->
          Enum.map(f["to"], &element_spec/1)

        is_list(get_in(f, ["options", "references"])) ->
          Enum.map(f["options"]["references"], &element_spec/1)

        is_binary(f["refType"]) ->
          [%{"type" => f["refType"]}]

        true ->
          []
      end

    Map.put(out, "to", to)
  end

  defp maybe_put_to(out, _type, _f), do: out

  defp element_spec(%{} = spec) do
    spec
    |> stringify_keys()
    |> Map.take(["type", "to", "name"])
  end

  defp element_spec(type) when is_binary(type), do: %{"type" => type}
  defp element_spec(_), do: %{"type" => "string"}

  defp truthy?(true), do: true
  defp truthy?("true"), do: true
  defp truthy?(_), do: false

  defp stringify_keys(%{} = m) do
    Map.new(m, fn {k, v} -> {to_string(k), stringify_keys(v)} end)
  end

  defp stringify_keys(list) when is_list(list), do: Enum.map(list, &stringify_keys/1)
  defp stringify_keys(other), do: other

  # `opts` carries the tenant (`:workspace_id` / `:project_id`) through the same
  # confinement selector `schema_hash_for_dataset/2` uses. The anonymous
  # `/v1/meta` handshake passes the Default tenant (task-ca20672312df9ce3): unscoped, this
  # map named every dataset of every workspace on the instance. `[]` keeps the
  # explicit unscoped read for in-process callers.
  def schema_hash_for_all_datasets(opts \\ []) do
    scope_fun = workspace_scope_fun(opts)

    from(s in SchemaDefinition,
      group_by: s.dataset,
      select: {s.dataset, count(s.id), max(s.updated_at)}
    )
    |> scope_fun.(Keyword.get(opts, :workspace_id), Keyword.get(opts, :project_id))
    |> Repo.all()
    |> Map.new(fn {ds, n, t} -> {ds, hash_schema_tuple({n, t})} end)
  end

  defp hash_schema_tuple({nil, nil}), do: "0000000000000000"

  defp hash_schema_tuple({n, t}) do
    payload = "#{n}|#{inspect(t)}"
    :crypto.hash(:sha256, payload) |> Base.encode16(case: :lower) |> binary_part(0, 16)
  end

  # Mirrors `Barkpark.Content`'s private `scope_to_dataset/3` (concern K, still
  # on the facade). Resolves the read dataset_id through the facade's public
  # `resolve_read_dataset_id/2`, then applies the NULL-tolerant legacy-string OR.
  defp scope_to_dataset(query, dataset, opts) do
    case Content.resolve_read_dataset_id(dataset, opts) do
      id when is_binary(id) ->
        where(query, [x], x.dataset_id == ^id or (is_nil(x.dataset_id) and x.dataset == ^dataset))

      _ ->
        where(query, [x], x.dataset == ^dataset)
    end
  end

  # Mirrors `Barkpark.Content`'s private `scope_schema_to_dataset/3` (concern K,
  # still on the facade). Like scope_to_dataset, but ALSO matches rows whose
  # `dataset_id` is NULL but whose `dataset` STRING equals the requested one —
  # legacy/pre-tenancy schema fixtures the W2 dual-write never stamped. The
  # dataset STRING and dataset_id are 1:1 within a project, so the OR never
  # crosses datasets; get_schema/3 orders dataset_id-first + limit 1 to resolve
  # the (rare) backfilled-vs-fixture overlap deterministically.
  defp scope_schema_to_dataset(query, dataset, opts) do
    case Content.resolve_read_dataset_id(dataset, opts) do
      id when is_binary(id) ->
        where(query, [s], s.dataset_id == ^id or (is_nil(s.dataset_id) and s.dataset == ^dataset))

      _ ->
        where(query, [s], s.dataset == ^dataset)
    end
  end

  # ── Gyldendal parity E3.6 — named object types ────────────────────────────
  #
  # A schema row with `kind: "object"` is a COMPOSITE declared once per
  # dataset (Sanity's reusable `seo`, `banner`, `themeStyling`). A document
  # schema references it with `{"name": "seo", "type": "seo", …}`. At read
  # time (`get_schema/3`, `list_schemas/2`, hence `resolve_schema/3`) the
  # reference is INLINED into a plain composite — `type: "composite"`, the
  # object's `fields` (and `groups` unless the field declares its own), the
  # field's own title/description/group kept, and `namedType: "seo"` stamped
  # so the origin stays visible — so every downstream consumer (the editor's
  # composite renderer, validation, forms coercion, list_preview) needs no
  # change. Resolution walks the same three-rung ladder as `resolve_schema/3`
  # (exact scope → workspace-wide → shared global) against the STORED rows.
  #
  # At WRITE time (`upsert_schema/3`, `validate_schema/3`) a field type that is
  # neither built-in nor a resolvable object type is refused on the changeset
  # (the controller renders it as the same 422 every other schema refusal
  # gets), naming the type; a reference chain that reaches the schema being
  # written (or any cycle) is refused the same way. The inliner is cycle-safe
  # regardless: a type already on the walk is left as-is.

  # The editor's vocabulary is OPEN at render time (an unknown type falls back
  # to a text input — see `FieldInputs`), so this list is the platform's
  # DECLARED vocabulary: every type the editor/validator dispatch on plus the
  # types shipped templates and plugins declare (`portableDocument` — the
  # search-starter templates). `shipped_schema_vocabulary_test.exs` walks every
  # shipped schema JSON through the gate so a new template type cannot be
  # refused at boot or at workspace import.
  @builtin_field_types ~w(
    string text number integer float boolean datetime date time color select
    richText reference image file slug source url email array object composite
    arrayOf codelist localizedText json markdown geopoint tags embed paragraph
    park sheet valueref task paper portableDocument
  )

  @doc "Every field type the platform renders/validates natively; anything else must name an object type."
  def builtin_field_types, do: @builtin_field_types

  defp builtin_type?(type) when is_binary(type), do: type in @builtin_field_types
  defp builtin_type?(_), do: true

  defp object_type?(%SchemaDefinition{kind: "object"}), do: true
  defp object_type?(_), do: false

  # The stored object type named `name`, through the scope ladder, never
  # inlined (the inliner recurses itself, with a visited set).
  defp resolve_object_type(name, dataset, opts) do
    # Memoized like the stored rows it reads, in its own bucket: one Studio
    # callback inlines the catalog under several opts keys, and every pass asks
    # for the same few dozen object types. `get_schema_raw/3` keeps only its 8
    # newest rows, which a catalog of 50+ object types evicts before reuse.
    Barkpark.Content.WriteScope.request_memo(
      opts,
      {:resolve_object_type, name, dataset, Keyword.fetch(opts, :workspace_id),
       Keyword.fetch(opts, :project_id)},
      fn -> do_resolve_object_type(name, dataset, opts) end,
      512
    )
  end

  defp do_resolve_object_type(name, dataset, opts) do
    rungs =
      if Keyword.has_key?(opts, :workspace_id) do
        [
          opts,
          Keyword.delete(opts, :project_id),
          Keyword.drop(opts, [:workspace_id, :project_id])
        ]
        |> Enum.uniq()
      else
        [opts]
      end

    global = Keyword.drop(opts, [:workspace_id, :project_id])

    Enum.reduce_while(rungs, :error, fn rung, acc ->
      case get_schema_raw(name, dataset, rung) do
        {:ok, %SchemaDefinition{workspace_id: nil} = schema} ->
          if object_type?(schema), do: {:halt, {:ok, schema}}, else: {:halt, :error}

        {:ok, schema} when rung != global ->
          if object_type?(schema), do: {:halt, {:ok, schema}}, else: {:halt, :error}

        _ ->
          {:cont, acc}
      end
    end)
  end

  @doc false
  def inline_named_types(%SchemaDefinition{} = schema, dataset, opts) do
    [inlined] = inline_catalog([schema], dataset, opts)
    inlined
  end

  def inline_named_types(other, _dataset, _opts), do: other

  @doc "Inline named fields using an already scoped map of object type lookup results."
  def inline_named_types(%SchemaDefinition{} = schema, resolved) when is_map(resolved) do
    %{schema | fields: inline_fields(schema.fields, resolved, MapSet.new([schema.name]))}
  end

  @doc """
  The named object type `name` as an inlined composite field map
  (`%{"type" => "composite", "fields" => [...], "namedType" => name}`), through
  the same scope ladder and inliner a document schema uses. The Studio opens a
  custom Portable Text block (a `mediaModule`, a `quote`) in a form with it
  (task-19392d1e6fc661e6). `:error` when no object type has that name.
  """
  @spec object_type_field(String.t(), String.t(), keyword()) :: {:ok, map()} | :error
  def object_type_field(name, dataset, opts \\ []) when is_binary(name) do
    synthetic = %SchemaDefinition{
      name: "__object__:" <> name,
      fields: [%{"name" => name, "type" => name}]
    }

    case inline_named_types(synthetic, dataset, opts) do
      %SchemaDefinition{fields: [%{"type" => "composite", "fields" => fields} = field]}
      when is_list(fields) ->
        {:ok, field}

      _ ->
        :error
    end
  end

  # Inlining runs in two passes. The first resolves every named object type the
  # schemas reach, transitively, ONCE each, into a map. The second inlines from
  # that map and reads nothing. Before, each reference resolved on its own:
  # a catalog of 116 twin schemas sharing `seo`, `themeStyling` and the section
  # types repeated the same lookups, and one Studio document open on the
  # gyldendal-no copy spent 268 schema and 167 dataset queries here
  # (task-cca3c6d48e57097e). The result is the same: the same resolver, the same
  # cycle rule (a type already on the walk stays a leaf).
  defp inline_catalog(schemas, dataset, opts) do
    if Enum.any?(schemas, &schema_references_named_type?/1) do
      resolved =
        schemas
        |> Enum.flat_map(&named_types_in(&1.fields || []))
        |> resolve_named_types(dataset, opts, %{})

      Enum.map(schemas, fn schema ->
        if schema_references_named_type?(schema),
          do: inline_named_types(schema, resolved),
          else: schema
      end)
    else
      schemas
    end
  end

  @object_containers ~w(composite object image file)
  @array_containers ~w(arrayOf array)

  defp schema_references_named_type?(%SchemaDefinition{fields: fields}) when is_list(fields),
    do: Enum.any?(fields, &references_named_type?/1)

  defp schema_references_named_type?(_), do: false

  # Every non-builtin type name the inliner below would look up, in the same
  # positions it walks.
  defp named_types_in(fields) when is_list(fields), do: Enum.flat_map(fields, &named_types_in/1)

  defp named_types_in(%{} = f) do
    type = f["type"] || f[:type]

    cond do
      type in @object_containers -> named_types_in(f["fields"] || [])
      type in @array_containers -> named_types_in(f["of"] || %{})
      type == "richText" -> vocabulary_named_types(f["blocks"] || f[:blocks])
      builtin_type?(type) -> []
      true -> [type]
    end
  end

  defp named_types_in(_), do: []

  defp resolve_named_types([], _dataset, _opts, acc), do: acc

  defp resolve_named_types([name | rest], dataset, opts, acc) when is_map_key(acc, name),
    do: resolve_named_types(rest, dataset, opts, acc)

  defp resolve_named_types([name | rest], dataset, opts, acc) do
    case resolve_object_type(name, dataset, opts) do
      {:ok, obj} = hit ->
        resolve_named_types(
          named_types_in(obj.fields || []) ++ rest,
          dataset,
          opts,
          Map.put(acc, name, hit)
        )

      miss ->
        resolve_named_types(rest, dataset, opts, Map.put(acc, name, miss))
    end
  end

  defp references_named_type?(%{} = f) do
    type = f["type"] || f[:type]

    not builtin_type?(type) or
      (type in @object_containers and references_named_type?(f["fields"])) or
      (type in @array_containers and references_named_type?(f["of"])) or
      (type == "richText" and vocabulary_named_types(f["blocks"] || f[:blocks]) != [])
  end

  # Several member types (`of: [...]`, Sanity's page-builder array).
  defp references_named_type?(list) when is_list(list),
    do: Enum.any?(list, &references_named_type?/1)

  defp references_named_type?(_), do: false

  # A richText vocabulary's custom block (`of`) and inline object (`inline`)
  # entries that name an object type and declare no fields of their own
  # (`{"name": "mediaModule"}`, as the gyldendal.no twin's schemas carry).
  # The inliner gives each the fields of its object type, so a stored block of
  # that `_type` is checked against them (`PortableTextValidation`).
  defp vocabulary_named_types(%{} = blocks) do
    for key <- ["of", "inline"],
        entry <- List.wrap(blocks[key]),
        name = vocabulary_entry_named_type(entry),
        is_binary(name),
        do: name
  end

  defp vocabulary_named_types(_), do: []

  defp vocabulary_entry_named_type(%{"name" => name} = entry) when is_binary(name) do
    if List.wrap(entry["fields"]) == [] and not builtin_type?(name), do: name
  end

  defp vocabulary_entry_named_type(name) when is_binary(name) do
    if builtin_type?(name), do: nil, else: name
  end

  defp vocabulary_entry_named_type(_), do: nil

  # Inlined ONE level deep: a custom block's own fields are inlined, but a
  # richText inside them keeps its vocabulary entries as names. The twin's
  # section types each hold a body that offers the others, so inlining every
  # level would grow the schema with every pairing of them.
  @vocabulary_inlined :__vocabulary_inlined__

  defp inline_vocabulary(blocks, resolved, visited) do
    if MapSet.member?(visited, @vocabulary_inlined) do
      blocks
    else
      Enum.reduce(["of", "inline"], blocks, fn key, acc ->
        case acc[key] do
          list when is_list(list) ->
            Map.put(acc, key, Enum.map(list, &inline_vocabulary_entry(&1, resolved, visited)))

          _ ->
            acc
        end
      end)
    end
  end

  defp inline_vocabulary_entry(entry, resolved, visited) do
    name = vocabulary_entry_named_type(entry)

    with true <- is_binary(name),
         false <- MapSet.member?(visited, name),
         {:ok, obj} <- Map.get(resolved, name, :error) do
      inner =
        inline_fields(
          obj.fields || [],
          resolved,
          visited |> MapSet.put(name) |> MapSet.put(@vocabulary_inlined)
        )

      entry
      |> case do
        %{} = map -> map
        bare -> %{"name" => bare}
      end
      |> Map.put("fields", inner)
      |> Map.put("namedType", name)
    else
      _ -> entry
    end
  end

  defp inline_fields(fields, resolved, visited) when is_list(fields),
    do: Enum.map(fields, &inline_field(&1, resolved, visited))

  defp inline_fields(other, _resolved, _visited), do: other

  defp inline_field(%{} = f, resolved, visited) do
    type = f["type"] || f[:type]

    cond do
      type == "composite" or (type in @object_containers and is_list(f["fields"])) ->
        Map.put(f, "fields", inline_fields(f["fields"] || [], resolved, visited))

      # Several named member types (Sanity's page-builder array): each
      # member is inlined like a single `of`, so the Studio can show and save
      # an item by the fields its `_type` names (task-e24e33a2a1a4fe10).
      type in @array_containers and is_list(f["of"]) ->
        Map.put(f, "of", Enum.map(f["of"], &inline_field(&1, resolved, visited)))

      type == "arrayOf" or (type in @array_containers and is_map(f["of"])) ->
        Map.put(f, "of", inline_field(f["of"] || %{}, resolved, visited))

      type == "richText" and is_map(f["blocks"]) ->
        Map.put(f, "blocks", inline_vocabulary(f["blocks"], resolved, visited))

      builtin_type?(type) ->
        f

      MapSet.member?(visited, type) ->
        # A cycle (or the schema referencing itself): leave the reference as the
        # leaf it was — the apply-time check refuses these before they land.
        f

      true ->
        case Map.get(resolved, type, :error) do
          {:ok, obj} ->
            inner = inline_fields(obj.fields || [], resolved, MapSet.put(visited, type))

            f
            |> Map.put("type", "composite")
            |> Map.put("fields", inner)
            |> Map.put("namedType", type)
            |> Map.put_new("title", obj.title)
            |> maybe_put_icon(obj)
            |> maybe_put_groups(obj)
            |> maybe_put_fieldsets(obj)

          :error ->
            f
        end
    end
  end

  defp inline_field(other, _resolved, _visited), do: other

  # The object type's icon rides along (task-835fe5219585ca80), so an array
  # item of that type draws it when the row has no media, as Sanity does.
  defp maybe_put_icon(field, %SchemaDefinition{icon: icon}) when is_binary(icon) and icon != "",
    do: Map.put_new(field, "icon", icon)

  defp maybe_put_icon(field, _obj), do: field

  defp maybe_put_groups(field, %SchemaDefinition{groups: groups})
       when is_list(groups) and groups != [] do
    Map.put_new(field, "groups", groups)
  end

  defp maybe_put_groups(field, _obj), do: field

  defp maybe_put_fieldsets(field, %SchemaDefinition{fieldsets: fieldsets})
       when is_list(fieldsets) and fieldsets != [] do
    Map.put_new(field, "fieldsets", fieldsets)
  end

  defp maybe_put_fieldsets(field, _obj), do: field

  # Apply-time gate: every non-builtin field type must name a resolvable object
  # type, and no reference chain may come back to the schema being written.
  defp check_named_types(%Ecto.Changeset{} = changeset, dataset, opts) do
    name = Ecto.Changeset.get_field(changeset, :name)
    fields = Ecto.Changeset.get_field(changeset, :fields) || []

    case walk_named_types(fields, dataset, opts, MapSet.new([name])) do
      :ok ->
        changeset

      {:unknown, type} ->
        Ecto.Changeset.add_error(
          changeset,
          :fields,
          "unknown field type #{inspect(type)}: not a built-in type and no object type named #{inspect(type)} is registered in this scope — apply the object type first"
        )

      {:cycle, type} ->
        Ecto.Changeset.add_error(
          changeset,
          :fields,
          "object type #{inspect(type)} would reference itself through this schema (a cycle) — named object types must not contain each other recursively"
        )
    end
  end

  defp walk_named_types(fields, dataset, opts, visited) when is_list(fields) do
    Enum.reduce_while(fields, :ok, fn f, _acc ->
      case walk_named_type(f, dataset, opts, visited) do
        :ok -> {:cont, :ok}
        other -> {:halt, other}
      end
    end)
  end

  defp walk_named_types(_fields, _dataset, _opts, _visited), do: :ok

  defp walk_named_type(%{} = f, dataset, opts, visited) do
    type = f["type"] || f[:type]

    cond do
      # Every position parse/2 walks (task-fecf7cc2ae7b04d5): a composite's or
      # an image/file's `fields`, an arrayOf `of` (one shape or a list of
      # member types), a v1 `array.of` list, a richText `blocks.of` object
      # block's `fields`, and a `blocks.inline` inline object's `fields`.
      # Before, only composite and a single arrayOf.of map were walked, so
      # `strng` inside the others landed with a 201.
      builtin_type?(type) ->
        walk_named_types(nested_fields(f), dataset, opts, visited)

      MapSet.member?(visited, type) ->
        {:cycle, type}

      true ->
        case resolve_object_type(type, dataset, opts) do
          {:ok, obj} ->
            walk_named_types(obj.fields || [], dataset, opts, MapSet.put(visited, type))

          :error ->
            {:unknown, type}
        end
    end
  end

  defp walk_named_type(_f, _dataset, _opts, _visited), do: :ok

  defp nested_fields(f) do
    of =
      case f["of"] || f[:of] do
        %{} = one -> [one]
        list when is_list(list) -> Enum.filter(list, &is_map/1)
        _ -> []
      end

    blocks =
      case f["blocks"] || f[:blocks] do
        %{} = b ->
          for %{} = entry <-
                List.wrap(b["of"] || b[:of]) ++ List.wrap(b["inline"] || b[:inline]),
              %{} = field <- List.wrap(entry["fields"] || entry[:fields]),
              do: field

        _ ->
          []
      end

    Enum.filter(List.wrap(f["fields"] || f[:fields]), &is_map/1) ++ of ++ blocks
  end
end
