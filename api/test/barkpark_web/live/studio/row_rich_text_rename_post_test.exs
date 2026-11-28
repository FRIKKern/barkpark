defmodule BarkparkWeb.Studio.RowRichTextRenamePostTest do
  @moduledoc """
  task-d24c493daaefc627 (K2). On the desk a keyed row of an object array
  whose `of` is one map is drawn as an item, and its rich text wrapper's id
  names the row by its `_key`, not its index. When another editor's save
  reorders the rows, LiveView moves each wrapper with its row and patches
  only the wrapper's `data-pt-subfield`; the inputs inside keep the old
  index's name. The page then posted each moved row's rich text under the
  other's index, and A's next edit swapped them, with no banner (headless
  Chrome).

  `bp-rt-rename.js` gives the inputs inside the wrapper's name before the
  next post (its host test, `__rt_rename.test.mjs`, pins that). These
  tests post what such a page sends after B's reorder: the render's inputs,
  each wrapper's own inputs under the wrapper's `data-pt-subfield`, its owner
  entry under that name with its key and draw kept, and the number of the
  push it showed. The server must take it as it stands: each row keeps its
  text, and A's edit lands on the row A typed in.
  """
  use BarkparkWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText
  alias Barkpark.Content
  alias BarkparkWeb.EditorPost

  @moduletag :studio_live

  setup %{conn: conn} do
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
      %{"name" => "rows", "title" => "Rows", "type" => "arrayOf", "of" => row}
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => "Rows", "visibility" => "public", "fields" => fields},
        "production"
      )

    c
  end

  defp row(key, text, note) do
    r = %{"_type" => "row", "rt" => [block("b#{key}#{text}", text)], "note" => note}
    if key, do: Map.put(r, "_key", key), else: r
  end

  defp store(c, rows) do
    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => %{"rows" => rows}},
        "production"
      )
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

  defp rows(content),
    do: Enum.map(content["rows"] || [], &{&1["_key"], words(&1["rt"]), &1["note"]})

  # What the page posts after B's reorder, with bp-rt-rename.js: each rich
  # text wrapper's inputs go under the wrapper's `data-pt-subfield`. The
  # inputs outside the wrappers are patched and posted as drawn.
  defp page_post(view) do
    html = render(view)
    doc = LazyHTML.from_fragment(html)

    outside =
      doc
      |> LazyHTML.query(~s(#editor-form input[name^="doc["], #editor-form textarea[name^="doc["]))
      |> Enum.reject(&String.starts_with?(attr(&1, "id"), "bp-rt-hidden-"))
      |> Map.new(fn node ->
        value =
          if LazyHTML.tag(node) == ["textarea"],
            do: LazyHTML.text(node),
            else: attr(node, "value")

        {attr(node, "name"), value}
      end)

    wraps =
      for w <- LazyHTML.query(doc, "#editor-form [data-pt-subfield]") do
        name = attr(w, "data-pt-subfield")
        [hidden] = Enum.to_list(LazyHTML.query(w, ~s(input[id^="bp-rt-hidden-"])))
        was = attr(hidden, "name")

        owner =
          case w |> LazyHTML.query(~s(input[name="_bp_rt_owner[]"])) |> Enum.to_list() do
            [o] ->
              case Jason.decode!(attr(o, "value")) do
                [^was | rest] -> Jason.encode!([name | rest])
                other -> Jason.encode!(other)
              end

            [] ->
              nil
          end

        {name, attr(hidden, "value"), owner}
      end

    {Map.merge(outside, Map.new(wraps, fn {n, v, _} -> {n, v} end)),
     for({_, _, o} <- wraps, o, do: o), Enum.map(wraps, &elem(&1, 0))}
  end

  defp attr(node, name), do: List.first(LazyHTML.attribute(node, name)) || ""

  # The newest push for each name (`bp:rt-remote`): bp-rt-remote.js puts
  # its value into the editor the wrapper names, and the editor posts it with
  # the push's number.
  defp shown(view, acc \\ %{}) do
    %{proxy: {ref, _topic, _}} = view

    receive do
      {^ref, {:push_event, "bp:rt-remote", %{values: values}}} ->
        shown(view, Map.merge(acc, values))

      {^ref, {:push_event, _ev, _payload}} ->
        shown(view, acc)
    after
      200 -> acc
    end
  end

  # A's post of the page with A's edit `{name, value}`.
  # `before`: the pushes the page took before B's save; `pushed`: those
  # after it, put into the editor each names now. Each editor reports the
  # newest number any push carried (bp-rt-remote's `last`).
  defp a_posts_page(a, {before, pushed}, {name, value}, how) do
    {inputs, owners, names} = page_post(a)
    shows = for n <- names, %{html: html} <- [pushed[n]], into: %{}, do: {n, html}

    last =
      (Map.values(before) ++ Map.values(pushed)) |> Enum.map(& &1.seq) |> Enum.max(fn -> 0 end)

    params =
      inputs
      |> Map.merge(shows)
      |> Map.put(name, value)
      |> URI.encode_query()
      |> Plug.Conn.Query.decode()
      |> Map.merge(%{
        "_target" => [name],
        "_bp_rt_owner" => owners,
        "_bp_rt_seen" => for(n <- names, do: "#{n}|#{last}")
      })

    EditorPost.hook(a, how, params)
  end

  defp lost(a),
    do:
      for(
        {{:lost, name}, _} <- :sys.get_state(a.pid).socket.assigns[:editor_rt_clash] || %{},
        do: name
      )

  # B's save, and A's socket taking it (A's page keeps its ignored editors).
  defp b_saves(c, a, rows) do
    store(c, rows)
    assert eventually(fn -> rows(form(a)) == rows(%{"rows" => rows}) end)
  end

  for surface <- [:desk, :studio], how <- ["autosave", "save"] do
    @surface surface
    @how how
    @tg "#{surface} #{how}"

    test "#{@tg} B reorders keyed rows; A types in r2's rich text, now at index 0: each row keeps its text",
         c do
      store(c, [row("r1", "one", "n1"), row("r2", "three", "n3")])
      a = tab(c, @surface)
      before = shown(a)
      b_saves(c, a, [row("r2", "three", "n3"), row("r1", "one", "n1")])
      pushed = {before, shown(a)}

      # The page's names after the rename: index 0 is r2's editor.
      {inputs, _owners, _names} = page_post(a)
      assert {inputs["doc[rows][0]._key"], inputs["doc[rows][0].rt"]} == {"r2", "<p>three</p>"}
      assert {inputs["doc[rows][1]._key"], inputs["doc[rows][1].rt"]} == {"r1", "<p>one</p>"}

      a_posts_page(a, pushed, {"doc[rows][0].rt", "<p>three A</p>"}, @how)

      assert eventually(fn ->
               rows(stored(c)) == [{"r2", ["three A"], "n3"}, {"r1", ["one"], "n1"}]
             end),
             "stored #{inspect(rows(stored(c)))}"

      assert lost(a) == []
    end

    test "#{@tg} B reorders keyed rows; A edits r1's note, now at index 1: both rich texts kept",
         c do
      store(c, [row("r1", "one", "n1"), row("r2", "three", "n3")])
      a = tab(c, @surface)
      before = shown(a)
      b_saves(c, a, [row("r2", "three", "n3"), row("r1", "one", "n1")])
      pushed = {before, shown(a)}

      a_posts_page(a, pushed, {"doc[rows][1].note", "n1 A"}, @how)

      assert eventually(fn ->
               rows(stored(c)) == [{"r2", ["three"], "n3"}, {"r1", ["one"], "n1 A"}]
             end),
             "stored #{inspect(rows(stored(c)))}"

      assert lost(a) == []
    end

    test "#{@tg} B reorders keyless rows; A types in row 0: each row keeps its text", c do
      store(c, [row(nil, "pee", "p"), row(nil, "queue", "q")])
      a = tab(c, @surface)
      before = shown(a)
      b_saves(c, a, [row(nil, "queue", "q"), row(nil, "pee", "p")])
      pushed = {before, shown(a)}

      a_posts_page(a, pushed, {"doc[rows][0].note", "q A"}, @how)

      assert eventually(fn ->
               rows(stored(c)) == [{nil, ["queue"], "q A"}, {nil, ["pee"], "p"}]
             end),
             "stored #{inspect(rows(stored(c)))}"
    end
  end
end
