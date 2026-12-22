defmodule Barkpark.Content.FormsRowMatchTest do
  @moduledoc """
  task-80969198796a51dd: whose blocks a row's rich text is read against, in
  the save (`Forms.object_from_form/3`, the rule the document save uses) and in
  the form (`Forms.with_seen_blocks/4`). The editor's HTML only names a custom
  block or an inline object by its `_key`, and rows can hold the same keys: read
  against another row, a row takes that row's picture. Its own, or none.
  """
  use ExUnit.Case, async: true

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
    member = %{"type" => "composite", "name" => "o", "fields" => [list]}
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

  for keys <- [:all, :none, :some, :doubled, :empty],
      list <- [:same, :shorter, :longer, :reordered],
      type <- [:same, :changed],
      {keys, list, type} not in [{:none, :reordered, :same}, {:empty, :reordered, :same}] do
    @cell {keys, list, type}

    test "keys: #{keys}, list: #{list}, _type: #{type}" do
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
            :own -> assert now == was, "#{how}, row #{name}: #{inspect(now)}"
            :none -> assert whose(now["rt"]) == [], "#{how}, row #{name}: #{inspect(now)}"
          end

          # The words are the row's own in every cell.
          assert inspect(now["rt"]) =~ "words of #{name}"
        end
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

  # `body` and `blocks` name a region only at the top of a document.
  test "a rich text named body or blocks in a row is blocks, in the save and in the form" do
    for name <- ["body", "blocks"] do
      field = %{"type" => "richText", "name" => name}
      list = %{@list | "of" => %{"type" => "composite", "name" => "hero", "fields" => [field]}}
      stored = [%{"_type" => "hero", "_key" => "a", name => blocks("A")}]

      for how <- [:save, :form] do
        assert read(how, posted(stored, name), stored, list) == stored, "#{how} #{name}"
        # The first words of an empty one.
        empty = [%{"_type" => "hero", "_key" => "a", name => []}]
        rows = %{"0" => %{"_type" => "hero", "_key" => "a", name => "<p>new</p>"}}
        assert [%{^name => [%{"_type" => "block"}]}] = read(how, rows, empty, list)
      end
    end
  end

  # Only a custom block taken out, nothing else changed. In a text named `body`
  # that is stored, as before. NOT WANTED, what happens today, and before: in any
  # other the block stays (task-b053fb1c828b5f2c).
  test "a post that only takes a custom block out of a text in an object" do
    for {name, left} <- [{"body", []}, {"blocks", []}, {"rt", ["A"]}] do
      field = %{"type" => "richText", "name" => name}
      member = %{"type" => "composite", "name" => "hero", "fields" => [field]}
      [pic, words] = blocks("A")
      stored = %{"_type" => "hero", name => [pic, words]}
      posted = %{stored | name => PortableText.to_html([words])}

      now = Forms.object_from_form(member, posted, stored)[name]
      assert for(%{"_type" => "pic", "caption" => c} <- now, do: c) == left, name
      assert List.last(now) == words, name
    end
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
