defmodule Barkpark.Repo.Migrations.BindProposalSessions do
  use Ecto.Migration

  def change do
    alter table(:api_tokens) do
      add :token_class, :string
      add :project_id, references(:projects, type: :binary_id, on_delete: :delete_all)
    end

    create constraint(:api_tokens, :proposal_session_scope,
             check: """
             token_class IS NULL OR (
               token_class = 'b3_propose' AND kind = 'api'
               AND workspace_id IS NOT NULL AND project_id IS NOT NULL
               AND dataset_bound IS TRUE AND dataset IS NOT NULL AND dataset <> ''
               AND expires_at IS NOT NULL AND permissions IS NOT NULL
               AND permissions::text[] = ARRAY['read', 'propose', 'chat']
             )
             """
           )
  end
end
