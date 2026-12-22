defmodule Barkpark.Content.PortableTextDrawnReviewTest do
  @moduledoc """
  The reviews of task-1d3ebe3d1a3d910a: what reading the editor's HTML back
  must not cost, and must not take, beside the tests in
  `portable_text_drawn_comes_back_test.exs`.

  Work is counted in reductions and compared with that of a like text, not with
  a number, so a slow machine changes nothing. Synthetic fixtures only.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.{LegacyRichHtml, PortableText, PortableTextPairing}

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
  end

  describe "a link moved into a paragraph whose own annotation has the same key" do
    test "both are kept, whichever comes first, also in the next save of the same page" do
      field = %{"type" => "richText", "blocks" => %{"annotations" => ["link", "note"]}}
      [moved, own] = [link("m1", "https://a.example/", "B0"), note("m1", "NOTE_1")]

      stored = [
        block("k0", [span("a", "first", ["m1"])], [moved]),
        block("k1", [span("a", "second", ["m1"])], [own])
      ]

      a = ~s(<a href="https://a.example/" data-pt-def="m1">)
      note = ~s(<span data-pt-def="m1">second</span>)

      for words <- ["#{a}dragged</a> #{note}", "#{note} #{a}dragged</a>"],
          opts <- [[], [field: field]] do
        html = "<p>#{a}first</a></p><p>#{words}</p>"
        saved = PortableText.from_html(html, stored, opts)
        again = PortableText.from_html(String.replace(html, "first", "firstXX"), saved, opts)

        for [_first, second] <- [saved, again] do
          under = fn text ->
            [key] = Enum.find(second["children"], &(&1["text"] == text))["marks"]
            second["markDefs"] |> Enum.find(&(&1["_key"] == key)) |> Map.delete("_key")
          end

          assert under.("second") == Map.delete(own, "_key"), html
          assert under.("dragged") == Map.delete(moved, "_key"), html
          assert length(second["markDefs"]) == 2
        end
      end
    end

    test "an annotation nobody named does not come in the place of another" do
      [link, other] = [link("m1", "https://a.example/", "w"), note("m2", "OTHER")]
      stored = [block("k", [span("a", "one", ["m1"]), span("b", "two", ["m2"])], [link, other])]

      html =
        ~s(<p><a href="https://a.example/" data-pt-def="m1">one</a> ) <>
          ~s(<span data-pt-def="m1">more</span></p>)

      assert [%{"markDefs" => [^link]}] = PortableText.from_html(html, stored)
    end

    test "one annotation shown as a link and as words is one annotation" do
      stored = [block("k", [span("a", "alpha beta", ["m1"])], [note("m1", "MY_NOTE")])]

      html =
        ~s(<p><span data-pt-def="m1">alpha</span> <a href="https://x.example/" data-pt-def="m1">beta</a></p>)

      assert [%{"markDefs" => [def]}] = PortableText.from_html(html, stored)
      assert def == note("m1", "MY_NOTE")
    end
  end

  describe "a quote that never ends, in a tag as Studio's own" do
    test "takes no words, whatever comes after it" do
      for {html, want} <- [
            {~s|<p><a href="x>keep1</p><p>keep2" class="y">keep3</a></p>|,
             ["keep1", ~s(keep2" class="y">keep3)]},
            {~s|<p><span data-pt-def="x>keep1</p><p>keep2" title="y">keep3</span></p>|,
             ["keep1", ~s(keep2" title="y">keep3)]},
            {~s|<p><span data-pt-object="x>keep1</p><p>keep2" contenteditable="false">keep3</span></p>|,
             ["keep1", ~s(keep2" contenteditable="false">keep3)]},
            {~s|<div data-pt-block="x>keep1</p><p>keep2" class="bp-pt-block">keep3</div>|,
             ["keep1", ~s(keep2" class="bp-pt-block">keep3)]},
            {~s|<p><a href="https://x.example/" data-file-name="x>keep1</a> keep2" target="_blank">keep3</a></p>|,
             [~s(keep1 keep2" target="_blank">keep3)]},
            {~s|<p><a href="x>keep1" class="y">keep2</a></p>|, [~s(keep1" class="y">keep2)]}
          ],
          stored <- [[], [block("p", [span("a", "old", ["x"])], [note("x", "N")])]] do
        assert html |> PortableText.from_html(stored) |> words() == want, html
      end
    end

    test "an object counts only when it is a stored one, whole" do
      chip = %{"_type" => "chip", "_key" => "o", "label" => "a > b"}

      for stored <- [[], [block("p", [span("a", "old"), chip])]],
          json <- [
            ~s({&quot;a&quot;:&quot;1>keep1</p><p>keep2&quot;}),
            ~s({&quot;_key&quot;:&quot;o&quot;,&quot;a&quot;:&quot;1>keep1</p><p>keep2&quot;})
          ],
          more <- ["", ~s( contenteditable="false")] do
        html = ~s|<p><span data-pt-object="#{json}"#{more}>keep3</span></p>|

        read = html |> PortableText.from_html(stored) |> words()
        assert match?(["keep1", _], read), "#{html} was read as #{inspect(read)}"
        second = List.last(read)
        assert second =~ "keep2" and second =~ "keep3"
      end

      stored = [block("p", [span("a", "old "), chip])]
      raw = stored |> PortableText.to_html() |> String.replace("&gt;", ">")

      assert [%{"children" => [_, ^chip]}] =
               raw |> String.replace("old", "new") |> PortableText.from_html(stored)
    end

    test "a value Studio did not draw is read as before" do
      for attrs <- [
            ~s(href="#internal:d1" data-link-params="q=a>b"),
            ~s(href="https://x.example/?a=1>2")
          ] do
        [tail] = Regex.run(~r/>(.*)\z/, attrs, capture: :all_but_first)
        html = "<p><a #{attrs}>go</a></p>"
        assert html |> PortableText.from_html([]) |> words() == [tail <> ">go"]
      end
    end
  end

  # Which stored paragraph a new one came from, and which space was meant, are
  # not guessed.
  describe "what is not certain is as before" do
    test "a paragraph above a split one does not get its key or its fields" do
      m = link("m1", "https://x.example/", "w")

      stored = [
        block(
          "k1",
          [span("a", "First "), span("b", "annotated", ["m1"]), span("c", " second")],
          [m],
          %{"remark" => "KEEP", "style" => "lead"}
        )
      ]

      a = ~s(<a href="https://x.example/" data-pt-def="m1">)
      html = "<p>Fun</p><p>First #{a}anno</a></p><p>#{a}tated</a> second</p>"
      assert [fun, first, second] = PortableText.from_html(html, stored)

      assert Map.take(fun, ["remark", "style", "markDefs"]) == %{
               "style" => "normal",
               "markDefs" => []
             }

      refute fun["_key"] == "k1"
      assert [first["markDefs"], second["markDefs"]] == [[m], [m]]
    end

    test "a no-break space is the one stored, beside anything" do
      note = %{"_type" => "footnote", "_key" => "f1", "text" => [%{"_type" => "block"}]}
      box = &PortableText.inline_html/1

      for object <- [
            note,
            %{note | "text" => %{"en" => "x"}},
            %{note | "text" => 7},
            %{note | "text" => "Chip"}
          ] do
        stored = [block("p", [span("a", "Hello\u00A0"), object])]

        assert [%{"children" => [%{"text" => "Hello\u00A0world"}, ^object]}] =
                 PortableText.from_html("<p>Hello world#{box.(object)}</p>", stored)
      end

      stored = [
        block("p", [span("a", "10\u00A0"), span("b", "", ["em"]), span("c", "kg", ["strong"])])
      ]

      assert ["110\u00A0kg"] =
               "<p>110 <strong>kg</strong></p>" |> PortableText.from_html(stored) |> words()
    end
  end
end
