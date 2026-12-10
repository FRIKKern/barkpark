defmodule Barkpark.Repo.Migrations.AddAllowIdpInitiatedToSamlConnections do
  use Ecto.Migration

  def change do
    alter table(:saml_connections) do
      add :allow_idp_initiated, :boolean, null: false, default: true
    end

    execute(
      "ALTER TABLE saml_connections ALTER COLUMN allow_idp_initiated SET DEFAULT false",
      "ALTER TABLE saml_connections ALTER COLUMN allow_idp_initiated SET DEFAULT true"
    )
  end
end
