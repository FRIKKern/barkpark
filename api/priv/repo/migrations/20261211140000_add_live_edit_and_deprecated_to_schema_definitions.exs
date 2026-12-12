defmodule Barkpark.Repo.Migrations.AddLiveEditAndDeprecatedToSchemaDefinitions do
  @moduledoc """
  Two Sanity document-type keys on a schema (gh-27014, gh-26682):

    * `live_edit` (`liveEdit` on the wire): every write to the type lands on
      the published document, with no draft (`Barkpark.Content.LiveEdit`).
      `false` (every existing schema) is today's draft-then-publish behaviour.
    * `deprecated` (`{reason}`): the type is on its way out. Stored and served
      back; a studio shows the reason and leaves the type out of "Create new".
      NULL (every existing schema) is not deprecated.

  Additive: a constant default needs no table rewrite and there is no
  backfill. `change` reverses to two column drops.
  """
  use Ecto.Migration

  def change do
    alter table(:schema_definitions) do
      add :live_edit, :boolean, null: false, default: false
      add :deprecated, :map
    end
  end
end
