defmodule Barkpark.Content.PortableTextDrawnReviewTest do
  @moduledoc """
  The first review of task-1d3ebe3d1a3d910a: what reading the editor's HTML back
  must not cost, and must not take, beside the tests in
  `portable_text_drawn_comes_back_test.exs`.

  Work is counted in reductions and compared with that of a like text, not with
  a number, so a slow machine changes nothing. Synthetic fixtures only.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.{LegacyRichHtml, PortableText, PortableTextPairing}
  alias Barkpark.Content.PortableText.Halves

  defp span(key, text, marks \\ []),
    do: %{"_type" => "span", "_key" => key, "text" => text, "marks" => marks}

  defp block(key, children, defs \\ [], more \\ %{}) do
    Map.merge(
      %{
        "_type" => "block",
        "_key" => key,
        "style" => "normal",
        "markDefs" => defs,
        "children" => children
      },
      more
    )
  end

  defp note(key, text), do: %{"_type" => "note", "_key" => key, "text" => text}

  defp link(key, href, why),
    do: %{"_type" => "link", "_key" => key, "href" => href, "why" => why}

  defp edit(stored, from, to) do
    html = PortableText.to_html(stored)
    assert html =~ from
    html |> String.replace(from, to) |> PortableText.from_html(stored)
  end

  defp words(blocks),
    do: Enum.map(blocks, fn b -> Enum.map_join(b["children"] || [], & &1["text"]) end)

  # Counted in a process of its own, the second run of two.
  defp work(fun) do
    Task.async(fn ->
      fun.()
      {:reductions, before} = Process.info(self(), :reductions)
      fun.()
      {:reductions, now} = Process.info(self(), :reductions)
      now - before
    end)
    |> Task.await(60_000)
  end

  describe "three paragraphs with one key, two of them for the same thing" do
    test "each keeps its own annotation, link and object" do
      for {name, a, b} <- [
            {"annotation", note("m", "A"), note("m", "B")},
            {"link", link("m", "https://one.example/", "A"),
             link("m", "https://two.example/", "B")},
            {"fields only", link("m", "https://one.example/", "A"),
             link("m", "https://one.example/", "B")}
          ],
          order <- [[a, a, b], [a, b, a], [b, a, a], [a, a, a, b, b]] do
        stored =
          for {def, i} <- Enum.with_index(order),
              do:
                block(
                  "k#{i}",
                  [span("a", "word#{i} "), span("b", "g" <> String.duplicate("o", i), ["m"])],
                  [def]
                )

        for i <- 0..(length(order) - 1) do
          want = put_in(stored, [Access.at(i), "children", Access.at(0), "text"], "word#{i}XX ")

          assert edit(stored, "word#{i} ", "word#{i}XX ") == want,
                 "#{name}, #{i} of #{inspect(order)}"
        end
      end
    end

    test "a new address goes in the link that got it" do
      a = link("m", "https://one.example/", "A")
      b = link("m", "https://two.example/", "B")

      stored =
        for {def, i} <- Enum.with_index([a, a, b]),
            do: block("k#{i}", [span("a", "word#{i}", ["m"])], [def])

      html =
        stored
        |> PortableText.to_html()
        |> String.replace(
          ~s(<a href="https://one.example/" data-pt-def="m">word1),
          ~s(<a href="https://two.example/" data-pt-def="m">word1)
        )

      assert [_, %{"markDefs" => [def]}, _] = PortableText.from_html(html, stored)
      assert def == link("m", "https://two.example/", "A")
    end
  end

  describe "the work of one edited word" do
    # `key` gives paragraph `i` the key of its note.
    defp noted(key) do
      for i <- 1..300 do
        k = key.(i)

        spans =
          for j <- 1..60, do: span("s#{j}", "w#{i}x#{j} ", if(rem(j, 2) == 0, do: [k], else: []))

        block("k#{i}", spans, [note(k, "N#{i}")])
      end
    end

    test "is the same when every paragraph uses one key" do
      reading = fn stored ->
        html = String.replace(PortableText.to_html(stored), "w7x1 ", "w7x1XX ")
        work(fn -> PortableText.from_html(html, stored) end)
      end

      assert reading.(noted(fn _i -> "m1" end)) < 1.5 * reading.(noted(&"m#{&1}"))
    end

    test "is not more for new paragraphs that use the key" do
      reading = fn stored, key ->
        new = Enum.map_join(1..30, &~s(<p>new#{&1} <span data-pt-def="#{key}">fresh</span></p>))
        html = PortableText.to_html(stored) <> new
        work(fn -> PortableText.from_html(html, stored) end)
      end

      assert reading.(noted(fn _i -> "m1" end), "m1") < 1.5 * reading.(noted(&"m#{&1}"), "m1")
    end

    test "grows with the number of new paragraphs, not with its square" do
      pairing = fn n ->
        new = for i <- 1..n, do: {:rebuilt, block("b#{i}", [span("a", "new words number #{i}")])}
        left = for i <- 1..2, do: block("s#{i}", [span("a", "Stored something else #{i}")])
        work(fn -> PortableTextPairing.pairs(new, left) end)
      end

      # Ten times as many; the square would be a hundred.
      assert pairing.(5_000) < 20 * pairing.(500)
    end

    test "and so for new paragraphs after an edited one in a style of the site's own" do
      reading = fn n ->
        stored = [block("k", [span("a", "The lead words")], [], %{"style" => "lead"})]
        html = "<p>The leadXX words</p>" <> Enum.map_join(1..n, &"<p>new #{&1}</p>")
        work(fn -> PortableText.from_html(html, stored) end)
      end

      assert reading.(4_000) < 20 * reading.(400)
    end
  end

  describe "trimming the end of a text" do
    test "takes time in proportion to its length" do
      reading = fn n ->
        html = "<p>one" <> String.duplicate(" ", n) <> "two</p>"
        fn -> PortableText.from_html(html, []) end
      end

      time = fn fun ->
        fun.()
        Enum.min(for _ <- 1..3, do: fun |> :timer.tc() |> elem(0))
      end

      # Ten times as many.
      assert time.(reading.(50_000)) < 25 * max(time.(reading.(5_000)), 200)
    end

    test "takes the spaces HTML uses, and no other" do
      for {text, want} <- [
            {"a b", "a b"},
            {"a \t\r\n\f ", "a"},
            {"a  b  ", "a  b"},
            {"a&nbsp;", "a\u00A0"},
            {"a&nbsp; ", "a\u00A0"},
            {"a \u2003", "a \u2003"},
            {"a\v ", "a\v"},
            {"blå ", "blå"},
            {"å\n", "å"},
            {"<strong>a </strong> ", "a "}
          ] do
        assert "<p>#{text}</p>" |> PortableText.from_html([]) |> words() == [want], inspect(text)
      end

      assert PortableText.from_html("<p> \n </p>", []) == []
    end
  end

  describe "a quote that never ends" do
    test "takes no words after its tag" do
      for {html, want} <- [
            {~s|<p title="x>new</p><p>hi " there</p>|, ["new", ~s(hi " there)]},
            {~s|<p title="x>new</p><p title=" ">more</p>|, ["new", "more"]},
            {~s|<p title="x>new</p><p class="y" id="z">more</p>|, ["new", "more"]},
            {~s|<p title='x>new</p><p>it ' is</p>|, ["new", "it ' is"]},
            {~s|<p><a href="x>new</a></p><p>hi " there</p>|, ["new", ~s(hi " there)]},
            {~s|<p><a href="x>new</a></p><p>said "></p><p>more</p>|,
             ["new", ~s(said ">), "more"]},
            {~s|<p><a href="x>new</a></p><p>said">more</p>|, ["new", ~s(said">more)]},
            {~s|<p><a href="https://a.example/" data-pt-def="m>new</a></p><p>said ">more</p>|,
             ["new", ~s(said ">more)]},
            {~s|<p><span data-pt-def="m>new</span></p><p>said ">more</p>|,
             ["new", ~s(said ">more)]},
            {~s|<p><span data-pt-object="{>new</span></p><p>said ">more</p>|,
             ["new", ~s(said ">more)]}
          ],
          stored <- [[], [block("p", [span("a", "old", ["m"])], [note("m", "N")])]] do
        assert html |> PortableText.from_html(stored) |> words() == want, html
      end
    end

    test "costs no more than another tag that never ends" do
      reading = fn tag ->
        work(fn -> PortableText.from_html(String.duplicate(tag, 2_000) <> ~s("), []) end)
      end

      assert reading.(~s(<a x=")) < 1.5 * reading.("<a x=.")
      assert reading.(~s(<a href=")) < 1.5 * reading.("<a href=.")
    end
  end

  # What Studio draws is still read, with the values as they are.
  test "a `<` and a `>` in a key, an address and a file name" do
    file = %{
      "_type" => "linkAnnotation",
      "_key" => "m2",
      "linkType" => "dam",
      "damFileUrl" => "https://x.example/f",
      "damFileName" => ~s(</a></p><p>a > b)
    }

    stored = [
      block(
        "p",
        [
          span("a", "one "),
          span("b", "two", ["</span><p>"]),
          span("c", "three", ["m1"]),
          span("d", "four", ["m2"])
        ],
        [note("</span><p>", "N"), link("m1", "https://x.example/?</a>", "w"), file]
      )
    ]

    raw =
      stored
      |> PortableText.to_html()
      |> String.replace("&lt;", "<")
      |> String.replace("&gt;", ">")

    want = put_in(stored, [Access.at(0), "children", Access.at(0), "text"], "oneXX ")
    assert raw |> String.replace("one ", "oneXX ") |> PortableText.from_html(stored) == want

    assert raw |> String.replace("one ", "oneXX ") |> LegacyRichHtml.for_editor(stored, nil) ==
             PortableText.to_html(want)

    # The drawing after a refused save, with only a `>` before the key.
    only = [block("p", [span("a", "one "), span("b", "two", ["m1"])], [link("m1", "/?a>b", "w")])]
    raw = only |> PortableText.to_html() |> String.replace("&gt;", ">")
    typed = String.replace(raw, "one ", "oneXX ")

    assert LegacyRichHtml.for_editor(typed, only, nil) ==
             String.replace(PortableText.to_html(only), "one ", "oneXX ")

    # A new link, and a file name just chosen.
    for {attrs, name, value} <- [
          {~s(href="https://x.example/?a=1>2"), "href", "https://x.example/?a=1>2"},
          {~s(href="/f" data-link-kind="dam" data-file-name="a > b.pdf"), "damFileName",
           "a > b.pdf"}
        ] do
      assert [%{"children" => [%{"text" => "new"}], "markDefs" => [%{^name => ^value}]}] =
               PortableText.from_html("<p><a #{attrs}>new</a></p>", [])
    end
  end

  describe "whole letters" do
    test "words that share only half a letter are not two halves" do
      for {word, first, second} <- [
            {"øve", "å", "e"},
            {"æve", "ø", "e"},
            {"eå", "e", "ø"},
            {"日本", "旦", "本"},
            {"👍ab", "👎", "ab"},
            {"e\u0301ab", "e", "ab"}
          ] do
        stored = [block("p1", [span("s", word)], [], %{"remark" => "r", "style" => "lead"})]
        saved = PortableText.from_html("<p>#{first}</p><p>#{second}</p>", stored)

        refute Enum.any?(saved, &(&1["_key"] == "p1" or &1["remark"])),
               inspect({word, first, second})
      end
    end

    test "Enter between two letters of a word is a split" do
      for {word, first, second} <- [
            {"blåbær", "blå", "bær"},
            {"øve", "ø", "ve"},
            {"日本語", "日", "本語"},
            {"👍🏽ab", "👍🏽", "ab"},
            {"ae\u0301", "a", "e\u0301"}
          ] do
        stored = [block("p1", [span("s", word)], [], %{"remark" => "r"})]

        assert [%{"_key" => "p1", "remark" => "r"}, second_half] =
                 PortableText.from_html("<p>#{first}</p><p>#{second}</p>", stored)

        assert words([second_half]) == [second]
      end
    end

    test "what two texts begin and end with" do
      for {a, b, start, finish} <- [
            {"øve", "å", 0, 0},
            {"blå", "blø", 2, 0},
            {"så", "på", 0, 2},
            {"å", "å", 2, 2},
            {"e", "e\u0301", 0, 0},
            {"å", "ť", 0, 0},
            {"e\u0301", "a\u0301", 0, 0},
            {"👍", "👍🏽", 0, 0},
            {"👨‍👩‍👧", "👨", 0, 0},
            {"", "a", 0, 0}
          ] do
        assert {Halves.common_start(a, b), Halves.common_end(a, b)} == {start, finish},
               inspect({a, b})

        assert {Halves.common_start(b, a), Halves.common_end(b, a)} == {start, finish},
               inspect({b, a})
      end
    end
  end
end
