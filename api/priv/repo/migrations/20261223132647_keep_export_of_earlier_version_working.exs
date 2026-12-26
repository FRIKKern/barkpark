defmodule Barkpark.Repo.Migrations.KeepExportOfEarlierVersionWorking do
  @moduledoc """
  Lets the workspace export of an EARLIER version read this database.

  A server that goes back to its earlier version keeps the newer database. That
  version's export finds its tables in the live schema, and stops on one it has
  no rule for. Two tables stopped every export there:

    * `release_proof_uses` has a column named `dataset` and no `workspace_id`,
      which that export takes for a workspace's own table. The ledger is global,
      so the column is renamed to `dataset_slug`.
    * `proposal_rejections` could only be traced to its workspace through its
      proposal. It gets its own `workspace_id`, filled from the proposal, as the
      other proposal tables have.

  `workspace_bundle_earlier_version_test.exs` fails when a new table does this
  again.

  No row is removed in either direction. Going down drops only the copied
  `workspace_id`, which the proposal still holds.

  ## Rows with no proposal

  The foreign key to `document_proposals` can be `NOT VALID`, so this does not
  assume that every row has its proposal. A row without one is kept with an
  empty `workspace_id`, and the number of them is logged. The check is
  `NOT VALID` for their sake: it holds for every row written from now on.
  """
  use Ecto.Migration

  require Logger

  def up do
    # The lock the foreign key below needs, taken first. A workspace being
    # deleted holds `workspaces` and then wants `proposal_rejections`; taking
    # them in the other order could deadlock with it.
    execute "LOCK TABLE workspaces IN SHARE ROW EXCLUSIVE MODE"

    alter table(:proposal_rejections) do
      add :workspace_id, :binary_id
    end

    execute """
    UPDATE proposal_rejections r
    SET workspace_id = p.workspace_id
    FROM document_proposals p
    WHERE p.id = r.proposal_id
    """

    alter table(:proposal_rejections) do
      modify :workspace_id, references(:workspaces, type: :binary_id, on_delete: :delete_all)
    end

    create constraint(:proposal_rejections, :proposal_rejections_workspace_required,
             check: "workspace_id IS NOT NULL",
             validate: false
           )

    create index(:proposal_rejections, [:workspace_id])

    rename table(:release_proof_uses), :dataset, to: :dataset_slug

    flush()

    %{rows: [[empty]]} =
      repo().query!("SELECT count(*) FROM proposal_rejections WHERE workspace_id IS NULL")

    if empty > 0 do
      Logger.warning(
        "proposal_rejections: #{empty} with no proposal, kept with an empty workspace_id."
      )
    end
  end

  def down do
    # Dropping the foreign key locks `workspaces` too. First, as in `up`.
    execute "LOCK TABLE workspaces IN ACCESS EXCLUSIVE MODE"

    alter table(:proposal_rejections) do
      remove :workspace_id
    end

    rename table(:release_proof_uses), :dataset_slug, to: :dataset
  end
end
