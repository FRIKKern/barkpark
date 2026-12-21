defmodule BarkparkWeb.Studio.RowRtReorderDirtyTest do
  @moduledoc """
  task-cc82b4c07b5a8c1f (#31260, probe L4). A's save of a row's note did not
  land, so `rows` is one of A's unsaved fields. B moves the paragraphs of
  that row's rich text and saves. `RemovedRows.order/3` never reads a rich
  text's blocks (A's spans are re-keyed as A types), so A's form kept the
  old paragraph order, and A's next post of the note wrote it back: B's move
  was lost, with no banner.

  A rich text A did not type in (A's equals the base's) takes theirs, and
  A's editor is told of it. One A typed in keeps A's words.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText, only: [block: 2, eventually: 1, setup_doc: 1, words: 1]
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  setup %{conn: conn} = ctx do
    c = setup_doc(conn)

    row = %{
      "type" => "composite",
      "name" => "row",
      "title" => "Row",
      "fields" => [
        %{"name" => "rt", "title" => "rt", "type" => "richText"},
        %{"name" => "note", "title" => "Note", "type" => "string"}
      ]
    }

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{
        "name" => "rows",
        "title" => "Rows",
        "type" => "arrayOf",
        "of" => if(ctx[:shape] == :list, do: [row], else: row)
      }
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  @p1 block("p1", "one")
  @p2 block("p2", "two")

  defp row(rt, note), do: %{"_type" => "row", "_key" => "r1", "rt" => rt, "note" => note}

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
  end

  defp brief(rows), do: for(r <- rows || [], do: {r["_key"], words(r["rt"]), r["note"]})

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    brief(doc.content["rows"])
  end

  defp assigns(a), do: :sys.get_state(a.pid).socket.assigns
  defp form(a), do: brief(assigns(a).editor_form["rows"])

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

  # A's form holds `rows` (A's unsaved list): A's save did not land.
  defp dirty(a, rows) do
    :sys.replace_state(a.pid, fn st ->
      update_in(st.socket.assigns, fn as ->
        Map.merge(as, %{
          editor_dirty: true,
          editor_unsaved_keys: MapSet.new(["rows"]),
          save_status: "Save failed",
          editor_form: Map.put(as.editor_form, "rows", rows)
        })
      end)
    end)
  end

  # The `bp:rt-remote` values the page took so far: the newest number, and
  # the newest HTML per input name, as bp-rt-remote.js puts it in the editor.
  defp took(view, {seq, html} \\ {0, %{}}) do
    %{proxy: {ref, _topic, _}} = view

    receive do
      {^ref, {:push_event, "bp:rt-remote", %{values: values}}} ->
        took(
          view,
          Enum.reduce(values, {seq, html}, fn {name, v}, {s, h} ->
            {max(s, v.seq), if(v[:html], do: Map.put(h, name, v.html), else: h)}
          end)
        )

      {^ref, {:push_event, _ev, _payload}} ->
        took(view, {seq, html})
    after
      200 -> {seq, html}
    end
  end

  # The page's post as drawn, with `edit` put in and each rich text holding
  # what its editor shows: `shows` (the HTML it took, by the wrapper's own
  # input name), else the drawn value (`RowOrderStalePostTest`).
  defp page_post(view, {last, shows}, {name, value}, typed \\ %{}) do
    doc = view |> render() |> LazyHTML.from_fragment()
    attr = fn node, a -> List.first(LazyHTML.attribute(node, a)) || "" end

    outside =
      doc
      |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
      |> Enum.reject(&String.starts_with?(attr.(&1, "id"), "bp-rt-hidden-"))
      |> Enum.map(fn node ->
        value =
          if LazyHTML.tag(node) == ["textarea"],
            do: LazyHTML.text(node),
            else: attr.(node, "value")

        {attr.(node, "name"), value}
      end)

    wraps =
      for w <- LazyHTML.query(doc, "#editor-form [data-pt-subfield]") do
        sub = attr.(w, "data-pt-subfield")
        [hidden] = Enum.to_list(LazyHTML.query(w, ~s(input[id^="bp-rt-hidden-"])))
        was = attr.(hidden, "name")

        owner =
          for o <- LazyHTML.query(w, ~s(input[name="_bp_rt_owner[]"])) do
            case Jason.decode!(attr.(o, "value")) do
              [^was | rest] -> Jason.encode!([sub | rest])
              other -> Jason.encode!(other)
            end
          end

        shown = Map.get(typed, sub) || Map.get(shows, sub) || attr.(hidden, "value")
        {sub, shown, owner}
      end

    (outside ++ for({sub, v, _} <- wraps, do: {sub, v}) ++ [{name, value}])
    |> Enum.map_join("&", fn {k, v} -> URI.encode_www_form(k) <> "=" <> URI.encode_www_form(v) end)
    |> Plug.Conn.Query.decode()
    |> Map.merge(%{
      "_target" => name,
      "_bp_rt_owner" => Enum.flat_map(wraps, &elem(&1, 2)),
      "_bp_rt_seen" => for({sub, _, _} <- wraps, do: "#{sub}|#{last}")
    })
  end

  for shape <- [:list, :map], surface <- [:desk, :studio] do
    @surface surface

    @tag shape: shape
    test "L4 #{shape} #{surface}: B moves r1's paragraphs, A dirty in r1's note: B's order stands",
         c do
      store(c, [row([@p1, @p2], "n1")])
      a = tab(c, @surface)
      page = took(a)
      dirty(a, [row([@p1, @p2], "n1 A")])

      store(c, [row([@p2, @p1], "n1")])
      render(a)

      # A's page posts the note, its rich text as its editor shows it.
      {seq, shows} = took(a, page)
      EditorPost.change(a, page_post(a, {seq, shows}, {"doc[rows][0].note", "n1 AX"}))
      render(a)

      assert eventually(fn -> stored(c) == [{"r1", ["two", "one"], "n1 AX"}] end),
             "stored #{inspect(stored(c))}"

      assert Enum.any?(shows, fn {name, html} -> name =~ "rt" and html =~ ~r/two.*one/s end),
             "A's editor was not told of B's order: #{inspect(shows)}"

      assert form(a) == [{"r1", ["two", "one"], "n1 AX"}], "A's form #{inspect(form(a))}"
    end

    # A typed in r1's rich text and that save did not land: A's words are
    # not reordered under A's caret, and are never lost.
    @tag shape: shape
    test "control #{shape} #{surface}: A typing in r1's rich text keeps A's words", c do
      store(c, [row([@p1, @p2], "n1")])
      a = tab(c, @surface)
      page = took(a)
      dirty(a, [row([block("p1", "one A"), @p2], "n1")])

      store(c, [row([@p2, @p1], "n1")])

      assert eventually(fn -> render(a) && form(a) == [{"r1", ["one A", "two"], "n1"}] end),
             "A's form #{inspect(form(a))}"

      {seq, shows} = took(a, page)
      typed = %{"doc[rows][0].rt" => "<p>one A</p><p>two</p>"}

      EditorPost.change(
        a,
        page_post(a, {seq, shows}, {"doc[rows][0].note", "n1 AX"}, typed)
      )

      render(a)

      # B's text stays stored, A is held with the banner, and A's form
      # keeps A's words in A's order.
      assert eventually(fn -> stored(c) == [{"r1", ["two", "one"], "n1 AX"}] end),
             "stored #{inspect(stored(c))}"

      assert eventually(fn -> render(a) && assigns(a)[:doc_conflict] == true end)
      assert form(a) == [{"r1", ["one A", "two"], "n1 AX"}], "A's form #{inspect(form(a))}"
    end
  end
end
