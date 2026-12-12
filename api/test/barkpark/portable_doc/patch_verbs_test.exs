defmodule Barkpark.PortableDoc.PatchVerbsTest do
  @moduledoc """
  The five seam 2 verbs in `Barkpark.PortableDoc.Patch`: `place`, `relate`,
  `unrelate`, `pin-frame` and `turn-into`, held to Agility's JS reference
  (`src/ops/place.js`, `src/ops/turn-into.js`, `src/model/place.js`,
  `src/model/contracts.js` in FRIKKern/agility-editor), edge cases included,
  and the goldens runner over the shared pack's `ops/` and `place/`.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.{Patch, Validate}
  alias Mix.Tasks.Barkpark.PortableDoc.GenPdParity.Pack

  @seam2 ~w(pin-frame place relate turn-into unrelate)

  # ── the goldens runner ─────────────────────────────────────────────────────

  # Reads every golden in `dir`; an empty set is a failure, never a pass (Z8).
  defp goldens!(dir) do
    case dir |> Path.join("*.json") |> Path.wildcard() |> Enum.sort() do
      [] ->
        flunk("no goldens in #{dir}: a runner with nothing to check fails")

      paths ->
        Map.new(paths, &{Path.basename(&1, ".json"), &1 |> File.read!() |> Jason.decode!()})
    end
  end

  describe "the goldens runner" do
    test "reports the five seam 2 op goldens and the ten place goldens" do
      ops = goldens!(Path.join(Pack.dir(), "ops"))
      place = goldens!(Path.join(Pack.dir(), "place"))

      seam2 = for {name, %{"op" => %{"op" => verb}}} <- ops, verb in @seam2, do: name
      assert Enum.sort(seam2) == @seam2
      assert map_size(ops) == 14
      assert Enum.sort(Map.keys(place)) == Pack.place_scenes()

      IO.puts(
        "goldens runner: #{length(seam2)} seam 2 op goldens (#{Enum.join(Enum.sort(seam2), ", ")}), " <>
          "#{map_size(place)} place goldens, #{map_size(ops)} op goldens in all"
      )
    end

    test "each seam 2 golden reproduces its after, and both sides validate" do
      for verb <- @seam2 do
        %{"before" => before, "op" => op, "after" => expected} =
          goldens!(Path.join(Pack.dir(), "ops"))[verb]

        assert Patch.apply_patch(before, op) == {:ok, expected}, verb
        assert Validate.validate(before) == :ok, verb
        assert Validate.validate(expected) == :ok, verb
        refute expected == before, verb
      end
    end

    @tag :tmp_dir
    test "fails on an empty set", %{tmp_dir: dir} do
      assert_raise ExUnit.AssertionError, ~r/no goldens/, fn -> goldens!(dir) end
    end
  end

  # ── place ──────────────────────────────────────────────────────────────────

  defp doc(layout, children \\ ~w(a b)) do
    %{
      "version" => 1,
      "title" => "Tide pools",
      "blocks" => [
        %{"id" => "intro", "type" => "paragraph", "text" => "Low tide."},
        %{
          "id" => "s1",
          "type" => "section",
          "layout" => layout,
          "blocks" => Enum.map(children, &%{"id" => &1, "type" => "paragraph", "text" => &1})
        }
      ]
    }
  end

  defp layout(compact \\ %{"cols" => 4}) do
    %{
      "mode" => "place",
      "grid" => %{"row" => "token:row.m", "gap" => "token:gap.m"},
      "frames" => %{
        "wide" => %{
          "cols" => 12,
          "ref" => true,
          "places" => %{
            "a" => %{"area" => [1, 1, 2, 7], "z" => 0},
            "b" => %{"area" => [1, 7, 2, 13], "z" => 1, "focal" => [0.5, 0.5]}
          }
        },
        "compact" => compact
      },
      "relations" => [%{"rel" => "lead", "block" => "a"}]
    }
  end

  defp apply_op(doc, op), do: Patch.apply_patch(doc, op)

  defp layout_of({:ok, %{"blocks" => [_, %{"layout" => layout}]}}), do: layout

  defp place(fields), do: Map.merge(%{"op" => "place", "section" => "s1"}, fields)

  describe "place" do
    test "on a pinned frame writes one place and keeps the fields the op leaves out" do
      op = place(%{"frame" => "wide", "id" => "b", "area" => [2, 1, 3, 13]})
      layout = layout_of(apply_op(doc(layout()), op))

      assert layout["frames"]["wide"]["places"]["b"] ==
               %{"area" => [2, 1, 3, 13], "z" => 1, "focal" => [0.5, 0.5]}

      assert layout["frames"]["wide"]["places"]["a"] == %{"area" => [1, 1, 2, 7], "z" => 0}
    end

    test "z: null and focal: null take them out; a new z and focal replace them" do
      op =
        place(%{
          "frame" => "wide",
          "id" => "b",
          "area" => [1, 7, 2, 13],
          "z" => nil,
          "focal" => nil
        })

      assert layout_of(apply_op(doc(layout()), op))["frames"]["wide"]["places"]["b"] == %{
               "area" => [1, 7, 2, 13]
             }

      op =
        place(%{
          "frame" => "wide",
          "id" => "b",
          "area" => [1, 7, 2, 13],
          "z" => 3,
          "focal" => [0, 1]
        })

      assert layout_of(apply_op(doc(layout()), op))["frames"]["wide"]["places"]["b"] ==
               %{"area" => [1, 7, 2, 13], "z" => 3, "focal" => [0, 1]}
    end

    test "a new place without z is written without one, as in Agility; Barkpark's Validate reports it" do
      op = place(%{"frame" => "wide", "id" => "c", "area" => [2, 1, 3, 13]})
      {:ok, patched} = result = apply_op(doc(layout(), ~w(a b c)), op)

      assert layout_of(result)["frames"]["wide"]["places"]["c"] == %{"area" => [2, 1, 3, 13]}
      assert {:error, errors} = Validate.validate(patched)

      assert %{code: :missing_required_field, path: "/blocks/1/layout/frames/wide/places/c/z"} in errors
    end

    test "area: null takes the place out, and is refused when there is none" do
      op = place(%{"frame" => "wide", "id" => "b", "area" => nil})
      assert Map.keys(layout_of(apply_op(doc(layout()), op))["frames"]["wide"]["places"]) == ["a"]

      op = place(%{"frame" => "wide", "id" => "ghost", "area" => nil})

      assert apply_op(doc(layout()), op) ==
               {:error, {:constraint, "ghost has no place in wide to take out", "place"}}
    end

    test "on a derived frame writes the derived boxes first, so the frame is pinned" do
      derived = %{
        "a" => %{"area" => [1, 1, 2, 5], "z" => 0},
        "b" => %{"area" => [2, 1, 3, 5], "z" => 0}
      }

      op =
        place(%{"frame" => "compact", "id" => "b", "area" => [2, 1, 4, 5], "derived" => derived})

      assert layout_of(apply_op(doc(layout()), op))["frames"]["compact"] == %{
               "cols" => 4,
               "places" => %{
                 "a" => %{"area" => [1, 1, 2, 5], "z" => 0},
                 "b" => %{"area" => [2, 1, 4, 5], "z" => 0}
               }
             }
    end

    test "on a derived frame needs its boxes, and has no place to take out" do
      assert apply_op(
               doc(layout()),
               place(%{"frame" => "compact", "id" => "a", "area" => [1, 1, 2, 5]})
             ) ==
               {:error, {:constraint, "compact is derived: place needs its boxes", "place"}}

      op = place(%{"frame" => "compact", "id" => "a", "area" => nil, "derived" => %{}})

      assert apply_op(doc(layout()), op) ==
               {:error, {:constraint, "compact is derived: it has no place to take out", "place"}}
    end

    test "refuses a frame the section lacks, and an op that would add a seam 1 finding" do
      assert apply_op(
               doc(layout()),
               place(%{"frame" => "mail", "id" => "a", "area" => [1, 1, 2, 2]})
             ) ==
               {:error, {:constraint, "mail is not a frame of this section", "place"}}

      assert apply_op(doc(layout()), place(%{"id" => "a", "area" => [1, 1, 2, 2]})) ==
               {:error, {:constraint, "undefined is not a frame of this section", "place"}}

      assert apply_op(
               doc(layout()),
               place(%{"frame" => "wide", "id" => "ghost", "area" => [1, 1, 2, 2]})
             ) ==
               {:error,
                {:constraint, "place would break seam 1: ghost is not a child of this section",
                 "place"}}

      assert apply_op(
               doc(layout()),
               place(%{"frame" => "wide", "id" => "a", "area" => [1, 1, 2, 14]})
             ) ==
               {:error,
                {:constraint, "place would break seam 1: colEnd 14 is past the last line 13",
                 "place"}}

      assert apply_op(
               doc(layout()),
               place(%{"frame" => "wide", "id" => "a", "area" => [2, 1, 2, 3]})
             ) ==
               {:error,
                {:constraint, "place would break seam 1: rowStart 2 is not before rowEnd 2",
                 "place"}}

      assert apply_op(doc(layout()), place(%{"frame" => "wide", "id" => "a"})) ==
               {:error,
                {:constraint,
                 "place would break seam 1: area is 4 integers >= 1: [rowStart, colStart, rowEnd, colEnd]",
                 "place"}}
    end

    test "a finding the section already had does not block the op" do
      untokened = put_in(layout(), ["grid"], %{"row" => "md", "gap" => "sm"})
      op = place(%{"frame" => "wide", "id" => "a", "area" => [1, 1, 3, 7]})
      assert {:ok, _} = apply_op(doc(untokened), op)
    end

    test "malformed ops, a missing section and a section without a layout" do
      op = place(%{"frame" => "wide", "id" => 7, "area" => [1, 1, 2, 2]})
      assert apply_op(doc(layout()), op) == {:error, {:invalid_op, op}}

      op = %{"op" => "place", "frame" => "wide", "id" => "a", "area" => [1, 1, 2, 2]}
      assert apply_op(doc(layout()), op) == {:error, {:invalid_op, op}}

      op = place(%{"section" => "nope", "frame" => "wide", "id" => "a", "area" => [1, 1, 2, 2]})
      assert apply_op(doc(layout()), op) == {:error, {:block_not_found, "nope", "place"}}

      op = place(%{"section" => "intro", "frame" => "wide", "id" => "a", "area" => [1, 1, 2, 2]})

      assert apply_op(doc(layout()), op) ==
               {:error, {:constraint, "the section has no layout to arrange", "place"}}
    end

    test "finds a section at any depth" do
      nested = %{
        "version" => 1,
        "blocks" => [
          %{
            "id" => "outer",
            "type" => "section",
            "blocks" => [doc(layout())["blocks"] |> List.last()]
          }
        ]
      }

      op = place(%{"frame" => "wide", "id" => "a", "area" => [1, 1, 3, 7]})
      assert {:ok, %{"blocks" => [%{"blocks" => [section]}]}} = apply_op(nested, op)
      assert section["layout"]["frames"]["wide"]["places"]["a"]["area"] == [1, 1, 3, 7]
    end
  end

  # ── relate / unrelate ──────────────────────────────────────────────────────

  describe "relate" do
    @align %{"rel" => "align", "edge" => "top", "blocks" => ["a", "b"]}

    test "adds at the end by default, or at `at`" do
      op = %{"op" => "relate", "section" => "s1", "relation" => @align}

      assert layout_of(apply_op(doc(layout()), op))["relations"] == [
               %{"rel" => "lead", "block" => "a"},
               @align
             ]

      for at <- [0, 0.0] do
        op = Map.put(op, "at", at)

        assert layout_of(apply_op(doc(layout()), op))["relations"] == [
                 @align,
                 %{"rel" => "lead", "block" => "a"}
               ]
      end

      assert layout_of(apply_op(doc(layout()), Map.put(op, "at", nil)))["relations"]
             |> List.last() == @align
    end

    test "refuses an index outside the list, a missing list and a relation seam 1 refuses" do
      base = %{"op" => "relate", "section" => "s1", "relation" => @align}

      for {at, shown} <- [{2, "2"}, {-1, "-1"}, {0.5, "0.5"}, {"1", "1"}] do
        assert apply_op(doc(layout()), Map.put(base, "at", at)) ==
                 {:error,
                  {:constraint, "#{shown} is not a place in the relation list (0..1)", "relate"}}
      end

      assert apply_op(doc(Map.delete(layout(), "relations")), base) ==
               {:error, {:constraint, "the section has no relation list", "relate"}}

      ghost = %{base | "relation" => %{"rel" => "lead", "block" => "ghost"}}

      assert apply_op(doc(layout()), ghost) ==
               {:error,
                {:constraint, "relate would break seam 1: ghost is not a child of this section",
                 "relate"}}

      assert apply_op(doc(layout()), Map.delete(base, "relation")) ==
               {:error,
                {:constraint, "relate would break seam 1: a relation is an object", "relate"}}

      assert apply_op(doc(layout()), %{base | "relation" => %{"rel" => "near"}}) ==
               {:error,
                {:constraint,
                 "relate would break seam 1: near is not in the v1 vocabulary (lead, align)",
                 "relate"}}
    end
  end

  describe "unrelate" do
    test "takes out the relation at `index`" do
      op = %{"op" => "unrelate", "section" => "s1", "index" => 0}
      assert layout_of(apply_op(doc(layout()), op))["relations"] == []
    end

    test "refuses an index that names no relation" do
      for {index, shown} <- [{1, "1"}, {-1, "-1"}, {nil, "null"}] do
        op = %{"op" => "unrelate", "section" => "s1", "index" => index}

        assert apply_op(doc(layout()), op) ==
                 {:error,
                  {:constraint, "#{shown} is not a relation of this section (0..0)", "unrelate"}}
      end

      assert apply_op(doc(layout()), %{"op" => "unrelate", "section" => "s1"}) ==
               {:error,
                {:constraint, "undefined is not a relation of this section (0..0)", "unrelate"}}
    end
  end

  # ── pin-frame ──────────────────────────────────────────────────────────────

  describe "pin-frame" do
    @pin %{"by" => "editor", "reason" => "Image first on phones."}
    @compact %{"cols" => 4, "places" => %{"a" => %{"area" => [1, 1, 2, 5], "z" => 0}}}

    defp pin(fields),
      do: Map.merge(%{"op" => "pin-frame", "section" => "s1", "frame" => "compact"}, fields)

    test "pins a frame and keeps its places" do
      assert layout_of(apply_op(doc(layout(@compact)), pin(%{"pin" => @pin})))["frames"][
               "compact"
             ] ==
               Map.put(@compact, "pin", @pin)
    end

    test "pin: null unpins and takes the places out, so the frame is derived again" do
      pinned = Map.put(@compact, "pin", @pin)

      assert layout_of(apply_op(doc(layout(pinned)), pin(%{"pin" => nil})))["frames"]["compact"] ==
               %{"cols" => 4}
    end

    test "a derived frame needs its boxes to be pinned; `places` writes them" do
      assert apply_op(doc(layout()), pin(%{"pin" => @pin})) ==
               {:error,
                {:constraint, "compact is derived: pinning it needs its boxes", "pin-frame"}}

      op = pin(%{"pin" => @pin, "places" => @compact["places"]})

      assert layout_of(apply_op(doc(layout()), op))["frames"]["compact"] ==
               Map.put(@compact, "pin", @pin)

      op = pin(%{"pin" => nil, "places" => @compact["places"]})
      assert layout_of(apply_op(doc(layout()), op))["frames"]["compact"] == @compact
    end

    test "refuses a pin that is not an object or null, and one seam 1 refuses" do
      for op <- [pin(%{"pin" => "owner"}), pin(%{})] do
        assert apply_op(doc(layout(@compact)), op) == {:error, {:invalid_op, op}}
      end

      assert apply_op(doc(layout(@compact)), pin(%{"pin" => %{"by" => 1}})) ==
               {:error,
                {:constraint, "pin-frame would break seam 1: pin is { by, reason }", "pin-frame"}}

      assert apply_op(doc(layout(@compact)), pin(%{"frame" => "page", "pin" => @pin})) ==
               {:error, {:constraint, "page is not a frame of this section", "pin-frame"}}
    end
  end

  # ── turn-into ──────────────────────────────────────────────────────────────

  defp blocks_doc(blocks), do: %{"version" => 1, "title" => "Notes", "blocks" => blocks}

  defp turn(fields), do: Map.merge(%{"op" => "turn-into", "id" => "h"}, fields)

  @heading %{"id" => "h", "type" => "heading", "level" => 2, "text" => "Shore notes"}

  describe "turn-into" do
    test "copies the mapped fields and needs the exact sorted loss ledger" do
      op = turn(%{"type" => "paragraph", "map" => %{"text" => "text"}, "drops" => ["level"]})

      assert apply_op(blocks_doc([@heading]), op) ==
               {:ok, blocks_doc([%{"id" => "h", "type" => "paragraph", "text" => "Shore notes"}])}

      for drops <- [[], ["level", "text"], nil] do
        assert apply_op(blocks_doc([@heading]), %{op | "drops" => drops}) ==
                 {:error,
                  {:constraint, "turn-into needs the exact sorted loss ledger", "turn-into"}}
      end

      assert apply_op(blocks_doc([@heading]), Map.delete(op, "drops")) ==
               {:error,
                {:constraint, "turn-into needs the exact sorted loss ledger", "turn-into"}}
    end

    test "with no map, every field but id and type is a loss, sorted" do
      op = turn(%{"type" => "quote", "drops" => ["level", "text"]})

      assert {:ok, %{"blocks" => [%{"id" => "h", "type" => "quote"} = quote]}} =
               apply_op(blocks_doc([@heading]), op)

      assert map_size(quote) == 2

      assert apply_op(blocks_doc([@heading]), Map.put(op, "map", nil)) ==
               {:error,
                {:constraint, "map must be an object of source and destination paths",
                 "turn-into"}}
    end

    test "reads and writes dotted paths, and lists a part-kept subtree by its unkept leaves" do
      callout = %{
        "id" => "h",
        "type" => "callout",
        "tone" => "info",
        "slots" => %{"body" => [%{"type" => "paragraph", "text" => "Calm"}], "icon" => "wave"}
      }

      op =
        turn(%{
          "type" => "cards",
          "map" => %{"slots.body" => "slots.body"},
          "drops" => ["slots.icon", "tone"]
        })

      assert apply_op(blocks_doc([callout]), op) ==
               {:ok,
                blocks_doc([
                  %{
                    "id" => "h",
                    "type" => "cards",
                    "slots" => %{"body" => callout["slots"]["body"]}
                  }
                ])}
    end

    test "escapes a dot or backslash in a stored key" do
      block = Map.merge(@heading, %{"a.b" => 1, "c\\d" => 2})

      op =
        turn(%{
          "type" => "paragraph",
          "map" => %{"text" => "text"},
          "drops" => ["a\\.b", "c\\\\d", "level"]
        })

      assert {:ok, _} = apply_op(blocks_doc([block]), op)
    end

    test "carries a binding whose mode both types share, and lists it as a loss otherwise" do
      block = Map.put(@heading, "binding", %{"field" => "title", "mode" => "text"})
      op = turn(%{"type" => "paragraph", "map" => %{"text" => "text"}, "drops" => ["level"]})

      assert {:ok, %{"blocks" => [%{"binding" => %{"field" => "title", "mode" => "text"}}]}} =
               apply_op(blocks_doc([block]), op)

      op = turn(%{"type" => "action", "drops" => ["binding", "level", "text"]})
      assert {:ok, %{"blocks" => [converted]}} = apply_op(blocks_doc([block]), op)
      refute Map.has_key?(converted, "binding")

      for binding <- [
            %{"field" => "title"},
            %{"field" => "x.__proto__"},
            %{"field" => "t", "fallback" => 1}
          ] do
        modeless = Map.put(@heading, "binding", binding)
        carried = binding == %{"field" => "title"}
        drops = if carried, do: ["level"], else: ["binding", "level"]
        op = turn(%{"type" => "paragraph", "map" => %{"text" => "text"}, "drops" => drops})
        assert match?({:ok, _}, apply_op(blocks_doc([modeless]), op)), inspect(binding)
      end
    end

    test "refuses a type with no contract and an unsafe, undeclared, repeated or missing map path" do
      divider = %{"id" => "h", "type" => "divider"}

      assert apply_op(blocks_doc([divider]), turn(%{"type" => "paragraph", "drops" => []})) ==
               {:error,
                {:constraint, "the source block type has no conversion contract", "turn-into"}}

      assert apply_op(blocks_doc([@heading]), turn(%{"type" => "table", "drops" => []})) ==
               {:error,
                {:constraint, "the target block type has no conversion contract", "turn-into"}}

      unsafe =
        {:error,
         {:constraint, "map needs a safe source and a unique path declared by the target",
          "turn-into"}}

      for map <- [
            %{"id" => "text"},
            %{"text" => "level"},
            %{"__proto__" => "text"},
            %{"text.1x" => "text"},
            %{"text" => "text", "heading" => "text"}
          ] do
        assert apply_op(
                 blocks_doc([Map.put(@heading, "heading", "x")]),
                 turn(%{"type" => "paragraph", "map" => map})
               ) ==
                 unsafe,
               inspect(map)
      end

      assert apply_op(
               blocks_doc([@heading]),
               turn(%{"type" => "paragraph", "map" => %{"align" => "align"}})
             ) ==
               {:error,
                {:constraint, "each mapped source path must name an existing field", "turn-into"}}

      assert apply_op(
               blocks_doc([@heading]),
               turn(%{"type" => "paragraph", "map" => %{"text.x" => "text"}})
             ) ==
               {:error,
                {:constraint, "each mapped source path must name an existing field", "turn-into"}}
    end

    test "finds the block at any depth, or as a direct child of `section`" do
      section = %{"id" => "s", "type" => "section", "blocks" => [@heading]}
      op = turn(%{"type" => "paragraph", "map" => %{"text" => "text"}, "drops" => ["level"]})

      assert {:ok, %{"blocks" => [%{"blocks" => [%{"type" => "paragraph"}]}]}} =
               apply_op(blocks_doc([section]), op)

      assert {:ok, _} = apply_op(blocks_doc([section]), Map.put(op, "section", "s"))

      outer = %{"id" => "o", "type" => "section", "blocks" => [section]}

      assert apply_op(blocks_doc([outer]), Map.put(op, "section", "o")) ==
               {:error, {:block_not_found, "h", "turn-into"}}

      assert apply_op(blocks_doc([section]), Map.put(op, "section", "nope")) ==
               {:error, {:block_not_found, "h", "turn-into"}}

      assert apply_op(blocks_doc([section]), Map.put(op, "section", 1)) ==
               {:error, {:invalid_op, Map.put(op, "section", 1)}}

      assert apply_op(blocks_doc([]), op) == {:error, {:block_not_found, "h", "turn-into"}}
    end

    test "refuses a duplicated id, a locked block and an op without an id" do
      op = turn(%{"type" => "paragraph", "map" => %{"text" => "text"}, "drops" => ["level"]})
      twice = %{"id" => "s", "type" => "section", "blocks" => [@heading]}

      assert apply_op(blocks_doc([@heading, twice]), op) ==
               {:error, {:duplicate_id, "h", "turn-into"}}

      locked = Map.put(@heading, "locked", true)
      assert apply_op(blocks_doc([locked]), op) == {:error, {:locked_block, "h", "turn-into"}}

      for bad <- [Map.delete(op, "id"), %{op | "id" => ""}] do
        assert apply_op(blocks_doc([@heading]), bad) == {:error, {:invalid_op, bad}}
      end
    end
  end

  # ── batches and the touched set ────────────────────────────────────────────

  test "a batch of seam 2 verbs is atomic" do
    ok = place(%{"frame" => "wide", "id" => "a", "area" => [1, 1, 3, 7]})
    bad = %{"op" => "unrelate", "section" => "s1", "index" => 9}
    before = doc(layout())

    assert {:error, {:constraint, _message, "unrelate"}} = Patch.apply_patches(before, [ok, bad])
    assert {:ok, _} = Patch.apply_patches(before, [ok, %{bad | "index" => 0}])
  end

  test "touched_block_ids names the section an arrangement verb rewrites and the block turn-into converts" do
    ops = [
      place(%{"frame" => "wide", "id" => "a", "area" => [1, 1, 3, 7]}),
      %{"op" => "relate", "section" => "s2", "relation" => @align},
      %{"op" => "unrelate", "section" => "s3", "index" => 0},
      %{"op" => "pin-frame", "section" => "s4", "frame" => "compact", "pin" => nil},
      turn(%{"type" => "paragraph"})
    ]

    assert Patch.touched_block_ids(ops) == MapSet.new(~w(s1 s2 s3 s4 h))
  end
end
