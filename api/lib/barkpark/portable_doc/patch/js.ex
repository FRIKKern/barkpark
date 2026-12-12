defmodule Barkpark.PortableDoc.Patch.Js do
  @moduledoc """
  The few JavaScript value rules the five verbs ported from Agility depend on
  (`Barkpark.PortableDoc.Patch.Arrange`, `.Seam1`, `.TurnInto`): what
  `Number.isInteger` accepts, and how a template string prints a JSON value,
  so a refusal reads the same in both engines. `:undefined` stands for a key
  the op left out.
  """

  @doc "`Number.isInteger/1`: an integer, or a float with no fraction."
  @spec integer?(term()) :: boolean()
  def integer?(value) when is_integer(value), do: true
  def integer?(value) when is_float(value), do: value == trunc(value)
  def integer?(_value), do: false

  @doc "An integer >= 1, as seam 1's `isWhole`."
  @spec whole?(term()) :: boolean()
  def whole?(value), do: integer?(value) and value >= 1

  @doc "The integer a `Number.isInteger` value names."
  @spec to_integer(number()) :: integer()
  def to_integer(value) when is_integer(value), do: value
  def to_integer(value) when is_float(value), do: trunc(value)

  @doc "A JSON value as `${value}` prints it."
  @spec str(term()) :: String.t()
  def str(:undefined), do: "undefined"
  def str(nil), do: "null"
  def str(value) when is_binary(value), do: value
  def str(value) when is_boolean(value), do: to_string(value)
  def str(value) when is_integer(value), do: Integer.to_string(value)

  def str(value) when is_float(value) do
    if integer?(value),
      do: Integer.to_string(trunc(value)),
      else: :erlang.float_to_binary(value, [:short])
  end

  def str(value) when is_list(value),
    do: Enum.map_join(value, ",", fn item -> if item == nil, do: "", else: str(item) end)

  def str(value) when is_map(value), do: "[object Object]"
end
