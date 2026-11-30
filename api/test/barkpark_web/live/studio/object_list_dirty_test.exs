defmodule BarkparkWeb.Studio.ObjectListDirtyTest do
  @moduledoc """
  task-6adfb6c15f80a37d (gap probes after #31257, O-reorder, O-add,
  O-remove). A section holds an object (`meta`) with a list of items. A's
  save of a change in the sections did not land, so `sections` is one of
  A's unsaved fields. B moves, adds or removes an item in a section's
  `meta.items` and saves. `RemovedRows` read lists right inside a row, not
  inside an object in it, so A's form kept the items as A had them and A's
  next post wrote them back, clearing the banner.

  Now an object inside a row A, the base and theirs all hold is walked
  too: each list in it is read as its own list.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText, only: [eventually: 1, setup_doc: 1]
  import BarkparkWeb.RowRejoinPage, only: [tab: 2, assigns: 1]
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.RemovedRows

  @moduletag :studio_live
  @h1 "doc[sections][1].heading"

  setup %{conn: conn} = ctx do
    c = setup_doc(conn)

    item = %{
      "type" => "composite",
      "name" => "item",
      "title" => "Item",
      "fields" => [%{"name" => "label", "title" => "Label", "type" => "string"}]
    }

    section = %{
      "type" => "composite",
      "name" => "section",
      "title" => "Section",
      "fields" => [
        %{"name" => "heading", "title" => "Heading", "type" => "string"},
        %{
          "name" => "meta",
          "title" => "Meta",
          "type" => "composite",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "items", "title" => "Items", "type" => "arrayOf", "of" => item}
          ]
        }
      ]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{
        "name" => "sections",
        "title" => "Sections",
        "type" => "arrayOf",
        "of" => if(ctx[:shape] == :list, do: [section], else: section)
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Nested", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp item(k, label \\ nil), do: %{"_type" => "item", "_key" => k, "label" => label || "l" <> k}

  defp section(k, items, heading \\ nil, title \\ nil),
    do: %{
      "_type" => "section",
      "_key" => k,
      "heading" => heading || "h" <> k,
      "meta" => %{"title" => title || "t" <> k, "items" => items}
    }

  defp store(c, sections) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"sections" => sections}},
        "production"
      )
  end

  # Each section as {key, heading, [{item key, label}]}.
  defp brief(sections),
    do:
      for(
        s <- sections || [],
        do:
          {s["_key"], s["heading"], (s["meta"] || %{})["title"],
           for(i <- (s["meta"] || %{})["items"] || [], do: {i["_key"], i["label"]})}
      )

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    brief(doc.content["sections"])
  end

  defp form(a), do: brief(assigns(a).editor_form["sections"])

  defp seen(view) do
    assert_push_event(view, "bp:form-born", %{seqs: seqs}, 3_000)
    Map.put(seqs, "v", 2)
  end

  defp drawn(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s(#editor-form input[name^="doc["]))
    |> Map.new(fn node ->
      [name] = LazyHTML.attribute(node, "name")
      {name, List.first(LazyHTML.attribute(node, "value"))}
    end)
  end

  defp post(view, inputs, seen, at, words) do
    params =
      inputs
      |> Map.put(at, words)
      |> Map.merge(%{"_target" => [at], "_bp_seen" => Jason.encode!(seen)})

    EditorPost.hook(view, "autosave", params)
  end

  # A's form holds `sections` (A's unsaved list): A's save did not land.
  defp dirty(a, sections) do
    :sys.replace_state(a.pid, fn st ->
      update_in(st.socket.assigns, fn as ->
        Map.merge(as, %{
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["sections"]),
          save_status: "Save failed",
          editor_form: Map.put(as.editor_form, "sections", sections)
        })
      end)
    end)
  end

  for shape <- [:list, :map], surface <- [:desk, :studio] do
    @surface surface

    # B's change to s1's meta.items; A dirty in s2's heading, then A's stale
    # post of it. `want` is s1's items in the form and the store after.
    for {name, theirs, want} <- [
          {"O-reorder", ~w(b a), [{"b", "lb"}, {"a", "la"}]},
          {"O-add", ~w(a d b), [{"a", "la"}, {"d", "ld"}, {"b", "lb"}]},
          {"O-remove", ~w(a), [{"a", "la"}]}
        ] do
      @theirs theirs
      @want want

      @tag shape: shape
      test "#{name} #{shape} #{surface}: B's change to s1's meta.items stands after A's post",
           c do
        store(c, [section("s1", [item("a"), item("b")]), section("s2", [item("c")])])
        a = tab(c, @surface)
        s = seen(a)
        inputs = drawn(a)
        dirty(a, [section("s1", [item("a"), item("b")]), section("s2", [item("c")], "hs2 A")])

        store(c, [section("s1", Enum.map(@theirs, &item/1)), section("s2", [item("c")])])

        assert eventually(fn ->
                 render(a) &&
                   form(a) == [
                     {"s1", "hs1", "ts1", @want},
                     {"s2", "hs2 A", "ts2", [{"c", "lc"}]}
                   ]
               end),
               "A's form #{inspect(form(a))}"

        post(a, inputs, s, @h1, "hs2 AX")
        render(a)

        assert eventually(fn ->
                 stored(c) == [
                   {"s1", "hs1", "ts1", @want},
                   {"s2", "hs2 AX", "ts2", [{"c", "lc"}]}
                 ]
               end),
               "stored #{inspect(stored(c))}"
      end
    end

    # A typed in the item B removed: it leaves A's form, and A's words are in
    # the banner under the input A's page drew for it.
    @tag shape: shape
    test "O-remove-typed #{shape} #{surface}: A's words in the item B removed go to the banner",
         c do
      store(c, [section("s1", [item("a"), item("b")]), section("s2", [item("c")])])
      a = tab(c, @surface)
      _ = seen(a)

      [input] =
        for {n, "lb"} <- drawn(a), String.ends_with?(n, ".label"), do: n

      dirty(a, [section("s1", [item("a"), item("b", "lb A")]), section("s2", [item("c")])])
      store(c, [section("s1", [item("a")]), section("s2", [item("c")])])

      assert eventually(fn ->
               render(a) &&
                 form(a) == [
                   {"s1", "hs1", "ts1", [{"a", "la"}]},
                   {"s2", "hs2", "ts2", [{"c", "lc"}]}
                 ]
             end),
             "A's form #{inspect(form(a))}"

      lost = assigns(a)[:editor_rt_clash] || %{}
      assert lost[{:lost, input}] == ["lb A"], "#{input}: #{inspect(lost)}"
    end

    # A changed the object's title and B moved its items: both stand.
    @tag shape: shape
    test "O-title #{shape} #{surface}: A's title and B's move in one object both stand", c do
      store(c, [section("s1", [item("a"), item("b")]), section("s2", [item("c")])])
      a = tab(c, @surface)
      _ = seen(a)
      dirty(a, [section("s1", [item("a"), item("b")], nil, "ts1 A"), section("s2", [item("c")])])

      store(c, [section("s1", [item("b"), item("a")]), section("s2", [item("c")])])

      assert eventually(fn ->
               render(a) &&
                 form(a) == [
                   {"s1", "hs1", "ts1 A", [{"b", "lb"}, {"a", "la"}]},
                   {"s2", "hs2", "ts2", [{"c", "lc"}]}
                 ]
             end),
             "A's form #{inspect(form(a))}"
    end
  end

  test "RemovedRows inside an object in a row, two objects down" do
    o = fn k, kids -> %{"_key" => k, "v" => k, "box" => %{"in" => %{"kids" => kids}}} end
    leaf = fn k -> %{"_key" => k, "v" => k} end
    base = [o.("s", [leaf.("a"), leaf.("b"), leaf.("x")])]
    mine = [o.("s", [leaf.("a"), %{leaf.("b") | "v" => "b A"}, leaf.("x")])]
    theirs = [o.("s", [leaf.("x"), leaf.("n"), leaf.("a")])]

    {rows, lost} = RemovedRows.drop("rows", mine, base, theirs)
    assert lost == [{"doc[rows][0].box.in.kids[1].v", ["b A"]}]
    rows = rows |> RemovedRows.add(base, theirs) |> RemovedRows.order(base, theirs)
    assert [%{"box" => %{"in" => %{"kids" => kids}}}] = rows
    assert Enum.map(kids, & &1["_key"]) == ~w(x n a)
  end

  test "RemovedRows: a row B moved between two objects' lists is not added or dropped" do
    o = fn k, kids -> %{"_key" => k, "box" => %{"kids" => kids}} end
    leaf = fn k -> %{"_key" => k, "v" => k} end
    base = [o.("s", [leaf.("a"), leaf.("x")]), o.("t", [leaf.("c")])]
    theirs = [o.("s", [leaf.("a")]), o.("t", [leaf.("c"), leaf.("x")])]

    {rows, lost} = RemovedRows.drop("rows", base, base, theirs)
    assert lost == []
    rows = rows |> RemovedRows.add(base, theirs) |> RemovedRows.order(base, theirs)
    kids = Enum.map(rows, fn r -> Enum.map(r["box"]["kids"], & &1["_key"]) end)
    # Kept as it was, so the result is not theirs and the clash stays.
    assert kids == [~w(a x), ~w(c)]
  end
end
