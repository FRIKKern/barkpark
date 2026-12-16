defmodule BarkparkWeb.Studio.ArrayMemberTodayTest do
  @moduledoc """
  task-4a676e4c83835f8f: a new array member starts from its `of[].initialValue`
  (Sanity's member `initialValue`), and `"$today"` in it, or in a subfield's
  `default`, is today in the workspace's zone, as a new document's
  `initial_values` are (`Content.Today`). barkpark-studio's
  `fixtures/today-cases.json` row "array member: …" holds the same answer.
  """
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.StudioLive.Handlers.{ArrayItems, Fields}

  # 23:30 UTC on the 20th: Oslo (UTC+1) is already on the 21st.
  @oslo %{now: ~U[2026-11-20 23:30:00Z], zone: "Europe/Oslo"}
  @start %{"dato" => "$today", "tittel" => "Ny rad"}
  @fields [%{"name" => "dato", "type" => "date"}, %{"name" => "tittel", "type" => "string"}]

  @one %{
    "name" => "rader",
    "type" => "arrayOf",
    "of" => %{"type" => "composite", "initialValue" => @start, "fields" => @fields}
  }

  @several %{
    "name" => "rader",
    "type" => "array",
    "of" => [
      %{"name" => "rad", "type" => "composite", "initialValue" => @start, "fields" => @fields},
      %{"name" => "annen", "type" => "composite", "fields" => @fields}
    ]
  }

  test "one member: Add item starts from of.initialValue, $today in the workspace zone" do
    assert Fields.add_row([], @one, nil, false, @oslo) == [
             %{"dato" => "2026-11-21", "tittel" => "Ny rad"}
           ]
  end

  test "several members: the chosen member's initialValue, with _type and a fresh _key" do
    [row] = Fields.add_row([], @several, "rad", false, @oslo)
    assert %{"_type" => "rad", "_key" => key} = row
    assert key =~ ~r/\A[0-9a-f]{12}\z/
    assert Map.drop(row, ["_type", "_key"]) == %{"dato" => "2026-11-21", "tittel" => "Ny rad"}
  end

  test "a subfield default of $today resolves too; UTC reads the 20th" do
    field = %{
      "name" => "rader",
      "type" => "arrayOf",
      "of" => %{
        "type" => "composite",
        "fields" => [%{"name" => "dato", "type" => "date", "default" => "$today"}]
      }
    }

    utc = %{@oslo | zone: "Etc/UTC"}
    assert Fields.add_row([], field, nil, false, utc) == [%{"dato" => "2026-11-20"}]
  end

  test "only the new row is resolved: a stored \"$today\" text in another row stays" do
    stored = [%{"dato" => "2026-01-01", "tittel" => "$today"}]

    assert Fields.add_row(stored, @one, nil, false, @oslo) ==
             stored ++ [%{"dato" => "2026-11-21", "tittel" => "Ny rad"}]
  end

  test "insert_row (Add item before/after a row) resolves $today too" do
    stored = [%{"dato" => "2026-01-01", "tittel" => "A"}]
    next = ArrayItems.apply_op("insert_row", stored, 0, @one, %{}, false, @oslo)
    assert hd(next) == %{"dato" => "2026-11-21", "tittel" => "Ny rad"}
    assert tl(next) == stored
  end

  test "the editor's clock reads its workspace zone, else UTC" do
    ws = create_workspace!("array-today-#{System.unique_integer([:positive])}")
    {:ok, ws} = Tenancy.set_workspace_time_zone(ws.id, "Europe/Oslo")
    now = [now: ~U[2026-11-20 23:30:00Z]]

    [row] = Fields.add_row([], @one, nil, false, Fields.today(socket(ws), now))
    assert row["dato"] == "2026-11-21"

    [row] = Fields.add_row([], @one, nil, false, Fields.today(socket(nil), now))
    assert row["dato"] == "2026-11-20"
  end

  defp socket(ws),
    do: %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, current_workspace: ws}}
end
