defmodule BarkparkWeb.Studio.StudioDeskFilteredTypeListTest do
  @moduledoc """
  Issue #22977 — a declared `documentTypeList` with a `content.<field> eq`
  filter opens its list in the LiveView Studio and lists exactly the matching
  documents.

  The reported shape: the demo `post` type's boolean `featured` field,
  filtered `{"content.featured": {"eq": true}}`, at place 2 of the desk with no
  `id`, so the desk names it `desk-2-post`. Clicking its row raised
  `Postgrex expected a binary, got true` inside the destination transition,
  and the Studio showed «Couldn't open "desk-2-post" — that view failed to
  load». The query side was fixed by `Content.Query` sending a JSON boolean or
  number as its JSON text (task-592dee75ffef0c06); this pins the whole path a
  user takes: the desk row, the click, the URL, the listed documents.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"
  @type_name "dftl_post"

  # A workspace of its own, as a hosted desk has: the schemas, documents and
  # desk live under its scope, not the default one.
  setup %{conn: conn} do
    default_ws = Tenancy.get_default_workspace()
    n = System.unique_integer([:positive])

    {:ok, ws} = Tenancy.create_workspace(%{slug: "dftl-#{n}", name: "Filtered list"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default Project"})
    {:ok, _} = Tenancy.create_dataset(proj, %{slug: @dataset, name: @dataset})

    raw = "dftl-admin-" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "dftl admin", @dataset, ["read", "write", "admin"], default_ws.id)

    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "owner")
    scope = [workspace_id: ws.id, project_id: proj.id]
    write = Keyword.put(scope, :source, :api)

    for {name, fields} <- [
          {@type_name,
           [
             %{"name" => "title", "title" => "Title", "type" => "string"},
             %{"name" => "category", "title" => "Category", "type" => "string"},
             %{"name" => "featured", "title" => "Featured", "type" => "boolean"}
           ]},
          {"deskStructure", [%{"name" => "items", "title" => "Items", "type" => "array"}]}
        ] do
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => name, "title" => name, "visibility" => "public", "fields" => fields},
          @dataset,
          scope
        )
    end

    # One document per corner: featured or not (or never set), news or not.
    for {key, title, content} <- [
          {"a", "Featured news", %{"category" => "news", "featured" => true}},
          {"b", "Featured sport", %{"category" => "sport", "featured" => true}},
          {"c", "Plain news", %{"category" => "news", "featured" => false}},
          {"d", "Unset sport", %{"category" => "sport"}}
        ] do
      {:ok, _} =
        Content.create_document(
          @type_name,
          %{
            "doc_id" => "dftl-#{key}-#{n}",
            "title" => title,
            "content" => Map.put(content, "title", title)
          },
          @dataset,
          write
        )
    end

    # No `id` on the filtered lists: the desk names each by place and type,
    # `desk-<place>-<type>`, the shape the issue reports.
    items = [
      %{"kind" => "documentTypeList", "type" => @type_name, "title" => "All posts"},
      %{"kind" => "divider", "title" => "Filtered"},
      %{
        "kind" => "documentTypeList",
        "type" => @type_name,
        "title" => "Featured posts",
        "filter" => %{"content.featured" => %{"eq" => true}}
      },
      %{
        "kind" => "documentTypeList",
        "type" => @type_name,
        "title" => "News posts",
        "filter" => %{"content.category" => %{"eq" => "news"}}
      }
    ]

    {:ok, _} =
      Content.create_document(
        "deskStructure",
        %{"doc_id" => "deskStructure", "title" => "Desk", "content" => %{"items" => items}},
        @dataset,
        write
      )

    {:ok, _} = Content.publish_document("deskStructure", "deskStructure", @dataset, scope)

    {:ok,
     conn: init_test_session(conn, %{"api_token" => raw}),
     ids: Map.new(~w(a b c d), &{&1, "dftl-#{&1}-#{n}"}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"}
  end

  # {desk id, the documents (by setup key) its filter keeps}
  @lists [
    {"desk-2-#{@type_name}", ~w(a b)},
    {"desk-3-#{@type_name}", ~w(a c)}
  ]

  for {id, want} <- @lists do
    @id id
    @want want

    test "#{id}: clicking the row opens the list with only its documents", %{
      conn: conn,
      base: base,
      ids: ids
    } do
      {:ok, view, html} = live(conn, base)
      assert html =~ ~s(id="item-#{@id}"), "the filtered list's row must render"

      html = view |> element(~s(button#item-#{@id})) |> render_click()
      refute_nav_error(html)
      assert_patch(view, base <> "/" <> @id)

      html = render(view)
      refute_nav_error(html)
      assert listed(html) == want_ids(ids, @want)
    end

    test "#{id}: a deep link opens the list with only its documents", %{
      conn: conn,
      base: base,
      ids: ids
    } do
      {:ok, _view, html} = live(conn, base <> "/" <> @id)
      refute_nav_error(html)
      assert listed(html) == want_ids(ids, @want)
    end
  end

  defp refute_nav_error(html) do
    refute html =~ ~s(data-test-id="studio-nav-error"),
           "the Studio named a failure instead of opening the list"

    refute html =~ "Couldn&#39;t open"
  end

  # Every document row the page renders, by the id it selects — sorted, but
  # not de-duplicated, so a doubled row, a stray document or a missing one
  # all change the list.
  defp listed(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query(".pane-doc-item .bp-doc-row-body")
    |> LazyHTML.attribute("phx-value-id")
    |> Enum.sort()
  end

  defp want_ids(ids, keys), do: keys |> Enum.map(&Map.fetch!(ids, &1)) |> Enum.sort()
end
