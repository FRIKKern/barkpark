defmodule BarkparkWeb.Studio.NestedRichTextHtmlRowTest do
  @moduledoc """
  #26099: a richText subfield of an array row whose stored value is an HTML
  string (an import, a `/v1` write) came up as a plain input showing the raw
  HTML, turned into the rich editor only after a later save, and the save
  closed the row the person was typing in.

  The schemas, text, ids and keys are synthetic.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  @dataset "production"

  @schemas [
    %{
      "name" => "htmlRowSection",
      "kind" => "object",
      "title" => "Section",
      "fields" => [
        %{"name" => "heading", "type" => "string"},
        %{"name" => "body", "type" => "richText"}
      ]
    },
    %{
      "name" => "htmlRowPage",
      "title" => "Page",
      "fields" => [
        %{"name" => "title", "type" => "string"},
        %{
          "name" => "sections",
          "type" => "arrayOf",
          "ordered" => true,
          "of" => [%{"name" => "htmlRowSection", "type" => "htmlRowSection"}]
        }
      ]
    }
  ]

  # A class the editor does not draw: an untouched save must keep it.
  @stored_html ~s(<p class="lead">Synthetic words, then <strong>strong ones</strong>.</p>)

  setup %{conn: conn} do
    default_ws = Tenancy.get_default_workspace()
    suffix = System.unique_integer([:positive])

    {:ok, ws} = Tenancy.create_workspace(%{slug: "htmlrow-#{suffix}", name: "HTML rows"})
    {:ok, proj} = Tenancy.create_project(ws, %{slug: "default", name: "Default Project"})
    {:ok, _ds} = Tenancy.create_dataset(proj, %{slug: @dataset, name: "production"})

    raw = "htmlrow-token-" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "htmlrow", @dataset, ["read", "write", "admin"], default_ws.id)

    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "owner")
    scope = [workspace_id: ws.id, project_id: proj.id]

    for s <- @schemas, do: {:ok, _} = Content.upsert_schema(s, @dataset, scope)

    content = %{
      "title" => "Page",
      "sections" => [
        %{
          "_key" => "row0c0de0001",
          "_type" => "htmlRowSection",
          "heading" => "First",
          "body" => @stored_html
        }
      ]
    }

    {:ok, _} =
      Content.upsert_document(
        "htmlRowPage",
        %{"doc_id" => "page-1", "title" => "Page", "status" => "published", "content" => content},
        @dataset,
        Keyword.put(scope, :source, :api)
      )

    {:ok, _} = Content.publish_document("page-1", "htmlRowPage", @dataset, scope)

    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok,
     scope: scope,
     conn: conn,
     path: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/htmlRowPage/page-1"}
  end

  @body ~s([data-subfield-name="body"])
  @name "doc[sections][0].body"
  @wrap ~s([data-pt-subfield="doc[sections][0].body"])

  defp one(html, selector) do
    [el] = html |> LazyHTML.from_fragment() |> LazyHTML.query(selector) |> Enum.to_list()
    el
  end

  defp attr(el, name), do: el |> LazyHTML.attribute(name) |> List.first()

  test "an HTML string in a row's richText opens in the rich editor at load", %{
    conn: conn,
    path: path
  } do
    {:ok, view, html} = live(conn, path)

    assert has_element?(view, "#{@wrap} bp-rich-text-editor")
    refute has_element?(view, ~s(#{@body} input[type="text"]))
    refute has_element?(view, "#{@body} textarea")

    # The editor draws the stored HTML; its source is not shown as text.
    assert attr(one(html, "#{@wrap} bp-rich-text-editor"), "value") =~
             "<strong>strong ones</strong>"
  end

  test "a save of the row's own richText leaves the row and its editor in place", %{
    conn: conn,
    path: path
  } do
    {:ok, view, html} = live(conn, path)
    row = one(html, "details.bp-array-item")
    wrap = one(html, @wrap)

    saved =
      view
      |> form("#editor-form")
      |> render_change(%{
        @name => "<p>Synthetic words, then <strong>strong ones</strong>. More.</p>",
        "_target" => [@name]
      })

    # The same row element, which leaves `open` to the browser
    # (`JS.ignore_attributes("open")`): a row the person opened stays open.
    later = one(saved, "details.bp-array-item")
    assert attr(later, "id") == attr(row, "id")
    assert attr(later, "phx-mounted") =~ ~s("ignore_attrs")
    assert attr(later, "phx-mounted") =~ ~s("open")

    # The editor typed in is the same ignored element after the save: nothing
    # is swapped under the caret.
    assert attr(one(saved, @wrap), "id") == attr(wrap, "id")
    assert has_element?(view, "#{@wrap} bp-rich-text-editor")
    refute has_element?(view, ~s(#{@body} input[type="text"]))
  end

  test "an untouched HTML string saves as stored when another field of the row is edited", %{
    conn: conn,
    path: path,
    scope: scope
  } do
    {:ok, view, html} = live(conn, path)

    # The browser posts the hidden input as drawn.
    posted = attr(one(html, ~s(#{@wrap} input[name="#{@name}"])), "value")
    assert posted == @stored_html

    view
    |> form("#editor-form", %{"doc[sections][0].heading" => "Renamed", @name => posted})
    |> render_change(%{"_target" => ["doc[sections][0].heading"]})

    {:ok, draft} = Content.get_document("drafts.page-1", "htmlRowPage", @dataset, scope)
    assert [%{"heading" => "Renamed", "body" => @stored_html}] = draft.content["sections"]
  end
end
