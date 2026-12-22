defmodule Barkpark.Content.Forms.PickedReferenceTest do
  @moduledoc "task-084d5e8471b6e403: what follows a reference to another document."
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

  # A strong one there would keep the document from being deleted.
  test "a weak field: a reference that was strong, or is new, is weak" do
    weak = %{"type" => "reference", "weak" => true}

    for stored <- [Map.delete(@stored, "_weak"), %{@stored | "_weak" => false}],
        do: assert(PickedReference.put(weak, stored, "b")["_weak"] == true)

    assert PickedReference.new(weak, "b") ==
             %{"_type" => "reference", "_ref" => "b", "_weak" => true}

    assert PickedReference.new(%{weak | "weak" => false}, "b") ==
             %{"_type" => "reference", "_ref" => "b"}

    # What the save makes of an id with `:canonical_shape_writes` on.
    list = %{"name" => "l", "type" => "arrayOf", "of" => weak}
    params = Barkpark.Content.Forms.object_from_form(%{"fields" => [list]}, %{"l" => ["b"]}, nil)
    assert params == %{"l" => [%{"_type" => "reference", "_ref" => "b", "_weak" => true}]}
  end

  test "the same document again changes nothing" do
    for field <- [%{"type" => "reference"}, %{"type" => "reference", "weak" => true}],
        do: assert(PickedReference.put(field, @stored, "a") == @stored)
  end
end
