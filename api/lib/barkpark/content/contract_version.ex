defmodule Barkpark.Content.ContractVersion do
  @moduledoc """
  Parses the X-BP-Contract header. An absent or empty value selects 0.1.
  """

  @spec parse(term()) :: {:ok, :v0_1 | :v0_2} | {:error, :invalid_contract}
  def parse(value) when value in [nil, "", "0.1"], do: {:ok, :v0_1}
  def parse("0.2"), do: {:ok, :v0_2}
  def parse(_), do: {:error, :invalid_contract}
end
