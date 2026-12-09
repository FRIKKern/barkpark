defmodule BarkparkWeb.Studio.DeskRefArrayRowsTest do
  @moduledoc """
  An array of references on the desk, as the TanStack Studio draws it
  (`ArrayRefRow`, `RefArrayInput.tsx`, ref-arrays J09, #26340): each row is
  a drag handle, a link named by its target's title that opens the target
  in the next pane, and an "…" menu with Remove, Copy, Duplicate, Add item
  before and Add item after. An empty row is "Reference to <types>" over
  the reference search. A target no document holds is shown by its id, not
  as a link. The old Studio keeps its picker rows.

  The rows post what the picker's rows posted, so a stored list comes back
  from a save as it did before, whatever its rows' shape (bare ids, `{_ref}`,
  keyed, weak), and so does an array of several members.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost

  @dataset "production"
  @form "[data-pane-editing] #editor-form"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "rrows_#{n}"
    cat = "rrows_cat_#{n}"
    opinion = "rrows-opinion-#{n}"
    news = "rrows-news-#{n}"
    gone = "rrows-gone-#{n}"
    ref = fn to -> %{"type" => "reference", "to" => [%{"type" => to}]} end

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => cat,
          "title" => "Category",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Rows #{type}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "notes", "title" => "Notes", "type" => "string"},
            # The J09 field: keyed `{_type, _ref, _key}` rows.
            %{
              "name" => "categories",
              "title" => "Categories",
              "type" => "arrayOf",
              "ordered" => true,
              "of" => ref.(cat)
            },
            # Old rows: bare ids, and `{_ref}` without a key.
            %{"name" => "bare", "title" => "Bare", "type" => "arrayOf", "of" => ref.(cat)},
            %{"name" => "unkeyed", "title" => "Unkeyed", "type" => "arrayOf", "of" => ref.(cat)},
            # Sanity's weak references: `_weak: true` on each row.
            %{
              "name" => "weak",
              "title" => "Weak",
              "type" => "arrayOf",
              "of" => Map.put(ref.(cat), "weak", true)
            },
            # Sanity's list shape: one reference member, and a reference
            # beside an object member.
            %{"name" => "listed", "title" => "Listed", "type" => "arrayOf", "of" => [ref.(cat)]},
            %{
              "name" => "mixed",
              "title" => "Mixed",
              "type" => "arrayOf",
              "of" => [
                ref.(cat),
                %{
                  "type" => "object",
                  "name" => "note",
                  "fields" => [%{"name" => "text", "title" => "Text", "type" => "string"}]
                }
              ]
            }
          ]
        },
        @dataset
      )

    for {id, title} <- [{opinion, "Opinion"}, {news, "News"}] do
      {:ok, _} = Content.create_document(cat, %{"doc_id" => id, "title" => title}, @dataset)
    end

    stored = %{
      "categories" => [
        %{"_type" => "reference", "_ref" => opinion, "_key" => "c1"},
        %{"_type" => "reference", "_ref" => gone, "_key" => "c2"}
      ],
      "bare" => [opinion, news],
      "unkeyed" => [%{"_ref" => news, "_type" => "reference"}],
      "weak" => [%{"_type" => "reference", "_ref" => news, "_key" => "w1", "_weak" => true}],
      "listed" => [%{"_type" => "reference", "_ref" => opinion, "_key" => "l1"}],
      "mixed" => [
        %{"_type" => "reference", "_ref" => news, "_key" => "m1"},
        %{"_type" => "note", "_key" => "m2", "text" => "Hello"}
      ]
    }

    id = "rrows-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        Map.merge(%{"doc_id" => id, "title" => "Rows"}, stored),
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-rrows-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-rrows", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: conn,
     type: type,
     cat: cat,
     id: id,
     opinion: opinion,
     news: news,
     gone: gone,
     stored: stored,
     base: "#{root}/_desk",
     desk: "#{root}/_desk/#{type};#{id}",
     studio: "#{root}/#{type}/#{id}"}
  end

  defp desk(c) do
    view = editor(c)
    # The targets are read after the editor's first event (`ItemRefs.follow/1`).
    assert eventually(fn -> has_element?(view, ~s(#{row(0)}[data-ref-state="found"])) end)
    view
  end

  # The editor alone, whatever its rows draw: the round trip holds before and after them.
  defp editor(c) do
    {:ok, view, _html} = live(c.conn, c.desk)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, @form) end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp stored(c, field \\ "categories") do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    (doc.content || %{})[field]
  end

  defp refs(c), do: Enum.map(stored(c), &(&1["_ref"] || &1))

  defp row(i), do: ~s(#{@form} ol[id="categories"] > li[data-row-index="#{i}"])

  defp menu_item(i, action),
    do: ~s(#{row(i)} [role="menu"] [data-desk-item-action="#{action}"])

  defp press(view, i, action),
    do: EditorPost.press_on(view, element(view, menu_item(i, action)))

  defp item_path(key), do: ~s(categories[_key=="#{key}"])
  defp enc(s), do: URI.encode(s, &(URI.char_unreserved?(&1) or &1 in ~c"!*'()"))

  test "a filled row is a link named by its target's title, opening it in the next pane", c do
    view = desk(c)
    link = ~s(#{row(0)} a[data-desk-ref].dk-item-preview)

    assert view |> element(link) |> render() =~ "Opinion"
    assert view |> element(link) |> render() =~ "Category"

    # Its pane comes after this one, opened from this item (Sanity's parentRefPath).
    href =
      "#{c.base}/#{c.type};#{c.id};#{c.opinion},type=#{c.cat},parentRefPath=#{enc(item_path("c1"))}"

    assert has_element?(view, ~s(#{link}[href="#{href}"]))

    # The row posts the stored id through the same input the picker's row did.
    assert has_element?(
             view,
             ~s(#{row(0)} input[type="hidden"][name="doc[categories][0]"][value="#{c.opinion}"])
           )

    # Followed, the target opens in the next pane and takes the editor.
    view |> element(link) |> render_click()
    assert_patch(view, href)

    assert eventually(fn ->
             has_element?(view, ~s([data-pane="doc:#{c.opinion}"][data-pane-editing]))
           end)
  end

  test "the row is a handle, the target and an \"…\" menu named as Sanity's", c do
    view = desk(c)
    stem = item_path("c1")

    assert has_element?(
             view,
             ~s(#{row(0)} > button[data-desk-item-handle][aria-roledescription="sortable"][aria-label="Move item 1"])
           )

    assert has_element?(
             view,
             ~s(#{row(0)} button[id='#{stem}-menuButton'][aria-label="Item actions"][aria-haspopup="menu"][popovertarget='#{stem}-menu'])
           )

    names =
      view
      |> element(~s(#{row(0)} [id='#{stem}-menu'][role="menu"]))
      |> render()
      |> then(&Regex.scan(~r/role="menuitem"[^>]*>([^<]+)</, &1))
      |> Enum.map(fn [_, name] -> String.trim(name) end)

    assert names == ["Remove", "Copy", "Duplicate", "Add item before", "Add item after"]
    # No picker and no old row buttons on a filled row.
    refute has_element?(view, ~s(#{row(0)} bp-reference-picker))
    refute has_element?(view, ~s(#{row(0)} .bp-array-btn-remove))
  end

  test "a target no document holds is shown by its id, not as a link", c do
    view = desk(c)
    missing = ~s(#{row(1)}[data-ref-state="missing"])

    assert has_element?(view, missing)
    refute has_element?(view, ~s(#{row(1)} a[data-desk-ref]))
    html = view |> element(~s(#{row(1)} .dk-ref-text)) |> render()
    assert html =~ "Document unavailable"
    assert html =~ c.gone
    # Its menu still takes it out.
    assert has_element?(view, menu_item(1, "remove"))
  end

  test "Remove and Duplicate change the stored list; Duplicate opens nothing", c do
    view = desk(c)

    press(view, 1, "remove")
    assert refs(c) == [c.opinion]

    press(view, 0, "duplicate")
    assert refs(c) == [c.opinion, c.opinion]
    refute_push_event(view, "desk:item-open", _)
    # The copy has a key of its own, and is a link too.
    assert [%{"_key" => "c1"}, %{"_key" => key}] = stored(c)
    assert key != "c1"
    assert view |> element(~s(#{row(1)} a[data-desk-ref])) |> render() =~ "Opinion"
  end

  test "Add item adds an empty row labelled by its types, its search opened", c do
    view = desk(c)

    view
    |> element(~s(#{@form} fieldset[data-field-name="categories"] > button.bp-array-btn-add))
    |> then(&EditorPost.press_on(view, &1))

    assert length(stored(c)) == 3
    assert_push_event(view, "desk:item-open", %{path: "doc[categories]", index: 2})

    assert has_element?(view, ~s(#{row(2)}[data-ref-state="empty"]))
    assert view |> element(~s(#{row(2)} .dk-ref-label)) |> render() =~ "Reference to #{c.cat}"
    assert has_element?(view, ~s(#{row(2)} .dk-ref-search bp-reference-picker))
  end

  test "Add item before puts an empty row there and opens its search", c do
    view = desk(c)
    press(view, 0, "add-before")
    assert_push_event(view, "desk:item-open", %{path: "doc[categories]", index: 0})
    # The blank a reference list's add makes (`Fields.add_row/4`), as before.
    assert [nil, %{"_key" => "c1"}, %{"_key" => "c2"}] = stored(c)
    assert has_element?(view, ~s(#{row(0)}[data-ref-state="empty"] .dk-ref-search))
    assert has_element?(view, ~s(#{row(1)}[data-row-key="c1"] a[data-desk-ref]))
  end

  test "a keyboard move puts the row in its new place", c do
    view = desk(c)

    EditorPost.press(view, "array_op", %{
      "action" => "move_row",
      "field" => "categories",
      "path" => "doc[categories]",
      "index" => "1",
      "key" => "c2",
      "to" => "0"
    })

    assert refs(c) == [c.gone, c.opinion]
    assert has_element?(view, ~s(#{row(1)}[data-row-key="c1"] a[data-desk-ref]))
  end

  test "an edit of another field keeps every kind of reference array as it was stored", c do
    view = editor(c)

    view
    |> form(@form, %{"doc" => %{"notes" => "typed"}})
    |> render_change(%{"_target" => ["doc", "notes"]})

    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    assert doc.content["notes"] == "typed"

    for field <- ~w(categories unkeyed weak listed mixed) do
      assert Jason.encode!(doc.content[field]) == Jason.encode!(c.stored[field]),
             "#{field} changed: #{inspect(doc.content[field])}"
    end

    # A bare-id row is written as `{_ref}` on its next save, as before (owner ruling #42).
    assert doc.content["bare"] == [
             %{"_ref" => c.opinion, "_type" => "reference"},
             %{"_ref" => c.news, "_type" => "reference"}
           ]
  end

  test "every row of the plain shapes is a link; the list shapes keep their rows", c do
    view = desk(c)

    for {field, title} <- [{"bare", "Opinion"}, {"unkeyed", "News"}, {"weak", "News"}] do
      link = ~s(#{@form} ol[id="#{field}"] > li[data-row-index="0"] a[data-desk-ref])
      assert view |> element(link) |> render() =~ title
    end

    refute has_element?(view, ~s(#{@form} ol[id="mixed"] a[data-desk-ref]))
  end

  test "the old Studio keeps its picker rows", c do
    {:ok, view, _html} = live(c.conn, c.studio)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    assert has_element?(view, ~s(#editor-form .bp-array-btn-remove[phx-value-field="categories"]))
    assert has_element?(view, ~s(#editor-form .bp-array-ref-row bp-reference-picker))
    refute has_element?(view, "#editor-form .dk-ref-array-row")
  end
end
