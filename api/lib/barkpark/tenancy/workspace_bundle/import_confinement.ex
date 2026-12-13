defmodule Barkpark.Tenancy.WorkspaceBundle.ImportConfinement do
  @moduledoc """
  A workspace bundle import by a caller the operator allowlist does not NAME
  stays inside the bundle's own workspace (task-1a6cde75b0adae76). A listed
  operator skips the confinement checks. Both paths lock users whose seats
  can be restored.

  A bundle is an uploaded tar of raw `COPY` text, so every value in it is the
  uploader's choice. The engine (`WorkspaceBundle`) calls three hooks:
  `begin!/4` before any write, `import!/5` per member, `settle!/2` after the
  members land.

  ## In every mode

    * Importing over an EXISTING workspace (the bundle's `workspace_id`)
      needs the importer to administer it, else 422 and nothing changes.
    * A NEW workspace lands in no organization. An existing workspace keeps
      its current `organization_id` and the other operator columns
      (`@operator_columns`). Joining an organization goes only through the
      guarded attach route.
    * Every row stays in the bundle's workspace (`ImportConfinement.Rows`):
      no member row names an organization, and a `webhooks` row carries no
      audit subscription.
    * Credentials (`@credential_tables`: `api_tokens`, `token_sessions`)
      never travel (#36451 R5). The uploader picks every value in a bundle,
      so a token row is a token whose secret they know, and a session row
      replays a raw token's ciphertext. A bundle carrying any such row is
      refused whole (422 `invalid_bundle`) before anything is written; the
      message names the member and says to re-export, since a current export
      leaves them out. People mint new tokens after a move.
    * A user seat travels only for a user already seated in the existing
      target, read from the database before the import. The rest are
      withheld, and the receipt, the log line and the audit row list them:
      rows per table and user ids.

  ## Observe first (`mode/0`)

    * A merge that would replace an ownerless same-slug SHELL (the engine's
      PDS-D9 `empty_shell?/1`: another id, 0 documents, 0 media_files; and
      no seat or token) needs the importer to administer the shell. A shell
      with any seat or token needs its admin in every mode.
    * Seats, tokens and secrets (`@observe_tables`) are withheld.
    * A NEW workspace does not take `@new_columns` (quota, tier, expiry,
      suspension) from the bundle: `:enforce` resets them to their defaults
      and lists them in `withheld_columns`.

  `:observe` (the default) lets the import through as before and records what
  `:enforce` would do: one log line and one audit row
  (`workspace_import.confinement`), after the import commits.
  `:enforce` refuses (422 `invalid_bundle`) or withholds.
  `BARKPARK_IMPORT_CONFINEMENT=enforce|observe` wins over
  `config :barkpark, :import_confinement`.
  """

  require Logger

  alias Barkpark.{Accounts, Repo}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.Membership
  alias Barkpark.Tenancy.WorkspaceBundle.ImportConfinement.Rows

  @observe_tables ~w(access_grants api_tokens secrets secrets_audit token_sessions workspace_invitations workspace_memberships)

  # Rows that authenticate. A confined import refuses them in every mode.
  @credential_tables ~w(api_tokens token_sessions)

  # Columns an operator (or the instance) sets, never the tenant.
  @operator_columns ~w(organization_id quota suspended suspended_reason suspended_at expires_at tier archived_at)

  # Operator columns a NEW workspace takes from the bundle only in `:observe`.
  # Their defaults are NULL, and `false` for `suspended`.
  @new_columns ~w(quota tier expires_at suspended suspended_reason suspended_at)

  @action "workspace_import.confinement"

  @doc "Tables `:enforce` withholds from a confined import."
  def observe_tables, do: @observe_tables

  @doc "Tables a confined import refuses, and a tenant export leaves out."
  def credential_tables, do: @credential_tables

  @doc "Workspace-row columns a confined import never takes from the bundle."
  def operator_columns, do: @operator_columns

  @doc """
  `:observe` (the default) or `:enforce`. `BARKPARK_IMPORT_CONFINEMENT` wins;
  otherwise the config value, where anything but `:enforce` reads as `:observe`.
  """
  @spec mode() :: :observe | :enforce
  def mode do
    case System.get_env("BARKPARK_IMPORT_CONFINEMENT") do
      "enforce" -> :enforce
      "observe" -> :observe
      _ -> if config_mode() == :enforce, do: :enforce, else: :observe
    end
  end

  defp config_mode, do: Application.get_env(:barkpark, :import_confinement, :observe)

  @doc "The engine's `:confine` option: true when the caller is not a listed operator."
  def flag!(opts) do
    case Keyword.get(opts, :confine, false) do
      flag when is_boolean(flag) -> flag
      other -> raise ArgumentError, "invalid :confine #{inspect(other)} (expected a boolean)"
    end
  end

  @doc """
  Prepare before the member DDL pass. Hold locks on users whose seats may be
  restored or granted until the transaction finishes.
  """
  def begin!(%{confine: false, grant: grant}, manifest, dumps, mode) do
    lock_grantee(grant)
    {:unconfined, manifest, stage_seats!(manifest, dumps, mode, nil)}
  end

  def begin!(%{confine: true, grant: grant}, manifest, dumps, mode) do
    refuse_credentials!(manifest, dumps)
    lock_grantee(grant)
    enforce? = mode() == :enforce
    ws_id = Rows.ws_id!(manifest)
    prior = read_operator_columns(ws_id)
    target_issue = prior && admin_issue(grant, ws_id, "import into")
    if target_issue, do: refuse_target!(target_issue)
    issues = Enum.reject([shell_issue(manifest, ws_id, mode, grant)], &is_nil/1)

    if enforce? and issues != [], do: refuse_target!(hd(issues))
    Rows.reset_user_rows()

    state = %{
      manifest: manifest,
      enforce?: enforce?,
      prior: prior,
      issues: issues,
      # An existing target got here only through its admin (refused above).
      seated: if(prior, do: seated_users(ws_id), else: []),
      catalog: Rows.catalog()
    }

    Map.put(state, :staged_seats, stage_seats!(manifest, dumps, mode, state))
  end

  # Any credential member with a row, by its claimed count or by its bytes.
  # The message is fixed: it names the member, never a value.
  defp refuse_credentials!(manifest, dumps) do
    for %{"name" => table} = entry <- manifest["tables"] || [],
        table in @credential_tables,
        entry["row_count"] != 0 or carries_bytes?(Map.get(dumps, table, "")) do
      Rows.refuse!(
        table,
        "carries credentials, which only a listed instance operator's restore may bring. " <>
          "Re-export the workspace (a current export leaves them out) and mint new tokens after the move"
      )
    end

    :ok
  end

  # `path` is the engine's own extraction path (Archive.unpack_to_dir/2).
  # sobelow_skip ["Traversal.FileModule"]
  defp carries_bytes?({:file, path}), do: match?({:ok, %{size: n}} when n > 0, File.stat(path))
  defp carries_bytes?(dump), do: is_binary(dump) and dump != ""

  defp stage_seats!(manifest, dumps, mode, state) do
    case Enum.filter(manifest["tables"], &(&1["name"] == "workspace_memberships")) do
      [] ->
        nil

      [entry] ->
        Rows.prepare_seats!(
          entry,
          Map.get(dumps, "workspace_memberships", ""),
          mode,
          manifest,
          state
        )

      _ ->
        Rows.refuse!("workspace_memberships", "appears more than once in the manifest")
    end
  end

  defp lock_grantee({id, "user"}) do
    if match?({:ok, _}, Ecto.UUID.dump(id)), do: Accounts.lock_user_for_reference(id)
  end

  defp lock_grantee(_), do: :ok

  @doc "Hook per member. Unconfined imports use the engine for other tables."
  def import!(state, entry, dumps, mode, import_member)

  def import!(
        {:unconfined, _, staged},
        %{"name" => "workspace_memberships"} = entry,
        dumps,
        mode,
        _
      )
      when not is_nil(staged) do
    result = Rows.restore_seats!(entry, staged, mode)
    release!(dumps["workspace_memberships"])
    result
  end

  def import!(
        {:unconfined, manifest, _},
        %{"name" => "audit_events"} = entry,
        dumps,
        :merge,
        _
      ) do
    dump = Map.get(dumps, "audit_events", "")

    result =
      if entry["row_count"] == 0,
        do: {0, []},
        else: Rows.restore_audit_events!(entry, dump, manifest)

    release!(dump)
    result
  end

  def import!({:unconfined, _, _}, %{"name" => "api_tokens"} = entry, dumps, mode, _) do
    dump = Map.get(dumps, "api_tokens", "")

    result =
      if entry["row_count"] == 0,
        do: {0, []},
        else: {Rows.restore_tokens!(entry, dump, mode), []}

    release!(dump)
    result
  end

  def import!({:unconfined, _, _}, entry, dumps, mode, import_member),
    do: import!(nil, entry, dumps, mode, import_member)

  def import!(state, %{"name" => table} = entry, dumps, mode, import_member) do
    dump = Map.get(dumps, table, "")

    cond do
      is_nil(state) ->
        {import_member.(entry, dump, mode), []}

      # begin!/4 refused any credential row; a member that claimed none
      # still writes nothing.
      table in @credential_tables ->
        {release!(dump), []}

      state.enforce? and table in @observe_tables ->
        {release!(dump), []}

      entry["row_count"] == 0 ->
        {release!(dump), []}

      true ->
        result = Rows.import_member!(entry, dump, mode, state)
        release!(dump)
        result
    end
  end

  # As the engine's `release_member/1`: the member file is the engine's own
  # extraction path, deleted once read. Returns 0 rows for the skipped case.
  # sobelow_skip ["Traversal.FileModule"]
  defp release!(dump) do
    with {:file, path} <- dump, do: File.rm(path)
    0
  end

  @doc """
  Hook after the members land: put the operator columns back, and name the rows
  the bundle carried that were not written (`:withheld`, and per user-bound
  table `:withheld_user_rows`, only when there are any) and what `:enforce`
  would have done (`:confinement_observed`).
  """
  def settle!(stats, nil), do: stats
  def settle!(stats, {:unconfined, _, _}), do: stats

  def settle!(stats, state) do
    carried = settle_workspace_row!(state)
    landed = stats.tables

    withheld =
      for %{"name" => t, "row_count" => n} <- state.manifest["tables"] || [],
          is_integer(n) and n > Map.get(landed, t, 0),
          into: %{},
          do: {t, n - Map.get(landed, t, 0)}

    would_withhold =
      for t <- @observe_tables,
          not state.enforce? and Map.get(landed, t, 0) > 0,
          into: %{},
          do: {t, Map.get(landed, t)}

    {reset, would_reset} = if state.enforce?, do: {carried, []}, else: {[], carried}

    observed = %{
      would_withhold: would_withhold,
      would_refuse: state.issues,
      would_reset: would_reset
    }

    user_rows = Rows.take_user_rows()

    stats
    |> put_unless_empty(:withheld, withheld, withheld == %{})
    |> put_unless_empty(:withheld_columns, %{"workspaces" => reset}, reset == [])
    |> put_unless_empty(:withheld_user_rows, user_rows, user_rows == %{})
    |> put_unless_empty(
      :confinement_observed,
      observed,
      would_withhold == %{} and state.issues == [] and would_reset == []
    )
  end

  defp put_unless_empty(map, _key, _value, true), do: map
  defp put_unless_empty(map, key, value, false), do: Map.put(map, key, value)

  @doc """
  After the import committed: one log line and one audit row naming the
  withheld user-bound rows and what `:enforce` would have done. A no-op when
  there is nothing to report. Never raises.
  """
  def record(%{manifest: manifest} = stats, principal)
      when is_map_key(stats, :confinement_observed) or is_map_key(stats, :withheld_user_rows) or
             is_map_key(stats, :withheld_columns) do
    actor = principal && Map.get(principal, :id)
    ws_id = manifest["workspace_id"]
    none = %{would_withhold: %{}, would_refuse: [], would_reset: []}
    seen = Map.get(stats, :confinement_observed, none)
    user_rows = Map.get(stats, :withheld_user_rows, %{})
    columns = Map.get(stats, :withheld_columns, %{})

    Logger.warning(
      "workspace_import_confinement actor=#{actor || "none"} workspace_id=#{ws_id} " <>
        "withheld_user_rows=#{inspect(user_rows)} withheld_columns=#{inspect(columns)} " <>
        "would_withhold=#{inspect(seen.would_withhold)} would_refuse=#{inspect(seen.would_refuse)} " <>
        "would_reset=#{inspect(seen.would_reset)}"
    )

    Barkpark.Audit.emit(%{
      category: "access",
      action: @action,
      subject: ws_id,
      actor_type: "api_token",
      actor_id: actor,
      workspace_id: ws_id,
      metadata: %{
        "withheld_user_rows" => user_rows,
        "withheld_columns" => columns,
        "would_withhold" => seen.would_withhold,
        "would_reset" => seen.would_reset,
        "would_refuse" => Enum.map(seen.would_refuse, &Map.new(&1, fn {k, v} -> {"#{k}", v} end))
      }
    })

    :ok
  rescue
    error -> Logger.error("import confinement record failed: #{Exception.message(error)}")
  end

  def record(_stats, _principal), do: :ok

  # ── Workspace row ───────────────────────────────────────────────────────────

  # A new workspace (`prior` nil) lands in no organization, and in `:enforce`
  # its `@new_columns` go back to their defaults; an existing one keeps what it
  # had. Returns the `@new_columns` a new workspace's row carried. Column
  # names come from the fixed lists; values are bind params.
  # sobelow_skip ["SQL.Query"]
  defp settle_workspace_row!(%{manifest: manifest, prior: prior, enforce?: enforce?}) do
    ws = Ecto.UUID.dump!(Rows.ws_id!(manifest))
    carried = if prior, do: [], else: carried_columns(ws)

    {cols, values} =
      cond do
        prior ->
          {@operator_columns, Enum.map(@operator_columns, &prior[&1])}

        enforce? ->
          {["organization_id" | carried], [nil | Enum.map(carried, &default_of/1)]}

        true ->
          {["organization_id"], [nil]}
      end

    sets =
      cols
      |> Enum.with_index(2)
      |> Enum.map_join(", ", fn {col, i} -> "#{Rows.qi(col)} = $#{i}" end)

    Repo.query!("UPDATE workspaces SET #{sets} WHERE id = $1::uuid", [ws | values])
    carried
  end

  defp default_of("suspended"), do: false
  defp default_of(_col), do: nil

  # The `@new_columns` holding something other than their default.
  # sobelow_skip ["SQL.Query"]
  defp carried_columns(ws) do
    tests =
      Enum.map_join(@new_columns, ", ", fn
        "suspended" -> "COALESCE(suspended, false)"
        col -> "#{Rows.qi(col)} IS NOT NULL"
      end)

    case Repo.query!("SELECT #{tests} FROM workspaces WHERE id = $1::uuid", [ws]).rows do
      [row] -> for {col, true} <- Enum.zip(@new_columns, row), do: col
      [] -> []
    end
  end

  # sobelow_skip ["SQL.Query"]
  defp read_operator_columns(ws_id) do
    cols = Enum.map_join(@operator_columns, ", ", &Rows.qi/1)

    case Repo.query!("SELECT #{cols} FROM workspaces WHERE id = $1::uuid", [
           Ecto.UUID.dump!(ws_id)
         ]) do
      %{rows: [row]} -> Map.new(Enum.zip(@operator_columns, row))
      %{rows: []} -> nil
    end
  end

  defp seated_users(ws_id) do
    Repo.query!(
      """
      SELECT u.id::text FROM users u
      WHERE EXISTS (
        SELECT 1 FROM workspace_memberships m
        WHERE m.workspace_id = $1::uuid AND m.principal_type = 'user' AND m.principal_id = u.id
      )
      ORDER BY u.id FOR KEY SHARE
      """,
      [Ecto.UUID.dump!(ws_id)]
    ).rows
    |> List.flatten()
  end

  # ── Target admin ────────────────────────────────────────────────────────────

  # Merge only: a same-slug workspace under another id is the shell the
  # engine's PDS-D9 adopt branch would delete and replace. One with any seat
  # or token is somebody's workspace: replacing it needs its admin in every
  # mode. Only an ownerless shell (what `ensure_default_scope` seeds) stays
  # observe-first.
  defp shell_issue(_manifest, _ws_id, :clean, _grant), do: nil

  defp shell_issue(manifest, ws_id, :merge, grant) do
    case Repo.query!(
           "SELECT id::text, EXISTS (SELECT 1 FROM workspace_memberships m WHERE m.workspace_id = w.id) " <>
             "OR EXISTS (SELECT 1 FROM api_tokens a WHERE a.workspace_id = w.id) " <>
             "FROM workspaces w WHERE w.slug = $1 AND w.id <> $2::uuid",
           [manifest["workspace_slug"], Ecto.UUID.dump!(ws_id)]
         ).rows do
      [[shell_id, owned?]] ->
        issue = admin_issue(grant, shell_id, "replace")
        if issue && owned?, do: refuse_target!(issue), else: issue

      [] ->
        nil
    end
  end

  defp admin_issue({principal_id, principal_type}, ws_id, verb) do
    kind = if principal_type == "user", do: :user, else: :api_token

    case TenancyAuth.membership(principal_id, ws_id, kind) do
      %Membership{role: role} when role in ["owner", "admin"] -> nil
      _ -> %{workspace_id: ws_id, verb: verb}
    end
  end

  defp admin_issue(nil, ws_id, verb), do: %{workspace_id: ws_id, verb: verb}

  defp refuse_target!(%{workspace_id: ws_id, verb: verb}) do
    raise Barkpark.Tenancy.WorkspaceBundle.InvalidBundleError,
      code: "invalid_bundle",
      message:
        "this bundle would #{verb} existing workspace #{ws_id}, which the caller does not " <>
          "administer. Only its admins, or a listed instance operator, may do that."
  end
end
