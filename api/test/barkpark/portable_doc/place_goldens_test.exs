defmodule Barkpark.PortableDoc.PlaceGoldensTest do
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.{Patch, Render, Validate}
  alias Barkpark.PortableDoc.Render.SectionLayout
  alias Mix.Tasks.Barkpark.PortableDoc.GenPdParity.Pack

  # The shared golden pack's copies, which `golden_pack_test.exs` holds equal to
  # their sources in `test/fixtures/portable_doc/place/`.
  @dir Path.join(Pack.dir(), "place")
  @reader %{style: :article}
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

  test "each place golden validates and renders as a stack in block order" do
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

      html = Render.render_blocks(blocks, @reader)
      assert html == Render.render_blocks(Enum.map(blocks, &as_stack/1), @reader), name
      assert_stack_order(html, markers)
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

    html = Render.render_blocks(patched["blocks"], @reader)
    assert html == Render.render_block(as_stack(section), @reader)
    refute html =~ "A spare marker sits by the bank."

    assert_stack_order(html, [
      "Reeds lean over the pool.",
      "A ripple crosses the pool.",
      "A dark pool edged with reeds"
    ])
  end

  defp read_golden(name),
    do: @dir |> Path.join(name <> ".json") |> File.read!() |> Jason.decode!()

  defp as_stack(
         %{"type" => "section", "layout" => %{"mode" => "place"}, "blocks" => blocks} = section
       ) do
    assert SectionLayout.grid(section) == nil, section["id"]

    %{section | "layout" => %{"mode" => "stack"}, "blocks" => Enum.map(blocks, &as_stack/1)}
  end

  defp as_stack(%{"blocks" => blocks} = container),
    do: %{container | "blocks" => Enum.map(blocks, &as_stack/1)}

  defp as_stack(block), do: block

  defp assert_stack_order(html, markers) do
    refute html =~ "bp-section__grid"
    refute html =~ "display:grid"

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
