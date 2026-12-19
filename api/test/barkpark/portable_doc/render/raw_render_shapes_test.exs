defmodule Barkpark.PortableDoc.Render.RawRenderShapesTest do
  @moduledoc """
  The Elixir leg of the RAW RENDER SHAPES lock (#28351).

  `BlockOps.normalize_render_shapes/1` rewrites a set of stored block shapes,
  and its doc says what each reader does with every one of them BEFORE the
  rewrite. Four readers check those sentences against ONE fixture file,
  `api/test/support/fixtures/raw-render-shapes.json`:

    Elixir  `Barkpark.PortableDoc.Render.render_blocks/1`   tested HERE
    React   `renderPortableDocument`                         js/packages/react/tests/raw-render-shapes.parity.test.ts
    Go      `pdrender` `RenderDoc`                           internal/pdrender/raw_render_shapes_test.go
    mobile  `renderBlockNative`                              apps/mobile/__tests__/rawRenderShapes.test.tsx

  This leg also holds the fixture to the function: every case's `canonical` is
  exactly what `normalize_render_shapes/1` returns for its `blocks`, and every
  case IS a rewrite (`canonical != blocks`), so a shape the function stops
  rewriting cannot stay in the doc's list.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.Papers.BlockOps
  alias Barkpark.PortableDoc.Render

  @fixture Path.expand("../../../support/fixtures/raw-render-shapes.json", __DIR__)
  @readers ~w(elixir react go mobile)

  setup_all do
    %{"cases" => cases} = @fixture |> File.read!() |> Jason.decode!()
    {:ok, cases: cases}
  end

  # The visible text of the HTML: tags stripped, the entities the renderer
  # emits decoded. Case-folded by the caller (the Go reader uppercases table
  # heads, and all four legs compare the same way).
  defp visible(blocks) do
    blocks
    |> Render.render_blocks()
    |> String.replace(~r/<[^>]*>/, "")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> String.replace("&amp;", "&")
  end

  defp outcome(blocks, sentinel) do
    if String.contains?(String.downcase(visible(blocks)), String.downcase(sentinel)),
      do: "shows",
      else: "missing"
  end

  test "the fixture carries every recorded case and both outcomes", %{cases: cases} do
    assert length(cases) >= 40

    for c <- cases do
      assert Enum.sort(Map.keys(c["raw"])) == Enum.sort(@readers), c["name"]
      assert Enum.all?(Map.values(c["raw"]), &(&1 in ["shows", "missing"])), c["name"]
    end

    # No skip-pass: this leg must check both kinds of sentence.
    outcomes = Enum.map(cases, & &1["raw"]["elixir"])
    assert "shows" in outcomes
    assert "missing" in outcomes
  end

  test "every case is a shape normalize_render_shapes/1 rewrites, to `canonical`",
       %{cases: cases} do
    for %{"name" => name, "blocks" => blocks, "canonical" => canonical} <- cases do
      got = BlockOps.normalize_render_shapes(blocks)
      assert got == canonical, "#{name}: canonical drifted from the function:\n#{inspect(got)}"
      assert got != blocks, "#{name}: normalize_render_shapes/1 no longer rewrites this shape"
    end
  end

  test "the Elixir reader does with each RAW shape what the fixture records", %{cases: cases} do
    for %{"name" => name, "blocks" => blocks, "sentinel" => s, "raw" => %{"elixir" => want}} <-
          cases do
      assert outcome(blocks, s) == want,
             "#{name}: raw shape #{outcome(blocks, s)} in Elixir, fixture says #{want}"
    end
  end

  test "the Elixir reader shows every CANONICAL shape", %{cases: cases} do
    for %{"name" => name, "canonical" => canonical, "sentinel" => s} <- cases do
      assert outcome(canonical, s) == "shows", "#{name}: canonical shape missing in Elixir"
    end
  end
end
