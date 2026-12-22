defmodule BarkparkWeb.Studio.StudioLive.PostedReferencesTest do
  @moduledoc """
  task-084d5e8471b6e403: a reference the person points at another document is
  the stored one, pointed there. Every other id is left as it was posted. Which
  row it is, `Forms.stored_rows/3` says (`FormsRowMatchTest`); here is what a
  post makes of it. Pure: no page, no store.
  """
  use ExUnit.Case, async: true

  alias Barkpark.Content.{CanonicalShapes, Forms}
  alias BarkparkWeb.Studio.StudioLive.PostedReferences

  @reference %{"type" => "reference", "refType" => "x"}
  @weak Map.put(@reference, "weak", true)

  # The two ways a list is named: a field, and inside an object.
  @lists [{"doc[refs]", ["refs"]}, {"doc[box].refs", ["box", "refs"]}]

  defp field(name, decl), do: Map.put(decl, "name", name)
  defp list(of), do: %{"type" => "arrayOf", "of" => of}
  defp object(fields), do: %{"type" => "composite", "fields" => fields}

  defp fields do
    inside = object([field("ref", @reference), field("refs", list(@reference))])
    # The same names, weak in one kind of row and strong in the other.
    weak = object([field("ref", @weak), field("refs", list(@weak))])

    [
      field("ref", @reference),
      field("weak", @weak),
      field("refs", list(@reference)),
      field("words", list(%{"type" => "string"})),
      field("box", inside),
      field("rows", list(inside)),
      field("kinds", list([Map.put(inside, "name", "strong"), Map.put(weak, "name", "weak")]))
    ]
  end

  defp ref(id, key, note \\ nil) do
    stored = %{
      "_type" => "reference",
      "_ref" => id,
      "_weak" => true,
      "note" => note || "of #{key}"
    }

    if key, do: Map.put(stored, "_key", key), else: stored
  end

  defp picked(ref, id), do: ref |> Map.put("_ref", id) |> Map.delete("_weak")

  # A post as the browser sends it: names and values, read by Plug.
  defp post(inputs), do: inputs |> URI.encode_query() |> Plug.Conn.Query.decode()

  defp whole(inputs, form, drawn \\ []),
    do: PostedReferences.whole(post(inputs), form, fields(), drawn)

  defp form(["refs"], rows), do: %{"refs" => rows}
  defp form(["box", "refs"], rows), do: %{"box" => %{"refs" => rows}}

  # `{key, id}` for each row, as the page posts them; no key input for nil.
  defp rows(list, posted) do
    posted
    |> Enum.with_index()
    |> Enum.flat_map(fn {{key, id}, i} ->
      [{"#{list}[#{i}]", id}] ++ if(key, do: [{"#{list}[#{i}]._key", key}], else: [])
    end)
  end

  defp read(result, "doc[refs]"), do: result["doc"]["refs"]
  defp read(result, "doc[box].refs"), do: result["doc[box].refs"]

  # Left as the page posted it, without the rows' keys.
  defp left?(inputs, form, drawn \\ []) do
    without = Enum.reject(inputs, fn {name, _} -> String.ends_with?(name, "._key") end)
    whole(inputs, form, drawn) == PostedReferences.whole(post(without), %{}, fields())
  end

  test "a reference of its own: the same, another, another on a weak field, removed" do
    form = %{"ref" => ref("a", nil), "weak" => ref("a", nil), "box" => %{"ref" => ref("a", nil)}}

    assert whole([{"doc[ref]", "a"}, {"doc[weak]", "b"}, {"doc[box].ref", "b"}], form) ==
             %{
               "doc" => %{"ref" => "a", "weak" => %{form["weak"] | "_ref" => "b"}},
               "doc[box].ref" => picked(form["box"]["ref"], "b")
             }

    assert whole([{"doc[box].ref", ""}], form) == %{"doc[box].ref" => ""}
    assert whole([{"doc[ref]", "b"}], %{}) == %{"doc" => %{"ref" => "b"}}
  end

  for {name, path} <- @lists do
    describe "#{name}:" do
      @describetag name: name, path: path

      test "by key, though all point at the same document and stand elsewhere now", c do
        [one, two] = [ref("a", "k1"), ref("a", "k2")]
        posted = rows(c.name, [{"k1", "b"}, {"k2", "a"}])

        assert posted |> whole(form(c.path, [one, two])) |> read(c.name) == [
                 picked(one, "b"),
                 two
               ]

        assert posted |> whole(form(c.path, [two, one])) |> read(c.name) == [
                 two,
                 picked(one, "b")
               ]
      end

      test "a row another editor added stays; one they removed makes it no match", c do
        [one, two, new] = [ref("a", "k1"), ref("a", "k2"), ref("c", "k3")]
        posted = rows(c.name, [{"k1", "b"}, {"k2", "a"}])

        assert posted |> whole(form(c.path, [new, one, two])) |> read(c.name) ==
                 [new, picked(one, "b"), two]

        assert left?(posted, form(c.path, [two]))
      end

      test "nothing pointed elsewhere: left as posted, for the save to read", c do
        [one, two] = [ref("a", "k1"), ref("a", "k2")]
        new = %{"_key" => "k2", "_type" => "reference"}

        for {posted, stored} <- [
              {[{"k1", "a"}, {"k2", "a"}], [one, two]},
              {[{"k1", ""}, {"k2", "a"}], [one, two]},
              {[{"k1", "a"}, {"k2", "b"}], [one, new]},
              {[{"k1", "a"}, {nil, "b"}], [one, nil]},
              {[{nil, "b"}, {"k2", "a"}], ["a", two]},
              {[{nil, "b"}, {nil, "c"}], ["a", "c"]},
              {[{nil, "b"}], [nil]}
            ] do
          assert left?(rows(c.name, posted), form(c.path, stored)), inspect({posted, stored})
        end
      end

      # The other rows of a list are the stored ones, each other change as posted.
      test "beside a choice: a row emptied, a new one filled, an id changed", c do
        [one, two] = [ref("a", "k1"), ref("a", "k2")]
        new = %{"_key" => "k3", "_type" => "reference", "note" => "kept"}
        posted = rows(c.name, [{"k1", "b"}, {"k2", ""}, {"k3", "c"}, {nil, "d"}])
        stored = [one, two, new, "a"]

        assert posted |> whole(form(c.path, stored)) |> read(c.name) ==
                 [picked(one, "b"), "", "c", "d"]

        posted = rows(c.name, [{"k1", "b"}, {"k2", "a"}, {"k3", ""}, {nil, "a"}])

        assert posted |> whole(form(c.path, stored)) |> read(c.name) ==
                 [picked(one, "b"), two, new, "a"]
      end

      # Another editor (B) saved while this page still shows what was there.
      test "an id from before another editor's save is no choice", c do
        [one, two, new] = [ref("a", "k1"), ref("a", "k2"), ref("c", "k3")]
        theirs = Map.merge(one, %{"_ref" => "x", "note" => "theirs"})
        drawn = [form(c.path, [one, two])]
        same = rows(c.name, [{"k1", "a"}, {"k2", "a"}])

        for stored <- [[theirs, two], [new, theirs, two], [two, theirs]] do
          stored = form(c.path, stored)
          assert left?(same, stored, drawn)
          # Also when the page was drawn several times since.
          assert left?(same, stored, [stored, form(c.path, [two]) | drawn])
        end

        # A choice in the other row: B's own stays, in its place.
        posted = rows(c.name, [{"k1", "a"}, {"k2", "b"}])

        assert posted |> whole(form(c.path, [new, theirs, two]), drawn) |> read(c.name) ==
                 [new, theirs, picked(two, "b")]

        # The input the post is a change of, set back to what it was: a choice.
        target =
          case c.name do
            "doc[refs]" -> ["doc", "refs", "0"]
            "doc[box].refs" -> ["doc", "box].refs[0"]
          end

        assert same
               |> post()
               |> Map.put("_target", target)
               |> PostedReferences.whole(form(c.path, [theirs, two]), fields(), drawn)
               |> read(c.name) == [picked(theirs, "a"), two]
      end

      test "no key on either side: by place, in a list as long", c do
        [one, two] = [ref("a", nil, "1"), ref("a", nil, "2")]
        posted = rows(c.name, [{nil, "b"}, {nil, "a"}])

        assert posted |> whole(form(c.path, [one, two])) |> read(c.name) == [
                 picked(one, "b"),
                 two
               ]

        assert left?(posted, form(c.path, [one]))
        assert left?(posted, form(c.path, [one, two, two]))
      end

      test "one row in doubt is no match, for the whole list", c do
        [one, two] = [ref("a", "k1"), ref("a", "k2")]
        bare = ref("a", nil)

        for {posted, stored} <- [
              # some posted rows with a key and some without
              {[{"k1", "b"}, {nil, "a"}], [one, two]},
              {[{nil, "b"}, {nil, "a"}], [one, two]},
              {[{"k1", "b"}, {"k2", "a"}], [one, bare]},
              {[{"k1", "b"}, {"k2", "a"}], [bare, bare]},
              {[{nil, "b"}, {nil, "a"}], [one, bare]},
              # a key twice, posted or stored
              {[{"k1", "b"}, {"k1", "a"}], [one, two]},
              {[{"k1", "b"}, {"k2", "a"}], [one, one]},
              # an unknown key, an empty one
              {[{"k1", "b"}, {"k9", "a"}], [one, two]},
              {[{"", "b"}, {"k2", "a"}], [one, two]},
              # the same keys as the form, in other places or not as many
              {[{"k1", "b"}, {nil, "a"}], [bare, one]},
              {[{"k1", "b"}, {"k1", "a"}], [one, one, two]}
            ] do
          assert left?(rows(c.name, posted), form(c.path, stored)), inspect({posted, stored})
        end
      end

      # No key of its own, but nothing says a row moved.
      test "the same keys in the same places: by place, each keeps its own", c do
        [one, two] = [ref("a", "k1"), ref("a", nil, "2")]

        for {posted, stored} <- [
              {[{"k1", "b"}, {nil, "a"}], [one, two]},
              {[{"k1", "b"}, {"k1", "a"}], [one, Map.put(two, "_key", "k1")]},
              {[{nil, "b"}, {nil, "a"}], [Map.put(one, "_key", ""), two]},
              {[{nil, "b"}, {nil, "a"}], [Map.put(one, "_key", 7), two]}
            ] do
          assert rows(c.name, posted) |> whole(form(c.path, stored)) |> read(c.name) ==
                   [picked(hd(stored), "b"), List.last(stored)]
        end
      end

      test "an index that is no row's, a value that is no text: no match, no exception", c do
        form = form(c.path, [ref("a", "k1"), ref("a", "k2")])
        keyless = form(c.path, [ref("a", nil), ref("a", nil)])

        for i <- ["-1", "01", "x", "2", "1.0", " 1", "9999999999999999999999", "é"] do
          posted = [
            {"#{c.name}[0]", "b"},
            {"#{c.name}[0]._key", "k1"},
            {"#{c.name}[#{i}]", "c"},
            {"#{c.name}[#{i}]._key", "k2"}
          ]

          assert left?(posted, form), i
          assert left?(Enum.reject(posted, &String.ends_with?(elem(&1, 0), "_key")), keyless), i
        end

        assert left?([{"#{c.name}[1]", "b"}, {"#{c.name}[1]._key", "k2"}], form)

        for name <- ["#{c.name}[]", "#{c.name}[0][x]", "#{c.name}[0][]", "#{c.name}[", c.name],
            do: assert(is_map(whole([{name, "b"}, {"#{c.name}[0]._key", "k1"}], form)), name)

        for form <- [%{}, form(c.path, nil), form(c.path, "x"), form(c.path, %{"0" => "a"})],
            do: assert(left?(rows(c.name, [{"k1", "b"}]), form))
      end

      test "a key that is not text", c do
        params = %{
          "doc" => %{"refs" => %{"0" => "b"}},
          "doc[box].refs[0]" => "b",
          "#{c.name}[0]._key" => %{"x" => "k1"}
        }

        form = form(c.path, [ref("a", "k1")])

        assert PostedReferences.whole(params, form, fields()) ==
                 Map.delete(params, "#{c.name}[0]._key")
      end
    end
  end

  test "in a row of objects: the row first, then the list in it, each by its own keys" do
    [one, two] = [ref("a", "k1"), ref("a", "k2")]
    row = %{"_key" => "r", "ref" => ref("a", nil), "refs" => [one, two]}
    other = %{"_key" => "o", "ref" => ref("a", nil, "other"), "refs" => [ref("a", "k1", "other")]}

    posted =
      [
        {"doc[rows][0]._key", "r"},
        {"doc[rows][0].ref", "b"},
        {"doc[rows][1]._key", "o"},
        {"doc[rows][1].ref", "a"},
        {"doc[rows][1].refs[0]", "a"},
        {"doc[rows][1].refs[0]._key", "k1"}
      ] ++ rows("doc[rows][0].refs", [{"k1", "b"}, {"k2", "a"}])

    assert whole(posted, %{"rows" => [other, row]}) == %{
             "doc[rows][0]._key" => "r",
             "doc[rows][0].ref" => picked(row["ref"], "b"),
             "doc[rows][0].refs" => [picked(one, "b"), two],
             "doc[rows][1]._key" => "o",
             "doc[rows][1].ref" => "a",
             "doc[rows][1].refs[0]" => "a"
           }

    # A row with no sure match: nothing in it is matched either.
    assert left_in_row?(posted, %{"rows" => [other, Map.delete(row, "_key")]})
    assert left_in_row?(posted, %{"rows" => [row, row]})
  end

  test "a row of objects with no match leaves the others theirs" do
    row = %{"_key" => "r", "_type" => "x", "ref" => ref("a", "in"), "refs" => [ref("a", "k1")]}

    for {key, type} <- [{"gone", "x"}, {"r", "y"}] do
      posted = [
        {"doc[rows][0]._key", key},
        {"doc[rows][0]._type", type},
        {"doc[rows][0].ref", "b"},
        {"doc[rows][0].refs[0]", "b"},
        {"doc[rows][0].refs[0]._key", "k1"},
        {"doc[rows][1]._key", "s"},
        {"doc[rows][1]._type", "x"},
        {"doc[rows][1].ref", "b"}
      ]

      now = whole(posted, %{"rows" => [%{row | "_key" => "s"}, row]})
      assert now["doc[rows][0].ref"] == "b"
      assert now["doc[rows][0].refs[0]"] == "b"
      assert now["doc[rows][1].ref"] == picked(row["ref"], "b")
    end
  end

  # What the save then makes of it, against the same rows in the store.
  test "a list keeps each row's own keys through the save" do
    [one, two, bare] = [ref("a", "k1"), ref("a", "k2"), ref("a", nil)]
    box = object([field("refs", list(@reference))])

    for {posted, stored} <- [
          {[{"k1", "b"}, {"k2", "a"}], [one, two]},
          {[{"k1", "b"}, {nil, "a"}], [one, bare]},
          {[{nil, "b"}, {nil, "a"}], [bare, bare]}
        ] do
      was = %{"box" => %{"refs" => stored}}
      %{"doc[box].refs" => refs} = rows("doc[box].refs", posted) |> whole(was)

      assert Forms.object_from_form(box, %{"refs" => refs}, was["box"]) ==
               %{"refs" => [picked(hd(stored), "b") | tl(stored)]}

      # Untouched, it reaches the save as it always has.
      assert left?(rows("doc[box].refs", for({key, _id} <- posted, do: {key, "a"})), was)
    end
  end

  # The form of what is stored, with `:canonical_shape_writes` off and on.
  # `off` marks the fields as `CanonicalShapes.for_type/2` does then.
  defp off(fields) when is_list(fields), do: Enum.map(fields, &off/1)

  defp off(%{} = field) do
    for {key, value} <- field, into: %{CanonicalShapes.keep_key() => true} do
      {key, if(key in ["fields", "of"], do: off(value), else: value)}
    end
  end

  defp picked_in(fields, name, path, rows, i, id) do
    posted =
      for {row, j} <- Enum.with_index(rows),
          now = if(j == i, do: id, else: posted_id(row)),
          pair <- [{"#{name}[#{j}]", now}, {"#{name}[#{j}]._key", is_map(row) && row["_key"]}],
          elem(pair, 1),
          do: pair

    post(posted) |> PostedReferences.whole(form(path, rows), fields) |> read(name)
  end

  defp posted_id(%{} = row), do: row["_ref"] || ""
  defp posted_id(id), do: id

  @object %{"_key" => "k1", "_type" => "reference", "_ref" => "a", "note" => "n"}
  @named %{"_key" => "k2", "_type" => "authorRef", "_ref" => "a"}

  # `{rows, the row pointed at "b", what it is then with the setting off, and on}`
  @forms [
    {[@object, @named], 0, %{@object | "_ref" => "b"}, %{@object | "_ref" => "b"}},
    {[@object, @named], 1, %{@named | "_ref" => "b"}, %{@named | "_ref" => "b"}},
    {["a", @object], 1, %{@object | "_ref" => "b"}, %{@object | "_ref" => "b"}},
    {[%{"_ref" => "a"}], 0, %{"_ref" => "b"}, %{"_ref" => "b", "_type" => "reference"}}
  ]

  test "the form it is stored in is kept, with `:canonical_shape_writes` off and on" do
    for {name, path} <- @lists, {rows, i, off, on} <- @forms do
      for {fields, want} <- [{off(fields()), off}, {fields(), on}] do
        now = picked_in(fields, name, path, rows, i, "b")
        assert Enum.at(now, i) == want, "#{name}: #{inspect({rows, i})}"
        assert List.delete_at(now, i) == List.delete_at(rows, i)
      end
    end
  end

  # An object names a document. Anything else is the save's to read.
  test "in a field or an object: only an object that names a document" do
    posted = post([{"doc[ref]", "b"}, {"doc[box].ref", "b"}])

    for stored <- ["a", "", nil, %{}, %{"_type" => "reference"}, %{"_key" => "k"}, ["a"]],
        fields <- [off(fields()), fields()] do
      form = %{"ref" => stored, "box" => %{"ref" => stored}}
      assert PostedReferences.whole(posted, form, fields) == posted, inspect(stored)
    end
  end

  # B points the reference at x, and A's page, still
  # showing a, saves another field.
  test "in a field or an object: an id from before another editor's save" do
    [was, theirs] = [ref("a", nil), Map.put(ref("x", nil), "_weak", false)]
    drawn = [%{"ref" => was, "box" => %{"ref" => was}}]
    stored = %{"ref" => theirs, "box" => %{"ref" => theirs}}
    posted = post([{"doc[ref]", "a"}, {"doc[box].ref", "a"}])
    assert PostedReferences.whole(posted, stored, fields(), drawn) == posted

    for {target, at} <- [
          {["doc", "ref"], & &1["doc"]["ref"]},
          {["doc[box].ref"], & &1["doc[box].ref"]}
        ] do
      now = PostedReferences.whole(Map.put(posted, "_target", target), stored, fields(), drawn)
      assert at.(now) == picked(theirs, "a")
    end
  end

  defp left_in_row?(posted, form) do
    without = Enum.reject(posted, fn {name, _} -> name =~ ~r/refs\[\d+\]\._key$/ end)
    whole(posted, form) == PostedReferences.whole(post(without), %{}, fields())
  end

  test "in a list of several kinds of row, weak by the kind of the row matched" do
    strong = %{"_key" => "s", "_type" => "strong", "ref" => ref("a", nil), "refs" => []}
    weak = %{"_key" => "w", "_type" => "weak", "ref" => ref("a", nil), "refs" => [ref("a", "k")]}

    posted = [
      {"doc[kinds][0]._key", "s"},
      {"doc[kinds][0].ref", "b"},
      {"doc[kinds][1]._key", "w"},
      {"doc[kinds][1].ref", "b"},
      {"doc[kinds][1].refs[0]", "b"},
      {"doc[kinds][1].refs[0]._key", "k"}
    ]

    for rows <- [[strong, weak], [weak, strong]] do
      now = whole(posted, %{"kinds" => rows})
      assert now["doc[kinds][0].ref"] == picked(strong["ref"], "b")
      assert now["doc[kinds][1].ref"] == %{weak["ref"] | "_ref" => "b"}
      assert now["doc[kinds][1].refs"] == [%{hd(weak["refs"]) | "_ref" => "b"}]
      refute is_map_key(now, "doc[kinds][1].refs[0]._key")
    end
  end

  # Its rows are not matched: the ids reach the save, and no key is written.
  test "a list of lists of references: the rows' keys are taken off at any depth" do
    for {name, at} <- [
          {"doc[grid][0]", & &1["doc"]["grid"]["0"]},
          {"doc[grid][0][1]", & &1["doc"]["grid"]["0"]["1"]}
        ] do
      now = whole(rows(name, [{"k1", "b"}, {"k2", "a"}]), %{"grid" => [[ref("a", "k1")]]})
      assert at.(now) == %{"0" => "b", "1" => "a"}
      assert Map.keys(now) == ["doc"]
    end

    # A key beside no posted row is a row of objects' own, and stays.
    assert whole([{"doc[grid][0][1]._key", "k"}], %{}) == %{"doc[grid][0][1]._key" => "k"}
  end

  test "other inputs, and a list of words, are as posted" do
    posted = [{"doc[words][0]", "a"}, {"doc[box].own", "x"}, {"title", "t"}, {"doc[title]", "T"}]
    assert whole(posted, %{"words" => ["b"]}) == post(posted)
    assert PostedReferences.whole(post(posted), %{}, nil) == post(posted)
  end
end
