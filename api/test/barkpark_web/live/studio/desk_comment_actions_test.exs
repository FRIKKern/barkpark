defmodule BarkparkWeb.Studio.DeskCommentActionsTest do
  @moduledoc """
  A comment's reply, edit, delete and reactions in the desk's Comments
  inspector (`Desk.CommentActions`, issue #36126), in TanStack's
  `studioComment` shape: only the author edits or deletes, checked on the
  server; a reaction is one per emoji per person; other viewers see each
  change; and a read seat writes only what `readerWrites` allows.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.DeskCommentsFixtures

  alias Barkpark.{Accounts, AccountsFixtures, Content, Repo, Tenancy, TenancyFixtures}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.{Quota, Role, RolePermission}
  alias BarkparkWeb.EditorPost
  alias BarkparkWeb.Studio.Desk.CommentActions

  @panel ~s(aside.dk-inspector.comments[aria-label="Comments"])
  @header_button ~s(button.comments-btn[aria-label="Comments"])
  @dialog ~s([data-desk-dialog="comment-delete"])

  setup %{conn: conn} do
    c = desk_setup(conn, "cact")
    {:ok, Map.merge(c, signed_in(c, "admin"))}
  end

  describe "reply" do
    test "a reply joins the thread in TanStack's shape and shows under it", c do
      comment_schema!()
      root = stored_comment!(c, "excerpt", "First", author: "someone@example.com")
      view = inspector(c)

      reply(view, root, "  A reply  ")

      [stored] = replies_of(root)
      assert stored.content["parentCommentId"] == root
      assert stored.content["threadId"] == root
      assert stored.content["fieldPath"] == "excerpt"
      assert stored.content["documentId"] == c.id
      assert stored.content["documentType"] == c.type
      assert stored.content["message"] == "A reply"
      assert stored.content["authorEmail"] == c.email
      refute Map.has_key?(stored.content, "state")
      assert {:ok, _} = Content.get_document(stored.doc_id, "studioComment", "production")

      assert has_element?(view, ~s(#{@panel} [data-thread="#{root}"] #comment-#{stored.doc_id}))
      assert has_element?(view, "#comment-#{stored.doc_id}", "A reply")
      # The box is drawn afresh for the next reply.
      assert has_element?(view, "#comment-#{root}-reply-1")
    end

    test "a reply names a thread's first comment of the open document only", c do
      comment_schema!()
      root = stored_comment!(c, "excerpt", "First")
      reply_id = stored_comment!(c, "excerpt", "Reply", parent: root)
      elsewhere = stored_comment!(c, "excerpt", "Other doc", document: c.id <> "-b")
      view = inspector(c)
      before = rows()

      for parent <- [reply_id, elsewhere, "comment-missing"] do
        press(view, c, "desk-comment-reply", %{"parent" => parent, "message" => "No"})
      end

      press(view, c, "desk-comment-reply", %{"parent" => root, "message" => "   "})
      assert rows() == before
    end

    test "a full workspace refuses a reply, as it refuses a post", c do
      comment_schema!()
      root = stored_comment!(c, "excerpt", "Thread", author: "other@example.com")
      view = inspector(c)
      ws = Tenancy.get_workspace_by_id(c.ws.id)
      {:ok, _} = Quota.set_quota(ws, Quota.usage(ws.id))
      before = rows()

      reply(view, root, "Over quota")
      assert_push_event(view, "desk:field-toast", %{title: title})
      assert title =~ "reached its document quota"
      assert rows() == before
    end
  end

  describe "edit" do
    test "the author edits their comment; mentions and editedAt follow", c do
      comment_schema!()
      view = inspector(c)
      send_comment(view, "excerpt", "Draft words")
      own = find_row("Draft words")

      view
      |> form(~s(#comment-#{own.doc_id} form[phx-submit="desk-comment-edit"]), %{
        "message" => "Better words for @ada@example.com"
      })
      |> render_submit()

      {:ok, doc} = Content.get_document(own.doc_id, "studioComment", "production")
      assert doc.content["message"] == "Better words for @ada@example.com"
      assert doc.content["mentions"] == ["ada@example.com"]
      assert is_binary(doc.content["editedAt"])
      assert doc.content["state"] == "open"
      assert has_element?(view, "#comment-#{own.doc_id}", "Better words")
      assert has_element?(view, "#comment-#{own.doc_id} .dk-comment-edited")
    end

    test "another's comment has no Edit, and a pushed edit is refused on the server", c do
      comment_schema!()
      theirs = stored_comment!(c, "excerpt", "Not yours", author: "other@example.com")
      nobody = stored_comment!(c, "excerpt", "No author")
      view = inspector(c)

      refute has_element?(view, ~s(#comment-#{theirs} [aria-label="Edit comment"]))
      refute has_element?(view, ~s(#comment-#{theirs} [aria-label="Delete comment"]))
      before = rows()

      for id <- [theirs, nobody] do
        press(view, c, "desk-comment-edit", %{"comment" => id, "message" => "Hijacked"})
      end

      assert rows() == before

      assert_push_event(view, "desk:field-toast", %{
        tone: "warning",
        title: "Could not update the comment"
      })
    end

    test "a session with no email owns no comment, not even one with no author", c do
      comment_schema!()
      token_view = desk(Map.put(c, :conn, c.token_conn))
      token_view |> element(@header_button) |> render_click()
      send_comment(token_view, "excerpt", "Token post")
      own = find_row("Token post")
      assert own.content["authorEmail"] == nil

      refute has_element?(token_view, ~s(#comment-#{own.doc_id} [aria-label="Edit comment"]))
      before = rows()
      press(token_view, c, "desk-comment-edit", %{"comment" => own.doc_id, "message" => "x"})
      press(token_view, c, "desk-comment-delete", %{"id" => own.doc_id})
      assert rows() == before
    end
  end

  describe "delete" do
    test "the author deletes their reply; their thread takes every reply with it", c do
      comment_schema!()
      view = inspector(c)
      send_comment(view, "excerpt", "My thread")
      root = find_row("My thread").doc_id
      reply(view, root, "My reply")
      mine = find_row("My reply").doc_id
      theirs = stored_comment!(c, "excerpt", "Their reply", parent: root, author: "o@example.com")

      delete_comment(view, mine)
      assert gone?(mine)
      refute gone?(root)
      refute has_element?(view, "#comment-#{mine}")

      delete_comment(view, root)
      assert gone?(root)
      assert gone?(theirs)
      refute has_element?(view, ~s(#{@panel} [data-thread="#{root}"]))
    end

    test "Delete asks first, in the desk's dialog; Cancel, Close and the backdrop keep it", c do
      comment_schema!()
      view = inspector(c)
      send_comment(view, "excerpt", "Keep my thread")
      root = find_row("Keep my thread").doc_id
      reply(view, root, "Keep my reply")
      mine = find_row("Keep my reply").doc_id
      before = rows()

      # No native confirm: the trash button only opens the question.
      refute has_element?(view, ~s(#{@panel} [data-confirm]))

      for close <- [
            ~s(#{@dialog} [phx-click="desk-comment-delete-cancel"].dk-dialog-btn),
            ~s(#{@dialog} .dk-dialog-close),
            ~s(.dk-dialog-backdrop[phx-click="desk-comment-delete-cancel"])
          ] do
        ask_delete(view, root)
        assert has_element?(view, ~s(#{@dialog}[role="dialog"][aria-modal="true"]))
        assert has_element?(view, ~s(#{@dialog} h2), "Delete this thread and its replies?")
        assert has_element?(view, ~s(#{@dialog} [data-comment="#{root}"]), "Keep my thread")
        view |> element(close) |> render_click()
        refute has_element?(view, @dialog)
        assert rows() == before
      end

      ask_delete(view, root)
      render_keydown(view, "desk-comment-delete-cancel", %{"key" => "Escape"})
      refute has_element?(view, @dialog)

      ask_delete(view, mine)
      assert has_element?(view, ~s(#{@dialog} h2), "Delete this comment?")
      assert has_element?(view, ~s(#{@dialog} [data-comment="#{mine}"]), "Keep my reply")

      view
      |> element(~s(#{@dialog} [phx-click="desk-comment-delete-cancel"].dk-dialog-btn))
      |> render_click()

      assert rows() == before
      refute gone?(root)
      refute gone?(mine)
      assert has_element?(view, ~s(#{@panel} [data-thread="#{root}"] #comment-#{mine}))
    end

    test "the dialog's Delete deletes, and only the comment it asked about", c do
      comment_schema!()
      view = inspector(c)
      send_comment(view, "excerpt", "Ask then go")
      root = find_row("Ask then go").doc_id
      reply(view, root, "Reply that goes")
      mine = find_row("Reply that goes").doc_id

      ask_delete(view, mine)

      assert has_element?(
               view,
               ~s(#{@dialog} [phx-click="desk-comment-delete"][phx-value-id="#{mine}"]),
               "Delete"
             )

      view |> element(~s(#{@dialog} [phx-click="desk-comment-delete"])) |> render_click()
      assert gone?(mine)
      refute gone?(root)
      refute has_element?(view, @dialog)
      refute has_element?(view, "#comment-#{mine}")
    end

    test "the question is in the workspace's language: nb-NO", c do
      {:ok, _} = Tenancy.set_workspace_locale(Tenancy.get_workspace_by_id(c.ws.id), "nb-NO")
      comment_schema!()
      root = stored_comment!(c, "excerpt", "Tråd", author: c.email)
      reply_id = stored_comment!(c, "excerpt", "Svar", parent: root, author: c.email)
      view = desk(c)
      view |> element(~s(button.comments-btn[aria-label="Kommentarer"])) |> render_click()
      assert_patch(view)

      ask_delete(view, root)
      assert has_element?(view, ~s(#{@dialog} h2), "Slette denne tråden og svarene på den?")
      assert has_element?(view, ~s(#{@dialog} .dk-dialog-btn), "Avbryt")
      assert has_element?(view, ~s(#{@dialog} [phx-click="desk-comment-delete"]), "Slett")

      view
      |> element(~s(#{@dialog} [phx-click="desk-comment-delete-cancel"].dk-dialog-btn))
      |> render_click()

      ask_delete(view, reply_id)
      assert has_element?(view, ~s(#{@dialog} h2), "Slette denne kommentaren?")
      refute gone?(root)
      refute gone?(reply_id)
    end

    test "no question opens for a comment the seat may not delete", c do
      comment_schema!()
      theirs = stored_comment!(c, "excerpt", "Not yours to delete", author: "other@example.com")
      view = inspector(c)

      refute has_element?(view, ~s(#comment-#{theirs} [phx-click="desk-comment-delete-ask"]))
      press(view, c, "desk-comment-delete-ask", %{"id" => theirs})
      press(view, c, "desk-comment-delete-ask", %{"id" => "comment-missing"})
      refute has_element?(view, @dialog)
    end

    test "deleting another's comment is refused on the server", c do
      comment_schema!()
      theirs = stored_comment!(c, "excerpt", "Keep me", author: "other@example.com")

      elsewhere =
        stored_comment!(c, "excerpt", "Other doc", document: c.id <> "-b", author: c.email)

      view = inspector(c)

      press(view, c, "desk-comment-delete", %{"id" => theirs})
      press(view, c, "desk-comment-delete", %{"id" => elsewhere})
      refute gone?(theirs)
      refute gone?(elsewhere)
    end

    test "a thread takes only its replies on this document and project", c do
      other = TenancyFixtures.create_project!(c.ws, "cact-other")
      {:ok, _} = Tenancy.get_or_create_dataset(other, "production")
      b = [workspace_id: c.ws.id, project_id: other.id]
      comment_schema!()
      comment_schema!(b)
      view = inspector(c)
      send_comment(view, "excerpt", "Doomed thread")
      root = find_row("Doomed thread").doc_id
      by = [parent: root, author: "o@example.com"]
      same = stored_comment!(c, "excerpt", "Same thread", by)
      other_doc = stored_comment!(c, "excerpt", "Other doc", [document: c.id <> "-b"] ++ by)
      other_project = stored_comment!(c, "excerpt", "Other project", [scope: b] ++ by)

      delete_comment(view, root)
      assert gone?(root)
      assert gone?(same)
      refute gone?(other_doc)
      assert {:ok, _} = Content.get_document(other_project, "studioComment", "production", b)
    end
  end

  describe "the comment's header and edit box" do
    test "the edit box is anchored to its comment item", c do
      comment_schema!()
      view = inspector(c)
      send_comment(view, "excerpt", "Edit me low")
      own = find_row("Edit me low").doc_id
      item = "--" <> String.replace("comment-#{own}", ~r/[^A-Za-z0-9_-]/, "-")

      assert [style] =
               view
               |> element(~s(#comment-#{own}))
               |> render()
               |> LazyHTML.from_fragment()
               |> LazyHTML.query(~s(.dk-comment-edit[popover]))
               |> LazyHTML.attribute("style")

      assert style == "position-anchor: #{item}"
      assert has_element?(view, ~s(#comment-#{own}[style="anchor-name: #{item}"]))
    end

    test "the edit box and the menu try below, then right above the anchor, then inside the inspector" do
      css = BarkparkWeb.Studio.Desk.CommentControls.css()
      pane = "anchor-name: --dk-comments-pane; anchor-scope: --dk-comments-pane;"

      # The inspector is the anchor that bounds them, one per inspector.
      assert BarkparkWeb.Studio.Desk.CommentsPanel.css() =~ pane

      # 1. Below the anchor, between its bottom and the inspector's bottom.
      base = rule(css, ".dk .dk-comment-edit, .dk .dk-reaction-menu")
      assert base =~ "top: anchor(bottom); bottom: anchor(--dk-comments-pane bottom);"
      assert base =~ "margin: 4px 0 0;"
      assert base =~ "position-try-fallbacks: --dk-comment-above, --dk-comment-in-pane;"

      # 2. Right above it: the box's bottom 4px over the anchor's top, the
      #    free space above it taken by the auto top margin, so it never
      #    sits at the inspector's top while there is room.
      above = rule(css, "@position-try --dk-comment-above")
      assert above =~ "top: anchor(--dk-comments-pane top); bottom: anchor(top);"
      assert above =~ "margin: auto 0 4px;"

      # 3. Neither fits: clamped inside the inspector, at its bottom.
      in_pane = rule(css, "@position-try --dk-comment-in-pane")

      assert in_pane =~
               "top: anchor(--dk-comments-pane top); bottom: anchor(--dk-comments-pane bottom);"

      assert in_pane =~ "margin: auto 0 0;"

      # The menu tries each with its left edge on its button's too.
      assert rule(css, ".dk .dk-reaction-menu") =~
               "position-try-fallbacks: flip-inline, --dk-comment-above, " <>
                 "--dk-comment-above flip-inline, --dk-comment-in-pane, --dk-comment-in-pane flip-inline;"

      # flip-block turned the inspector's bottom into the box's top bound,
      # and the box sat at the inspector's top (rule 6, third pass).
      refute css =~ "flip-block"
    end

    for {locale, label, edited} <- [
          {"en", "Comments", "(edited)"},
          {"nb-NO", "Kommentarer", "(redigert)"}
        ] do
      test "an edited comment's header keeps its parts whole (#{locale})", c do
        if unquote(locale) != "en",
          do:
            {:ok, _} =
              Tenancy.set_workspace_locale(Tenancy.get_workspace_by_id(c.ws.id), unquote(locale))

        comment_schema!()
        root = stored_comment!(c, "excerpt", "Header", author: c.email)
        view = desk(c)
        view |> element(~s(button.comments-btn[aria-label="#{unquote(label)}"])) |> render_click()
        assert_patch(view)

        view
        |> form(~s(#comment-#{root} form[phx-submit="desk-comment-edit"]), %{
          "message" => "Header, edited"
        })
        |> render_submit()

        meta = ~s(#comment-#{root} .dk-comment-meta)
        assert has_element?(view, "#{meta} > strong")
        assert has_element?(view, "#{meta} > time")
        assert has_element?(view, "#{meta} > .dk-comment-edited", unquote(edited))
        assert has_element?(view, ~s(#{meta} > .dk-comment-actions [aria-haspopup="menu"]))

        assert has_element?(
                 view,
                 ~s(#{meta} > .dk-comment-actions [phx-click="desk-comment-delete-ask"])
               )

        assert has_element?(
                 view,
                 ~s(#{meta} > .dk-comment-actions [phx-click="desk-comment-state"])
               )

        # The name ellipsizes, the time and "(edited)" never break, the
        # controls keep their size, and a row too narrow wraps them under
        # the name (1440 px with four controls, and 390 px).
        css = BarkparkWeb.Studio.Desk.CommentsPanel.css()
        assert css =~ ~r/\.dk-comment-meta \{[^}]*flex-wrap: wrap;/

        assert css =~
                 ~r/\.dk-comment-meta strong \{[^}]*min-width: 0;[^}]*text-overflow: ellipsis; white-space: nowrap;/

        assert css =~
                 ~r/\.dk-comment-meta time, \.dk \.dk-comment-meta \.dk-comment-edited \{ flex: none; white-space: nowrap; \}/

        assert css =~ ~r/\.dk-comment-actions \{[^}]*flex: none;/
      end
    end
  end

  describe "reactions" do
    test "the menu sits in the comment item, anchored to its button", c do
      comment_schema!()
      root = stored_comment!(c, "excerpt", "Anchor me", author: "other@example.com")
      view = inspector(c)
      menu = "comment-#{root}-reactions"
      anchor = "--" <> String.replace(menu, ~r/[^A-Za-z0-9_-]/, "-")

      # In the item's header, inside the inspector: never a page-level layer.
      assert has_element?(
               view,
               ~s(#{@panel} #comment-#{root} .dk-comment-meta .dk-comment-actions > ##{menu}[popover][role="menu"])
             )

      html = view |> element(~s(#comment-#{root} .dk-comment-actions)) |> render()
      doc = LazyHTML.from_fragment(html)

      [trigger] =
        doc
        |> LazyHTML.query(~s([popovertarget="#{menu}"][aria-haspopup="menu"]))
        |> LazyHTML.attribute("style")

      [placed] = doc |> LazyHTML.query("##{menu}") |> LazyHTML.attribute("style")
      assert trigger == "anchor-name: #{anchor}"
      assert placed == "position-anchor: #{anchor}"
    end

    test "a reaction toggles, one per emoji per person, and others' stay", c do
      comment_schema!()
      root = stored_comment!(c, "excerpt", "React to me", author: "other@example.com")
      view = inspector(c)

      react(view, root, ":eyes:")
      assert [%{"shortName" => ":eyes:", "userId" => email}] = reactions_of(root)
      assert email == c.email

      assert has_element?(
               view,
               ~s(#comment-#{root} .dk-reaction[aria-pressed="true"][phx-value-reaction=":eyes:"]),
               "1"
             )

      # A press on the count takes it back; a second emoji is its own.
      view
      |> element(~s(#comment-#{root} .dk-reaction[phx-value-reaction=":eyes:"]))
      |> render_click()

      assert reactions_of(root) == []
      react(view, root, ":+1:")
      react(view, root, ":heart:")
      assert Enum.map(reactions_of(root), & &1["shortName"]) == [":+1:", ":heart:"]

      # Someone else's reaction is kept when yours toggles.
      other = %{
        "_key" => "k",
        "shortName" => ":+1:",
        "userId" => "o@example.com",
        "addedAt" => "t"
      }

      set_reactions(root, [other | reactions_of(root)])
      press(view, c, "desk-comment-react", %{"id" => root, "reaction" => ":+1:"})

      assert Enum.map(reactions_of(root), &{&1["shortName"], &1["userId"]}) == [
               {":+1:", "o@example.com"},
               {":heart:", c.email}
             ]

      before = rows()
      press(view, c, "desk-comment-react", %{"id" => root, "reaction" => ":not-one:"})
      assert rows() == before
    end

    test "the toggle is TanStack's", _c do
      r = CommentActions.toggle([], ":eyes:", "a@x", "t1")
      r = CommentActions.toggle(r, ":+1:", "b@x", "t2")
      r = CommentActions.toggle(r, ":eyes:", "b@x", "t3")

      assert Enum.map(CommentActions.groups(r), &{&1.emoji, &1.users}) == [
               {"👍", ["b@x"]},
               {"👀", ["a@x", "b@x"]}
             ]

      r = CommentActions.toggle(r, ":eyes:", "a@x", "t4")

      assert Enum.map(CommentActions.groups(r), &{&1.short, length(&1.users)}) == [
               {":+1:", 1},
               {":eyes:", 1}
             ]

      assert CommentActions.toggle(r, ":nope:", "a@x") == r
      assert [%{"_key" => "eyes-t1"} | _] = CommentActions.toggle([], ":eyes:", "a@x", "t1")
    end
  end

  test "other viewers see a reply, an edit, a reaction and a delete live", c do
    comment_schema!()
    view = inspector(c)
    send_comment(view, "excerpt", "Live root")
    root = find_row("Live root").doc_id
    other = inspector(%{c | conn: c.token_conn})
    thread = ~s(#{@panel} [data-thread="#{root}"])
    assert has_element?(other, thread, "Live root")

    reply(view, root, "Live reply")
    assert eventually(fn -> has_element?(other, thread, "Live reply") end)

    view
    |> form(~s(#comment-#{root} form[phx-submit="desk-comment-edit"]), %{
      "message" => "Edited root"
    })
    |> render_submit()

    assert eventually(fn -> has_element?(other, thread, "Edited root") end)

    react(view, root, ":rocket:")
    assert eventually(fn -> has_element?(other, ~s(#comment-#{root} .dk-reaction), "1") end)

    delete_comment(view, root)
    assert eventually(fn -> not has_element?(other, thread) end)
  end

  test "a press from another project is refused", c do
    comment_schema!()
    view = inspector(c)
    send_comment(view, "excerpt", "Scoped")
    own = find_row("Scoped").doc_id
    before = rows()
    stale = Jason.encode!([c.ws.id, Ecto.UUID.generate()])

    for {event, params} <- [
          {"desk-comment-reply", %{"parent" => own, "message" => "x"}},
          {"desk-comment-edit", %{"comment" => own, "message" => "x"}},
          {"desk-comment-react", %{"id" => own, "reaction" => ":eyes:"}},
          {"desk-comment-delete", %{"id" => own}}
        ] do
      EditorPost.press(view, event, Map.put(params, "scope", stale))
    end

    assert rows() == before
  end

  describe "a read seat" do
    test "without readerWrites, nothing is drawn and every push is refused", c do
      comment_schema!([], %{}, nil)
      root = stored_comment!(c, "excerpt", "Read only", author: c.email)
      read_only!(c)
      view = inspector(c)

      refute has_element?(view, ~s(form[phx-submit="desk-comment-reply"]))
      refute has_element?(view, ~s([phx-click="desk-comment-delete-ask"]))
      refute has_element?(view, ~s([aria-label="Add reaction"]))
      before = rows()

      for {event, params} <- [
            {"desk-comment-reply", %{"parent" => root, "message" => "x"}},
            {"desk-comment-edit", %{"comment" => root, "message" => "x"}},
            {"desk-comment-react", %{"id" => root, "reaction" => ":eyes:"}},
            {"desk-comment-delete", %{"id" => root}}
          ] do
        press(view, c, event, params)
        assert_push_event(view, "desk:field-toast", %{title: "You don't have access to do that."})
      end

      assert rows() == before
    end

    test "with readerWrites, replies and edits their own but deletes nothing", c do
      comment_schema!()
      root = stored_comment!(c, "excerpt", "Someone's thread", author: "other@example.com")
      read_only!(c)
      view = inspector(c)

      reply(view, root, "A reader's reply")
      mine = find_row("A reader's reply").doc_id

      view
      |> form(~s(#comment-#{mine} form[phx-submit="desk-comment-edit"]), %{"message" => "Fixed"})
      |> render_submit()

      assert find_row("Fixed").doc_id == mine
      refute has_element?(view, ~s(#comment-#{mine} [phx-click="desk-comment-delete-ask"]))
      press(view, c, "desk-comment-delete", %{"id" => mine})
      refute gone?(mine)

      # patchFields holds only state: no reaction on someone else's comment.
      refute has_element?(view, ~s(#comment-#{root} [aria-label="Add reaction"]))
      press(view, c, "desk-comment-react", %{"id" => root, "reaction" => ":eyes:"})
      assert reactions_of(root) == []
      react(view, mine, ":eyes:")
      assert [%{"userId" => email}] = reactions_of(mine)
      assert email == c.email
    end
  end

  # ── Helpers ──────────────────────────────────────────────────────────────

  # A signed-in person in the desk's workspace (the author by email) and,
  # for a second viewer, the fixture's token session (no email).
  defp signed_in(c, role) do
    email = "cact-#{System.unique_integer([:positive])}@example.com"
    user = AccountsFixtures.register_user(email)
    {:ok, _} = TenancyAuth.create_membership(c.ws.id, user.id, role, "user")
    raw = Accounts.create_user_session_token(user) |> session_token()
    conn = Plug.Test.init_test_session(Phoenix.ConnTest.build_conn(), %{"user_session" => raw})
    %{conn: conn, token_conn: c.conn, email: email, user: user}
  end

  defp session_token({:ok, raw}), do: raw
  defp session_token(raw), do: raw

  defp read_only!(c) do
    name = "comment-reader-#{System.unique_integer([:positive])}"
    {:ok, role} = Repo.insert(Role.changeset(%Role{}, %{name: name, workspace_id: c.ws.id}))
    Repo.insert!(RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: "read"}))

    Repo.get_by!(Barkpark.Tenancy.Membership,
      workspace_id: c.ws.id,
      principal_id: c.user.id,
      principal_type: "user"
    )
    |> Ecto.Changeset.change(role: name)
    |> Repo.update!()
  end

  defp inspector(c) do
    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)
    view
  end

  defp press(view, c, event, params),
    do:
      EditorPost.press(
        view,
        event,
        Map.put(params, "scope", Jason.encode!([c.ws.id, c.project.id]))
      )

  defp reply(view, root, message) do
    view
    |> form(~s(#{@panel} [data-thread="#{root}"] form[phx-submit="desk-comment-reply"]), %{
      "message" => message
    })
    |> render_submit()
  end

  # The declarations of the one rule `selector` opens in `css`.
  defp rule(css, selector) do
    assert [[_, body]] = Regex.scan(~r/^\s*#{Regex.escape(selector)} \{([^}]*)\}/m, css)
    body
  end

  defp ask_delete(view, id) do
    view |> element(~s(#comment-#{id} [phx-click="desk-comment-delete-ask"])) |> render_click()
  end

  # The trash button, then the dialog's red Delete.
  defp delete_comment(view, id) do
    ask_delete(view, id)
    view |> element(~s(#{@dialog} [phx-click="desk-comment-delete"])) |> render_click()
  end

  defp react(view, id, short) do
    view
    |> element(~s(#comment-#{id} [role="menuitem"][phx-value-reaction="#{short}"]))
    |> render_click()
  end

  defp rows, do: Content.Document |> Repo.all_by(type: "studioComment") |> MapSet.new()

  defp comments, do: Repo.all_by(Content.Document, type: "studioComment")

  defp find_row(message),
    do: Enum.find(comments(), &(&1.content["message"] == message and not draft?(&1)))

  defp replies_of(root),
    do: Enum.filter(comments(), &(&1.content["parentCommentId"] == root and not draft?(&1)))

  defp draft?(doc), do: String.starts_with?(doc.doc_id, "drafts.")

  defp gone?(id),
    do: Content.get_document(id, "studioComment", "production") == {:error, :not_found}

  defp reactions_of(id) do
    {:ok, doc} = Content.get_document(id, "studioComment", "production")
    doc.content["reactions"] || []
  end

  defp set_reactions(id, reactions) do
    {:ok, _} =
      Content.apply_mutations(
        [
          %{
            "patch" => %{
              "id" => id,
              "type" => "studioComment",
              "set" => %{"reactions" => reactions}
            }
          },
          %{"publish" => %{"id" => id, "type" => "studioComment"}}
        ],
        "production"
      )
  end
end
