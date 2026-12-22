defmodule Barkpark.Content.PortableTextTypedSpaceTest do
  @moduledoc """
  A browser writes a space typed at the end of a line, or beside another space,
  as a no-break space, and turns it into a plain one when the next word is typed.
  A save in the pause between the two stored the no-break space, and it stayed
  for good: "Hello ", a pause, "world".

  A no-break space between two words is the editor's own and stays.

  Synthetic fixtures only.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.PortableText

  @nbsp "\u00A0"

  defp block(children) do
    %{
      "_type" => "block",
      "_key" => "p",
      "style" => "normal",
      "markDefs" => [],
      "children" => children
    }
  end

  defp span(key, text, marks \\ []),
    do: %{"_type" => "span", "_key" => key, "text" => text, "marks" => marks}

  # The posts of one page, one after the other, each read against what the
  # one before stored.
  defp saves(stored, posts) do
    Enum.reduce(posts, stored, fn html, stored ->
      html |> String.replace(@nbsp, "&nbsp;") |> PortableText.from_html(stored)
    end)
  end

  defp words([%{"children" => children}]), do: Enum.map(children, &(&1["text"] || :object))

  test "a word, a space, a pause, a word" do
    first = [block([span("a", "Hi")])]

    for {posts, want} <- [
          {["Hello#{@nbsp}", "Hello world"], "Hello world"},
          {["Hello#{@nbsp}", "Hello w", "Hello world#{@nbsp}", "Hello world and"],
           "Hello world and"},
          # In the middle: the browser writes two spaces as a no-break one and a plain one.
          {["one three", "one#{@nbsp} three", "one two three"], "one two three"},
          {["one three", "one #{@nbsp}three", "one two three"], "one two three"},
          {["one<br>two", "one#{@nbsp}<br>two", "one more<br>two"], "one more\ntwo"},
          {["one<br>two", "one<br>#{@nbsp}two", "one<br>a two"], "one\na two"}
        ] do
      assert first |> saves(Enum.map(posts, &"<p>#{&1}</p>")) |> words() == [want], inspect(posts)
      assert [] |> saves(Enum.map(posts, &"<p>#{&1}</p>")) |> words() == [want], inspect(posts)
    end
  end

  test "beside an object, and before bold words" do
    chip = %{"_type" => "chip", "_key" => "o", "label" => "C"}
    box = PortableText.inline_html(chip)
    stored = [block([span("a", "say"), chip, span("b", "x")])]

    assert stored
           |> saves(["<p>say#{@nbsp}#{box}x</p>", "<p>say more#{box}x</p>"])
           |> words() == ["say more", :object, "x"]
  end

  describe "a no-break space of the editor's own" do
    test "between two words stays, wherever the typing is" do
      stored = [block([span("a", "costs 10#{@nbsp}kg now")])]

      for {post, want} <- [
            {"costs 10#{@nbsp}kg nowXX", "costs 10#{@nbsp}kg nowXX"},
            {"costsXX 10#{@nbsp}kg now", "costsXX 10#{@nbsp}kg now"},
            # A letter typed right after it: the browser posts it as plain.
            {"costs 10 Xkg now", "costs 10#{@nbsp}Xkg now"},
            {"costs 10X kg now", "costs 10X#{@nbsp}kg now"}
          ] do
        assert stored |> saves(["<p>#{post}</p>"]) |> words() == [want], post
      end
    end

    test "pasted between two words, and typed around after a pause" do
      stored = [block([span("a", "costs")])]

      assert stored
             |> saves(["<p>costs 10#{@nbsp}kg</p>", "<p>costs 10#{@nbsp}kg now</p>"])
             |> words() == ["costs 10#{@nbsp}kg now"]
    end

    test "between plain and bold words stays" do
      stored = [block([span("a", "10#{@nbsp}"), span("b", "kg", ["strong"])])]
      html = "<p>10 <strong>kg</strong></p>"

      assert stored |> saves([String.replace(html, "kg", "kgXX")]) |> words() == [
               "10#{@nbsp}",
               "kgXX"
             ]

      assert stored |> saves([String.replace(html, "10", "110")]) |> words() == [
               "110#{@nbsp}",
               "kg"
             ]
    end

    test "at the end of a line stays while the browser shows it as one" do
      stored = [block([span("a", "10#{@nbsp}")])]
      assert stored |> saves(["<p>110#{@nbsp}</p>"]) |> words() == ["110#{@nbsp}"]
      assert stored |> saves(["<p>10#{@nbsp}kg</p>"]) |> words() == ["10#{@nbsp}kg"]
    end
  end

  test "a plain space a browser painted as a no-break one is stored as it was" do
    stored = [block([span("a", "one  three ")])]
    assert stored |> saves(["<p>oneX#{@nbsp} three#{@nbsp}</p>"]) |> words() == ["oneX  three "]
  end
end
