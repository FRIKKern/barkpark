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
          assert is_list(now["rt"]), "#{how}, row #{name}: #{inspect(now)}"
          says = if name == "N", do: :none, else: cell(keys, list, type)

          case says do
            :own -> assert now == was, "#{how}, row #{name}: #{inspect(now)}"
            :none -> assert whose(now["rt"]) == [], "#{how}, row #{name}: #{inspect(now)}"
          end

          # The words are the row's own in every cell.
          assert inspect(now["rt"]) =~ "words of #{name}"
        end
      end
    end
  end

  for writes <- [true, false] do
    @writes writes

    # Two rows with one key and a new order: none is known to be a stored row.
    test "no stored row, canonical writes: #{writes}: a text deeper in it is blocks too" do
      Application.put_env(:barkpark, :canonical_shape_writes, @writes)
      inner = %{"type" => "composite", "name" => "part", "fields" => [@rt]}
      parts = %{"name" => "parts", "type" => "arrayOf", "of" => inner}
      hero = %{"type" => "composite", "name" => "hero", "fields" => [inner, parts]}
      list = %{@list | "of" => hero}

      holds = fn value, key ->
        %{"_key" => key, "part" => %{"rt" => value}, "parts" => [%{"_key" => "p", "rt" => value}]}
      end

      stored =
        for {name, key} <- [{"A", "x"}, {"B", "x"}, {"C", "c"}], do: holds.(blocks(name), key)

      posted =
        for {{name, key}, i} <- Enum.with_index([{"C", "c"}, {"A", "x"}, {"B", "x"}]),
            into: %{} do
          {to_string(i), holds.(PortableText.to_html(blocks(name)), key)}
        end

      for how <- [:save, :form] do
        for {got, name} <- Enum.zip(read(how, posted, stored, list), ["C", "A", "B"]),
            text <- [got["part"]["rt"], hd(got["parts"])["rt"]] do
          assert is_list(text), "#{how}: #{inspect(text)}"
          assert whose(text) == []
          assert inspect(text) =~ "words of #{name}"
        end
      end
    end
  end

  # With the setting off a text can be HTML. One in no stored row stays so where
  # the list holds HTML, and where it is one of the stored texts itself.
  test "no stored row, canonical writes off: HTML that is stored stays HTML" do
    Application.put_env(:barkpark, :canonical_shape_writes, false)
    table = "<table><tr><td>Tea</td><td>30</td></tr></table>"
    text = &%{"_type" => "hero", "_key" => "x", "rt" => &1}

    for {stored, moved} <- [
          {[text.("<p>A</p>"), %{text.(table) | "_key" => "y"}, text.("")], [1, 0, 2]},
          {[text.(blocks("A")), text.(table), %{text.("") | "_key" => "y"}], [2, 1, 0]}
        ],
        how <- [:save, :form] do
      rows = Enum.map(moved, &Enum.at(stored, &1))

      posted =
        for {row, i} <- Enum.with_index(rows), into: %{} do
          html = if is_list(row["rt"]), do: PortableText.to_html(row["rt"]), else: row["rt"]
          {to_string(i), %{row | "rt" => html}}
        end

      got = read(how, posted, stored, @list)

      for {was, now} <- Enum.zip(rows, got),
          is_binary(was["rt"]),
          do: assert(now["rt"] == was["rt"], to_string(how))

      for {was, now} <- Enum.zip(rows, got), is_list(was["rt"]), do: assert(is_list(now["rt"]))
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
