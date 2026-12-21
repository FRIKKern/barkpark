defmodule Barkpark.Repo.Migrations.CreateOperatorTokenIds do
  use Ecto.Migration

  # #36511: the instance's own part of the operator token-id list. An admin
  # token rotation or recovery moves an operator slot from the old token id to
  # the new one here, so BARKPARK_OPERATOR_TOKEN_IDS needs no edit. No foreign
  # key to api_tokens: a key would make this a workspace descendant, and a
  # workspace bundle must never carry operator status.
  def change do
    create table(:operator_token_ids, primary_key: false) do
      add :token_id, :binary_id, primary_key: true
      add :state, :string, null: false
      add :replaces_token_id, :binary_id
      # The env id the chain started from. A listed row counts only while this
      # id is still in BARKPARK_OPERATOR_TOKEN_IDS.
      add :root_token_id, :binary_id, null: false
      add :via, :string, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:operator_token_ids, [:root_token_id])

    create constraint(:operator_token_ids, :operator_token_ids_state_check,
             check: "state IN ('listed', 'retired')"
           )

    create constraint(:operator_token_ids, :operator_token_ids_via_check,
             check: "via IN ('rotation', 'recovery')"
           )
  end
end
