defmodule Barkpark.Tenancy.WorkspaceBundle.DatasetRemapError do
  @moduledoc """
  A dataset remap import (`WorkspaceBundle.import_bundle/2` with `:into_dataset`)
  refused to land the bundle. Nothing was written: every refusal is raised inside
  the import transaction, so the new dataset row and every staged row roll back.

  `code` is a stable, machine-branchable reason:

    * `"invalid_target"` — the target project does not exist, is not in the
      named workspace, or the new slug fails the dataset changeset.
    * `"dataset_slug_conflict"` — the target project already has a dataset with
      the requested slug. The import never merges into an existing dataset.
    * `"not_a_dataset_bundle"` — the bundle was not exported with the `:dataset`
      option, so it has no single source dataset to remap.
    * `"unknown_member_table"` — the bundle carries rows for a table this
      database does not have, so their shape cannot be checked.
    * `"column_mismatch"` — a rewritten table's columns in the bundle differ
      from this database's (a bundle from another schema version).
    * `"unexpected_dataset"` — a row in a remapped table names a dataset other
      than the bundle's source dataset.
    * `"dangling_reference"` — a remapped row points at a document or revision
      the bundle does not carry, so its rewritten form would point nowhere.
    * `"unhandled_dataset_rows"` — the bundle carries rows that belong to the
      source dataset in a table the remap does not rewrite (media, webhooks,
      search intel, data keys, …). Importing without them would lose data;
      importing them unchanged would point them at the source.
    * `"unremapped_source_id"` — after rewriting, a row about to be inserted
      still contains the id of the source workspace, project, dataset, or of a
      source document or revision. This is the backstop for reference shapes
      the explicit rewrites do not know about.
    * `"field_count_mismatch"` — a row of a member has more or fewer fields
      than the member has columns. An export never writes one; Postgres would
      read its values into other columns than the remap rewrote (#36451 R3).
    * `"written_outside_destination"` — after the write, a row the remap
      wrote does not carry the new dataset's workspace, project, dataset and
      slug, or does not point at the new dataset's documents (#36451 R3).

  `table` names the table the refusal is about (or `nil`), and `details` carries
  counts and a sample for the caller.
  """
  defexception [:code, :table, :message, details: %{}]

  @type t :: %__MODULE__{
          code: String.t(),
          table: String.t() | nil,
          message: String.t(),
          details: map()
        }
end

