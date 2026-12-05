defmodule Barkpark.Content.PatchPathTest do
  use ExUnit.Case, async: true

  alias Barkpark.Content.PatchPath

  test "path? is true only for keys with . or [" do
    assert PatchPath.path?("seo.metaTitle")
    assert PatchPath.path?("tags[0]")
    refute PatchPath.path?("seo")
    refute PatchPath.path?(:seo)
  end

  test "parse handles keys, double- and single-quoted _key selectors and indexes" do
    assert PatchPath.parse(~s(body[_key=="b1"].text)) ==
             {:ok, [{:key, "body"}, {:keyed, "b1"}, {:key, "text"}]}

    assert PatchPath.parse("body[_key=='b1']") == {:ok, [{:key, "body"}, {:keyed, "b1"}]}
    assert PatchPath.parse("tags[-1]") == {:ok, [{:key, "tags"}, {:index, -1}]}
    assert PatchPath.parse("a.b.c") == {:ok, [{:key, "a"}, {:key, "b"}, {:key, "c"}]}
  end

  test "parse refuses malformed paths" do
    for bad <- ["", ".a", "a.", "a..b", "a[", "a[_key=b]", "a[x]", "[0]", "a]b"] do
      assert {:error, msg} = PatchPath.parse(bad)
      assert msg =~ "is not valid"
    end
  end

  test "root names the top-level field" do
    assert PatchPath.root(~s(body[_key=="b1"].text)) == "body"
    assert PatchPath.root("seo.metaTitle") == "seo"
  end

  test "an out-of-range index is unmatched, not an error" do
    {:ok, segs} = PatchPath.parse("tags[5]")
    assert PatchPath.update(%{"tags" => [1]}, segs, true, fn _ -> {:put, 2} end) == :unmatched
  end

  test "a set path through a key stored as null creates the object, as through a missing key" do
    {:ok, segs} = PatchPath.parse("seo.metaTitle")
    put = fn _ -> {:put, "x"} end

    assert PatchPath.update(%{"seo" => nil}, segs, true, put) ==
             {:ok, %{"seo" => %{"metaTitle" => "x"}}}

    {:ok, deep} = PatchPath.parse("a.b.c")

    assert PatchPath.update(%{"a" => %{"b" => nil}}, deep, true, put) ==
             {:ok, %{"a" => %{"b" => %{"c" => "x"}}}}
  end

  test "a walk through null without create, or with :absent_only, is not created" do
    {:ok, segs} = PatchPath.parse("seo.metaTitle")
    put = fn _ -> {:put, "x"} end

    assert PatchPath.update(%{"seo" => nil}, segs, false, put) == :unmatched
    assert {:error, _} = PatchPath.update(%{"seo" => nil}, segs, :absent_only, put)

    assert PatchPath.update(%{}, segs, :absent_only, put) ==
             {:ok, %{"seo" => %{"metaTitle" => "x"}}}
  end

  test "a set path into a string, number or list is still refused" do
    {:ok, segs} = PatchPath.parse("seo.metaTitle")
    put = fn _ -> {:put, "x"} end

    for v <- ["str", 3, ["a"]] do
      assert {:error, _} = PatchPath.update(%{"seo" => v}, segs, true, put)
    end

    {:ok, item} = PatchPath.parse("seo[0]")
    assert {:error, msg} = PatchPath.update(%{"seo" => nil}, item, true, put)
    assert msg =~ "null"
  end

  test "insert after [-1] or before [0] into an empty array adds the items" do
    for {path, position} <- [{"tags[-1]", :after}, {"tags[0]", :before}, {"tags[0]", :after}] do
      {:ok, segs} = PatchPath.parse(path)
      assert PatchPath.insert(%{"tags" => []}, segs, position, ["a"]) == {:ok, %{"tags" => ["a"]}}
    end
  end

  test "insert into an empty array stays unmatched for other indexes and for replace" do
    {:ok, at5} = PatchPath.parse("tags[5]")
    {:ok, last} = PatchPath.parse("tags[-1]")
    {:ok, keyed} = PatchPath.parse(~s(tags[_key=="k"]))

    assert PatchPath.insert(%{"tags" => []}, at5, :after, ["a"]) == :unmatched
    assert PatchPath.insert(%{"tags" => []}, last, :replace, ["a"]) == :unmatched
    assert PatchPath.insert(%{"tags" => []}, keyed, :after, ["a"]) == :unmatched
  end
end
