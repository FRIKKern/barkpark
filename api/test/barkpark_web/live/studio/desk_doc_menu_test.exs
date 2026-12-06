defmodule BarkparkWeb.Studio.DeskDocMenuTest do
  @moduledoc """
  R21: the edit pane's "…" menu (`DocMenu`). Sanity's specs open a document's
  actions with a button named "Show document actions" (or by the substring
  "Document actions") and pick Publish, Unpublish, History, Duplicate or
  Delete from a menu. The desk had no such button, so 8 specs stopped there.
  Each item sends the Studio's own event; the Studio decides which exist.

  R24: Sanity's pane footer has the same actions behind "Open document
  actions" (`DocumentPane`); the specs click it by that exact name, or as the
  LAST "Document actions" button. The desk draws it below the editor. The
  old Studio has neither.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @button ~s([data-pane-editing] .pane-header button[aria-label="Show document actions"][aria-haspopup="menu"][popovertarget])
  @menu ~s([data-pane-editing] [role="menu"][popover][id$="-editor-actions"])
  @footer ~s([data-pane-editing] .dk-edit-footer)
  @footer_button ~s(#{@footer} button[aria-label="Open document actions"][aria-haspopup="menu"][popovertarget])
  @footer_menu ~s(#{@footer} [role="menu"][popover])

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "menu_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Menu #{type}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    id = "menu-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Here"}, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    raw = "desk-menu-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-menu", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, type: type, id: id}
  end

  defp open(c, type, id) do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{type};#{id}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  # Waits on the page's own reads (render_async) as well as on time.
  defp poll(view, fun, tries \\ 50) do
    render_async(view, 5_000)

    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(100) && poll(view, fun, tries - 1)
    end
  end

  defp items(view, menu \\ @menu) do
    html = view |> element(menu) |> render()
    for [_, label] <- Regex.scan(~r/role="menuitem"[^>]*>\s*([^<]+?)\s*</, html), do: label
  end

  test "the edit pane's header has a menu button for the document's actions", c do
    view = open(c, c.type, c.id)

    assert has_element?(view, @button)

    menu_id =
      view |> element(@menu) |> render() |> then(&Regex.run(~r/id="([^"]+)"/, &1)) |> List.last()

    assert has_element?(view, ~s(#{@button}[popovertarget="#{menu_id}"]))
    assert has_element?(view, ~s(#{@menu}[aria-labelledby="#{menu_id}-button"]))

    labels = items(view)
    for label <- ["History", "Duplicate", "Delete"], do: assert(label in labels, inspect(labels))
    assert Enum.any?(labels, &(&1 in ["Publish", "Unpublish"])), inspect(labels)

    # The specs count the header's icon buttons by `.icon-btn` with a tip (J57).
    tipped = ~s([data-pane-editing] .pane-header .icon-btn[data-tip])
    assert has_element?(view, ~s(#{tipped}[aria-label="Show document actions"]))
    assert has_element?(view, ~s(#{tipped}.dk-close))
  end

  test "an item sends the Studio's own event: Duplicate makes a copy", c do
    view = open(c, c.type, c.id)
    count = fn -> length(Content.list_documents(c.type, @dataset, perspective: :drafts)) end
    before = count.()

    BarkparkWeb.EditorPost.press_on(
      view,
      element(view, ~s(#{@menu} [data-desk-doc-action="duplicate-doc"]))
    )

    assert eventually(fn -> count.() == before + 1 end), "no copy was made"
  end

  test "no menu over a document deleted elsewhere", c do
    view = open(c, c.type, c.id)
    {:ok, _} = Content.delete_document(c.id, c.type, @dataset)
    send(view.pid, {:document_changed, %{type: c.type, doc_id: c.id, mutation: "delete"}})

    assert eventually(fn -> has_element?(view, "[data-desk-edit-gone]") end)
    refute has_element?(view, @button)
    refute has_element?(view, @footer)
  end

  test "the edit pane's footer has an Open document actions button with the same items", c do
    view = open(c, c.type, c.id)

    assert has_element?(view, @footer_button)
    # TanStack's `.doc-footer .menu-wrap > .icon-btn` (J46 measures it), and
    # not in the header: J57 counts the header's icon buttons.
    assert has_element?(
             view,
             ~s([data-pane-editing] .doc-footer .menu-wrap > button.icon-btn[aria-label="Open document actions"])
           )

    refute has_element?(
             view,
             ~s([data-pane-editing] .pane-header button[aria-label="Open document actions"])
           )

    menu_id =
      view
      |> element(@footer_menu)
      |> render()
      |> then(&Regex.run(~r/id="([^"]+)"/, &1))
      |> List.last()

    assert has_element?(view, ~s(#{@footer_button}[popovertarget="#{menu_id}"]))
    # "Incoming references" is the header's alone, as the TanStack Studio's.
    # Incoming references, Copy document and Paste document are the header's
    # alone, as TanStack's DocHeaderMenu has them.
    assert items(view, @footer_menu) ==
             items(view) -- ["Incoming references", "Copy document", "Paste document"]

    # The specs' `getByRole('button', {name: 'Document actions'}).last()` is this one.
    html = view |> element("[data-pane-editing]") |> render()
    names = for [_, n] <- Regex.scan(~r/aria-label="([^"]*[Dd]ocument actions)"/, html), do: n
    assert List.last(names) == "Open document actions", inspect(names)
  end

  test "the footer's Duplicate makes a copy too", c do
    view = open(c, c.type, c.id)
    count = fn -> length(Content.list_documents(c.type, @dataset, perspective: :drafts)) end
    before = count.()

    BarkparkWeb.EditorPost.press_on(
      view,
      element(view, ~s(#{@footer_menu} [data-desk-doc-action="duplicate-doc"]))
    )

    assert eventually(fn -> count.() == before + 1 end), "no copy was made"
  end

  # Sanity's "Discard changes": a draft over a published document can be
  # thrown away from the menu. The desk offered Publish, History, Duplicate
  # and Delete, and no way back to the published version but Delete.
  describe "Discard changes" do
    setup c do
      {:ok, _} = Content.publish_document(c.id, c.type, @dataset)

      {:ok, _} =
        Content.upsert_document(
          c.type,
          %{"doc_id" => "drafts." <> c.id, "title" => "Edited"},
          @dataset
        )

      :ok
    end

    test "a draft over a published document: the menus offer Discard changes, in Sanity's words",
         c do
      view = open(c, c.type, c.id)

      assert "Discard changes" in items(view), inspect(items(view))
      assert "Discard changes" in items(view, @footer_menu), inspect(items(view, @footer_menu))
      refute "Discard draft" in items(view)
    end

    test "Discard changes asks first in the desk's own dialog, then the published version is back",
         c do
      view = open(c, c.type, c.id)

      BarkparkWeb.EditorPost.press_on(
        view,
        element(view, ~s(#{@menu} [data-desk-doc-action="discard-draft"]))
      )

      # The TanStack Studio's `ConfirmDialog` (DocumentPane.tsx), the spec's
      # (lifecycle.spec.ts J04) names: never the old Studio's modal.
      dialog = ~s([data-pane-editing] [role=dialog][aria-modal=true][data-desk-dialog="discard"])
      assert view |> element("#{dialog} h2") |> render() =~ "Discard changes?"

      assert view |> element("#{dialog} .dk-dialog-body") |> render() =~
               "Are you sure you want to discard all changes since last published?"

      assert has_element?(view, ~s(#{dialog} button[data-modal-focus]), "Cancel")
      refute has_element?(view, "#discard-modal-dialog")
      # Asked, not done.
      assert {:ok, %{}} = Content.get_document("drafts." <> c.id, c.type, @dataset)

      BarkparkWeb.EditorPost.press_on(
        view,
        element(view, ~s(#{dialog} button[data-desk-confirm="discard"]), "Discard changes")
      )

      assert poll(view, fn ->
               match?({:error, _}, Content.get_document("drafts." <> c.id, c.type, @dataset))
             end),
             "the draft is still there"

      assert {:ok, %{title: "Here"}} = Content.get_document(c.id, c.type, @dataset)
      # Still the desk, on the same document, now the published version.
      render_async(view, 5_000)
      refute has_element?(view, dialog)

      title = ~s([data-pane-editing] #editor-form input[name="doc[title]"][value="Here"])
      assert poll(view, fn -> has_element?(view, title) end), "the form kept the discarded draft"

      refute "Discard changes" in items(view)
    end

    test "a draft made by typing in the open document: Discard changes is offered", c do
      {:ok, _} = Content.discard_draft(c.id, c.type, @dataset)
      view = open(c, c.type, c.id)
      refute "Discard changes" in items(view)

      view |> element("#editor-form") |> render_change(%{"doc" => %{"title" => "Typed"}})
      render_async(view, 5_000)

      assert poll(view, fn -> "Discard changes" in items(view) end), inspect(items(view))
    end
  end

  test "control: a document never published has no Discard changes", c do
    view = open(c, c.type, c.id)
    refute "Discard changes" in items(view)
    refute has_element?(view, ~s([data-desk-doc-action="discard-draft"]))
  end

  # Control: the old Studio's editor draws neither button.
  test "the old Studio has no document actions menu", c do
    {:ok, _view, html} =
      live(c.conn, String.replace(c.base, "/_desk", "") <> "/#{c.type}/#{c.id}")

    assert html =~ ~s(id="editor-form"), "the old Studio's editor did not render"
    refute html =~ "Open document actions"
    refute html =~ "Show document actions"
    refute html =~ "dk-edit-footer"
  end
end
