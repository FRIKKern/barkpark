defmodule Barkpark.PortableDoc.PlaceLayoutSpecTest do
  @moduledoc """
  A section's `layout.mode: "place"` (frames, places, relations, pin) through
  the generated block schema and `Validate.PlaceLayout`: a well-formed place
  section validates, malformed ones are refused at a stable code and path, and
  every layout that validated before still does.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Validate

  @goldens Path.expand("../../../priv/portable_doc/goldens/blocks", __DIR__)

  defp section(layout) do
    %{
      "type" => "section",
      "id" => "s1",
      "blocks" => [
        %{"type" => "paragraph", "id" => "a", "text" => "Lead"},
        %{"type" => "image", "id" => "b", "src" => "b.png", "alt" => "B"}
      ],
      "layout" => layout
    }
  end

  defp place(changes \\ fn layout -> layout end) do
    %{
      "mode" => "place",
      "grid" => %{"row" => "md", "gap" => "sm"},
      "frames" => %{
        "wide" => %{
          "cols" => 12,
          "ref" => true,
          "places" => %{
            "a" => %{"area" => [1, 1, 2, 7], "z" => 0},
            "b" => %{"area" => [1, 7, 3, 13], "z" => 1, "focal" => [0.5, 0.25]}
          }
        },
        "compact" => %{"cols" => 4, "pin" => %{"by" => "editor", "reason" => "hand-set"}}
      },
      "relations" => [
        %{"rel" => "lead", "block" => "a"},
        %{"rel" => "align", "blocks" => ["a", "b"], "edge" => "top"}
      ]
    }
    |> changes.()
  end

  defp validate(layout), do: Validate.validate(%{"blocks" => [section(layout)]})

  defp refused(layout),
    do:
      layout
      |> validate()
      |> then(fn {:error, errors} -> Enum.map(errors, &{&1.code, &1.path}) end)

  test "a minimal place section validates" do
    assert validate(place()) == :ok

    assert validate(%{"mode" => "place", "frames" => %{"wide" => %{"cols" => 1, "ref" => true}}}) ==
             :ok
  end

  test "an area of 3 numbers is refused" do
    layout = place(&put_in(&1, ["frames", "wide", "places", "a", "area"], [1, 1, 2]))
    assert refused(layout) == [{:value_not_allowed, "/blocks/0/layout/frames/wide/places/a/area"}]
  end

  test "a frame without cols is refused" do
    layout = place(&update_in(&1, ["frames", "compact"], fn f -> Map.delete(f, "cols") end))
    assert refused(layout) == [{:missing_required_field, "/blocks/0/layout/frames/compact/cols"}]
  end

  test "an unknown rel is refused" do
    layout = place(&put_in(&1, ["relations"], [%{"rel" => "follow", "block" => "a"}]))
    assert refused(layout) == [{:value_not_allowed, "/blocks/0/layout/relations/0/rel"}]
  end

  test "two ref frames, or none, are refused" do
    two = place(&put_in(&1, ["frames", "compact", "ref"], true))
    none = place(&put_in(&1, ["frames", "wide", "ref"], false))
    assert refused(two) == [{:value_not_allowed, "/blocks/0/layout/frames"}]
    assert refused(none) == [{:value_not_allowed, "/blocks/0/layout/frames"}]
  end

  test "a place out of range, a short align and a lead with no block are refused" do
    layout =
      place(fn layout ->
        layout
        |> put_in(["frames", "wide", "places", "b", "focal"], [0.5, 2])
        |> put_in(["frames", "wide", "places", "a", "area"], [0, 1, 2, 7])
        |> put_in(["relations"], [
          %{"rel" => "lead"},
          %{"rel" => "align", "blocks" => ["a"], "edge" => "top"}
        ])
      end)

    assert refused(layout) == [
             {:value_not_allowed, "/blocks/0/layout/frames/wide/places/a/area/0"},
             {:value_not_allowed, "/blocks/0/layout/frames/wide/places/b/focal/1"},
             {:missing_required_field, "/blocks/0/layout/relations/0/block"},
             {:value_not_allowed, "/blocks/0/layout/relations/1/blocks"}
           ]
  end

  test "a place for a block the section does not hold is refused" do
    layout =
      place(
        &put_in(&1, ["frames", "wide", "places", "ghost"], %{"area" => [3, 1, 4, 7], "z" => 2})
      )

    assert refused(layout) == [{:value_not_allowed, "/blocks/0/layout/frames/wide/places/ghost"}]
  end

  test "an area out of order or wider than its frame is refused" do
    backwards = place(&put_in(&1, ["frames", "wide", "places", "a", "area"], [2, 7, 1, 1]))
    too_wide = place(&put_in(&1, ["frames", "wide", "places", "b", "area"], [1, 7, 3, 14]))

    assert refused(backwards) == [
             {:value_not_allowed, "/blocks/0/layout/frames/wide/places/a/area"}
           ]

    assert refused(too_wide) == [
             {:value_not_allowed, "/blocks/0/layout/frames/wide/places/b/area"}
           ]
  end

  test "every layout that is not a place layout validates as before" do
    assert validate(%{"mode" => "grid", "tracks" => 3, "gap" => "md"}) == :ok
    assert validate(%{"mode" => "masonry", "frames" => 7}) == :ok
    assert validate(%{}) == :ok
  end

  test "every section in goldens/blocks still validates unchanged" do
    sections =
      for file <- Path.wildcard(Path.join(@goldens, "*.json")),
          section <- sections(file |> File.read!() |> Jason.decode!() |> Map.get("input")),
          do: section

    assert sections != []
    for section <- sections, do: assert(Validate.validate(%{"blocks" => [section]}) == :ok)
  end

  defp sections(%{"type" => "section"} = block),
    do: [block | block |> Map.values() |> Enum.flat_map(&sections/1)]

  defp sections(map) when is_map(map), do: map |> Map.values() |> Enum.flat_map(&sections/1)
  defp sections(list) when is_list(list), do: Enum.flat_map(list, &sections/1)
  defp sections(_value), do: []
end
