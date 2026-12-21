defmodule Barkpark.PortableDoc.BpmlSectionLayoutTest do
  @moduledoc """
  A section's `layout` in BPML (`Bpml.SectionLayout`): every layout-bearing
  golden reads back as the value it printed from, the write wall lets a
  laid-out section be edited and keeps its layout, and an edited place layout
  meets the arrangement verbs' seam 1 gate.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Bpml
  alias Barkpark.PortableDoc.Bpml.{SectionLayout, UnprintableError, WriteWall}
  alias Barkpark.PortableDoc.Patch
  alias Mix.Tasks.Barkpark.PortableDoc.GenPdParity.Pack

  @place_dir Path.join(Pack.dir(), "place")
  @grid_golden Path.expand("../../support/fixtures/pd-parity/section.golden.json", __DIR__)

  # The goldens holding an `image`, which BPML does not spell.
  @image_goldens ~w(01-hero 02-text-image 05-plate 06-pinned 09-focal)

  defp golden(name),
    do: @place_dir |> Path.join(name <> ".json") |> File.read!() |> Jason.decode!()

  defp golden_names,
    do:
      @place_dir
      |> Path.join("*.json")
      |> Path.wildcard()
      |> Enum.map(&Path.basename(&1, ".json"))

  # Every section holding a layout, at any depth.
  defp laid_out(%{"type" => "section", "layout" => _} = s), do: [s | laid_out(s["blocks"])]
  defp laid_out(%{"blocks" => blocks}), do: laid_out(blocks)
  defp laid_out(%{"child" => child}), do: laid_out(child)
  defp laid_out(list) when is_list(list), do: Enum.flat_map(list, &laid_out/1)
  defp laid_out(_other), do: []

  # An image swapped for a paragraph under its id, so its section prints whole.
  defp printable(%{"type" => "image", "id" => id}),
    do: %{"id" => id, "type" => "paragraph", "content" => [%{"type" => "text", "value" => id}]}

  defp printable(%{"type" => "figure", "child" => child} = figure),
    do: %{figure | "child" => printable(child)}

  defp printable(%{"blocks" => blocks} = block),
    do: %{block | "blocks" => Enum.map(blocks, &printable/1)}

  defp printable(block), do: block

  defp round_trip(blocks) do
    bpml = Bpml.print_blocks(blocks)
    {bpml, Bpml.parse_blocks(bpml)}
  end

  describe "round trip" do
    test "every layout in every place golden reads back as the value it printed from" do
      names = golden_names()
      assert length(names) == 10, inspect(names)

      for name <- names, section <- laid_out(golden(name)["blocks"]) do
        layout = section["layout"]
        tree = SectionLayout.tree(layout)
        assert tree != nil, "#{name}: #{section["id"]} has a layout BPML does not print"
        assert SectionLayout.decode(tree) == {:ok, layout}, name
      end
    end

    test "every place golden without an image: parse(print(blocks)) == blocks, and print is a fixed point" do
      for name <- golden_names() -- @image_goldens do
        blocks = golden(name)["blocks"]
        {bpml, parsed} = round_trip(blocks)
        assert bpml =~ "<layout mode=\"place\">", name
        assert parsed == {:ok, blocks}, name
        assert Bpml.print_blocks(blocks) == bpml, name
        assert Bpml.print_blocks(elem(parsed, 1)) == bpml, name
      end
    end

    test "the five image goldens still do not print; their layouts do once the image is a paragraph" do
      for name <- @image_goldens do
        blocks = golden(name)["blocks"]

        assert_raise UnprintableError, ~r/"image"/, fn -> Bpml.print_blocks(blocks) end

        swapped = Enum.map(blocks, &printable/1)
        {bpml, parsed} = round_trip(swapped)
        assert parsed == {:ok, swapped}, name
        assert Bpml.print_blocks(elem(parsed, 1)) == bpml, name
      end
    end

    test "the pinned golden's layout prints its pin, both frames, focal points and relation" do
      [section] = golden("06-pinned")["blocks"] |> Enum.map(&printable/1)
      bpml = Bpml.print_blocks([section])

      expected = """
      <section id="pinned">
        <layout mode="place">
          <grid row="md" gap="sm"/>
          <frame name="wide" cols="12" ref="true">
            <places>
              <place id="reed-copy" area="1,1,3,7" z="0"/>
              <place id="reed-image" area="1,7,4,13" z="0" focal="0.25,0.5"/>
              <place id="reed-old-note" area="3,1,4,7" z="0"/>
            </places>
          </frame>
          <frame name="compact" cols="4">
            <pin by="editor" reason="Keep the pool above the bank note."/>
            <places>
              <place id="reed-copy" area="1,1,2,5" z="0"/>
              <place id="reed-image" area="2,1,5,5" z="0" focal="0.75,0.5"/>
              <place id="reed-old-note" area="5,1,6,5" z="0"/>
            </places>
          </frame>
          <relations>
            <relation rel="lead" block="reed-copy"/>
          </relations>
        </layout>
      """

      assert String.starts_with?(bpml, expected), bpml
    end

    test "a grid-mode layout is the bare element" do
      section = @grid_golden |> File.read!() |> Jason.decode!() |> Map.fetch!("input")
      tree = SectionLayout.tree(section["layout"])
      assert tree == {"layout", [{"mode", "grid"}, {"gap", "md"}, {"tracks", "2"}], [], nil}
      assert SectionLayout.decode(tree) == {:ok, section["layout"]}
    end

    test "an empty places map and an empty relation list stay what they are" do
      layout = %{
        "mode" => "place",
        "frames" => %{"wide" => %{"cols" => 12, "ref" => true, "places" => %{}}},
        "relations" => []
      }

      section = %{"id" => "s", "type" => "section", "layout" => layout, "blocks" => []}
      {bpml, parsed} = round_trip([section])
      assert bpml =~ "<places/>"
      assert bpml =~ "<relations/>"
      assert parsed == {:ok, [section]}
    end

    test "a section without a layout prints as before" do
      section = %{"id" => "s", "type" => "section", "blocks" => []}
      assert Bpml.print_blocks([section]) == ~s(<section id="s"/>\n)
    end

    test "a layout BPML cannot spell is left out whole, never half printed" do
      base = golden("07-derived")["blocks"] |> hd() |> Map.fetch!("layout")

      for {why, layout} <- [
            {"an unknown key", Map.put(base, "bleed", true)},
            {"an unknown place key",
             put_in(base, ["frames", "wide", "places", "kiln-copy", "tilt"], 3)},
            {"a number stored as a string", put_in(base, ["frames", "wide", "cols"], "12")},
            {"an id holding a comma",
             Map.put(base, "relations", [
               %{"rel" => "align", "blocks" => ["a,b", "c"], "edge" => "top"}
             ])},
            {"no frames at all", Map.put(base, "frames", %{})},
            {"a nested list",
             put_in(base, ["frames", "wide", "places", "kiln-copy", "area"], [[1, 1], [2, 13]])},
            {"not an object", "place"}
          ] do
        assert SectionLayout.tree(layout) == nil, why

        bpml =
          Bpml.print_blocks([
            %{"id" => "s", "type" => "section", "layout" => layout, "blocks" => []}
          ])

        refute bpml =~ "layout", why
      end
    end
  end

  describe "parse errors teach the shape" do
    defp errors(bpml) do
      assert {:error, errors} = Bpml.parse_blocks(bpml)
      errors
    end

    test "a <layout> after the first block is an unknown block tag that says where it goes" do
      [e] =
        errors(~s(<section id="s">\n  <p id="p">x</p>\n  <layout mode="place"/>\n</section>\n))

      assert e.code == "unknown-tag"
      assert e.hint =~ "first child of its <section>"
    end

    test "a frame twice, a place without an id, a wrong child and an unknown attribute are each named" do
      bpml = """
      <section id="s">
        <layout mode="place" span="2">
          <frame name="wide" cols="12"/>
          <frame name="wide" cols="4"/>
          <frame name="compact" cols="4">
            <places>
              <place area="1,1,2,5" z="0"/>
              <relation rel="lead" block="p"/>
            </places>
          </frame>
        </layout>
      </section>
      """

      codes = bpml |> errors() |> Enum.map(&{&1.code, &1.line})
      assert {"unknown-attr", 2} in codes, inspect(codes)
      assert {"wrong-child", 8} in codes, inspect(codes)

      # The element errors stop the read before the layout's own rules run.
      fixed =
        bpml |> String.replace(~s( span="2"), "") |> String.replace(~r/\n *<relation [^\n]*/, "")

      messages = fixed |> errors() |> Enum.map(&{&1.code, &1.message, &1.line})

      assert {"layout", ~s(<frame name="wide"> appears twice in one layout), 4} in messages,
             inspect(messages)

      assert {"layout", "a <place> has no id", 7} in messages, inspect(messages)
    end

    test "a repeated layout attribute names the element and line instead of dropping the edit" do
      bpml = """
      <section id="s">
        <layout mode="place" mode="grid">
          <frame name="wide" cols="12" cols="4">
            <places>
              <place id="p" area="1,1,2,5" area="1,1,2,6"/>
            </places>
          </frame>
        </layout>
      </section>
      """

      assert Enum.map(errors(bpml), &{&1.code, &1.line, &1.message}) == [
               {"layout", 2, "<layout> has more than one mode attribute"},
               {"layout", 3, "<frame> has more than one cols attribute"},
               {"layout", 5, "<place> has more than one area attribute"}
             ]
    end

    test "text inside a layout is an error, not a value" do
      [e] = errors(~s(<section id="s">\n  <layout mode="place">wide</layout>\n</section>\n))
      assert e.code == "stray-text"
    end
  end

  describe "the write wall" do
    defp section(name), do: golden(name)["blocks"] |> Enum.map(&printable/1)

    defp pulled(stored) do
      {:ok, pulled} = stored |> Bpml.print_blocks() |> Bpml.parse_blocks()
      pulled
    end

    defp push(stored, edit) do
      bpml = stored |> Bpml.print_blocks() |> edit.()
      {:ok, pushed} = Bpml.parse_blocks(bpml)
      WriteWall.target(stored, pulled(stored), pushed)
    end

    test "a text edit inside a laid-out section lands and keeps the layout" do
      stored = section("06-pinned")
      [%{"layout" => layout}] = stored

      result =
        push(
          stored,
          &String.replace(&1, "Reeds bend over the pool.", "Reeds lean over the pool.")
        )

      assert match?({:ok, [_]}, result), inspect(result)
      {:ok, [section]} = result

      assert section["layout"] === layout

      assert hd(section["blocks"])["content"] == [
               %{"type" => "text", "value" => "Reeds lean over the pool."}
             ]

      assert SectionLayout.check(stored, [section]) == :ok
    end

    test "a layout edit lands as written" do
      stored = section("07-derived")

      result =
        push(
          stored,
          &String.replace(
            &1,
            ~s(<place id="kiln-copy" area="2,1,4,13"),
            ~s(<place id="kiln-copy" area="2,1,5,13")
          )
        )

      assert match?({:ok, [_]}, result), inspect(result)
      {:ok, target} = result

      assert get_in(hd(target), ["layout", "frames", "wide", "places", "kiln-copy", "area"]) == [
               2,
               1,
               5,
               13
             ]

      assert SectionLayout.check(stored, target) == :ok
    end

    test "a layout BPML cannot spell keeps the old boundary: an edit inside the section is refused at the layout" do
      [s] = section("07-derived")
      stored = [put_in(s, ["layout", "bleed"], true)]

      result = push(stored, &String.replace(&1, "Two clay tiles", "Three clay tiles"))
      assert match?({:refused, %{code: "bpml_unshown"}}, result), inspect(result)
      {:refused, body} = result
      assert body.message =~ "blocks[0].layout"
      assert "blocks[0].layout" in body.paths, inspect(body.paths)
    end
  end

  describe "the seam 1 gate" do
    defp edited(name, fun) do
      stored = golden(name)["blocks"]
      {stored, fun.(stored)}
    end

    test "an orphan place is refused with the verbs' message" do
      {stored, target} =
        edited("07-derived", fn [s] ->
          [
            put_in(s, ["layout", "frames", "wide", "places", "kiln-gone"], %{
              "area" => [4, 1, 5, 13],
              "z" => 0
            })
          ]
        end)

      result = SectionLayout.check(stored, target)
      assert match?({:refused, %{code: "bpml"}}, result), inspect(result)
      {:refused, body} = result
      assert body.message =~ ~s(section "derived")
      assert body.message =~ "kiln-gone is not a child of this section"
    end

    test "removing a block and leaving its place is refused; removing both lands" do
      {stored, target} =
        edited("08-relations", fn [s] ->
          [%{s | "blocks" => Enum.reject(s["blocks"], &(&1["id"] == "pebble-dark"))}]
        end)

      assert match?({:refused, _}, SectionLayout.check(stored, target))

      [s] = target

      both =
        s
        |> update_in(["layout", "frames", "wide", "places"], &Map.delete(&1, "pebble-dark"))
        |> update_in(["layout", "relations"], &Enum.reject(&1, fn r -> r["rel"] == "align" end))

      assert SectionLayout.check(stored, [both]) == :ok
    end

    test "an area past the frame's last line is refused, as the place verb refuses it" do
      {stored, target} =
        edited("07-derived", fn [s] ->
          [put_in(s, ["layout", "frames", "wide", "places", "kiln-copy", "area"], [2, 1, 4, 14])]
        end)

      op = %{
        "op" => "place",
        "section" => "derived",
        "frame" => "wide",
        "id" => "kiln-copy",
        "area" => [2, 1, 4, 14]
      }

      assert {:error, {:constraint, verb_message, "place"}} =
               Patch.apply_patch(%{"version" => 1, "blocks" => stored}, op)

      result = SectionLayout.check(stored, target)
      assert match?({:refused, _}, result), inspect(result)
      {:refused, body} = result
      assert verb_message =~ "colEnd 14 is past the last line 13"
      assert body.message =~ "colEnd 14 is past the last line 13"
    end

    test "a finding the stored section already had is not the push's to fix" do
      # The goldens name their grid by size, not token: a finding before and after.
      stored = golden("07-derived")["blocks"]
      assert Patch.Seam1.findings(hd(stored)) != []
      assert SectionLayout.check(stored, stored) == :ok
    end

    test "a new laid-out section is read against nothing" do
      stored = []
      [s] = golden("07-derived")["blocks"]

      tokened =
        s
        |> put_in(["layout", "grid"], %{"row" => "token:row.m", "gap" => "token:gap.m"})
        |> put_in(["layout", "relations"], [])

      assert SectionLayout.check(stored, [tokened]) == :ok
      assert match?({:refused, _}, SectionLayout.check(stored, [s]))
    end
  end
end
