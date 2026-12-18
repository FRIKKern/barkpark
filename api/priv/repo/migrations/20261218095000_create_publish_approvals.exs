defmodule Barkpark.Repo.Migrations.CreatePublishApprovals do
  use Ecto.Migration

  def change do
    # Preserve the decision after either document or proposal is deleted.
    create table(:publish_approvals, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :workspace_id, :uuid
      add :project_id, :uuid
      add :dataset, :text, null: false
      add :type, :text, null: false
      add :doc_id, :text, null: false
      add :draft_id, :uuid, null: false
      add :draft_rev, :text, null: false
      add :base_rev, :text
      add :published_rev, :text, null: false
      add :diff_digest, :text, null: false
      add :result_hash, :text, null: false
      add :actor_kind, :text, null: false
      add :actor_id, :text, null: false
      add :proposal_id, :uuid
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:publish_approvals, [:published_rev])
  end
end
