defmodule BarkparkWeb.Studio.NestedAddRemoveDirtyTest do
  @moduledoc """
  task-31ae84365977189e (gap probes after #31257, N-add and N-remove). A's
  save of a change in a keyed list of sections did not land, so `sections`
  is one of A's unsaved fields. B adds an item to a section, or removes
  one, and saves. A's form kept each section's items as A had them
  (`RemovedRows.drop/4` and `add/3` read the outer list only), and A's next
  post wrote them back: B's item was gone, or the one B removed was back,
  and the post cleared the banner.

  Now a list inside a row A, the base and theirs all hold loses the items
  B removed and takes the ones B added, as the outer list does; A's words
  in an item B removed go to the banner.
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
        %{"name" => "items", "title" => "Items", "type" => "arrayOf", "of" => item}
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

  defp section(k, items, heading \\ nil),
    do: %{"_type" => "section", "_key" => k, "heading" => heading || "h" <> k, "items" => items}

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
        do: {s["_key"], s["heading"], for(i <- s["items"] || [], do: {i["_key"], i["label"]})}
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

    @tag shape: shape
    test "N-add #{shape} #{surface}: B adds an item to s1, A dirty in s2's heading: B's item stays",
         c do
      store(c, [section("s1", [item("a"), item("b")]), section("s2", [item("c")])])
      a = tab(c, @surface)
      s = seen(a)
      inputs = drawn(a)
      dirty(a, [section("s1", [item("a"), item("b")]), section("s2", [item("c")], "hs2 A")])

      store(c, [
        section("s1", [item("a"), item("d", "ld B"), item("b")]),
        section("s2", [item("c")])
      ])

      want = [{"a", "la"}, {"d", "ld B"}, {"b", "lb"}]

      assert eventually(fn ->
               render(a) && form(a) == [{"s1", "hs1", want}, {"s2", "hs2 A", [{"c", "lc"}]}]
             end),
             "A's form #{inspect(form(a))}"

      post(a, inputs, s, @h1, "hs2 AX")
      render(a)

      assert eventually(fn ->
               stored(c) == [{"s1", "hs1", want}, {"s2", "hs2 AX", [{"c", "lc"}]}]
             end),
             "stored #{inspect(stored(c))}"
    end

    @tag shape: shape
    test "N-remove #{shape} #{surface}: B removes an item of s1, A dirty in s2's heading: it stays gone",
         c do
      store(c, [section("s1", [item("a"), item("b")]), section("s2", [item("c")])])
      a = tab(c, @surface)
      s = seen(a)
      inputs = drawn(a)
      dirty(a, [section("s1", [item("a"), item("b")]), section("s2", [item("c")], "hs2 A")])

      store(c, [section("s1", [item("a")]), section("s2", [item("c")])])

      assert eventually(fn ->
               render(a) &&
                 form(a) == [{"s1", "hs1", [{"a", "la"}]}, {"s2", "hs2 A", [{"c", "lc"}]}]
             end),
             "A's form #{inspect(form(a))}"

      post(a, inputs, s, @h1, "hs2 AX")
      render(a)

      assert eventually(fn ->
               stored(c) == [{"s1", "hs1", [{"a", "la"}]}, {"s2", "hs2 AX", [{"c", "lc"}]}]
             end),
             "stored #{inspect(stored(c))}"
    end

    # B moves an item from one section to another (rev-29478's L1c): it
    # leaves s1 and lands in s2, once.
    @tag shape: shape
    test "L1c #{shape} #{surface}: B moves b from s1 to s2, A dirty in s2's heading: b is in s2 only",
         c do
      store(c, [section("s1", [item("a"), item("b")]), section("s2", [item("c")])])
      a = tab(c, @surface)
      s = seen(a)
      inputs = drawn(a)
      dirty(a, [section("s1", [item("a"), item("b")]), section("s2", [item("c")], "hs2 A")])

      store(c, [section("s1", [item("a")]), section("s2", [item("b"), item("c")])])

      s1 = [{"a", "la"}]
      s2 = [{"b", "lb"}, {"c", "lc"}]

      assert eventually(fn ->
               render(a) && form(a) == [{"s1", "hs1", s1}, {"s2", "hs2 A", s2}]
             end),
             "A's form #{inspect(form(a))}"

      post(a, inputs, s, @h1, "hs2 AX")
      render(a)

      assert eventually(fn -> stored(c) == [{"s1", "hs1", s1}, {"s2", "hs2 AX", s2}] end),
             "stored #{inspect(stored(c))}"
    end

    # A typed in the item B removed: it stays gone, and A's words are in the
    # banner, under the item's input on A's page.
    @tag shape: shape
    test "N-remove-typed #{shape} #{surface}: A's words in the item B removed go to the banner",
         c do
      store(c, [section("s1", [item("a"), item("b")]), section("s2", [item("c")])])
      a = tab(c, @surface)
      _ = seen(a)
      dirty(a, [section("s1", [item("a"), item("b", "lb A")]), section("s2", [item("c")])])

      store(c, [section("s1", [item("a")]), section("s2", [item("c")])])

      assert eventually(fn ->
               render(a) &&
                 form(a) == [{"s1", "hs1", [{"a", "la"}]}, {"s2", "hs2", [{"c", "lc"}]}]
             end),
             "A's form #{inspect(form(a))}"

      assert assigns(a)[:doc_conflict] == true
      lost = assigns(a)[:editor_rt_clash] || %{}
      assert lost[{:lost, "doc[sections][0].items[1].label"}] == ["lb A"], inspect(lost)
    end
  end

  describe "RemovedRows.drop/4 and add/3 inside rows" do
    defp n(k, kids, v \\ nil), do: %{"_key" => k, "v" => v || k, "kids" => kids}
    defp shape(rows), do: for(r <- rows, do: {r["_key"], r["v"], shape(r["kids"] || [])})

    test "two levels down: B's removals and additions stand, A's words in a removed one are named" do
      base = [n("s", [n("a", [n("x", []), n("y", [])]), n("b", [])])]
      mine = [n("s", [n("a", [n("x", []), n("y", [], "y A")]), n("b", [])])]
      theirs = [n("s", [n("a", [n("x", []), n("z", [])]), n("b", [])])]

      {rows, lost} = RemovedRows.drop("rows", mine, base, theirs)
      assert lost == [{"doc[rows][0].kids[0].kids[1].v", ["y A"]}]
      rows = RemovedRows.add(rows, base, theirs)

      assert shape(rows) == [
               {"s", "s", [{"a", "a", [{"x", "x", []}, {"z", "z", []}]}, {"b", "b", []}]}
             ]
    end

    test "an item A added or removed inside a row stays so; a row only A holds is left alone" do
      base = [n("s", [n("a", []), n("b", [])])]
      theirs = [n("s", [n("a", []), n("b", [])])]
      mine = [n("s", [n("a", []), n("q", [])]), n("t", [n("a", [])])]

      {rows, []} = RemovedRows.drop("rows", mine, base, theirs)
      assert RemovedRows.add(rows, base, theirs) == mine
    end

    # A row's rich text is Portable Text: its spans are re-keyed as they are
    # typed, so the walk leaves it to `RichTextRemote`, as before.
    test "a row's Portable Text is not walked" do
      sp = fn k, t -> %{"_type" => "span", "_key" => k, "text" => t, "marks" => []} end

      blk = fn kids ->
        %{"_type" => "block", "_key" => "k1", "markDefs" => [], "children" => kids}
      end

      row = fn note, body -> %{"_key" => "r1", "note" => note, "body" => body} end

      base = [row.("n", [blk.([sp.("s1", "hello")])])]
      mine = [row.("n A", [blk.([sp.("s1", "hello A")])])]

      theirs = [
        row.("n", [blk.([sp.("s1", "hel"), sp.("s2", "lo B")]), %{blk.([]) | "_key" => "k2"}])
      ]

      {rows, []} = RemovedRows.drop("rows", mine, base, theirs)
      assert rows |> RemovedRows.add(base, theirs) |> RemovedRows.order(base, theirs) == mine
    end
  end
end
