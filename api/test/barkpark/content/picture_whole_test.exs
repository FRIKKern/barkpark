defmodule Barkpark.Content.PictureWholeTest do
  @moduledoc """
  task-55c5fa3274ae1182: an image is one whole. Two editors (A and B) change a
  row of an image list: their changes are both kept while the row shows the same
  picture, and never mixed between two. In an undo (`ValueUndo`) and in a save
  that crosses another (`ObjectRebase`).
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.Forms.ObjectRebase
  alias Barkpark.Content.{Picture, ValueUndo}

  @caption %{"name" => "caption", "type" => "string"}
  @image %{"type" => "image", "fields" => [@caption, %{"name" => "alt", "type" => "string"}]}
  @list %{"name" => "pics", "type" => "arrayOf", "of" => @image}

  @crop %{"top" => 0.2, "bottom" => 0, "left" => 0, "right" => 0}
  @hotspot %{"x" => 0.1, "y" => 0.1, "width" => 0.2, "height" => 0.2}
  @parts %{"crop" => @crop, "hotspot" => @hotspot, "caption" => "Old", "alt" => "Old alt"}
  @key %{"_key" => "k1"}

  # The two shapes an image is stored in.
  defp shapes do
    for ref <- [
          &%{"asset" => %{"_type" => "reference", "_ref" => "image-#{&1}"}},
          &%{"url" => "/#{&1}.jpg", "assetId" => &1, "width" => 3}
        ],
        do: fn id, more -> @key |> Map.merge(ref.(id)) |> Map.merge(more) end
  end

  defp undo(from, to, now), do: ValueUndo.revert_steps([{from, to}], now, @list)

  defp save(mine, base, theirs) do
    schema = %{fields: [@list]}
    ObjectRebase.onto(%{"pics" => mine}, %{"pics" => base}, %{"pics" => theirs}, schema)["pics"]
  end

  test "A removed the image, B chose another there, A undoes: B's image is as B left it" do
    for one <- shapes(), two <- shapes(), more <- [%{}, %{"caption" => "B's"}] do
      theirs = [two.("b", more)]
      assert undo([@key], [one.("a", @parts)], theirs) == theirs
    end
  end

  test "A undoes a change on a picture B has since replaced or removed: nothing of it lands" do
    for image <- shapes(), theirs <- [image.("b", %{}), @key] do
      with_parts = image.("a", @parts)
      without = image.("a", %{})
      # A chose the image, changed all of its parts, or took them off.
      assert undo([image.("c", %{})], [with_parts], [theirs]) == [theirs]
      assert undo([with_parts], [without], [theirs]) == [theirs]
      assert undo([without], [with_parts], [theirs]) == [theirs]
    end
  end

  test "on the same picture, A's undo takes A's change back and keeps B's" do
    for image <- shapes() do
      [was, mine] = [image.("a", %{"caption" => "Was"}), image.("a", %{"caption" => "A's"})]
      both = Map.put(mine, "crop", @crop)
      assert undo([mine], [was], [both]) == [Map.put(was, "crop", @crop)]
    end

    # No one else was there: a removal comes back whole.
    for image <- shapes(),
        do: assert(undo([@key], [image.("a", @parts)], [@key]) == [image.("a", @parts)])
  end

  test "an image in an object, or a list of several kinds, is one whole as well" do
    [image | _] = shapes()
    box = %{"type" => "composite", "fields" => [Map.put(@image, "name", "pic")]}
    [was, theirs] = [%{"pic" => image.("a", @parts)}, %{"pic" => image.("b", %{}), "note" => "B"}]
    assert ValueUndo.revert(%{"pic" => image.("c", %{})}, was, theirs, box) == theirs

    kinds = %{"type" => "arrayOf", "of" => [Map.put(@image, "name", "photo"), box]}
    typed = &Map.put(&1, "_type", "photo")
    theirs = [typed.(image.("b", %{}))]
    from = [typed.(@key)]
    assert ValueUndo.revert(from, [typed.(image.("a", @parts))], theirs, kinds) == theirs
  end

  test "a save: A removed or chose the picture, B had changed the old one" do
    for image <- shapes(), mine <- [@key, image.("c", %{}), image.("c", %{"alt" => "A's"})] do
      base = [image.("a", %{"caption" => "Was"})]
      assert save([mine], base, [image.("a", @parts)]) == [mine]
      # B chose one too: A's save is the later.
      assert save([mine], base, [image.("b", @parts)]) == [mine]
    end
  end

  test "a save: B chose or removed the picture, A had changed the old one" do
    for image <- shapes(),
        theirs <- [@key, image.("b", %{}), image.("b", %{"caption" => "B's"})] do
      base = [image.("a", %{"caption" => "Was"})]
      assert save([image.("a", @parts)], base, [theirs]) == [theirs]
      # And a row A left alone.
      assert save(base, base, [theirs]) == [theirs]
    end
  end

  test "a save: both changed the same picture, and both are kept" do
    for image <- shapes() do
      base = image.("a", %{"caption" => "Was"})
      [mine, theirs] = [%{base | "caption" => "A's"}, Map.put(base, "crop", @crop)]
      both = Map.put(mine, "crop", @crop)
      assert save([mine], [base], [theirs]) == [both]
      assert save([theirs], [base], [mine]) == [both]
    end
  end

  test "a save: words written where there is no picture yet go with the one chosen there" do
    for image <- shapes() do
      words = Map.put(@key, "caption", "Words")
      chosen = image.("b", %{})
      with_words = Map.put(chosen, "caption", "Words")
      assert save([words], [@key], [chosen]) == [with_words]
      assert save([chosen], [@key], [words]) == [with_words]
    end
  end

  test "a save: a row the store does not have is written as posted, of any kind" do
    for image <- shapes() do
      [old, new] = [image.("a", %{}), Map.put(image.("b", @parts), "_key", "k2")]
      assert save([old, new], [old], [old]) == [old, new]
      assert save([new], [], []) == [new]
    end

    list = %{"name" => "pics", "type" => "arrayOf", "of" => %{"type" => "string"}}
    [row, schema] = [%{"_key" => "k", "title" => "Kept"}, %{fields: [list]}]

    assert ObjectRebase.onto(%{"pics" => [row]}, %{"pics" => []}, %{"pics" => []}, schema) == %{
             "pics" => [row]
           }
  end

  # A row with no `_key` goes by its place, and may be another row by now.
  test "a save: a row without a key is written as posted, as before" do
    [_, image] = shapes()
    row = &(&1 |> image.(&2) |> Map.delete("_key"))
    [mine, base] = [row.("a", %{"caption" => "A's"}), row.("a", %{})]
    assert save([mine], [base], [row.("b", %{}), base]) == [mine]
  end

  test "which picture an image names" do
    for {image, picture} <- [
          {%{"asset" => %{"_ref" => "asset-1"}}, {:id, "1"}},
          {%{"asset" => %{"_ref" => "drafts.asset-1"}, "url" => "/a"}, {:id, "1"}},
          {%{"assetId" => "1", "url" => "/a"}, {:id, "1"}},
          {%{"url" => "/a", "assetId" => ""}, {:url, "/a"}},
          {%{"_key" => "k", "caption" => "Words"}, nil},
          {%{"asset" => %{"_type" => "reference"}}, nil},
          {%{"url" => "", "assetId" => ""}, nil},
          {nil, nil}
        ],
        do: assert(Picture.of(image) == picture)
  end
end
