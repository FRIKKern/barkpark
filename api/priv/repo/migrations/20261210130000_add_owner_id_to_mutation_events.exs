defmodule Barkpark.Repo.Migrations.AddOwnerIdToMutationEvents do
  @moduledoc """
  The owner of the row an event describes, for `owner_scoped` types
  (barkpark#36447 R2). Once a row is deleted, or a draft is folded into its
  published twin, nothing else records who owned it, so a tombstone could
  not be held to its owner. Nullable, no default, no backfill: a
  metadata-only ALTER on Postgres 11+. Events written before it stay NULL
  and are treated as owner-unknown (fail closed) by the readers.
  """
  use Ecto.Migration

  def change do
    alter table(:mutation_events) do
      add :owner_id, :binary_id
    end
  end
end
