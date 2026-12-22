defmodule Barkpark.Content.PortableTextTakenOutTest do
  @moduledoc """
  What the editor's mark on a rich text post proves (task-b053fb1c828b5f2c),
  without a page: `PortableText.TakenOut`, and `Forms.object_from_form/3` for
  a rich text at any depth.
  """
  use ExUnit.Case, async: true

  import BarkparkWeb.RichTextRemoval, only: [marked: 2, marked: 3, marked: 4, pic: 1, html: 1]
  import BarkparkWeb.ObjectRichText, only: [block: 2]

  alias Barkpark.Content.Forms
  alias Barkpark.Content.PortableText
  alias Barkpark.Content.PortableText.TakenOut

  defp value, do: [block("a", "one"), pic("p"), block("b", "two")]
  defp left, do: [block("a", "one"), block("b", "two")]

  test "from_html/3 reads past the mark" do
    assert PortableText.from_html(marked(html(value()), [pic("x")]), value()) == value()
    assert TakenOut.html(marked("<p>a</p>", [])) == "<p>a</p>"
  end

  describe "onto/2 takes a block out" do
    test "that the mark names" do
      assert TakenOut.onto(value(), marked(html(left()), [pic("p")])) == left()
    end

    test "and no other, though the post lacks it" do
      stored = [pic("new") | value()]
      assert TakenOut.onto(stored, marked(html(left()), [pic("p")])) == [pic("new") | left()]
    end

    test "never without proof" do
      post = html(left())
      changed = List.replace_at(value(), 1, %{pic("p") | "caption" => "Other"})
      other_type = List.replace_at(value(), 1, %{pic("p") | "_type" => "video"})
      twice = value() ++ [pic("p")]

      for {why, stored, posted} <- [
            {"no mark", value(), post},
            {"a mark that names none", value(), marked(post, [])},
            {"a mark that names another", value(), marked(post, [pic("q")])},
            {"a mark cut short", value(), ~s(<i data-pt-out="{&quot;ed) <> post},
            {"a mark that is no JSON", value(), ~s(<i data-pt-out="x"></i>) <> post},
            {"a mark further in", value(), post <> marked("", [pic("p")])},
            {"the box still in the text", value(), marked(html(value()), [pic("p")])},
            {"the box draws other words now", changed, marked(post, [pic("p")])},
            {"another type now", other_type, marked(post, [pic("p")])},
            {"two blocks of the key", twice, marked(post, [pic("p")])},
            {"a text block of the key", value(), marked(post, [%{pic("p") | "_key" => "a"}])}
          ] do
        assert TakenOut.onto(stored, posted) == stored, why
      end
    end
  end

  test "keep/3 puts back what a marked post lacks and did not take out" do
    stored = [block("a", "one"), pic("p"), pic("q"), block("b", "two")]
    typed = marked("<p>oneA</p><p>two</p>", [pic("p")])
    rest = TakenOut.onto(stored, typed)
    read = PortableText.from_html(typed, rest)

    assert [%{"_key" => "a"}, %{"_key" => "q"}, %{"_key" => "b"}] =
             TakenOut.keep(read, rest, typed)

    assert TakenOut.keep(read, rest, "<p>oneA</p><p>two</p>") == read
  end

  describe "undo" do
    # Each post in turn, stored, with what is remembered after it.
    defp posts(stored, posts) do
      Enum.reduce(posts, {stored, []}, fn posted, {stored, known} ->
        TakenOut.around(known, fn -> {TakenOut.onto(stored, posted), TakenOut.now()} end)
      end)
      |> elem(0)
    end

    test "brings the block back as it was, where it was" do
      gone = marked(html(left()), [pic("p")])
      back = marked(html(value()), [], [pic("p")])
      assert posts(value(), [gone]) == left()
      assert posts(value(), [gone, back]) == value()
      assert posts(value(), [gone, back, gone]) == left()
      assert posts(value(), [gone, back, gone, back]) == value()
    end

    test "of two blocks side by side keeps their order, whichever went first" do
      [p, q] = [pic("p"), pic("q")]
      both = [block("a", "one"), p, q]

      for [first, second] <- [[p, q], [q, p]] do
        one = both -- [first]

        assert posts(both, [
                 marked(html(one), [first]),
                 marked(html([hd(both)]), [first, second]),
                 marked(html(one), [first], [second]),
                 marked(html(both), [], [first, second])
               ]) == both
      end
    end

    test "is only of the editor that took it out, and only of a block remembered" do
      gone = marked(html(left()), [pic("p")])
      assert posts(value(), [gone, marked(html(value()), [], [pic("p")], "e2")]) == left()
      assert posts(left(), [marked(html(value()), [], [pic("p")])]) == left()
    end

    test "a block put back by someone else is not taken out again by the old mark" do
      gone = marked(html(left()), [pic("p")])
      {_, known} = TakenOut.around([], fn -> {TakenOut.onto(value(), gone), TakenOut.now()} end)
      assert TakenOut.around(known, fn -> TakenOut.onto(value(), gone) end) == value()
    end

    test "nothing is remembered outside around/2, and a bounded number in it" do
      assert TakenOut.onto(value(), marked(html(left()), [pic("p")])) == left()
      assert TakenOut.now() == []

      many = for i <- 1..250, do: pic("p#{i}")

      known =
        TakenOut.around([], fn ->
          assert TakenOut.onto(many, marked("<p>a</p>", many)) == []
          TakenOut.now()
        end)

      assert length(known) == 200
    end
  end

  # A rich text in a list in an object, in an object in an object, and in a
  # list in a row: restored from the posted HTML at each depth.
  @rt %{"name" => "rt", "type" => "richText"}
  @inner %{"name" => "inner", "type" => "composite", "fields" => [@rt]}
  @rows %{
    "name" => "rows",
    "type" => "arrayOf",
    "of" => [%{"type" => "composite", "name" => "row", "fields" => [@rt, @inner]}]
  }
  @meta %{"name" => "meta", "type" => "composite", "fields" => [@inner, @rows]}

  defp paths,
    do: [
      ["inner", "rt"],
      ["rows", Access.at(0), "rt"],
      ["rows", Access.at(0), "inner", "rt"]
    ]

  defp stored(value) do
    row = %{"_type" => "row", "_key" => "r1", "rt" => value, "inner" => %{"rt" => value}}
    %{"inner" => %{"rt" => value}, "rows" => [row]}
  end

  test "at every depth a word typed keeps the custom block, a removal is written" do
    content = stored(value())
    typed = String.replace(html(value()), "two", "twoA")

    for path <- paths(), {post, keys} <- [{typed, ~w(a p b)}, {removal(), ~w(a b)}] do
      saved = Forms.object_from_form(@meta, put_in(stored(html(value())), path, post), content)
      assert saved |> get_in(path) |> Enum.map(& &1["_key"]) == keys

      # The others keep their bytes.
      for other <- paths(), other != path do
        assert get_in(saved, other) == value()
      end
    end
  end

  defp removal, do: marked(html(left()), [pic("p")])
end
