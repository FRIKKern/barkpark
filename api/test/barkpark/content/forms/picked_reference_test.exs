defmodule Barkpark.Content.Forms.PickedReferenceTest do
  @moduledoc "task-4a756d15b1672d5a: what follows a reference to another document."
  use ExUnit.Case, async: true

  alias Barkpark.Content.Forms.PickedReference

  @stored %{
    "_type" => "reference",
    "_ref" => "a",
    "_key" => "k",
    "_weak" => true,
    "_strengthenOnPublish" => %{"type" => "book"},
    "note" => "n"
  }
  @strong %{"_type" => "reference", "_ref" => "b", "_key" => "k", "note" => "n"}

  test "a strong field: the new reference is strong, and waits for nothing" do
    assert PickedReference.put(%{"type" => "reference"}, @stored, "b") == @strong
    assert PickedReference.put(%{"type" => "reference", "weak" => false}, @stored, "b") == @strong
  end

  test "a weak field: it stays weak, and waits for nothing" do
    assert PickedReference.put(%{"type" => "reference", "weak" => true}, @stored, "b") ==
             Map.put(@strong, "_weak", true)
  end

  test "the same document again changes nothing" do
    for field <- [%{"type" => "reference"}, %{"type" => "reference", "weak" => true}],
        do: assert(PickedReference.put(field, @stored, "a") == @stored)
  end
end
