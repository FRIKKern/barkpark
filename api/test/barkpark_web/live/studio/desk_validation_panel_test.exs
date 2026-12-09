defmodule BarkparkWeb.Studio.DeskValidationPanelTest do
  @moduledoc """
  WP3: Sanity's Validation inspector on the desk's edit pane
  (`Desk.ValidationPanel`), by the names barkpark-studio's
  `e2e/journeys/nested-validation.spec.ts` (J13) finds it by: a header button
  named "Validation", a `complementary` named "Validation" that lists each
  problem as a button, and a jump that picks the field's group. Publish is
  greyed out while an error blocks it.

  Every type and document a test reads is made in this setup.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Desk.ValidationPanel

  @dataset "production"
  @pane "[data-pane-editing]"
  @button ~s(#{@pane} .pane-header button.validation-btn[aria-label="Validation"])
  @panel ~s(#{@pane} aside.inspector.validation[aria-label="Validation"])
  @publish ~s(#{@pane} .doc-footer button[data-desk-publish])
  @tip ~s(#{@pane} .doc-footer span.publish-tip)
  @inspect_param "inspect=sanity%2Fstructure%2Fvalidation"
  @blocked "There are validation errors that need to be fixed before this document can be published"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "vp_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Validated #{n}",
          "visibility" => "public",
          "groups" => [
            %{"name" => "content", "title" => "Content", "default" => true},
            %{"name" => "meta", "title" => "Meta"}
          ],
          "fieldsets" => [
            %{
              "name" => "more",
              "title" => "More",
              "options" => %{"collapsible" => true, "collapsed" => true}
            }
          ],
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string", "group" => "content"},
            %{"name" => "website", "title" => "Website", "type" => "url", "group" => "content"},
            %{
              "name" => "excerpt",
              "title" => "Excerpt",
              "type" => "string",
              "group" => "content",
              "validation" => %{"max" => 10, "level" => "warning"}
            },
            %{
              "name" => "code",
              "title" => "Code",
              "type" => "string",
              "group" => "content",
              "validation" => %{"pattern" => "^[a-z]+$"}
            },
            %{
              "name" => "rating",
              "title" => "Rating",
              "type" => "number",
              "group" => "meta",
              "validation" => %{"min" => 0, "max" => 5}
            },
            %{
              "name" => "summary",
              "title" => "Summary",
              "type" => "string",
              "group" => ["meta", "content"]
            },
            %{
              "name" => "limit",
              "title" => "Limit",
              "type" => "number",
              "fieldset" => "more",
              "validation" => %{"max" => 10}
            },
            %{
              "name" => "links",
              "title" => "Links",
              "type" => "arrayOf",
              "group" => "meta",
              "of" => %{
                "type" => "composite",
                "options" => %{"typeField" => "kind"},
                "fields" => [
                  %{
                    "name" => "kind",
                    "title" => "Kind",
                    "type" => "select",
                    "options" => [%{"value" => "externalLink", "title" => "External link"}]
                  },
                  %{
                    "name" => "url",
                    "title" => "URL",
                    "type" => "string",
                    "validation" => %{"required" => true}
                  }
                ]
              }
            }
          ]
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    raw = "desk-validation-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-validation", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, type: type, n: n}
  end

  # A draft of the setup's type holding `content`.
  defp draft(c, name, content) do
    id = "vp-#{name}-#{c.n}"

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

  test "a document with an error: the button, the panel, the problem in TanStack's words", c do
    id = draft(c, "rating", %{"rating" => 9})
    view = open(c, id)

    assert has_element?(view, ~s(#{@button}[aria-pressed="false"][data-level="error"]))
    refute has_element?(view, @panel)

    view |> element(@button) |> render_click()
    assert_patch(view)

    assert has_element?(view, ~s(#{@button}[aria-pressed="true"]))
    assert has_element?(view, ~s(#{@panel} h2), "Validation")
    assert has_element?(view, ~s(#{@panel} button[aria-label="Close validation"]))

    problem =
      ~s(#{@panel} ul.problems button.problem[data-level="error"][data-desk-problem="rating"])

    assert view |> element(problem) |> render() |> text() ==
             "Rating Must be lower than or equal to 5"

    # No note says the inspector is not shown.
    refute has_element?(view, "#{@pane} [data-desk-left-out]")
  end

  test "the panel is open from the URL, and its close button takes it out", c do
    id = draft(c, "url", %{"rating" => 9})
    view = open(c, id, ",#{@inspect_param}")

    assert has_element?(view, @panel)

    view |> element(~s(#{@panel} button[aria-label="Close validation"])) |> render_click()
    path = assert_patch(view)

    refute path =~ "inspect"
    refute has_element?(view, @panel)
    assert has_element?(view, ~s(#{@button}[aria-pressed="false"]))
  end

  test "picking a problem in another group selects that field's group", c do
    id = draft(c, "group", %{"rating" => 9})
    view = open(c, id, ",#{@inspect_param}")

    assert has_element?(view, ~s(#{@pane} [role="tab"][aria-selected="true"]), "Content")
    refute has_element?(view, ~s(#{@pane} [id="rating"]))

    problem = ~s(#{@panel} button.problem[data-desk-problem="rating"])
    # The jump itself is the browser's: the press says which field.
    assert view |> element(problem) |> render() =~ "desk:goto-field"

    view |> element(problem) |> render_click()

    assert has_element?(view, ~s(#{@pane} [role="tab"][aria-selected="true"]), "Meta")
    assert has_element?(view, ~s(#{@pane} [id="rating"]))
    assert has_element?(view, @panel)
  end

  test "a field in a folded fieldset is listed by its path", c do
    id = draft(c, "fold", %{"limit" => 50})
    view = open(c, id, ",#{@inspect_param}")

    problem = ~s(#{@panel} button.problem[data-desk-problem="limit"])

    assert view |> element(problem) |> render() |> text() ==
             "Limit Must be lower than or equal to 10"

    # Limit is in no group, so the Content tab does not draw it.
    refute has_element?(view, ~s(#{@pane} fieldset[data-fieldset="more"]))

    view |> element(problem) |> render_click()

    # All fields now, and the fieldset still folded: the browser opens it.
    assert has_element?(view, ~s(#{@pane} [role="tab"][aria-selected="true"]), "All fields")

    assert has_element?(
             view,
             ~s(#{@pane} fieldset[data-fieldset="more"] .object-toggle[aria-expanded="false"])
           )
  end

  test "an array item's field: its parents' titles and the item's key in the path", c do
    links = [%{"_key" => "l1", "kind" => "externalLink"}]
    id = draft(c, "nested", %{"links" => links})
    view = open(c, id, ",#{@inspect_param}")

    problem = ~s|#{@panel} button.problem[data-desk-problem='links[_key=="l1"].url']|

    assert view |> element(problem) |> render() |> text() ==
             "Links / External link / URL Required"
  end

  test "an array item's problem: the press names the row and replaces the URL", c do
    links = [%{"_key" => "l0", "kind" => "externalLink", "url" => "x"}, %{"_key" => "l1"}]
    view = open(c, draft(c, "row", %{"links" => links}), ",#{@inspect_param}")

    press =
      view
      |> element(~s|#{@panel} button.problem[data-desk-problem='links[_key=="l1"].url']|)
      |> render()

    # The row by its index (the form's rows carry `data-row-index`).
    assert press =~ ~s(&quot;item&quot;:&quot;1&quot;)
    assert press =~ ~s(&quot;replace&quot;:true)

    # A field outside an array pushes, and names no row.
    plain = open(c, draft(c, "plain", %{"rating" => 9}), ",#{@inspect_param}")
    press = plain |> element(~s(#{@panel} button.problem[data-desk-problem="rating"])) |> render()
    assert press =~ ~s(&quot;replace&quot;:false)
    assert press =~ ~s(&quot;item&quot;:null)
  end

  # task-4fbc951559dde489: a reload of a pick's URL lands on the field, as
  # TanStack's `pane.path` effect does (`Desk.FieldPath`).
  defp path_param(path),
    do: ",path=" <> URI.encode(path, &(URI.char_unreserved?(&1) or &1 in ~c"!*'()"))

  test "a reload with path= for a field in another group selects it and asks for the jump", c do
    view = open(c, draft(c, "reload", %{"rating" => 9}), path_param("rating"))

    assert has_element?(view, ~s(#{@pane} [role="tab"][aria-selected="true"]), "Meta")
    assert has_element?(view, ~s(#{@pane} [id="rating"]))
    assert_push_event(view, "desk-goto-field", %{path: "rating", item: nil})
  end

  # Summary is in Meta first and in Content too: the Content tab it opens
  # on is one of its groups, so the tab stays (rating, only in Meta, moves).
  test "a reload with path= for a field also in the shown group keeps the tab", c do
    view = open(c, draft(c, "reload-multi", %{"summary" => "x"}), path_param("summary"))

    assert has_element?(view, ~s(#{@pane} [role="tab"][aria-selected="true"]), "Content")
    assert has_element?(view, ~s(#{@pane} [id="summary"]))
    assert_push_event(view, "desk-goto-field", %{path: "summary", item: nil})
  end

  test "a reload with path= into an array item names its row for the jump", c do
    links = [%{"_key" => "l0", "kind" => "externalLink"}, %{"_key" => "l1"}]

    view =
      open(c, draft(c, "reload-row", %{"links" => links}), path_param(~s|links[_key=="l1"].url|))

    assert has_element?(view, ~s(#{@pane} [role="tab"][aria-selected="true"]), "Meta")
    assert_push_event(view, "desk-goto-field", %{path: ~s|links[_key=="l1"].url|, item: "1"})
  end

  test "a reload with path= in a folded fieldset shows All fields", c do
    view = open(c, draft(c, "reload-fold", %{"limit" => 50}), path_param("limit"))

    assert has_element?(view, ~s(#{@pane} [role="tab"][aria-selected="true"]), "All fields")
    assert_push_event(view, "desk-goto-field", %{path: "limit"})
  end

  # Controls: no path=, or one naming no field, asks for nothing.
  test "a document opened with no path=, or a path= naming no field, asks for no jump", c do
    plain = open(c, draft(c, "nopath", %{"rating" => 9}))
    assert has_element?(plain, ~s(#{@pane} [role="tab"][aria-selected="true"]), "Content")
    refute_push_event(plain, "desk-goto-field", %{}, 200)

    ghost = open(c, draft(c, "ghost", %{"rating" => 9}), path_param("nope"))
    refute_push_event(ghost, "desk-goto-field", %{}, 200)
  end

  test "the jump's script hears the server's ask as it hears a pick" do
    js = File.read!(Application.app_dir(:barkpark, "priv/static/assets/bp-desk-validation.js"))
    assert js =~ ~s{window.addEventListener("phx:desk-goto-field", gotoField)}
  end

  test "the close hands the focus to the browser, which never leaves it on the body", c do
    view = open(c, draft(c, "close", %{"rating" => 9}), ",#{@inspect_param}")

    close = view |> element(~s(#{@panel} button[data-desk-validation-close])) |> render()
    assert close =~ "desk:validation-close"
    # Not a focus on the header button: it is gone when no problem is left.
    refute close =~ ~s(&quot;focus&quot;)

    # The header button closes the panel too, and goes without it when no
    # problem is left: the same hand-over. Opening hands nothing over.
    assert view |> element(@button) |> render() =~ "desk:validation-close"
    shut = open(c, draft(c, "shut", %{"rating" => 9}))
    refute shut |> element(@button) |> render() =~ "desk:validation-close"

    js = File.read!(Application.app_dir(:barkpark, "priv/static/assets/bp-desk-validation.js"))
    assert js =~ ~s("desk:validation-close")
    assert js =~ ~s([id$='-actions-button'])
    # A closed array row is opened, and nothing hidden is asked to focus.
    assert js =~ "details.bp-array-item"
    assert js =~ "getClientRects"
    # Under 600 px the panel hides the form (see the next test).
    assert js =~ "(max-width: 599px)"
  end

  # TanStack's narrow pane hides the form under the open inspector
  # (barkpark-studio styles.css `.panes[data-narrow] .doc-split:has(> .inspector)
  # > .doc-column { display: none; }`), and its pick (`DocumentPane.tsx` goTo)
  # keeps the panel open: its focus() lands on a hidden field and does nothing,
  # so the problem picked keeps the focus. The desk closed the panel and
  # focused the field (task-1b774b6ace1d4e59). A source pin; the real-Chrome
  # run at 390 px is in the PR.
  test "under 600 px a pick keeps the panel open and the focus on the problem picked", c do
    view = open(c, draft(c, "narrow", %{"rating" => 9}), ",#{@inspect_param}")
    assert has_element?(view, ~s(#{@panel} button.problem[data-desk-problem="rating"]))

    js = File.read!(Application.app_dir(:barkpark, "priv/static/assets/bp-desk-validation.js"))
    assert js =~ "if (narrow() && panel()) return keepOnPick();"
    # The picked problem's button, found by its path, takes the focus back
    # when a patch drew it again; never the body, never a hidden one.
    assert js =~ ~s|getAttribute("data-desk-problem") === picking && shown(picked[i])|
    assert js =~ "active !== document.body && shown(active)"
    # The pick no longer clicks the panel's close.
    refute js =~ ~s|panel().querySelector("[data-desk-validation-close]")|
  end

  # Under 600 px the open panel hides the form, as TanStack's column rule
  # does (task-e100a1a76df6b399): the desk's panel was an opaque layer over
  # a form still drawn, so Tab and Shift+Tab reached fields the user could
  # not see. The document's dialogs and the Inspect layer stay. The rule is
  # a stylesheet the page draws with the panel; the real-Chrome run at
  # 390 px is in the PR.
  test "under 600 px the open panel hides the form, never the document's dialogs", c do
    view = open(c, draft(c, "narrow-form", %{"rating" => 9}), ",#{@inspect_param}")
    html = render(view)

    # Inside the panel's own narrow block, right after its full-width rule.
    hide =
      ".dk .dk-edit-body:has(> .dk-inspector.validation) > " <>
        ":not(.dk-inspector, .dk-inspect-layer, [data-desk-dialogs]) { display: none; }"

    assert html =~
             ~r/@media \(max-width: 599px\) \{\s+[^}]+\}\s+\.dk \.dk-edit-body > \.dk-inspector\.validation \{ left: 0;[^}]+\}\s+#{Regex.escape(hide)}/

    # The holder that rule keeps: the delete, unpublish and discard dialogs.
    assert has_element?(view, ~s(#{@pane} .dk-edit-body > div[id$="-dialogs"][data-desk-dialogs]))
    # The form it hides is the edit body's own child.
    assert has_element?(view, ~s(#{@pane} .dk-edit-body > fieldset #editor-form))

    # Closed, the panel's rules are gone with it, and the form shows.
    shut = open(c, draft(c, "narrow-shut", %{"rating" => 9}))
    refute render(shut) =~ "dk-inspector.validation) > :not("
  end

  test "a screen reader hears the errors: how many, the first, that Publish is blocked", c do
    status = ~s(#{@pane} span.sr-only[role="status"][phx-update="ignore"])
    said = fn view -> view |> element(status) |> render() end

    view = open(c, draft(c, "heard", %{"rating" => 9, "limit" => 50}))
    html = said.(view)

    assert html =~
             ~s(data-desk-validation-status="2 validation errors. Rating: Must be lower than or equal to 5. Publishing is blocked.")

    # Opening a document says nothing: the words are no text of the page
    # (the specs find a problem by its text), the browser writes them in
    # when they change.
    assert text(html) == ""

    clean = open(c, draft(c, "quiet", %{"rating" => 3}))
    assert said.(clean) =~ ~s(data-desk-validation-status="No validation errors")

    js = File.read!(Application.app_dir(:barkpark, "priv/static/assets/bp-desk-validation.js"))
    assert js =~ ~s(attributeFilter: ["data-desk-validation-status"])
  end

  # Removing a list's last item leaves [] in the draft; Sanity unsets the
  # field, so its Required fires. A type of its own: a required field the
  # setup's type held would be a problem in every other test here.
  test "a required list emptied of its last item is listed as Required", c do
    type = "vp_tags_#{c.n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Tagged #{c.n}",
          "visibility" => "public",
          "fields" => [
            %{
              "name" => "tags",
              "title" => "Tags",
              "type" => "arrayOf",
              "of" => %{"type" => "string"},
              "validation" => %{"required" => true}
            }
          ]
        },
        @dataset
      )

    id = "vp-tags-#{c.n}"

    {:ok, _} =
      Content.upsert_document(
        type,
        %{"doc_id" => "drafts." <> id, "title" => "Probe tags", "content" => %{"tags" => []}},
        @dataset
      )

    view = open(%{c | type: type}, id, ",#{@inspect_param}")

    problem = ~s(#{@panel} button.problem[data-level="error"][data-desk-problem="tags"])
    assert view |> element(problem) |> render() |> text() == "Tags Required"
  end

  test "a pattern rule with no message of its own names its pattern, as TanStack's", c do
    view = open(c, draft(c, "pattern", %{"code" => "ABC"}), ",#{@inspect_param}")

    assert view
           |> element(~s(#{@panel} button.problem[data-desk-problem="code"]))
           |> render()
           |> text() == "Code Does not match &quot;/^[a-z]+$/&quot;-pattern"
  end

  test "an error greys Publish out and says why; a warning does not", c do
    blocked = open(c, draft(c, "blocked", %{"rating" => 9}))
    assert has_element?(blocked, ~s(#{@publish}[disabled]))
    # Sanity's tooltip says why (TanStack's `span.publish-tip`), not a title.
    assert has_element?(blocked, ~s(#{@tip}[data-tip="#{@blocked}"] > button[data-desk-publish]))
    refute has_element?(blocked, ~s(#{@publish}[title]))

    warned = open(c, draft(c, "warned", %{"excerpt" => "longer than ten"}))
    assert has_element?(warned, ~s(#{@button}[data-level="warning"]))
    refute has_element?(warned, ~s(#{@publish}[disabled]))
    refute has_element?(warned, ~s(#{@tip}[data-tip]))

    warned |> element(@button) |> render_click()
    assert has_element?(warned, ~s(#{@panel} button.problem[data-level="warning"]))
  end

  test "a stored bad URL appears in validation and disables Publish", c do
    id = draft(c, "bad-url", %{"website" => "not a URL"})
    view = open(c, id, ",#{@inspect_param}")

    assert has_element?(view, ~s(#{@publish}[disabled]))
    problem = ~s(#{@panel} button.problem[data-level="error"][data-desk-problem="website"])
    assert view |> element(problem) |> render() |> text() == "Website Not a valid URL"
  end

  test "a document with no problem has no button; its open panel says so", c do
    id = draft(c, "clean", %{"rating" => 3})
    view = open(c, id)

    refute has_element?(view, @button)
    refute has_element?(view, @panel)
    refute has_element?(view, ~s(#{@publish}[disabled]))

    opened = open(c, id, ",#{@inspect_param}")
    assert has_element?(opened, ~s(#{@button}[aria-pressed="true"]))
    assert has_element?(opened, ~s(#{@panel} p), "No validation errors")
  end

  test "the published perspective draws neither the button nor the panel", c do
    id = draft(c, "published", %{"rating" => 9})
    view = open(c, id, ",#{@inspect_param}?perspective=published")

    refute has_element?(view, @button)
    refute has_element?(view, @panel)
  end

  test "the page gives the jump's script its address, and the script hears the press", c do
    id = draft(c, "script", %{"rating" => 9})
    {:ok, _view, html} = live(c.conn, "#{c.base}/#{c.type};#{id}")

    path = BarkparkWeb.StaticAssets.path("bp-desk-validation.js")
    assert path =~ ~r|^/assets/v/[\w-]{16}/bp-desk-validation\.js$|
    assert html =~ ~s(data-desk-validation="#{path}")
    refute html =~ ~r/<script[^>]*bp-desk-validation/

    js = File.read!(Application.app_dir(:barkpark, "priv/static/assets/bp-desk-validation.js"))
    assert js =~ ~s("desk:goto-field")
    desk = File.read!(Application.app_dir(:barkpark, "priv/static/assets/bp-desk.js"))
    assert desk =~ ~s|deskScript("data-desk-validation"|
  end

  test "problems/1: none without a document or a schema; errors are what block" do
    assert ValidationPanel.problems(%{}) == []
    assert ValidationPanel.problems(%{editor_doc: %{title: "x", content: %{}}}) == []

    assert ValidationPanel.blocking([%{level: "error"}, %{level: "warning"}, %{level: "error"}]) ==
             2
  end
end
