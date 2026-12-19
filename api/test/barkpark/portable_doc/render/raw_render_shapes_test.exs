defmodule Barkpark.PortableDoc.Render.RawRenderShapesTest do
  @moduledoc """
  The Elixir leg of the RAW RENDER SHAPES lock (#28351).

  `BlockOps.normalize_render_shapes/1` rewrites a set of stored block shapes,
  and its doc says what each reader does with every one of them BEFORE the
  rewrite. Four readers check those sentences against ONE fixture file,
  `api/priv/portable_doc/spec/raw-render-shapes.json`:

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

  @fixture Path.expand("../../../../priv/portable_doc/spec/raw-render-shapes.json", __DIR__)
  @readers ~w(elixir react go mobile)

  setup_all do
    %{"cases" => cases} = @fixture |> File.read!() |> Jason.decode!()
    {:ok, cases: cases}
  end

  defp shows?(html, sentinel),
    do: String.contains?(String.downcase(strip(html)), String.downcase(sentinel))

  defp strip(html) do
    html
    |> String.replace(~r/<[^>]*>/, "")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> String.replace("&amp;", "&")
  end

  # What the reader does with a case, measured by its `check` (the fixture's
  # `contract` defines each outcome).
  defp outcome(%{"check" => "head"}, blocks, sentinel) do
    html = Render.render_blocks(blocks)
    heads = Regex.scan(~r/<th[\s>].*?<\/th>/s, html) |> Enum.map_join(&hd/1)

    cond do
      shows?(heads, sentinel) -> "head"
      shows?(html, sentinel) -> "body"
      true -> "missing"
    end
  end

  defp outcome(%{"check" => "items", "blocks" => [%{"items" => stored}]}, blocks, _sentinel) do
    drawn = length(Regex.scan(~r/<li[\s>]/, Render.render_blocks(blocks)))

    cond do
      drawn == length(stored) -> "kept"
      drawn == length(stored) - 1 -> "dropped"
      true -> "#{drawn} items"
    end
  rescue
    _ -> "crash"
  end

  defp outcome(_case, blocks, sentinel),
    do: if(shows?(Render.render_blocks(blocks), sentinel), do: "shows", else: "missing")

  defp canonical_want(%{"check" => "head"}), do: "head"
  defp canonical_want(%{"check" => "items"}), do: "kept"
  defp canonical_want(_case), do: "shows"

  test "the fixture carries every recorded case and both outcomes", %{cases: cases} do
    assert length(cases) >= 52

    for c <- cases do
      assert Enum.sort(Map.keys(c["raw"])) == Enum.sort(@readers), c["name"]

      allowed =
        case c["check"] do
          "head" -> ["head", "body", "missing"]
          "items" -> ["kept", "dropped", "crash"]
          nil -> ["shows", "missing"]
        end

      assert Enum.all?(Map.values(c["raw"]), &(&1 in allowed)), c["name"]
    end

    # No skip-pass: this leg must check both kinds of text sentence, and the
    # head and item checks must each have a case.
    outcomes = for c <- cases, c["check"] == nil, do: c["raw"]["elixir"]
    assert "shows" in outcomes
    assert "missing" in outcomes
    assert Enum.any?(cases, &(&1["check"] == "head"))
    assert Enum.any?(cases, &(&1["check"] == "items"))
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
    wrong =
      for %{"name" => name, "blocks" => blocks, "sentinel" => s, "raw" => %{"elixir" => want}} =
            c <- cases,
          (got = outcome(c, blocks, s)) != want,
          do: "#{name}: raw shape #{got} in Elixir, fixture says #{want}"

    assert wrong == [], Enum.join(wrong, "\n")
  end

  test "the Elixir reader shows every CANONICAL shape", %{cases: cases} do
    wrong =
      for %{"name" => name, "canonical" => canonical, "sentinel" => s} = c <- cases,
          (got = outcome(c, canonical, s)) != canonical_want(c),
          do: "#{name}: canonical shape #{got} in Elixir"

    assert wrong == [], Enum.join(wrong, "\n")
  end
end
