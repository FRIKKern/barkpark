defmodule Barkpark.Content.ContractVersionTest do
  use ExUnit.Case, async: true

  alias Barkpark.Content.ContractVersion

  test "an absent, empty or explicit 0.1 header selects 0.1" do
    for header <- [nil, "", "0.1"] do
      assert ContractVersion.parse(header) == {:ok, :v0_1}
    end
  end

  test "0.2 selects the new contract" do
    assert ContractVersion.parse("0.2") == {:ok, :v0_2}
  end

  test "whitespace, unsupported versions and malformed values are invalid" do
    for header <- [" ", "\t", " 0.1", "0.2 ", "0.3", "1.0", "invalid", ["0.2"], 2] do
      assert ContractVersion.parse(header) == {:error, :invalid_contract}
    end
  end
end
