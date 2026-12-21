defmodule BarkparkWeb.Studio.DeskValidationUrlTest do
  @moduledoc """
  J13, nested (barkpark-studio `e2e/journeys/nested-validation.spec.ts`, its
  first test): a `url` field in an array item that holds no web address is a
  validation error named "Links / External link / URL", "Not a valid URL",
  as the TanStack Studio's `typeRule` finds it (`Content.TypeShape`). It
  draws the header's Validation button, is listed in the panel, and blocks
  Publish; it never refuses the save. Picking it opens the item's dialog
  and focuses the field (`bp-desk-validation.js`).

  Every type and document a test reads is made in this setup.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Validation
  alias Barkpark.Tenancy

  @dataset "production"
  @pane "[data-pane-editing]"
  @button ~s(#{@pane} .pane-header button.validation-btn[aria-label="Validation"])
  @panel ~s(#{@pane} aside.inspector.validation[aria-label="Validation"])
  @publish ~s(#{@pane} .doc-footer button[data-desk-publish])
  @inspect_param "inspect=sanity%2Fstructure%2Fvalidation"
  @problem ~s|#{@panel} button.problem[data-desk-problem='links[_key=="l1"].url']|

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "vu_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Linked #{n}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "links",
              "title" => "Links",
              "type" => "arrayOf",
              "of" => %{
                "type" => "composite",
                "options" => %{
                  "typeField" => "kind",
                  "fieldsByType" => %{"externalLink" => ["title", "url"]}
                },
                "fields" => [
                  %{
                    "name" => "kind",
                    "title" => "Kind",
                    "type" => "select",
                    "options" => [%{"value" => "externalLink", "title" => "External link"}]
                  },
                  %{"name" => "title", "title" => "Title", "type" => "string"},
                  %{"name" => "url", "title" => "URL", "type" => "url"}
                ]
              }
            }
          ]
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    raw = "desk-validation-url-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id

    {:ok, _} =
      Auth.create_token(raw, "desk-validation-url", @dataset, ~w(read write admin), ws_id)

    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, type: type, n: n}
  end

  defp links(url),
    do: [%{"_key" => "l1", "kind" => "externalLink", "title" => "Bad link", "url" => url}]

  defp draft(c, name, content) do
    id = "vu-#{name}-#{c.n}"

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> id, "title" => "Probe #{name}", "content" => content},
        @dataset
      )

    id
  end

  defp open(c, id, params \\ "") do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type};#{id}#{params}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#{@pane} #editor-form") end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp text(html),
    do: html |> String.replace(~r/<[^>]+>/, " ") |> String.replace(~r/\s+/, " ") |> String.trim()

  test "an array item's url that is no address: the button, the entry, Publish blocked", c do
    view = open(c, draft(c, "bad", %{"links" => links("not a url")}))

    assert has_element?(view, ~s(#{@button}[data-level="error"][data-problems="1"]))
    assert has_element?(view, ~s(#{@publish}[disabled]))

    view |> element(@button) |> render_click()
    assert_patch(view)

    assert view |> element(@problem) |> render() |> text() ==
             "Links / External link / URL Not a valid URL"

    # The press names the row, for the jump to open its dialog.
    assert view |> element(@problem) |> render() =~ ~s(&quot;item&quot;:&quot;0&quot;)
  end

  test "an item's dialog names its inputs by the item's path, the jump's target", c do
    view = open(c, draft(c, "ids", %{"links" => links("https://example.com")}))

    # As Sanity's Studio names them: the problem's path is the input's id.
    assert has_element?(
             view,
             ~s|#{@pane} dialog[data-desk-item-dialog] input[id='links[_key=="l1"].url'][value="https://example.com"]|
           )

    assert has_element?(
             view,
             ~s|#{@pane} dialog[data-desk-item-dialog] label[for='links[_key=="l1"].url']|
           )
  end

  test "an address that is not http or https, or carries a password, in TanStack's words", c do
    scheme =
      open(c, draft(c, "scheme", %{"links" => links("mailto:a@b.no")}), ",#{@inspect_param}")

    assert scheme |> element(@problem) |> render() |> text() ==
             "Links / External link / URL Does not match allowed protocols/schemes"

    login =
      open(c, draft(c, "login", %{"links" => links("https://u:p@x.no")}), ",#{@inspect_param}")

    assert login |> element(@problem) |> render() |> text() ==
             "Links / External link / URL Username/password not allowed"
  end

  test "a good address is no problem", c do
    view = open(c, draft(c, "good", %{"links" => links("https://example.com")}))

    refute has_element?(view, @button)
    refute has_element?(view, ~s(#{@publish}[disabled]))
  end

  test "the words are Norwegian in an nb-NO workspace", c do
    id = draft(c, "nb", %{"links" => links("not a url")})
    {:ok, _} = Tenancy.set_workspace_locale(Tenancy.get_default_workspace(), "nb-NO")

    view = open(c, id, ",#{@inspect_param}")
    # The panel's own name is Norwegian too, so it is found by its class.
    entry =
      ~s|#{@pane} aside.validation button.problem[data-desk-problem='links[_key=="l1"].url']|

    assert view |> element(entry) |> render() |> text() =~ "Ikke en gyldig URL"
  end

  test "the save path does not refuse it: the rule is the desk's, as TanStack's browser rule" do
    content = %{"links" => links("not a url")}

    schema = %{
      "fields" => [
        %{
          "name" => "links",
          "type" => "arrayOf",
          "of" => %{"type" => "composite", "fields" => [%{"name" => "url", "type" => "url"}]}
        }
      ]
    }

    assert {:ok, ^content} = Validation.validate(content, "t", schema)
  end

  # A published row with a good address, and a draft over it with `url`.
  defp published_with_draft(c, name, url) do
    id = "vu-#{name}-#{c.n}"
    good = %{"links" => links("https://example.com/old")}

    {:ok, _} =
      Content.create_document(
        c.type,
        %{"doc_id" => id, "title" => "Live #{name}", "content" => good},
        @dataset
      )

    {:ok, _} = Content.publish_document(id, c.type, @dataset)

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> id, "title" => "Probe #{name}", "content" => links_doc(url)},
        @dataset
      )

    id
  end

  defp links_doc(url), do: %{"links" => links(url)}

  defp published(c, id) do
    {:ok, doc} = Content.get_document(id, c.type, @dataset)
    Map.take(doc, [:title, :content, :rev])
  end

  test "a forged Publish press on a draft whose url is no http(s) address is refused", c do
    for {name, url} <- [{"forged", "not a url"}, {"forged-scheme", "mailto:a@b.no"}] do
      id = published_with_draft(c, name, url)
      before = published(c, id)
      view = open(c, id)
      assert has_element?(view, ~s(#{@publish}[disabled]))

      # The button is greyed out; the press is sent anyway, and a review
      # dialog, should one open, is approved too.
      BarkparkWeb.EditorPost.press(view, "publish", %{})
      reviewed? = has_element?(view, "#publish-review #approve-publication")
      if reviewed?, do: BarkparkWeb.PublishReviewTestHelpers.confirm(view)

      assert published(c, id) == before
      refute reviewed?
      assert render(view) =~ "Fix validation errors before publishing"
    end
  end

  test "a draft with an https address still publishes", c do
    id = published_with_draft(c, "ok", "https://example.com/new")
    view = open(c, id)
    refute has_element?(view, ~s(#{@publish}[disabled]))

    BarkparkWeb.PublishReviewTestHelpers.publish(view)

    assert eventually(fn ->
             get_in(published(c, id), [:content, "links", Access.at(0), "url"]) ==
               "https://example.com/new"
           end)
  end

  test "the jump opens a shut item dialog the way its preview does" do
    js = File.read!(Application.app_dir(:barkpark, "priv/static/assets/bp-desk-validation.js"))

    assert js =~ ~s|dialog[data-desk-item-dialog]|
    assert js =~ ~s|:scope > [data-desk-item-open]|
    # A desk row is an <li>, not the old Studio's <details>.
    assert js =~ ~s|li[data-row-index]|
  end
end
