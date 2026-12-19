defmodule Mix.Tasks.Barkpark.PortableDoc.GenPdParity.Limits do
  @moduledoc """
  The render limits every PortableDoc reader shares, from
  `test/support/fixtures/portable-doc-limits.json`:

      limit-docs.json              the pack’s share of the fixture: worst-case `docs` and `edges`
      limits/<name>.golden.json    each edge rendered by the Elixir reader (`goldens/1`)
      limits/value-too-deep.json   the value-depth limit of validate (`value_depth/0`)

  The fixture writes long docs with four macros (see its `_comment`); `expand/1`
  is the reference expansion.
  """

  alias Barkpark.PortableDoc.Render
  alias Mix.Tasks.Barkpark.PortableDoc.GenPdParity

  @fixture Path.expand("../../../test/support/fixtures/portable-doc-limits.json", __DIR__)

  def fixture, do: @fixture

  def docs, do: entries("docs")

  def edges, do: entries("edges")

  def fixture_for(types) do
    fixture = @fixture |> File.read!() |> Jason.decode!()

    Enum.reduce(~w(docs edges), fixture, fn key, acc ->
      Map.update!(acc, key, fn entries ->
        Enum.filter(entries, fn %{"doc" => doc} ->
          (doc["type"] || get_in(doc, ["wrap", "type"])) in types
        end)
      end)
    end)
  end

  def goldens(fixture) do
    Enum.map(fixture["edges"], fn %{"name" => name, "doc" => doc} ->
      input = expand(doc)
      html = Render.render_block(input, %{style: :article})

      {"limits/#{slug(name)}.golden.json",
       %{
         "name" => name,
         "input" => input,
         "expectedHtml" => html,
         "shape" => GenPdParity.shape(html)
       }}
    end)
  end

  def slug(name), do: String.replace(name, " ", "-")

  @doc """
  `limits/value-too-deep.json`: a chart whose series item nests an open field
  so the whole doc is exactly `Validate.max_value_depth/0` JSON levels deep
  (valid), and one level more (`too_deep` at the first path past it). The doc is
  level 1, `blocks` 2, the chart 3, `series` 4, the item 5, `x` 6. Each case is
  `{"name", "doc", "expect"}`, `expect` the `{code, path}` errors as in
  portable-doc's `fixtures/broken`. `maxErrors` beside `maxValueDepth` is the
  error limit (`Validate.max_errors/0`, `MAX_ERRORS`).
  """
  def value_depth do
    max = Barkpark.PortableDoc.Validate.max_value_depth()

    {"limits/value-too-deep.json",
     %{
       "maxValueDepth" => max,
       "maxErrors" => Barkpark.PortableDoc.Validate.max_errors(),
       "cases" => [
         %{"name" => "series at the value-depth limit", "doc" => chart_at(max), "expect" => []},
         %{
           "name" => "series one level past the value-depth limit",
           "doc" => chart_at(max + 1),
           "expect" => [
             %{
               "code" => "too_deep",
               "path" => "/blocks/0/series/0/x" <> String.duplicate("/0", max + 1 - 6)
             }
           ]
         }
       ]
     }}
  end

  defp chart_at(total) do
    x = Enum.reduce(6..(total - 1)//1, [], fn _, inner -> [inner] end)

    %{
      "packs" => ["data-viz"],
      "blocks" => [
        %{
          "type" => "chart",
          "kind" => "line",
          "series" => [%{"label" => "s", "points" => [1], "x" => x}]
        }
      ]
    }
  end

  def expand(%{"$repeat" => n, "of" => x, "indexed" => true}) do
    item = expand(x)
    for i <- 0..(n - 1)//1, do: fill(item, i)
  end

  def expand(%{"$repeat" => n, "of" => x}), do: List.duplicate(expand(x), n)
  def expand(%{"$text" => s, "times" => n}), do: String.duplicate(s, n)

  def expand(%{"$concat" => parts}) do
    case Enum.map(parts, &expand/1) do
      [first | _] = all when is_binary(first) -> Enum.join(all)
      all -> Enum.concat(all)
    end
  end

  def expand(%{"$nest" => n, "wrap" => wrap, "leaf" => leaf}),
    do: Enum.reduce(1..n//1, expand(leaf), fn _, inner -> fill(wrap, inner) end)

  def expand(map) when is_map(map), do: Map.new(map, fn {k, v} -> {k, expand(v)} end)
  def expand(list) when is_list(list), do: Enum.map(list, &expand/1)
  def expand(value), do: value

  defp fill("$hole", inner), do: inner
  defp fill(map, inner) when is_map(map), do: Map.new(map, fn {k, v} -> {k, fill(v, inner)} end)
  defp fill(list, inner) when is_list(list), do: Enum.map(list, &fill(&1, inner))
  defp fill(value, _inner), do: value

  defp entries(key) do
    @fixture
    |> File.read!()
    |> Jason.decode!()
    |> Map.fetch!(key)
    |> Enum.map(&{&1["name"], expand(&1["doc"])})
  end
end
