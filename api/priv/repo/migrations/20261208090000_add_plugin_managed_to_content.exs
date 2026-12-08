defmodule Barkpark.Repo.Migrations.AddPluginManagedToContent do
  use Ecto.Migration

  def change do
    for table <- [:documents, :revisions, :mutation_events] do
      alter table(table) do
        add :plugin_managed, :boolean, default: false, null: false
      end
    end
  end
end
