defmodule Barkpark.Tenancy.WorkspaceBundle.ImportConfinement.Rows do
  @moduledoc """
  The row half of `Barkpark.Tenancy.WorkspaceBundle.ImportConfinement`: each
  row-copy member of a confined import is staged in a temp table, checked, then
  written. These checks hold in every mode.

    * Root: the one `workspaces` row is the manifest's workspace.
    * E1: every row carries the manifest's `workspace_id`.
    * E2: the parent a row points at does not belong to another workspace.
    * Any foreign key (live `pg_constraint`) from a member row to a member table
      names no EXISTING row of another workspace. A key naming nothing is the
      bundle format's allowed orphan.
    * Merge: an `ON CONFLICT` key never names another workspace's row.
    * `session_id` (into `chat_sessions`, which no bundle carries) never names
      another workspace's session.
    * No row names an organization (any FK into `organizations`), and a
      `webhooks` row carries no audit subscription (`audit_categories`,
      `audit_actions`, `organization_id`): as on the HTTP route
      (`WebhookController`), that is not a tenant feature.

  A row that breaks one refuses the whole import (`InvalidBundleError`, 422).

  E3 members (bare `dataset` slug keys) keep only rows under a slug this
  workspace owns alone, and for `shares` its own `workspace_slug`. User seats
  are dropped from the staging table unless their user is already seated in
  the existing target. Neither is a refusal: those rows are not written, and
  `take_user_rows/0` reports the dropped seats. On a merge, a bundle seat for
  a person who holds a seat in the target under another id (removed and seated
  again since the export) merges onto that seat. Credential rows never reach
  this module on a confined import (`ImportConfinement` refuses them).

  A listed operator's restore writes `api_tokens` through `restore_tokens!/3`.

  Classification comes from the live catalog, never from the manifest's own
  `kind` / `import_strategy` claims.
  """

  import Ecto.Query, only: [dynamic: 1, dynamic: 2, from: 2]

  alias Barkpark.{Audit, Repo}
  alias Barkpark.Accounts.Privacy
  alias Barkpark.Tenancy.{Members, Membership}
  alias Barkpark.Tenancy.Workspace
  alias Barkpark.Tenancy.WorkspaceBundle
  alias Barkpark.Tenancy.WorkspaceBundle.{Catalog, DefaultSeat, InvalidBundleError, LocalOnly}
  alias BarkparkWeb.Plugs.RequirePlatformOperator

  @user_tables ~w(workspace_memberships)

  # A merge never rewrites these on an existing token (#36451 R5).
  @token_identity ~w(token_hash owner_user_id permissions kind)
  @user_key {__MODULE__, :withheld_user_rows}

  # Boundary FKs into `chat_sessions`, a table no bundle carries.
  @session_columns %{
    "chat_execution_leases" => "session_id",
    "chat_runtime_usage_receipts" => "session_id",
    "epic_assignment_runtime_attempts" => "session_id"
  }

  @copy_chunk_bytes 65_536

  @doc "Tables whose user-bound rows travel only for a user already seated in the target."
  def user_tables, do: @user_tables

  @doc "Start an import's report of withheld user-bound rows."
  def reset_user_rows, do: Process.put(@user_key, %{})

  @doc "The withheld user-bound rows, `%{table => %{rows: n, user_ids: [id]}}`, and clear them."
  def take_user_rows, do: Process.delete(@user_key) || %{}

  @doc "Member tables whose `session_id` points at `chat_sessions`."
  def session_columns, do: @session_columns

  @doc """
  The live classification of every member table, and every foreign key from a
  member table to a member table. Read once per import, before the engine drops
  the member FKs.
  """
  def catalog do
    kinds =
      Map.new(Catalog.live_e1(Repo), &{&1, :e1})
      |> Map.merge(Map.new(Map.keys(Catalog.e2_joins()), &{&1, :e2}))
      |> Map.merge(Map.new(Catalog.live_e3(Repo), &{&1, :e3}))
      |> Map.put(Catalog.root_table(), :root)

    all = member_fks()

    fks =
      Enum.filter(all, fn fk ->
        Map.has_key?(kinds, fk.child) and Map.get(kinds, fk.parent) in [:root, :e1, :e2]
      end)

    org_fks =
      Enum.filter(
        all,
        &(&1.parent == "organizations" and Map.get(kinds, &1.child) in [:e1, :e2, :e3])
      )

    %{
      kinds: kinds,
      fks: Enum.group_by(fks, & &1.child),
      org_fks: Enum.group_by(org_fks, & &1.child)
    }
  end

  @doc "Every foreign key in the public schema, as child/parent table and column lists."
  def member_fks do
    Repo.query!(
      """
      SELECT cl.relname, pl.relname,
             ARRAY(SELECT a.attname FROM unnest(c.conkey) WITH ORDINALITY k(n, o)
                   JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = k.n ORDER BY k.o),
             ARRAY(SELECT a.attname FROM unnest(c.confkey) WITH ORDINALITY k(n, o)
                   JOIN pg_attribute a ON a.attrelid = c.confrelid AND a.attnum = k.n ORDER BY k.o)
      FROM pg_constraint c
      JOIN pg_class cl ON cl.oid = c.conrelid
      JOIN pg_class pl ON pl.oid = c.confrelid
      JOIN pg_namespace ns ON ns.oid = cl.relnamespace
      WHERE c.contype = 'f' AND ns.nspname = 'public'
      ORDER BY 1, 2
      """,
      []
    ).rows
    |> Enum.map(fn [child, parent, cols, pcols] ->
      %{child: child, parent: parent, cols: cols, pcols: pcols}
    end)
  end

  @doc "Stage, check and write one member. Returns the row count and any role changes."
  def import_member!(%{"name" => "workspace_memberships"} = entry, _dump, mode, state) do
    restore_seats!(entry, state.staged_seats, mode)
  end

  # Identifiers are qi/1-quoted catalog or manifest names behind the engine's
  # member-table check; values are a validated UUID literal. COPY data never
  # enters SQL.
  # sobelow_skip ["SQL.Query", "SQL.Stream"]
  def import_member!(%{"name" => table} = entry, dump, mode, %{manifest: manifest} = state) do
    catalog = state.catalog
    kind = Map.get(catalog.kinds, table)
    ws_id = ws_id!(manifest)
    cols = entry["columns"] || []
    {tmp, col_list} = stage_member!(table, cols, dump)
    ws = Catalog.uuid_literal!(ws_id)

    result =
      case kind do
        :e3 ->
          refuse_org_references!(table, tmp, Map.get(catalog.org_fks, table, []))
          keep_own_e3_rows!(table, tmp, manifest)
          insert!(table, col_list, tmp, "ON CONFLICT DO NOTHING")
          {count(tmp), []}

        scoped when scoped in [:root, :e1, :e2] ->
          refuse_out_of_scope!(table, tmp, scoped, ws)
          refuse_foreign_session!(table, tmp, cols, ws)
          refuse_org_references!(table, tmp, Map.get(catalog.org_fks, table, []))
          refuse_audit_subscription!(table, tmp)
          refuse_foreign_references!(table, tmp, Map.get(catalog.fks, table, []), catalog, ws)
          drop_user_rows!(table, tmp, state.seated)
          changes = write_scoped!(table, col_list, cols, tmp, mode, scoped, ws)
          {count(tmp), changes}

        nil ->
          refuse!(table, "is not a member table of a workspace bundle on this instance")
      end

    Repo.query!("DROP TABLE #{qi(tmp)}", [])
    result
  end

  defp write_scoped!(table, col_list, _cols, tmp, :clean, _kind, _ws) do
    insert!(table, col_list, tmp, "")
    []
  end

  defp write_scoped!(table, col_list, cols, tmp, :merge, kind, ws) do
    keys = Catalog.order_columns(Repo, table)
    refuse_takeover!(table, tmp, keys, kind, ws)

    {_written, changes} = merge_member!(table, col_list, cols, tmp, keys)
    changes
  end

  @doc "Stage and validate seats before the restore locks the audit chain or changes triggers."
  def prepare_seats!(%{"import_strategy" => "copy", "row_count" => 0}, _, _, _, _), do: nil

  # The temp table name is generated by stage_member!/3 and quoted by qi/1.
  # sobelow_skip ["SQL.Query"]
  def prepare_seats!(
        %{"import_strategy" => "copy", "columns" => cols} = entry,
        dump,
        mode,
        manifest,
        state
      ) do
    table = "workspace_memberships"
    keys = if mode == :merge, do: seat_keys!(entry, state)
    {tmp, col_list} = stage_member!(table, cols, dump)
    ws = manifest |> ws_id!() |> Catalog.uuid_literal!()
    refuse_out_of_scope!(table, tmp, :e1, ws)
    if keys, do: refuse_takeover!(table, tmp, keys, :e1, ws)

    if state do
      catalog = state.catalog
      refuse_org_references!(table, tmp, Map.get(catalog.org_fks, table, []))
      refuse_foreign_references!(table, tmp, Map.get(catalog.fks, table, []), catalog, ws)
      unless state.enforce?, do: drop_user_rows!(table, tmp, state.seated)
    else
      Repo.query!(
        """
        WITH locked_users AS MATERIALIZED (
          SELECT u.id FROM users u
          WHERE u.email <> format($1, u.id) AND EXISTS (
            SELECT 1 FROM #{qi(tmp)} s WHERE s.principal_type = 'user' AND s.principal_id = u.id
          )
          ORDER BY u.id FOR KEY SHARE
        )
        DELETE FROM #{qi(tmp)} s
        WHERE s.principal_type = 'user'
          AND NOT EXISTS (SELECT 1 FROM locked_users u WHERE u.id = s.principal_id)
        """,
        [Privacy.erased_email_format()]
      )
    end

    {tmp, col_list, keys}
  end

  def prepare_seats!(_entry, _dump, _mode, _manifest, _state) do
    refuse!("workspace_memberships", "requires import_strategy copy")
  end

  @doc "Write the staged seats during the bundle's member pass."
  # The temp table name is generated by stage_member!/3 and quoted by qi/1.
  # sobelow_skip ["SQL.Query"]
  def restore_seats!(entry, {tmp, col_list, keys}, mode) do
    table = "workspace_memberships"

    result =
      case mode do
        :merge ->
          adopt_live_seat_ids!(tmp, entry["columns"], keys)
          merge_member!(table, col_list, entry["columns"], tmp, keys)

        :clean ->
          {insert!(table, col_list, tmp, "").num_rows, []}
      end

    Repo.query!("DROP TABLE #{qi(tmp)}", [])
    result
  end

  # A person removed and seated again since the export holds a new seat id, so
  # the bundle's row for them would miss the merge key and add a second seat.
  # It is the same seat in the same workspace (refuse_out_of_scope!/4 ran):
  # give the staged row the live id, so the merge updates that seat.
  # Seat ids must be unique before (an adopted row would otherwise split a
  # shared id and let the other row take that seat) and after (an adopted id
  # must not name another staged row).
  # The temp table name is generated by stage_member!/3 and quoted by qi/1.
  # sobelow_skip ["SQL.Query"]
  defp adopt_live_seat_ids!(tmp, cols, keys) do
    if "id" in cols and "id" in keys do
      refuse_shared_seat_ids!(tmp, "that share a seat id")

      Repo.query!(
        """
        UPDATE #{qi(tmp)} s SET id = m.id
        FROM workspace_memberships m
        WHERE m.workspace_id = s.workspace_id
          AND m.principal_type = s.principal_type
          AND m.principal_id = s.principal_id
          AND m.id <> s.id
        """,
        []
      )

      refuse_shared_seat_ids!(tmp, "whose seat id names another person's seat in the target")
    end
  end

  # sobelow_skip ["SQL.Query"]
  defp refuse_shared_seat_ids!(tmp, why) do
    refuse_rows!(
      "workspace_memberships",
      "SELECT count(*) FROM (SELECT 1 FROM #{qi(tmp)} GROUP BY id HAVING count(*) > 1) d",
      [],
      why
    )
  end

  defp seat_keys!(%{"order_columns" => [_ | _] = manifest_keys, "columns" => cols}, state) do
    {keys, source} =
      if state,
        do: {Catalog.order_columns(Repo, "workspace_memberships"), "catalog order_columns"},
        else: {manifest_keys, "order_columns"}

    unless keys -- cols == [] do
      refuse!("workspace_memberships", "must carry every #{source} key in its merge columns")
    end

    sorted_keys = Enum.sort(keys)

    # PostgreSQL can infer multiple matching indexes, all of which must be immediate.
    %{rows: [[valid?]]} =
      Repo.query!(
        """
        SELECT count(*) > 0 AND bool_and(i.indimmediate)
        FROM pg_index i
        WHERE i.indrelid = 'public.workspace_memberships'::regclass
          AND i.indisunique AND i.indisvalid
          AND i.indpred IS NULL AND i.indexprs IS NULL
          AND $1::text[] = ARRAY(
            SELECT a.attname::text FROM unnest(i.indkey) WITH ORDINALITY k(attnum, ord)
            JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = k.attnum
            WHERE k.ord <= i.indnkeyatts
            ORDER BY a.attname::text COLLATE "C"
          )
        """,
        [sorted_keys]
      )

    unless valid? do
      refuse!("workspace_memberships", "has #{source} that match no usable unique index")
    end

    unless Enum.sort(manifest_keys) == sorted_keys do
      refuse!(
        "workspace_memberships",
        "must use the catalog order_columns arbiter for a confined merge"
      )
    end

    keys
  end

  defp seat_keys!(_entry, _state) do
    refuse!("workspace_memberships", "needs a non-empty order_columns arbiter for a merge")
  end

  @doc "Merge operator-restored audit history in the workspace that owns it."
  def restore_audit_events!(%{"name" => table, "columns" => cols} = entry, dump, manifest) do
    unless entry["import_strategy"] == "copy" and entry["order_columns"] == ["id"] and
             "id" in cols and "workspace_id" in cols do
      refuse!(table, "must carry id and workspace_id and merge on id")
    end

    # Audit events belong directly to a workspace and have no foreign keys.
    catalog = %{kinds: %{table => :e1}, fks: %{}, org_fks: %{}}
    import_member!(entry, dump, :merge, %{manifest: manifest, catalog: catalog, seated: []})
  end

  @doc """
  A listed operator's restore of `api_tokens` (#36451 R5). The bundle's
  author picked every `token_hash`, so knows every secret. Therefore:

    * only kind `api` or `ticket`;
    * no row whose id is on the operator token allowlist, unless that id
      already holds the same hash here;
    * a row that meets an existing token, by id or by hash, refuses the
      import unless its hash, owner, permissions and kind are already the
      ones there, and a merge never writes those columns.

  Returns the rows staged.
  """
  # The temp table name is generated by stage_member!/3 and quoted by qi/1;
  # column names come from @token_identity; allowlist values are bind params.
  # sobelow_skip ["SQL.Query"]
  def restore_tokens!(%{"columns" => cols} = entry, dump, mode) when is_list(cols) do
    table = "api_tokens"

    unless entry["import_strategy"] == "copy" and "id" in cols and "token_hash" in cols and
             (mode == :clean or entry["order_columns"] == ["id"]) do
      refuse!(table, "must carry id and token_hash, use import_strategy copy and merge on id")
    end

    {tmp, col_list} = stage_member!(table, cols, dump)

    refuse_rows!(
      table,
      "SELECT count(*) FROM #{qi(tmp)} s WHERE s.kind IS NULL OR s.kind NOT IN ('api', 'ticket')",
      [],
      "of a token kind an import may not carry (importable: api, ticket)"
    )

    %{token_ids: ids} = RequirePlatformOperator.allowlist()

    refuse_rows!(
      table,
      """
      SELECT count(*) FROM #{qi(tmp)} s
      WHERE lower(s.id::text) = ANY($1::text[])
        AND NOT EXISTS (SELECT 1 FROM api_tokens t WHERE t.id = s.id AND t.token_hash = s.token_hash)
      """,
      [ids],
      "that would be new credentials of a platform operator"
    )

    differs =
      @token_identity
      |> Enum.filter(&(&1 in cols))
      |> Enum.map_join(" OR ", &"t.#{qi(&1)} IS DISTINCT FROM s.#{qi(&1)}")

    refuse_rows!(
      table,
      "SELECT count(*) FROM #{qi(tmp)} s JOIN api_tokens t " <>
        "ON t.id = s.id OR t.token_hash = s.token_hash WHERE t.id <> s.id OR #{differs}",
      [],
      "that would change an existing token's hash, owner, permissions or kind"
    )

    # A merge never updates a token that already exists: every column of a
    # token row is a credential property (revoked_at, expires_at, paused_at,
    # scopes), so an update could revive a revoked token or widen a live one.
    # A merge only adds the tokens the target does not have.
    suffix =
      case mode do
        :clean -> ""
        :merge -> "ON CONFLICT (id) DO NOTHING"
      end

    insert!(table, col_list, tmp, suffix)
    n = count(tmp)
    Repo.query!("DROP TABLE #{qi(tmp)}", [])
    n
  end

  def restore_tokens!(_entry, _dump, _mode),
    do: refuse!("api_tokens", "must name its columns")

  # sobelow_skip ["SQL.Query"]
  defp refuse_rows!(table, sql, params, why) do
    case Repo.query!(sql, params).rows do
      [[0]] -> :ok
      [[n]] -> refuse!(table, "carries #{n} row(s) #{why}")
    end
  end

  defp merge_member!(table, col_list, cols, tmp, keys) do
    changes =
      if table == "workspace_memberships" and "role" in (cols -- keys),
        do: changed_roles!(tmp, keys),
        else: []

    %{num_rows: written} = insert!(table, col_list, tmp, upsert_clause(table, keys, cols))
    {written, changes}
  end

  # The FK pass holds the seat table against writes. Match the upsert's
  # conflict key to find the seats whose roles will change.
  defp changed_roles!(tmp, keys) do
    staged = {tmp, Membership}

    same_seat =
      Enum.reduce(keys, dynamic(true), fn key, matches ->
        dynamic([live, staged], ^matches and field(live, ^key) == field(staged, ^key))
      end)

    Repo.all(
      from m in Membership,
        join: s in ^staged,
        prefix: "pg_temp",
        on: ^same_seat,
        where: m.role != s.role,
        order_by: m.id,
        select: {struct(m, [:workspace_id, :principal_id, :principal_type, :role]), s.role}
    )
  end

  @doc "Serialize restored history and role changes with live appends to the target's chain."
  def try_lock_audit_chain(manifest) do
    affects_chain? =
      Enum.any?(manifest["tables"], fn
        %{"row_count" => 0} -> false
        %{"name" => name} -> name in ["workspace_memberships", "audit_events"]
        _ -> false
      end)

    not affects_chain? or Audit.try_lock_chain(ws_id!(manifest))
  end

  @doc "Check the combined history while the restore holds the workspace audit lock."
  def verify_audit_merge!(manifest, :merge, rows) when is_integer(rows) and rows > 0 do
    case Audit.verify_chain(ws_id!(manifest)) do
      :ok ->
        :ok

      {:error, {:broken_at, id}} ->
        refuse!("audit_events", "would leave an inconsistent audit chain at event #{id}")
    end
  end

  def verify_audit_merge!(_manifest, _mode, _rows), do: :ok

  @doc "Refuse a roster restore that demotes its last owner."
  def require_remaining_owner!(manifest, role_changes) do
    if Enum.any?(role_changes, fn {seat, _to} -> seat.role == "owner" end) do
      ws_id = ws_id!(manifest)

      unless DefaultSeat.held?(ws_id) or
               Repo.exists?(
                 from m in Membership, where: m.workspace_id == ^ws_id and m.role == "owner"
               ) do
        refuse!("workspace_memberships", "must leave at least one owner on the workspace")
      end
    end
  end

  @doc "Advance the sequence after importing explicit IDs or before appending restored roles."
  def align_audit_sequence!(changes, restored_audit_rows) do
    if changes != [] or restored_audit_rows > 0 do
      # Seats-only imports may be repairing a sequence left behind by an
      # older import. Block concurrent inserts while reading and advancing it.
      Repo.query!("LOCK TABLE public.audit_events IN SHARE ROW EXCLUSIVE MODE", [])

      Repo.query!(
        """
        SELECT setval('public.audit_events_id_seq', tail.id)
        FROM (SELECT max(id) AS id FROM public.audit_events) tail
        WHERE tail.id >= (SELECT last_value FROM public.audit_events_id_seq)
        """,
        []
      )
    end

    :ok
  end

  @doc "Append only changed roles, after any history carried by the bundle."
  def audit_role_changes!([]), do: :ok

  def audit_role_changes!(changes) do
    workspace_ids = Enum.map(changes, fn {seat, _} -> seat.workspace_id end) |> Enum.uniq()

    organizations =
      Repo.all(
        from w in Workspace,
          where: w.id in ^workspace_ids,
          select: {w.id, w.organization_id}
      )
      |> Map.new()

    for {seat, to} <- changes do
      case Members.audit_role_change(seat, to, organization_id: organizations[seat.workspace_id]) do
        {:ok, _} -> :ok
        {:error, reason} -> Repo.rollback(reason)
      end
    end

    :ok
  end

  # sobelow_skip ["SQL.Query", "SQL.Stream"]
  defp stage_member!(table, cols, dump) do
    if table == "workspace_memberships" and
         not ("principal_type" in cols and "principal_id" in cols) do
      refuse!(table, "must carry both principal_type and principal_id")
    end

    col_list = Enum.map_join(cols, ", ", &qi/1)
    tmp = "_bp_import_#{:erlang.unique_integer([:positive])}"

    Repo.query!(
      "CREATE TEMP TABLE #{qi(tmp)} (LIKE #{qi(table)} INCLUDING DEFAULTS) ON COMMIT DROP",
      []
    )

    stream = Ecto.Adapters.SQL.stream(Repo, "COPY #{qi(tmp)} (#{col_list}) FROM STDIN", [])
    Enum.into(copy_source(dump), stream)
    {tmp, col_list}
  end

  defp upsert_clause(table, keys, cols) do
    action =
      case cols -- keys do
        [] -> "DO NOTHING"
        upd -> "DO UPDATE SET " <> LocalOnly.update_set(table, upd, &qi/1)
      end

    "ON CONFLICT (#{Enum.map_join(keys, ", ", &qi/1)}) #{action}"
  end

  # See import_member!/5: quoted identifiers only.
  # sobelow_skip ["SQL.Query"]
  defp insert!(table, col_list, tmp, suffix) do
    Repo.query!(
      "INSERT INTO #{qi(table)} (#{col_list}) SELECT #{col_list} FROM #{qi(tmp)} #{suffix}",
      []
    )
  end

  defp refuse_out_of_scope!(table, tmp, :root, ws),
    do: refuse_if!(table, "SELECT count(*) FROM #{qi(tmp)} t WHERE t.id <> #{ws}", "root")

  defp refuse_out_of_scope!(table, tmp, :e1, ws) do
    sql = "SELECT count(*) FROM #{qi(tmp)} t WHERE t.workspace_id IS DISTINCT FROM #{ws}"
    refuse_if!(table, sql, "workspace_id")
  end

  defp refuse_out_of_scope!(table, tmp, :e2, ws) do
    {join, ws_col} = Map.fetch!(Catalog.e2_joins(), table)
    sql = "SELECT count(*) FROM #{qi(tmp)} t #{join} WHERE #{ws_col} IS DISTINCT FROM #{ws}"
    refuse_if!(table, sql, "parent row")
  end

  # Merge: a staged key that already names a row of ANOTHER workspace would
  # be rewritten into this one by DO UPDATE.
  defp refuse_takeover!(table, tmp, keys, kind, ws) do
    using = "USING (#{Enum.map_join(keys, ", ", &qi/1)})"

    sql =
      case kind do
        :root ->
          "SELECT 0"

        :e1 ->
          "SELECT count(*) FROM #{qi(table)} t JOIN #{qi(tmp)} s #{using} " <>
            "WHERE t.workspace_id IS DISTINCT FROM #{ws}"

        :e2 ->
          {join, ws_col} = Map.fetch!(Catalog.e2_joins(), table)

          "SELECT count(*) FROM #{qi(table)} t JOIN #{qi(tmp)} s #{using} #{join} " <>
            "WHERE #{ws_col} IS DISTINCT FROM #{ws}"
      end

    refuse_if!(table, sql, "existing row of another workspace")
  end

  # `t` is the PARENT row (the E2 join specs name it so); `s` the staged child.
  defp refuse_foreign_references!(table, tmp, fks, catalog, ws) do
    Enum.each(fks, fn %{cols: cols, parent: parent, pcols: pcols} ->
      match =
        Enum.zip(pcols, cols)
        |> Enum.map_join(" AND ", fn {pc, c} -> "t.#{qi(pc)} = s.#{qi(c)}" end)

      foreign =
        case Map.fetch!(catalog.kinds, parent) do
          :root ->
            "SELECT 1 FROM workspaces t WHERE #{match} AND t.id <> #{ws}"

          :e1 ->
            "SELECT 1 FROM #{qi(parent)} t WHERE #{match} " <>
              "AND t.workspace_id IS DISTINCT FROM #{ws}"

          :e2 ->
            {join, ws_col} = Map.fetch!(Catalog.e2_joins(), parent)

            "SELECT 1 FROM #{qi(parent)} t #{join} WHERE #{match} " <>
              "AND #{ws_col} IS DISTINCT FROM #{ws}"
        end

      sql = "SELECT count(*) FROM #{qi(tmp)} s WHERE EXISTS (#{foreign})"
      refuse_if!(table, sql, "#{Enum.join(cols, ", ")} -> #{parent}")
    end)
  end

  defp refuse_foreign_session!(table, tmp, cols, ws) do
    with col when is_binary(col) <- Map.get(@session_columns, table),
         true <- col in cols do
      sql =
        "SELECT count(*) FROM #{qi(tmp)} t JOIN chat_sessions cs ON cs.id = t.#{qi(col)} " <>
          "WHERE cs.owner_workspace_id IS DISTINCT FROM #{ws}"

      refuse_if!(table, sql, "chat session")
    end
  end

  # A seat that skips the invitation step. `seated` is the target's user
  # seats, read from the database before the import; a new workspace has
  # none. `{user id column, withhold-if}`.
  defp user_bound("workspace_memberships", seated),
    do: {"t.principal_id", "t.principal_type = 'user' AND #{unseated("t.principal_id", seated)}"}

  defp unseated(col, seated),
    do: "NOT COALESCE(#{col}::text = ANY(#{Catalog.text_array_literal(seated)}), false)"

  # Only the root row may name an organization, and the engine settles that.
  defp refuse_org_references!(table, tmp, fks) do
    Enum.each(fks, fn %{cols: cols} ->
      set = Enum.map_join(cols, " OR ", &"t.#{qi(&1)} IS NOT NULL")
      sql = "SELECT count(*) FROM #{qi(tmp)} t WHERE #{set}"
      refuse_if!(table, sql, "#{Enum.join(cols, ", ")} -> organizations")
    end)
  end

  defp refuse_audit_subscription!(table, tmp) do
    if table == "webhooks" do
      sql =
        "SELECT count(*) FROM #{qi(tmp)} t WHERE cardinality(t.audit_categories) > 0 " <>
          "OR cardinality(t.audit_actions) > 0 OR t.organization_id IS NOT NULL"

      refuse_if!(table, sql, "an audit subscription, which only an operator sets")
    end
  end

  defp drop_user_rows!(table, tmp, seated) do
    if table in @user_tables, do: drop_bound!(table, tmp, seated)
  end

  # Identifiers and predicates come from user_bound/2; seat ids are database uuids.
  # sobelow_skip ["SQL.Query"]
  defp drop_bound!(table, tmp, seated) do
    {user_col, where} = user_bound(table, seated)

    %{rows: [[n, ids]]} =
      Repo.query!(
        "SELECT count(*), array_remove(array_agg(DISTINCT #{user_col}::text), NULL) " <>
          "FROM #{qi(tmp)} t WHERE #{where}",
        []
      )

    if n > 0 do
      delete!(tmp, where)

      Process.put(
        @user_key,
        Map.put(take_user_rows(), table, %{rows: n, user_ids: Enum.sort(ids)})
      )
    end
  end

  # sobelow_skip ["SQL.Query"]
  defp delete!(tmp, where), do: Repo.query!("DELETE FROM #{qi(tmp)} t WHERE #{where}", [])

  # E3 rows keep only this workspace's own dataset slugs.
  defp keep_own_e3_rows!(table, tmp, manifest) do
    own = Catalog.text_array_literal(WorkspaceBundle.dataset_slugs_for(ws_id!(manifest)))

    slug_guard =
      case Map.get(Catalog.e3_dataset_workspace_slug_column(), table) do
        nil ->
          ""

        col ->
          " OR t.#{qi(col)} IS DISTINCT FROM #{Catalog.text_literal(slug!(manifest))}"
      end

    delete!(tmp, "NOT COALESCE(t.dataset = ANY(#{own}), false)#{slug_guard}")
  end

  # sobelow_skip ["SQL.Query"]
  defp refuse_if!(table, sql, what) do
    case Repo.query!(sql, []).rows do
      [[0]] -> :ok
      [[n]] -> refuse!(table, "carries #{n} row(s) outside the bundle's workspace (#{what})")
    end
  end

  @doc false
  def refuse!(table, why) do
    raise InvalidBundleError,
      code: "invalid_bundle",
      message: "bundle member #{inspect(table)} #{why}"
  end

  # `path` is the engine's own extraction path (Archive.unpack_to_dir/2).
  # sobelow_skip ["Traversal.FileModule"]
  defp copy_source({:file, path}), do: File.stream!(path, @copy_chunk_bytes)
  defp copy_source(dump) when is_binary(dump), do: [dump]

  # sobelow_skip ["SQL.Query"]
  defp count(tmp), do: Repo.query!("SELECT count(*) FROM #{qi(tmp)}", []).rows |> hd() |> hd()

  @doc false
  def ws_id!(manifest) do
    case Ecto.UUID.cast(manifest["workspace_id"]) do
      {:ok, id} -> id
      :error -> refuse!("workspaces", "names no valid workspace_id in its manifest")
    end
  end

  defp slug!(manifest) do
    case manifest["workspace_slug"] do
      slug when is_binary(slug) -> slug
      _ -> refuse!("workspaces", "names no workspace_slug in its manifest")
    end
  end

  @doc false
  def qi(ident), do: ~s("#{String.replace(ident, "\"", "\"\"")}")
end
