defmodule Barkpark.Tenancy.WorkspaceTimeZoneTest do
  @moduledoc """
  #27947 — a workspace time zone must be a zone the IANA tz database knows
  (tzdata as shipped in the `tz` package), not just a name shaped like one.
  A shaped typo such as `"Europe/Olso"` used to be stored and then silently
  read as UTC by `"$today"`.
  """
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.Tenancy

  test "a shaped name the tz database does not know is refused before touching the row" do
    ws = create_workspace!("tz-typo-#{System.unique_integer([:positive])}")

    for typo <- ["Europe/Olso", "Europe/Oslo/Extra", "Mars/Olympus_Mons"] do
      assert {:error, :invalid_time_zone} = Tenancy.set_workspace_time_zone(ws, typo)
      refute Tenancy.time_zone_name?(typo)
    end

    assert Tenancy.workspace_time_zone(Tenancy.get_workspace_by_id(ws.id)) == nil
  end

  test "real IANA zones still pass, and nil still clears" do
    ws = create_workspace!("tz-real-#{System.unique_integer([:positive])}")

    for zone <- ["Europe/Oslo", "UTC", "America/Argentina/Buenos_Aires"] do
      assert {:ok, saved} = Tenancy.set_workspace_time_zone(ws, zone)
      assert Tenancy.workspace_time_zone(saved) == zone
    end

    assert {:ok, cleared} = Tenancy.set_workspace_time_zone(ws, nil)
    assert Tenancy.workspace_time_zone(cleared) == nil
  end

  test "a stored typo from before the check reads as unset, not as a zone" do
    ws = create_workspace!("tz-stale-#{System.unique_integer([:positive])}")
    stale = %{ws | settings: Map.put(ws.settings || %{}, "time_zone", "Europe/Olso")}
    assert Tenancy.workspace_time_zone(stale) == nil
  end
end
