defmodule BarkparkWeb.Studio.DeskPublishedLinksTest do
  @moduledoc """
  At `?perspective=published` every link the desk draws keeps it, as the
  TanStack Studio's `withPerspective` (barkpark-studio `lib/perspective.ts`,
  `PaneLink.tsx`, `Navbar.tsx`; rig J63): a pane's ×, the editor's × and
  Split, the navbar's own tools (Structure, Vision), a search hit, and a
  list search's rows, which read published versions only. With no
  perspective none of them carries one.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Desk.{ListSearch, Panes, Search}

  @dataset "production"
  @published "?perspective=published"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "pk_post_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Pk post",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-published-links-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id

    {:ok, _} =
      Auth.create_token(raw, "desk-published-links", @dataset, ~w(read write admin), ws_id)

    # Published "Pub A" under a newer draft "Draft A"; "Pub B" published only.
    a = "pk-a-#{n}"
    b = "pk-b-#{n}"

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

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     type: type,
     a: a}
  end

  defp hrefs(view, selector) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(selector)
    |> Enum.flat_map(&LazyHTML.attribute(&1, "href"))
  end

  defp eventually(fun, tries \\ 100) do
    case fun.() do
      falsy when falsy in [nil, false, []] and tries > 0 ->
        Process.sleep(20)
        eventually(fun, tries - 1)

      result ->
        result
    end
  end

  # The pane ×, the editor's × and Split right, and the navbar's Structure,
  # Vision and Media, once the editor is up.
  defp links(view) do
    eventually(fn -> has_element?(view, "[data-desk-split-right]") end)

    %{
      closes: hrefs(view, "a.dk-close"),
      split: hrefs(view, "a[data-desk-split-right]"),
      tools:
        hrefs(
          view,
          ~s(#studio-bar .dk-nav > a[data-test-id="top-menu-tab"], #studio-bar .dk-nav > a)
        )
    }
  end

  test "published: the ×s, Split and the desk's own tools keep ?perspective=published", c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type};#{c.a}#{@published}")
    %{closes: closes, split: [split], tools: tools} = links(view)

    assert closes != [] and Enum.all?(closes, &String.ends_with?(&1, @published)), inspect(closes)
    assert String.ends_with?(split, @published)
    assert "#{c.base}#{@published}" in tools, inspect(tools)

    assert Enum.any?(tools, &String.ends_with?(&1, "/_desk/_tools/vision#{@published}")),
           inspect(tools)

    # Media and API are pages of their own, not the desk's: they take no perspective.
    assert Enum.count(tools, &String.contains?(&1, "perspective")) == 2, inspect(tools)
  end

  test "an incoming reference keeps ?perspective=published", c do
    n = System.unique_integer([:positive])
    post = "pk_ref_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => post,
          "title" => "Pk refs",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "about", "title" => "About", "type" => "reference", "to" => [c.type]}
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.upsert_document(
        post,
        %{
          "doc_id" => "pk-ref-#{n}",
          "title" => "Refers",
          "content" => %{"about" => %{"_ref" => c.a, "_type" => "reference"}}
        },
        @dataset
      )

    inspect = ",inspect=sanity%2Fstructure%2Fincoming-references"
    panel = ~s|aside.inspector.incoming:not([hidden]) a[href*="pk-ref-#{n}"]|

    for {query, kept?} <- [{@published, true}, {"", false}] do
      {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type};#{c.a}#{inspect}#{query}")
      assert [href] = eventually(fn -> hrefs(view, panel) end)
      assert String.ends_with?(href, @published) == kept?, href
    end
  end

  test "drafts (control): none of them carries a perspective", c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type};#{c.a}")
    %{closes: closes, split: split, tools: tools} = links(view)

    assert closes != []
    refute Enum.any?(closes ++ split ++ tools, &String.contains?(&1, "perspective"))
  end

  test "a search hit keeps the page's perspective" do
    hit = %{type: "post", id: "p1", title: "One", type_title: "Post", status: "published"}

    html =
      render_component(&Search.box/1,
        query: "One",
        hits: [hit],
        root: %Barkpark.Structure.Node{items: []},
        base: "/d",
        perspective: :published
      )

    [href] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("a[data-desk-hit]")
      |> LazyHTML.attribute("href")

    assert String.ends_with?(href, @published)

    html =
      render_component(&Search.box/1,
        query: "One",
        hits: [hit],
        root: %Barkpark.Structure.Node{items: []},
        base: "/d"
      )

    [href] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("a[data-desk-hit]")
      |> LazyHTML.attribute("href")

    refute href =~ "perspective"
  end

  test "a list search reads published versions at published, drafts otherwise", c do
    titles = fn perspective ->
      ListSearch.read(c.type, "Pub", nil, @dataset, [], "Pk post", perspective).entries
      |> Enum.filter(&is_map/1)
      |> Enum.map(& &1.title)
      |> Enum.sort()
    end

    assert titles.(:published) == ["Pub A", "Pub B"]
    assert titles.(:drafts) == ["Pub B"]
  end

  test "Panes.in_perspective/2 follows the stamp the page put on its panes" do
    panes = Panes.parse("post;p1")
    assert Panes.in_perspective("/d/post", panes) == "/d/post"

    assert Panes.in_perspective("/d/post", Panes.with_perspective(panes, :published)) ==
             "/d/post" <> @published

    assert Panes.in_perspective("/d/post", Panes.with_perspective(panes, :drafts)) == "/d/post"
  end
end
