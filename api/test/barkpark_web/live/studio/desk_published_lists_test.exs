defmodule BarkparkWeb.Studio.DeskPublishedListsTest do
  @moduledoc """
  The desk's published perspective for the whole desk, as the TanStack
  Studio's (barkpark-studio `Structure.tsx` `ListPane`, `publishedListQuery`;
  `PaneLink.tsx` `withPerspective`; `Navbar.tsx`; rig
  `e2e/journeys/visual-editing.spec.ts` J63):

  - at `?perspective=published` a list reads published versions only: a
    row shows the published title over a newer draft, and a document that
    was never published is not listed;
  - its rows link with `?perspective=published`, so the document opens
    published and read-only;
  - the bar is `nav.navbar` with `data-perspective="published"`;
  - with no perspective the list reads drafts and links without it.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @published "?perspective=published"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "pl_post_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Pl post",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-published-lists-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id

    {:ok, _} =
      Auth.create_token(raw, "desk-published-lists", @dataset, ~w(read write admin), ws_id)

    # Published "Pub A" under a newer draft "Draft A"; "Pub B" published
    # only; "Draft C" never published.
    a = "pl-a-#{n}"
    b = "pl-b-#{n}"
    c = "pl-c-#{n}"

    for {id, title} <- [{a, "Pub A"}, {b, "Pub B"}] do
      {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => title}, @dataset)
      {:ok, _} = Content.publish_document(id, type, @dataset)
    end

    {:ok, _} =
      Content.upsert_document(
        type,
        %{"doc_id" => Content.draft_id(a), "title" => "Draft A"},
        @dataset
      )

    {:ok, _} =
      Content.upsert_document(
        type,
        %{"doc_id" => Content.draft_id(c), "title" => "Draft C"},
        @dataset
      )

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     type: type,
     ids: %{a: a, b: b, c: c}}
  end

  # The list pane's document rows, once its read has landed: {title, href}.
  defp rows(view) do
    eventually(fn ->
      rows =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query(~s(a[data-testid="pane-item"]))
        |> Enum.map(fn a ->
          frag = LazyHTML.from_fragment(LazyHTML.to_html(a))
          title = frag |> LazyHTML.query(".dk-row-title") |> LazyHTML.text() |> String.trim()
          {title, frag |> LazyHTML.attribute("href") |> List.first()}
        end)

      rows != [] && rows
    end)
  end

  defp eventually(fun, tries \\ 100) do
    case fun.() do
      falsy when falsy in [nil, false] and tries > 0 ->
        Process.sleep(20)
        eventually(fun, tries - 1)

      result ->
        result
    end
  end

  defp bar(html), do: html |> LazyHTML.from_document() |> LazyHTML.query("#studio-bar")

  test "published: the list reads published versions and its rows keep ?perspective=published",
       c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type}#{@published}")
    list = "#{c.base}/#{c.type}"

    assert Enum.sort(rows(view)) == [
             {"Pub A", "#{list};#{c.ids.a}#{@published}"},
             {"Pub B", "#{list};#{c.ids.b}#{@published}"}
           ]
  end

  test "drafts (control): the list reads drafts and its rows carry no perspective", c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type}")
    list = "#{c.base}/#{c.type}"

    assert Enum.sort(rows(view)) == [
             {"Draft A", "#{list};#{c.ids.a}"},
             {"Draft C", "#{list};#{c.ids.c}"},
             {"Pub B", "#{list};#{c.ids.b}"}
           ]
  end

  test "picking Published re-reads the open list, and Drafts reads it back", c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type}")
    assert "Draft C" in Enum.map(rows(view), &elem(&1, 0))

    render_patch(view, "#{c.base}/#{c.type}#{@published}")

    assert eventually(fn ->
             Enum.map(rows(view), &elem(&1, 0)) |> Enum.sort() == ["Pub A", "Pub B"]
           end)

    render_patch(view, "#{c.base}/#{c.type}")

    assert eventually(fn ->
             Enum.map(rows(view), &elem(&1, 0)) |> Enum.sort() == ["Draft A", "Draft C", "Pub B"]
           end)
  end

  test "a row opens the document published and read-only", c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type}#{@published}")
    {_, href} = Enum.find(rows(view), &(elem(&1, 0) == "Pub A"))

    view |> element(~s(a[data-testid="pane-item"][href="#{href}"])) |> render_click()
    assert_patch(view, href)

    assert eventually(fn ->
             has_element?(view, ~s([data-pane-editing] fieldset[data-desk-published-form]))
           end)
  end

  test "a menu's rows keep it too, and a hover reads the published list", c do
    {:ok, view, _html} = live(c.conn, "#{c.base}#{@published}")

    assert eventually(fn ->
             has_element?(view, ~s(a[data-desk-row][href="#{c.base}/content-types#{@published}"]))
           end)

    {:ok, view, _html} = live(c.conn, "#{c.base}/content-types#{@published}")

    href =
      eventually(fn ->
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("a[data-desk-row]")
        |> Enum.flat_map(&LazyHTML.attribute(&1, "href"))
        |> Enum.find(&String.contains?(&1, c.type))
      end)

    assert String.ends_with?(href, "/content-types;#{c.type}#{@published}")

    # `bp-desk.js` sends the row's href as it is, query and all.
    render_hook(view, "warm", %{"href" => href})
    view |> element(~s(a[data-desk-row][href="#{href}"])) |> render_click()

    assert eventually(fn ->
             Enum.map(rows(view), &elem(&1, 0)) |> Enum.sort() == ["Pub A", "Pub B"]
           end)
  end

  test "the bar is nav.navbar, marked published only at ?perspective=published", c do
    {:ok, _view, html} = live(c.conn, "#{c.base}/#{c.type}#{@published}")
    bar = bar(html)
    assert LazyHTML.tag(bar) == ["nav"]
    assert LazyHTML.attribute(bar, "class") |> hd() |> String.split() |> Enum.member?("navbar")
    assert LazyHTML.attribute(bar, "data-perspective") == ["published"]

    {:ok, _view, html} = live(c.conn, "#{c.base}/#{c.type}")
    bar = bar(html)
    assert LazyHTML.tag(bar) == ["nav"]
    assert LazyHTML.attribute(bar, "data-perspective") == []
  end

  # One navigation landmark, the bar: no navigation inside another. The
  # drawer's "Tools" nav sits in its closed modal `<dialog>` (hidden, as
  # TanStack's drawer is not drawn until opened), so it is left out.
  test "the desk's bar is its one navigation landmark, with none nested in it", c do
    for path <- ["#{c.base}/#{c.type}#{@published}", "#{c.base}/#{c.type}"] do
      {:ok, _view, html} = live(c.conn, path)
      doc = LazyHTML.from_document(html)
      count = fn sel -> doc |> LazyHTML.query(sel) |> Enum.count() end
      navs = ~s(nav, [role="navigation"])

      nested =
        ~s(nav nav, nav [role="navigation"], [role="navigation"] nav, ) <>
          ~s([role="navigation"] [role="navigation"])

      in_dialog = ~s(dialog nav, dialog [role="navigation"])

      assert count.(navs) - count.(in_dialog) == 1
      assert count.(nested) - count.(in_dialog) == 0
      assert count.(~s(#studio-bar.navbar)) == 1
    end
  end
end
