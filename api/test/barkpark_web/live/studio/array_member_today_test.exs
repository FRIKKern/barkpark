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
  @dataset "production"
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

  # New Year's Eve 23:30 UTC: Oslo is already in 2027.
  @new_year ~U[2026-12-31 23:30:00Z]

  test "$today.year in a member's initialValue reads the zone across New Year" do
    year = %{
      "name" => "rader",
      "type" => "arrayOf",
      "of" => [
        %{"name" => "rad", "type" => "object", "initialValue" => %{"aar" => "$today.year"}}
      ]
    }

    [oslo] = Fields.add_row([], year, "rad", false, %{now: @new_year, zone: "Europe/Oslo"})
    [utc] = Fields.add_row([], year, "rad", false, %{now: @new_year, zone: "Etc/UTC"})
    assert {oslo["aar"], utc["aar"]} == {"2027", "2026"}
  end

  test "nested arrays: $today resolves at any depth of a new member's start" do
    outer = %{
      "name" => "blokker",
      "type" => "arrayOf",
      "of" => [
        %{
          "name" => "blokk",
          "type" => "object",
          "initialValue" => %{"rader" => [%{"dato" => "$today", "inner" => ["$today.year"]}]}
        }
      ]
    }

    [row] = Fields.add_row([], outer, "blokk", false, %{now: @new_year, zone: "Europe/Oslo"})
    assert row["rader"] == [%{"dato" => "2027-01-01", "inner" => ["2027"]}]
  end

  describe "a locked (readOnly) member field that starts from $today" do
    setup do
      ws = create_workspace!("array-today-lock-#{System.unique_integer([:positive])}")
      {:ok, _} = Tenancy.set_workspace_time_zone(ws.id, "Europe/Oslo")
      project = Barkpark.TenancyFixtures.create_project!(ws)
      scope = [workspace_id: ws.id, project_id: project.id]
      lock = fn name -> %{"name" => name, "type" => "string", "readOnly" => true} end

      rad = %{
        "name" => "rad",
        "type" => "object",
        "initialValue" => %{"dato" => "$today", "aar" => "$today.year"},
        "fields" => [lock.("dato"), lock.("aar"), %{"name" => "tittel", "type" => "string"}]
      }

      rader = %{"name" => "rader", "type" => "arrayOf", "of" => [rad]}

      blokker = %{
        "name" => "blokker",
        "type" => "arrayOf",
        "of" => [
          %{
            "name" => "blokk",
            "type" => "object",
            "fields" => [%{"name" => "tittel", "type" => "string"}, rader]
          }
        ]
      }

      # Locked once the item is stored: its `_key` is set (a parent-scoped condition).
      notater = %{
        "name" => "notater",
        "type" => "arrayOf",
        "of" => [
          %{
            "name" => "notat",
            "type" => "object",
            "fields" => [
              %{
                "name" => "merknad",
                "type" => "string",
                "readOnly" => %{"field" => "_key", "operator" => "non_empty", "scope" => "parent"}
              }
            ]
          }
        ]
      }

      # The whole member is readOnly: no editor adds one.
      faste = %{
        "name" => "faste",
        "type" => "arrayOf",
        "of" => [
          %{
            "name" => "fast",
            "type" => "object",
            "readOnly" => true,
            "initialValue" => %{"tittel" => "Fast", "dato" => "$today"},
            "fields" => [
              %{"name" => "tittel", "type" => "string"},
              %{"name" => "dato", "type" => "string"}
            ]
          }
        ]
      }

      type = "today_lock_#{System.unique_integer([:positive])}"

      {:ok, _} =
        Barkpark.Content.upsert_schema(
          %{
            "name" => type,
            "title" => type,
            "visibility" => "public",
            "fields" => [rader, blokker, notater, faste]
          },
          @dataset,
          scope
        )

      old = %{"_key" => "old", "_type" => "rad", "dato" => "2026-01-01", "aar" => "2026"}
      doc = save!(type, %{"rader" => [old]}, scope)
      clock = Barkpark.Content.Today.later([ws.id], now: @new_year)
      locks = [desk_field_locks: true, now: @new_year] ++ scope

      %{
        type: type,
        doc: doc,
        old: old,
        rader: rader,
        blokker: blokker,
        notater: notater,
        faste: faste,
        clock: clock,
        locks: locks
      }
    end

    test "a new member saves with its resolved start; a changed value is still refused", c do
      [old, new] = Fields.add_row([c.old], c.rader, "rad", false, c.clock)
      assert %{"dato" => "2027-01-01", "aar" => "2027"} = new
      assert {:ok, saved} = save(c, %{"rader" => [old, new]})
      assert saved.content["rader"] == [old, new]

      # Stored now: editing the new member's locked date, or the old one's, is refused.
      assert {:error, {:read_only_fields, ["rader.dato"]}} =
               save(c, %{"rader" => [old, %{new | "dato" => "2026-12-31"}]})

      assert {:error, {:read_only_fields, ["rader.dato"]}} =
               save(c, %{"rader" => [%{old | "dato" => "2027-01-01"}, new]})
    end

    test "a new member whose locked field differs from its start is refused", c do
      [old, new] = Fields.add_row([c.old], c.rader, "rad", false, c.clock)

      # The UTC year, not the workspace's.
      assert {:error, {:read_only_fields, ["rader.aar"]}} =
               save(c, %{"rader" => [old, %{new | "aar" => "2026"}]})

      # The literal token is not today.
      assert {:error, {:read_only_fields, ["rader.dato"]}} =
               save(c, %{"rader" => [old, %{new | "dato" => "$today"}]})
    end

    test "a parent-scoped lock reads no stored item on add, and the stored item after", c do
      [notat] = Fields.add_row([], c.notater, "notat", false, c.clock)
      notat = Map.put(notat, "merknad", "Skrevet ved opprettelse")
      assert {:ok, _} = save(c, %{"rader" => [c.old], "notater" => [notat]})

      assert {:error, {:read_only_fields, ["notater.merknad"]}} =
               save(c, %{"rader" => [c.old], "notater" => [%{notat | "merknad" => "Endret"}]})
    end

    test "a member-level readOnly refuses an added member, even one left as it started", c do
      [fast] = Fields.add_row([], c.faste, "fast", false, c.clock)
      assert %{"tittel" => "Fast", "dato" => "2027-01-01"} = fast

      assert {:error, {:read_only_fields, ["faste"]}} =
               save(c, %{"rader" => [c.old], "faste" => [fast]})
    end

    test "a new member inside a new member (nested arrays) saves with its start", c do
      [blokk] = Fields.add_row([], c.blokker, "blokk", false, c.clock)
      blokk = Map.put(blokk, "rader", Fields.add_row([], c.rader, "rad", false, c.clock))
      assert {:ok, _} = save(c, %{"rader" => [c.old], "blokker" => [blokk]})

      [rad] = blokk["rader"]
      edited = %{blokk | "rader" => [%{rad | "aar" => "1999"}]}

      assert {:error, {:read_only_fields, ["blokker.rader.aar"]}} =
               save(c, %{"rader" => [c.old], "blokker" => [edited]})
    end
  end

  test "a just-added row opens; a $today field holding another date (typed, or stored) does not" do
    member = %{
      raw: %{"name" => "rad", "initialValue" => %{"dato" => "$today", "aar" => "$today.year"}}
    }

    today = Barkpark.Content.Today.date(%{now: DateTime.utc_now(), zone: "Etc/UTC"})
    year = String.slice(today, 0, 4)
    row = %{"_type" => "rad", "_key" => "k", "dato" => today, "aar" => year}

    assert BarkparkWeb.Components.Fields.ArrayField.fresh_row?(member, row)

    refute BarkparkWeb.Components.Fields.ArrayField.fresh_row?(member, %{
             row
             | "dato" => "2020-01-01"
           })

    refute BarkparkWeb.Components.Fields.ArrayField.fresh_row?(member, %{row | "aar" => "1999"})
  end

  defp save!(type, content, scope) do
    {:ok, doc} =
      Barkpark.Content.upsert_document(type, attrs(content), @dataset, scope)

    doc
  end

  defp save(c, content),
    do: Barkpark.Content.upsert_document(c.type, attrs(content), @dataset, c.locks)

  defp attrs(content),
    do: %{"doc_id" => "drafts.today-lock", "title" => "T", "content" => content}

  defp socket(ws),
    do: %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, current_workspace: ws}}
end
