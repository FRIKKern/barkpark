defmodule BarkparkCloud.Repo.Migrations.AddAutoupdateHaltedReasonToFleetSettings do
  @moduledoc """
  What the rollout needs to stop at one server and say so.

    * `fleet_settings.autoupdate_halted_reason`: why it stopped, in words for the
      person who is to resume it. NULL when it runs, and when a person halted it.
    * `fleet_settings` is one row, by an index. It is there from now on, so that it
      can be locked. Of several, the oldest stays, halted if any of them was.
    * `barkparks.autoupdate_asked_release`: the release a server in flight was asked
      to update to. NULL when none is.

  A control plane that does not know the columns runs on as before.
  """
  use Ecto.Migration

  def up do
    alter table(:fleet_settings) do
      add :autoupdate_halted_reason, :text, null: true
    end

    alter table(:barkparks) do
      add :autoupdate_asked_release, :string, null: true
    end

    execute """
    UPDATE fleet_settings SET autoupdate_halted = true
    WHERE EXISTS (SELECT 1 FROM fleet_settings WHERE autoupdate_halted)
    """

    execute """
    DELETE FROM fleet_settings
    WHERE id <> (SELECT id FROM fleet_settings ORDER BY inserted_at, id LIMIT 1)
    """

    execute """
    INSERT INTO fleet_settings (id, autoupdate_halted, inserted_at, updated_at)
    SELECT gen_random_uuid(), false, now(), now()
    WHERE NOT EXISTS (SELECT 1 FROM fleet_settings)
    """

    execute "CREATE UNIQUE INDEX fleet_settings_one_row ON fleet_settings ((true))"
  end

  def down do
    execute "DROP INDEX fleet_settings_one_row"

    alter table(:barkparks) do
      remove :autoupdate_asked_release
    end

    alter table(:fleet_settings) do
      remove :autoupdate_halted_reason
    end
  end
end
