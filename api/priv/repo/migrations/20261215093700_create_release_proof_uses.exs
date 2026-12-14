defmodule Barkpark.Repo.Migrations.CreateReleaseProofUses do
  use Ecto.Migration

  def change do
    # Global and permanent. A project deletion must never free a spent proof.
    create table(:release_proof_uses, primary_key: false) do
      add :proof_id, :text, primary_key: true
      add :project_id, :text, null: false
      add :dataset, :text, null: false
      add :release_id, :text, null: false
      add :receipt, :text, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end
end
