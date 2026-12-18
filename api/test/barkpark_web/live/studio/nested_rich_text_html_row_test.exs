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
  alias BarkparkWeb.EditorPost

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
    path: path,
    scope: scope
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

    # The edit was saved, not turned away.
    {:ok, draft} = Content.get_document("drafts.page-1", "htmlRowPage", @dataset, scope)
    assert [%{"_key" => "row0c0de0001", "body" => body}] = draft.content["sections"]
    assert words(body) == ["Synthetic words, then strong ones. More."]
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

  # Another writer (a `/v1` write, an import) replaces the row's body.
  defp written(scope, body) do
    rows_written(scope, [
      %{
        "_key" => "row0c0de0001",
        "_type" => "htmlRowSection",
        "heading" => "First",
        "body" => body
      }
    ])
  end

  defp rows_written(scope, rows) do
    content = %{"title" => "Page", "sections" => rows}

    {:ok, _} =
      Content.upsert_document(
        "htmlRowPage",
        %{"doc_id" => "drafts.page-1", "title" => "Page", "content" => content},
        @dataset,
        Keyword.put(scope, :source, :api)
      )
  end

  defp words(blocks) when is_list(blocks),
    do: for(%{"children" => cs} <- blocks, do: Enum.map_join(cs, & &1["text"]))

  defp words(html) when is_binary(html),
    do: html |> Barkpark.Content.PortableText.from_html() |> words()

  # The value the page is sent for the row's body: the page puts it into
  # the editor and its hidden input (`bp-rt-remote.js`).
  defp pushed(view) do
    assert_push_event(view, "bp:rt-remote", %{values: %{@name => %{html: html}}}, 3_000)
    html
  end

  defp drain(view) do
    {ref, _, _} = view.proxy

    receive do
      {^ref, {:push_event, _, _}} -> drain(view)
    after
      300 -> :ok
    end
  end

  @replaced ~s(<p class="lead">Replaced by <em>another writer</em>.</p>)
  @blocks [
    %{
      "_key" => "blk0c0de0001",
      "_type" => "block",
      "style" => "normal",
      "markDefs" => [],
      "children" => [
        %{"_key" => "spn0c0de0001", "_type" => "span", "marks" => [], "text" => "Now blocks."}
      ]
    }
  ]

  test "another writer's HTML string over the row's HTML string reaches its open editor", %{
    conn: conn,
    path: path,
    scope: scope
  } do
    {:ok, view, html} = live(conn, path)
    wrap = attr(one(html, @wrap), "id")
    drain(view)

    written(scope, @replaced)

    assert pushed(view) =~ "<em>another writer</em>"
    # Sent in place: the editor A may be typing in is not remounted.
    assert attr(one(render(view), @wrap), "id") == wrap
  end

  test "another writer's blocks over the row's HTML string reach its open editor", %{
    conn: conn,
    path: path,
    scope: scope
  } do
    {:ok, view, html} = live(conn, path)
    wrap = attr(one(html, @wrap), "id")
    drain(view)

    written(scope, @blocks)

    assert pushed(view) =~ "Now blocks."
    assert attr(one(render(view), @wrap), "id") == wrap
  end

  # Two keyless rows: a keyless row's editor id names its index, so only the
  # row mount count (`RowMounts`) tells the page another row sits there now.
  for {label, body, shown} <- [
        {"an HTML string", @replaced, "another writer"},
        {"blocks", @blocks, "Now blocks."}
      ] do
    test "A removes a keyless HTML-string row; the row moved up with #{label} is drawn anew", %{
      conn: conn,
      path: path,
      scope: scope
    } do
      rows_written(scope, [
        %{"_type" => "htmlRowSection", "heading" => "First", "body" => @stored_html},
        %{
          "_type" => "htmlRowSection",
          "heading" => "Second",
          "body" => unquote(Macro.escape(body))
        }
      ])

      {:ok, view, html} = live(conn, path)
      wrap = attr(one(html, @wrap), "id")

      later =
        EditorPost.press(view, "array_op", %{
          "action" => "remove_row",
          "field" => "sections",
          "path" => "doc[sections]",
          "index" => "0"
        })

      # A new wrapper id: the page mounts a new editor at index 0, with the
      # row now there in it and in its hidden input, not the removed one's.
      refute attr(one(later, @wrap), "id") == wrap
      assert attr(one(later, "#{@wrap} bp-rich-text-editor"), "value") =~ unquote(shown)
      assert attr(one(later, ~s(#{@wrap} input[name="#{@name}"])), "value") =~ unquote(shown)
    end
  end

  # Markup the editor does not draw (a class) is still another stored
  # string: the page's hidden input must take it, or an untouched save of
  # another field writes the old string back over the new one.
  test "another writer's class-only change of the row's HTML string reaches its hidden input", %{
    conn: conn,
    path: path,
    scope: scope
  } do
    {:ok, view, _html} = live(conn, path)
    drain(view)

    restyled = String.replace(@stored_html, ~s(class="lead"), ~s(class="aside"))
    written(scope, restyled)

    assert_push_event(view, "bp:rt-remote", %{values: %{@name => %{posted: posted}}}, 3_000)
    assert posted == restyled
  end

  # B writes another HTML string while A's post of the row's body is read
  # and written: two strings that draw differently are two values, never
  # one empty value each (`UnderLock`), so A's post never lands silently
  # over B's words.
  test "another writer's HTML string landing under A's row post holds A; B's words stay", %{
    conn: conn,
    path: path,
    scope: scope
  } do
    {:ok, view, _html} = live(conn, path)

    assert_push_event(view, "bp:rt-remote", %{values: %{@name => %{seq: seq, born: true}}}, 3_000)
    drain(view)

    later =
      BarkparkWeb.ObjectRichText.inside(view, fn -> written(scope, @replaced) end, fn ->
        view
        |> form("#editor-form")
        |> render_change(%{
          @name => "<p>Synthetic words, then <strong>strong ones</strong>. More.</p>",
          "_target" => [@name],
          "_bp_rt_seen" => ["#{@name}|#{seq}"]
        })
      end)

    {:ok, draft} = Content.get_document("drafts.page-1", "htmlRowPage", @dataset, scope)
    assert [%{"body" => body}] = draft.content["sections"]
    assert words(body) == ["Replaced by another writer."]
    assert later =~ "Someone else rewrote"
  end
end
