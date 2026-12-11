defmodule Barkpark.Repo.Migrations.CreateAppPairings do
  @moduledoc """
  A phone app pairs with a code its user approves in Studio
  (`Barkpark.Auth.AppPairings`). One row per pairing, alive for ten minutes.

  The code and the app's poll secret are stored only as SHA-256 hashes. The
  minted token is never stored here, only its id once the app has collected it.

  No `workspace_id` column and no foreign key to `workspaces`: a pairing is
  account state, not workspace content, so a workspace bundle never carries it
  (`Barkpark.Tenancy.WorkspaceBundle.Catalog` pins it as non-tenant).
  `approved_workspace_id` names the workspace the approver chose; it has no
  foreign key, and a collect re-checks the approver's seat there.

  `approved_session_id` names the approver's login session. It has no foreign
  key either: a collect mints only while that session exists and is neither
  revoked nor expired, so a removed session reads as a refusal.

  `started_network` is the starting request's network, coarse (an IPv4 /24 or
  an IPv6 /48), for the confirm screen. The full address is never stored.
  """
  use Ecto.Migration

  def change do
    create table(:app_pairings, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :code_hash, :string, null: false
      add :secret_hash, :string, null: false
      add :device_name, :string, null: false
      add :started_network, :string
      add :status, :string, null: false, default: "pending"
      add :failed_attempts, :integer, null: false, default: 0
      add :approved_by_user_id, references(:users, type: :binary_id, on_delete: :delete_all)
      add :approved_session_id, :binary_id
      add :approved_workspace_id, :binary_id
      add :api_token_id, :binary_id
      add :expires_at, :utc_datetime_usec, null: false
      add :approved_at, :utc_datetime_usec
      add :collected_at, :utc_datetime_usec

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:app_pairings, [:code_hash])
    create index(:app_pairings, [:status, :expires_at])
    create index(:app_pairings, [:approved_by_user_id])

    create constraint(:app_pairings, :app_pairings_status,
             check: "status IN ('pending', 'approved', 'collected', 'locked')"
           )
  end
end
