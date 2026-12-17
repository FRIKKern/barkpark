defmodule Barkpark.Repo.Migrations.RecordProposalDecisions do
  use Ecto.Migration

  def change do
    # The original proposal and its text remain immutable.
    create table(:proposal_rejections, primary_key: false) do
      add :proposal_id, references(:document_proposals, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :rejected_by, :string, null: false
      add :rejected_at, :utc_datetime_usec, null: false
      add :reason, :text
    end

    alter table(:proposal_changesets) do
      add :published_rev, :string
      add :published_by, :string
      add :published_at, :utc_datetime_usec
    end

    create index(:document_proposals, [:workspace_id, :project_id, :dataset, :type, :inserted_at],
             name: :document_proposals_scope_index
           )
  end
end
