defmodule Barkpark.Repo.Migrations.AddPluginManagedToContent do
  use Ecto.Migration

  @tables [:documents, :revisions, :mutation_events]

  def up do
    for table <- @tables do
      alter table(table) do
        add :plugin_managed, :boolean, default: false, null: false
      end
    end

    # Backfill ownership without changing snapshot payloads. The migration
    # transaction holds the table lock while the append-only trigger is disabled.
    execute("ALTER TABLE revisions DISABLE TRIGGER revisions_immutable")

    # Each snapshot carries its own type and can outlive the document.
    # The migration also runs when the plugin is absent.
    for table <- @tables do
      execute("UPDATE #{table} SET plugin_managed = true WHERE type = 'barkifact'")
    end

    execute("""
    DELETE FROM content_edges AS edge
    USING documents AS artifact
    WHERE artifact.type = 'barkifact'
      AND (edge.from_id = artifact.id OR edge.to_id = artifact.id)
    """)

    execute("ALTER TABLE revisions ENABLE TRIGGER revisions_immutable")
  end

  def down do
    for table <- @tables do
      alter table(table) do
        remove :plugin_managed
      end
    end
  end
end
