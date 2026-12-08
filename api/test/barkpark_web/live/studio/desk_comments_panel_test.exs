defmodule BarkparkWeb.Studio.DeskCommentsPanelTest do
  @moduledoc """
  The desk's Comments inspector (`Desk.CommentsPanel`), as the TanStack
  Studio's `CommentsPanel`: a header button named "Comments", a panel named
  "Comments" with the document's threads by field, Open or Resolved, and a
  thread's Resolve and Re-open. A field's count opens it at its field.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.DeskCommentsFixtures

  @panel ~s(aside.dk-inspector.comments[aria-label="Comments"])
  @header_button ~s(button.comments-btn[aria-label="Comments"])

  setup %{conn: conn}, do: {:ok, desk_setup(conn, "cpanel")}

  test "Open comments opens the inspector at the field's thread; resolve moves it to Resolved",
       c do
    comment_schema!()
    root = stored_comment!(c, "excerpt", "Is this right?")
    stored_comment!(c, "excerpt", "I think so.", parent: root, author: "ada@example.com")
    stored_comment!(c, "title", "Shorter, please.")
    view = desk(c)

    refute has_element?(view, @panel)

    view |> element("#field-comments-excerpt-button.comment-count") |> render_click()

    assert_patch(view)
    assert has_element?(view, @panel)
    group = ~s(#{@panel} .dk-comment-group[data-field="excerpt"])
    assert has_element?(view, "#{group}[data-focused]")
    refute has_element?(view, ~s(#{@panel} .dk-comment-group[data-field="title"][data-focused]))

    assert has_element?(
             view,
             ~s(#{group} button.dk-comment-field[aria-label="Go to Excerpt field"]),
             "Excerpt"
           )

    thread = ~s(#{group} article.dk-comment-thread[data-thread="#{root}"][data-status="open"])
    assert has_element?(view, thread, "Is this right?")
    # The reply, named by its email's local part; no email is the studio's.
    assert has_element?(view, "#{thread} .dk-comment-meta strong", "ada")

    assert has_element?(
             view,
             "#{thread} .dk-comment-item:first-child .dk-comment-meta strong",
             "Studio"
           )

    assert has_element?(
             view,
             ~s(#{@panel} .dk-comment-group[data-field="title"]),
             "Shorter, please."
           )

    view
    |> element(~s(#{thread} button[aria-label="Mark comment as resolved"]))
    |> render_click()

    assert state_of(root) == "resolved"
    refute has_element?(view, ~s(#{@panel} [data-thread="#{root}"]))
    # The field's count is gone; its Add comment is back.
    assert has_element?(view, "#field-comments-excerpt-button.comment-add")
    assert has_element?(view, "#field-comments-title-button.comment-count", "1")

    view
    |> element(~s(#{@panel} [role="menuitemradio"][phx-value-status="resolved"]))
    |> render_click()

    assert has_element?(view, ~s(#{@panel} .dk-comments-status), "Resolved")
    resolved = ~s(#{@panel} [data-thread="#{root}"][data-status="resolved"])
    assert has_element?(view, resolved, "Is this right?")

    view |> element(~s(#{resolved} button[aria-label="Re-open"])) |> render_click()

    assert state_of(root) == "open"
    assert has_element?(view, @panel, "No resolved comments yet")
    assert has_element?(view, "#field-comments-excerpt-button.comment-count", "1")
  end

  test "the header's Comments button opens and closes it; with none open it says so", c do
    comment_schema!()
    view = desk(c)

    view |> element(@header_button <> ~s([aria-pressed="false"])) |> render_click()
    assert_patch(view)
    assert has_element?(view, @header_button <> ~s([aria-pressed="true"]))
    assert has_element?(view, @panel, "No open comments yet")
    assert has_element?(view, @panel, "Open comments on this document will be shown here.")
    # The URL names it as Sanity does, and the pane does not list it as left out.
    refute render(view) =~ "Other views and inspectors are not shown here."

    view |> element(~s(#{@panel} button[aria-label="Close comments"])) |> render_click()
    assert_patch(view)
    refute has_element?(view, @panel)
  end

  test "a send opens the inspector at the new thread", c do
    comment_schema!()
    view = desk(c)

    view |> element(@header_button) |> render_click()
    assert_patch(view)
    view |> element(~s(#{@panel} [phx-value-status="resolved"])) |> render_click()
    assert has_element?(view, "#{@panel} .dk-comments-status", "Resolved")

    send_comment(view, "flag", "Should this be on?")
    assert_patch(view)

    assert has_element?(
             view,
             ~s(#{@panel} .dk-comment-group[data-field="flag"][data-focused]),
             "Should this be on?"
           )
  end

  test "a reply's id, another document's thread and a read seat resolve nothing", c do
    comment_schema!()
    root = stored_comment!(c, "excerpt", "Root")
    reply = stored_comment!(c, "excerpt", "Reply", parent: root)
    elsewhere = stored_comment!(c, "excerpt", "Elsewhere", document: c.id <> "-b")
    view = desk(c)
    pressed = Map.take(BarkparkWeb.EditorPost.marks(view), ["_bp_doc"])

    for id <- [reply, elsewhere, "comment-nosuch"] do
      render_hook(
        view,
        "desk-comment-state",
        Map.merge(pressed, %{"id" => id, "state" => "resolved"})
      )
    end

    assert state_of(root) == "open"

    assert {:ok, %{content: content}} =
             Barkpark.Content.get_document(reply, "studioComment", "production")

    refute Map.has_key?(content, "state")
    assert state_of(elsewhere) == "open"

    hash = Barkpark.Auth.ApiToken.hash_token(c.raw)

    {:ok, _} =
      Barkpark.Auth.ApiToken
      |> Barkpark.Repo.get_by!(token_hash: hash)
      |> Ecto.Changeset.change(permissions: ["read"])
      |> Barkpark.Repo.update()

    html =
      render_hook(
        view,
        "desk-comment-state",
        Map.merge(pressed, %{"id" => root, "state" => "resolved"})
      )

    assert html =~ "You don&#39;t have access to do that."
    assert state_of(root) == "open"
  end

  test "a dataset without the comment schema has no Comments button", c do
    view = desk(c)
    refute has_element?(view, @header_button)
  end
end
