defmodule Barkpark.Content.FormsRowMatchTest do
  @moduledoc """
  task-80969198796a51dd: whose blocks a row's rich text is read against, in
  the save (`Forms.object_from_form/3`, the rule the document save uses) and in
  the form (`Forms.with_seen_blocks/4`). The editor's HTML only names a custom
  block or an inline object by its `_key`, and rows can hold the same keys: read
  against another row, a row takes that row's picture. Its own, or none.
  """
  use ExUnit.Case, async: false

  alias Barkpark.Content.CanonicalShapes
  alias Barkpark.Content.Forms
  alias Barkpark.Content.PortableText

  @rt %{"type" => "richText", "name" => "rt"}
  @list %{
    "name" => "items",
    "type" => "arrayOf",
    "of" => [
      %{"type" => "composite", "name" => "hero", "fields" => [@rt]},
      %{"type" => "composite", "name" => "cta", "fields" => [@rt]}
    ]
  }

  setup do
    before = Application.get_env(:barkpark, :canonical_shape_writes)
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, before) end)
  end

  # The same block keys in every row; what they hold names the row.
  defp blocks(name) do
    span = %{"_type" => "span", "_key" => "s", "text" => "words of #{name} ", "marks" => []}
    chip = %{"_type" => "chip", "_key" => "o1", "label" => name}

    [
      %{"_type" => "pic", "_key" => "p1", "caption" => name},
      %{
        "_type" => "block",
        "_key" => "k1",
        "style" => "normal",
        "markDefs" => [],
        "children" => [span, chip]
      }
    ]
  end

  defp row(name, key, type \\ "hero") do
    row = %{"_type" => type, "rt" => blocks(name)}
    if key, do: Map.put(row, "_key", key), else: row
  end

  defp posted(rows, field \\ "rt") do
    for {row, i} <- Enum.with_index(rows), into: %{} do
      {to_string(i), Map.update!(row, field, &PortableText.to_html/1)}
    end
  end

  defp read(:save, rows, stored, list) do
    # The document save reads the schema by the setting, as here.
    member = %{"type" => "composite", "name" => "o", "fields" => [list]}
    [member] = CanonicalShapes.for_type(%{fields: [member]}, "t").fields
    Forms.object_from_form(member, %{"items" => rows}, %{"items" => stored})["items"]
  end

  defp read(:form, rows, stored, list) do
    schema = %{name: "t", fields: [list]}
    raw = %{"items" => rows}
    coerced = Forms.coerce_params(raw, schema)
    Forms.with_seen_blocks(coerced, raw, %{"items" => stored}, schema)["items"]
  end

  # Whose picture and chip the text holds.
  defp whose(blocks) do
    pics = for %{"_type" => "pic", "caption" => name} <- blocks, do: name

    chips =
      for b <- blocks, %{"_type" => "chip", "label" => name} <- b["children"] || [], do: name

    Enum.uniq(pics ++ chips)
  end

  @keys %{
    all: ["a", "b", "c"],
    none: [nil, nil, nil],
    some: ["a", nil, "c"],
    doubled: ["x", "x", "c"],
    empty: ["", "", ""]
  }
  # The rows the post holds, by their place in the stored list; 3 is a new one.
  @lists %{
    same: [0, 1, 2],
    shorter: [1, 2],
    longer: [0, 1, 2, 3],
    reordered: [2, 0, 1]
  }

  # What each cell says. Where the keys cannot show a move, a row is read by its
  # place: the two last tests of the lists say what that gives today.
  defp cell(:all, _list, :same), do: :own
  defp cell(_keys, :same, :same), do: :own
  defp cell(_keys, _list, _type), do: :none

  # Barkpark ships with the setting off; the tests have it on.
  for writes <- [true, false],
      keys <- [:all, :none, :some, :doubled, :empty],
      list <- [:same, :shorter, :longer, :reordered],
      type <- [:same, :changed],
      {keys, list, type} not in [{:none, :reordered, :same}, {:empty, :reordered, :same}] do
    @cell {keys, list, type}
    @writes writes

    test "keys: #{keys}, list: #{list}, _type: #{type}, canonical writes: #{writes}" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      {keys, list, type} = @cell
      names = ["A", "B", "C"]
      stored = Enum.zip_with(names, @keys[keys], &row(&1, &2))

      new = row("N", if(keys in [:none, :empty], do: hd(@keys[keys]), else: "n"))
      rows = Enum.map(@lists[list], &Enum.at(stored ++ [new], &1))
      rows = if type == :changed, do: Enum.map(rows, &%{&1 | "_type" => "cta"}), else: rows

      for how <- [:save, :form] do
        got = read(how, posted(rows), stored, @list)
        assert length(got) == length(rows)

        for {was, now} <- Enum.zip(rows, got) do
          [%{"caption" => name} | _] = was["rt"]
          says = if name == "N", do: :none, else: cell(keys, list, type)

          case says do
            :own ->
              assert now == was, "#{how}, row #{name}: #{inspect(now)}"

            # Its boxes name blocks no one can find for it: with the setting off
            # the HTML posted stays, so nothing of it is lost.
            :none when @writes ->
              assert whose(now["rt"]) == [], "#{how}, row #{name}: #{inspect(now)}"

            :none ->
              assert now["rt"] == PortableText.to_html(was["rt"]), "#{how}, row #{name}"
          end

          # The words are the row's own in every cell.
          assert inspect(now["rt"]) =~ "words of #{name}"
        end
      end
    end
  end

  # ── A row that is no stored row, in a list that holds blocks ─────────────

  @table "<table><tr><td>Tea</td><td>30</td></tr></table>"

  # HTML the reader has no blocks for, or not for all of it.
  @more_than_blocks [
    table: @table,
    a_table_after_words: "<p>Menu</p>" <> @table,
    embed: ~s(<iframe src="https://video.example/1"></iframe>),
    words_and_an_embed: ~s(<p>See</p><iframe src="https://video.example/1"></iframe>),
    picture: ~s(<p><img src="/cat.png" alt="A cat"></p>),
    a_picture_between_words: ~s(<p>Before <img src="/cat.png"> after</p>),
    figure: "<figure><p>Cat</p><figcaption>A cat</figcaption></figure>",
    a_tag_no_one_knows: "<p>Take <x-dose>two</x-dose></p>",
    a_class: ~s(<p class="lead">First</p>),
    a_line: "<p>One</p><hr><p>Two</p>",
    a_lost_block: ~s(<div data-pt-block="p9" data-pt-type="pic">Pic</div><p>Words</p>),
    a_lost_object:
      ~s(<p>say <span data-pt-object="{&quot;_type&quot;:&quot;chip&quot;,&quot;_key&quot;:&quot;o9&quot;}">Chip</span></p>),
    # A link's definition is not in the HTML, only its address. The second is
    # named as the reader names a new one.
    a_lost_definition: ~s(<p><a href="https://x.example" data-pt-def="m1">Book</a></p>),
    a_lost_definition_named_as_a_new_one:
      ~s(<p><a href="https://x.example" data-pt-def="b0m0">Book</a></p>),
    a_link: ~s(<p>See <a href="https://x.example/?a=1&amp;b=2">it</a></p>),
    spaces_in_code: "<p><code> a </code></p>",
    a_space_between_paragraphs: "<p>A</p>&nbsp;<p>B</p>",
    a_space_at_the_end: "<p>Hello </p>",
    as_chrome_writes_it: ~s(<p>He said "no" &nbsp;twice</p>),
    an_empty_paragraph: "<p>One</p><p><br></p><p>Two</p>"
  ]

  @blocks_hold_it [
    words: "<p>New words</p>",
    marks: "<h2>A</h2><p>b <strong>c</strong> <em>d</em></p><blockquote>e</blockquote>",
    lists: "<ul><li>One<ol><li>Two</li></ol></li><li>Three</li></ul>",
    a_line_break: "<p>One<br>two &amp; three</p>",
    quotes_as_drawn: "<p>He said &quot;no&quot;, that's it</p>"
  ]

  @no_words [
              "<p><br /></p>",
              "<div><br></div>",
              "<p> </p>",
              "<p><br></p>",
              "<p></p>",
              "<p>&nbsp;</p>",
              "<h2><br></h2>",
              "<br>"
            ] ++
              ["<ul><li><br></li></ul>", "<p><strong><br></strong></p><p><br></p>"]

  defp text(value, key, type \\ "hero"), do: %{"_type" => type, "_key" => key, "rt" => value}
  defp words(name), do: PortableText.from_html("<p>Words of #{name}</p>")

  # What the page posts for a value: its blocks drawn, or the HTML itself.
  defp html(value) when is_list(value), do: PortableText.to_html(value)
  defp html(value), do: value

  defp as_posted(rows, field \\ "rt") do
    for {row, i} <- Enum.with_index(rows),
        into: %{},
        do: {to_string(i), Map.update!(row, field, &html/1)}
  end

  # The rows saved, and the page's next save of them, which changes nothing: by
  # what the form holds, and by what the store does. Both times the form and the
  # store hold the same.
  defp saved_twice(rows, stored, list \\ @list) do
    once = read(:save, as_posted(rows), stored, list)
    form = read(:form, as_posted(rows), stored, list)
    assert Enum.map(form, & &1["rt"]) === Enum.map(once, & &1["rt"])

    assert read(:save, as_posted(form), once, list) === once
    assert read(:form, as_posted(form), once, list) === once
    once
  end

  # Each way a row can match none, as {stored, posted, the place of the row}.
  defp ways(html) do
    [a, b, c] = for name <- ["A", "B", "C"], do: words(name)
    keyed = [text(a, "a"), text(b, "b")]
    doubled = [text(a, "x"), text(b, "x"), text(c, "c")]

    [
      new: {keyed, keyed ++ [text(html, "n")], 2},
      pasted: {keyed, [text(html, "n") | keyed], 0},
      edited: {doubled, [text(c, "c"), text(html, "x"), text(b, "x")], 1},
      moved: {doubled, [text(b, "x"), text(html, "c"), text(a, "x")], 1}
    ]
  end

  for writes <- [true, false] do
    @writes writes

    for {what, html} <- @more_than_blocks do
      @html html

      test "canonical writes #{writes}, no stored row: #{what} is left as it was before" do
        Application.put_env(:barkpark, :canonical_shape_writes, @writes)
        # With the setting on every text becomes blocks (owner ruling #44).
        left = if @writes, do: PortableText.from_html(@html), else: @html

        for {way, {stored, rows, at}} <- ways(@html) do
          for how <- [:save, :form],
              do:
                assert(
                  Enum.at(read(how, as_posted(rows), stored, @list), at)["rt"] === left,
                  to_string(way)
                )

          unless left == [], do: saved_twice(rows, stored)
        end
      end
    end

    for {what, html} <- @blocks_hold_it do
      @html html

      test "canonical writes #{writes}, no stored row: #{what} become blocks" do
        Application.put_env(:barkpark, :canonical_shape_writes, @writes)

        for {way, {stored, rows, at}} <- ways(@html) do
          now = saved_twice(rows, stored)
          assert Enum.at(now, at)["rt"] === PortableText.from_html(@html), to_string(way)
        end
      end
    end

    test "canonical writes #{writes}, no stored row: a text with no words is left as it was before" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)

      for html <- @no_words, {way, {stored, rows, at}} <- ways(html) do
        left = if @writes, do: [], else: html
        posted = as_posted(rows)
        now = read(:save, posted, stored, @list)
        assert Enum.at(now, at)["rt"] === left, "#{way}: #{html}"
        assert Enum.at(read(:form, posted, stored, @list), at)["rt"] === left

        # The editor on the page is not drawn again: it posts the same once more.
        assert read(:save, posted, now, @list) === now
        assert read(:form, posted, now, @list) === now
      end
    end

    # Where an empty text is stored, and another row is changed beside it.
    test "canonical writes #{writes}: save and form agree on an emptied text beside an edit" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      stored = [text(words("A"), "a"), text("", "n")]
      posted = %{"0" => text("<p>A, edited</p>", "a"), "1" => text("<p><br></p>", "n")}
      [_, saved] = read(:save, posted, stored, @list)
      [_, form] = read(:form, posted, stored, @list)
      assert saved["rt"] === form["rt"]
    end

    test "canonical writes #{writes}, no stored row: a text deeper in it, by the same rule" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      inner = %{"type" => "composite", "name" => "part", "fields" => [@rt]}
      parts = %{"name" => "parts", "type" => "arrayOf", "of" => inner}

      list = %{
        @list
        | "of" => %{"type" => "composite", "name" => "hero", "fields" => [inner, parts]}
      }

      holds =
        &%{"_key" => &2, "part" => %{"rt" => &1}, "parts" => [%{"_key" => "p", "rt" => &1}]}

      stored = [holds.(words("A"), "a")]

      for {html, now} <- [
            {"<p>New</p>", PortableText.from_html("<p>New</p>")},
            {"<p><br></p>", if(@writes, do: [], else: "<p><br></p>")},
            {@table, if(@writes, do: PortableText.from_html(@table), else: @table)}
          ],
          how <- [:save, :form] do
        posted = %{"0" => holds.(html(words("A")), "a"), "1" => holds.(html, "n")}
        assert [_, row] = read(how, posted, stored, list)
        assert {row["part"]["rt"], hd(row["parts"])["rt"]} === {now, now}, "#{how}: #{html}"
      end
    end

    # A legacy `body` is HTML in the form, so the save leaves it as the form has it.
    test "canonical writes #{writes}, no stored row: a legacy body stays the HTML posted" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      body = %{"type" => "richText", "name" => "body"}
      list = %{@list | "of" => %{"type" => "composite", "name" => "hero", "fields" => [body]}}
      row = &%{"_key" => &2, "body" => &1}
      stored = [row.(words("A"), "a")]
      rows = [row.("<p>New</p>", "n") | stored]

      for how <- [:save, :form],
          do:
            assert(hd(read(how, as_posted(rows, "body"), stored, list))["body"] === "<p>New</p>")

      once = read(:save, as_posted(rows, "body"), stored, list)
      assert read(:save, as_posted(once, "body"), once, list) === once
    end
  end

  describe "canonical writes off, no stored row" do
    setup do
      Application.put_env(:barkpark, :canonical_shape_writes, false)
    end

    test "only the rows of its own _type say what the list holds" do
      stored = [text(words("A"), "a", "hero"), text("<p>B</p>", "b", "cta")]

      assert [hero, cta | _] =
               saved_twice(
                 [text("<p>N</p>", "n", "hero"), text("<p>N</p>", "m", "cta") | stored],
                 stored
               )

      assert hero["rt"] === PortableText.from_html("<p>N</p>")
      assert cta["rt"] === "<p>N</p>"
    end

    test "a mixed list: HTML that is stored stays HTML wherever its row goes" do
      stored = [text(words("A"), "x"), text(@table, "x"), text("<p>B</p>", "y"), text("", "z")]
      rows = Enum.reverse(stored)
      assert Enum.map(saved_twice(rows, stored), & &1["rt"]) === Enum.map(rows, & &1["rt"])
    end

    test "a list that holds no blocks stays HTML" do
      stored = [text("<p>A</p>", "a"), text("", "b")]
      rows = [text("<p>N</p>", "n") | stored]
      assert saved_twice(rows, stored) === rows
    end

    # The save holds the document's lock: a text is read once, and one stored
    # empty not at all.
    test "nothing but the reader's own work is added" do
      long = String.duplicate("<p>Some words with <strong>bold</strong> in it.</p>", 5_000)
      empty = [text(words("A"), "a"), text("", "n")]

      for html <- [long, String.duplicate(" ", 50_000)] do
        posted = %{"0" => text(html(words("A")), "a"), "1" => text(html, "n")}
        assert work(fn -> read(:save, posted, empty, @list) end) < 100_000
      end

      html = "<p>" <> String.duplicate("<a ", 5_000) <> "hi</p>"
      stored = [text(words("A"), "a")]
      posted = %{"0" => text(html(words("A")), "a"), "1" => text(html, "n")}

      {read, saved} =
        {time(fn -> PortableText.from_html(html) end),
         time(fn -> read(:save, posted, stored, @list) end)}

      assert saved < 20 * read + 20_000, "#{saved} µs, the reader alone #{read}"
    end

    defp work(fun) do
      {:reductions, before} = Process.info(self(), :reductions)
      fun.()
      {:reductions, now} = Process.info(self(), :reductions)
      now - before
    end

    defp time(fun), do: Enum.min(for _ <- 1..3, do: fun |> :timer.tc() |> elem(0))

    test "a plugin's own type is left as it was" do
      before = MapSet.to_list(CanonicalShapes.exempt_types())
      on_exit(fn -> CanonicalShapes.publish_exempt_types(before) end)
      CanonicalShapes.publish_exempt_types(["t" | before])

      for writes <- [true, false] do
        Application.put_env(:barkpark, :canonical_shape_writes, writes)
        stored = [text(words("A"), "a")]
        assert [%{"rt" => "<p>N</p>"}, _] = saved_twice([text("<p>N</p>", "n") | stored], stored)
      end
    end
  end

  test "a post that names no _type, for a list of one member, has not changed it" do
    list = %{@list | "of" => %{"type" => "composite", "name" => "hero", "fields" => [@rt]}}
    stored = [row("A", "a"), row("B", "b")]
    rows = stored |> posted() |> Map.new(fn {i, row} -> {i, Map.delete(row, "_type")} end)

    assert read(:save, rows, stored, list) == stored
    assert Enum.map(read(:form, rows, stored, list), & &1["rt"]) == Enum.map(stored, & &1["rt"])
  end

  # NOT WANTED, what happens today, and before: two rows changed places and
  # nothing in the post says so. Each is read against the row that was there.
  for {what, keys} <- [{"without keys", [nil, nil]}, {"with one key", ["x", "x"]}] do
    @two keys

    test "a known limit: two rows #{what} that changed places are read by place" do
      stored = Enum.zip_with(["A", "B"], @two, &row(&1, &2))

      for how <- [:save, :form] do
        got = read(how, posted(Enum.reverse(stored)), stored, @list)
        assert Enum.map(got, &whose(&1["rt"])) == [["A"], ["B"]], to_string(how)
      end
    end
  end

  # One change each in the HTML the editor drew.
  @edits [
    {"nothing", "", ""},
    {"a word", "last", "last word"},
    {"a custom block taken out", ~r{<div data-pt-block="p1".*?</div>}, ""},
    {"an inline object taken out", ~r{<span data-pt-object=.*?</span>}, ""},
    {"a mark taken off", ~r{</?strong>(?= ?marked|</p>|<)}, ""},
    {"an annotation taken off", ~r{<span data-pt-def="m1">(.*?)</span>}, "\\1"},
    {"a link taken off", ~r{<a [^>]*>(.*?)</a>}, "\\1"},
    {"another link address", "old.example", "new.example"},
    {"a link to a document", "https://old.example", "#internal:doc-42"},
    {"another style", ~r{<p>last</p>}, "<h2>last</h2>"},
    {"a list", ~r{<p>last</p>}, "<ul><li>last</li></ul>"},
    {"two blocks swapped", ~r{(<p>A .*?</p>)(<p>last</p>)}, "\\2\\1"},
    {"a new paragraph", ~r{$}, "<p>new</p>"},
    {"all of it cleared", ~r{^.*$}s, ""}
  ]

  # NOT COVERED: a rich text named `body` or `blocks`, with no declared format,
  # inside an object or a row. It is as it was: the save compares it as HTML and
  # reads a `body` against its stored blocks, a `blocks` is stored as the HTML
  # posted, and the form takes the HTML.
  describe "a rich text named body or blocks in an object or a row, as before" do
    setup do
      span = &%{"_type" => "span", "_key" => &1, "text" => &2, "marks" => &3}
      text = &Map.merge(%{"_type" => "block", "_key" => &1, "style" => "normal"}, &2)

      {:ok,
       stored: [
         %{"_type" => "pic", "_key" => "p1", "caption" => "Pic"},
         text.("k1", %{
           "markDefs" => [%{"_type" => "note", "_key" => "m1", "text" => "n"}],
           "children" => [
             span.("a", "say ", []),
             %{"_type" => "chip", "_key" => "o1", "label" => "Chip"},
             span.("b", " noted", ["m1"]),
             span.("c", " marked", ["strong"])
           ]
         }),
         text.("k2", %{
           "markDefs" => [%{"_type" => "link", "_key" => "m2", "href" => "https://old.example"}],
           "children" => [span.("a", "A ", []), span.("b", "link", ["m2"])]
         }),
         text.("k3", %{"markDefs" => [], "children" => [span.("a", "last", [])]})
       ]}
    end

    # The value in an object and in a keyed row, saved and in the form.
    defp both(field, html, stored) do
      name = field["name"]
      member = %{"type" => "composite", "name" => "hero", "fields" => [field]}
      list = %{@list | "of" => member}
      was = %{"_type" => "hero", "_key" => "a", name => stored}
      now = %{was | name => html}

      saved = [
        Forms.object_from_form(member, now, was),
        hd(read(:save, %{"0" => now}, [was], list))
      ]

      schema = %{name: "t", fields: [%{member | "name" => "o"}]}
      coerced = Forms.coerce_params(%{"o" => now}, schema)
      form = Forms.with_seen_blocks(coerced, %{"o" => now}, %{"o" => was}, schema)["o"]

      {Enum.map(saved, & &1[name]),
       Enum.map([form, hd(read(:form, %{"0" => now}, [was], list))], & &1[name])}
    end

    for {what, from, to} <- @edits, vocabulary <- [nil, %{"styles" => ["normal", "h2"]}] do
      @what what
      @from from
      @to to
      @vocabulary vocabulary

      test "#{what}, vocabulary: #{inspect(vocabulary)}", %{stored: stored} do
        drawn = PortableText.to_html(stored)
        html = if @what == "nothing", do: drawn, else: String.replace(drawn, @from, @to)
        assert @what == "nothing" or html != drawn, "the edit changed nothing: #{drawn}"

        for name <- ["body", "blocks"] do
          field = %{"type" => "richText", "name" => name}
          field = if @vocabulary, do: Map.put(field, "blocks", @vocabulary), else: field
          {saved, form} = both(field, html, stored)
          assert form == [html, html], name

          wanted =
            cond do
              name == "blocks" -> html
              html == drawn -> stored
              html == "" -> ""
              true -> PortableText.from_html(html, stored, field: field)
            end

          assert saved == [wanted, wanted], name
        end
      end
    end

    test "what it says of three of them in full", %{stored: [pic, k1, k2, k3] = stored} do
      body = %{"type" => "richText", "name" => "body"}
      drawn = PortableText.to_html(stored)

      assert {[[^k1, ^k2, ^k3], [^k1, ^k2, ^k3]], _} =
               both(body, PortableText.to_html([k1, k2, k3]), stored)

      {[saved, saved], _} =
        both(body, String.replace(drawn, "old.example", "new.example"), stored)

      assert [^pic, ^k1, %{"markDefs" => [%{"href" => "https://new.example"}]}, ^k3] = saved

      # An empty one that nobody touched stays, so another editor's words do too.
      assert {[[], []], _} = both(body, "", [])
      assert {["", ""], _} = both(%{body | "name" => "blocks"}, "", [])
    end
  end

  # NOT WANTED, what happens today, and before: only a custom block taken out,
  # nothing else changed, and the block stays (task-b053fb1c828b5f2c).
  test "a post that only takes a custom block out of a text in an object" do
    member = %{"type" => "composite", "name" => "hero", "fields" => [@rt]}
    [pic, words] = blocks("A")
    stored = %{"_type" => "hero", "rt" => [pic, words]}
    posted = %{stored | "rt" => PortableText.to_html([words])}
    assert Forms.object_from_form(member, posted, stored) == stored
  end

  # A stored object in a list of plain words is posted back as its JSON
  # (`ArrayField`'s kept row).
  test "a kept row in a list of words in an object is stored as it was, never as `_json`" do
    notes = %{"name" => "notes", "type" => "arrayOf", "of" => %{"type" => "string"}}
    member = %{"type" => "composite", "name" => "quote", "fields" => [notes, @rt]}
    kept = %{"_key" => "n1", "_type" => "old", "deep" => %{"n" => 1}}
    json = Jason.encode!(kept)
    stored = %{"_type" => "quote", "_key" => "q", "notes" => [kept, "a"], "rt" => blocks("A")}
    html = PortableText.to_html(blocks("A"))

    # As the page posts it, and as a dialog folds it into the stored row.
    for row <- [%{"_json" => json}, Map.put(kept, "_json", json)],
        {word, notes} <- [{"a", [kept, "a"]}, {"b", [kept, "b"]}] do
      posted = Map.merge(stored, %{"notes" => %{"0" => row, "1" => word}, "rt" => html})
      assert Forms.object_from_form(member, posted, stored) == %{stored | "notes" => notes}
      folded = %{posted | "notes" => [row, word]}
      assert Forms.object_from_form(member, folded, stored) == %{stored | "notes" => notes}
    end
  end
end
