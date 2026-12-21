defmodule BarkparkWeb.Studio.TopObjectListDirtyTest do
  @moduledoc """
  task-d57d28d8d8ba2363 (#31732 review). The document has an object field
  (`meta`) at its top level, with keyed lists in it. A's save of a change
  in one of them did not land, so `meta` is one of A's unsaved fields. B
  moves, adds or removes an item in `meta.items` and saves. The list both
  changed clashes (`UnsavedObjects.merge/8`), so A's form kept the items
  as A had them, and `RemovedRows` walked lists in rows and in objects in
  rows, never a top-level object. A's next post wrote them back.

  Now a top-level object A, the base and theirs all hold is walked too:
  each list in it is read as its own list. A key in two of its lists (a
  move between them) is not added or dropped, so the field keeps its clash.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText, only: [eventually: 1, setup_doc: 1]
  import BarkparkWeb.RowRejoinPage, only: [tab: 2, assigns: 1]
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.StudioLive.RemovedRows

  @moduletag :studio_live

  setup %{conn: conn} = ctx do
    c = setup_doc(conn)

    item = %{
      "type" => "composite",
      "name" => "item",
      "title" => "Item",
      "fields" => [%{"name" => "label", "title" => "Label", "type" => "string"}]
    }

    of = if(ctx[:shape] == :list, do: [item], else: item)

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{
        "name" => "meta",
        "title" => "Meta",
        "type" => "composite",
        "fields" => [
          %{"name" => "title", "title" => "Title", "type" => "string"},
          %{"name" => "items", "title" => "Items", "type" => "arrayOf", "of" => of},
          %{"name" => "more", "title" => "More", "type" => "arrayOf", "of" => of}
        ]
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "TopObject", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp item(k, label \\ nil), do: %{"_type" => "item", "_key" => k, "label" => label || "l" <> k}

  defp meta(items, more \\ [], title \\ "tm"),
    do: %{"title" => title, "items" => items, "more" => more}

  defp store(c, meta) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"meta" => meta}},
        "production"
      )
  end

  # The object as {title, [{item key, label}], [{key, label}]}.
  defp brief(nil), do: nil

  defp brief(m) do
    rows = fn l -> for i <- l || [], do: {i["_key"], i["label"]} end
    {m["title"], rows.(m["items"]), rows.(m["more"])}
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    brief(doc.content["meta"])
  end

  defp form(a), do: brief(assigns(a).editor_form["meta"])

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

  # The input A's page draws holding `value`.
  defp input(inputs, value) do
    [name] = for {n, ^value} <- inputs, do: n
    name
  end

  defp post(view, inputs, seen, at, words) do
    params =
      inputs
      |> Map.put(at, words)
      |> Map.merge(%{"_target" => [at], "_bp_seen" => Jason.encode!(seen)})

    EditorPost.hook(view, "autosave", params)
  end

  # A's form holds `meta` (A's unsaved object): A's save did not land.
  defp dirty(a, meta) do
    :sys.replace_state(a.pid, fn st ->
      update_in(st.socket.assigns, fn as ->
        Map.merge(as, %{
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["meta"]),
          save_status: "Save failed",
          editor_form: Map.put(as.editor_form, "meta", meta)
        })
      end)
    end)
  end

  for shape <- [:list, :map], surface <- [:desk, :studio] do
    @surface surface

    # B's change to meta.items; A typed in c (same list), then A's stale post
    # of it. `want` is the items in the form after B's save.
    for {name, theirs, want} <- [
          {"T-reorder", ~w(b a c), [{"b", "lb"}, {"a", "la"}, {"c", "lc A"}]},
          {"T-add", ~w(a d b c), [{"a", "la"}, {"d", "ld"}, {"b", "lb"}, {"c", "lc A"}]},
          {"T-remove", ~w(a c), [{"a", "la"}, {"c", "lc A"}]}
        ] do
      @theirs theirs
      @want want

      @tag shape: shape
      test "#{name} #{shape} #{surface}: B's change to meta.items stands after A's post", c do
        store(c, meta([item("a"), item("b"), item("c")]))
        a = tab(c, @surface)
        s = seen(a)
        inputs = drawn(a)
        at = input(inputs, "lc")
        dirty(a, meta([item("a"), item("b"), item("c", "lc A")]))

        store(c, meta(Enum.map(@theirs, &item/1)))

        assert eventually(fn -> render(a) && form(a) == {"tm", @want, []} end),
               "A's form #{inspect(form(a))}"

        post(a, inputs, s, at, "lc AX")
        render(a)

        want = for {k, l} <- @want, do: {k, if(k == "c", do: "lc AX", else: l)}

        assert eventually(fn -> stored(c) == {"tm", want, []} end),
               "stored #{inspect(stored(c))}"
      end
    end

    # A typed in the item B removed: it leaves A's form, and A's words are in
    # the banner under the input A's page drew for it.
    @tag shape: shape
    test "T-remove-typed #{shape} #{surface}: A's words in the item B removed go to the banner",
         c do
      store(c, meta([item("a"), item("b")]))
      a = tab(c, @surface)
      _ = seen(a)
      at = input(drawn(a), "lb")
      dirty(a, meta([item("a"), item("b", "lb A")]))

      store(c, meta([item("a")]))

      assert eventually(fn -> render(a) && form(a) == {"tm", [{"a", "la"}], []} end),
             "A's form #{inspect(form(a))}"

      lost = assigns(a)[:editor_rt_clash] || %{}
      assert lost[{:lost, at}] == ["lb A"], "#{at}: #{inspect(lost)}"
    end

    # B moved b from meta.items to meta.more, A typed in c: a move between
    # lists is not merged. A's form keeps A's lists whole, with the clash:
    # `more` A did not change is not taken alone, or b is in both.
    @tag shape: shape
    test "T-move #{shape} #{surface}: B moved b between the object's lists: kept, with the clash",
         c do
      store(c, meta([item("a"), item("b"), item("c")]))
      a = tab(c, @surface)
      _ = seen(a)
      dirty(a, meta([item("a"), item("b"), item("c", "lc A")]))

      store(c, meta([item("a"), item("c")], [item("b")]))

      assert eventually(fn -> render(a) && assigns(a)[:doc_conflict] == true end),
             "no clash: #{inspect(form(a))}"

      {"tm", items, more} = form(a)
      assert items == [{"a", "la"}, {"b", "lb"}, {"c", "lc A"}]
      # b is in one list, never in both (task-e0acb28ac4dcad3e).
      assert more == []
      assert "meta" in assigns(a).editor_clash_fields
    end

    @tag shape: shape
    test "T-move #{shape} #{surface}: existing duplicate x in A still blocks newly moved b",
         c do
      store(c, meta([item("x"), item("b"), item("c")], [item("x")]))
      a = tab(c, @surface)
      _ = seen(a)
      dirty(a, meta([item("x"), item("b"), item("c", "lc A")], [item("x")]))

      store(c, meta([item("x"), item("c")], [item("x"), item("b")]))

      assert eventually(fn -> render(a) && assigns(a)[:doc_conflict] == true end),
             "no clash: #{inspect(form(a))}"

      {"tm", items, more} = form(a)
      assert items == [{"x", "lx"}, {"b", "lb"}, {"c", "lc A"}]
      assert more == [{"x", "lx"}]
      assert "meta" in assigns(a).editor_clash_fields
    end
  end

  test "RemovedRows walks a top-level object's lists, and its nested objects" do
    n = fn k -> %{"_key" => k, "v" => k} end
    base = %{"t" => "x", "items" => [n.("a"), n.("b"), n.("c")], "in" => %{"l" => [n.("p")]}}
    mine = %{base | "items" => [n.("a"), n.("b"), %{n.("c") | "v" => "c A"}]}

    theirs = %{
      base
      | "items" => [n.("c"), n.("d"), n.("a")],
        "in" => %{"l" => [n.("p"), n.("q")]}
    }

    {rows, lost} = RemovedRows.drop("meta", mine, base, theirs)
    assert lost == []
    rows = rows |> RemovedRows.add(base, theirs) |> RemovedRows.order(base, theirs)
    assert Enum.map(rows["items"], & &1["v"]) == ["c A", "d", "a"]
    assert Enum.map(rows["in"]["l"], & &1["_key"]) == ~w(p q)
    assert rows["t"] == "x"
  end
end
