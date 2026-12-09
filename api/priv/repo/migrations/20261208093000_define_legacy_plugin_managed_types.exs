defmodule Barkpark.Repo.Migrations.DefineLegacyPluginManagedTypes do
  use Ecto.Migration

  def change do
    # Keep the historical types from the original ownership backfill available
    # to restores and exports on instances that have no plugin code installed.
    execute(
      """
      CREATE FUNCTION bp_legacy_plugin_managed_types() RETURNS text[]
      LANGUAGE sql IMMUTABLE PARALLEL SAFE
      AS $$ SELECT ARRAY['barkifact']::text[] $$
      """,
      "DROP FUNCTION bp_legacy_plugin_managed_types()"
    )
  end
end
