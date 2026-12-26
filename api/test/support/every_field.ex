defmodule BarkparkWeb.EveryField do
  @moduledoc """
  One made-up document type with every kind of field Studio draws, each field
  filled, most of them with odd but valid values, and the list of single edits
  an editor can make in it (task-d044767b9fb2b1f4).

  The rule the two tests that use it hold: an edit changes what was edited, and
  nothing else in the stored document.

    * `every_field_browser_test.exs` makes the edits in Chrome.
    * `every_field_edit_test.exs` posts them as the page would, with `mix test`
      alone.

  `fields/0` gives `{name, declaration, stored value}`. `edits/0` gives, for
  each edit, what is done (`:act`, read by the browser script) and what the
  store should then hold at `:path`.
  """

  @long String.duplicate("Lang tekst med æ, ø og å. ", 400)

  # Text with what an editor and an import can put in it.
  @odd "  Blåbær & søtt 🐕 «æøå» <b>&amp;</b> \"x\"  "

  def odd, do: @odd

  defp span(key, text, marks \\ []),
    do: %{"_type" => "span", "_key" => key, "text" => text, "marks" => marks}

  defp block(key, spans, more) do
    Map.merge(
      %{
        "_type" => "block",
        "_key" => key,
        "style" => "normal",
        "markDefs" => [],
        "children" => spans
      },
      more
    )
  end

  @doc "A rich text with a custom block, an inline object, an annotation and links."
  def text(word) do
    [
      block("k1", [span("a", word <> " first words")], %{"style" => "h2", "remark" => "kept"}),
      %{"_type" => "pic", "_key" => "p1", "caption" => "Pic", "crop" => %{"x" => 0.5}},
      block(
        "k2",
        [
          span("a", "say "),
          %{"_type" => "chip", "_key" => "o1", "label" => "Chip", "ref" => %{"id" => 7}},
          span("b", " noted", ["m1"]),
          span("c", " linked", ["m2", "strong"])
        ],
        %{
          "markDefs" => [
            %{"_type" => "note", "_key" => "m1", "text" => "a note"},
            %{"_type" => "link", "_key" => "m2", "href" => "https://x.example/", "why" => "w"}
          ]
        }
      ),
      block("k3", [span("a", "A point")], %{"listItem" => "bullet", "level" => 1})
    ]
  end

  # The same with `from` replaced by `to` in one span.
  defp retyped(blocks, from, to) do
    Enum.map(blocks, fn
      %{"children" => spans} = block ->
        spans =
          Enum.map(spans, fn
            %{"text" => text} = span -> %{span | "text" => String.replace(text, from, to)}
            other -> other
          end)

        %{block | "children" => spans}

      other ->
        other
    end)
  end

  defp row_fields do
    [
      %{"name" => "title", "type" => "string"},
      %{"name" => "n", "type" => "number"},
      %{"name" => "on", "type" => "boolean"},
      %{"name" => "pick", "type" => "select", "options" => ["a", "b"]},
      %{"name" => "rt", "type" => "richText"},
      %{"name" => "words", "type" => "arrayOf", "of" => %{"type" => "string"}},
      rich_languages("intro")
    ]
  end

  defp rich_languages(name) do
    %{
      "name" => name,
      "type" => "localizedText",
      "languages" => ["nob", "eng"],
      "format" => "rich"
    }
  end

  defp intro(of), do: %{"nob" => "<p>Ingress #{of}</p>", "eng" => "<p>Intro #{of}</p>"}

  defp row(key, title) do
    %{
      "_key" => key,
      "_type" => "row",
      "title" => title,
      "n" => 1.0,
      "on" => nil,
      "pick" => "b",
      "rt" => text("Row"),
      "words" => ["x", "", "x"],
      "intro" => intro(title),
      "unknown" => %{"deep" => [nil, 0, false]}
    }
  end

  defp box_fields do
    [
      %{"name" => "s", "type" => "string"},
      %{"name" => "s_number", "type" => "string"},
      %{"name" => "s_null", "type" => "string"},
      %{"name" => "s_empty", "type" => "string"},
      %{"name" => "s_break", "type" => "string"},
      %{"name" => "t", "type" => "text"},
      %{"name" => "n", "type" => "number"},
      %{"name" => "n_null", "type" => "number"},
      %{"name" => "whole", "type" => "integer"},
      %{"name" => "on", "type" => "boolean"},
      %{"name" => "on_null", "type" => "boolean"},
      %{"name" => "pick", "type" => "select", "options" => [1, 2, 3]},
      %{"name" => "pick_gone", "type" => "select", "options" => ["a", "b"]},
      %{"name" => "day", "type" => "date"},
      %{"name" => "moment", "type" => "datetime"},
      %{"name" => "slug", "type" => "slug"},
      %{"name" => "link", "type" => "url"},
      %{"name" => "tint", "type" => "color"},
      %{"name" => "pic", "type" => "image", "alt" => true},
      %{"name" => "file", "type" => "file"},
      %{"name" => "ref", "type" => "reference", "to" => [%{"type" => "every_target"}]},
      %{"name" => "rt", "type" => "richText"},
      %{"name" => "words", "type" => "arrayOf", "of" => %{"type" => "string"}},
      %{"name" => "loc", "type" => "localizedText", "languages" => ["nob", "eng"]},
      rich_languages("intro"),
      %{"name" => "hidden", "type" => "string", "hidden" => true},
      %{
        "name" => "inner",
        "type" => "composite",
        "fields" => [
          %{"name" => "k", "type" => "string"},
          %{"name" => "n", "type" => "number"},
          %{
            "name" => "deep",
            "type" => "composite",
            "fields" => [%{"name" => "d", "type" => "string"}]
          }
        ]
      }
    ]
  end

  defp box do
    %{
      "s" => @odd,
      "s_number" => 42,
      "s_null" => nil,
      "s_empty" => "",
      "s_break" => "one\ntwo",
      "t" => "one\n\n  two\n",
      "n" => 1.0,
      "n_null" => nil,
      "whole" => 3,
      "on" => false,
      "on_null" => nil,
      "pick" => 2,
      "pick_gone" => "zzz",
      "day" => "2026-01-01",
      "moment" => "2026-01-01T12:00:00.123+02:00",
      "slug" => %{"_type" => "slug", "current" => "a-slug", "source" => "s"},
      "link" => "https://x.example/?a=1&b=2",
      "tint" => "#FF8800",
      "pic" => pic(),
      "file" => %{"_type" => "file", "asset" => %{"_ref" => "file-abc-pdf"}, "note" => "n"},
      "ref" => ref("every-target-1"),
      "rt" => text("Box"),
      "words" => ["b", "a", "b"],
      "loc" => %{"nob" => "Hei", "eng" => "", "deu" => "Hallo", "_type" => "localeString"},
      "intro" => intro("Box"),
      "hidden" => "unseen",
      "inner" => %{"k" => "v", "n" => 0, "deep" => %{"d" => "x", "more" => []}, "more" => nil},
      "unknown" => %{"list" => [], "null" => nil}
    }
  end

  # What Barkpark's own picker writes, with fields of the image's own beside it.
  defp pic do
    %{
      "_type" => "image",
      "url" => "/images/every-field.jpg",
      "assetId" => "0b7c2f4e-1111-4111-8111-111111111111",
      "alt" => "An alt",
      "caption" => "A caption",
      "credit" => "A credit",
      "width" => 1200,
      "height" => 800,
      "hotspot" => %{
        "_type" => "sanity.imageHotspot",
        "x" => 0.25,
        "y" => 0.5,
        "width" => 0.5,
        "height" => 0.75
      },
      "crop" => %{
        "_type" => "sanity.imageCrop",
        "top" => 0.125,
        "bottom" => 0,
        "left" => 0,
        "right" => 0.25
      }
    }
  end

  # The same in Sanity's shape.
  defp pic_ref do
    pic()
    |> Map.drop(["url", "assetId", "width", "height"])
    |> Map.put("asset", %{
      "_type" => "reference",
      "_ref" => "image-0123456789abcdef0123456789abcdef01234567-1200x800-jpg"
    })
  end

  defp ref(id),
    do: %{"_type" => "reference", "_ref" => id, "_weak" => true, "note" => "beside"}

  defp image,
    do: %{
      "type" => "image",
      "options" => %{"hotspot" => true},
      "fields" => [
        %{"name" => "alt", "title" => "Alt", "type" => "string"},
        %{"name" => "caption", "title" => "Caption", "type" => "string"}
      ]
    }

  @doc "`{name, declaration, stored value}` of every field but the title."
  def fields do
    list = fn of, more -> Map.merge(%{"type" => "arrayOf", "of" => of}, more) end
    one_of = %{"type" => "select", "options" => ["a", "b", "c"]}

    [
      {"probe", %{"type" => "string"}, "probe"},
      {"str", %{"type" => "string"}, @odd},
      {"str_break", %{"type" => "string"}, "first line\nsecond line"},
      {"str_number", %{"type" => "string"}, 42},
      {"str_false", %{"type" => "string"}, false},
      {"str_empty", %{"type" => "string"}, ""},
      {"str_null", %{"type" => "string"}, nil},
      {"str_object", %{"type" => "string"}, %{"a" => 1}},
      {"txt", %{"type" => "text"}, "Line one\nline two\n\n  indented\n"},
      {"txt_break_first", %{"type" => "text"}, "\nstarts with a line break"},
      {"txt_windows", %{"type" => "text"}, "one\r\ntwo"},
      {"txt_long", %{"type" => "text"}, @long},
      {"num", %{"type" => "number"}, 5},
      {"num_zero", %{"type" => "number"}, 0},
      {"num_decimal", %{"type" => "number"}, 1.0},
      {"num_big", %{"type" => "number"}, 123_456_789_012_345_678_901},
      {"num_exp", %{"type" => "number"}, 1.0e21},
      {"num_small", %{"type" => "number"}, -0.000001},
      {"num_text", %{"type" => "number"}, "12 stk"},
      {"whole", %{"type" => "integer"}, 3},
      {"part", %{"type" => "float"}, 2.5},
      {"flag", %{"type" => "boolean"}, true},
      {"flag_false", %{"type" => "boolean"}, false},
      {"flag_null", %{"type" => "boolean", "default" => true}, nil},
      {"sel", %{"type" => "select", "options" => ["a", "b"]}, "a"},
      {"sel_number", %{"type" => "select", "options" => [1, 2, 3]}, 2},
      {"sel_radio", %{"type" => "select", "options" => ["a", "b"], "layout" => "radio"}, "a"},
      {"sel_gone", %{"type" => "select", "options" => ["a", "b"]}, "zzz"},
      {"day", %{"type" => "date"}, "2026-01-01"},
      {"day_long", %{"type" => "date"}, "2026-01-01T10:00:00Z"},
      {"moment", %{"type" => "datetime"}, "2026-01-01T12:00:00.000Z"},
      {"moment_offset", %{"type" => "datetime"}, "2026-01-01T12:00:00.123+02:00"},
      {"slug", %{"type" => "slug"},
       %{"_type" => "slug", "current" => "every-field", "source" => "title"}},
      {"link", %{"type" => "url"}, "https://x.example/a?b=c&d=e#f"},
      {"mail", %{"type" => "email"}, "a@x.example"},
      {"tint", %{"type" => "color"}, "#FF8800"},
      {"tint_object", %{"type" => "color"}, %{"hex" => "#ff0000", "alpha" => 1}},
      {"spot", %{"type" => "geopoint"}, %{"lat" => 59.9, "lng" => 10.0}},
      {"pic", image(), pic()},
      {"pic_ref", image(), pic_ref()},
      {"pic_plain", %{"type" => "image"}, "https://x.example/a.jpg"},
      {"file", %{"type" => "file"},
       %{"_type" => "file", "asset" => %{"_ref" => "file-abc-pdf"}, "title" => "A file"}},
      {"ref", %{"type" => "reference", "to" => [%{"type" => "every_target"}]},
       ref("every-target-1")},
      {"ref_gone", %{"type" => "reference", "to" => [%{"type" => "every_target"}]},
       ref("not-there")},
      {"words", list.(%{"type" => "string"}, %{"ordered" => true}), ["a", "a", "", @odd]},
      {"words_mixed", list.(%{"type" => "string"}, %{}), ["a", nil, 3, %{"o" => 1}, "b"]},
      {"words_break", list.(%{"type" => "string"}, %{}), ["one\ntwo", "b"]},
      {"words_none", list.(%{"type" => "string"}, %{}), []},
      {"tags", list.(%{"type" => "string"}, %{"options" => %{"layout" => "tags"}}), ["b", "a"]},
      {"numbers", list.(%{"type" => "number"}, %{}), [0, 1.0, 2.5]},
      {"flags", list.(%{"type" => "boolean"}, %{}), [true, false]},
      {"days", list.(%{"type" => "datetime"}, %{}), ["2026-01-01T12:00:00.000Z"]},
      {"checks", list.(one_of, %{}), ["c", "a"]},
      {"checks_number", list.(%{"type" => "select", "options" => [1, 2, 3]}, %{}), [3, 1]},
      {"refs", list.(%{"type" => "reference", "to" => [%{"type" => "every_target"}]}, %{}),
       [
         Map.put(ref("every-target-1"), "_key", "r1"),
         Map.put(ref("every-target-2"), "_key", "r2")
       ]},
      {"pics", list.(%{"type" => "image", "alt" => true}, %{}),
       [Map.put(pic(), "_key", "i1"), Map.put(pic_ref(), "_key", "i2")]},
      {"box", %{"type" => "composite", "fields" => box_fields()}, box()},
      {"rows", list.(%{"type" => "composite", "fields" => row_fields()}, %{"ordered" => true}),
       [row("a", "One"), row("b", "Two"), row("c", "Three")]},
      {"rows_same_key", list.(%{"type" => "composite", "fields" => row_fields()}, %{}),
       [row("a", "One"), row("a", "Two")]},
      {"rows_no_key", list.(%{"type" => "composite", "fields" => row_fields()}, %{}),
       [Map.delete(row("a", "One"), "_key"), Map.delete(row("b", "Two"), "_key")]},
      {"sections",
       %{
         "type" => "arrayOf",
         "of" => [
           %{"name" => "cta", "type" => "composite", "fields" => row_fields()},
           %{
             "name" => "quote",
             "type" => "composite",
             "fields" => [%{"name" => "q", "type" => "text"}]
           }
         ]
       },
       [
         Map.put(row("s1", "Call"), "_type", "cta"),
         %{"_type" => "quote", "_key" => "s2", "q" => "one\ntwo", "by" => nil},
         %{"_type" => "not_declared", "_key" => "s3", "any" => %{"x" => 1.0}}
       ]},
      {"loc", %{"type" => "localizedText", "languages" => ["nob", "eng"]},
       %{"nob" => "Hei\npå deg", "eng" => "Hi", "deu" => "Hallo", "_type" => "localeText"}},
      {"loc_rich",
       %{"type" => "localizedText", "languages" => ["nob", "eng"], "format" => "rich"},
       %{"nob" => "<p>Hei du</p>", "eng" => "<p>Hi <strong>you</strong></p>"}},
      {"intro", Map.delete(rich_languages("intro"), "name"), intro("Top")},
      {"code", %{"type" => "codelist", "codelistId" => "every:none", "version" => 1}, "A1"},
      {"code_kept", %{"type" => "codelist", "codelistId" => "every:none", "version" => 1}, 7},
      {"rt", %{"type" => "richText"}, text("Top")},
      {"body", %{"type" => "richText"}, text("Body")},
      {"canvas", %{"type" => "richText", "editor" => "blocks"}, canvas()},
      {"secret", %{"type" => "string", "encrypted" => true}, "sealed words"},
      {"locked", %{"type" => "string", "readOnly" => true}, "locked\nwords "},
      {"locked_box",
       %{
         "type" => "composite",
         "readOnly" => true,
         "fields" => [%{"name" => "s", "type" => "string"}]
       }, %{"s" => "x", "more" => nil}},
      {"unseen", %{"type" => "composite", "hidden" => true, "fields" => box_fields()}, box()},
      {"when_on",
       %{
         "type" => "string",
         "visibleWhen" => %{"field" => "flag", "operator" => "eq", "value" => true}
       }, "shown while the flag is on "},
      {"when_off",
       %{
         "type" => "composite",
         "fields" => [%{"name" => "s", "type" => "string"}],
         "visibleWhen" => %{"field" => "flag", "operator" => "eq", "value" => false}
       }, %{"s" => "shown while it is off", "n" => 1.0}},
      {"old_array", %{"type" => "array", "of" => [%{"type" => "string"}]}, ["a", 1.0, nil]},
      {"old_object", %{"type" => "object", "fields" => [%{"name" => "k", "type" => "string"}]},
       %{"k" => "v", "more" => 1.0}},
      {"raw", %{"type" => "source"}, "<x>\n  <y/>\n</x>"},
      # Shapes Studio rewrites on the next save, by the owner's rulings #42 to
      # #44 (`rewritten/0`).
      {"old_ref", %{"type" => "reference", "to" => [%{"type" => "every_target"}]},
       "every-target-1"},
      {"old_slug", %{"type" => "slug"}, "old-slug"},
      {"old_html", %{"type" => "richText"}, "<p>Hi <strong>there</strong></p>"}
    ]
  end

  defp canvas do
    %{
      "blocks" => [
        %{
          "id" => "c1",
          "type" => "paragraph",
          "content" => [%{"type" => "text", "value" => "Canvas words"}]
        },
        %{
          "id" => "c2",
          "type" => "table",
          "headers" => ["A", "B"],
          "rows" => [["1", "2"], ["", "æ"]],
          "remark" => "kept"
        }
      ],
      "html" => "<p>Canvas words</p>"
    }
  end

  @doc """
  The same document without the values Publish refuses by a rule (a word in a
  number field, an empty row, a type or a code the schema does not have).
  """
  def publishable do
    content()
    |> Map.drop(["num_text", "code_kept"])
    |> Map.merge(%{"words" => ["a", "a", @odd], "words_mixed" => ["a", 3, %{"o" => 1}, "b"]})
    |> Map.update!("sections", &Enum.take(&1, 2))
  end

  @doc "Keys no field declares."
  def undeclared,
    do: %{"legacy_thing" => %{"list" => [1.0, nil, ""], "text" => " x "}, "legacy_null" => nil}

  def title, do: "Every field — æøå"

  @doc "The schema's field list."
  def schema_fields do
    [
      %{"name" => "title", "title" => "Title", "type" => "string"}
      | for({name, decl, _} <- fields(), do: Map.merge(decl, %{"name" => name, "title" => name}))
    ]
  end

  @doc "The document's content as it is sent to the API."
  def content,
    do: Map.merge(for({name, _, value} <- fields(), into: %{}, do: {name, value}), undeclared())

  @doc "What a Studio save writes for the three old shapes, touched or not."
  def rewritten do
    %{
      "old_ref" => %{"_ref" => "every-target-1", "_type" => "reference"},
      "old_slug" => %{"_type" => "slug", "current" => "old-slug"},
      "old_html" => Barkpark.Content.PortableText.from_html("<p>Hi <strong>there</strong></p>")
    }
  end

  # ── the edits ─────────────────────────────────────────────────────────────

  @doc "The edits in three parts, a document for each: one field, lists, objects and rows."
  def parts, do: [:fields, :lists, :objects]

  def edits(part), do: Enum.filter(edits(), &(part(&1) == part))

  defp part(%{path: [root | _]}) when root in ~w(box rows rows_same_key rows_no_key sections),
    do: :objects

  defp part(%{path: [root | _]})
       when root in ~w(words words_mixed words_break numbers checks checks_number refs pics tags loc
                       loc_rich intro rt body),
       do: :lists

  defp part(_edit), do: :fields

  @doc """
  Every single edit, in the order it is made. `:only` is `:desk` or `:classic`
  for an edit one of the two views has no control for.
  """
  def edits do
    text = text("Row")

    [
      type("probe", ["probe"], "probe"),
      type("str", ["str"], @odd),
      type("txt", ["txt"], "Line one\nline two\n\n  indented\n"),
      type("txt_long", ["txt_long"], @long),
      fill("str_number", ["str_number"], "43", "43"),
      fill("num", ["num"], "7", 7),
      fill("num_zero", ["num_zero"], "0.5", 0.5),
      fill("num_big", ["num_big"], "123456789012345678902", 123_456_789_012_345_678_902),
      fill("whole", ["whole"], "4", 4),
      fill("part", ["part"], "2.75", 2.75),
      check("flag_false", ["flag_false"], true),
      check("flag", ["flag"], false),
      type("when_off.s", ["when_off", "s"], "shown while it is off"),
      check("flag", ["flag"], true, "flag, on again"),
      type("when_on", ["when_on"], "shown while the flag is on "),
      select("sel", ["sel"], "b", "b"),
      select("sel_number", ["sel_number"], "3", 3),
      radio("sel_radio", ["sel_radio"], "b"),
      select("sel_gone", ["sel_gone"], "a", "a"),
      day("day", ["day"], "2026-02-03"),
      moment("moment", ["moment"], "2026-03-04T04:06:00.000Z"),
      type("slug", ["slug", "current"], "every-field", "doc[slug]"),
      type("link", ["link"], "https://x.example/a?b=c&d=e#f"),
      type("mail", ["mail"], "a@x.example"),
      color("tint", ["tint"], "#00ff00"),
      alt("pic", ["pic", "alt"]),
      alt("pic_ref", ["pic_ref", "alt"]),
      reference("ref", ["ref", "_ref"]),
      type("words[0]", ["words", 0], "a"),
      press("words", "add_row", nil, &(&1 ++ [""])),
      press("words", "remove_row", 1, &List.delete_at(&1, 1)),
      type("words_mixed[0]", ["words_mixed", 0], "a"),
      type("words_break[1]", ["words_break", 1], "b"),
      fill("numbers[0]", ["numbers", 0], "7", 7),
      tick("checks", ["checks"], "b", ["a", "b", "c"]),
      tick("checks_number", ["checks_number"], "2", [1, 2, 3]),
      press("refs", "remove_row", 1, &List.delete_at(&1, 1)),
      alt("pics[0]", ["pics", 0, "alt"], :classic),
      type("box.s", ["box", "s"], @odd),
      type("box.t", ["box", "t"], "one\n\n  two\n"),
      fill("box.n", ["box", "n"], "7", 7),
      fill("box.whole", ["box", "whole"], "4", 4),
      check("box.on", ["box", "on"], true),
      select("box.pick", ["box", "pick"], "3", 3),
      day("box.day", ["box", "day"], "2026-02-03"),
      type("box.link", ["box", "link"], "https://x.example/?a=1&b=2"),
      alt("box.pic", ["box", "pic", "alt"]),
      reference("box.ref", ["box", "ref", "_ref"]),
      rich("box.rt", ["box", "rt"], "say", text("Box")),
      type("box.words[1]", ["box", "words", 1], "a", "doc[box].words[1]"),
      type("box.loc.nob", ["box", "loc", "nob"], "Hei"),
      words_in("box.intro.nob", ["box", "intro", "nob"], "Ingress", "<p>IngressXX Box</p>"),
      type("box.inner.k", ["box", "inner", "k"], "v"),
      type("box.inner.deep.d", ["box", "inner", "deep", "d"], "x"),
      type("rows[1].title", ["rows", 1, "title"], "Two"),
      fill("rows[1].n", ["rows", 1, "n"], "7", 7),
      check("rows[0].on", ["rows", 0, "on"], true),
      select("rows[1].pick", ["rows", 1, "pick"], "a", "a"),
      rich("rows[1].rt", ["rows", 1, "rt"], "say", text),
      type("rows[1].words[0]", ["rows", 1, "words", 0], "x", "doc[rows][1].words[0]"),
      words_in("rows[1].intro.eng", ["rows", 1, "intro", "eng"], "Intro", "<p>IntroXX Two</p>"),
      press("rows", "remove_row", 0, &List.delete_at(&1, 0)),
      type("rows_same_key[1].title", ["rows_same_key", 1, "title"], "Two"),
      type("rows_no_key[1].title", ["rows_no_key", 1, "title"], "Two"),
      rich("rows_no_key[0].rt", ["rows_no_key", 0, "rt"], "say", text),
      type("sections[0].title", ["sections", 0, "title"], "Call"),
      type("sections[1].q", ["sections", 1, "q"], "one\ntwo"),
      press("sections", "move_down", 0, fn [a, b, c] -> [b, a, c] end),
      type("loc.nob", ["loc", "nob"], "Hei\npå deg"),
      type("loc.eng", ["loc", "eng"], "Hi"),
      words_in("loc_rich.nob", ["loc_rich", "nob"], "du", "<p>Hei duXX</p>"),
      words_in("intro.nob", ["intro", "nob"], "Ingress", "<p>IngressXX Top</p>"),
      rich("rt", ["rt"], "say", text("Top")),
      rich("body", ["body"], "say", text("Body")),
      tag("tags", ["tags"], "new", ["b", "a", "new"])
    ]
    |> Enum.map(&Map.put_new(&1, :only, nil))
  end

  # "box.s" is `doc[box].s`, "rows[1].title" is `doc[rows][1].title`.
  defp input(what) do
    [_, root, rest] = Regex.run(~r/^([a-z_]+)(.*)$/, what)
    "doc[#{root}]#{rest}"
  end

  defp edit(what, path, value, act, name \\ nil) do
    name = name || input(what)
    %{what: what, path: path, value: value, act: Map.put(act, :name, name)}
  end

  # Types XX at the end of what the field holds.
  defp type(what, path, was, name \\ nil),
    do: edit(what, path, was <> "XX", %{do: "type", text: "XX"}, name)

  defp fill(what, path, text, value), do: edit(what, path, value, %{do: "fill", text: text})

  defp check(what, path, on, label \\ nil),
    do: %{edit(what, path, on, %{do: "check", on: on}) | what: label || what}

  defp select(what, path, text, value), do: edit(what, path, value, %{do: "select", text: text})
  defp radio(what, path, value), do: edit(what, path, value, %{do: "radio", text: value})
  defp day(what, path, value), do: edit(what, path, value, %{do: "fill", text: value})
  defp color(what, path, value), do: edit(what, path, value, %{do: "color", text: value})
  defp tick(what, path, text, value), do: edit(what, path, value, %{do: "tick", text: text})

  # The wall time the browser is given, in Oslo, an hour ahead of UTC in March.
  defp moment(what, path, value),
    do: edit(what, path, value, %{do: "moment", text: "2026-03-04T05:06"})

  defp alt(what, path, only \\ nil),
    do: Map.put(edit(what, path, "Another alt", %{do: "alt", text: "Another alt"}), :only, only)

  defp reference(what, path),
    do: edit(what, path, "every-target-2", %{do: "reference", text: "Second target"})

  defp rich(what, path, find, blocks) do
    value = blocks && retyped(blocks, find, find <> "XX")
    edit(what, path, value, %{do: "rich", find: find, text: "XX"})
  end

  # A rich text of one language is stored as its HTML.
  defp words_in(what, path, find, html), do: %{rich(what, path, find, nil) | value: html}

  defp tag(what, path, text, value),
    do: Map.put(edit(what, path, value, %{do: "tag", text: text}), :only, :desk)

  # A button of an array: `value` is what the press makes of the list.
  defp press(field, action, index, change) do
    edit(
      "#{field}, #{action}",
      [field],
      change,
      %{do: "press", action: action, index: index},
      "doc[#{field}]"
    )
  end

  @doc "`content` after `edit`."
  def after_edit(content, %{path: path, value: change}) when is_function(change, 1),
    do: update_in(content, access(path), change)

  def after_edit(content, %{path: path, value: value}), do: put_in(content, access(path), value)

  @doc """
  What the store should hold after `edit` was made in a document that held
  `was`: the edit, and the three old shapes written anew.
  """
  def want(was, edit) do
    was |> Map.merge(rewritten()) |> after_edit(edit)
  rescue
    # An edit before this one lost the place of this one.
    _ -> was
  end

  defp access(path) do
    Enum.map(path, fn
      index when is_integer(index) -> Access.at(index)
      key -> key
    end)
  end

  # ── the comparison ────────────────────────────────────────────────────────

  @doc """
  What differs between two JSON values, as lines: the path, what was there and
  what is there now. `1` and `1.0` differ, and so do no key and null.
  """
  def differences(was, now), do: was |> diff(now, "") |> List.flatten()

  defp diff(same, now, _at) when same === now, do: []

  defp diff(%{} = was, %{} = now, at) do
    for key <- Enum.uniq(Map.keys(was) ++ Map.keys(now)) |> Enum.sort() do
      case {Map.fetch(was, key), Map.fetch(now, key)} do
        {{:ok, a}, {:ok, b}} -> diff(a, b, "#{at}.#{key}")
        {{:ok, a}, :error} -> ["#{at}.#{key}: #{short(a)} is gone"]
        {:error, {:ok, b}} -> ["#{at}.#{key}: #{short(b)} is new"]
      end
    end
  end

  defp diff(was, now, at) when is_list(was) and is_list(now) and length(was) == length(now) do
    [was, now]
    |> Enum.zip()
    |> Enum.with_index(fn {a, b}, i -> diff(a, b, "#{at}[#{i}]") end)
  end

  defp diff(was, now, at) when is_list(was) and is_list(now) do
    n = min(length(was), length(now))

    [
      "#{at}: #{length(was)} items became #{length(now)}"
      | diff(Enum.take(was, n), Enum.take(now, n), at)
    ]
  end

  defp diff(was, now, at), do: ["#{at}: #{short(was)} became #{short(now)}"]

  defp short(value) do
    text = Jason.encode!(value)
    if String.length(text) > 300, do: String.slice(text, 0, 300) <> "…", else: text
  end
end
