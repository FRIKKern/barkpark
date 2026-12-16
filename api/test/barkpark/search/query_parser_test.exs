defmodule Barkpark.Search.QueryParserTest do
  use ExUnit.Case, async: true

  alias Barkpark.Search.QueryParser

  test "tokenizes simple terms" do
    parsed = QueryParser.parse("hello world")
    assert parsed.terms == ["hello", "world"]
    assert parsed.phrases == []
    assert parsed.excludes == []
    assert parsed.prefixes == []
  end

  test "extracts quoted phrases" do
    parsed = QueryParser.parse(~s("exact phrase" extra))
    assert parsed.phrases == ["exact phrase"]
    assert parsed.terms == ["extra"]
  end

  test "parses exclude tokens" do
    parsed = QueryParser.parse("phoenix -wright")
    assert parsed.terms == ["phoenix"]
    assert parsed.excludes == ["wright"]
  end

  test "a leading hyphen before a quoted phrase excludes the phrase" do
    parsed = QueryParser.parse(~s(news -"press release"))
    assert parsed.phrases == []
    assert parsed.excludes == ["press release"]
    assert parsed.terms == ["news"]
  end

  test "a hyphen inside a word does not turn the next phrase into an exclude" do
    parsed = QueryParser.parse(~s(co-"op guide"))
    assert parsed.phrases == ["op guide"]
    assert parsed.excludes == []
  end

  test "a trailing star on an exclude is dropped" do
    parsed = QueryParser.parse("guide -draft*")
    assert parsed.excludes == ["draft"]
    assert parsed.terms == ["guide"]
    assert parsed.prefixes == []
  end

  test "parses trailing star prefix tokens" do
    parsed = QueryParser.parse("phoe* guide")
    assert parsed.prefixes == ["phoe"]
    assert parsed.terms == ["guide"]
  end

  test "drops a trailing bare hyphen instead of excluding everything" do
    parsed = QueryParser.parse("foo -")
    assert parsed.terms == ["foo"]
    assert parsed.excludes == []
  end

  test "drops a leading bare hyphen but keeps the following term" do
    parsed = QueryParser.parse("- foo")
    assert parsed.terms == ["foo"]
    assert parsed.excludes == []
  end

  test "drops a bare star instead of leaking an empty prefix" do
    for q <- ["*", "**"] do
      parsed = QueryParser.parse(q)
      assert parsed.prefixes == []
      assert parsed.terms == []
    end
  end

  test "returns an empty query for non-binary input (?q[]= list / ?q[k]= map)" do
    empty = %{raw: "", terms: [], phrases: [], excludes: [], prefixes: []}
    assert QueryParser.parse(["x"]) == empty
    assert QueryParser.parse(%{"k" => "v"}) == empty
  end

  test "to_map returns API-friendly shape" do
    map = QueryParser.parse("a -b") |> QueryParser.to_map()
    assert map == %{terms: ["a"], phrases: [], excludes: ["b"], prefixes: []}
  end

  describe "an unclosed quote" do
    test "a lone opening quote is dropped from the words it touches" do
      parsed = QueryParser.parse(~s("press release))
      assert parsed.terms == ["press", "release"]
      assert parsed.phrases == []
      assert parsed.excludes == []
    end

    test "a lone quote at either end of one word is dropped" do
      assert QueryParser.parse(~s("press)).terms == ["press"]
      assert QueryParser.parse(~s(press")).terms == ["press"]
    end

    test "a hyphen before a lone quote still excludes the word" do
      parsed = QueryParser.parse(~s(news -"press))
      assert parsed.terms == ["news"]
      assert parsed.excludes == ["press"]
    end

    test "a closed phrase is kept and only the stray quote after it is dropped" do
      parsed = QueryParser.parse(~s("a b" "c))
      assert parsed.phrases == ["a b"]
      assert parsed.terms == ["c"]
    end

    test "a lone quote on its own is no word at all" do
      parsed = QueryParser.parse(~s(press " release))
      assert parsed.terms == ["press", "release"]
      assert QueryParser.parse(~s(")).terms == []
    end

    test "a lone quote before a trailing star keeps the prefix" do
      parsed = QueryParser.parse(~s(press"*))
      assert parsed.prefixes == ["press"]
      assert parsed.terms == []
    end

    test "a lone quote inside an excluded word keeps the word whole" do
      parsed = QueryParser.parse(~s(news -pre"ss))
      assert parsed.excludes == ["press"]
      assert parsed.terms == ["news"]
    end

    test "a lone quote after a bare hyphen excludes nothing" do
      parsed = QueryParser.parse(~s(news -"))
      assert parsed.terms == ["news"]
      assert parsed.excludes == []
    end

    test "a lone quote before a prefix keeps the prefix" do
      parsed = QueryParser.parse(~s("pres*))
      assert parsed.prefixes == ["pres"]
      assert parsed.terms == []
    end
  end
end
