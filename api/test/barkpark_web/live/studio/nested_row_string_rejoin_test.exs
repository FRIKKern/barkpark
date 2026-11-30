defmodule BarkparkWeb.Studio.NestedRowStringRejoinTest do
  @moduledoc """
  task-7248f171e93b95db. A string in an array inside a keyed row
  (`rows[i].items[j].label`): A's socket drops, B writes that label while A
  types in it, and A's page rejoins. The rejoin rule read top-level strings
  and one level of row strings (`RowStringRejoinTest`): the born push gave
  the nested label no number, and A's next post wrote A's words over B's
  with no banner.

  The posts are the old page's own: its drawn inputs with A's words, and
  `_bp_seen` as bp-array-focus.js `onBorn` leaves it after the new socket's
  born push (an input showing the pushed value takes the number; one
  showing other text 0).
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  import BarkparkWeb.RowRejoinPage,
    only: [tab: 2, drawn: 1, join_params: 1, rejoined: 3, assigns: 1, held?: 1]

  alias Barkpark.Content
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live
  @label "doc[rows][0].items[0].label"

  setup %{conn: conn} do
    c = setup_doc(conn)

    item = %{
      "type" => "composite",
      "name" => "item",
      "title" => "Item",
      "fields" => [%{"name" => "label", "title" => "Label", "type" => "string"}]
    }

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [
        %{"name" => "note", "title" => "Note", "type" => "string"},
        %{"name" => "items", "title" => "Items", "type" => "arrayOf", "of" => [item]}
      ]
    }

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "Nested rows",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => [row]}
          ]
        },
        "production"
      )

    c
  end

  defp doc(l1, l2 \\ "l2") do
    [
      %{
        "_type" => "row",
        "_key" => "r1",
        "note" => "n1",
        "items" => [
          %{"_type" => "item", "_key" => "i1", "label" => l1},
          %{"_type" => "item", "_key" => "i2", "label" => l2}
        ]
      }
    ]
  end

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  # The stored labels of row r1, as `{_key, label}`.
  defp labels(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    [%{"items" => items}] = doc.content["rows"]
    Enum.map(items, &{&1["_key"], &1["label"]})
  end

  defp seen(view, inputs) do
    assert_push_event(view, "bp:form-born", %{values: values, seqs: seqs}, 3_000)

    seqs
    |> Map.new(fn {name, seq} ->
      shown = Map.get(inputs, name)
      {name, if(is_nil(shown) or shown == values[name], do: seq, else: 0)}
    end)
    |> Map.put("v", 2)
    |> Jason.encode!()
  end

  defp a_posts(view, inputs, seen, how, words) do
    params =
      inputs
      |> Map.put(@label, words)
      |> Map.merge(%{"_target" => [@label], "_bp_seen" => seen})

    EditorPost.hook(view, how, params)
  end

  # B's write while A is away: through the store, or from a Studio page.
  defp b_writes(c, a, surface, who, label) do
    case who do
      :store ->
        GenServer.stop(a.pid, :normal)
        store(c, doc(label))

      :studio ->
        b = tab(c, surface)
        GenServer.stop(a.pid, :normal)
        params = drawn(b) |> Map.put(@label, label) |> Map.put("_target", [@label])
        EditorPost.hook(b, "autosave", params)
        assert eventually(fn -> hd(labels(c)) == {"i1", label} end)
    end
  end

  defp a_page(c, surface) do
    store(c, doc("l1"))
    a = tab(c, surface)
    {a, drawn(a), join_params(a)}
  end

  for surface <- [:desk, :studio], how <- ["autosave", "save"], who <- [:store, :studio] do
    @surface surface
    @how how

    test "#{surface} #{how} #{who}: B writes a nested label while A types in it away: B's kept, A held; a Save writes A's",
         c do
      {a, inputs, join} = a_page(c, @surface)
      b_writes(c, a, @surface, unquote(who), "lB")

      a2 = rejoined(c, @surface, join)
      seen = seen(a2, Map.put(inputs, @label, "l1 A"))
      a_posts(a2, inputs, seen, @how, "l1 A")

      # On main: "l1 A" written over B's, no banner.
      assert labels(c) == [{"i1", "lB"}, {"i2", "l2"}]
      assert held?(a2)
      assert render(a2) =~ "doc-conflict-banner"

      [%{"items" => [first | _]}] = assigns(a2).editor_form["rows"]
      assert first["label"] == "l1 A"

      # Typing on is held: the page still reports the number it kept.
      a_posts(a2, drawn(a2), seen, "autosave", "l1 AA")
      assert labels(c) == [{"i1", "lB"}, {"i2", "l2"}]
      assert held?(a2)

      a_posts(a2, drawn(a2), seen, "save", "l1 AA")
      assert eventually(fn -> labels(c) == [{"i1", "l1 AA"}, {"i2", "l2"}] end)
    end
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: a plain reconnect, the nested label shows B's value: typing saves, no banner",
         c do
      {a, _inputs, join} = a_page(c, @surface)
      b_writes(c, a, @surface, :store, "lB")

      a2 = rejoined(c, @surface, join)
      shown = drawn(a2)
      seen = seen(a2, shown)
      a_posts(a2, shown, seen, "autosave", "lB X")

      assert eventually(fn -> labels(c) == [{"i1", "lB X"}, {"i2", "l2"}] end)
      refute held?(a2)
      refute render(a2) =~ "doc-conflict-banner"
    end

    test "#{surface}: B puts an item in front and writes A's item: A's item held by its key",
         c do
      {a, inputs, join} = a_page(c, @surface)
      GenServer.stop(a.pid, :normal)
      [row] = doc("lB")
      i0 = %{"_type" => "item", "_key" => "i0", "label" => "l0"}
      store(c, [Map.update!(row, "items", &[i0 | &1])])

      a2 = rejoined(c, @surface, join)
      seen = seen(a2, Map.put(inputs, @label, "l1 A"))
      a_posts(a2, inputs, seen, "autosave", "l1 A")

      # Never A's words in B's new item i0, and B's write to i1 kept.
      assert labels(c) == [{"i0", "l0"}, {"i1", "lB"}, {"i2", "l2"}]
      assert held?(a2)
    end

    # Keyless items are not read, as keyless rows are not: B can swap them.
    test "#{surface}: B swaps two keyless items while A types in one: no rejoin hold, as before",
         c do
      keyless = fn l -> %{"_type" => "item", "label" => l} end
      [row] = doc("l1")
      store(c, [Map.put(row, "items", [keyless.("l1"), keyless.("l2")])])
      a = tab(c, @surface)
      {inputs, join} = {drawn(a), join_params(a)}
      GenServer.stop(a.pid, :normal)
      store(c, [Map.put(row, "items", [keyless.("l2"), keyless.("l1")])])

      a2 = rejoined(c, @surface, join)
      seen = seen(a2, Map.put(inputs, @label, "l1 A"))
      a_posts(a2, inputs, seen, "autosave", "l1 A")

      refute held?(a2)
    end

    # As a top-level row's string (`TextRejoin`, task-6496826d722a5a06): a
    # banner that was not needed, never words lost without one.
    test "#{surface}: A types in a nested label away, nobody else wrote: held, a Save writes A's",
         c do
      {a, inputs, join} = a_page(c, @surface)
      GenServer.stop(a.pid, :normal)

      a2 = rejoined(c, @surface, join)
      seen = seen(a2, Map.put(inputs, @label, "l1 A"))
      a_posts(a2, inputs, seen, "autosave", "l1 A")

      assert labels(c) == [{"i1", "l1"}, {"i2", "l2"}]
      assert held?(a2)

      a_posts(a2, drawn(a2), seen, "save", "l1 A")
      assert eventually(fn -> labels(c) == [{"i1", "l1 A"}, {"i2", "l2"}] end)
    end
  end
end
