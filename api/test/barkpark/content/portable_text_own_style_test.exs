defmodule Barkpark.Content.PortableTextOwnStyleTest do
  @moduledoc """
  A paragraph style of the site's own (`lead`), which the rich text editor draws
  as a plain paragraph, stays on the paragraph when a word in it is edited. It
  changes only when the editor picks another kind (O2-CORE-OWN-STYLE-KEPT-01).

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

  defp seen(blocks),
    do: Enum.map(blocks, &{&1["style"], Enum.map_join(&1["children"], fn c -> c["text"] end)})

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

  test "a list item keeps any style, also one the editor has a tag for" do
    item = %{"listItem" => "bullet", "level" => 1}

    for style <- ~w(lead h2 normal) do
      stored = [block("k1", style, "One point", item), block("k2", "normal", "Two points", item)]

      assert [%{"style" => ^style}, %{"style" => "normal"}] =
               edit(stored, "One point", "One pointXX")
    end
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

    test "a list, and out of it again" do
      list =
        edit(
          stored(),
          "<p>The lead words of a page</p>",
          "<ul><li>The lead words of a page</li></ul>"
        )

      assert [_, %{"style" => "lead", "listItem" => "bullet"}, _] = list

      assert [_, %{"style" => "lead"} = out, _] =
               edit(
                 list,
                 "<ul><li>The lead words of a page</li></ul>",
                 "<p>The lead words of a page</p>"
               )

      refute Map.has_key?(out, "listItem")
    end

    test "paragraph for a heading: a plain paragraph" do
      stored = List.replace_at(stored(), 1, block("k2", "h2", "A heading"))
      stored = stored ++ [block("k4", "lead", "A lead")]

      assert [_, %{"style" => "normal"}, _, %{"style" => "lead"}] =
               edit(stored, "<h2>A heading</h2>", "<p>A heading</p>")
    end
  end

  describe "Enter" do
    test "inside the paragraph: both halves have the style, one the key" do
      for {left, right} <- [
            {"The lead words", "of a page"},
            {"The", "lead words of a page"},
            {"The lead wo", "rds of a page"},
            {"The lead wordsXX", "YY of a page"}
          ] do
        got = edit(stored(), "The lead words of a page", "#{left}</p><p>#{right}")

        assert seen(got) == [
                 {"normal", "Before it"},
                 {"lead", left},
                 {"lead", right},
                 {"normal", "After it"}
               ]

        assert Enum.count(got, &(&1["_key"] == "k2")) == 1
        assert PortableText.from_html(PortableText.to_html(got), got) == got
      end
    end

    test "twice inside it" do
      got = edit(stored(), "The lead words of a page", "The lead</p><p>words</p><p>of a page")
      assert Enum.map(got, & &1["style"]) == ~w(normal lead lead lead normal)
    end

    test "at its end or before it: the new paragraph is plain" do
      whole = "The lead words of a page"

      for {html, styles} <- [
            {"#{whole}</p><p>New words", ~w(normal lead normal normal)},
            {"#{whole}!</p><p>New words", ~w(normal lead normal normal)},
            {"#{whole} XX</p><p>a page", ~w(normal lead normal normal)},
            {"New words</p><p>#{whole}", ~w(normal normal lead normal)},
            {"New words</p><p>#{whole}!", ~w(normal normal lead normal)}
          ] do
        assert stored() |> edit(whole, html) |> Enum.map(& &1["style"]) == styles, html
      end
    end
  end

  describe "two paragraphs made one" do
    test "have the first one's style, whichever is longest" do
      long = "after it with many more words than the first one has"

      for {first, second, want} <- [
            {{"lead", "Lead words"}, {"normal", long}, "lead"},
            {{"lead", "Lead words, quite a few of them here"}, {"normal", "after"}, "lead"},
            {{"normal", "Plain words"}, {"lead", long}, "normal"},
            {{"normal", "Plain words, quite a few of them here"}, {"lead", "after"}, "normal"},
            {{"lead", "Lead words"}, {"intro", long}, "lead"},
            {{"h2", "A heading"}, {"lead", long}, "h2"}
          ] do
        [{s1, t1}, {s2, t2}] = [first, second]
        stored = [block("k0", "normal", "Zero"), block("k1", s1, t1), block("k2", s2, t2)]
        tag = if s1 == "h2", do: "h2", else: "p"
        html = "<p>Zero</p><#{tag}>#{t1}#{t2}</#{tag}>"
        assert [_, one] = PortableText.from_html(html, stored)
        assert one["style"] == want, inspect({first, second})
      end
    end

    test "deleting the one before is not joining, wherever the other is edited" do
      stored = [block("k1", "lead", "Gone words"), block("k2", "normal", "Some other words stay")]

      for words <- ["Some other wordsXX stay", "SomeXX other words stay"] do
        assert [%{"_key" => "k2", "style" => "normal"}] =
                 PortableText.from_html("<p>#{words}</p>", stored)
      end
    end

    test "a paragraph that begins as the one before it is not made one with it" do
      stored = [
        block("k1", "lead", "The words"),
        block("k2", "normal", "The words again, longer")
      ]

      assert ["lead", "normal"] =
               stored |> edit("words again", "wordsXX again") |> Enum.map(& &1["style"])
    end
  end
end
