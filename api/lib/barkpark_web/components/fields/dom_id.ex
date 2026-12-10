defmodule BarkparkWeb.Components.Fields.DomId do
  @moduledoc false

  def dotted?(segments), do: Enum.any?(segments, &(is_binary(&1) and String.contains?(&1, ".")))

  # The renderer prepends segments as it descends. A singleton list marks a
  # row key, while an integer marks an index.
  def identity(segments), do: segments |> Enum.reverse() |> Jason.encode!()

  def encode(identity), do: Base.url_encode64(identity, padding: false)

  # Desk ids retain their path punctuation. Escape it within each field name,
  # before adding separators or array selectors.
  def desk_segment(name) do
    String.replace(name, ["%", ".", "[", "]"], &URI.encode(&1, fn _ -> false end))
  end
end
