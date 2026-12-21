defmodule Barkpark.Repo.Migrations.AddPaperContentTitleToMutationEvents do
  use Ecto.Migration

  # Old snapshots cannot distinguish a content title from the column.
  # Leave them NULL and bound the wait for the event table's write lock.
  def up do
    execute("SET LOCAL lock_timeout = '5s'")

    alter table(:mutation_events) do
      add :paper_content_title, :text
    end
  end

  def down do
    execute("SET LOCAL lock_timeout = '5s'")

    alter table(:mutation_events) do
      remove :paper_content_title
    end
  end
end
