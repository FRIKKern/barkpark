defmodule BarkparkWeb.Studio.DeskListSearchTest do
  @moduledoc """
  J24 (barkpark-studio JOURNEYS.md): a list's own search box narrows its rows
  as you type, over the whole list on the server, and says so when nothing
  matches. The reference is the TanStack Studio's ListPane (`app/src/
  components/Structure.tsx`) and its specs `e2e/journeys/list.spec.ts` (the
  two J24 tests) and `big-list.spec.ts` (a match past the loaded rows).

  The names are the spec's: a combobox named "Search list" (also its
  placeholder) whose `aria-activedescendant` names the lit row's element
  (`…-item-<document id>`, the element around the row's link), "No results found", and a
  button named "Clear search".
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Desk.PaneComponent

  @dataset "production"
  @type_name "desk_lsearch_note"
  @big_type "desk_lsearch_big"

  @list ~s(section.pane.list)
  @rows @list <> " a[data-desk-row]"
  @box @list <> ~s( input[role="combobox"][aria-label="Search list"])
  @form @list <> " .dk-list-search form"

  setup %{conn: conn} do
    for {name, title} <- [{@type_name, "Search notes"}, {@big_type, "Big list"}] do
      {:ok, _schema} =
        Content.upsert_schema(
          %{
            "name" => name,
            "title" => title,
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "title" => "Title", "type" => "string"},
              %{"name" => "summary", "title" => "Summary", "type" => "text"},
              %{"name" => "parent", "title" => "Parent", "type" => "reference", "to" => [name]},
              %{
                "name" => "body",
                "title" => "Body",
                "type" => "array",
                "of" => [%{"type" => "block"}]
              }
            ]
          },
          @dataset
        )
    end

    n = System.unique_integer([:positive])

    # "Delta memo" is made the last edited below, so the list's default order
    # puts it on top: a title match has to win over it on merit.
    docs = [
      {"Alpha note", "About the first letter", nil},
      {"Beta note", "About the second letter", nil},
      {"Gamma memo", "Mentions a zebra, which no title does", nil},
      {"Delta memo", "Written by a beta tester", nil},
      {"Epsilon memo", "Plain", "A Heading inside a rich-text block"}
    ]

    for {{title, summary, block}, i} <- Enum.with_index(docs) do
      content = %{"summary" => summary}
      content = if block, do: Map.put(content, "body", [block(block)]), else: content

      {:ok, _doc} =
        Content.create_document(
          @type_name,
          %{"doc_id" => "dls-#{i}-#{n}", "title" => title, "content" => content},
          @dataset
        )
    end

    # Inside the test's transaction every write shares one timestamp.
    later = DateTime.add(DateTime.utc_now(), 3600, :second)

    {_, _} =
      Repo.update_all(
        from(d in Document, where: d.type == ^@type_name and d.title == "Delta memo"),
        set: [updated_at: later]
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    {:ok, conn: conn, base: base, n: n}
  end

  defp block(text) do
    %{
      "_type" => "block",
      "_key" => "k1",
      "style" => "normal",
      "children" => [%{"_type" => "span", "_key" => "s1", "text" => text, "marks" => []}]
    }
  end

  defp admin(conn) do
    raw = "desk-list-search-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Auth.create_token(raw, "desk-list-search", @dataset, ~w(read write admin), ws.id)
    Plug.Test.init_test_session(conn, %{"api_token" => raw})
  end

  defp open(conn, base, type \\ @type_name) do
    {:ok, view, _html} = live(admin(conn), "#{base}/#{type}")
    render_async(view, 5_000)
    view
  end

  defp doc(view), do: view |> render() |> LazyHTML.from_fragment()

  # The row titles as the pane draws them, top to bottom.
  defp titles(view) do
    view
    |> doc()
    |> LazyHTML.query(@rows <> " .pane-item-label .dk-row-title")
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
  end

  # The row elements' ids, top to bottom: what `aria-activedescendant` names.
  defp row_ids(view),
    do: view |> doc() |> LazyHTML.query(@list <> " .dk-row") |> LazyHTML.attribute("id")

  defp box_attr(view, name) do
    case view |> doc() |> LazyHTML.query(@box) |> LazyHTML.attribute(name) do
      [value | _] -> value
      [] -> nil
    end
  end

  defp type_in(view, q) do
    assert has_element?(view, @box),
           "the list pane has no search box (#{@box})"

    view |> element(@form) |> render_change(%{"q" => q})
  end

  defp key(view, key),
    do: view |> element(@box) |> render_keydown(%{"key" => key})

  # A search reads in the pane's own task: wait for the rows themselves.
  defp rows_become(view, expected) do
    Enum.any?(1..250, fn _ ->
      render_async(view, 5_000)
      titles(view) == expected or (Process.sleep(20) && false)
    end)

    titles(view)
  end

  # The same wait when only which rows is asked, not their order.
  defp sorted_rows_become(view, expected) do
    wait_for(fn ->
      render_async(view, 5_000)
      Enum.sort(titles(view)) == expected
    end)

    Enum.sort(titles(view))
  end

  defp wait_for(fun) do
    Enum.any?(1..250, fn _ -> fun.() or (Process.sleep(20) && false) end)
  end

  test "the list pane has a combobox named Search list", %{conn: conn, base: base} do
    view = open(conn, base)
    assert length(titles(view)) == 5

    assert has_element?(view, @box <> ~s([placeholder="Search list"][type="search"])),
           "J24: a list has its own search box, a combobox named and placeholdered Search list (#{@box})"

    # It controls the pane's rows, and lights nothing before a search.
    rows_id = box_attr(view, "aria-controls")
    assert rows_id && has_element?(view, ~s([id="#{rows_id}"] a[data-desk-row]))
    assert box_attr(view, "aria-activedescendant") == nil
    # Outside the scrolling rows, so Tab from the box enters the list (J19).
    refute has_element?(view, @list <> " .list-rows input[role=combobox]")
  end

  # task-b4c518d466e017f0: the bytes reached Postgres (22021) and the pane
  # said it could not be read.
  test "a search value the database refuses as text is no search", %{conn: conn, base: base} do
    view = open(conn, base)

    for bad <- [<<"not", 0>>, <<0>>, <<0, "not">>, :binary.copy(<<0>>, 50_000)] do
      log =
        ExUnit.CaptureLog.capture_log(fn ->
          type_in(view, bad)
          # Longer than the pause before a typed search is read.
          Process.sleep(400)
          render_async(view, 5_000)

          # Enter reads at once.
          view |> element(@form) |> render_submit(%{"q" => bad})
          render_async(view, 5_000)
        end)

      refute log =~ "22021"
      refute has_element?(view, @list <> ~s( [role="alert"]))
      assert length(titles(view)) == 5
    end

    # The box still searches.
    type_in(view, "not")

    assert sorted_rows_become(view, ["Alpha note", "Beta note"]) == [
             "Alpha note",
             "Beta note"
           ]
  end

  test "typing narrows the rows key by key", %{conn: conn, base: base} do
    view = open(conn, base)

    assert Enum.sort(titles(view)) == [
             "Alpha note",
             "Beta note",
             "Delta memo",
             "Epsilon memo",
             "Gamma memo"
           ]

    type_in(view, "not")

    assert sorted_rows_become(view, ["Alpha note", "Beta note"]) == [
             "Alpha note",
             "Beta note"
           ]

    # Every word must match; a title whose words start with more of them comes
    # first ("b" is in Alpha's "About", but only Beta's title has a b-word).
    type_in(view, "note b")
    assert rows_become(view, ["Beta note", "Alpha note"]) == ["Beta note", "Alpha note"]

    type_in(view, "note bet")
    assert rows_become(view, ["Beta note"]) == ["Beta note"]
  end

  test "a word found only in another field of the document still finds it", %{
    conn: conn,
    base: base
  } do
    view = open(conn, base)
    type_in(view, "zebra")
    assert rows_become(view, ["Gamma memo"]) == ["Gamma memo"]
  end

  test "a word in a rich-text block finds its document", %{conn: conn, base: base} do
    view = open(conn, base)
    type_in(view, "Heading")
    assert rows_become(view, ["Epsilon memo"]) == ["Epsilon memo"]
  end

  test "a title that matches comes before a newer row that matches elsewhere", %{
    conn: conn,
    base: base
  } do
    view = open(conn, base)
    # Precondition: unsearched, the newer row is above the title match.
    assert hd(titles(view)) == "Delta memo"

    type_in(view, "beta")
    assert rows_become(view, ["Beta note", "Delta memo"]) == ["Beta note", "Delta memo"]
  end

  test "nothing matching says 'No results found', not that the list is empty", %{
    conn: conn,
    base: base
  } do
    view = open(conn, base)
    type_in(view, "zzzz")
    assert rows_become(view, []) == []

    assert has_element?(view, @list <> " .dk-note", "No results found"),
           "J24: a search with no hits says 'No results found'"

    refute has_element?(view, @list <> " .dk-note", "No documents")
  end

  test "Clear search empties the box, gives it the focus and brings every row back", %{
    conn: conn,
    base: base
  } do
    view = open(conn, base)
    refute has_element?(view, @list <> ~s( button[aria-label="Clear search"]))
    type_in(view, "zzzz")
    assert rows_become(view, []) == []

    clear = @list <> ~s( button[aria-label="Clear search"])
    assert has_element?(view, clear), "J24: a searched box has a button named Clear search"

    # The browser half: a reset button (the browser empties the focused box),
    # and the focus goes back into the box.
    [js] = view |> doc() |> LazyHTML.query(clear) |> LazyHTML.attribute("phx-click")
    assert has_element?(view, clear <> ~s([type="reset"]))
    # By an attribute selector: a pane's id holds a `:`, which `#id` cannot spell.
    input = ~s([id="#{box_attr(view, "id")}"])
    ops = Jason.decode!(js)

    assert ["focus", %{"to" => input}] in ops,
           "Clear search puts the focus back in the box: #{js}"

    assert ["set_attr", %{"attr" => ["value", ""], "to" => input}] in ops,
           "Clear search empties the box's reset value: #{js}"

    view |> element(clear) |> render_click()

    all =
      rows_become(view, ["Delta memo", "Epsilon memo", "Gamma memo", "Beta note", "Alpha note"])

    assert length(all) == 5
    assert box_attr(view, "value") == ""
    refute has_element?(view, clear)
    refute has_element?(view, @list <> " .dk-note", "No results found")
  end

  test "the first result is lit, ArrowDown moves the light, Enter opens the lit row", %{
    conn: conn,
    base: base
  } do
    view = open(conn, base)
    type_in(view, "note")
    assert sorted_rows_become(view, ["Alpha note", "Beta note"]) == ["Alpha note", "Beta note"]
    [first, second] = row_ids(view)

    lit = box_attr(view, "aria-activedescendant")
    assert lit == first, "J24: typing lights the first result"
    # The id is on the row element around the row's link, and that row is lit.
    assert has_element?(view, ~s([id="#{lit}"].dk-row.dk-lit > a[data-desk-row]))

    # LiveView fires a key binding on the event's own target only, and
    # debounces an element's events in one cycle: the keys sit on the box,
    # which has no phx-debounce (a debounced box drops the text typed just
    # before an ArrowDown).
    assert has_element?(view, @box <> ~s([phx-keydown="list-search-key"]))
    refute has_element?(view, @box <> "[phx-debounce]")

    key(view, "ArrowDown")
    lit = box_attr(view, "aria-activedescendant")
    assert lit == second, "ArrowDown lights the next result"
    assert has_element?(view, ~s([id="#{lit}"].dk-lit a[data-desk-row]))
    assert view |> doc() |> LazyHTML.query(@list <> " .dk-lit") |> Enum.count() == 1

    key(view, "ArrowDown")

    assert box_attr(view, "aria-activedescendant") == second,
           "the light stops at the last row"

    key(view, "ArrowUp")
    assert box_attr(view, "aria-activedescendant") == first
    key(view, "ArrowDown")

    [href] =
      view
      |> doc()
      |> LazyHTML.query(~s([id="#{second}"] a[data-desk-row]))
      |> LazyHTML.attribute("href")

    view |> element(@form) |> render_submit(%{"q" => "note"})
    assert assert_patch(view, 1_000) == href, "Enter opens the lit row"
  end

  test "Enter typed before the answer opens the first result once it lands", %{
    conn: conn,
    base: base,
    n: n
  } do
    view = open(conn, base)
    assert has_element?(view, @box), "the list pane has no search box (#{@box})"
    view |> element(@form) |> render_submit(%{"q" => "zebra"})
    path = assert_patch(view, 5_000)
    assert String.ends_with?(path, ";dls-2-#{n}"), "Enter opens Gamma memo: #{path}"
  end

  test "search finds a document past the rows the list has loaded", %{conn: conn, base: base} do
    for i <- 1..105 do
      {:ok, _} =
        Content.create_document(
          @big_type,
          %{"doc_id" => "dlb-#{i}", "title" => "Filler row #{i}"},
          @dataset
        )
    end

    {:ok, _} =
      Content.create_document(
        @big_type,
        %{"doc_id" => "dlb-far", "title" => "Zephyr far"},
        @dataset
      )

    # The far one is the oldest edit, so the newest-first list puts it last.
    earlier = DateTime.add(DateTime.utc_now(), -3600, :second)

    {_, _} =
      Repo.update_all(
        from(d in Document, where: d.type == ^@big_type and d.title == "Zephyr far"),
        set: [updated_at: earlier]
      )

    view = open(conn, base, @big_type)
    loaded = titles(view)
    # Precondition: the list holds its first page, without the far one.
    assert length(loaded) == 100
    refute "Zephyr far" in loaded

    type_in(view, "zephyr")
    assert rows_become(view, ["Zephyr far"]) == ["Zephyr far"], "J24: search reads the whole list"
  end

  defp matching_docs(count, word) do
    now = DateTime.utc_now()

    for i <- 1..count do
      title = word <> " " <> String.pad_leading("#{i}", 3, "0")
      id = "dlb-#{String.downcase(word)}-#{i}"

      {:ok, doc} =
        Content.create_document(@big_type, %{"doc_id" => id, "title" => title}, @dataset)

      at = DateTime.add(now, -i, :second)
      Repo.update_all(from(d in Document, where: d.id == ^doc.id), set: [updated_at: at])
      title
    end
  end

  defp bottom(view) do
    view |> element(@list <> ~s( [phx-viewport-bottom="more"])) |> render_hook("more", %{})
    render_async(view, 5_000)
  end

  for count <- [100, 101, 205] do
    test "scrolling reaches all #{count} matches once, in order", %{conn: conn, base: base} do
      expected = matching_docs(unquote(count), "Oak")
      matching_docs(2, "Birch")
      view = open(conn, base, @big_type)
      type_in(view, "Oak")
      assert wait_for(fn -> box_attr(view, "aria-activedescendant") != nil end)
      assert titles(view) == Enum.take(expected, 100)
      key(view, "ArrowDown")
      lit = box_attr(view, "aria-activedescendant")

      for _ <- 101..unquote(count)//100, do: bottom(view)
      refute has_element?(view, @list <> " .dk-list-more")
      bottom(view)
      assert length(row_ids(view)) == unquote(count)
      assert titles(view) == expected
      assert box_attr(view, "aria-activedescendant") == lit
    end
  end

  defp search_oaks(conn, base) do
    view = open(conn, base, @big_type)
    type_in(view, "Oak")
    assert wait_for(fn -> box_attr(view, "aria-activedescendant") != nil end)
    [pane] = view |> doc() |> LazyHTML.query(@list) |> LazyHTML.attribute("id")
    assert row_ids(view) == oak_ids(pane, 1..100)
    {view, pane}
  end

  defp oak_ids(pane, numbers), do: for(i <- numbers, do: "#{pane}-item-dlb-oak-#{i}")

  defp refresh_search(view, pane) do
    Phoenix.LiveView.send_update(view.pid, PaneComponent, id: pane, refresh: true)
    render_async(view, 5_000)
  end

  test "a save moves match 101 to the top before scrolling and the light follows its document",
       %{conn: conn, base: base} do
    matching_docs(101, "Oak")
    {view, pane} = search_oaks(conn, base)
    key(view, "ArrowDown")
    lit = "#{pane}-item-dlb-oak-2"
    assert box_attr(view, "aria-activedescendant") == lit

    # Change the order without sending a refresh before the scroll.
    later = DateTime.add(DateTime.utc_now(), 60, :second)

    {1, _} =
      Repo.update_all(
        from(d in Document, where: d.type == ^@big_type and d.title == "Oak 101"),
        set: [updated_at: later]
      )

    bottom(view)
    assert row_ids(view) == oak_ids(pane, [101 | Enum.to_list(1..100)])
    assert box_attr(view, "aria-activedescendant") == lit
    refute has_element?(view, @list <> " .dk-list-more")

    {1, _} =
      Repo.update_all(
        from(d in Document, where: d.type == ^@big_type and d.title == "Oak 002"),
        set: [updated_at: DateTime.add(later, 1, :second)]
      )

    refresh_search(view, pane)
    assert row_ids(view) == oak_ids(pane, [2, 101, 1 | Enum.to_list(3..100)])
    assert box_attr(view, "aria-activedescendant") == lit
    view |> element(@form) |> render_submit(%{"q" => "Oak"})
    assert_patch(view, "#{base}/#{@big_type};dlb-oak-2")
  end

  test "scroll and refresh agree when an exact match won the last place on a short page",
       %{conn: conn, base: base} do
    matching_docs(101, "Oak")

    {1, _} =
      Repo.update_all(
        from(d in Document, where: d.type == ^@big_type and d.title == "Oak 101"),
        set: [title: "Oak", content: %{"title" => "Oak"}]
      )

    {view, pane} = search_oaks(conn, base)
    bottom(view)
    assert row_ids(view) == oak_ids(pane, 1..101)
    for _ <- 1..100, do: key(view, "ArrowDown")
    lit = "#{pane}-item-dlb-oak-101"
    assert box_attr(view, "aria-activedescendant") == lit

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: proj.id]

    Repo.insert!(%Document{
      type: @big_type,
      dataset: @dataset,
      dataset_id: Content.resolve_read_dataset_id(@dataset, scope),
      workspace_id: ws.id,
      project_id: proj.id,
      doc_id: "dlb-oak-0",
      title: "Oak 000",
      content: %{"title" => "Oak 000"},
      status: "published",
      rev: "rev-oak-0",
      updated_at: DateTime.add(DateTime.utc_now(), 60, :second)
    })

    refresh_search(view, pane)
    assert row_ids(view) == oak_ids(pane, 0..99) ++ [lit]
    assert has_element?(view, @list <> " .dk-list-more")
    bottom(view)
    assert row_ids(view) == oak_ids(pane, 0..101)
    assert box_attr(view, "aria-activedescendant") == lit
    refresh_search(view, pane)
    assert row_ids(view) == oak_ids(pane, 0..101)
    assert box_attr(view, "aria-activedescendant") == lit
    view |> element(@form) |> render_submit(%{"q" => "Oak"})
    assert_patch(view, "#{base}/#{@big_type};dlb-oak-101")
  end

  test "the space for more results disappears when the last match is gone", %{
    conn: conn,
    base: base
  } do
    matching_docs(101, "Oak")
    {view, pane} = search_oaks(conn, base)
    assert has_element?(view, @list <> " .dk-list-more")

    {1, _} =
      Repo.delete_all(from(d in Document, where: d.type == ^@big_type and d.title == "Oak 101"))

    bottom(view)
    assert row_ids(view) == oak_ids(pane, 1..100)
    refute has_element?(view, @list <> " .dk-list-more")
  end

  test "a new search starts on its own first page after scrolling", %{conn: conn, base: base} do
    matching_docs(101, "Oak")
    birch = matching_docs(101, "Birch")
    view = open(conn, base, @big_type)
    type_in(view, "Oak")
    assert wait_for(fn -> box_attr(view, "aria-activedescendant") != nil end)
    bottom(view)
    assert length(titles(view)) == 101
    key(view, "ArrowDown")
    type_in(view, "Birch")
    first = Enum.take(birch, 100)
    assert rows_become(view, first) == first
    assert box_attr(view, "aria-activedescendant") == hd(row_ids(view))
    bottom(view)
    assert titles(view) == birch
  end

  defp tree_list do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "deskStructure",
          "title" => "Desk",
          "visibility" => "public",
          "fields" => [%{"name" => "items", "title" => "Items", "type" => "array"}]
        },
        @dataset
      )

    tree = %{
      "kind" => "tree",
      "id" => "trees",
      "title" => "Trees",
      "type" => @big_type,
      "parent" => "content.parent"
    }

    {:ok, _} =
      Content.create_document(
        "deskStructure",
        %{"doc_id" => "deskStructure", "title" => "Desk", "content" => %{"items" => [tree]}},
        @dataset
      )

    {:ok, _} = Content.publish_document("deskStructure", "deskStructure", @dataset)
  end

  test "tree match 101 opens its children and stays selected after refresh", c do
    check_tree_row(c, "Oak")
  end

  test "ordinary tree row 101 opens its children and stays selected after refresh", c do
    check_tree_row(c, nil)
  end

  defp check_tree_row(%{conn: conn, base: base}, search) do
    tree_list()
    expected = matching_docs(101, "Oak")
    view = open(conn, base, "trees")

    if search do
      type_in(view, search)
      assert wait_for(fn -> box_attr(view, "aria-activedescendant") != nil end)
    end

    assert titles(view) == Enum.take(expected, 100)
    [pane_id] = view |> doc() |> LazyHTML.query(@list) |> LazyHTML.attribute("id")
    bottom(view)
    assert titles(view) == expected

    row = ~s([data-pane-index="1"] [aria-posinset="101"] a[data-desk-opens="list"])
    assert has_element?(view, row <> " .pane-item-chevron")
    view |> element(row) |> render_click()
    assert_patch(view, "#{base}/trees;dlb-oak-101")
    render_async(view, 5_000)
    assert has_element?(view, ~s([data-pane-index="2"].list a[data-desk-opens="doc"]), "Oak 101")
    selected = row <> ~s([aria-current="true"])
    assert has_element?(view, selected, "Oak 101")

    # A changed title proves the refresh landed, even if all the links stay the same.
    {1, _} =
      Repo.update_all(
        from(d in Document, where: d.type == ^@big_type and d.title == "Oak 101"),
        set: [title: "Oak 102"]
      )

    Phoenix.LiveView.send_update(view.pid, PaneComponent, id: pane_id, refresh: true)
    assert wait_for(fn -> has_element?(view, selected, "Oak 102") end)
    assert has_element?(view, selected <> " .pane-item-chevron")
  end

  test "clearing a search restores the 2,000 loaded rows and the maximum notice", %{
    conn: conn,
    base: base
  } do
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    now = DateTime.utc_now()

    rows =
      for i <- 1..2_000 do
        at = DateTime.add(now, -i, :second)

        %{
          doc_id: "dlb-filler-#{i}",
          type: @big_type,
          dataset: @dataset,
          workspace_id: ws.id,
          project_id: proj.id,
          title: "Filler #{i}",
          status: "published",
          content: %{},
          rev: "rev-#{i}",
          inserted_at: at,
          updated_at: at
        }
      end

    Repo.insert_all(Document, rows)
    matching_docs(1, "Oak")
    view = open(conn, base, @big_type)
    bottom(view)
    window = @list <> ~s( [data-row-window="2000"])
    notice = "Displaying a maximum of 2000 documents"
    assert has_element?(view, window)
    assert has_element?(view, @list <> " .dk-list-max", notice)

    type_in(view, "Oak")
    assert rows_become(view, ["Oak 001"]) == ["Oak 001"]
    refute has_element?(view, @list <> " .dk-list-max")
    view |> element(@list <> ~s( button[aria-label="Clear search"])) |> render_click()
    render_async(view, 5_000)

    assert has_element?(view, window)
    assert has_element?(view, @list <> " .dk-list-max", notice)
    refute has_element?(view, @list <> " .dk-list-more")
  end

  @tag capture_log: true
  test "a failed page keeps the matches and can be retried by scrolling or clicking Retry", %{
    conn: conn,
    base: base
  } do
    expected = matching_docs(101, "Oak")
    view = open(conn, base, @big_type)
    type_in(view, "Oak")
    assert wait_for(fn -> box_attr(view, "aria-activedescendant") != nil end)
    first = Enum.take(expected, 100)
    assert titles(view) == first

    previous = Application.get_env(:barkpark, PaneComponent, [])
    on_exit(fn -> Application.put_env(:barkpark, PaneComponent, previous) end)
    attempts = :atomics.new(1, [])

    Application.put_env(:barkpark, PaneComponent,
      reader: fn pane, node, dataset, scope, title ->
        if match?(%{search: "Oak", query: %{offset: 0, limit: 200}}, pane) and
             :atomics.add_get(attempts, 1, 1) <= 2 do
          raise DBConnection.ConnectionError, message: "page unavailable"
        end

        PaneComponent.read(pane, node, dataset, scope, title)
      end
    )

    bottom(view)
    assert titles(view) == first
    assert has_element?(view, @list <> ~s( [role="alert"]), "This pane could not be read.")
    assert has_element?(view, @list <> ~s( [role="alert"] button), "Retry")
    bottom(view)
    assert :atomics.get(attempts, 1) == 2
    assert titles(view) == first
    view |> element(@list <> ~s( [role="alert"] button), "Retry") |> render_click()
    render_async(view, 5_000)
    assert :atomics.get(attempts, 1) == 3
    assert titles(view) == expected
    refute has_element?(view, @list <> ~s( [role="alert"]))
  end

  test "a hyphenated query ranks the title holding both words first" do
    old = ~U[2026-01-01 00:00:00Z]
    new = ~U[2026-06-01 00:00:00Z]

    hits = [
      %{title: "Postkasse", updated: new},
      %{title: "E-post rutiner", updated: old}
    ]

    assert Enum.map(BarkparkWeb.Studio.Desk.ListSearch.rank(hits, "e-post"), & &1.title) ==
             ["E-post rutiner", "Postkasse"]

    # Whitespace still splits words as before.
    assert Enum.map(BarkparkWeb.Studio.Desk.ListSearch.rank(hits, "e post"), & &1.title) ==
             ["E-post rutiner", "Postkasse"]

    assert Enum.map(BarkparkWeb.Studio.Desk.ListSearch.rank(hits, "post"), & &1.title) ==
             ["Postkasse", "E-post rutiner"]
  end

  test "a save by someone else keeps the list searched", %{conn: conn, base: base} do
    view = open(conn, base)
    type_in(view, "beta")
    assert length(rows_become(view, ["Beta note", "Delta memo"])) == 2

    {:ok, _doc} =
      Content.create_document(
        @type_name,
        %{"doc_id" => "dls-new-#{System.unique_integer([:positive])}", "title" => "Omega note"},
        @dataset
      )

    heard? = fn -> MapSet.size(:sys.get_state(view.pid).socket.assigns.stale) > 0 end
    assert wait_for(heard?), "the page never heard of the save"

    send(view.pid, :desk_refresh)
    # Let the refresh's re-read land, then look: the new row matches nothing.
    Process.sleep(200)
    render_async(view, 5_000)

    assert titles(view) == ["Beta note", "Delta memo"],
           "after a live refresh the list still shows only what matches the search"
  end

  # ── a sort picked while searching ──────────────────────────────────────────

  # A document edited and created that many seconds from now.
  defp course(title, edited, created \\ 0, type \\ @type_name) do
    id = "dls-c-#{System.unique_integer([:positive])}"
    {:ok, _doc} = Content.create_document(type, %{"doc_id" => id, "title" => title}, @dataset)
    now = DateTime.utc_now()

    {1, _} =
      Repo.update_all(
        from(d in Document, where: d.type == ^type and d.title == ^title),
        set: [
          updated_at: DateTime.add(now, edited, :second),
          inserted_at: DateTime.add(now, created, :second)
        ]
      )

    id
  end

  @sorts @list <> ~s( [role="menu"] [role="menuitemradio"])
  @default_in_use @sorts <> ~s([aria-disabled="true"])

  defp pick(view, label), do: view |> element(@sorts, label) |> render_click()

  # The sort the list's menu says the rows are in.
  defp checked(view) do
    view
    |> doc()
    |> LazyHTML.query(@sorts <> ~s([aria-checked="true"]))
    |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))
  end

  defp clear(view),
    do: view |> element(@list <> ~s( button[aria-label="Clear search"])) |> render_click()

  test "a sort picked while searching orders the hits, and stays when the search is cleared", %{
    conn: conn,
    base: base
  } do
    course("Kurs A", 100)
    course("Kurs B", 200)
    view = open(conn, base)

    type_in(view, "kurs")
    assert rows_become(view, ["Kurs B", "Kurs A"]) == ["Kurs B", "Kurs A"]

    pick(view, "Sort by Title")
    assert rows_become(view, ["Kurs A", "Kurs B"]) == ["Kurs A", "Kurs B"]
    assert checked(view) == ["Sort by Title"]

    clear(view)
    all = ["Alpha note", "Beta note", "Delta memo", "Epsilon memo", "Gamma memo"]
    all = all ++ ["Kurs A", "Kurs B"]
    assert rows_become(view, all) == all
    assert checked(view) == ["Sort by Title"]

    # A search typed after the pick is in that order from its first answer.
    type_in(view, "kurs")
    assert rows_become(view, ["Kurs A", "Kurs B"]) == ["Kurs A", "Kurs B"]
    assert checked(view) == ["Sort by Title"]
  end

  # The default of a search is relevance, which no sort in the menu names.
  test "with no pick a search is ranked, and the menu checks no sort it is not in", %{
    conn: conn,
    base: base
  } do
    view = open(conn, base)
    assert checked(view) == ["Sort by Last Edited"]

    type_in(view, "beta")
    assert rows_become(view, ["Beta note", "Delta memo"]) == ["Beta note", "Delta memo"]
    assert checked(view) == []
    assert has_element?(view, @default_in_use, "Default sort")

    # Last Edited, picked, is an order of its own here, with a way back.
    pick(view, "Sort by Last Edited")
    assert rows_become(view, ["Delta memo", "Beta note"]) == ["Delta memo", "Beta note"]
    assert checked(view) == ["Sort by Last Edited"]
    refute has_element?(view, @default_in_use)

    pick(view, "Default sort")
    assert rows_become(view, ["Beta note", "Delta memo"]) == ["Beta note", "Delta memo"]
    assert checked(view) == []

    clear(view)
    assert wait_for(fn -> length(titles(view)) == 5 end)
    assert checked(view) == ["Sort by Last Edited"]
  end

  test "a new sort lights the first hit again", %{conn: conn, base: base} do
    for {title, edited} <- [{"Kurs A", 100}, {"Kurs B", 200}], do: course(title, edited)
    view = open(conn, base)
    type_in(view, "kurs")
    assert rows_become(view, ["Kurs B", "Kurs A"]) == ["Kurs B", "Kurs A"]
    key(view, "ArrowDown")

    pick(view, "Sort by Title")
    assert rows_become(view, ["Kurs A", "Kurs B"]) == ["Kurs A", "Kurs B"]
    assert box_attr(view, "aria-activedescendant") == hd(row_ids(view))
  end

  # More hits than one read brings: the first by title are the oldest edits,
  # which a sort of the ranked hits alone would never show.
  test "a picked sort orders every hit, not only those already read", %{conn: conn, base: base} do
    want = for i <- 1..105, do: "Kurs " <> String.pad_leading("#{i}", 3, "0")
    for {title, i} <- Enum.with_index(want), do: course(title, i, 0, @big_type)

    view = open(conn, base, @big_type)
    type_in(view, "kurs")
    # A lit row: the rows drawn are the search's.
    assert wait_for(fn -> box_attr(view, "aria-activedescendant") != nil end)
    assert hd(titles(view)) == "Kurs 105"

    pick(view, "Sort by Title")
    first = Enum.take(want, 100)
    assert rows_become(view, first) == first

    # The rest, read on scroll, is in the same order below them.
    bottom(view)
    assert titles(view) == want
    assert box_attr(view, "aria-activedescendant") == hd(row_ids(view))
  end

  test "sorted hits stand as the list without a search has them", %{
    conn: conn,
    base: base,
    n: n
  } do
    titles = ["Ærfugl", "ørret", "Ål", "ål", "Abbor", "abbor", "Zander", "Kveite", nil]

    for {title, i} <- Enum.with_index(titles) do
      attrs = %{"doc_id" => "dls-f#{i}-#{n}", "content" => %{"summary" => "felles"}}
      attrs = if title, do: Map.put(attrs, "title", title), else: attrs
      {:ok, _doc} = Content.create_document(@big_type, attrs, @dataset)
    end

    # Published as "Kveite", with a draft that renames it: one row, the draft's.
    twin = "dls-f7-#{n}"
    {:ok, _doc} = Content.publish_document(twin, @big_type, @dataset)

    {:ok, _doc} =
      Content.upsert_document(
        @big_type,
        %{
          "doc_id" => Content.draft_id(twin),
          "title" => "Bergylt",
          "content" => %{"summary" => "felles"}
        },
        @dataset
      )

    view = open(conn, base, @big_type)
    pick(view, "Sort by Title")
    assert wait_for(fn -> checked(view) == ["Sort by Title"] end)
    render_async(view, 5_000)
    Process.sleep(200)
    listed = row_ids(view)
    assert length(listed) == length(titles)
    assert "Bergylt" in titles(view)

    type_in(view, "felles")
    # A lit row: the rows drawn are the search's.
    assert wait_for(fn -> box_attr(view, "aria-activedescendant") != nil end)
    assert row_ids(view) == listed
    assert "Bergylt" in titles(view)
    refute "Kveite" in titles(view)
  end

  test "a sort the schema names orders the hits; one by a hidden field does not" do
    type = "desk_lsearch_named"

    {:ok, _schema} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Named sorts",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "grade", "title" => "Grade", "type" => "string", "private" => true}
          ],
          "desk" => %{
            "sortOrderings" => [
              %{
                "name" => "byGrade",
                "title" => "Grade",
                "by" => [%{"field" => "grade", "direction" => "asc"}]
              }
            ]
          }
        },
        @dataset
      )

    # Ranked, the hits stand newest edit first, which the grades contradict.
    graded = [{"Kurs A", "2", 100}, {"Kurs B", "3", 300}, {"Kurs C", "1", 200}]

    for {title, grade, edited} <- graded do
      id = course(title, edited, 0, type)
      drafts = from(d in Document, where: d.doc_id == ^Content.draft_id(id))
      {1, _} = Repo.update_all(drafts, set: [content: %{"grade" => grade}])
    end

    read = fn sort, viewer ->
      scope = if viewer, do: [caller_context: viewer], else: []

      BarkparkWeb.Studio.Desk.ListSearch.read(
        type,
        "kurs",
        nil,
        @dataset,
        scope,
        "Named sorts",
        :drafts,
        viewer,
        %{sort: sort}
      )
    end

    by_grade = read.("byGrade", nil)
    assert Enum.map(by_grade.entries, & &1.title) == ["Kurs C", "Kurs A", "Kurs B"]
    assert by_grade.sorted == "byGrade"

    ranked = read.(nil, nil)
    assert Enum.map(ranked.entries, & &1.title) == ["Kurs B", "Kurs C", "Kurs A"]
    assert ranked.sorted == nil

    # A viewer who may not read the grade is not told its order; the menu is
    # told so (`:sorted`). A sort by a field they may read is theirs.
    viewer = Content.CallerContext.anonymous()
    assert read.("byGrade", viewer).sorted == nil
    assert read.("title", viewer).sorted == "title"
  end

  test "an answer for the sort before the last one is dropped", %{conn: conn, base: base} do
    course("Kurs A", 200, 100)
    course("Kurs B", 100, 300)
    course("Kurs C", 300, 200)

    view = open(conn, base)
    type_in(view, "kurs")
    ranked = ["Kurs C", "Kurs A", "Kurs B"]
    assert rows_become(view, ranked) == ranked

    # Holds each read until the test lets it go.
    test = self()
    pane = BarkparkWeb.Studio.Desk.PaneComponent

    Application.put_env(:barkpark, pane,
      reader: fn p, node, dataset, scope, title ->
        send(test, {:reading, p.query.sort, self()})

        receive do
          :go -> pane.read(p, node, dataset, scope, title)
        end
      end
    )

    on_exit(fn -> Application.delete_env(:barkpark, pane) end)

    pick(view, "Sort by Title")
    assert_receive {:reading, "title", old}, 5_000
    pick(view, "Sort by Created")
    assert_receive {:reading, "created", new}, 5_000

    # Neither has answered: the rows drawn are still the ranked ones, and the
    # menu names no sort they are not in.
    assert titles(view) == ranked
    assert checked(view) == []

    # The last pick's answer, then the late one.
    for reader <- [new, old] do
      ref = Process.monitor(reader)
      send(reader, :go)
      assert_receive {:DOWN, ^ref, :process, ^reader, _reason}, 5_000
    end

    created = ["Kurs B", "Kurs C", "Kurs A"]
    assert rows_become(view, created) == created
    assert checked(view) == ["Sort by Created"]
  end
end
