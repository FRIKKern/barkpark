defmodule BarkparkWeb.Studio.RowPathTest do
  # task-7248f171e93b95db: a row string at any depth, by its index path, and
  # found again by its rows' `_key`s.
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.StudioLive.Handlers.RowConfirmed
  alias BarkparkWeb.Studio.StudioLive.Handlers.RowPath

  @item %{
    "type" => "composite",
    "name" => "item",
    "fields" => [
      %{"name" => "label", "type" => "string"},
      %{"name" => "kind", "type" => "string", "options" => %{"list" => ["a"]}}
    ]
  }

  @row %{
    "type" => "composite",
    "name" => "row",
    "fields" => [
      %{"name" => "note", "type" => "string"},
      %{"name" => "items", "type" => "arrayOf", "of" => [@item]},
      %{
        "name" => "meta",
        "type" => "composite",
        "fields" => [%{"name" => "caption", "type" => "text"}]
      }
    ]
  }

  @schema %{fields: [%{"name" => "rows", "type" => "arrayOf", "of" => [@row]}]}

  @form %{
    "rows" => [
      %{
        "_key" => "r1",
        "_type" => "row",
        "note" => "n1",
        "meta" => %{"caption" => "c1"},
        "items" => [
          %{"_key" => "i1", "_type" => "item", "label" => "l1", "kind" => "a"},
          %{"_type" => "item", "label" => "keyless"},
          %{"_key" => "i3", "_type" => "item", "label" => "l3"},
          %{"_key" => "i3", "_type" => "item", "label" => "twice"}
        ]
      },
      %{"_type" => "row", "note" => "keyless", "items" => [%{"_key" => "i9", "label" => "x"}]}
    ]
  }

  test "each free-text string of a keyed row, a row inside it, and an object inside it" do
    assert Enum.sort(RowPath.units(@schema, @form)) == [
             ["rows", 0, "items", 0, "label"],
             ["rows", 0, "meta", "caption"],
             ["rows", 0, "note"]
           ]
  end

  test "a keyed path swaps each index for its row's _key, and finds it again after a move" do
    kp = RowPath.keyed(@form, ["rows", 0, "items", 0, "label"])
    assert kp == ["rows", {:key, "r1"}, "items", {:key, "i1"}, "label"]

    moved = update_in(@form, ["rows", Access.at(0), "items"], &Enum.reverse/1)
    assert RowPath.find(moved, kp) == ["rows", 0, "items", 3, "label"]
    assert RowPath.get(moved, kp) == "l1"
  end

  test "a missing, keyless or doubled row has no keyed path, and finds nothing" do
    assert RowPath.keyed(@form, ["rows", 0, "items", 1, "label"]) == nil
    assert RowPath.keyed(@form, ["rows", 7, "note"]) == nil
    assert RowPath.keyed(@form, ["title"]) == nil
    assert RowPath.get(@form, ["rows", {:key, "r1"}, "items", {:key, "i3"}, "label"]) == nil
    assert RowPath.get(@form, ["rows", {:key, "gone"}, "note"]) == nil
  end

  test "a top-level row's string is bound to its row and subfield, as before" do
    assert RowPath.bound(["rows", {:key, "r1"}, "note"]) == {"r1", "note"}

    assert RowConfirmed.oks(@form, [["rows", 0, "note"]]) == %{
             "doc[rows][0].note" => RowConfirmed.digest("r1", "note", "n1")
           }
  end

  test "a nested string is bound to each of its rows, so no other row's digest matches" do
    {k, sub} = RowPath.bound(["rows", {:key, "r1"}, "items", {:key, "i1"}, "label"])
    assert sub == "label"
    refute k == "i1"
    refute k == "r1"

    assert RowPath.bound(["rows", {:key, "r1"}, "meta", "caption"]) == {"r1", "meta.caption"}
  end
end
