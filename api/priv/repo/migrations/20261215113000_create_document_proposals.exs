defmodule Barkpark.Repo.Migrations.CreateDocumentProposals do
  use Ecto.Migration

  def change do
    create table(:document_proposals, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :workspace_id, references(:workspaces, type: :binary_id, on_delete: :delete_all),
        null: false

      # Keep the original scope for replay after publish or discard removes the draft.
      add :project_id, :binary_id, null: false
      add :dataset, :string, null: false
      add :type, :string, null: false
      add :doc_id, :string, null: false
      add :document_id, references(:documents, type: :binary_id, on_delete: :nilify_all)

      add :actor, :map, null: false
      add :base_rev, :string, null: false
      add :rows, {:array, :map}, null: false
      add :expires, :utc_datetime_usec, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:document_proposals, [:workspace_id, :document_id])
    create index(:document_proposals, [:document_id])

    # Approval creates a separate receipt. The text a reviewer saw cannot be swapped.
    execute """
            CREATE FUNCTION immutable_document_proposal() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              IF pg_trigger_depth() > 1 AND OLD.document_id IS NOT NULL AND NEW.document_id IS NULL
                 AND to_jsonb(NEW) - 'document_id' = to_jsonb(OLD) - 'document_id'
                 AND NOT EXISTS (SELECT 1 FROM documents WHERE id = OLD.document_id) THEN
                RETURN NEW;
              END IF;
              RAISE EXCEPTION 'document proposals are immutable';
            END;
            $$
            """,
            "DROP FUNCTION immutable_document_proposal()"

    execute """
            CREATE TRIGGER immutable_document_proposal BEFORE UPDATE ON document_proposals
            FOR EACH ROW EXECUTE FUNCTION immutable_document_proposal()
            """,
            "DROP TRIGGER immutable_document_proposal ON document_proposals"

    create table(:proposal_changesets, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :workspace_id, references(:workspaces, type: :binary_id, on_delete: :delete_all),
        null: false

      add :proposal_id, references(:document_proposals, type: :binary_id, on_delete: :delete_all),
        null: false

      # Discarding a draft fork must not re-arm its published base's proposal.
      add :document_id, references(:documents, type: :binary_id, on_delete: :nilify_all)
      add :doc_id, :string, null: false
      add :rev_after, :string, null: false
      add :rows, {:array, :map}, null: false
      add :approved_by, :string, null: false
      add :apply_key, :binary, null: false
      add :undo_key, :binary
      add :undone_by, :string
      add :undo_rev, :string
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:proposal_changesets, [:proposal_id])
    create index(:proposal_changesets, [:document_id])
    create index(:proposal_changesets, [:workspace_id])
  end
end
