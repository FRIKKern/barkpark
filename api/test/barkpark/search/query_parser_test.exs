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
end
