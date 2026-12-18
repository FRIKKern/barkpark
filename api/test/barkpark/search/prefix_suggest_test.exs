defmodule Barkpark.Search.PrefixSuggestTest do
  @moduledoc """
  The pure half of `Barkpark.Search.PrefixSuggest` (task-80c016030f4a4657)
  and the SQL series text its index reads (migration 20261218120000).
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.Repo
  alias Barkpark.Search.PrefixSuggest

  describe "words/1" do
    test "splits on everything that is not a letter or a digit, lower case" do
      assert PrefixSuggest.words("Jo  NESBØ") == ["jo", "nesbø"]
      assert PrefixSuggest.words("\"harry hole\"") == ["harry", "hole"]
      assert PrefixSuggest.words("har_y%") == ["har", "y"]
      assert PrefixSuggest.words("type:book -krim*") == ["type", "book", "krim"]
    end

    test "is empty under two letters, for blank, punctuation and non-strings" do
      for q <- ["", "  ", "h", "%", "_", "%_%", "\"*-:", nil, 42, ["ha"]] do
        assert PrefixSuggest.words(q) == [], inspect(q)
      end

      assert PrefixSuggest.words("h jo") == ["h", "jo"]
    end

    test "needs one word of two letters or more, as the index folds it" do
      # Two one-letter words name no trigram the series index can narrow by.
      for q <- ["a b", "h j", "a b c d e f", "aa", "a-b", "Å Ø"] do
        assert PrefixSuggest.words(q) == [], inspect(q)
      end

      assert PrefixSuggest.words("a bc") == ["a", "bc"]
      assert PrefixSuggest.words("æ") == ["æ"]
    end

    test "keeps six words of the first 100 characters" do
      assert length(PrefixSuggest.words(String.duplicate("ab ", 50))) == 6

      assert PrefixSuggest.words(String.duplicate("a", 99) <> " zz") == [
               String.duplicate("a", 99)
             ]
    end
  end

  describe "folds" do
    test "sql_fold/1 is bp_fold/1 of the lower-cased text" do
      for text <- ["Jo Nesbø", "Ærlig Åse", "Kaare Øvre", "Gøteborg", "Café Noir", "BJØRN"] do
        %{rows: [[sql]]} = Repo.query!("SELECT bp_fold(lower($1))", [text])
        assert PrefixSuggest.sql_fold(text) == sql, text
      end
    end

    test "fold/1 also drops accents" do
      assert PrefixSuggest.fold("Café") == "cafe"
      assert PrefixSuggest.fold("NESBØ") == PrefixSuggest.fold("nesbo")
      assert PrefixSuggest.fold("Åse") == "ase"
    end
  end

  describe "parse_fields/1" do
    test "absent or blank is all three; a list keeps the canonical order" do
      assert PrefixSuggest.parse_fields(nil) == {:ok, ~w(title contributor series)}
      assert PrefixSuggest.parse_fields(" , ") == {:ok, ~w(title contributor series)}
      assert PrefixSuggest.parse_fields("series, title") == {:ok, ~w(title series)}
    end

    test "an unknown field or a non-string is an error naming it" do
      assert PrefixSuggest.parse_fields("title,isbn") == {:error, "isbn"}
      assert PrefixSuggest.parse_fields(["title"]) == {:error, ["title"]}
    end
  end

  describe "from_hits/5" do
    @docs [
      %{"_id" => "1", "_type" => "book", "title" => "Harry Hole", "Series" => "Harry Hole"},
      %{
        "_id" => "2",
        "_type" => "book",
        "displayName" => "Snømannen",
        "Authors" => [%{"PersonName" => "Jo Nesbø"}, "Harriet Hansen"],
        "Series" => %{"title" => "Harry Hole"}
      }
    ]

    defp schema(_type), do: nil

    test "every query word starts a word of the value; one suggestion per value" do
      result =
        PrefixSuggest.from_hits(@docs, ["harr"], ~w(title contributor series), &schema/1, 8)

      assert Enum.map(result, &{&1.field, &1.text, &1.id}) == [
               {"title", "Harry Hole", "1"},
               {"contributor", "Harriet Hansen", "2"},
               {"series", "Harry Hole", "1"}
             ]

      assert PrefixSuggest.from_hits(@docs, ["nesbo", "jo"], ~w(contributor), &schema/1, 8)
             |> Enum.map(& &1.text) == ["Jo Nesbø"]

      assert PrefixSuggest.from_hits(@docs, ["arry"], ~w(title series), &schema/1, 8) == []
    end

    test "a schema's search markers name the fields" do
      docs = [%{"_id" => "1", "_type" => "x", "Tittel" => "Ulvesommer", "Forfatter" => "Ulla"}]

      schema = fn "x" ->
        %{
          fields: [
            %{"name" => "Tittel", "search" => "title"},
            %{name: "Forfatter", search: "author"}
          ]
        }
      end

      assert PrefixSuggest.from_hits(docs, ["ul"], ~w(title contributor), schema, 8)
             |> Enum.map(&{&1.field, &1.text}) == [
               {"title", "Ulvesommer"},
               {"contributor", "Ulla"}
             ]
    end

    test "a document with no readable match moves no score" do
      harbour = %{"_id" => "1", "_type" => "book", "Series" => "Harbour"}
      # What the hit envelope leaves of a document whose only match was private.
      redacted = %{"_id" => "2", "_type" => "book"}

      alone = PrefixSuggest.from_hits([harbour], ["har"], ~w(series), &schema/1, 8)

      assert PrefixSuggest.from_hits([redacted, harbour], ["har"], ~w(series), &schema/1, 8) ==
               alone

      assert [%{text: "Harbour", score: 3.5}] = alone
    end

    test "series values are read with the index's keys and names" do
      docs = [
        %{"_id" => "1", "_type" => "book", "SeriesName" => %{"displayName" => "Nord-Krim"}},
        %{"_id" => "2", "_type" => "book", "series" => [%{"PersonName" => "Krimkongen"}]}
      ]

      assert PrefixSuggest.from_hits(docs, ["krim"], ~w(series), &schema/1, 8)
             |> Enum.map(& &1.text) == ["Krimkongen", "Nord-Krim"]
    end

    test "no words, no suggestions; the limit holds" do
      assert PrefixSuggest.from_hits(@docs, [], ~w(title), &schema/1, 8) == []

      assert length(
               PrefixSuggest.from_hits(@docs, ["h"], ~w(title contributor series), &schema/1, 2)
             ) == 2
    end
  end

  describe "bp_suggest_series/1" do
    defp series(content) do
      %{rows: [[text]]} = Repo.query!("SELECT bp_suggest_series($1::jsonb)", [content])
      text
    end

    test "reads the series keys, strings, objects and arrays, folded with a leading space" do
      assert series(%{"Series" => "Harry Hole"}) == " harry hole"
      assert series(%{"series" => %{"title" => "Kongesagaer"}}) == " kongesagaer"
      assert series(%{"seriesName" => [%{"name" => "Ærlige"}, "Ånd", 7]}) == " aerlige and"
      assert series(%{"SeriesTitle" => %{"TitleText" => "Øya"}, "seriesTitle" => "X"}) == " x oya"
    end

    test "punctuation is a space, so every word after it has a start" do
      assert series(%{"Series" => "Nord-Krim"}) == " nord krim"

      text = series(%{"Series" => "  «Harry»  Hole: (bok 1) — St. Olav's\t“Ny”…  "})
      assert String.starts_with?(text, " h")
      assert String.split(text) == ~w(harry hole bok 1 st olav s ny)
      assert series(%{"Series" => "---"}) == nil
      assert series(%{"Series" => "«…»"}) == nil
    end

    test "an object's text is its first non-empty name, title, displayName, PersonName, TitleText" do
      assert series(%{"Series" => %{"title" => "T", "name" => "N"}}) == " n"
      assert series(%{"Series" => %{"name" => "", "title" => "T"}}) == " t"
      assert series(%{"Series" => %{"displayName" => "D", "TitleText" => "X"}}) == " d"
      assert series(%{"Series" => %{"PersonName" => "P", "TitleText" => "X"}}) == " p"
    end

    test "reads the keys the application reads, in the same order" do
      keys = Barkpark.Search.PrefixSuggest.Series.series_keys()
      content = keys |> Enum.with_index() |> Map.new(fn {k, i} -> {k, "w#{i}"} end)
      assert series(content) == " " <> Enum.map_join(0..(length(keys) - 1), " ", &"w#{&1}")

      names = Barkpark.Search.PrefixSuggest.Series.name_keys()

      for {name, i} <- Enum.with_index(names) do
        object = names |> Enum.drop(i) |> Map.new(&{&1, &1 <> "x"})
        assert series(%{"Series" => object}) == " " <> String.downcase(name) <> "x"
      end
    end

    test "is NULL without a series" do
      assert series(%{"title" => "Harry"}) == nil
      assert series(%{"Series" => ""}) == nil
      assert series(%{"Series" => nil}) == nil
      assert series(%{"Series" => %{"_ref" => "series-1"}}) == nil
      assert series([1, 2]) == nil
    end

    test "the partial trigram index exists and is valid" do
      %{rows: rows} =
        Repo.query!("""
        SELECT i.indisvalid, pg_get_indexdef(i.indexrelid)
        FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
        WHERE c.relname = 'documents_suggest_series_trgm_idx'
        """)

      assert [[true, def]] = rows
      assert def =~ "gin (bp_suggest_series(content) gin_trgm_ops)"
      assert def =~ "WHERE (bp_suggest_series(content) IS NOT NULL)"
    end
  end
end
