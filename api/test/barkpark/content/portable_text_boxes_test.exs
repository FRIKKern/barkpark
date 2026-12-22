defmodule Barkpark.Content.PortableTextBoxesTest do
  @moduledoc """
  Two custom blocks with one `_key` are both stored as they were, after any number
  of saves of something else. The first save gave the second one a new key, and the
  page, which still named both by the old one, stored the first one twice in the
  next.

  The page here is not drawn again between its saves, as in the editor. Synthetic
  fixtures only.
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

  defp pic(n, more \\ %{}),
    do: Map.merge(%{"_type" => "pic", "_key" => "m", "caption" => "P#{n}", "x" => n}, more)

  # Shows the same in the editor as any other, and holds something else.
  defp twin(n), do: %{"_type" => "pic", "_key" => "m", "caption" => "Same", "x" => n}

  defp html(blocks), do: PortableText.to_html(blocks)
  defp box(block), do: html([block])
  defp save(html, stored), do: PortableText.from_html(html, stored)

  # The same page saves again and again, a word more each time.
  defp saves(html, stored, times \\ 4) do
    Enum.reduce(1..times, stored, fn n, stored ->
      saved = html |> String.replace("one", "one" <> String.duplicate("x", n)) |> save(stored)
      assert text(hd(saved)) == "one" <> String.duplicate("x", n)
      saved
    end)
  end

  defp text(%{"children" => [%{"text" => text}]}), do: text
  defp boxes(blocks), do: Enum.filter(blocks, &(&1["_type"] != "block"))
  defp held(blocks), do: blocks |> boxes() |> Enum.map(&Map.delete(&1, "_key"))

  test "both stay as they were through four saves of a word" do
    for two <- [
          [pic(1), pic(2)],
          [twin(1), twin(2)],
          [twin(1), twin(1)],
          [twin(1), pic(2), twin(3)]
        ],
        stored <- [
          [words("k1", "one")] ++ two,
          [words("k1", "one")] ++
            Enum.flat_map(Enum.with_index(two), fn {box, i} ->
              [box, words("t#{i}", "two #{i}")]
            end) ++ [words("k3", "three")]
        ] do
      saved = saves(html(stored), stored)
      assert boxes(saved) == two
      assert tl(saved) == tl(stored)
    end
  end

  test "both stay when the second one got a key of its own in a save before this" do
    for key <- ["mn1", "mm1", "mn1n2"] do
      page = [words("k1", "one"), pic(1), words("k2", "two"), pic(2)]
      stored = List.update_at(page, 3, &%{&1 | "_key" => key})
      assert page |> html() |> saves(stored) |> boxes() == boxes(stored)
    end
  end

  describe "the person" do
    test "takes one out: the other one stays, whichever it was" do
      for {a, b} <- [{pic(1), pic(2)}, {twin(1), twin(2)}] do
        stored = [words("k1", "one"), a, words("k2", "two"), b, words("k3", "three")]

        for {left, out} <- [{b, 1}, {a, 3}] do
          page = stored |> List.delete_at(out) |> html()
          assert page |> saves(stored) |> boxes() == [left]
        end
      end
    end

    test "takes one of two out that look the same and stand together: not known, both stay" do
      stored = [words("k1", "one"), twin(1), twin(2), words("k2", "two")]
      page = stored |> List.delete_at(1) |> html()
      assert page |> saves(stored) |> boxes() == [twin(1), twin(2)]
    end

    test "moves one, and adds one" do
      stored = [words("k1", "one"), pic(1), words("k2", "two"), pic(2)]
      moved = [words("k1", "one"), pic(2), pic(1), words("k2", "two")]
      assert moved |> html() |> saves(stored) |> boxes() == [pic(2), pic(1)]

      new = %{pic(3) | "_key" => "new"}
      added = List.insert_at(stored, 1, new)
      saved = save(html(added), stored ++ [new])
      assert saved == added
      assert added |> html() |> saves(saved) |> boxes() == [new, pic(1), pic(2)]
    end

    test "copies one: the copy is like it, and does not get new keys again and again" do
      stored = [words("k1", "one"), pic(1), words("k2", "two")]
      page = html(stored) <> box(pic(1))
      once = save(page, stored)
      assert [first, copy] = boxes(once)

      assert first == pic(1) and copy == %{pic(1) | "_key" => copy["_key"]} and
               copy["_key"] != "m"

      assert page |> saves(once) |> boxes() == [first, copy]
    end

    test "copies one of two with one key: both stay, and the copy is there" do
      for {like, other} <- [{pic(1), pic(2)}, {pic(2), pic(1)}] do
        stored = [words("k1", "one"), pic(1), words("k2", "two"), pic(2)]
        page = html(stored) <> box(like)
        once = save(page, stored)
        assert [_, _, copy] = boxes(once)
        assert copy == %{like | "_key" => copy["_key"]} and copy["_key"] != "m"
        assert Enum.take(boxes(once), 2) == boxes(stored) and other in boxes(once)
        assert page |> saves(once) |> boxes() == boxes(once)
      end
    end

    test "copies one another editor has just changed: the copy is there" do
      stored = [words("k1", "one"), pic(1, %{"caption" => "New words"})]
      page = html([words("k1", "one"), pic(1)]) <> box(pic(1))
      assert [first, copy] = page |> save(stored) |> boxes()
      assert first == List.last(stored) and copy == %{first | "_key" => copy["_key"]}
    end

    test "copies one of two while another editor changes the other one: all three are there" do
      stored = [words("k1", "one"), pic(1), pic(2, %{"caption" => "New words"})]
      page = html([words("k1", "one"), pic(1)]) <> box(pic(1)) <> box(pic(2))
      assert [one, copy, two] = page |> save(stored) |> boxes()
      assert [one, two] == tl(stored) and copy == %{one | "_key" => copy["_key"]}
    end
  end

  # The page has not drawn the other editor's save yet.
  describe "another editor" do
    setup do
      %{stored: [words("k1", "one"), pic(1), words("k2", "two"), pic(2), words("k3", "three")]}
    end

    test "takes one out: it does not come back as a copy of the other", c do
      for {out, left} <- [{1, pic(2)}, {3, pic(1)}] do
        now = List.delete_at(c.stored, out)
        assert c.stored |> html() |> saves(now) |> boxes() == [left]
      end
    end

    test "moves one, adds one, and changes one", c do
      [a, p1, b, p2, z] = c.stored
      page = html(c.stored)
      changed = %{p2 | "caption" => "New words", "x" => 9}

      for now <- [[a, p2, p1, b, z], [a, p1, b, p2, z, pic(3)], [a, p1, b, changed, z]] do
        saved = saves(page, now)
        assert Enum.all?(held(saved), &(&1 in held(now)))
        assert held(saved) == Enum.uniq(held(saved))
      end

      assert page |> saves([a, p1, b, changed, z]) |> boxes() == [p1, changed]
    end

    test "saves beside this one: both boxes stay in the merge, with the keys they had", c do
      for theirs <- [
            List.update_at(
              c.stored,
              4,
              &put_in(&1, ["children", Access.at(0), "text"], "three more")
            ),
            List.insert_at(c.stored, 5, words("k9", "new")),
            List.insert_at(c.stored, 5, pic(3))
          ] do
        mine = c.stored |> html() |> String.replace("one", "onex") |> save(c.stored)
        assert {:ok, merged} = PortableTextMerge.merge(c.stored, mine, theirs)
        assert boxes(merged) == boxes(theirs)
        assert text(hd(merged)) == "onex"
        assert c.stored |> html() |> saves(merged) |> boxes() |> Enum.all?(&(&1 in boxes(theirs)))
      end
    end
  end

  test "a box with a key of its own, and one the text does not have, as before" do
    [a, b] = [%{pic(1) | "_key" => "a"}, %{pic(2) | "_key" => "an1"}]
    stored = [words("k1", "one"), a, b]
    assert stored |> html() |> saves(stored) |> boxes() == [a, b]
    # One whose key only looks like a renamed one is taken out.
    assert [words("k1", "one"), a] |> html() |> saves(stored) |> boxes() == [a]
    assert [words("k1", "one"), b] |> html() |> saves(stored) |> boxes() == [b]

    assert (html([words("k1", "one")]) <> box(%{a | "_key" => "other"}))
           |> saves(stored)
           |> boxes() == []
  end

  test "a browser's spelling of a box is the box" do
    block = pic(1, %{"caption" => ~s(5 > 4 & "så" 'x'\u00A0y)})
    stored = [words("k1", "one"), block, pic(2)]

    page =
      stored
      |> html()
      |> String.replace("&quot;så&quot;", ~s("så"))
      |> String.replace("\u00A0", "&nbsp;")

    assert page |> saves(stored) |> boxes() == [block, pic(2)]
  end
end
