defmodule BarkparkWeb.Studio.StudioLive.PostedReferencesTest do
  @moduledoc """
  task-4a756d15b1672d5a: a posted id is the reference the form buffer holds
  for that row, found by its `_key`. Pure: no page, no store.
  """
  use ExUnit.Case, async: true

  alias BarkparkWeb.Studio.StudioLive.PostedReferences

  @reference %{"type" => "reference", "refType" => "x"}

  defp field(name, decl), do: Map.put(decl, "name", name)
  defp list(of), do: %{"type" => "arrayOf", "of" => of}
  defp object(fields), do: %{"type" => "composite", "fields" => fields}

  defp fields do
    of_object = object([field("ref", @reference), field("refs", list(@reference))])

    [
      field("ref", @reference),
      field("weak", Map.put(@reference, "weak", true)),
      field("refs", list(@reference)),
      field("pics", list(%{"type" => "image"})),
      field("box", of_object),
      field("rows", list(of_object))
    ]
  end

  defp ref(id, key, more \\ %{}) do
    stored = %{"_type" => "reference", "_ref" => id, "_weak" => true, "note" => "of #{key}"}
    stored = if key, do: Map.put(stored, "_key", key), else: stored
    Map.merge(stored, more)
  end

  defp picked(ref, id), do: ref |> Map.put("_ref", id) |> Map.delete("_weak")

  # The page's post of a list: `{name, row as drawn, id now}` for each row.
  defp marks(rows),
    do:
      for(
        {name, row, _id} <- rows,
        do: PostedReferences.mark(name, row, (row || %{})["_ref"] || "")
      )

  defp whole(params, form), do: PostedReferences.whole(params, form, fields())

  defp top(rows, form, target) do
    params = %{
      "doc" => %{"refs" => for({n, _, id} <- rows, into: %{}, do: {String.at(n, -2), id})},
      "_bp_ref_row" => marks(rows),
      "_target" => target
    }

    whole(params, form)["doc"]["refs"]
  end

  defp nested(rows, form, target) do
    rows
    |> Map.new(fn {name, _row, id} -> {name, id} end)
    |> Map.merge(%{"_bp_ref_row" => marks(rows), "_target" => [target]})
    |> whole(form)
    |> Map.delete("_target")
  end

  test "a reference of its own: untouched, picked, picked on a weak field, removed" do
    form = %{"ref" => ref("a", nil), "weak" => ref("a", nil), "box" => %{"ref" => ref("a", nil)}}

    assert %{"doc" => %{"ref" => first, "weak" => second}, "doc[box].ref" => third} =
             whole(%{"doc" => %{"ref" => "a", "weak" => "b"}, "doc[box].ref" => "b"}, form)

    assert first == form["ref"]
    assert second == %{form["weak"] | "_ref" => "b"}
    assert third == picked(form["box"]["ref"], "b")
    assert whole(%{"doc[box].ref" => ""}, form) == %{"doc[box].ref" => ""}
  end

  test "rows with one target and keys of their own: the pick goes to its row, the rest stand" do
    [one, two] = rows = [ref("a", "k1"), ref("a", "k2")]

    posted = [{"doc[refs][0]", one, "b"}, {"doc[refs][1]", two, "a"}]
    assert top(posted, %{"refs" => rows}, ["doc", "refs", "0"]) == [picked(one, "b"), two]

    posted = [{"doc[box].refs[0]", one, "b"}, {"doc[box].refs[1]", two, "a"}]

    assert nested(posted, %{"box" => %{"refs" => rows}}, "doc[box].refs[0]") ==
             %{"doc[box].refs[0]" => picked(one, "b"), "doc[box].refs[1]" => two}
  end

  test "another editor moved the rows since the page drew them: by key, never by place" do
    [one, two] = [ref("a", "k1"), ref("a", "k2")]
    now = [two, one]

    posted = [{"doc[refs][0]", one, "b"}, {"doc[refs][1]", two, "a"}]
    assert top(posted, %{"refs" => now}, ["doc", "refs", "0"]) == [two, picked(one, "b")]

    posted = [{"doc[box].refs[0]", one, "b"}, {"doc[box].refs[1]", two, "a"}]

    assert nested(posted, %{"box" => %{"refs" => now}}, "doc[box].refs[0]") ==
             %{"doc[box].refs[1]" => picked(one, "b"), "doc[box].refs[0]" => two}
  end

  test "a row another editor removed is not written back, one they added is not lost" do
    [one, two, three] = [ref("a", "k1"), ref("a", "k2"), ref("c", "k3")]
    now = [two, three]

    posted = [{"doc[refs][0]", one, "a"}, {"doc[refs][1]", two, "b"}]
    assert top(posted, %{"refs" => now}, ["doc", "refs", "1"]) == [picked(two, "b"), three]

    posted = [{"doc[box].refs[0]", one, "b"}, {"doc[box].refs[1]", two, "a"}]

    assert nested(posted, %{"box" => %{"refs" => now}}, "doc[box].refs[0]") ==
             %{"doc[box].refs[0]" => two}
  end

  test "another editor picked in a row the page did not touch: theirs stands" do
    [one, two] = [ref("a", "k1"), ref("a", "k2")]
    theirs = picked(two, "c")
    posted = [{"doc[refs][0]", one, "b"}, {"doc[refs][1]", two, "a"}]
    form = %{"refs" => [one, theirs]}
    assert top(posted, form, ["doc", "refs", "0"]) == [picked(one, "b"), theirs]
  end

  test "a removed target leaves the row, and the next pick fills it" do
    row = ref("a", "k1")
    empty = %{"_key" => "k1", "_type" => "reference"}
    assert top([{"doc[refs][0]", row, ""}], %{"refs" => [row]}, ["doc", "refs", "0"]) == [empty]

    assert top([{"doc[refs][0]", empty, "b"}], %{"refs" => [empty]}, ["doc", "refs", "0"]) ==
             [Map.put(empty, "_ref", "b")]

    assert nested([{"doc[box].refs[0]", row, ""}], %{"box" => %{"refs" => [row]}}, "x") ==
             %{"doc[box].refs[0]" => empty}
  end

  test "rows with no key: by place while each shows what the page drew, else as posted" do
    [one, two] = [ref("a", nil), ref("c", nil)]
    posted = [{"doc[refs][0]", one, "b"}, {"doc[refs][1]", two, "c"}]
    target = ["doc", "refs", "0"]
    assert top(posted, %{"refs" => [one, two]}, target) == [picked(one, "b"), two]
    assert top(posted, %{"refs" => [two, one]}, target) == %{"0" => "b", "1" => "c"}
    assert top(posted, %{"refs" => [one]}, target) == %{"0" => "b", "1" => "c"}
    assert top([{"doc[refs][0]", nil, "b"}], %{"refs" => [nil]}, target) == ["b"]
  end

  test "two rows stored with one key: by place, and only while both are where they were" do
    [one, two] = [ref("a", "k"), ref("c", "k")]
    posted = [{"doc[refs][0]", one, "b"}, {"doc[refs][1]", two, "c"}]
    target = ["doc", "refs", "0"]
    assert top(posted, %{"refs" => [one, two]}, target) == [picked(one, "b"), two]
    assert top(posted, %{"refs" => [two, one]}, target) == %{"0" => "b", "1" => "c"}
  end

  test "a list in a row, in the shape Plug gives its name" do
    [one, two] = [ref("a", "k1"), ref("a", "k2")]
    row = %{"_key" => "r", "ref" => ref("a", nil), "refs" => [one, two]}
    form = %{"rows" => [%{"_key" => "new"}, row]}
    names = [{"doc[rows][0].refs[0]", one, "b"}, {"doc[rows][0].refs[1]", two, "a"}]

    params =
      Plug.Conn.Query.decode(
        URI.encode_query(
          [{"_target[]", "doc"}, {"_target[]", "rows"}, {"_target[]", "0].refs[0"}] ++
            [{"doc[rows][0]._key", "r"}, {"doc[rows][0].ref", "b"}] ++
            for({name, _, id} <- names, do: {name, id}) ++
            for(mark <- marks(names), do: {"_bp_ref_row[]", mark})
        )
      )

    assert %{
             "doc[rows][0]._key" => "r",
             "doc[rows][0].ref" => single,
             "doc[rows][0].refs[0]" => first,
             "doc[rows][0].refs[1]" => second
           } = whole(params, form)

    assert single == picked(row["ref"], "b")
    assert {first, second} == {picked(one, "b"), two}
  end

  test "an image row emptied keeps its row; one with an image posts itself" do
    pic = %{"_key" => "i1", "_type" => "image", "url" => "/a.png", "caption" => "c"}
    other = Jason.encode!(%{"_key" => "i2", "url" => "/b.png"})

    params = %{
      "doc" => %{"pics" => %{"0" => "", "1" => other}},
      "_bp_ref_row" => [
        PostedReferences.mark("doc[pics][0]", pic, nil),
        PostedReferences.mark("doc[pics][1]", %{"_key" => "i2"}, nil)
      ]
    }

    assert whole(params, %{"pics" => [pic, %{"_key" => "i2"}]})["doc"]["pics"] ==
             %{"0" => %{"_key" => "i1", "_type" => "image"}, "1" => other}
  end

  test "a post with no marks, or broken ones, is left as it is" do
    form = %{"refs" => [ref("a", "k1")]}
    doc = %{"refs" => %{"0" => "b"}}
    assert whole(%{"doc" => doc}, form) == %{"doc" => doc}
    marks = ["{", "[1,2]", ~s(["doc[refs][0]",{},"a"]), %{"x" => "y"}]
    assert whole(%{"doc" => doc, "_bp_ref_row" => marks}, form) == %{"doc" => doc}
    assert whole(%{"doc" => doc, "_bp_ref_row" => "x"}, %{"refs" => nil}) == %{"doc" => doc}
  end
end
