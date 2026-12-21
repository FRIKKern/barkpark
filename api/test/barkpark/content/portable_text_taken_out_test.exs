defmodule Barkpark.Content.PortableTextTakenOutTest do
  @moduledoc """
  What a post that takes a block out of a rich text reads as, without a page
  (task-b053fb1c828b5f2c): the outline of a post's HTML, the stored block a
  box names, and `Forms.object_from_form/3` for a rich text at any depth.
  """

  use ExUnit.Case, async: true

  alias Barkpark.Content.Forms
  alias Barkpark.Content.PortableText
  alias Barkpark.Content.PortableText.TakenOut

  defp text(key, words) do
    %{
      "_type" => "block",
      "_key" => key,
      "style" => "normal",
      "markDefs" => [],
      "children" => [%{"_type" => "span", "_key" => key <> "s", "text" => words, "marks" => []}]
    }
  end

  defp pic(key, caption \\ "Pic"),
    do: %{"_type" => "pic", "_key" => key, "caption" => caption, "crop" => %{"x" => 0.5}}

  defp html(blocks), do: PortableText.to_html(blocks)

  describe "outline/2" do
    test "names each box and empty paragraph, in order" do
      assert PortableText.outline(
               html([text("a", "one"), pic("p"), text("e", ""), text("b", "x")])
             ) ==
               [:text, {:box, "p"}, :empty, :text]
    end

    test "is one for two spellings of one HTML" do
      drawn = html([text("a", ~s(say "hi")), pic("p")])

      assert PortableText.outline(drawn) ==
               PortableText.outline(String.replace(drawn, "&quot;", ~s(")))
    end
  end

  describe "from_html/3" do
    test "a box that names no stored block reads as nothing" do
      assert PortableText.from_html(html([text("a", "one"), pic("p")]), [text("a", "one")]) ==
               [text("a", "one")]
    end

    test "inside TakenOut.around/2 a box brings the block it names back, unchanged" do
      all = [text("a", "one"), pic("p"), text("e", ""), text("b", "two")]
      left = [hd(all), List.last(all)]

      assert TakenOut.around([pic("p"), text("e", "")], fn ->
               PortableText.from_html(html(all), left)
             end) == all

      # And nothing of it is left after.
      assert PortableText.from_html(html(all), left) |> Enum.map(& &1["_key"]) |> hd() == "a"
      refute pic("p") in PortableText.from_html(html(all), left)
    end

    test "a stored block wins over one taken out under its key" do
      now = [text("a", "one"), pic("p", "New")]

      assert TakenOut.around([pic("p", "Old")], fn -> PortableText.from_html(html(now), now) end) ==
               now
    end

    test "two boxes of one _key are each their own block" do
      same = [pic("p", "One"), pic("p", "Two"), text("b", "two")]
      typed = String.replace(html(same), ">two<", ">twoA<")

      assert [%{"caption" => "One"}, %{"caption" => "Two"}, _] =
               PortableText.from_html(typed, same)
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

  for {name, typed?} <- [
        {"a word typed keeps the custom block", true},
        {"a removal is written", false}
      ] do
    @typed typed?
    test "at every depth, #{name}" do
      value = [text("a", "one"), pic("p"), text("b", "two")]
      content = stored(value)

      for path <- paths() do
        post =
          if @typed,
            do: String.replace(html(value), "two", "twoA"),
            else: html([hd(value), List.last(value)])

        drawn = stored(html(value))
        posted = put_in(drawn, path, post)
        saved = Forms.object_from_form(@meta, posted, content)
        got = get_in(saved, path)

        if @typed,
          do: assert([%{"_key" => "a"}, %{"caption" => "Pic"}, %{"_key" => "b"}] = got),
          else: assert(got == [hd(value), List.last(value)])

        # The others keep their bytes.
        for other <- paths(), other != path do
          assert get_in(saved, other) == value
        end
      end
    end
  end
end
