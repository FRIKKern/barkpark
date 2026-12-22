defmodule Barkpark.Content.LegacyRichHtmlBlocksTest do
  @moduledoc """
  task-80969198796a51dd: what a top-level rich text editor draws for a field
  that holds Portable Text (`LegacyRichHtml.for_editor/3`). The custom blocks,
  inline objects and marks are drawn, from the stored value alone, and the
  scrub of a stored HTML string is as it was.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias Barkpark.Content.Forms
  alias Barkpark.Content.LegacyRichHtml
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.Components.Fields.LocalizedTextField

  @field %{"type" => "richText", "name" => "text"}

  defp block(spans, defs \\ []),
    do: %{
      "_type" => "block",
      "_key" => "k#{:erlang.phash2(spans)}",
      "style" => "normal",
      "markDefs" => defs,
      "children" => spans
    }

  defp span(text, marks \\ []),
    do: %{"_type" => "span", "_key" => "s", "text" => text, "marks" => marks}

  defp chip(extra \\ %{}),
    do: Map.merge(%{"_type" => "chip", "_key" => "o1", "label" => "Chip"}, extra)

  defp value do
    [
      block([span("intro")]),
      %{"_type" => "pic", "_key" => "p1", "caption" => "Pic"},
      block(
        [span("say "), chip(), span("noted", ["m1"]), span("set", ["big"]), span("to", ["m2"])],
        [
          %{"_type" => "note", "_key" => "m1", "text" => "n"},
          %{"_type" => "link", "_key" => "m2", "href" => "https://x.example/"}
        ]
      )
    ]
  end

  defp draw(html, stored), do: LegacyRichHtml.for_editor(html, stored, @field)
  defp parsed(html), do: LazyHTML.from_fragment(html)
  defp attrs(html), do: html |> parsed() |> LazyHTML.query("*") |> LazyHTML.attributes()

  test "a stored value is drawn whole" do
    html = PortableText.to_html(value())
    assert draw(html, value()) == html
    assert PortableText.from_html(draw(html, value()), value()) == value()
  end

  test "a text of plain words and styles is drawn as before, byte for byte" do
    for stored <- [
          [block([span("one"), span("two", ["strong", "em"]), span("x", ["code"])])],
          [block([span(~s(say "hi" & <b> it's\u00A0so ))])],
          [block([span("a\nb")]), block([span("")])],
          [Map.put(block([span("h")]), "style", "h2"), Map.put(block([span("q")]), "level", 2)],
          [Map.merge(block([span("item")]), %{"listItem" => "bullet", "level" => 1})]
        ] do
      html = PortableText.to_html(stored)
      assert draw(html, stored) == LegacyRichHtml.for_editor(html)
    end
  end

  test "a stored HTML string is scrubbed as before, whatever attributes it has" do
    for html <- [
          PortableText.to_html(value()),
          ~s|<p data-pt-block="p1" onclick="x()">a</p><script>x()</script>|,
          ~s|<p>a <a href="javascript:x()" data-pt-def="m1">b</a></p>|
        ],
        stored <- [html, nil, "", [], %{"blocks" => []}, [%{"type" => "paragraph", "id" => "1"}]] do
      assert draw(html, stored) == LegacyRichHtml.for_editor(html)
      refute draw(html, stored) =~ "data-pt-"
    end
  end

  test "a language of a localized text is a stored string: scrubbed, no attribute let in" do
    page =
      render_component(&LocalizedTextField.localized_text_field/1, %{
        field: %{
          name: "blurb",
          title: "Blurb",
          type: "localizedText",
          languages: ["nob"],
          format: :rich,
          fallback_chain: []
        },
        value: %{"nob" => PortableText.to_html(value()) <> "<img src=x onerror=x()>"}
      })

    [drawn] =
      page |> parsed() |> LazyHTML.query("bp-rich-text-editor") |> LazyHTML.attribute("value")

    refute drawn =~ "data-pt-"
    refute drawn =~ "onerror"
  end

  describe "words not saved yet" do
    test "keep the blocks beside them" do
      typed = value() |> PortableText.to_html() |> String.replace("intro", "intro typed")
      assert draw(typed, value()) == typed
    end

    test "bring nothing in but text: objects are the stored ones" do
      forged = Plug.HTML.html_escape(Jason.encode!(chip(%{"label" => "Forged", "x" => 1})))

      typed =
        ~s|<p onclick="x()" style="position:fixed" data-other="1">new</p>| <>
          ~s|<div data-pt-block="p1" onclick="x()">Other words</div>| <>
          ~s|<div data-pt-block="nope">gone</div><script>x()</script>| <>
          ~s|<p><span data-pt-object="#{forged}">Forged</span>| <>
          ~s|<a href="javascript:x()" data-pt-def="m9">link</a><img src=x onerror=x()></p>|

      html = draw(typed, value())
      doc = parsed(html)

      assert LazyHTML.text(LazyHTML.query(doc, "[data-pt-block]")) == "pic Pic"

      assert doc |> LazyHTML.query("[data-pt-block]") |> LazyHTML.attribute("data-pt-block") == [
               "p1"
             ]

      assert [object] =
               doc |> LazyHTML.query("[data-pt-object]") |> LazyHTML.attribute("data-pt-object")

      assert Jason.decode!(object) == chip()
      assert_clean(html)
    end
  end

  test "hostile values in the stored blocks reach the page as text and escaped values only" do
    for bad <- [
          ~s|"><script>x()</script>|,
          ~s|" onclick="x()|,
          ~s|' onmouseover='x()|,
          ~s|x" style="position:fixed" id="editor-form|,
          "</div></p><img src=x onerror=x()>",
          "javascript:x()",
          "&quot;&gt;&lt;script&gt;"
        ],
        href <- [
          bad,
          "javascript:x()",
          " java\tscript:x()",
          "data:text/html,<script>x()</script>"
        ] do
      stored = [
        %{"_type" => bad, "_key" => bad, "caption" => bad},
        block(
          [
            chip(%{"_type" => bad, "_key" => bad, "label" => bad, "more" => %{bad => bad}}),
            span(bad, [bad]),
            span("to", ["m1"]),
            span("in", ["m2"])
          ],
          [
            %{"_type" => "link", "_key" => "m1", "href" => href},
            %{
              "_type" => "linkAnnotation",
              "_key" => "m2",
              "linkType" => "dam",
              "damFileName" => bad,
              "linkParams" => bad,
              "openInNewTab" => bad,
              "href" => href,
              "url" => href
            }
          ]
        )
      ]

      html = PortableText.to_html(stored)
      assert draw(html, stored) == html
      assert_clean(html)
      assert_clean(draw(html <> "<p>typed</p>", stored))

      [object] =
        html
        |> parsed()
        |> LazyHTML.query("[data-pt-object]")
        |> LazyHTML.attribute("data-pt-object")

      assert Jason.decode!(object) == stored |> Enum.at(1) |> get_in(["children", Access.at(0)])
    end
  end

  # What the form takes from a post of a list (`Forms.with_seen_blocks/4`): each
  # row's text over the blocks of the row it is, whose keys are the same here.
  describe "the rows of a list" do
    setup do
      row = %{
        "type" => "composite",
        "name" => "row",
        "fields" => [Map.put(@field, "name", "rt")]
      }

      schema = %{name: "t", fields: [%{"name" => "items", "type" => "arrayOf", "of" => row}]}

      read = fn rows, seen ->
        posted =
          for {row, i} <- Enum.with_index(rows), into: %{} do
            {to_string(i), Map.update!(row, "rt", &PortableText.to_html/1)}
          end

        raw = %{"items" => posted}
        coerced = Forms.coerce_params(raw, schema)
        Forms.with_seen_blocks(coerced, raw, %{"items" => seen}, schema)["items"]
      end

      [intro, pic, words] = value()
      row = &%{"rt" => [intro, %{pic | "caption" => &1}, words]}
      {:ok, read: read, a: row.("A"), b: row.("B")}
    end

    test "with keys: by key, in another order too", %{read: read, a: a, b: b} do
      {a, b} = {Map.put(a, "_key", "a"), Map.put(b, "_key", "b")}
      assert read.([a, b], [a, b]) == [a, b]
      assert read.([b, a], [a, b]) == [b, a]
      # A row the last seen version does not have leaves the others whole.
      assert [^a, _new] = read.([a, Map.put(b, "_key", "new")], [a, b])
    end

    test "without keys, or with one key twice: by place", %{read: read, a: a, b: b} do
      assert read.([a, b], [a, b]) == [a, b]
      {a, b} = {Map.put(a, "_key", "x"), Map.put(b, "_key", "x")}
      assert read.([a, b], [a, b]) == [a, b]
    end
  end

  # Only the elements and attributes `PortableText.to_html/1` writes, each with
  # a value it can have.
  defp assert_clean(html) do
    kept =
      "p, div, span, a, strong, em, u, s, code, br, ul, ol, li, h1, h2, h3, h4, h5, h6, blockquote"

    all = html |> parsed() |> LazyHTML.query("*") |> Enum.count()
    assert html |> parsed() |> LazyHTML.query(kept) |> Enum.count() == all, html

    for {name, value} <- List.flatten(attrs(html)) do
      assert name in ~w(data-pt-block data-pt-type data-pt-object data-pt-def data-pt-mark
                        data-link-kind data-file-name data-link-params data-new-tab
                        contenteditable class href),
             "#{name} in #{html}"

      case name do
        "contenteditable" -> assert value == "false"
        "class" -> assert value == "bp-pt-block"
        "data-link-kind" -> assert value == "dam"
        "data-new-tab" -> assert value in ["true", "false"]
        "href" -> assert value == "" or Barkpark.Content.LinkHref.allowed?(value), html
        _ -> :ok
      end
    end
  end
end
