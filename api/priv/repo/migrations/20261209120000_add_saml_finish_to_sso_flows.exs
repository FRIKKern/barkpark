defmodule Barkpark.Repo.Migrations.AddSamlFinishToSsoFlows do
  use Ecto.Migration

  def change do
    alter table(:sso_flows) do
      add :saml_finish, :text
    end
  end
end
