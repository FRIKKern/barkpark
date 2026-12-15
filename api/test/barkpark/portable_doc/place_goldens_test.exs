defmodule Barkpark.PortableDoc.PlaceGoldensTest do
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.{Patch, Render, Validate}
  alias Barkpark.PortableDoc.Render.{SectionLayout, Stylesheet}
  alias Mix.Tasks.Barkpark.PortableDoc.GenPdParity.Pack

  # The shared golden pack's copies, which `golden_pack_test.exs` holds equal to
  # their sources in `test/fixtures/portable_doc/place/`.
  @dir Path.join(Pack.dir(), "place")
  @stack %{style: :article, place_layout: :stack}
  @grid %{style: :article, place_layout: :grid}
  @scenes [
    {"01-hero", ["Wind at Alder Pass", "Flags at the ridge."]},
    {"02-text-image", ["Silt collects under the ledge.", "Pale silt beneath a stone ledge"]},
    {"03-cards", ["Rain gauge", "Wind ribbon", "Frost tray"]},
    {"04-actions", ["Open field map", "Read field notes"]},
    {"05-plate", ["Across the salt flats", "Salt fans across the basin."]},
    {"06-pinned",
     [
       "Reeds bend over the pool.",
       "A spare marker sits by the bank.",
       "A dark pool edged with reeds"
     ]},
    {"07-derived", ["Kiln shelf samples", "Two clay tiles cooled on the shelf."]},
    {"08-relations",
     [
       "Pebble marks from the shore",
       "Pale stones have dotted bands.",
       "Dark stones have smooth edges."
     ]},
    {"09-focal", ["Grass on the outer dune", "A grass tuft at the crest of a dune"]},
    {"10-nested",
     ["Creek log for dawn", "Water reaches the lower notch.", "The trail climbs past the bend."]}
  ]

  test "each place golden validates and renders in block order in explicit stack mode" do
    files =
      @dir |> Path.join("*.json") |> Path.wildcard() |> Enum.map(&Path.basename(&1, ".json"))

    assert files == Enum.map(@scenes, &elem(&1, 0))

    for {name, markers} <- @scenes do
      assert %{"version" => 1, "title" => title, "blocks" => blocks} = doc = read_golden(name)
      assert is_binary(title) and title != ""

      assert Enum.any?(
               blocks,
               &match?(%{"type" => "section", "layout" => %{"mode" => "place"}}, &1)
             )

      assert Validate.validate(doc) == :ok, name

      html = Render.render_blocks(blocks, @stack)
      assert html == Render.render_blocks(Enum.map(blocks, &as_stack/1), @stack), name
      assert_stack_order(html, markers)
    end
  end

  test "articles place each golden once in DOM order; email keeps the same source order" do
    for {name, markers} <- @scenes do
      blocks = read_golden(name)["blocks"]
      html = Render.render_blocks(blocks, @grid)
      assert html == Render.render_blocks(blocks, %{style: :article}), name
      assert html =~ "bp-place--wide", name
      assert html =~ "--bp-wide-cols:12", name
      assert html =~ "--bp-place-gap:var(--bp-space-sm,0.8rem)", name
      assert_marker_order(html, markers)
      assert_stack_order(Render.render_blocks(blocks, %{style: :email}), markers)
    end
  end

  test "locked frames switch at 768px with growing rows, per-frame areas, layers and image crops" do
    blocks = read_golden("06-pinned")["blocks"]
    html = Render.render_blocks(blocks, @grid)
    assert html =~ "bp-place--wide bp-place--compact"
    assert html =~ "--bp-wide-cols:12;--bp-compact-cols:4"
    assert html =~ "--bp-wide-area:1 / 7 / 4 / 13;--bp-wide-z:1;--bp-wide-focal:25% 50%"
    assert html =~ "--bp-compact-area:2 / 1 / 5 / 5;--bp-compact-z:1;--bp-compact-focal:75% 50%"

    css = Stylesheet.css()
    assert Render.render_document(blocks, @grid) =~ css
    assert css =~ "grid-auto-rows: minmax(var(--bp-place-row), auto)"
    assert css =~ "object-position: var(--bp-focal, center)"

    for {frame, query} <- [{"wide", "min-width: 768px"}, {"compact", "width < 768px"}] do
      assert css =~
               "@media (#{query}) {\n  .bp-paper-surface .bp-place--#{frame} {\n    display: grid;"

      assert css =~ "repeat(var(--bp-#{frame}-cols), minmax(0, 1fr))"
      assert css =~ "grid-area: var(--bp-#{frame}-area)"
      assert css =~ "z-index: var(--bp-#{frame}-z)"
      assert css =~ "order: var(--bp-#{frame}-order)"
      assert css =~ "--bp-focal: var(--bp-#{frame}-focal, center)"
    end
  end

  test "unlocked frames never borrow placements, even when the reference frame is locked" do
    [section] = read_golden("07-derived")["blocks"]
    path = ["layout", "frames", "wide"]
    html = Render.render_block(section, @grid)
    assert html =~ "bp-place--wide"
    refute html =~ "bp-place--compact"
    refute html =~ "--bp-compact-"

    for wide <- [
          Map.delete(get_in(section, path), "places"),
          %{"cols" => 12, "ref" => true, "places" => %{}}
        ] do
      unlocked = put_in(section, path, wide)
      assert SectionLayout.grid(unlocked) == nil

      assert_stack_order(Render.render_block(unlocked, @grid), [
        "Kiln shelf samples",
        "Two clay tiles cooled on the shelf."
      ])
    end

    [pinned] = read_golden("06-pinned")["blocks"]
    compact_only = put_in(pinned, path ++ ["places"], %{})
    html = Render.render_block(compact_only, @grid)
    refute html =~ "bp-place--wide"
    assert html =~ "bp-place--compact"
  end

  test "paint order uses row, column, z then source index, with unplaced children below all areas" do
    blocks =
      for id <- ~w(first second third fourth fifth sixth seventh),
          do: %{"type" => "paragraph", "id" => id, "text" => "Marker #{id}"}

    places = %{
      "first" => %{"area" => [2, 1, 6, 4], "z" => -1},
      "third" => %{"area" => [1, 2, 3, 4], "z" => -2},
      "fourth" => %{"area" => [1, 1, 2, 3], "z" => 3},
      "fifth" => %{"area" => [1, 1, 2, 3]},
      "sixth" => %{"area" => [1, 1, 2, 3], "z" => 0}
    }

    frame = %{"cols" => 3, "ref" => true, "places" => places}
    layout = %{"mode" => "place", "frames" => %{"wide" => frame}}
    section = %{"type" => "section", "id" => "scene", "blocks" => blocks, "layout" => layout}
    assert :ok = Validate.validate([section])
    html = Render.render_block(section, @grid)
    assert_marker_order(html, Enum.map(blocks, & &1["text"]))

    assert Regex.scan(~r/--bp-wide-order:(\d+)/, html, capture: :all_but_first) |> List.flatten() ==
             ~w(4 5 3 2 0 1 6)

    assert Regex.scan(~r/--bp-wide-z:(-?\d+)/, html, capture: :all_but_first) |> List.flatten() ==
             ~w(4 5 3 2 0 1 6)

    assert html =~ "--bp-wide-area:6 / 1 / auto / -1"
    assert html =~ "--bp-wide-area:7 / 1 / auto / -1"
  end

  test "overlapping cells paint by starting row and column before z or source order" do
    [section] = read_golden("09-focal")["blocks"]

    places = %{
      "dune-title" => %{"area" => [2, 2, 4, 5], "z" => -7},
      "dune-image" => %{"area" => [1, 1, 3, 4], "z" => 9}
    }

    section = put_in(section, ["layout", "frames", "wide", "places"], places)
    html = Render.render_block(section, @grid)
    assert html =~ "--bp-wide-order:1;--bp-wide-area:2 / 2 / 4 / 5;--bp-wide-z:1"
    assert html =~ "--bp-wide-order:0;--bp-wide-area:1 / 1 / 3 / 4;--bp-wide-z:0"
  end

  test "nested place sections compute independent visual orders" do
    html = Render.render_blocks(read_golden("10-nested")["blocks"], @grid)
    assert length(:binary.matches(html, "bp-place--wide")) == 2
    assert html =~ "--bp-wide-order:1;--bp-wide-area:2 / 1 / 3 / 13"
    assert html =~ "--bp-wide-order:0;--bp-wide-area:1 / 1 / 2 / 13"
  end

  test "a compact reference can use all 48 columns without affecting email order" do
    [section] = read_golden("09-focal")["blocks"]

    compact = %{
      "cols" => 48,
      "ref" => true,
      "places" => %{"dune-image" => %{"area" => [1, 1, 2, 49], "focal" => [0, 1]}}
    }

    section =
      section
      |> put_in(["layout", "frames"], %{"compact" => compact})
      |> put_in(["blocks", Access.at(0), "order"], 12)

    assert :ok = Validate.validate([section])
    html = Render.render_block(section, @grid)
    assert html =~ "--bp-compact-cols:48"
    assert html =~ "--bp-compact-area:1 / 1 / 2 / 49;--bp-compact-z:0;--bp-compact-focal:0% 100%"
    refute html =~ "bp-place--wide"

    assert_stack_order(Render.render_block(section, %{style: :email, place_layout: :grid}), [
      "Grass on the outer dune",
      "A grass tuft at the crest of a dune"
    ])
  end

  test "invalid stored v1 frames warn and safely stack without rewriting the layout" do
    [section] = read_golden("09-focal")["blocks"]
    wide = ["layout", "frames", "wide"]
    image = wide ++ ["places", "dune-image"]

    for legacy <- [
          put_in(section, wide ++ ["cols"], 49),
          put_in(section, wide ++ ["ref"], false),
          put_in(section, image ++ ["area"], [1, 1, 3, 14]),
          put_in(section, image ++ ["z"], "1;color:red"),
          put_in(section, image ++ ["focal"], [1.1, 0]),
          put_in(section, ["layout", "frames", "tablet"], %{"cols" => 4}),
          put_in(section, ["layout", "relations"], [%{"rel" => "follow", "block" => "dune-title"}])
        ] do
      assert {:error, _} = Validate.validate([legacy])
      assert Render.prepare_block(legacy, @grid)["layout"] == legacy["layout"]

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          html = Render.render_block(legacy, @grid)
          refute html =~ "color:red"

          assert_stack_order(html, [
            "Grass on the outer dune",
            "A grass tuft at the crest of a dune"
          ])
        end)

      assert log =~ "Invalid stored place layout"
    end
  end

  test "a 1.19-shaped patch batch on a place section keeps its layout" do
    assert %{"blocks" => [%{"layout" => before}]} = doc = read_golden("06-pinned")

    content = [%{"type" => "text", "value" => "Reeds lean over the pool."}]

    added = %{
      "id" => "reed-insert",
      "type" => "paragraph",
      "content" => [%{"type" => "text", "value" => "A ripple crosses the pool."}]
    }

    ops = [
      %{"op" => "patch-block", "id" => "reed-copy", "patch" => %{"content" => content}},
      %{"op" => "insert-after", "afterId" => "reed-copy", "block" => added},
      %{"op" => "remove-block", "id" => "reed-old-note"}
    ]

    assert {:ok, %{"blocks" => [section]} = patched} = Patch.apply_patches(doc, ops)

    expected =
      before
      |> update_in(["frames", "wide", "places"], &Map.delete(&1, "reed-old-note"))
      |> update_in(["frames", "compact", "places"], &Map.delete(&1, "reed-old-note"))

    assert Jason.encode!(section["layout"]) == Jason.encode!(expected)
    assert Validate.validate(patched) == :ok

    assert [
             %{"id" => "reed-copy", "content" => ^content},
             ^added,
             %{"id" => "reed-image"}
           ] = section["blocks"]

    html = Render.render_blocks(patched["blocks"], @stack)
    assert html == Render.render_block(as_stack(section), @stack)
    refute html =~ "A spare marker sits by the bank."

    markers = [
      "Reeds lean over the pool.",
      "A ripple crosses the pool.",
      "A dark pool edged with reeds"
    ]

    assert_stack_order(html, markers)
    grid = Render.render_block(section, @grid)
    refute grid =~ "A spare marker sits by the bank."
    assert_marker_order(grid, markers)
    assert grid =~ "--bp-wide-area:4 / 1 / auto / -1"
    assert grid =~ "--bp-compact-area:5 / 1 / auto / -1"
  end

  defp read_golden(name),
    do: @dir |> Path.join(name <> ".json") |> File.read!() |> Jason.decode!()

  defp as_stack(
         %{"type" => "section", "layout" => %{"mode" => "place"}, "blocks" => blocks} = section
       ) do
    assert SectionLayout.grid(section, :stack) == nil, section["id"]

    %{section | "layout" => %{"mode" => "stack"}, "blocks" => Enum.map(blocks, &as_stack/1)}
  end

  defp as_stack(%{"blocks" => blocks} = container),
    do: %{container | "blocks" => Enum.map(blocks, &as_stack/1)}

  defp as_stack(block), do: block

  defp assert_stack_order(html, markers) do
    refute html =~ "bp-place"
    refute html =~ "bp-section__grid"
    refute html =~ "display:grid"
    assert_marker_order(html, markers)
  end

  defp assert_marker_order(html, markers) do
    offsets =
      for marker <- markers do
        matches = :binary.matches(html, marker)
        assert length(matches) == 1, "expected one occurrence of #{inspect(marker)}"
        [{offset, _length}] = matches
        offset
      end

    assert offsets == Enum.sort(offsets), "expected block order #{inspect(markers)}"
  end
end
