defmodule Barkpark.Repo.Migrations.AddDecompoundToSearchSurfaceConfig do
  use Ecto.Migration

  @moduledoc """
  #23006. Turns decompounding on or off per search surface.

  With `decompound` on, a query word that is a part of a compound rule
  (`kind = "decompound"` rows in `search_synonyms`) also matches the compound:
  `bok` finds `barnebok`. Off by default, so every existing surface searches
  exactly as before. Additive: one column with a default, no backfill.
  """

  def change do
    alter table(:search_surface_config) do
      add :decompound, :boolean, null: false, default: false
    end
  end
end
