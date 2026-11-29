defmodule BarkparkWeb.Studio.AutosaveBufferFollowsMergeTest do
  @moduledoc """
  task-6358266bc9c536fd. B saves a row's note A's tab has not heard of yet.
  A autosaves another row: the save keeps B's note (`ObjectRebase`) and the
  socket's base moves to the saved row, but A's form buffer kept the old
  note. A's next post (an autosave, or a press such as removing a row) sent
  the old note, which read as A's edit of B's, and B's note was lost.

  The buffer now follows the merge (`MergedRows`): a keyed row's subfield
  the post left as the base had it takes what the save wrote.

  Found by rev-c on #29460 (E13, E15).
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  setup %{conn: conn} = ctx do
    c = setup_doc(conn)

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [%{"name" => "note", "title" => "Note", "type" => "string"}]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      # `of` as a list of members, or as the one member (`SchemaDefinition`).
      %{
        "name" => "rows",
        "title" => "Rows",
        "type" => "arrayOf",
        "of" => if(ctx[:shape] == :map, do: row, else: [row])
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )

    store(c, [row("r1"), row("r2"), row("r3")])
    c
  end

  defp row(key, note \\ nil), do: %{"_type" => "row", "_key" => key, "note" => note || "n" <> key}

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  # B's save, its broadcast held back: A's tab has not heard of it.
  defp b_saves_unheard(c, rows) do
    Broadcast.claim_deferred_queue()
    {:ok, _} = Barkpark.Repo.transaction(fn -> store(c, rows) end)
  end

  defp notes(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    Enum.map(doc.content["rows"], &{&1["_key"], &1["note"]})
  end

  defp tab(c, surface) do
    path =
      case surface do
        :desk -> "#{c.root}/_desk/#{c.type};#{c.id}"
        :studio -> "#{c.root}/#{c.type}/#{c.id}"
      end

    {:ok, view, _html} = live(c.conn, path, on_error: :warn)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  # The form's inputs as the page posts them, with the row marks.
  defp drawn(view) do
    html = render(view)

    inputs =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
      |> Enum.reject(&(LazyHTML.attribute(&1, "type") in [["checkbox"], ["radio"]]))
      |> Map.new(fn node ->
        [name] = LazyHTML.attribute(node, "name")
        {name, List.first(LazyHTML.attribute(node, "value")) || LazyHTML.text(node)}
      end)

    marks =
      for mark <- ~w(_bp_row_at _bp_row_drew),
          values = Regex.scan(~r/name="#{mark}\[\]" value="([^"]*)"/, html),
          values != [],
          into: %{},
          do: {mark, Enum.map(values, fn [_, v] -> String.replace(v, "&quot;", "\"") end)}

    {inputs, marks}
  end

  defp a_posts(a, set, how \\ "autosave") do
    {inputs, marks} = drawn(a)

    params =
      inputs
      |> Map.merge(set)
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(marks)
      |> Map.put("_target", [hd(Map.keys(set))])
      # As the page posts it: it numbers every value it shows.
      |> Map.put("_bp_seen", Jason.encode!(%{"v" => 2}))

    EditorPost.hook(a, how, params)
  end

  defp remove(a, index) do
    EditorPost.press(a, "array_op", %{
      "action" => "remove_row",
      "field" => "rows",
      "path" => "doc[rows]",
      "member" => "row",
      "index" => index
    })
  end

  defp shown(a, name), do: a |> drawn() |> elem(0) |> Map.get(name)

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns
  defp held?(view), do: assigns(view)[:editor_text_paused] == ["rows"]

  defp settle(a) do
    Broadcast.flush_deferred_broadcasts()
    _ = render(a)
  end

  for shape <- [:list, :map], surface <- [:desk, :studio] do
    @surface surface

    @tag shape: shape
    test "#{shape}-of #{surface}: A autosaves r1 twice over B's unheard r3 note: B's note kept (E15)",
         c do
      a = tab(c, @surface)
      b_saves_unheard(c, [row("r1"), row("r2"), row("r3", "B3")])

      a_posts(a, %{"doc[rows][0].note" => "A1"})
      assert notes(c) == [{"r1", "A1"}, {"r2", "nr2"}, {"r3", "B3"}]
      # On main: the buffer still held nr3.
      assert shown(a, "doc[rows][2].note") == "B3"

      a_posts(a, %{"doc[rows][0].note" => "A12"})
      settle(a)
      assert notes(c) == [{"r1", "A12"}, {"r2", "nr2"}, {"r3", "B3"}]
    end

    @tag shape: shape
    test "#{shape}-of #{surface}: A autosaves r1, then removes r2, over B's unheard r3 note: B's note kept (E13)",
         c do
      a = tab(c, @surface)
      b_saves_unheard(c, [row("r1"), row("r2"), row("r3", "B3")])

      a_posts(a, %{"doc[rows][0].note" => "A1"})
      remove(a, "1")
      settle(a)
      assert notes(c) == [{"r1", "A1"}, {"r3", "B3"}]
    end
  end

  for shape <- [:list, :map], surface <- [:desk, :studio] do
    @surface surface

    # task-848d80ae74a5661b. The caret sits in r3's note, so the page still
    # shows nr3, and A types there: A's words typed on nr3.
    @tag shape: shape
    test "#{shape}-of #{surface}: A types in r3's note, which still shows nr3 after the follow: held, B's note kept; a Save writes A's",
         c do
      a = tab(c, @surface)
      b_saves_unheard(c, [row("r1"), row("r2"), row("r3", "B3")])
      a_posts(a, %{"doc[rows][0].note" => "A1"})

      a_posts(a, %{"doc[rows][2].note" => "nr3X"})
      settle(a)
      # On main and before this: nr3X written over B3, no banner.
      assert notes(c) == [{"r1", "A1"}, {"r2", "nr2"}, {"r3", "B3"}]
      assert held?(a)
      assert render(a) =~ "doc-conflict-banner"
      assert Enum.at(assigns(a).editor_form["rows"], 2)["note"] == "nr3X"

      a_posts(a, %{"doc[rows][2].note" => "nr3XY"})
      assert notes(c) == [{"r1", "A1"}, {"r2", "nr2"}, {"r3", "B3"}]
      assert held?(a)

      a_posts(a, %{"doc[rows][2].note" => "nr3XY"}, "save")
      assert eventually(fn -> notes(c) == [{"r1", "A1"}, {"r2", "nr2"}, {"r3", "nr3XY"}] end)
    end
  end

  for surface <- [:desk, :studio] do
    @surface surface

    # Ruled (a): the page reports no number for a row string, so typing on
    # B3 cannot be told from typing on nr3. A spare banner, showing B's
    # text, never a loss; a Save writes A's. Page-side numbers would tell
    # (task-9e72690c5d653446).
    test "#{surface}: A types on B3 once the page shows it: held all the same, a Save writes it",
         c do
      a = tab(c, @surface)
      b_saves_unheard(c, [row("r1"), row("r2"), row("r3", "B3")])
      a_posts(a, %{"doc[rows][0].note" => "A1"})

      a_posts(a, %{"doc[rows][2].note" => "B3X"})
      settle(a)
      assert notes(c) == [{"r1", "A1"}, {"r2", "nr2"}, {"r3", "B3"}]
      assert held?(a)

      a_posts(a, %{"doc[rows][2].note" => "B3X"}, "save")
      assert eventually(fn -> notes(c) == [{"r1", "A1"}, {"r2", "nr2"}, {"r3", "B3X"}] end)
    end

    test "#{surface}: a note A changed in the same post keeps A's in the buffer", c do
      a = tab(c, @surface)
      b_saves_unheard(c, [row("r1"), row("r2"), row("r3", "B3")])

      a_posts(a, %{"doc[rows][0].note" => "A1", "doc[rows][2].note" => "A3"})
      assert notes(c) == [{"r1", "A1"}, {"r2", "nr2"}, {"r3", "A3"}]
      assert shown(a, "doc[rows][2].note") == "A3"

      a_posts(a, %{"doc[rows][0].note" => "A12"})
      settle(a)
      assert notes(c) == [{"r1", "A12"}, {"r2", "nr2"}, {"r3", "A3"}]
    end

    # LiveView leaves a focused input alone: with the caret in r3's note,
    # the page never draws B3 and posts nr3 again.
    test "#{surface}: the caret sits in r3's note, so the page still posts nr3: B's note kept",
         c do
      a = tab(c, @surface)
      b_saves_unheard(c, [row("r1"), row("r2"), row("r3", "B3")])

      a_posts(a, %{"doc[rows][0].note" => "A1"})
      a_posts(a, %{"doc[rows][0].note" => "A12", "doc[rows][2].note" => "nr3"})
      a_posts(a, %{"doc[rows][0].note" => "A123", "doc[rows][2].note" => "nr3"})
      settle(a)
      assert notes(c) == [{"r1", "A123"}, {"r2", "nr2"}, {"r3", "B3"}]
    end

    test "#{surface}: once the page posts B3, A's later nr3 there is A's edit", c do
      a = tab(c, @surface)
      b_saves_unheard(c, [row("r1"), row("r2"), row("r3", "B3")])

      a_posts(a, %{"doc[rows][0].note" => "A1"})
      a_posts(a, %{"doc[rows][0].note" => "A12"})
      a_posts(a, %{"doc[rows][2].note" => "nr3"})
      settle(a)
      assert notes(c) == [{"r1", "A12"}, {"r2", "nr2"}, {"r3", "nr3"}]
    end

    test "#{surface}: with no write from B, autosaves leave the other rows as drawn", c do
      a = tab(c, @surface)

      a_posts(a, %{"doc[rows][0].note" => "A1"})
      assert shown(a, "doc[rows][2].note") == "nr3"

      a_posts(a, %{"doc[rows][0].note" => "A12"})
      settle(a)
      assert notes(c) == [{"r1", "A12"}, {"r2", "nr2"}, {"r3", "nr3"}]
    end
  end
end
