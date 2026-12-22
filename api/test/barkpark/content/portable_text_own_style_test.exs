defmodule Barkpark.Content.PortableTextOwnStyleTest do
  @moduledoc """
  A paragraph style of the site's own (`lead`), which the rich text editor draws
  as a plain paragraph, stays on the paragraph that has it when a word in it is
  edited (O2-CORE-OWN-STYLE-KEPT-01). The paragraph is known by its `_key`. No
  other paragraph gets the style.

  Synthetic fixtures only.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.PortableText

  defp block(key, style, text, more \\ %{}) do
    Map.merge(
      %{
        "_type" => "block",
        "_key" => key,
        "style" => style,
        "markDefs" => [],
        "children" => [%{"_type" => "span", "_key" => "a", "text" => text, "marks" => []}]
      },
      more
    )
  end

  defp stored do
    [
      block("k1", "normal", "Before it"),
      block("k2", "lead", "The lead words of a page", %{"remark" => "r"}),
      block("k3", "normal", "After it")
    ]
  end

  defp edit(stored, from, to) do
    html = PortableText.to_html(stored)
    assert html =~ from
    html |> String.replace(from, to) |> PortableText.from_html(stored)
  end

  test "a word typed keeps the style, the key and the fields" do
    assert edit(stored(), "lead words", "leading words") ==
             List.replace_at(
               stored(),
               1,
               block("k2", "lead", "The leading words of a page", %{"remark" => "r"})
             )
  end

  test "a word typed in the other paragraphs gives them no style" do
    assert [%{"style" => "normal"}, %{"style" => "lead"}, %{"style" => "normal"}] =
             stored() |> edit("Before", "BeforeXX") |> edit("After", "AfterXX")
  end

  test "all the words typed anew, and all of them deleted" do
    assert [_, %{"_key" => "k2", "style" => "lead"}, _] =
             edit(stored(), "The lead words of a page", "Something else")

    assert [_, _] = edit(stored(), "<p>The lead words of a page</p>", "")
  end

  describe "the editor picks" do
    test "a heading or a quote: that is the style" do
      for {tag, style} <- [{"h2", "h2"}, {"blockquote", "blockquote"}] do
        got =
          edit(
            stored(),
            "<p>The lead words of a page</p>",
            "<#{tag}>The lead words of a page</#{tag}>"
          )

        assert [_, %{"_key" => "k2", "style" => ^style, "remark" => "r"}, _] = got

        # And then Paragraph: a plain one.
        assert [_, %{"_key" => "k2", "style" => "normal"}, _] =
                 edit(
                   got,
                   "<#{tag}>The lead words of a page</#{tag}>",
                   "<p>The lead words of a page</p>"
                 )
      end
    end

    test "paragraph for a heading: a plain paragraph" do
      stored = List.replace_at(stored(), 1, block("k2", "h2", "A heading"))
      stored = stored ++ [block("k4", "lead", "A lead")]

      assert [_, %{"style" => "normal"}, _, %{"style" => "lead"}] =
               edit(stored, "<h2>A heading</h2>", "<p>A heading</p>")
    end
  end

  describe "another paragraph does not get the style" do
    test "the other half after Enter: one half has the key and the style" do
      for {left, right} <- [
            {"The lead words", "of a page"},
            {"The", "lead words of a page"},
            {"The lead wordsXX", "YY of a page"}
          ] do
        got = edit(stored(), "The lead words of a page", "#{left}</p><p>#{right}")
        styled = Enum.filter(got, &(&1["style"] == "lead"))
        assert length(got) == 4
        assert Enum.map(styled, & &1["_key"]) == ["k2"], inspect({left, right})
      end
    end

    test "a new one beside it, also with words it has" do
      whole = "The quick red fox jumps over the lazy dog"
      edited = String.replace(whole, "red", "brown")
      stored = [block("k1", "lead", whole)]

      for new <- ["a", "the", "The cat", "The quick", "dog", "Something else"],
          html <- ["<p>#{edited}</p><p>#{new}</p>", "<p>#{new}</p><p>#{edited}</p>"] do
        styles = for b <- PortableText.from_html(html, stored), do: {b["_key"], b["style"]}
        assert Enum.sort(styles) |> List.last() == {"k1", "lead"}, html
        assert Enum.count(styles, &(elem(&1, 1) == "lead")) == 1, html
      end

      many = "<p>First</p><p>Second</p><p>The</p><p>dog</p><p>a</p>"

      assert ["lead" | plain] =
               "<p>#{edited}</p>#{many}"
               |> PortableText.from_html(stored)
               |> Enum.map(& &1["style"])

      assert Enum.uniq(plain) == ["normal"]
    end

    test "one whose neighbour was deleted keeps its own" do
      for {first, second, html, want} <- [
            {{"lead", "The words"}, {"normal", "The words again, longer"},
             "<p>The wordsXX again, longer</p>", "normal"},
            {{"h2", "Intro"}, {"lead", "Intro to our new product"},
             "<p>Intro to our great new product</p>", "lead"},
            {{"normal", "Intro"}, {"lead", "Intro to our new product"},
             "<p>Intro to our great new product</p>", "lead"}
          ] do
        stored =
          for {{style, text}, i} <- Enum.with_index([first, second], 1),
              do: block("k#{i}", style, text)

        assert [%{"_key" => "k2", "style" => ^want}] = PortableText.from_html(html, stored)
      end
    end

    test "a paragraph made a list item, or a list item made a paragraph" do
      item = %{"listItem" => "bullet", "level" => 1}

      for {more, html} <- [{%{}, "<ul><li>The lead</li></ul>"}, {item, "<p>The lead</p>"}] do
        stored = [block("k1", "lead", "The lead", more)]
        assert [%{"_key" => "k1", "style" => "normal"}] = PortableText.from_html(html, stored)
      end
    end

    test "a list item, whatever its style: read as a list item" do
      item = %{"listItem" => "bullet", "level" => 1}
      stored = [block("k1", "h2", "The quick red fox", item)]
      html = "<ul><li>The quick brown fox</li><li>The</li></ul>"

      assert ["normal", "normal"] =
               html |> PortableText.from_html(stored) |> Enum.map(& &1["style"])
    end
  end
end
