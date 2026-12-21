defmodule Barkpark.Repo.Migrations.AddFieldRevsToDocuments do
  use Ecto.Migration

  def change do
    alter table(:documents) do
      add :field_revs, :map, null: false, default: %{}
    end
  end
end
