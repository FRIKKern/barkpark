defmodule BarkparkWeb.Studio.DeskDocFooterTest do
  @moduledoc """
  LOOKS PR 3, the edit pane's footer as the TanStack Studio draws it
  (`DocFooter`): "Last published …" or "Edited …" on the left, a Publish
  button and the "…" on the right. Publish sends the Studio's own event.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Desk.DocFooter

  @dataset "production"
  @footer ~s([data-pane-editing] .dk-edit-footer)
  @publish ~s(#{@footer} button.dk-publish[data-desk-publish])

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "ft_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Footer #{type}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    id = "ft-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Here"}, @dataset)
    {:ok, _} = Content.publish_document(id, type, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    raw = "desk-footer-" <> Ecto.UUID.generate()

    {:ok, _} =
      Auth.create_token(
        raw,
        "desk-footer",
        @dataset,
        ~w(read write admin),
        Tenancy.get_default_workspace().id
      )

    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, type: type, id: id}
  end

  defp open(c) do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{c.type};#{c.id}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp status(view),
    do: view |> element(~s(#{@footer} [data-desk-footer-status])) |> render() |> strip()

  defp strip(html), do: html |> String.replace(~r/<[^>]+>/, "") |> String.trim()

  test "a published document: Last published on the left, Publish greyed out, then the …", c do
    view = open(c)

    assert status(view) == "Last published just now"
    assert has_element?(view, ~s(#{@publish}[disabled]))

    html = view |> element(@footer) |> render()

    [publish_at, menu_at] =
      for s <- ["data-desk-publish", ~s(aria-label="Open document actions")],
          do: :binary.match(html, s) |> elem(0)

    assert publish_at < menu_at
  end

  test "the footer carries the TanStack Studio's names: .doc-footer, .save-state, .save-state-text",
       c do
    view = open(c)
    words = ~s([data-pane-editing] .doc-footer .save-state .save-state-text)

    assert view |> element(words) |> render() |> strip() == "Last published just now"

    # The status is a button named by its words, as Sanity's: it opens History
    # on Review changes (`HistoryPanel`).
    button =
      ~s{[data-pane-editing] .doc-footer button.save-state-btn[type="button"]:not([disabled])}

    assert view |> element(button) |> render() |> strip() == "Last published just now"
    assert view |> element(button) |> render() =~ ~s(aria-label="Last published just now")
    assert view |> element(button) |> render() =~ "changesInspectorTab=review"

    view |> element("#editor-form") |> render_change(%{"doc" => %{"title" => "Typed"}})
    render_async(view, 5_000)

    # This tab's own save: "Saved" for about 3 s, then "Edited"
    # (`JustSaved`, desk_footer_remote_edited_test.exs).
    assert eventually(fn -> view |> element(words) |> render() |> strip() == "Saved" end)
  end

  test "an edit: Saved on the left, and Publish publishes it", c do
    view = open(c)

    view |> element("#editor-form") |> render_change(%{"doc" => %{"title" => "Typed"}})
    render_async(view, 5_000)

    assert eventually(fn -> status(view) == "Saved" end), status(view)
    refute has_element?(view, ~s(#{@publish}[disabled]))

    BarkparkWeb.PublishReviewTestHelpers.publish_on(view, element(view, @publish))

    assert eventually(fn ->
             match?({:error, _}, Content.get_document("drafts." <> c.id, c.type, @dataset))
           end),
           "the draft is still there"

    assert {:ok, %{title: "Typed"}} = Content.get_document(c.id, c.type, @dataset)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, ~s(#{@publish}[disabled])) end)
  end

  test "the words: time since, or the save's own words when it did not land" do
    now = ~U[2026-11-13 12:00:00Z]
    doc = %{updated_at: ~U[2026-11-13 10:00:00Z], status: "published"}

    assert DocFooter.status(%{editor_doc: doc}, now) == "Last published 2h ago"
    assert DocFooter.status(%{editor_doc: doc, editor_is_draft: true}, now) == "Edited 2h ago"
    assert DocFooter.status(%{editor_doc: doc, save_status: "Save failed"}, now) == "Save failed"
    assert DocFooter.status(%{editor_doc: %{doc | status: "draft"}}, now) == ""
  end

  # TanStack's `publishTip` (`DocumentPane.tsx`), on its `span.publish-tip`:
  # the desk's tip layer draws a wrapper's `data-tip` (bp-desk.js).
  @tip ~s(#{@footer} span.publish-tip)

  test "Publish's tip: with nothing to publish, when it was published; over an edit, none", c do
    view = open(c)

    assert has_element?(
             view,
             ~s(#{@tip}[data-tip="Published just now"] > #{"button[data-desk-publish]"})
           )

    view |> element("#editor-form") |> render_change(%{"doc" => %{"title" => "Typed"}})
    render_async(view, 5_000)
    assert eventually(fn -> not has_element?(view, ~s(#{@publish}[disabled])) end)
    # TanStack's names its shortcut there, which the desk has not.
    refute has_element?(view, ~s(#{@tip}[data-tip]))
  end

  test "Publish's tip in TanStack's words, by state" do
    at = ~U[2026-11-13 10:00:00Z]
    now = ~U[2026-11-13 12:00:00Z]

    assert DocFooter.publish_tip(nil, 0, true, at, now) == "Published 2h ago"
    assert DocFooter.publish_tip(nil, 0, false, at, now) == "No unpublished changes"
    assert DocFooter.publish_tip(nil, 0, true, nil, now) == "No unpublished changes"
    assert DocFooter.publish_tip(%{event: "publish"}, 0, true, at, now) == nil

    assert DocFooter.publish_tip(%{event: "publish"}, 2, true, at, now) ==
             "There are validation errors that need to be fixed before this document can be published"
  end

  test "Publish's tip in an nb-NO workspace" do
    Gettext.with_locale(BarkparkWeb.Gettext, "nb_NO", fn ->
      assert DocFooter.publish_tip(nil, 0, false, nil, DateTime.utc_now()) ==
               "Ingen upubliserte endringer"

      assert DocFooter.publish_tip(nil, 0, true, DateTime.utc_now(), DateTime.utc_now()) =~
               ~r/^Publisert /
    end)
  end

  # The tip layer redraws a shown tip whose words changed under it: the
  # errors arrive with the autosave, after the pointer is already there.
  test "the desk's tip layer follows a shown tip's words" do
    js = File.read!(Application.app_dir(:barkpark, "priv/static/assets/bp-desk.js"))
    assert js =~ ~s(attributes: true, attributeFilter: ["data-tip"])
    assert js =~ ~s{line.firstChild.nodeValue !== a.getAttribute("data-tip")}
  end

  # Control: the old Studio has no such footer.
  test "the old Studio has no Publish footer", c do
    {:ok, _view, html} =
      live(c.conn, String.replace(c.base, "/_desk", "") <> "/#{c.type}/#{c.id}")

    assert html =~ ~s(id="editor-form")
    refute html =~ "dk-publish"
  end
end
