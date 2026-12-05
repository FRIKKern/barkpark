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

  test "parse reads slices with open or negative ends" do
    assert PatchPath.parse("a[1:3]") == {:ok, [{:key, "a"}, {:range, 1, 3}]}
    assert PatchPath.parse("a[-2:]") == {:ok, [{:key, "a"}, {:range, -2, nil}]}
    assert PatchPath.parse("a[:2]") == {:ok, [{:key, "a"}, {:range, nil, 2}]}
    assert {:error, _} = PatchPath.parse("a[1:x]")
  end

  test "a slice in the middle of a path is a parse error" do
    assert {:error, msg} = PatchPath.parse("a[0:2].b")
    assert msg =~ "must be the last segment"
  end

  test "unset on a slice removes its items" do
    {:ok, segs} = PatchPath.parse("tags[1:3]")
    unset = fn {:ok, _} -> :delete end

    assert PatchPath.update(%{"tags" => ~w(a b c d)}, segs, false, unset) ==
             {:ok, %{"tags" => ~w(a d)}}
  end

  test "a slice that selects no item is unmatched" do
    {:ok, segs} = PatchPath.parse("tags[5:]")
    assert PatchPath.update(%{"tags" => ~w(a)}, segs, false, fn _ -> :delete end) == :unmatched
    assert PatchPath.insert(%{"tags" => ~w(a)}, segs, :replace, ["x"]) == :unmatched
  end

  test "insert replaces a slice, or goes before its first item or after its last" do
    {:ok, last_two} = PatchPath.parse("tags[-2:]")
    {:ok, middle} = PatchPath.parse("tags[1:3]")

    assert PatchPath.insert(%{"tags" => ~w(a b c)}, last_two, :replace, ["x"]) ==
             {:ok, %{"tags" => ~w(a x)}}

    assert PatchPath.insert(%{"tags" => ~w(a b c d)}, middle, :before, ["x"]) ==
             {:ok, %{"tags" => ~w(a x b c d)}}

    assert PatchPath.insert(%{"tags" => ~w(a b c d)}, middle, :after, ["x"]) ==
             {:ok, %{"tags" => ~w(a b c x d)}}
  end
end
