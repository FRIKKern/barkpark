defmodule Barkpark.Repo.Migrations.AddSeatScopeToApiTokens do
  use Ecto.Migration

  def change do
    alter table(:api_tokens) do
      add :seat_scope, :string
    end

    create constraint(:api_tokens, :api_tokens_seat_scope_check,
             check: """
             seat_scope IS NULL OR (
               seat_scope = 'workspace_admin'
               AND permissions IS NOT NULL
               AND permissions = ARRAY['read', 'write']::varchar[]
               AND expires_at IS NOT NULL
             )
             """
           )
  end
end
