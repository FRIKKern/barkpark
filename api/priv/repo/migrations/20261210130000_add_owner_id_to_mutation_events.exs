defmodule Barkpark.Repo.Migrations.AddOwnerIdToMutationEvents do
  @moduledoc """
  The owner of the row an event describes, for `owner_scoped` types
  (barkpark#36447). Once a row is deleted, or a draft is folded into its
  published twin, nothing else records who owned it, so a tombstone could
  not be held to its owner.

    * `owner_id` — the row's owner, NULL for an unowned row.
    * `owner_recorded` — true on every event written after this migration,
      so a NULL `owner_id` there means "unowned" (visible to every member,
      as `Scope.scope_to_owner/2` shows the live row). Events written before
      it read false: owner unknown, and the readers fail closed.

  Nullable / constant default, no backfill: metadata-only on Postgres 11+.
  `ADD COLUMN` still takes ACCESS EXCLUSIVE on a table every document write
  inserts into, so `lock_timeout` bounds the wait instead of queueing writes
  behind a stuck ALTER; rerun the migration if it times out.
  """
  use Ecto.Migration

  def up do
    execute("SET LOCAL lock_timeout = '5s'")

    alter table(:mutation_events) do
      add :owner_id, :binary_id
      add :owner_recorded, :boolean, null: false, default: false
    end
  end

  def down do
    execute("SET LOCAL lock_timeout = '5s'")

    alter table(:mutation_events) do
      remove :owner_recorded
      remove :owner_id
    end
  end
end
