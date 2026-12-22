defmodule Barkpark.Content.PortableTextDrawnComesBackTest do
  @moduledoc """
  task-1d3ebe3d1a3d910a: Studio draws a stored rich text as HTML and reads the
  HTML the browser posts back. An edit of one word keeps every object, link and
  mark in the text, whatever their values hold.

  `browser/2` spells the drawn HTML as a page posts it: the DOM's `innerHTML`.
  Its attribute values keep a `<`, a `>` and a `'` as they are (`:raw`), or, in
  browsers from 2025 on, escape `<` and `>` (`:escaped`). Both are tested. The
  spelling was compared with a DOM's own (jsdom) over the values used here.

  Synthetic fixtures only.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.{LegacyRichHtml, PortableText}

  @ages [:raw, :escaped]

  # What HTML treats specially, alone and as text that looks like a tag, an
  # attribute or an escape.
  @values [
    "<",
    ">",
    "\"",
    "'",
    "&",
    "=",
    "/",
    "\\",
    "\n",
    "\t",
    "\r",
    "\r\n",
    "\u00A0",
    "a > b < c",
    "-->",
    "<br>",
    "</span>",
    "<p>x</p>",
    "</p><p>",
    "<span data-pt-object=\"{}\">",
    " data-pt-def=\"m9\" ",
    " data-pt-def='m9' ",
    " data-pt-mark='em' ",
    " data-pt-object='{\"_key\":\"o9\"}' ",
    " data-pt-block='c9' ",
    " href='https://other.example/' ",
    "\" data-pt-def=\"m9\" x=\"",
    "' data-pt-def='m9' x='",
    "x=\"y>",
    "x='y>",
    "=\"",
    "='",
    "&gt;",
    "&amp;lt;",
    "&quot;",
    "&#39;",
    "&#13;",
    "&nbsp;"
  ]

  defp span(key, text, marks \\ []),
    do: %{"_type" => "span", "_key" => key, "text" => text, "marks" => marks}

  defp chip(key, label, more \\ %{}),
    do: Map.merge(%{"_type" => "chip", "_key" => key, "label" => label}, more)

  defp link(key, href, more \\ %{}),
    do: Map.merge(%{"_type" => "link", "_key" => key, "href" => href}, more)

  defp note(key, text), do: %{"_type" => "note", "_key" => key, "text" => text}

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

  # The HTML a page posts for `html` drawn in it.
  defp browser(html, age) do
    html = String.replace(html, ["\r\n", "\r"], "\n")

    ~r/<[^>]*>|[^<]+/
    |> Regex.replace(html, fn
      "<" <> _ = tag -> Regex.replace(~r/"[^"]*"/, tag, &attribute(&1, age))
      text -> text |> String.replace("&quot;", "\"") |> String.replace("&#13;", "\r")
    end)
    |> String.replace("\u00A0", "&nbsp;")
  end

  defp attribute(value, age) do
    value = value |> String.replace("&#39;", "'") |> String.replace("&#13;", "\r")

    if age == :raw,
      do: value |> String.replace("&lt;", "<") |> String.replace("&gt;", ">"),
      else: value
  end

  # `from` typed over with `to` in the editor that drew `stored`.
  defp edit(stored, from, to, age) do
    html = stored |> PortableText.to_html() |> browser(age)
    assert html =~ from, html
    html |> String.replace(from, to) |> PortableText.from_html(stored)
  end

  defp retext(stored, from, to) do
    Enum.map(stored, fn
      %{"children" => children} = b ->
        %{
          b
          | "children" =>
              Enum.map(children, fn
                %{"_type" => "span"} = s -> Map.update!(s, "text", &String.replace(&1, from, to))
                other -> other
              end)
        }

      other ->
        other
    end)
  end

  defp assert_word_only(stored, name) do
    for age <- @ages do
      assert edit(stored, "word", "wordXX", age) == retext(stored, "word", "wordXX"),
             "#{name}, #{age}"

      # An edit in the other paragraph, and none at all.
      assert edit(stored, "last", "lastXX", age) == retext(stored, "last", "lastXX"),
             "#{name}, #{age}, the other paragraph"

      assert edit(stored, "word", "word", age) == stored, "#{name}, #{age}, untouched"
    end
  end

  defp place("a field of an object", v),
    do: [block("p", [span("a", "a word "), chip("o1", v, %{"ref" => %{"id" => v}})])]

  defp place("the only field of an object", v),
    do: [block("p", [span("a", "a word "), %{"_type" => "x", "_key" => "o1", "url" => v}])]

  defp place("the key of an object", v),
    do: [block("p", [span("a", "a word "), chip("o" <> v, "Chip")])]

  defp place("the type of an object", v),
    do: [
      block("p", [span("a", "a word "), %{"_type" => "t" <> v, "_key" => "o1", "label" => "L"}])
    ]

  defp place("the address of a link", v) do
    [
      block(
        "p",
        [span("a", "a word "), span("b", "go", ["m1"])],
        [link("m1", "https://x.example/?q=" <> v <> "z", %{"why" => "w"})]
      )
    ]
  end

  defp place("the key of a link", v) do
    [
      block(
        "p",
        [span("a", "a word "), span("b", "go", ["m" <> v])],
        [link("m" <> v, "https://x.example/", %{"why" => "w"})]
      )
    ]
  end

  defp place("the file name of a link", v) do
    def = %{
      "_type" => "linkAnnotation",
      "_key" => "m1",
      "linkType" => "dam",
      "damFileUrl" => "https://x.example/f.pdf",
      "damFileName" => "f" <> v <> ".pdf",
      "openInNewTab" => true
    }

    [block("p", [span("a", "a word "), span("b", "file", ["m1"])], [def])]
  end

  defp place("the parameters of a document link", v) do
    def = %{
      "_type" => "linkAnnotation",
      "_key" => "m1",
      "linkType" => "internal",
      "internalLink" => %{"_type" => "reference", "_ref" => "doc-1"},
      "linkParams" => "a=" <> v
    }

    [block("p", [span("a", "a word "), span("b", "list", ["m1"])], [def])]
  end

  defp place("a field and the key of an annotation", v),
    do: [
      block("p", [span("a", "a word "), span("b", "noted", ["m" <> v])], [note("m" <> v, v)])
    ]

  defp place("the name of a mark", v),
    do: [block("p", [span("a", "a word "), span("b", "marked", ["k" <> v])])]

  defp place("the words beside", v),
    do: [
      block("p", [
        span("a", "a word "),
        span("b", "x" <> v <> "y", ["strong"]),
        chip("o1", "Chip")
      ])
    ]

  defp place("a custom block", v) do
    [
      %{"_type" => "pic" <> v, "_key" => "c" <> v, "caption" => v, "crop" => %{"x" => 0.5}},
      block("p", [span("a", "a word")])
    ]
  end

  describe "one word changed, a value that HTML treats specially in" do
    for place <- [
          "a field of an object",
          "the only field of an object",
          "the key of an object",
          "the type of an object",
          "the address of a link",
          "the key of a link",
          "the file name of a link",
          "the parameters of a document link",
          "a field and the key of an annotation",
          "the name of a mark",
          "the words beside",
          "a custom block"
        ] do
      @place place
      test place do
        for v <- @values do
          stored = place(@place, v) ++ [block("last9", [span("z", "the last line")])]
          assert_word_only(stored, inspect(v))
        end
      end
    end

    test "all of them at once, drawn again between two edits" do
      def = %{
        "_type" => "linkAnnotation",
        "_key" => "m2",
        "linkType" => "dam",
        "damFileUrl" => "https://x.example/f.pdf",
        "damFileName" => "a > b \"c\" <d>.pdf"
      }

      stored = [
        block(
          "p",
          [
            span("a", "a word "),
            chip("o1", "A > B", %{"url" => "https://x.example/?a=1>2&b='c'"}),
            span("b", " then "),
            span("c", "go", ["m1"]),
            span("d", " or "),
            span("e", "file", ["strong", "m2"])
          ],
          [link("m1", "https://x.example/?a=1>2"), def],
          %{"remark" => "keep"}
        )
      ]

      for age <- @ages do
        once = retext(stored, "word", "wordXX")
        assert edit(stored, "word", "wordXX", age) == once
        assert edit(once, "then", "thenYY", age) == retext(once, "then", "thenYY")
      end
    end
  end

  test "the drawing of a refused save keeps an object after a link with a `>` in its address" do
    stored = [
      block(
        "p",
        [span("a", "a word "), span("b", "go", ["m1"])],
        [link("m1", "https://x.example/?a=1>2<3", %{"why" => "w"})]
      )
    ]

    want = stored |> retext("word", "wordXX") |> PortableText.to_html()

    for age <- @ages do
      typed = stored |> PortableText.to_html() |> browser(age) |> String.replace("word", "wordXX")
      assert LegacyRichHtml.for_editor(typed, stored, nil) == want, "#{age}"
    end
  end

  test "a paragraph no one touched keeps the line break and the spaces it starts and ends with" do
    for v <- @values do
      stored = [
        block(
          "p1",
          [
            span("a", "\n  first "),
            chip("o1", v),
            span("b", "go \n", ["m1"])
          ],
          [link("m1", "https://x.example/?q=" <> v <> "z")]
        ),
        block("p2", [span("a", "a word")])
      ]

      for age <- @ages do
        assert edit(stored, "word", "wordXX", age) == retext(stored, "word", "wordXX"),
               "#{inspect(v)}, #{age}"
      end
    end
  end

  describe "two paragraphs with one key" do
    test "an object, a link and an annotation stay in their own paragraph" do
      one =
        block(
          "k1",
          [
            span("a", "first "),
            chip("o1", "ONE", %{"id" => 1}),
            span("b", " noted", ["m1"]),
            span("c", " linked", ["m2"])
          ],
          [note("m1", "NOTE ONE"), link("m2", "https://one.example/", %{"why" => 1})]
        )

      two =
        block(
          "k2",
          [
            span("a", "second "),
            chip("o1", "TWO", %{"id" => 2}),
            span("b", " marked", ["m1"]),
            span("c", " joined", ["m2"])
          ],
          [note("m1", "NOTE TWO"), link("m2", "https://two.example/", %{"why" => 2})]
        )

      stored = [one, two, block("k3", [span("a", "third")])]

      for age <- @ages, word <- ~w(first second third noted marked linked joined) do
        assert edit(stored, word, word <> "XX", age) == retext(stored, word, word <> "XX"),
               "#{word}, #{age}"
      end

      # Both edited in one post.
      html = stored |> PortableText.to_html() |> browser(:raw)
      html = html |> String.replace("first", "firstXX") |> String.replace("second", "secondXX")

      assert PortableText.from_html(html, stored) ==
               stored |> retext("first", "firstXX") |> retext("second", "secondXX")
    end

    test "links with one address and different fields" do
      stored =
        for n <- 1..3 do
          block(
            "k#{n}",
            [span("a", "word#{n} "), span("b", "go#{n}", ["m1"])],
            [link("m1", "https://same.example/", %{"why" => n})]
          )
        end

      for n <- 1..3 do
        assert edit(stored, "word#{n}", "wordXX", :raw) == retext(stored, "word#{n}", "wordXX")
      end
    end

    test "a new address goes in the link that got it, also the other one's address" do
      stored = [
        block("k1", [span("a", "one", ["m1"])], [link("m1", "https://one.example/", %{"n" => 1})]),
        block("k2", [span("a", "two", ["m1"])], [link("m1", "https://two.example/", %{"n" => 2})])
      ]

      for href <- ["https://new.example/", "https://two.example/"] do
        html = stored |> PortableText.to_html() |> String.replace("https://one.example/", href)
        want = put_in(stored, [Access.at(0), "markDefs", Access.at(0), "href"], href)
        assert PortableText.from_html(html, stored) == want
      end
    end

    test "a paragraph rewritten and another deleted: the new words have their own link" do
      stored = [
        block("k1", [span("a", "alpha beta "), span("b", "one", ["m1"])], [note("m1", "N1")]),
        block("k2", [span("a", "gamma delta "), span("b", "two", ["m1"])], [note("m1", "N2")]),
        block("k3", [span("a", "epsilon zeta "), span("b", "three", ["m1"])], [note("m1", "N3")])
      ]

      html = ~s(<p>gamma delta eta <span data-pt-def="m1">two</span></p>)
      assert [%{"_key" => "k2", "markDefs" => [def]}] = PortableText.from_html(html, stored)
      assert def == note("m1", "N2")

      # Moved to the top with new words around the marked ones.
      [first, _second, third] = stored

      html =
        ~s(<p>All new <span data-pt-def="m1">two</span></p>) <>
          PortableText.to_html([first, third])

      assert [top, ^first, ^third] = PortableText.from_html(html, stored)
      assert top["markDefs"] == [note("m1", "N2")]
    end

    test "a link dragged into the other paragraph keeps its address and fields, also next time" do
      stored = [
        block(
          "k1",
          [span("a", "one two three "), span("b", "here", ["m1"])],
          [link("m1", "https://one.example/", %{"n" => 1})]
        ),
        block(
          "k2",
          [span("a", "four five six "), span("b", "there", ["m1"])],
          [link("m1", "https://two.example/", %{"n" => 2})]
        )
      ]

      there = ~s(<a href="https://two.example/" data-pt-def="m1">there</a>)
      here = ~s(<a href="https://one.example/" data-pt-def="m1">here</a>)

      for first <- ["one two #{there} three #{here}", "one two three #{here} #{there}"] do
        html = "<p>#{first}</p><p>four five six</p>"
        saved = PortableText.from_html(html, stored)
        assert %{"n" => 1, "href" => "https://one.example/"} = def_under(saved, "here")
        assert %{"n" => 2, "href" => "https://two.example/"} = def_under(saved, "there")

        # The page still shows both links with the key they had.
        again =
          html |> String.replace("two", "twoXX", global: false) |> PortableText.from_html(saved)

        assert def_under(again, "here") == def_under(saved, "here")
        assert def_under(again, "there") == def_under(saved, "there")
      end
    end

    test "an object dragged into the other paragraph is the one that was dragged" do
      [one, two] = [chip("o1", "ONE", %{"id" => 1}), chip("o1", "TWO", %{"id" => 2})]

      stored = [
        block("k1", [span("a", "one two three "), one]),
        block("k2", [span("a", "four five six "), two])
      ]

      html =
        "<p>one two three #{PortableText.inline_html(two)} #{PortableText.inline_html(one)}</p>" <>
          "<p>four five six</p>"

      for age <- @ages do
        assert [%{"children" => children}, _] =
                 html |> browser(age) |> PortableText.from_html(stored)

        assert Enum.filter(children, &(&1["_type"] == "chip")) == [two, one]
      end
    end

    test "a custom block drawn twice, whose key looks like a read block's place" do
      stored = [
        block("k1", [span("a", "one", ["m1"])], [note("m1", "N1")]),
        block("k2", [span("a", "two", ["m1"])], [note("m1", "N2")]),
        %{"_type" => "pic", "_key" => "b0", "caption" => "Pic"}
      ]

      box = stored |> List.last() |> List.wrap() |> PortableText.to_html()
      html = String.replace(PortableText.to_html(stored), "one", "oneXX") <> box
      saved = PortableText.from_html(html, stored)
      assert Enum.map(saved, & &1["_type"]) == ~w(block block pic pic)
      assert Enum.take(saved, 2) == stored |> retext("one", "oneXX") |> Enum.take(2)
      assert ["Pic", "Pic"] = saved |> Enum.drop(2) |> Enum.map(& &1["caption"])
    end

    test "each half of a split paragraph has that paragraph's link" do
      stored = [
        block("k1", [span("a", "one "), span("b", "first link", ["m1"])], [note("m1", "N1")]),
        block(
          "k2",
          [
            span("a", "two "),
            span("b", "annotated words", ["m1"]),
            span("c", " to the end of it")
          ],
          [note("m1", "N2")]
        ),
        block("k3", [span("a", "three "), span("b", "third link", ["m1"])], [note("m1", "N3")])
      ]

      # Also when the halves are typed in before the save.
      for {anno, tated} <- [
            {"anno", "tated words"},
            {"annotat", "XXed words"},
            {"annotatYY", "XXed words"}
          ] do
        html =
          stored
          |> PortableText.to_html()
          |> String.replace(
            "annotated words</span>",
            ~s(#{anno}</span></p><p><span data-pt-def="m1">#{tated}</span>)
          )

        saved = PortableText.from_html(html, stored)
        assert length(saved) == 4
        assert def_under(saved, anno) == note("m1", "N2")
        assert def_under(saved, tated) == note("m1", "N2")
        assert hd(saved) == hd(stored)
        assert List.last(saved) == List.last(stored)
      end
    end
  end

  # The mark definition the span with this text carries.
  defp def_under(blocks, text) do
    Enum.find_value(blocks, fn b ->
      with %{"marks" => marks} <- Enum.find(b["children"], &(&1["text"] == text)),
           do: Enum.find(b["markDefs"], &(&1["_key"] in marks))
    end)
  end

  describe "a new link beside a stored one" do
    # `b0m0` is the key the first link made in Studio in the first paragraph has.
    test "leaves the stored link its address" do
      stored = [
        block(
          "b0",
          [span("a", "one two "), span("b", "old", ["b0m0"])],
          [link("b0m0", "https://old.example/", %{"why" => "w"})]
        )
      ]

      html =
        stored
        |> PortableText.to_html()
        |> String.replace("one", ~s(<a href="https://new.example/">one</a>))

      saved = PortableText.from_html(html, stored)
      assert def_under(saved, "old") == link("b0m0", "https://old.example/", %{"why" => "w"})
      assert %{"_type" => "link", "href" => "https://new.example/"} = def_under(saved, "one")

      # The next autosave of the same page changes nothing.
      assert PortableText.from_html(html, saved) == saved
    end
  end

  describe "without a key" do
    test "an inline object comes back as it was stored" do
      object = %{"_type" => "chip", "label" => "No > key", "ref" => 99, "of" => [%{"a" => 1.0}]}
      twin = %{object | "ref" => 100}

      stored = [
        block("p", [span("a", "a word "), object, span("b", " and "), twin, span("c", " so")]),
        block("last9", [span("z", "the last line")])
      ]

      assert_word_only(stored, "keyless objects")
    end

    test "a text block keeps its fields, its list and its spaces, and gets a key" do
      stored = [
        %{
          "_type" => "block",
          "remark" => "keep",
          "listItem" => "check",
          "level" => 1,
          "children" => [span("a", "two  spaces, a word")]
        },
        %{"_type" => "block", "children" => [span("a", "the last line")]}
      ]

      [edited, last] = edit(stored, "word", "wordXX", :raw)
      assert last == Enum.at(stored, 1)
      assert is_binary(edited["_key"])

      assert Map.drop(edited, ~w(_key style markDefs)) ==
               stored |> retext("word", "wordXX") |> hd()
    end

    test "spans keep their fields and their spaces, and get keys" do
      stored = [
        block("p", [
          %{"_type" => "span", "text" => "two  spaces, a word ", "tone" => "calm"},
          %{"_type" => "span", "text" => "loud", "marks" => ["strong"], "tone" => "loud"}
        ])
      ]

      [%{"_key" => "p", "children" => children}] = edit(stored, "word", "wordXX", :raw)
      assert [k1, k2] = Enum.map(children, & &1["_key"])
      assert is_binary(k1) and is_binary(k2) and k1 != k2

      assert Enum.map(children, &Map.delete(&1, "_key")) ==
               hd(retext(stored, "word", "wordXX"))["children"]
    end
  end

  describe "Enter in the middle of" do
    for {name, open, close, def} <- [
          {"an annotation", ~s(<span data-pt-def="m1">), "</span>",
           %{"_type" => "note", "_key" => "m1", "text" => "n"}},
          {"a link", ~s(<a href="https://x.example/?a=1&gt;2" data-pt-def="m1">), "</a>",
           %{
             "_type" => "link",
             "_key" => "m1",
             "href" => "https://x.example/?a=1>2",
             "why" => "w"
           }}
        ] do
      @open open
      @close close
      @def def

      test name do
        stored = [
          block("p0", [span("a", "Before it")]),
          block(
            "p1",
            [span("a", "First "), span("b", "annotated", ["m1"]), span("c", " second")],
            [@def],
            %{"remark" => "editorial note"}
          ),
          block("p2", [span("a", "After it")])
        ]

        html = PortableText.to_html(stored)

        for {cut, first, second} <- [
              {"anno|tated", "anno", "tated"},
              {"a|nnotated", "a", "nnotated"},
              {"annotate|XXd", "annotate", "XXd"}
            ] do
          [left, right] = String.split(cut, "|")
          posted = "#{left}#{@close}</p><p>#{@open}#{right}"
          assert html =~ @open <> "annotated"

          assert [before, one, two, later] =
                   html |> String.replace("annotated", posted) |> PortableText.from_html(stored)

          assert {before, later} == {hd(stored), List.last(stored)}
          assert %{"_key" => "p1", "remark" => "editorial note", "markDefs" => [@def]} = one
          assert %{"markDefs" => [@def]} = two
          assert two["_key"] not in ["p0", "p1", "p2"]
          assert Enum.map(one["children"], & &1["text"]) == ["First ", first]
          assert Enum.map(two["children"], & &1["text"]) == [second, " second"]
          assert [%{"_key" => "a"}, _] = one["children"]
        end
      end
    end

    test "a word, twice before the save" do
      stored = [block("p1", [span("a", "annotated")], [], %{"remark" => "r"})]
      posted = "<p>ann</p><p>ota</p><p>ted</p>"

      assert [%{"_key" => "p1", "remark" => "r"}, two, three] =
               PortableText.from_html(posted, stored)

      refute two["remark"] || three["remark"]
    end

    test "nothing: two new paragraphs in place of a deleted one take no key" do
      stored = [block("p1", [span("a", "The end")], [], %{"remark" => "r"})]
      posted = "<p>The story of a boat on a lake</p><p>and how it came to its end</p>"
      saved = PortableText.from_html(posted, stored)
      assert length(saved) == 2
      refute Enum.any?(saved, &(&1["_key"] == "p1" or &1["remark"]))
    end
  end

  describe "HTML that imitates the editor's own attributes" do
    setup do
      %{
        stored: [
          block(
            "p",
            [
              span("a", "a word "),
              chip("o1", "Chip"),
              %{"_type" => "chip", "label" => "Stored with no key"},
              span("b", " go", ["m1"])
            ],
            [link("m1", "https://x.example/")]
          ),
          %{"_type" => "pic", "_key" => "c1", "caption" => "Pic"}
        ]
      }
    end

    test "in an attribute value or in words names nothing", c do
      for html <- [
            ~s|<p title="><span data-pt-object='{&quot;_key&quot;:&quot;o1&quot;}'>x</span>">new</p>|,
            ~s|<p title=" data-pt-block='c1' ">new</p>|,
            ~s|<div title=" data-pt-block='c1' ">new</div>|,
            ~s|<p><span title=" data-pt-object='{&quot;_key&quot;:&quot;o1&quot;}' ">new</span></p>|,
            ~s|<p><span title=" data-pt-def='m1' ">new</span></p>|,
            ~s|<p><span title=" data-pt-mark='strong' ">new</span></p>|
          ] do
        assert [%{"children" => [%{"text" => "new", "marks" => []}], "markDefs" => []}] =
                 PortableText.from_html(html, c.stored),
               html
      end

      words = ~s|<span data-pt-object="{&quot;_key&quot;:&quot;o1&quot;}">x</span>|

      html =
        "<p>" <> (words |> String.replace("&", "&amp;") |> String.replace("<", "&lt;")) <> "</p>"

      assert [%{"children" => [%{"_type" => "span"} = span]}] =
               PortableText.from_html(html, c.stored)

      assert span["text"] == words
    end

    test "gives a stored object, never the one it describes", c do
      forged = Jason.encode!(%{"_type" => "chip", "_key" => "o1", "label" => "Forged", "x" => 1})
      other = Jason.encode!(%{"_type" => "chip", "label" => "No key"})

      for {json, want} <- [{forged, [chip("o1", "Chip")]}, {other, []}] do
        html = "<p>new <span data-pt-object='#{json}'>Forged</span> words</p>"
        [%{"children" => children}] = PortableText.from_html(html, c.stored)
        assert Enum.reject(children, &(&1["_type"] == "span")) == want
      end
    end

    test "an address the rules refuse is refused as before", c do
      for html <- [
            ~s|<p><a href="javascript:alert(1)">new</a></p>|,
            ~s|<p><a href="javascript:a>b" data-pt-def="m1">new</a></p>|,
            ~s|<p><a data-refused-href="javascript:alert(1)">new</a></p>|,
            ~s|<p><a title="href='https://ok.example/'" href="javascript:alert(1)">new</a></p>|
          ] do
        assert [%{"children" => [%{"text" => "new", "marks" => []}], "markDefs" => []}] =
                 PortableText.from_html(html, c.stored),
               html
      end
    end

    test "a tag whose quote never ends is cut where it was", c do
      for more <- ["<p>more</p>", ~s|<p class="y">more</p>|] do
        assert [%{"children" => [%{"text" => "new"}]}, %{"children" => [%{"text" => "more"}]}] =
                 PortableText.from_html(~s|<p title="x>new</p>| <> more, c.stored)
      end
    end
  end

  # Drawn, one word changed, read back: everything else is as it was stored.
  describe "random texts" do
    test "one word changed changes that word only" do
      for n <- 1..1_500 do
        :rand.seed(:exsss, {n, 1, 2})
        stored = random_text()
        {b, s} = random_word(stored)
        word = get_in(stored, [Access.at(b), "children", Access.at(s), "text"])
        [token] = Regex.run(~r/w\d+w/, word)
        age = Enum.random(@ages)

        got = edit(stored, token, token <> "XX", age)
        want = retext(stored, token, token <> "XX")

        assert filled(got, want, b) == want, "seed #{n}, #{age}"
      end
    end
  end

  # What an edited block gains when the stored one lacks it: keys, and the
  # style and mark list every saved block has.
  defp filled(got, want, b) do
    List.update_at(got, b, fn block ->
      stored = Enum.at(want, b)
      block = Map.drop(block, ~w(_key style markDefs) -- Map.keys(stored))

      Map.update!(block, "children", fn children ->
        children
        |> Enum.zip_with(stored["children"] ++ List.duplicate(%{}, length(children)), fn c, s ->
          Map.drop(c, ~w(_key) -- Map.keys(s))
        end)
      end)
    end)
  end

  defp random_text do
    many = Enum.random(1..5)
    blocks = for i <- 1..many, do: random_block(i)
    Enum.intersperse(blocks, nil) |> Enum.flat_map(&if(&1, do: [&1], else: maybe_custom()))
  end

  defp maybe_custom do
    if :rand.uniform(4) == 1,
      do: [
        %{
          "_type" => "pic" <> value(),
          "_key" => "c" <> Integer.to_string(:rand.uniform(1_000_000)),
          "caption" => value()
        }
      ],
      else: []
  end

  defp value, do: Enum.random(@values)
  defp some(map, chance), do: if(:rand.uniform(chance) == 1, do: map, else: %{})

  defp random_block(i) do
    # Keys are often the same in two blocks, as keys made from a place are.
    defs =
      for k <- Enum.take_random(1..4, Enum.random(0..3)) do
        case Enum.random(1..3) do
          1 -> link("m#{k}", "https://x.example/#{i}?q=" <> value() <> "z", %{"why" => value()})
          2 -> note("m#{k}", value() <> "#{i}")
          3 -> file(k, i)
        end
      end

    children =
      1..Enum.random(1..6)
      |> Enum.map(fn j ->
        if :rand.uniform(4) == 1, do: random_object(i, j), else: random_span(i, j, defs)
      end)
      |> then(&[random_span(i, 0, []) | &1])
      |> one_link_each(defs)
      |> Enum.dedup_by(&if(&1["_type"] == "span", do: Enum.sort(&1["marks"] || []), else: &1))

    used = Enum.flat_map(children, &(&1["marks"] || []))
    # A saved block lists its definitions in the order its text names them.
    defs = for k <- Enum.uniq(used), d = Enum.find(defs, &(&1["_key"] == k)), do: d

    %{"_type" => "block", "children" => children}
    |> Map.merge(if(:rand.uniform(5) == 1, do: %{}, else: %{"_key" => "k#{i}"}))
    |> Map.merge(some(%{"remark" => value()}, 3))
    |> Map.merge(some(%{"listItem" => Enum.random(~w(bullet number check)), "level" => 1}, 4))
    |> Map.merge(%{"style" => Enum.random(~w(normal h2 blockquote))})
    |> then(&if(&1["listItem"], do: %{&1 | "style" => "normal"}, else: &1))
    |> Map.merge(if(defs == [] and :rand.uniform(3) == 1, do: %{}, else: %{"markDefs" => defs}))
  end

  defp file(k, i) do
    %{
      "_type" => "linkAnnotation",
      "_key" => "m#{k}",
      "linkType" => "dam",
      "damFileUrl" => "https://x.example/f",
      "damFileName" => "f#{i}" <> value(),
      "why" => value()
    }
  end

  defp random_object(i, j) do
    %{"_type" => "chip", "label" => value(), "n" => i, "url" => value()}
    |> Map.merge(if(:rand.uniform(3) == 1, do: %{"j" => j}, else: %{"_key" => "o#{j}"}))
  end

  defp random_span(i, j, defs) do
    marks =
      Enum.take_random(~w(strong em underline code) ++ ["k" <> value()], Enum.random(0..2)) ++
        (defs |> Enum.map(& &1["_key"]) |> Enum.take_random(Enum.random(0..2)))

    %{"_type" => "span", "text" => "w#{i}#{j}w" <> value() <> "e", "marks" => Enum.shuffle(marks)}
    |> Map.merge(if(:rand.uniform(4) == 1, do: %{}, else: %{"_key" => "s#{j}"}))
    |> Map.merge(some(%{"tone" => value()}, 4))
    |> then(&if(marks == [] and :rand.uniform(2) == 1, do: Map.delete(&1, "marks"), else: &1))
  end

  # A browser has no link inside a link.
  defp one_link_each(children, defs) do
    links = for d <- defs, d["_type"] != "note", do: d["_key"]

    Enum.map(children, fn
      %{"marks" => marks} = span ->
        {in_links, rest} = Enum.split_with(marks, &(&1 in links))
        %{span | "marks" => rest ++ Enum.take(in_links, 1)}

      child ->
        child
    end)
  end

  defp random_word(stored) do
    for(
      {%{"_type" => "block"} = b, i} <- Enum.with_index(stored),
      {%{"_type" => "span"}, j} <- Enum.with_index(b["children"]),
      do: {i, j}
    )
    |> Enum.random()
  end

  # Every paragraph of an imported text can use the same key.
  test "10,000 paragraphs with one key are read in a bounded amount of work" do
    text = fn n ->
      for i <- 1..n,
          do:
            block("k#{i}", [span("a", "word#{i} "), span("b", "go", ["m1"])], [
              link("m1", "https://x.example/#{i}")
            ])
    end

    work = fn stored ->
      html = stored |> PortableText.to_html() |> String.replace("word7 ", "word7XX ")
      {:reductions, before} = Process.info(self(), :reductions)
      saved = PortableText.from_html(html, stored)
      {:reductions, now} = Process.info(self(), :reductions)
      assert saved == retext(stored, "word7 ", "word7XX ")
      now - before
    end

    assert work.(text.(10_000)) < 15 * work.(text.(1_000))
  end
end
