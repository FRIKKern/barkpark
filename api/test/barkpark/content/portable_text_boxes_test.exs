defmodule Barkpark.Content.PortableTextBoxesTest do
  @moduledoc """
  Custom blocks with one `_key` are all stored as they were, after any number of
  saves of something else. The first save gave the second one a new key, and the
  page, which still named both by the old one, stored the first one twice in the
  next.

  The page here is not drawn again between its saves, as in the editor, and each
  save is looked at. Synthetic fixtures only.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.{PortableText, PortableTextMerge}

  defp words(key, text) do
    %{
      "_type" => "block",
      "_key" => key,
      "style" => "normal",
      "markDefs" => [],
      "children" => [%{"_type" => "span", "_key" => "a", "text" => text, "marks" => []}]
    }
  end

  defp box(n, more \\ %{}),
    do: Map.merge(%{"_type" => "pic", "_key" => "m", "caption" => "P#{n}", "x" => n}, more)

  # Shows the same in the editor as any other, and holds something else.
  defp twin(n), do: box(n, %{"caption" => "Same"})

  defp html(blocks), do: PortableText.to_html(blocks)
  defp boxes(blocks), do: Enum.filter(blocks, &(&1["_type"] != "block"))
  defp text(%{"children" => [%{"text" => text}]}), do: text

  # Five saves of the same page, a letter more in its first word each time.
  defp saves(html, stored) do
    1..5
    |> Enum.scan(stored, fn n, stored ->
      word = "one" <> String.duplicate("x", n)
      saved = html |> String.replace("one", word) |> PortableText.from_html(stored)
      assert text(hd(saved)) == word
      saved
    end)
  end

  test "all stay as they were through five saves of a word" do
    for boxes <- [
          [box(1), box(2)],
          [box(1), box(2, %{"_type" => "quote"}), box(3)],
          [twin(1), twin(2)],
          [twin(1), box(2), twin(3)]
        ],
        rest <- [boxes, Enum.flat_map(boxes, &[&1, words("t#{&1["x"]}#{&1["caption"]}", "two")])] do
      stored = [words("k1", "one") | rest]
      for saved <- saves(html(stored), stored), do: assert(tl(saved) == rest)
    end
  end

  test "two that are the same in everything both stay" do
    stored = [words("k1", "one"), box(1), words("k2", "two"), box(1)]
    for saved <- saves(html(stored), stored), do: assert(tl(saved) == tl(stored))
  end

  test "a box with the key of a paragraph stays too" do
    for stored <- [
          [words("k1", "one"), words("m", "two"), box(1)],
          [words("k1", "one"), box(1), words("m", "two")],
          [words("m", "one"), box(1), box(2)]
        ],
        saved <- saves(html(stored), stored) do
      assert boxes(saved) == boxes(stored)

      assert Enum.map(tl(saved), &Map.delete(&1, "_key")) ==
               Enum.map(tl(stored), &Map.delete(&1, "_key"))
    end
  end

  test "a box taken out stays out, and the others stay" do
    [k1, k2] = [words("k1", "one"), words("k2", "two")]

    # Which of two is out cannot be told by the key: the first one stays, as before.
    for page <- [[k1, k2, box(2)], [k1, box(1), k2]],
        saved <- saves(html(page), [k1, box(1), k2, box(2)]) do
      assert boxes(saved) == [box(1)]
    end

    # With a key of its own it is the one that was left, also when a key looks like
    # one a save made.
    for {key, other} <- [{"a", "an1"}, {"an1", "a"}, {"ite", "item1"}] do
      left = box(1, %{"_key" => key})
      stored = [k1, box(2, %{"_key" => other}), k2, left]
      for saved <- saves(html([k1, k2, left]), stored), do: assert(boxes(saved) == [left])
    end
  end

  test "a copy is like the one it was made of, in every save" do
    stored = [words("k1", "one"), box(1), words("k2", "two"), box(9, %{"_key" => "mn1"})]
    page = [words("k1", "one"), box(1), words("k2", "two"), box(1)]

    for saved <- saves(html(page), stored) do
      assert [first, copy] = boxes(saved)
      assert first == box(1) and copy["_key"] != "m"
      assert Map.delete(copy, "_key") == Map.delete(first, "_key")
    end
  end

  test "a box with a field that a list item has is read as before" do
    for field <- ["bullet", nil] do
      stored = [words("k1", "one"), box(1), box(2, %{"listItem" => field})]
      for saved <- saves(html(stored), stored), do: assert(hd(boxes(saved)) == box(1))
    end
  end

  test "a save beside another editor's: all stay in the merge, with the keys they had" do
    stored = [words("k1", "one"), box(1), words("k2", "two"), box(2), words("k3", "three")]
    more = put_in(List.last(stored), ["children", Access.at(0), "text"], "three more")

    for theirs <- [
          List.replace_at(stored, 4, more),
          stored ++ [words("k9", "new")],
          stored ++ [box(3)],
          List.replace_at(stored, 3, box(2, %{"caption" => "New words"}))
        ] do
      mine = stored |> html() |> String.replace("one", "onex") |> PortableText.from_html(stored)
      assert {:ok, merged} = PortableTextMerge.merge(stored, mine, theirs)
      assert [text(hd(merged)) | tl(merged)] == ["onex" | tl(theirs)]
    end
  end

  test "a new box with a key another editor has just used gets its own in the merge" do
    stored = [words("k1", "one"), words("k2", "two")]
    [mine, theirs] = for n <- 1..2, do: List.insert_at(stored, n, box(n))
    assert {:ok, merged} = PortableTextMerge.merge(stored, mine, theirs)
    assert ["m", key] = merged |> boxes() |> Enum.map(& &1["_key"])
    assert key != "m"
  end
end
