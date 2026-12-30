defmodule Barkpark.Content.Forms.ImageMergeTest do
  @moduledoc """
  Two people each change their own part of one image. The save writes only
  the parts a post changed onto the image the store holds now
  (`ObjectRebase`), at the top level, in an object and in a list row.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.Forms.ObjectRebase

  @cover %{"name" => "cover", "type" => "image"}
  @card %{"name" => "card", "type" => "composite", "fields" => [@cover]}

  @schema %{
    fields: [
      @cover,
      @card,
      %{"name" => "cards", "type" => "arrayOf", "of" => @card},
      %{"name" => "gallery", "type" => "arrayOf", "of" => %{"type" => "image"}}
    ]
  }

  defp image(parts, ref \\ "image-old"),
    do:
      Map.merge(
        %{"_type" => "image", "asset" => %{"_ref" => ref, "_type" => "reference"}},
        parts
      )

  defp save(name, mine, base, theirs),
    do: ObjectRebase.onto(%{name => mine}, %{name => base}, %{name => theirs}, @schema)[name]

  defp cover(mine, base, theirs), do: save("cover", mine, base, theirs)

  test "one changed the alt text, the other the caption: both stand" do
    base = image(%{"alt" => "alt0", "caption" => "cap0"})
    mine = image(%{"alt" => "altA", "caption" => "cap0"})
    theirs = image(%{"alt" => "alt0", "caption" => "capB"})

    assert cover(mine, base, theirs) == image(%{"alt" => "altA", "caption" => "capB"})
  end

  test "one wrote the alt text, the other the caption, where there was neither: both stand" do
    base = image(%{})

    assert cover(image(%{"alt" => "altA"}), base, image(%{"caption" => "capB"})) ==
             image(%{"alt" => "altA", "caption" => "capB"})
  end

  test "each changed a language of the alt text: both stand" do
    base = image(%{"alt" => %{"nob" => "n0", "eng" => "e0"}})
    mine = image(%{"alt" => %{"nob" => "nA", "eng" => "e0"}})
    theirs = image(%{"alt" => %{"nob" => "n0", "eng" => "eB"}})

    assert cover(mine, base, theirs) == image(%{"alt" => %{"nob" => "nA", "eng" => "eB"}})
  end

  test "each added a language: both stand" do
    base = image(%{})
    mine = image(%{"alt" => %{"nob" => "nA"}})
    theirs = image(%{"alt" => %{"eng" => "eB"}})

    assert cover(mine, base, theirs) == image(%{"alt" => %{"nob" => "nA", "eng" => "eB"}})
  end

  test "both changed the same part: the last save stands, a clear too" do
    base = image(%{"alt" => "alt0", "caption" => "cap0"})
    theirs = image(%{"alt" => "altB", "caption" => "capB"})

    assert cover(image(%{"alt" => "altA", "caption" => "cap0"}), base, theirs) ==
             image(%{"alt" => "altA", "caption" => "capB"})

    assert cover(image(%{"caption" => "cap0"}), base, theirs) == image(%{"caption" => "capB"})
  end

  test "the other chose another picture: words for the old one are not put on it" do
    base = image(%{"alt" => "alt0"})
    theirs = image(%{"alt" => "new words"}, "image-new")

    assert cover(image(%{"alt" => "altA"}), base, theirs) == theirs
  end

  test "this post chose another picture: the other's words for the old one are not put on it" do
    base = image(%{"alt" => "alt0"})
    mine = image(%{}, "image-new")

    assert cover(mine, base, image(%{"alt" => "altB"})) == mine
  end

  test "a focal point is one value: never one's x with the other's y" do
    base = image(%{"focalX" => 0.1, "focalY" => 0.1, "caption" => "cap0"})
    mine = image(%{"focalX" => 0.5, "focalY" => 0.1, "caption" => "cap0"})
    theirs = image(%{"focalX" => 0.1, "focalY" => 0.9, "caption" => "capB"})

    assert cover(mine, base, theirs) ==
             image(%{"focalX" => 0.5, "focalY" => 0.1, "caption" => "capB"})
  end

  test "nobody else saved: the image is written exactly as posted" do
    base = image(%{"alt" => "alt0", "caption" => "cap0", "focalX" => 1.0})
    mine = image(%{"alt" => "altA", "focalX" => 1})

    assert cover(mine, base, base) === mine
  end

  test "the {url, assetId} shape and a bare address" do
    old = "/media/files/a.png"
    base = %{"url" => old, "assetId" => "a", "alt" => "alt0"}

    assert cover(%{base | "alt" => "altA"}, base, Map.put(base, "caption", "capB")) ==
             %{"url" => old, "assetId" => "a", "alt" => "altA", "caption" => "capB"}

    assert cover(
             %{"url" => old, "assetId" => "", "alt" => "altA"},
             old,
             %{"url" => old, "assetId" => "", "caption" => "capB"}
           ) == %{"url" => old, "assetId" => "", "alt" => "altA", "caption" => "capB"}
  end

  test "an image in an object, and in an object in a list row" do
    base = %{"cover" => image(%{"alt" => "alt0", "caption" => "cap0"})}
    mine = %{"cover" => image(%{"alt" => "altA", "caption" => "cap0"})}
    theirs = %{"cover" => image(%{"alt" => "alt0", "caption" => "capB"})}
    both = %{"cover" => image(%{"alt" => "altA", "caption" => "capB"})}

    assert save("card", mine, base, theirs) == both

    row = &Map.merge(%{"_key" => "r1", "_type" => "card"}, &1)
    assert save("cards", [row.(mine)], [row.(base)], [row.(theirs)]) == [row.(both)]
  end

  test "an image that is a list row itself, matched by its _key" do
    row = fn key, parts, ref -> Map.put(image(parts, ref), "_key", key) end
    old = "image-old"
    base = [row.("a", %{"alt" => "a0"}, old), row.("b", %{"alt" => "b0"}, old)]
    mine = [row.("a", %{"alt" => "aA"}, old), row.("b", %{"alt" => "bA"}, old)]

    theirs = [
      row.("a", %{"alt" => "a0", "caption" => "capB"}, old),
      row.("b", %{"alt" => "new words"}, "image-new")
    ]

    assert save("gallery", mine, base, theirs) == [
             row.("a", %{"alt" => "aA", "caption" => "capB"}, old),
             row.("b", %{"alt" => "new words"}, "image-new")
           ]
  end

  test "rows with no _key, another put in above them: none takes its neighbour's image" do
    row = fn alt, ref -> %{"cover" => image(%{"alt" => alt}, ref)} end
    base = [row.("a0", "image-a"), row.("b0", "image-b")]
    theirs = [row.("new words", "image-new") | base]

    # The first is untouched, the second has new words.
    mine = [row.("a0", "image-a"), row.("bA", "image-b")]
    assert save("cards", mine, base, theirs) == mine
  end

  test "new words for an image in an object in such a row stay with that image" do
    page = %{"name" => "page", "type" => "composite", "fields" => [@card]}
    schema = %{fields: [%{"name" => "rows", "type" => "arrayOf", "of" => page}]}
    row = fn alt, ref -> %{"card" => %{"cover" => image(%{"alt" => alt}, ref)}} end

    base = [row.("a0", "image-a")]
    theirs = [row.("new words", "image-new") | base]
    mine = [row.("aA", "image-a")]

    assert ObjectRebase.onto(%{"rows" => mine}, %{"rows" => base}, %{"rows" => theirs}, schema) ==
             %{"rows" => mine}
  end
end