defmodule Barkpark.Tenancy.WorkspaceBundle.DatasetRemap do
  @moduledoc """
  Import a dataset-scoped bundle under a NEW dataset id and slug in a target
  workspace and project, rewriting every stored pointer to the source dataset.

  Reached through `WorkspaceBundle.import_bundle/2` or `import_bundle_file/2`
  with `into_dataset: [workspace_id: …, project_id: …, slug: …]`. The ordinary
  import restores rows byte for byte under their original ids; this path is the
  opposite: nothing from the bundle keeps its workspace, project, dataset, or
  row id.

  ## What is rewritten, and what is not

  Every member table of a dataset-scoped bundle falls into exactly one class:

  | Class | Tables | What happens |
  |---|---|---|
  | spine | `workspaces`, `projects`, `datasets` | Not imported. The target workspace and project already exist; the new dataset row is created with a fresh id, the target project and the requested slug. |
  | rewritten | `documents`, `revisions`, `content_edges`, `task_edges`, `plugin_doc_state`, `mutation_events`, `schema_definitions`, `authoring_exemptions` | Imported with the rewrites listed below. |
  | guarded | every other member table that has a `dataset_id`, `dataset` or `scope` column, or a foreign key to `documents.id` / `revisions.id` (derived live) | Rows that belong to the source dataset, or point at one of its documents or revisions, REFUSE the import (`unhandled_dataset_rows`). Rows about other datasets of the source workspace are dropped and counted. |
  | not carried | `api_tokens`, `access_grants`, `share_links`, `preview_token_jti`, `paper_access_log` | Not imported and counted. They name the dataset but are the source's credentials, grants and access trail; carrying them into another tenant would give the source's holders access to the new dataset. A media folder keeps its link inside `documents.content`; `WorkspaceBundle.ShareLinkStrip` drops it before this runs (#36444), and again, by the ids this remap assigned, from the rows Postgres wrote in `documents`, `revisions` and `mutation_events` (#36451). |
  | workspace-scoped | every remaining member table (tokens, memberships, roles, audit, secrets, chat, cycle and epic ledgers, …) | Not imported and counted: they describe the source workspace, not the dataset, and carry no dataset grain. |

  ## Why each guarded table is refused rather than carried

  A guarded table with rows for the source dataset refuses the whole import.
  Each one needs more than a pointer rewrite, and carrying it without that work
  would be worse than refusing:

  | Table | What carrying it would take |
  |---|---|
  | `media_files` | The row points at a blob by `path` / `object_key`. Carrying the row without copying the blob to a key the new dataset owns leaves a media row that serves nothing, or serves the source's bytes. Needs a blob copy through `Media.Storage`, which the import transaction cannot roll back. |
  | `data_keys` | The wrapped DEK is keyed by `scope = "dataset:<slug>"` and decrypts the source's encrypted content. Carrying it means re-scoping a key, which is a key-management decision (re-wrap or share), not a row copy. Without it, encrypted content in the new dataset cannot be read, so the import refuses instead. |
  | `webhooks` | Each row carries a signing `secret` and a delivery `url` owned by the source tenant. Copying it would make the new dataset fire the source's endpoints with the source's secret. |
  | `search_intel_events`, `search_intel_crystals`, `search_intel_merge_patterns` | Analytics about the source's traffic (`actor_key`, `session_key`, query history). They describe who searched the source, not the dataset's content, and their `parent_event_id` / `query_event_id` chains would also need an id map. |
  | `search_synonyms`, `search_surface_config` | Configuration, keyed by `scope` (the dataset slug) and, for synonyms, `dataset_id`. Carrying them is a rewrite of `id`, tenancy and `scope`; it is the cheapest next step, left out so this remap stays content-only. |
  | `paper_events` | An event ledger with `parent_event_id` / `request_event_id` chains and actor columns naming source principals. Needs its own id map. |
  | `shares` | A public-sharing grant keyed by the source `workspace_slug` / `project_slug`. Re-pointing it would publish the new dataset under a grant nobody issued for it. |
  | `sync_cursors`, `sync_dead_letters`, `sync_push_conflicts`, `sync_push_cursors`, `sync_push_doc_revs` | Position state for an external sync connected to the source. Copied, a cursor would claim the new dataset is already in sync with a remote it has never talked to. |
  | `github_sync_conflicts` | Open conflicts between the source's documents and a GitHub repo the source is connected to. The new dataset has no such connection. |
  | FK children of documents or revisions (`chat_runtime_usage_receipts`, `cycle_correction_admissions`, `cycle_release_paper_candidates`, `epic_assignment_tasks`, `epic_assignment_runtime_attempts`) | Ledger rows of the source workspace's cycle, epic and chat runs that point at the dataset's documents. Their parents are workspace-scoped and do not travel, so the child cannot be rewritten into a whole row. |

  The rewrites, column by column:

    * `documents` — `id` gets a fresh UUID (recorded in an id map);
      `workspace_id`, `project_id`, `dataset_id`, `dataset` take the target
      values; `current_revision_id` and `released_revision_id` are mapped
      through the revision id map (inserted as NULL, then set once the
      revisions exist, because the two tables reference each other).
      The COPY names the carried columns explicitly so `paper_title_attestation`
      defaults to NULL for both old and new bundles.
    * `revisions` — `id` fresh (id map); `document_id` mapped through the
      document id map; tenancy columns as above.
    * `content_edges`, `task_edges` — `id` fresh (id map); `from_id` and
      `to_id` mapped.
      An edge whose source document is not in the bundle belongs to another
      dataset and is dropped. An edge from a bundled document to a document
      the bundle does not carry refuses (`dangling_reference`).
    * `plugin_doc_state` — `doc_id` (a `documents.id` FK) mapped; rows for
      documents outside the bundle are dropped.
    * `mutation_events` — `id` takes fresh values from its sequence; tenancy
      columns as above.
    * `schema_definitions` — `id` fresh (id map); tenancy columns as above.
    * `authoring_exemptions` — `dataset` takes the new slug.

  Not rewritten, because they do not name the dataset:

    * `doc_id` strings, including the `drafts.` and `versions.<release>.`
      prefixes. They name a document inside a dataset; the dataset is the row's
      `dataset_id`, so the same `doc_id` in the new dataset is the same document.
    * Reference fields inside `content` (`{"_ref": "<doc_id>"}` or a bare
      `doc_id`). They are resolved against the reader's dataset
      (`Content.Expand`, `EdgeProjector`), so they resolve inside the new
      dataset as soon as the referenced `doc_id` exists there.
    * `mutation_events.document` and `revisions.content` snapshots. They carry
      `doc_id`s and content, not row ids.
    * Actor and owner columns (`documents.owner_id`, `revisions.actor_*`). They
      name instance principals, not dataset rows.

  The backstop for everything this list missed: every rewritten row is scanned,
  as the COPY line about to be written, for UUIDs; if one is the source
  workspace, project or dataset id, or the old id of a bundled document or
  revision, the import refuses with `unremapped_source_id`, naming the table,
  and the transaction rolls back.

  ## Integrity

  Every row is rewritten in the BEAM, on the COPY text the bundle carries, and
  written with a literal `COPY <table> FROM STDIN` chosen by clause match on the
  closed set of rewritten tables. No SQL statement in this module is built from
  bundle input. The bundle's columns must equal this database's non-generated
  columns for each rewritten table, less the ones a bundle never carries
  (`LocalOnly.columns/1`; `column_mismatch` otherwise), which is what makes a
  column-list-free COPY land each value in its own column. `mutation_events`,
  which has such a column (`xact_id`, taken from its default), is copied with
  a literal column list, checked against this database's catalog first.

  ## Tenancy rests on what Postgres wrote, not on the parse (#36451 R3)

  The rewrites address columns by position in the COPY text, so they are
  only as good as the split of each row into fields. A row Postgres splits
  differently lands its values in other columns: a crafted `mutation_events`
  row with backslash-tab fields landed in ANOTHER workspace, the rewritten
  tenancy read as event fields. That hole predates #36451 (#28728, #20373).
  Three checks stand against it, and they do not cover the same shapes:

    * `CopyText` refuses every shape it knows Postgres reads another way: a
      raw carriage return, or a field ending in an odd number of
      backslashes before a tab or a newline. Alone, it holds against those
      shapes and no others.
    * Every row read must have exactly one field per column
      (`field_count_mismatch`). Alone, it holds against any split that
      changes the field count, which every backslash-tab row Postgres would
      load does: each one is a field here that Postgres joins to the next.
      A shape that kept the count would pass it.
    * After the write, still inside the transaction, every row the remap
      assigned an id to is looked up by that id. It must carry the new
      dataset's workspace, project, dataset and slug, and its reference
      columns must point at rows the remap wrote: `revisions.document_id`
      and `documents.current_revision_id` / `released_revision_id` (when not
      NULL), and both ends of every edge. Plugin state and exemptions are
      checked in their staging tables before they are inserted
      (`written_outside_destination`). Alone, it refuses any split that
      leaves one of those columns naming something outside the new dataset,
      whichever field Postgres took it from: the tenancy (`mutation_events`
      with backslash-tab fields) or a reference (`revisions` with
      `actor_user_id` ending in a backslash and one extra field, so Postgres
      takes `document_id` from the next field). A split that moves only
      other columns lands inside the new dataset, with wrong values in
      them; only the first two checks refuse that.

  The share-link strip after the write is not a check: it runs on the same
  ids, on the values Postgres parsed, and drops a share link from the
  `documents`, `revisions` and `mutation_events` rows the remap wrote,
  whichever of the checks above are on.

  Foreign keys stay enforced on the rewritten tables for the whole import, so a
  mapped id that does not exist in the target is a hard failure, not an orphan.
  The one DDL statement is `ALTER TABLE revisions DISABLE TRIGGER USER` around
  the revisions COPY: `revisions_bind_document` requires each inserted revision
  to match its document's CURRENT state, which historical revisions do not, and
  `revisions_immutable` is not exercised by an insert. Both are re-enabled
  before commit. The whole import is one transaction.
  """

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Repo
  alias Barkpark.Tenancy.{Dataset, Project}

  alias Barkpark.Tenancy.WorkspaceBundle.{
    Catalog,
    CopyText,
    DatasetRemapError,
    LocalOnly,
    PaperSlugCheck,
    ShareLinkStrip
  }

  alias Ecto.Adapters.SQL

  @spine ~w(workspaces projects datasets)

  @rewritten ~w(documents revisions content_edges task_edges plugin_doc_state
                mutation_events schema_definitions authoring_exemptions)

  @tenancy_tables ~w(documents revisions mutation_events schema_definitions)

  # Keep the pre-attestation layout. Never take the COPY list from the bundle.
  @document_columns ~w(id doc_id type dataset title status content inserted_at updated_at rev
                       workspace_id project_id dataset_id owner_id current_revision_id
                       released_revision_id scope_source public_search_vector search_title
                       search_author search_title_fold search_names_fold search_names_tsv
                       plugin_managed field_revs)
  @document_copy """
  COPY documents (#{Enum.join(@document_columns, ", ")}) FROM STDIN
  """

  # Tables that name the dataset but hold the SOURCE's credentials, grants or
  # access trail. They are never carried into another tenant: a source token,
  # grant or share link landing next to the new dataset would give its source
  # holders access to it. Not refused either, because they are not dataset
  # content — the count is reported in `stats.remap.not_carried`.
  @not_carried %{
    "api_tokens" => "credential of the source workspace",
    "access_grants" => "authorization granted to source principals",
    "share_links" => "share-link credential of the source workspace",
    "preview_token_jti" => "preview-token ledger of the source workspace",
    "paper_access_log" => "access audit trail of the source dataset"
  }

  # A test proves each layer alone by turning the others off. Resolved at
  # compile time: outside `MIX_ENV=test` every layer always runs.
  @test_env Mix.env() == :test

  # Any UUID in a COPY line, either case.
  @uuid ~r/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/

  @typedoc "The validated `:into_dataset` option."
  @type target :: %{workspace_id: String.t(), project_id: String.t(), slug: String.t()}

  @doc "The tables whose rows the remap rewrites and imports."
  @spec rewritten_tables() :: [String.t()]
  def rewritten_tables, do: @rewritten

  @doc "Tables the remap never carries, with the reason."
  @spec not_carried_tables() :: %{String.t() => String.t()}
  def not_carried_tables, do: @not_carried

  @doc "The tables the remap replaces with the target instead of importing."
  @spec spine_tables() :: [String.t()]
  def spine_tables, do: @spine

  @doc """
  Validate the `:into_dataset` import option. Raises `ArgumentError` on a
  malformed shape, before the bundle is read.
  """
  @spec target!(term()) :: target() | nil
  def target!(nil), do: nil

  def target!(opts) when is_list(opts) or is_map(opts) do
    opts = Map.new(opts)

    target =
      for key <- [:workspace_id, :project_id, :slug], into: %{} do
        case Map.get(opts, key) do
          value when is_binary(value) and value != "" ->
            {key, value}

          other ->
            raise ArgumentError,
                  "invalid :into_dataset #{inspect(key)} #{inspect(other)} " <>
                    "(expected a non-empty string)"
        end
      end

    extra = Map.keys(opts) -- [:workspace_id, :project_id, :slug]

    if extra != [] do
      raise ArgumentError, "unknown :into_dataset key(s) #{inspect(extra)}"
    end

    for key <- [:workspace_id, :project_id] do
      if Repo.uuid_or_nil(target[key]) == nil do
        raise ArgumentError, "invalid :into_dataset #{inspect(key)}: not a UUID"
      end
    end

    target
  end

  def target!(other) do
    raise ArgumentError,
          "invalid :into_dataset #{inspect(other)} " <>
            "(expected [workspace_id: uuid, project_id: uuid, slug: string] or nil)"
  end

  @doc """
  Run the remap import. `sources` maps each member table to an enumerable of
  its COPY text chunks (re-enumerable: it is read more than once). Returns
  `{:ok, stats}`; every refusal raises `DatasetRemapError` after rolling back.
  """
  @spec run(map(), %{optional(String.t()) => Enumerable.t()}, target()) :: {:ok, map()}
  def run(manifest, sources, target) do
    Repo.transaction(fn -> do_run(manifest, sources, target) end, timeout: :infinity)
  end

  defp do_run(manifest, sources, target) do
    # A COPY of a large dataset is one long statement; see the same opt-out in
    # WorkspaceBundle.run_import_once/4.
    Repo.set_local_statement_timeout!(0)
    # Empty the deferred-trigger queue so the ALTER TABLE on revisions below is
    # allowed (Postgres refuses ALTER on a table with pending trigger events).
    Repo.query!("SET CONSTRAINTS ALL IMMEDIATE", [])

    assert_dataset_bundle!(manifest)
    project = resolve_target!(target)

    entries = Enum.filter(manifest["tables"] || [], &(&1["row_count"] > 0))

    members =
      Map.new(entries, fn e ->
        {e["name"],
         %{
           table: e["name"],
           cols: e["columns"] || [],
           rows: e["row_count"],
           source: Map.get(sources, e["name"], [])
         }}
      end)

    classes = Map.new(entries, fn e -> {e["name"], classify!(e["name"])} end)

    for {table, :rewritten} <- classes, do: assert_live_columns!(members[table])

    source = source!(manifest, members["datasets"])
    maps = build_id_maps(members)
    guarded = check_guarded!(members, classes, source, maps)
    check_rewritten!(members, source, maps)
    dropped = count_out_of_dataset!(members, maps)

    dataset = create_dataset!(project, target.slug, source)
    # The import's COPY passes the publish door's one-owner rule for papers.
    PaperSlugCheck.remap!(members["documents"], project, dataset.slug)

    ctx = %{
      dest: %{
        workspace_id: project.workspace_id,
        project_id: project.id,
        dataset_id: dataset.id,
        slug: dataset.slug
      },
      maps: maps,
      source_ids:
        MapSet.new(
          [source.workspace_id, source.project_id, source.dataset_id] ++
            Map.keys(maps.documents) ++ Map.keys(maps.revisions)
        )
    }

    inserted = write!(members, ctx, dropped)

    carried_rows = Map.new(entries, &{&1["name"], &1["row_count"]})

    skipped =
      for {table, {:workspace_scoped, _}} <- classes, into: %{}, do: {table, carried_rows[table]}

    not_carried =
      for {table, {:not_carried, _}} <- classes, into: %{}, do: {table, carried_rows[table]}

    %{
      tables: inserted,
      total_rows: inserted |> Map.values() |> Enum.sum(),
      manifest: manifest,
      attempts: 1,
      remap: %{
        dataset_id: dataset.id,
        dataset_slug: dataset.slug,
        workspace_id: project.workspace_id,
        project_id: project.id,
        source: %{
          workspace_id: source.workspace_id,
          project_id: source.project_id,
          dataset_id: source.dataset_id,
          dataset_slug: source.slug
        },
        rewritten: inserted,
        dropped_out_of_dataset: Map.merge(guarded, dropped),
        skipped_workspace_scoped: skipped,
        not_carried: not_carried
      }
    }
  end

  # ── Preconditions ────────────────────────────────────────────────────────────

  defp assert_dataset_bundle!(manifest) do
    unless is_binary(manifest["dataset"]) and manifest["dataset"] != "" do
      refuse!(
        "not_a_dataset_bundle",
        nil,
        "this bundle was exported for the whole workspace, not for one dataset, so there " <>
          "is no single source dataset to import under a new id. Export it again with the " <>
          "dataset option."
      )
    end
  end

  defp resolve_target!(target) do
    project = Repo.one(from p in Project, where: p.id == ^target.project_id)

    cond do
      project == nil ->
        refuse!("invalid_target", nil, "target project #{target.project_id} does not exist")

      String.downcase(project.workspace_id) != String.downcase(target.workspace_id) ->
        refuse!(
          "invalid_target",
          nil,
          "target project #{target.project_id} belongs to workspace #{project.workspace_id}, " <>
            "not #{target.workspace_id}"
        )

      true ->
        project
    end
  end

  # ── Classification ───────────────────────────────────────────────────────────

  @doc """
  How the remap treats rows of `table`, derived from the live catalog:
  `:spine`, `:rewritten`, `{:guarded, grain_columns, fk_columns}`,
  `{:workspace_scoped, table}`, or `:unknown` for a table this database lacks.
  """
  @spec member_class(String.t()) ::
          :spine
          | :rewritten
          | {:guarded, [String.t()], [{String.t(), String.t()}]}
          | {:workspace_scoped, String.t()}
          | {:not_carried, String.t()}
          | :unknown
  def member_class(table) do
    cond do
      table in @spine ->
        :spine

      table in @rewritten ->
        :rewritten

      Map.has_key?(@not_carried, table) ->
        {:not_carried, Map.fetch!(@not_carried, table)}

      not table_exists?(table) ->
        :unknown

      true ->
        grain = grain_columns(table)
        fks = row_fk_columns(table)

        if grain == [] and fks == [] do
          {:workspace_scoped, table}
        else
          {:guarded, grain, fks}
        end
    end
  end

  defp classify!(table) do
    case member_class(table) do
      :unknown ->
        refuse!(
          "unknown_member_table",
          table,
          "the bundle carries rows for #{table}, which this database does not have, so the " <>
            "import cannot tell whether they belong to the dataset"
        )

      class ->
        class
    end
  end

  # Columns through which a row names a dataset. `dataset_id` is canonical;
  # `dataset` is the slug mirror; `scope` is the search-intel / data-key key
  # (`<slug>` or `dataset:<slug>`).
  defp grain_columns(table) do
    Repo.query!(
      """
      SELECT column_name FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = $1
        AND column_name IN ('dataset_id', 'dataset', 'scope')
      ORDER BY column_name
      """,
      [table]
    ).rows
    |> List.flatten()
  end

  # Columns of `table` that are single-column FKs to `documents.id` or
  # `revisions.id`, derived live — the rows the id maps can speak for.
  defp row_fk_columns(table) do
    Repo.query!(
      """
      SELECT a.attname, pl.relname
      FROM pg_constraint c
      JOIN pg_class cl ON cl.oid = c.conrelid
      JOIN pg_namespace n ON n.oid = cl.relnamespace
      JOIN pg_class pl ON pl.oid = c.confrelid
      JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
      JOIN pg_attribute ra ON ra.attrelid = c.confrelid AND ra.attnum = c.confkey[1]
      WHERE c.contype = 'f' AND n.nspname = 'public' AND cl.relname = $1
        AND pl.relname IN ('documents', 'revisions') AND ra.attname = 'id'
        AND array_length(c.conkey, 1) = 1
      ORDER BY a.attname
      """,
      [table]
    ).rows
    |> Enum.map(fn [col, parent] -> {col, parent} end)
  end

  defp table_exists?(table) do
    Repo.query!(
      "SELECT 1 FROM pg_class cl WHERE cl.relname = $1 AND cl.relkind = 'r' " <>
        "AND pg_catalog.pg_table_is_visible(cl.oid)",
      [table]
    ).rows != []
  end

  # ── Column layout: the rewrite addresses columns by the manifest's order ─────

  # Every rewritten member is written back with a column-list-free `COPY <table>
  # FROM STDIN`, which takes the table's non-generated columns in ordinal order.
  # That is only the manifest's order when the bundle came from this schema, so
  # a bundle from another schema version is refused rather than mis-assigned.
  defp assert_live_columns!(%{table: table, cols: cols}) do
    live = carried_columns(table)

    if cols != live do
      refuse!(
        "column_mismatch",
        table,
        "the bundle's #{table} columns do not match this database's (a bundle from another " <>
          "schema version): bundle #{inspect(cols)}, here #{inspect(live)}",
        %{bundle: cols, live: live}
      )
    end
  end

  # The `mutation_events` columns `copy_in/1` writes, in its literal's order.
  @event_columns ~w(id dataset type doc_id mutation rev previous_rev document inserted_at
                    workspace_id project_id dataset_id source plugin_managed owner_id
                    owner_recorded)

  # This database's non-generated columns of `table` that a bundle carries.
  defp carried_columns(table),
    do: Catalog.non_generated_columns(Repo, table) -- LocalOnly.columns(table)

  defp assert_event_columns! do
    live = carried_columns("mutation_events")

    if live != @event_columns do
      refuse!(
        "column_mismatch",
        "mutation_events",
        "this database's mutation_events columns are not the ones the remap writes: " <>
          "remap #{inspect(@event_columns)}, here #{inspect(live)}",
        %{remap: @event_columns, live: live}
      )
    end
  end

  # ── Reading COPY text ────────────────────────────────────────────────────────

  # Rows of a member as lists of raw COPY fields (`CopyText`, which
  # `LinkHrefCheck` reads members with too).
  defp rows(nil), do: []

  defp rows(%{source: source} = member) do
    rows = CopyText.rows(source)

    if layer?(:field_count),
      do: rows |> Stream.with_index(1) |> Stream.map(&fits!(&1, member)),
      else: rows
  end

  # One field per column, or the row is refused: a row whose fields Postgres
  # counts differently would land values in other columns than the rewrite
  # addressed. An export never writes one.
  defp fits!({fields, n}, %{table: table, cols: cols}) do
    if length(fields) != length(cols) do
      refuse!(
        "field_count_mismatch",
        table,
        "row #{n} of the bundle's #{table} member has #{length(fields)} field(s) for " <>
          "#{length(cols)} column(s); an export never writes such a row",
        %{row: n, fields: length(fields), columns: length(cols)}
      )
    end

    fields
  end

  if @test_env do
    defp layer?(layer),
      do: layer not in Application.get_env(:barkpark, :dataset_remap_test_layers_off, [])
  else
    defp layer?(_layer), do: true
  end

  defp col!(%{table: table, cols: cols}, col) do
    Enum.find_index(cols, &(&1 == col)) ||
      refuse!("column_mismatch", table, "the bundle's #{table} member has no #{col} column")
  end

  defp value(fields, i), do: CopyText.value(fields, i)

  # Only ever called with UUIDs, the dataset slug (the Dataset changeset limits
  # it to [a-z0-9_-]) or nil, none of which needs COPY escaping.
  defp put(fields, i, nil), do: List.replace_at(fields, i, "\\N")
  defp put(fields, i, value), do: List.replace_at(fields, i, value)

  defp line(fields), do: [Enum.join(fields, "\t"), "\n"]

  # ── The source dataset, read from the rows the bundle carries ────────────────

  defp source!(manifest, datasets) do
    expected = manifest["dataset"]

    found =
      case datasets do
        nil ->
          []

        member ->
          [id, project_id, slug, name] =
            Enum.map(~w(id project_id slug name), &col!(member, &1))

          member
          |> rows()
          |> Enum.map(fn f ->
            {value(f, id), value(f, project_id), value(f, slug), value(f, name)}
          end)
      end

    case found do
      [{id, project_id, ^expected, name}] ->
        %{
          workspace_id: manifest["workspace_id"],
          project_id: project_id,
          dataset_id: id,
          slug: expected,
          name: name
        }

      _ ->
        refuse!(
          "not_a_dataset_bundle",
          "datasets",
          "a dataset bundle carries exactly one datasets row, the one named in its manifest " <>
            "(#{inspect(expected)}); this one carries #{length(found)}"
        )
    end
  end

  # ── Id maps: old row id -> new row id, for every id other rows point at ──────

  # Every row the remap writes under an id gets it here, so the rows can be
  # found by it after the write, wherever Postgres put them.
  defp build_id_maps(members) do
    documents = fresh_ids(members["documents"])

    %{
      documents: documents,
      revisions: fresh_ids(members["revisions"]),
      content_edges: edge_ids(members["content_edges"], documents),
      task_edges: edge_ids(members["task_edges"], documents),
      schema_definitions: fresh_ids(members["schema_definitions"])
    }
  end

  defp fresh_ids(nil), do: %{}

  defp fresh_ids(member) do
    id = col!(member, "id")
    member |> rows() |> Map.new(fn f -> {value(f, id), Ecto.UUID.generate()} end)
  end

  # Only the edges the remap writes: one whose source document is not bundled
  # is dropped (`count_out_of_dataset!`), so it gets no id to be found by.
  defp edge_ids(nil, _documents), do: %{}

  defp edge_ids(member, documents) do
    [id, from] = Enum.map(~w(id from_id), &col!(member, &1))

    member
    |> rows()
    |> Stream.filter(&Map.has_key?(documents, value(&1, from)))
    |> Map.new(fn f -> {value(f, id), Ecto.UUID.generate()} end)
  end

  # ── Guarded tables: refuse the source dataset's rows, drop everyone else's ──

  defp check_guarded!(members, classes, source, maps) do
    for {table, {:guarded, grain, fks}} <- classes, into: %{} do
      member = members[table]
      owned? = owned_predicate(member, grain, fks, source, maps)
      owned = member |> rows() |> Enum.count(owned?)

      if owned > 0 do
        refuse!(
          "unhandled_dataset_rows",
          table,
          "#{owned} row(s) in #{table} belong to the source dataset #{inspect(source.slug)}, " <>
            "and the dataset remap does not rewrite #{table} yet. Importing without them would " <>
            "lose them; importing them unchanged would leave them pointing at the source.",
          %{count: owned}
        )
      end

      {table, member.rows}
    end
  end

  defp owned_predicate(member, grain, fks, source, maps) do
    has_dataset_id? = "dataset_id" in grain

    grain_tests =
      Enum.map(grain, fn
        "dataset_id" ->
          i = col!(member, "dataset_id")
          fn f -> value(f, i) == source.dataset_id end

        "dataset" ->
          i = col!(member, "dataset")
          j = if has_dataset_id?, do: col!(member, "dataset_id")

          fn f ->
            value(f, i) == source.slug and (j == nil or value(f, j) == nil)
          end

        "scope" ->
          i = col!(member, "scope")
          fn f -> value(f, i) in [source.slug, "dataset:" <> source.slug] end
      end)

    fk_tests =
      Enum.map(fks, fn {col, parent} ->
        i = col!(member, col)
        ids = if parent == "documents", do: maps.documents, else: maps.revisions
        fn f -> Map.has_key?(ids, value(f, i)) end
      end)

    tests = grain_tests ++ fk_tests
    fn f -> Enum.any?(tests, & &1.(f)) end
  end

  # ── Rewritten tables: preconditions on the OLD values ────────────────────────

  defp check_rewritten!(members, source, maps) do
    for table <- @tenancy_tables, member = members[table] do
      i = col!(member, "dataset_id")
      bad = member |> rows() |> Enum.count(&(value(&1, i) != source.dataset_id))

      if bad > 0 do
        refuse!(
          "unexpected_dataset",
          table,
          "#{bad} row(s) in #{table} name a dataset other than the source dataset " <>
            "#{inspect(source.slug)} (#{source.dataset_id})",
          %{count: bad}
        )
      end
    end

    assert_mapped!(members["revisions"], "document_id", maps.documents, "documents")
    assert_mapped!(members["documents"], "current_revision_id", maps.revisions, "revisions")
    assert_mapped!(members["documents"], "released_revision_id", maps.revisions, "revisions")

    # An edge from a document IN the dataset to one outside it cannot be
    # rewritten: its target does not travel.
    for table <- ~w(content_edges task_edges), member = members[table] do
      from = col!(member, "from_id")
      to = col!(member, "to_id")

      member
      |> rows()
      |> Enum.filter(
        &(Map.has_key?(maps.documents, value(&1, from)) and
            not Map.has_key?(maps.documents, value(&1, to)))
      )
      |> Enum.map(&value(&1, to))
      |> refuse_dangling!(
        table,
        "lead from a document in the dataset to a document outside it"
      )
    end

    :ok
  end

  defp assert_mapped!(nil, _col, _ids, _kind), do: :ok

  defp assert_mapped!(member, col, ids, kind) do
    i = col!(member, col)

    member
    |> rows()
    |> Enum.map(&value(&1, i))
    |> Enum.reject(&(&1 == nil or Map.has_key?(ids, &1)))
    |> refuse_dangling!(member.table, "point (#{col}) at a #{kind} row the bundle does not carry")
  end

  defp refuse_dangling!([], _table, _what), do: :ok

  defp refuse_dangling!(targets, table, what) do
    sample = targets |> Enum.uniq() |> Enum.take(5)

    refuse!(
      "dangling_reference",
      table,
      "#{length(targets)} #{table} row(s) #{what} (#{Enum.map_join(sample, ", ", &inspect/1)}); " <>
        "the rewritten row would have nothing to point at",
      %{count: length(targets), sample: sample}
    )
  end

  # Edges and plugin state travel workspace-whole even in a dataset bundle
  # (they have no dataset column). A row whose SOURCE document is not in the
  # bundle belongs to another dataset and is dropped; this counts them.
  defp count_out_of_dataset!(members, maps) do
    for {table, col} <- [
          {"content_edges", "from_id"},
          {"task_edges", "from_id"},
          {"plugin_doc_state", "doc_id"}
        ],
        member = members[table],
        into: %{} do
      i = col!(member, col)
      {table, member |> rows() |> Enum.count(&(not Map.has_key?(maps.documents, value(&1, i))))}
    end
  end

  # ── The new dataset row ──────────────────────────────────────────────────────

  defp create_dataset!(%Project{} = project, slug, source) do
    case Repo.one(
           from d in Dataset, where: d.project_id == ^project.id and d.slug == ^slug, select: d.id
         ) do
      nil ->
        :ok

      existing ->
        refuse!(
          "dataset_slug_conflict",
          "datasets",
          "project #{project.id} already has a dataset #{inspect(slug)} (#{existing}); a remap " <>
            "import only creates a new dataset and never merges into an existing one",
          %{existing_dataset_id: existing, project_id: project.id, slug: slug}
        )
    end

    attrs = %{slug: slug, name: source.name || slug, project_id: project.id}

    case Repo.insert(Dataset.changeset(%Dataset{}, attrs)) do
      {:ok, dataset} ->
        dataset

      {:error, changeset} ->
        refuse!(
          "invalid_target",
          "datasets",
          "the new dataset could not be created: #{inspect(changeset.errors)}",
          %{errors: changeset.errors}
        )
    end
  end

  # ── Writes: rewrite each row in the BEAM, COPY it into the real table ────────

  defp write!(members, ctx, dropped) do
    %{maps: maps, dest: dest} = ctx
    counts = %{}

    # documents: re-keyed, revision pointers NULL until the revisions exist.
    counts =
      write_member(members["documents"], counts, ctx, fn member ->
        [id, cur, rel] =
          Enum.map(~w(id current_revision_id released_revision_id), &col!(member, &1))

        fn f ->
          f
          |> put(id, Map.fetch!(maps.documents, value(f, id)))
          |> retenant(member, dest)
          |> put(cur, nil)
          |> put(rel, nil)
        end
      end)

    counts =
      with_revision_triggers_disabled(fn ->
        write_member(members["revisions"], counts, ctx, fn member ->
          [id, doc] = Enum.map(~w(id document_id), &col!(member, &1))

          fn f ->
            f
            |> put(id, Map.fetch!(maps.revisions, value(f, id)))
            |> put(doc, maps.documents[value(f, doc)])
            |> retenant(member, dest)
          end
        end)
        |> tap(fn _ ->
          # An UPDATE on a revision needs its triggers off; see write!'s end.
          strip_written!(%{"revisions" => Map.values(maps.revisions)}, ["revisions"])
        end)
      end)

    set_revision_pointers!(members["documents"], maps)

    counts =
      Enum.reduce(
        [{"content_edges", maps.content_edges}, {"task_edges", maps.task_edges}],
        counts,
        fn {table, edge_ids}, acc ->
          write_member(members[table], acc, ctx, dropped[table], fn member ->
            [id, from, to] = Enum.map(~w(id from_id to_id), &col!(member, &1))

            fn f ->
              case maps.documents[value(f, from)] do
                nil ->
                  :drop

                new_from ->
                  f
                  |> put(id, Map.fetch!(edge_ids, value(f, id)))
                  |> put(from, new_from)
                  |> put(to, Map.fetch!(maps.documents, value(f, to)))
              end
            end
          end)
        end
      )

    counts = write_plugin_state!(members["plugin_doc_state"], counts, ctx, dropped)

    counts =
      write_member(members["schema_definitions"], counts, ctx, fn member ->
        id = col!(member, "id")

        fn f ->
          f
          |> put(id, Map.fetch!(maps.schema_definitions, value(f, id)))
          |> retenant(member, dest)
        end
      end)

    {counts, event_ids} = write_mutation_events!(members["mutation_events"], counts, ctx)
    counts = write_exemptions!(members["authoring_exemptions"], counts, ctx)

    # The share links Postgres parsed, whatever the COPY text looked like
    # (#36451), on the rows this remap wrote, found by the ids it gave them.
    strip_written!(
      %{"documents" => Map.values(maps.documents), "mutation_events" => event_ids},
      ~w(documents mutation_events)
    )

    assert_destination!(ctx, event_ids)
    counts
  end

  defp strip_written!(ids, tables) do
    if layer?(:scoped_strip), do: ShareLinkStrip.strip_written!({:rows, ids}, tables)
  end

  defp write_member(member, counts, ctx, dropped \\ 0, rewriter)

  defp write_member(nil, counts, _ctx, _dropped, _rewriter), do: counts

  defp write_member(member, counts, ctx, dropped, rewriter) do
    copy_rows!(member, member.table, ctx, rewriter.(member))
    Map.put(counts, member.table, member.rows - (dropped || 0))
  end

  # Rows rewritten, scanned, and COPYed into `target`: the member's table, or
  # a staging table checked before its rows are inserted.
  defp copy_rows!(member, target, ctx, rewrite) do
    member
    |> rows()
    |> Stream.map(rewrite)
    |> Stream.reject(&(&1 == :drop))
    |> Stream.map(&scan!(member.table, line(&1), ctx.source_ids))
    |> Enum.into(copy_in(target))
  end

  defp retenant(fields, member, dest) do
    fields
    |> put(col!(member, "workspace_id"), dest.workspace_id)
    |> put(col!(member, "project_id"), dest.project_id)
    |> put(col!(member, "dataset_id"), dest.dataset_id)
    |> put(col!(member, "dataset"), dest.slug)
  end

  # plugin_doc_state has no id of its own to find a row by after the write,
  # so it lands in a staging table first and is checked there.
  defp write_plugin_state!(nil, counts, _ctx, _dropped), do: counts

  defp write_plugin_state!(member, counts, ctx, dropped) do
    doc = col!(member, "doc_id")

    Repo.query!(
      "CREATE TEMP TABLE _bp_remap_plugin_state (LIKE plugin_doc_state INCLUDING DEFAULTS) " <>
        "ON COMMIT DROP",
      []
    )

    copy_rows!(member, "_bp_remap_plugin_state", ctx, fn f ->
      case ctx.maps.documents[value(f, doc)] do
        nil -> :drop
        new_doc -> put(f, doc, new_doc)
      end
    end)

    if layer?(:destination_assert) do
      %{rows: [[outside]]} =
        Repo.query!(
          "SELECT count(*) FROM _bp_remap_plugin_state " <>
            "WHERE NOT doc_id = ANY($1::text[]::uuid[])",
          [Map.values(ctx.maps.documents)]
        )

      outside!("plugin_doc_state", outside, "belong to a document outside the new dataset")
    end

    Repo.query!("INSERT INTO plugin_doc_state SELECT * FROM _bp_remap_plugin_state", [])
    Repo.query!("DROP TABLE _bp_remap_plugin_state", [])
    Map.put(counts, "plugin_doc_state", member.rows - (dropped["plugin_doc_state"] || 0))
  end

  # mutation_events.id is a sequence: the new rows take fresh values from it
  # rather than the source's, which may already be taken here. Returns the
  # ids, so the rows can be found after the write.
  defp write_mutation_events!(nil, counts, _ctx), do: {counts, []}

  defp write_mutation_events!(member, counts, ctx) do
    id = col!(member, "id")
    carried = member |> rows() |> Enum.count()

    ids =
      Repo.query!(
        "SELECT nextval('mutation_events_id_seq')::text FROM generate_series(1, $1)",
        [carried]
      ).rows
      |> List.flatten()

    member
    |> rows()
    |> Stream.zip(ids)
    |> Stream.map(fn {f, new_id} -> f |> put(id, new_id) |> retenant(member, ctx.dest) end)
    |> Stream.map(&scan!(member.table, line(&1), ctx.source_ids))
    |> Enum.into(copy_in("mutation_events"))

    {Map.put(counts, "mutation_events", carried), ids}
  end

  # authoring_exemptions is keyed by the bare (doc_id, dataset) pair, which
  # another workspace may already hold under the same slug. First writer wins,
  # the same rule the ordinary import applies (ON CONFLICT DO NOTHING).
  defp write_exemptions!(nil, counts, _ctx), do: counts

  defp write_exemptions!(member, counts, ctx) do
    ds = col!(member, "dataset")

    Repo.query!(
      "CREATE TEMP TABLE _bp_remap_exemptions (LIKE authoring_exemptions INCLUDING DEFAULTS) " <>
        "ON COMMIT DROP",
      []
    )

    copy_rows!(member, "_bp_remap_exemptions", ctx, &put(&1, ds, ctx.dest.slug))

    if layer?(:destination_assert) do
      %{rows: [[outside]]} =
        Repo.query!(
          "SELECT count(*) FROM _bp_remap_exemptions WHERE dataset IS DISTINCT FROM $1",
          [ctx.dest.slug]
        )

      outside!("authoring_exemptions", outside, "name a dataset other than the new one")
    end

    %{num_rows: n} =
      Repo.query!(
        "INSERT INTO authoring_exemptions SELECT * FROM _bp_remap_exemptions " <>
          "ON CONFLICT DO NOTHING",
        []
      )

    Repo.query!("DROP TABLE _bp_remap_exemptions", [])
    Map.put(counts, "authoring_exemptions", n)
  end

  # ── After the write: every row the remap wrote is in the new dataset ────────

  # Each row is found by the id the remap gave it, so it is checked where
  # Postgres put it, not where the COPY text said it would go. Inside the
  # transaction: a refusal rolls back everything.
  defp assert_destination!(ctx, event_ids) do
    if layer?(:destination_assert) do
      %{maps: maps, dest: dest} = ctx

      for {table, ids} <- [
            {"documents", Map.values(maps.documents)},
            {"revisions", Map.values(maps.revisions)},
            {"schema_definitions", Map.values(maps.schema_definitions)},
            {"mutation_events", event_ids}
          ],
          ids != [] do
        [[found, outside]] = tenancy_counts!(table, ids, dest)
        outside!(table, outside, "carry another workspace, project or dataset")

        if found != length(ids),
          do: outside!(table, length(ids) - found, "are not under the id the remap gave them")
      end

      assert_references!(maps)
    end

    :ok
  end

  # The columns that point at other rows must point at rows this remap wrote:
  # a shifted row can keep its tenancy and still point at another workspace's
  # document or revision. `{column, nullable?}`: a NULL pointer is fine where
  # the column allows one.
  defp assert_references!(maps) do
    docs = Map.values(maps.documents)
    revs = Map.values(maps.revisions)
    edge = [{"from_id", false}, {"to_id", false}]

    for {table, ids, cols, targets, what} <- [
          {"revisions", revs, [{"document_id", true}], docs,
           "point at a document outside the new dataset"},
          {"documents", docs, [{"current_revision_id", true}, {"released_revision_id", true}],
           revs, "point at a revision outside the new dataset"},
          {"content_edges", Map.values(maps.content_edges), edge, docs,
           "join a document outside the new dataset"},
          {"task_edges", Map.values(maps.task_edges), edge, docs,
           "join a document outside the new dataset"}
        ],
        ids != [] do
      [[found, outside]] = reference_counts!(table, ids, cols, targets)
      outside!(table, outside, what)

      if found != length(ids),
        do: outside!(table, length(ids) - found, "are not under the id the remap gave them")
    end
  end

  # `table` is one of the literal names in assert_destination!, never bundle
  # input; every value is a bound parameter.
  # sobelow_skip ["SQL.Query"]
  defp tenancy_counts!(table, ids, dest) do
    id_type = if table == "mutation_events", do: "bigint", else: "uuid"

    Repo.query!(
      "SELECT count(*), count(*) FILTER (WHERE workspace_id IS DISTINCT FROM $2::text::uuid " <>
        "OR project_id IS DISTINCT FROM $3::text::uuid " <>
        "OR dataset_id IS DISTINCT FROM $4::text::uuid OR dataset IS DISTINCT FROM $5) " <>
        "FROM #{table} WHERE id = ANY($1::text[]::#{id_type}[])",
      [ids, dest.workspace_id, dest.project_id, dest.dataset_id, dest.slug]
    ).rows
  end

  # `table` and the columns are the literals in assert_references!, never
  # bundle input; the ids are bound parameters.
  # sobelow_skip ["SQL.Query"]
  defp reference_counts!(table, ids, cols, targets) do
    outside =
      Enum.map_join(cols, " OR ", fn {col, nullable?} ->
        "NOT coalesce(#{col} = ANY($2::text[]::uuid[]), #{nullable?})"
      end)

    Repo.query!(
      "SELECT count(*), count(*) FILTER (WHERE #{outside}) " <>
        "FROM #{table} WHERE id = ANY($1::text[]::uuid[])",
      [ids, targets]
    ).rows
  end

  defp outside!(_table, 0, _what), do: :ok

  defp outside!(table, n, what) do
    refuse!(
      "written_outside_destination",
      table,
      "after the write, #{n} #{table} row(s) the remap wrote #{what}. The bundle's rows " <>
        "were read with other field boundaries than Postgres used; nothing was imported.",
      %{count: n}
    )
  end

  # Every statement is a literal, one per table the remap writes or stages; the
  # table is chosen by clause match on that closed set, never interpolated.
  defp copy_in("documents") do
    live = carried_columns("documents")

    if live != @document_columns do
      refuse!(
        "column_mismatch",
        "documents",
        "this database's documents columns differ from the ones the remap writes",
        %{remap: @document_columns, live: live}
      )
    end

    SQL.stream(Repo, @document_copy, [])
  end

  defp copy_in("revisions"), do: SQL.stream(Repo, "COPY revisions FROM STDIN", [])
  defp copy_in("content_edges"), do: SQL.stream(Repo, "COPY content_edges FROM STDIN", [])
  defp copy_in("task_edges"), do: SQL.stream(Repo, "COPY task_edges FROM STDIN", [])
  # `xact_id` is never carried (`LocalOnly`): each row takes the column default,
  # this import's transaction id. So the COPY names its columns, as a literal
  # like every statement here; `assert_event_columns!/0` refuses the import
  # when this database's columns have moved on from the literal.
  defp copy_in("mutation_events") do
    assert_event_columns!()

    SQL.stream(
      Repo,
      "COPY mutation_events (id, dataset, type, doc_id, mutation, rev, previous_rev, " <>
        "document, inserted_at, workspace_id, project_id, dataset_id, source, " <>
        "plugin_managed, owner_id, owner_recorded) FROM STDIN",
      []
    )
  end

  defp copy_in("schema_definitions"),
    do: SQL.stream(Repo, "COPY schema_definitions FROM STDIN", [])

  defp copy_in("_bp_remap_exemptions"),
    do: SQL.stream(Repo, "COPY _bp_remap_exemptions FROM STDIN", [])

  defp copy_in("_bp_remap_plugin_state"),
    do: SQL.stream(Repo, "COPY _bp_remap_plugin_state FROM STDIN", [])

  # documents <-> revisions reference each other, so the documents land with
  # NULL revision pointers and get them here, once the revisions exist.
  defp set_revision_pointers!(nil, _maps), do: :ok

  defp set_revision_pointers!(member, maps) do
    [id, cur, rel] = Enum.map(~w(id current_revision_id released_revision_id), &col!(member, &1))

    triples =
      member
      |> rows()
      |> Enum.map(fn f ->
        {maps.documents[value(f, id)], maps.revisions[value(f, cur)],
         maps.revisions[value(f, rel)]}
      end)
      |> Enum.reject(fn {_doc, c, r} -> c == nil and r == nil end)

    if triples != [] do
      {docs, curs, rels} =
        Enum.reduce(Enum.reverse(triples), {[], [], []}, fn {d, c, r}, {ds, cs, rs} ->
          {[d | ds], [c | cs], [r | rs]}
        end)

      Repo.query!(
        "UPDATE documents d SET current_revision_id = v.cur, released_revision_id = v.rel " <>
          "FROM unnest($1::text[]::uuid[], $2::text[]::uuid[], $3::text[]::uuid[]) " <>
          "AS v(id, cur, rel) WHERE d.id = v.id",
        [docs, curs, rels]
      )
    end

    :ok
  end

  # `revisions_bind_document` requires each inserted revision to match its
  # document's CURRENT state, which a historical revision does not. Owner-level
  # DDL inside the import transaction, bounded like WorkspaceBundle's DDL passes.
  defp with_revision_triggers_disabled(fun) do
    Repo.query!("SET LOCAL lock_timeout = '2s'", [])
    Repo.query!("ALTER TABLE public.revisions DISABLE TRIGGER USER", [])
    Repo.query!("SET LOCAL lock_timeout = '0'", [])
    result = fun.()
    Repo.query!("SET LOCAL lock_timeout = '2s'", [])
    Repo.query!("ALTER TABLE public.revisions ENABLE TRIGGER USER", [])
    Repo.query!("SET LOCAL lock_timeout = '0'", [])
    result
  end

  # ── The backstop scan ────────────────────────────────────────────────────────

  # Every rewritten row is scanned, as the COPY line about to be written, for
  # any UUID that is a source tenancy id or the old id of a bundled document or
  # revision. A hit means a reference shape the rewrites above do not know
  # about, and the import stops (inside the transaction, so nothing lands).
  defp scan!(table, line, source_ids) do
    hits =
      @uuid
      |> Regex.scan(IO.iodata_to_binary(line))
      |> List.flatten()
      |> Enum.map(&String.downcase/1)
      |> Enum.filter(&MapSet.member?(source_ids, &1))

    if hits != [] do
      sample = hits |> Enum.uniq() |> Enum.take(5)

      refuse!(
        "unremapped_source_id",
        table,
        "after rewriting, #{table} still contains id(s) of the source dataset's rows or " <>
          "tenancy (#{Enum.join(sample, ", ")}). A column or embedded value holds a " <>
          "reference the remap does not rewrite; importing it would point the new dataset " <>
          "at the source.",
        %{count: length(hits), sample: sample}
      )
    end

    line
  end

  # ── Helpers ──────────────────────────────────────────────────────────────────

  defp refuse!(code, table, message, details \\ %{}) do
    raise DatasetRemapError, code: code, table: table, message: message, details: details
  end
end
