defmodule Barkpark.PortableDoc.ValidateRenderFuzzTest do
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.{Render, Spec.Packs, Validate}
  alias Mix.Tasks.Barkpark.PortableDoc.GenPdParity

  @values [nil, 1, -1, 1.5, "x", "", [], %{}, [1], [%{}], [nil], true, %{"type" => "x"}]

  for style <- [:article, :email] do
    test "every accepted mutation at every nested golden path renders with #{style} style" do
      sweep(unquote(style))
    end
  end

  defp sweep(style) do
    files = Path.wildcard("test/support/fixtures/pd-parity/*.golden.json")
    assert files != []

    assert Enum.map(files, &Path.basename/1) ==
             Enum.sort(Enum.map(GenPdParity.types(), &GenPdParity.filename/1))

    packs = Packs.names()

    outcomes =
      for file <- files,
          %{"input" => block} = Jason.decode!(File.read!(file)),
          path <- paths(block),
          value <- @values do
        variant = put_in(block, Enum.map(path, &access/1), value)

        case Validate.validate(%{"blocks" => [variant], "packs" => packs}) do
          :ok -> render(variant, block["type"], path, value, style)
          _ -> :refused
        end
      end

    failures = Enum.reject(outcomes, &(&1 in [:ok, :refused]))
    accepted = length(outcomes) - Enum.count(outcomes, &(&1 == :refused))

    summary =
      "#{style}: #{length(files)} goldens, #{length(outcomes)} mutations, #{accepted} accepted, #{length(failures)} raises"

    if ExUnit.configuration()[:trace], do: IO.puts(summary)
    assert accepted > 0

    assert failures == [],
           "#{summary}\n#{inspect(Enum.frequencies_by(failures, &elem(&1, 0)))}\n#{inspect(failures, limit: 120)}"
  end

  defp render(block, type, path, value, style) do
    Render.render_document([block], %{style: style})
    :ok
  rescue
    error -> {type, path, value, error.__struct__}
  end

  # Include each container itself as well as all of its descendants.
  defp paths(map) when is_map(map), do: Enum.flat_map(map, &branch/1)

  defp paths(list) when is_list(list),
    do: list |> Enum.with_index(&{&2, &1}) |> Enum.flat_map(&branch/1)

  defp paths(_), do: []

  defp branch({key, value}), do: [[key] | Enum.map(paths(value), &[key | &1])]
  defp access(index) when is_integer(index), do: Access.at!(index)
  defp access(key), do: Access.key!(key)
end
