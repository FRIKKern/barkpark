defmodule Barkpark.Tenancy.WorkspaceBundleEarlierVersionTest do
  @moduledoc """
  A server that goes back to its earlier version keeps the newer database. That
  version's workspace export must still work on it.

  The export finds its tables in the live schema, and stops the whole export on
  one it has no rule for. So a new table here can break the export there, and
  nothing in this version's own tests would show it.

  The two queries and the two lists below are copied from the oldest versions
  still supported (`WorkspaceBundle.Catalog`). When support for them ends, copy
  them again from the oldest one left. Never add a table here to make this test
  pass: the version it speaks for cannot learn about it.

  Two things it does not see: a column that the earlier export joins on and that
  is renamed or removed here, and a new table meant for a development copy, which
  the earlier version always leaves out of one.
  """
  use Barkpark.DataCase, async: false

  # Tables reached through a foreign key, with no `workspace_id` of their own,
  # that the earlier export knows how to join to their workspace.
  @known_through_parent ~w(
    chat_runtime_usage_receipts content_edges cycle_build_plans
    cycle_release_gate_captures cycle_release_gate_consumptions
    cycle_release_paper_candidates cycle_release_public_smokes datasets
    document_popularity document_view_days
    epic_assignment_results epic_assignment_runtime_attempts epic_assignment_tasks
    epic_benchmark_attempts plugin_doc_state role_permissions task_edges
    token_sessions webhook_deliveries
  )

  # Tables with a `dataset` column and no `workspace_id` that it knows.
  @known_by_dataset ~w(authoring_exemptions preview_token_jti shares)

  # Tables that name their workspace only by slug. It exports `shares` that way,
  # and leaves any other out without a word.
  @known_by_slug ~w(shares)

  test "the export of the oldest versions still supported can read every table" do
    assert unreadable() == [], message(unreadable())
  end

  test "a new table with a `dataset` column and no workspace is caught" do
    Repo.query!("CREATE TABLE zzz_new (id uuid PRIMARY KEY, dataset text)")
    assert unreadable() == ["zzz_new"]
    assert message(["zzz_new"]) =~ "cannot read: zzz_new"

    Repo.query!("ALTER TABLE zzz_new RENAME COLUMN dataset TO dataset_slug")
    assert unreadable() == []
  end

  test "a new table that reaches its workspace only through its parent is caught" do
    Repo.query!(
      "CREATE TABLE zzz_child (id uuid PRIMARY KEY, project_id uuid REFERENCES projects (id))"
    )

    assert unreadable() == ["zzz_child"]

    Repo.query!("ALTER TABLE zzz_child ADD COLUMN workspace_id uuid REFERENCES workspaces (id)")
    assert unreadable() == []
  end

  test "a new table that names its workspace in another way is caught" do
    Repo.query!("CREATE TABLE zzz_slug (id uuid PRIMARY KEY, workspace_slug text)")
    assert unreadable() == ["zzz_slug"]
    Repo.query!("DROP TABLE zzz_slug")

    # The export compares the column with a uuid, so text stops it.
    Repo.query!("CREATE TABLE zzz_text (id uuid PRIMARY KEY, workspace_id text)")
    assert unreadable() == ["zzz_text"]
  end

  defp unreadable do
    [
      through_parent() -- @known_through_parent,
      by_dataset() -- @known_by_dataset,
      by_slug() -- @known_by_slug,
      by_other_than_uuid()
    ]
    |> Enum.concat()
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp message(tables) do
    """
    The workspace export of the oldest versions still supported cannot read: #{Enum.join(tables, ", ")}

    A server that goes back to one of them keeps this database. Every workspace
    export there would then stop, until the server is updated again.

    Change the new table, not this test:
      * It belongs to a workspace: give it its own `workspace_id` (uuid, NOT
        NULL, foreign key to `workspaces`, ON DELETE CASCADE).
      * It belongs to the whole server: do not call a column `dataset`. Use
        `dataset_slug`.

    Migration 20261223132647 did both, for two tables.
    """
  end

  defp through_parent do
    tables("""
    WITH RECURSIVE fk(child) AS (
      SELECT cl.relname
      FROM pg_constraint c
      JOIN pg_class cl ON cl.oid = c.conrelid
      JOIN pg_class pl ON pl.oid = c.confrelid
      WHERE c.contype = 'f' AND pl.relname = 'workspaces'
      UNION
      SELECT cl.relname
      FROM pg_constraint c
      JOIN pg_class cl ON cl.oid = c.conrelid
      JOIN pg_class pl ON pl.oid = c.confrelid
      JOIN fk ON pl.relname = fk.child
      WHERE c.contype = 'f'
    )
    SELECT DISTINCT child FROM fk
    WHERE child NOT IN (
      SELECT table_name FROM information_schema.columns
      WHERE table_schema = 'public' AND column_name = 'workspace_id'
    )
    """)
  end

  defp by_dataset do
    tables("""
    SELECT table_name FROM information_schema.columns
    WHERE table_schema = 'public' AND column_name = 'dataset'
      AND table_name NOT IN (
        SELECT table_name FROM information_schema.columns
        WHERE table_schema = 'public' AND column_name = 'workspace_id'
      )
    """)
  end

  defp by_slug do
    tables("""
    SELECT table_name FROM information_schema.columns
    WHERE table_schema = 'public' AND column_name = 'workspace_slug'
      AND table_name NOT IN (
        SELECT table_name FROM information_schema.columns
        WHERE table_schema = 'public' AND column_name = 'workspace_id'
      )
    """)
  end

  defp by_other_than_uuid do
    tables("""
    SELECT table_name FROM information_schema.columns
    WHERE table_schema = 'public' AND column_name = 'workspace_id' AND data_type <> 'uuid'
    """)
  end

  defp tables(sql), do: sql |> Repo.query!() |> Map.fetch!(:rows) |> List.flatten()
end
