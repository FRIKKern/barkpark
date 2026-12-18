defmodule BarkparkWeb.Components.Fields.NumberMode do
  @moduledoc """
  The phone keyboard a number field asks for (#33599). A whole number —
  `type: "integer"`, or a `number`/`float` whose rules hold `precision: 0` —
  gets `inputmode="numeric"` (digits only); any other `number` or `float`
  gets `inputmode="decimal"` (digits and a decimal point). Every other type
  gets nil, so the attribute is left off.

  Takes the string-keyed schema map a top-level field is, or the parsed
  `SchemaDefinition.Field` an object subfield or a list member is (its rules
  are read from `raw`).
  """

  @spec inputmode(map() | nil) :: String.t() | nil
  def inputmode(field) do
    case type(field) do
      "integer" -> "numeric"
      t when t in ["number", "float"] -> if whole?(field), do: "numeric", else: "decimal"
      _ -> nil
    end
  end

  defp type(%{type: t}), do: t
  defp type(%{"type" => t}), do: t
  defp type(_), do: nil

  # `validation` is one rule map or a list of them; v2 also has `validations`.
  defp whole?(field) do
    raw = source(field)

    (List.wrap(raw["validation"]) ++ List.wrap(raw["validations"]))
    |> Enum.any?(&match?(%{"precision" => 0}, &1))
  end

  defp source(%{raw: %{} = raw}), do: raw
  defp source(%{__struct__: _}), do: %{}
  defp source(%{} = field), do: field
end
