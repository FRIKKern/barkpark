defmodule BarkparkWeb.Studio.DraftBehindPublishedStudioTest do
  @moduledoc """
  Publish in the Studio when the published version was changed after the draft was
  made (`Content.StaleDraft`). The dialog says so, shows the published version and
  asks whether to publish the draft anyway; Cancel writes nothing. A bulk publish
  names the document it leaves alone and publishes the others.
  """
  # @impacted-by lib/barkpark/content/stale_draft.ex
  # @impacted-by lib/barkpark_web/live/studio/publish_review.ex
  # @impacted-by lib/barkpark_web/live/studio/desk/bulk_run.ex
  # @impacted-by lib/barkpark_web/live/studio/studio_live/shared/bulk_tally.ex
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Content, LabelFixtures, Repo, TenancyFixtures}
  alias Barkpark.Content.{Document, Writer}
  alias BarkparkWeb.{EditorPost, PublishReviewTestHelpers}

  @ds "production"
  @article "artikkel"
  @behind "[data-draft-behind][role=alert]"
  @draft "The text of the draft."
  @newer "The newer published text."

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()

    for {type, more} <- [
          {@article, [%{"name" => "ingress", "title" => "Ingress", "type" => "text"}]},
          {"paper", []}
        ] do
      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => type,
            "title" => type,
            "visibility" => "public",
            "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"} | more]
          },
          @ds,
          workspace_id: ws.id,
          project_id: project.id
        )
    end

    {:ok, conn: with_default_workspace_admin(scoped_conn(), @ds), ws: ws, project: project}
  end

  defp article!(change \\ nil) do
    id = "behind-#{System.unique_integer([:positive])}"
    save = fn text -> %{"_id" => id, "_type" => @article, "title" => id, "ingress" => text} end

    {:ok, _} =
      Content.apply_mutations(
        [%{"createOrReplace" => save.("The first text."), "publish" => true}],
        @ds
      )

    patch = %{"id" => id, "type" => @article, "set" => %{"ingress" => @draft}}
    {:ok, _} = Content.apply_mutations([%{"patch" => patch}], @ds)
    if change, do: change!(id, change)
    id
  end

  defp change!(id, text) do
    {:ok, doc} = Content.get_document(id, @article, @ds)

    doc
    |> Document.changeset(%{
      "content" => Map.put(doc.content, "ingress", text),
      "rev" => Writer.generate_rev()
    })
    |> Repo.update!()
  end

  defp blocks(text),
    do: [
      %{"id" => "h-1", "type" => "heading", "level" => 1, "text" => "Title"},
      %{"id" => "b-1", "type" => "paragraph", "content" => [%{"type" => "text", "value" => text}]}
    ]

  defp paper! do
    slug = "behind-paper-#{System.unique_integer([:positive])}"
    push = fn attrs -> Content.upsert_paper(LabelFixtures.paper_attrs(attrs)) end
    {:ok, paper} = push.(%{"slug" => slug, "blocks" => blocks("The first text.")})
    patch = %{"id" => slug, "type" => "paper", "set" => %{"blocks" => blocks(@draft)}}
    {:ok, _} = Content.apply_mutations([%{"patch" => patch}], @ds)
    labels = Map.take(paper.content, ["description", "tags"])
    {:ok, _} = push.(Map.merge(%{"slug" => slug, "blocks" => blocks(@newer)}, labels))
    slug
  end

  defp text(id, type \\ @article) do
    case Content.get_document(id, type, @ds) do
      {:ok, %{type: "paper"} = doc} -> doc.content["blocks"] |> List.last() |> inspect()
      {:ok, doc} -> doc.content["ingress"]
      _ -> nil
    end
  end

  defp open(conn, type, id) do
    {:ok, view, _html} = live(conn, scoped_studio("/d/#{@ds}/studio/#{type}/#{id}"))
    view
  end

  defp press(view), do: EditorPost.press_on(view, element(view, "#doc-action-publish"))

  test "the dialog shows the newer text, and Cancel leaves both", %{conn: conn} do
    id = article!(@newer)
    view = open(conn, @article, id)
    press(view)

    assert has_element?(view, @behind, "The published version is newer than this draft.")
    assert has_element?(view, "#{@behind} [data-published-now]", @newer)
    assert has_element?(view, "#approve-publication", "Publish the draft anyway")
    assert {text(id), text("drafts." <> id)} == {@newer, @draft}

    render_click(view, "close-publish-review", %{})
    refute has_element?(view, "#publish-review")
    assert {text(id), text("drafts." <> id)} == {@newer, @draft}
  end

  test "Publish the draft anyway publishes it", %{conn: conn} do
    id = article!(@newer)
    view = open(conn, @article, id)
    press(view)
    PublishReviewTestHelpers.confirm(view)
    assert {text(id), text("drafts." <> id)} == {@draft, nil}
  end

  test "another change while the dialog is open stops it, and shows that one", %{conn: conn} do
    id = article!(@newer)
    view = open(conn, @article, id)
    press(view)
    change!(id, "Newer still.")
    PublishReviewTestHelpers.confirm(view)

    assert {text(id), text("drafts." <> id)} == {"Newer still.", @draft}
    assert has_element?(view, "#{@behind} [data-published-now]", "Newer still.")
    PublishReviewTestHelpers.confirm(view)
    assert text(id) == @draft
  end

  test "a change while an ordinary dialog is open asks this question", %{conn: conn} do
    id = article!()
    view = open(conn, @article, id)
    press(view)
    refute has_element?(view, @behind)
    assert has_element?(view, "#approve-publication", "Approve and publish")
    change!(id, @newer)
    PublishReviewTestHelpers.confirm(view)
    assert text(id) == @newer
    assert has_element?(view, "#{@behind} [data-published-now]", @newer)
  end

  test "a Paper asks the same", %{conn: conn} do
    slug = paper!()
    view = open(conn, "paper", "drafts." <> slug)
    EditorPost.press(view, "paper-publish")
    assert has_element?(view, "#{@behind} [data-published-now]", @newer)
    assert text(slug, "paper") =~ @newer
    assert text("drafts." <> slug, "paper") =~ @draft
    PublishReviewTestHelpers.confirm(view)
    assert text(slug, "paper") =~ @draft
  end

  test "a Paper sent as HTML shows the newer text", %{conn: conn} do
    slug = "behind-html-#{System.unique_integer([:positive])}"
    push = fn attrs -> Content.upsert_paper(LabelFixtures.paper_attrs(attrs)) end
    {:ok, paper} = push.(%{"slug" => slug, "body_html" => "<p>The first text.</p>"})
    set = %{"description" => "A change made in the draft of this Paper."}
    patch = %{"id" => slug, "type" => "paper", "set" => set}
    {:ok, _} = Content.apply_mutations([%{"patch" => patch}], @ds)
    labels = Map.take(paper.content, ["description", "tags"])
    {:ok, _} = push.(Map.merge(%{"slug" => slug, "body_html" => "<p>#{@newer}</p>"}, labels))
    html = fn id -> Content.get_document(id, "paper", @ds) |> elem(1) |> then(& &1.content) end

    view = open(conn, "paper", "drafts." <> slug)
    EditorPost.press(view, "paper-publish")
    assert has_element?(view, "#{@behind} [data-published-now]", @newer)
    assert has_element?(view, "#approve-publication", "Publish the draft anyway")
    assert html.(slug)["body_html"] =~ @newer
    assert html.("drafts." <> slug)["body_html"] =~ "The first text."
  end

  test "a bulk publish names the stale one and publishes the others", %{conn: conn} do
    [stale, fine] = [article!(@newer), article!()]
    {:ok, view, _html} = live(conn, scoped_studio("/d/#{@ds}/studio/#{@article}"))
    for id <- [stale, fine], do: render_click(view, "toggle-doc-checkbox", %{"id" => id})
    render_click(view, "bulk-publish", %{})
    assert has_element?(view, "#publish-review [data-draft-held=#{stale}]", "was not published")
    refute has_element?(view, "#publish-review [data-publish-document=#{stale}]")

    html = PublishReviewTestHelpers.confirm(view)
    assert html =~ "Published 1 of 2"
    assert html =~ "1 failed: “#{stale}” was not published"
    assert {text(stale), text("drafts." <> stale)} == {@newer, @draft}
    assert {text(fine), text("drafts." <> fine)} == {@draft, nil}
  end

  test "the desk's bulk publish says the same", c do
    [stale, fine] = [article!(@newer), article!()]
    base = "/w/#{c.ws.slug}/p/#{c.project.slug}/d/#{@ds}/studio/_desk"
    {:ok, view, _html} = live(c.conn, "#{base}/#{@article}")
    render_async(view, 5_000)
    [_, pane] = Regex.run(~r/<section[^>]* id="(desk-pane-1-[^"]+)"/, render(view))
    render_click(view, "bulk-select", %{"pane" => pane, "on" => "true"})

    for id <- [stale, fine] do
      view
      |> element(~s([data-pane-index="1"] .bulk-check input[phx-value-id="#{id}"]))
      |> render_click(%{"id" => id})
    end

    render_click(view, "bulk-publish", %{"pane" => pane})
    PublishReviewTestHelpers.confirm(view)
    assert_push_event(view, "desk:bulk-toast", %{title: title, description: said}, 5_000)
    assert title == "Published 1 of 2"
    assert said =~ "“#{stale}” was not published"
    assert text(stale) == @newer
    assert text(fine) == @draft
  end
end
