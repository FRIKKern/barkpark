defmodule Barkpark.Plugins.Sheets.UniqueKey do
  @moduledoc """
  UNIQUE's sameness rule, kept out of the engine. Excel's UNIQUE ignores case
  in text and compares numbers by value, so `Apple` and `apple` are one value,
  and so are `1` and `1.0`. The caller keeps the first occurrence.
  """

  @doc "The key two values share when UNIQUE treats them as one."
  @spec key(term()) :: term()
  def key(v) when is_binary(v), do: {:text, String.downcase(v)}
  def key(v) when is_float(v) and v == trunc(v), do: trunc(v)
  def key(v), do: v
end
