defmodule Barkpark.Content.Forms.PickedOverTest do
  @moduledoc "task-4a756d15b1672d5a: a pick is written into the reference stored there."
  use ExUnit.Case, async: true

  alias Barkpark.Content.Forms.PickedOver

  @reference %{"type" => "reference", "refType" => "author"}
  @image %{"type" => "image"}

  defp field(decl, name), do: Map.put(decl, "name", name)
  defp list(of), do: %{"type" => "arrayOf", "of" => of}
  defp object(fields), do: %{"type" => "composite", "fields" => fields}

  defp ref(id, more \\ %{}),
    do: Map.merge(%{"_type" => "reference", "_ref" => id, "_weak" => true, "note" => "n"}, more)

  # What the form's coercion makes of a posted id, by the server's flag.
  defp made(id), do: [%{"_ref" => id, "_type" => "reference"}, id]

  defp keep(decl, posted, raw, stored) do
    PickedOver.keep(%{"f" => posted}, %{"f" => raw}, %{"f" => stored}, [field(decl, "f")])["f"]
  end

  test "another document: the id alone changes, whichever shape the form made of it" do
    for posted <- made("b"), do: assert(keep(@reference, posted, "b", ref("a")) == ref("b"))
  end

  test "the same document, a removed one and a first one are left as posted" do
    for posted <- made("a"), do: assert(keep(@reference, posted, "a", ref("a")) == posted)
    assert keep(@reference, "", "", ref("a")) == ""

    for posted <- made("b"),
        stored <- [nil, "", "a"],
        do: assert(keep(@reference, posted, "b", stored) == posted)
  end

  test "a reference sent as an object says itself what it holds" do
    whole = %{"_type" => "reference", "_ref" => "b"}
    assert keep(@reference, whole, whole, ref("a")) == whole
  end

  test "in an object, and in an object in it" do
    decl = object([field(@reference, "r"), field(object([field(@reference, "r")]), "in")])
    stored = %{"r" => ref("a"), "in" => %{"r" => ref("a")}}

    for made <- made("b") do
      posted = %{"r" => made, "in" => %{"r" => made}, "s" => "x"}
      raw = %{"r" => "b", "in" => %{"r" => "b"}, "s" => "x"}

      assert keep(decl, posted, raw, stored) ==
               %{"r" => ref("b"), "in" => %{"r" => ref("b")}, "s" => "x"}
    end
  end

  test "a row of a list of references keeps its key, and the others are as posted" do
    stored = [ref("a", %{"_key" => "k1"}), ref("c", %{"_key" => "k2"})]

    for {b, c} <- Enum.zip(made("b"), made("c")) do
      assert keep(list(@reference), [b, c], %{"0" => "b", "1" => "c"}, stored) ==
               [ref("b", %{"_key" => "k1"}), c]
    end
  end

  test "an emptied row of references or images is still that row, and is filled again" do
    for {of, type} <- [{@reference, "reference"}, {@image, "image"}] do
      row = %{"_key" => "k1", "_type" => type, "more" => 1}
      empty = %{"_key" => "k1", "_type" => type}
      assert keep(list(of), [""], %{"0" => ""}, [row]) == [empty]
    end

    empty = %{"_key" => "k1", "_type" => "reference"}

    for made <- made("b"),
        do:
          assert(keep(list(@reference), [made], ["b"], [empty]) == [Map.put(empty, "_ref", "b")])
  end

  test "an object row is found by its key; a keyless one by its place while the list is as long" do
    decl = list(object([field(@reference, "r")]))
    stored = [%{"_key" => "k1", "r" => ref("a")}, %{"_key" => "k2", "r" => ref("c")}]
    posted = [%{"_key" => "k2", "r" => "b"}]
    assert keep(decl, posted, posted, stored) == [%{"_key" => "k2", "r" => ref("b")}]

    plain = Enum.map(stored, &Map.delete(&1, "_key"))
    assert keep(decl, [%{"r" => "b"}], [%{"r" => "b"}], plain) == [%{"r" => "b"}]

    assert [%{"r" => first}, %{"r" => "c"}] =
             keep(decl, [%{"r" => "b"}, %{"r" => "c"}], [%{"r" => "b"}, %{"r" => "c"}], plain)

    assert first == ref("b")
  end

  test "in a list of several kinds of row, by the kind the row names" do
    kinds = [
      Map.put(object([field(@reference, "r")]), "name", "card"),
      Map.put(object([field(%{"type" => "string"}, "r")]), "name", "note")
    ]

    stored = [
      %{"_type" => "card", "_key" => "k1", "r" => ref("a")},
      %{"_type" => "note", "_key" => "k2", "r" => "a"}
    ]

    posted = Enum.map(stored, &Map.put(&1, "r", "b"))
    assert [%{"r" => first}, %{"r" => "b"}] = keep(list(kinds), posted, posted, stored)
    assert first == ref("b")
  end
end
