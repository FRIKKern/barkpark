defmodule Barkpark.Repo.Migrations.AddSelfMintedToApiTokens do
  use Ecto.Migration

  # Whether the token's owner user minted it. Set only at mint time; every row
  # that exists before this migration reads false.
  def change do
    alter table(:api_tokens) do
      add :self_minted, :boolean, null: false, default: false
    end
  end
end
