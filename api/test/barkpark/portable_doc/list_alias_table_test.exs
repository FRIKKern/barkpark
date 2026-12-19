defmodule Barkpark.PortableDoc.ListAliasTableTest do
  @moduledoc """
  The list alias names live in one table (`Spec.Fields`, #28460). The spec's
  alias map and the BPML parser (`Bpml.ListItems`) both read it, so a name
  added to one and not the other fails here, name by name.
  """
  use ExUnit.Case, async: true

  alias Barkpark.PortableDoc.Bpml.ListItems
  alias Barkpark.PortableDoc.Spec.Fields

  # The spec's list aliases: every alias whose canonical type is `list`, with
  # the kind its forced fields give it.
  defp spec_list_aliases do
    for {name, {"list", set}} <- Fields.aliases(), into: %{} do
      {name, if(set["ordered"] == true, do: :ordered, else: :unordered)}
    end
  end

  # The parser's list aliases: every list type it accepts but `list` itself.
  defp parser_list_aliases do
    for name <- ListItems.list_types(), name != "list", into: %{} do
      {name, ListItems.alias_kind(name)}
    end
  end

  test "the spec and the parser name the same list aliases, each the same kind" do
    spec = spec_list_aliases()
    parser = parser_list_aliases()

    assert Map.keys(spec) -- Map.keys(parser) == [], "only the spec names these"
    assert Map.keys(parser) -- Map.keys(spec) == [], "only the parser names these"

    for {name, kind} <- spec do
      assert parser[name] == kind, "#{name}: spec #{kind}, parser #{inspect(parser[name])}"
    end
  end

  test "the table is not empty and holds both kinds" do
    assert [_ | _] = Fields.unordered_list_aliases()
    assert [_ | _] = Fields.ordered_list_aliases()
    assert MapSet.new(Map.values(spec_list_aliases())) == MapSet.new([:ordered, :unordered])
  end

  test "the parser draws every alias as a list" do
    for name <- Map.keys(spec_list_aliases()) do
      assert ListItems.list?(%{"type" => name, "items" => ["One"]}), name
    end
  end
end
