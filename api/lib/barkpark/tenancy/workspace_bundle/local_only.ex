defmodule Barkpark.Tenancy.WorkspaceBundle.LocalOnly do
  @moduledoc """
  What belongs to this database alone and never travels in a workspace bundle,
  in any import mode (clean or merge; an operator's import or a confined one,
  observed or enforced).

  * **A table: `workspace_access_requests`.** An access request is an ask a
    person makes in this workspace, decided by its admins. An import does not
    carry access requests; people ask again. The target's own requests stay
    exactly as they were. The export still writes the table into the bundle,
    so the bundle format is unchanged; the import leaves those rows out and
    says how many in its result, `access_requests_left_out` (0 when the bundle
    held none).
  * **Columns: `seat_change`** on `workspace_memberships` and on
    `workspace_access_requests`. The seat change stamp is set by this
    database alone (task-018e79d8734a1b08). The export leaves these
    columns out. An import refuses a `workspace_memberships` member that
    names `seat_change` (`invalid_bundle`); a `workspace_access_requests`
    member is left out whole, whatever columns it names, so nothing it
    carries lands.
  * **Column: `paper_title_attestation`** on `documents`. Only a local write
    can attest that the title matches the body. The export keeps the original
    document layout. Imports reject a supplied attestation and clear any old
    one on overwrite, so readers check the imported body.
  * **Column: `xact_id`** on `mutation_events`, the id of the transaction
    that wrote the event (barkpark#36447). A transaction id means nothing in
    another database, and a foreign one could sort ahead of this database's
    own and stall the changed-since feed. The export leaves it out, an
    import refuses a member that names it, and each imported row takes the
    column default: the import's own transaction id.
  * **A column: `self_minted`** on `api_tokens`, set by this database alone
    when it mints a token (`Barkpark.Auth.SelfMinted`). The export leaves it
    out and an import refuses an `api_tokens` member that names it
    (`invalid_bundle`), so every token row an import inserts takes the
    column's default, false. A merge never overwrites an existing token row;
    `update_set/3` still sets the column to false, as defence in depth.
  * **A trigger: `workspace_memberships_seat_change`**, the one setter of a
    seat's stamp, `ENABLE ALWAYS` so it fires under
    `session_replication_role = replica` too. The import turns user triggers
    off on every member table (`DISABLE TRIGGER USER`);
    `disable_user_triggers!/2` turns this one back on by name in the same
    breath, so every seat row the import writes gets a new stamp from this
    database. `ENABLE TRIGGER USER` at the end would leave it plain enabled,
    so `enable_user_triggers!/2` sets it back to `ENABLE ALWAYS`.

  The engine calls `disable_user_triggers!/2` once, `import!/5` per member (in
  place of `ImportConfinement.import!/5`), `settle!/3` after the members land,
  and `enable_user_triggers!/2` once. The export asks `columns/1`.
  """

  alias Barkpark.Repo
  alias Barkpark.Tenancy.WorkspaceBundle.{ImportConfinement, InvalidBundleError}

  @access_requests "workspace_access_requests"
  @memberships "workspace_memberships"
  @tables [@access_requests]
  @columns %{
    "documents" => ["paper_title_attestation"],
    @memberships => ["seat_change"],
    @access_requests => ["seat_change"],
    "mutation_events" => ["xact_id"],
    "api_tokens" => ["self_minted"]
  }
  # What a merge sets a local-only column to on a row it overwrites.
  @on_overwrite %{
    "documents" => [~s("paper_title_attestation" = NULL)],
    "api_tokens" => [~s("self_minted" = false)]
  }
  @keep_seat_trigger "ALTER TABLE public.workspace_memberships ENABLE ALWAYS TRIGGER workspace_memberships_seat_change"

  @doc "Tables an import never writes."
  @spec tables() :: [String.t()]
  def tables, do: @tables

  @doc "Columns of `table` that a bundle never carries."
  @spec columns(String.t()) :: [String.t()]
  def columns(table), do: Map.get(@columns, table, [])

  @doc """
  `alter!.(live, "DISABLE")` (the engine's `DISABLE TRIGGER USER` on every
  member table), then the seat-stamp trigger back to `ENABLE ALWAYS` by name
  when `workspace_memberships` is a member.
  """
  def disable_user_triggers!(live, alter!), do: alter_then_keep!(live, alter!, "DISABLE")

  @doc "`alter!.(live, \"ENABLE\")`, then the seat-stamp trigger back to `ENABLE ALWAYS`."
  def enable_user_triggers!(live, alter!), do: alter_then_keep!(live, alter!, "ENABLE")

  defp alter_then_keep!(live, alter!, action) do
    alter!.(live, action)

    if @memberships in live, do: Repo.query!(@keep_seat_trigger, [])
    :ok
  end

  @doc """
  The `DO UPDATE SET` list of a merge upsert of `cols` into `table`: each
  column from `EXCLUDED`, `qi` quoting the names, then any local-only column
  set back to the value this database gives a row it did not write itself.
  """
  @spec update_set(String.t(), [String.t()], (String.t() -> String.t())) :: String.t()
  def update_set(table, cols, qi) do
    # When an older bundle replaces a snapshot, EXCLUDED supplies NULL for
    # the omitted title. Never keep the previous snapshot's title.
    cols =
      if table == "mutation_events" and "document" in cols and "paper_content_title" not in cols,
        do: ["paper_content_title" | cols],
        else: cols

    Enum.map(cols, &"#{qi.(&1)} = EXCLUDED.#{qi.(&1)}")
    |> Kernel.++(Map.get(@on_overwrite, table, []))
    |> Enum.join(", ")
  end

  @doc "Refuse local-only columns before staging any member that will be restored."
  def check_columns!(manifest) do
    for %{"name" => table} = entry <- manifest["tables"],
        table not in @tables,
        carried = local_columns_in(entry),
        carried != [] do
      raise InvalidBundleError,
        code: "invalid_bundle",
        message:
          "#{table} carries #{Enum.join(carried, ", ")}, which only this database " <>
            "sets; a workspace bundle never holds it"
    end

    :ok
  end

  @doc "Skip local-only tables and pass other members to the import hook."
  def import!(confined, %{"name" => table} = entry, dumps, mode, import_member) do
    if table in @tables do
      {release!(Map.get(dumps, table, "")), []}
    else
      ImportConfinement.import!(confined, entry, dumps, mode, import_member)
    end
  end

  defp local_columns_in(%{"name" => table} = entry) do
    case entry["columns"] do
      cols when is_list(cols) -> Enum.filter(columns(table), &(&1 in cols))
      _ -> []
    end
  end

  @doc """
  Hook after the members land: `ImportConfinement.settle!/2`, then the count of
  access requests the bundle carried and the import left out.
  """
  def settle!(stats, confined, manifest) do
    stats
    |> ImportConfinement.settle!(confined)
    |> Map.put(:access_requests_left_out, row_count(manifest, @access_requests))
  end

  defp row_count(manifest, table) do
    Enum.find_value(manifest["tables"] || [], 0, fn
      %{"name" => ^table, "row_count" => n} when is_integer(n) -> n
      _ -> nil
    end)
  end

  # As the engine's `release_member/1`: the member file is the engine's own
  # extraction path, deleted once read.
  # sobelow_skip ["Traversal.FileModule"]
  defp release!(dump) do
    with {:file, path} <- dump, do: File.rm(path)
    0
  end
end
