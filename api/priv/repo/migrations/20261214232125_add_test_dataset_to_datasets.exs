defmodule Barkpark.Repo.Migrations.AddTestDatasetToDatasets do
  use Ecto.Migration

  def change do
    alter table(:datasets) do
      add :test_dataset, :boolean, null: false, default: false
    end
  end
end
