defmodule Barkpark.PortableDoc.Bpml.MasterRef do
  @moduledoc """
  Attribute conversion for linked master instances. An empty version means
  follow latest. An absent version may have been hidden and must stay absent.
  """

  alias Barkpark.PortableDoc.Bpml.{Parser, UnprintableError}

  def parse(block, cur) do
    if block["master"] in [nil, ""] do
      error =
        Parser.err(
          "missing-attr",
          "<master-ref> needs a master id",
          Parser.line(cur),
          ~s(add master="…" to the reference)
        )

      {:skip, [error], cur}
    else
      block = if block["version"] == "", do: Map.put(block, "version", nil), else: block
      {:ok, block, cur}
    end
  end

  def print_attrs(b) do
    case Map.fetch(b, "version") do
      :error -> b
      {:ok, nil} -> Map.put(b, "version", "")
      {:ok, v} when is_binary(v) and v != "" -> b
      _ -> raise UnprintableError.new(:block, "master-ref")
    end
  end
end
