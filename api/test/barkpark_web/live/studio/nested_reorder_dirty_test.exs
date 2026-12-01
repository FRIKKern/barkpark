defmodule BarkparkWeb.Studio.NestedReorderDirtyTest do
  @moduledoc """
  task-8174ce427cd803b3 (#31254 review, probe Q8b). A's save of a change in
  a keyed list of sections did not land, so `sections` is one of A's unsaved
  fields. B moves the items inside a section and saves. A's form kept each
  section as A had it, its items in the old order
  (`RemovedRows.order/3` read the outer list only), and A's next post wrote
  that order back: B's move was lost, and the post cleared the banner.

  Now a list inside a row A and B both hold takes B's order too, when A kept
  the base's order there; A's words stay. A list A reordered itself keeps
  A's order.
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
    test "Q8b #{shape} #{surface}: B moves s1's items, A dirty in s2's heading: A's next post keeps B's order",
         c do
      store(c, [section("s1", [item("a"), item("b")]), section("s2", [item("c")])])
      a = tab(c, @surface)
      s = seen(a)
      inputs = drawn(a)
      dirty(a, [section("s1", [item("a"), item("b")]), section("s2", [item("c")], "hs2 A")])

      store(c, [section("s1", [item("b"), item("a")]), section("s2", [item("c")])])

      assert eventually(fn ->
               render(a) &&
                 form(a) == [
                   {"s1", "hs1", [{"b", "lb"}, {"a", "la"}]},
                   {"s2", "hs2 A", [{"c", "lc"}]}
                 ]
             end),
             "A's form #{inspect(form(a))}"

      post(a, inputs, s, @h1, "hs2 AX")
      render(a)

      assert eventually(fn ->
               stored(c) == [
                 {"s1", "hs1", [{"b", "lb"}, {"a", "la"}]},
                 {"s2", "hs2 AX", [{"c", "lc"}]}
               ]
             end),
             "stored #{inspect(stored(c))}"
    end

    @tag shape: shape
    test "Q8c #{shape} #{surface}: B moves the sections and s1's items, A typed in an item of s1",
         c do
      store(c, [section("s1", [item("a"), item("b")]), section("s2", [item("c")])])
      a = tab(c, @surface)
      _ = seen(a)
      dirty(a, [section("s1", [item("a", "la A"), item("b")]), section("s2", [item("c")])])

      store(c, [section("s2", [item("c")]), section("s1", [item("b"), item("a")])])

      assert eventually(fn ->
               render(a) &&
                 form(a) == [
                   {"s2", "hs2", [{"c", "lc"}]},
                   {"s1", "hs1", [{"b", "lb"}, {"a", "la A"}]}
                 ]
             end),
             "A's form #{inspect(form(a))}"
    end

    # A moved s1's items itself and that save did not land: A's order is
    # A's change, and B's move of them does not undo it; the banner says so.
    @tag shape: shape
    test "control #{shape} #{surface}: items A moved itself keep A's order", c do
      store(c, [section("s1", [item("a"), item("b"), item("x")]), section("s2", [item("c")])])
      a = tab(c, @surface)
      _ = seen(a)
      dirty(a, [section("s1", [item("x"), item("a"), item("b")]), section("s2", [item("c")])])

      store(c, [section("s1", [item("b"), item("a"), item("x")]), section("s2", [item("c")])])

      assert eventually(fn -> render(a) && assigns(a)[:doc_conflict] == true end)
      assert [{"s1", _, [{"x", _}, {"a", _}, {"b", _}]}, _] = form(a)
    end
  end

  describe "RemovedRows.order/3 inside rows" do
    defp n(k, kids), do: %{"_key" => k, "v" => k, "kids" => kids}
    defp shape(rows), do: for(r <- rows, do: {r["_key"], r["v"], shape(r["kids"] || [])})

    test "two levels down, each list takes theirs' order and A's words stay" do
      base = [n("s", [n("a", [n("x", []), n("y", [])]), n("b", [])])]
      mine = [n("s", [%{n("a", [n("x", []), n("y", [])]) | "v" => "a A"}, n("b", [])])]
      theirs = [n("s", [n("b", []), n("a", [n("y", []), n("x", [])])])]

      assert shape(RemovedRows.order(mine, base, theirs)) ==
               [{"s", "s", [{"b", "b", []}, {"a", "a A", [{"y", "y", []}, {"x", "x", []}]}]}]
    end

    test "an inner list A reordered, a keyless one, and a row only A holds keep A's" do
      base = [n("s", [n("a", []), n("b", [])])]
      theirs = [n("s", [n("b", []), n("a", [])])]
      a_moved = [n("s", [n("b", []), n("a", [])]) |> Map.put("v", "A")]
      assert RemovedRows.order(a_moved, base, [n("s", [n("a", []), n("b", [])])]) == a_moved

      keyless = fn l -> [%{"_key" => "s", "kids" => Enum.map(l, &%{"v" => &1})}] end

      assert RemovedRows.order(keyless.(~w(1 2)), keyless.(~w(1 2)), keyless.(~w(2 1))) ==
               keyless.(~w(1 2))

      only_a = [n("t", [n("a", []), n("b", [])])]
      assert RemovedRows.order(only_a ++ base, base, theirs) |> hd() == hd(only_a)
    end

    # A row's rich text is Portable Text: its blocks and spans are left as A
    # has them, never moved in A's open editor.
    test "a row's Portable Text is not reordered" do
      sp = fn k, t -> %{"_type" => "span", "_key" => k, "text" => t, "marks" => []} end

      blk = fn k, kids ->
        %{"_type" => "block", "_key" => k, "markDefs" => [], "children" => kids}
      end

      row = fn body -> %{"_key" => "r1", "v" => "r1", "body" => body} end

      base = [row.([blk.("k1", [sp.("s1", "one "), sp.("s2", "two")]), blk.("k2", [])])]
      mine = [row.([blk.("k1", [sp.("s1", "one A "), sp.("s2", "two")]), blk.("k2", [])])]
      theirs = [row.([blk.("k2", []), blk.("k1", [sp.("s2", "two"), sp.("s1", "one ")])])]

      assert RemovedRows.order(mine, base, theirs) == mine
    end
  end
end
