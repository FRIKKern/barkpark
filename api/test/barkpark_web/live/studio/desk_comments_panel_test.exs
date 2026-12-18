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
  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Auth, Content, Repo, Tenancy}
  alias Barkpark.Content.{Broadcast, Document}
  alias Barkpark.Crypto.FieldCipher
  alias Barkpark.Tenancy.{Membership, Role, RolePermission}
  alias Barkpark.TenancyFixtures
  alias BarkparkWeb.Studio.Desk.CommentsPanel

  @panel ~s(aside.dk-inspector.comments[aria-label="Comments"])
  @header_button ~s(button.comments-btn[aria-label="Comments"])

  setup %{conn: conn}, do: {:ok, desk_setup(conn, "cpanel")}

  test "a sealed comment body keeps the editor and badge available with the inspector closed",
       c do
    comment_schema!([], %{"message" => %{"encrypted" => true}})
    root = stored_comment!(c, "excerpt", "Sealed comment")
    {:ok, doc} = Content.get_document(root, "studioComment", "production")
    assert FieldCipher.encrypted?(doc.content["message"])

    view = desk(c)

    assert has_element?(view, "#field-comments-excerpt-button.comment-count", "1")
    refute has_element?(view, @panel)
  end

  test "the open inspector renders sealed root and reply bodies without exposing their fields",
       c do
    encrypted =
      for field <- ~w(message authorEmail createdAt),
          into: %{},
          do: {field, %{"encrypted" => true}}

    comment_schema!([], encrypted)
    root = stored_comment!(c, "excerpt", "Sealed root", author: "sealed@example.com")
    reply = stored_comment!(c, "excerpt", "Sealed reply", parent: root)

    {:ok, doc} = Content.get_document(root, "studioComment", "production")
    envelopes = Map.take(doc.content, Map.keys(encrypted))
    assert map_size(envelopes) == 3
    assert Enum.all?(Map.values(envelopes), &FieldCipher.encrypted?/1)

    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)

    thread = ~s(#{@panel} [data-thread="#{root}"])

    assert has_element?(
             view,
             "#{thread} #comment-#{root} .dk-comment-message",
             "Comment unavailable"
           )

    assert has_element?(
             view,
             "#{thread} #comment-#{reply} .dk-comment-message",
             "Comment unavailable"
           )

    assert has_element?(view, "#{thread} .dk-comment-meta strong", "Studio")
    refute has_element?(view, "#{thread} time")

    html = render(view)

    for plaintext <- ["Sealed root", "Sealed reply", "sealed@example.com"],
        do: refute(html =~ plaintext)

    for envelope <- Map.values(envelopes), do: refute(html =~ envelope["v"])
  end

  test "the closed inspector does not enumerate cached threads" do
    threads = Stream.map([:thread], fn _ -> flunk("closed inspector read a thread") end)
    assert render_comment_holder(threads, nil) == ""
  end

  test "the inspector preserves first-seen field order and thread order within each field" do
    threads =
      for {id, field, state} <- [
            {"resolved", "flag", "resolved"},
            {"first", "title", "open"},
            {"second", "excerpt", "open"},
            {"third", "title", "open"},
            {"fourth", "flag", "open"},
            {"fifth", "excerpt", "open"}
          ] do
        %{
          id: id,
          field: field,
          state: state,
          replies: [],
          author: nil,
          created_at: nil,
          message: id
        }
      end

    html = threads |> render_comment_holder("comments") |> LazyHTML.from_fragment()
    groups = LazyHTML.query(html, ".dk-comment-group")

    assert LazyHTML.attribute(groups, "data-field") == ["title", "excerpt", "flag"]

    assert groups |> LazyHTML.query(".dk-comment-thread") |> LazyHTML.attribute("data-thread") ==
             ["first", "third", "second", "fifth", "fourth"]
  end

  defp render_comment_holder(threads, inspect) do
    render_component(&CommentsPanel.holder/1, %{
      id: "comments",
      button: "toggle",
      pane: %{kind: :doc, inspect: inspect},
      parent: %{desk_comments: %{key: nil, threads: threads}},
      chain: [],
      index: 0,
      base: "/studio",
      perspective: :drafts
    })
  end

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
    html = render(view)
    # The URL names it as Sanity does, and the pane does not list it as left out.
    refute html =~ "Other views and inspectors are not shown here."

    close_button = ~s(#{@panel} button[aria-label="Close comments"])
    html = LazyHTML.from_fragment(html)
    [toggle_id] = html |> LazyHTML.query(@header_button) |> LazyHTML.attribute("id")
    assert toggle_id =~ "doc:"

    [click] = html |> LazyHTML.query(close_button) |> LazyHTML.attribute("phx-click")
    assert ["focus", %{"to" => ~s([id="#{toggle_id}"])}] in Jason.decode!(click)

    view |> element(close_button) |> render_click()
    assert_patch(view)
    refute has_element?(view, @panel)
  end

  test "the status menu and trigger use the same valid CSS anchor for a document pane", c do
    comment_schema!()
    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)

    html = view |> render() |> LazyHTML.from_fragment()
    trigger = LazyHTML.query(html, "#{@panel} .dk-comments-status")
    menu = LazyHTML.query(html, "#{@panel} .dk-comments-menu")
    [menu_id] = LazyHTML.attribute(menu, "id")
    assert menu_id =~ "doc:"
    assert LazyHTML.attribute(trigger, "popovertarget") == [menu_id]

    ["anchor-name: " <> name] = LazyHTML.attribute(trigger, "style")
    assert name =~ ~r/\A--[A-Za-z0-9_-]+\z/
    [style] = LazyHTML.attribute(menu, "style")
    assert String.starts_with?(style, "position-anchor: #{name};")
  end

  test "on a touch screen the header's status button, its menu items and the close are 44 px" do
    [coarse] =
      ~r/@media \(pointer: coarse\) \{\s*([^}]*\})/
      |> Regex.scan(CommentsPanel.css(), capture: :all_but_first)
      |> List.flatten()

    # The status button is 25 px high on a desktop; min-height wins on touch.
    assert coarse =~ ".dk .comments .dk-comments-status"
    assert coarse =~ ".dk .dk-comments-menu button"
    # The close is the header's `.icon-btn`.
    assert coarse =~ ".dk .comments .icon-btn"
    assert coarse =~ "min-width: 44px; min-height: 44px;"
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

  test "opening from the header or field count reads comments that arrived without a frame", c do
    comment_schema!()
    root = stored_comment!(c, "excerpt", "Original thread")
    view = desk(c)

    insert_comment_rows(c, [
      {"remote-root", %{"message" => "Remote thread"}},
      {"remote-reply", %{"message" => "Remote reply", "parentCommentId" => root}}
    ])

    view |> element("#field-comments-excerpt-button.comment-count") |> render_click()
    assert_patch(view)
    assert has_element?(view, @panel, "Remote thread")
    assert has_element?(view, ~s(#{@panel} [data-thread="#{root}"]), "Remote reply")
    assert has_element?(view, "#field-comments-excerpt-button.comment-count", "2")

    view |> element(~s(#{@panel} button[aria-label="Close comments"])) |> render_click()
    assert_patch(view)
    set_comment_state(root, "resolved")

    view |> element(@header_button) |> render_click()
    assert_patch(view)
    refute has_element?(view, ~s(#{@panel} [data-thread="#{root}"]))
    assert has_element?(view, "#field-comments-excerpt-button.comment-count", "1")
    view |> element(~s(#{@panel} [phx-value-status="resolved"])) |> render_click()
    assert has_element?(view, ~s(#{@panel} [data-thread="#{root}"][data-status="resolved"]))
  end

  test "scoped comment changes update the inspector and badges in an open session", c do
    scope = [workspace_id: c.ws.id, project_id: c.project.id]
    comment_schema!(scope)
    view = desk(c)
    topic = Broadcast.workspace_list_topic("production", c.ws.id)
    :ok = Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)

    root = stored_comment!(c, "excerpt", "Live thread", scope: scope)
    assert_receive {:document_changed, %{type: "studioComment", project_id: project_id}}, 1_000
    assert project_id == c.project.id

    assert eventually(fn ->
             has_element?(view, "#field-comments-excerpt-button.comment-count", "1")
           end)

    view |> element(@header_button) |> render_click()
    assert_patch(view)
    thread = ~s(#{@panel} [data-thread="#{root}"])
    assert has_element?(view, thread, "Live thread")

    stored_comment!(c, "excerpt", "Live reply", parent: root, scope: scope)
    assert eventually(fn -> has_element?(view, thread, "Live reply") end)

    set_comment_state(root, "resolved")

    frame = %{
      type: "comment",
      doc_id: root,
      workspace_id: c.ws.id,
      project_id: Ecto.UUID.generate()
    }

    Phoenix.PubSub.broadcast(Barkpark.PubSub, topic, {:document_changed, frame})
    send(view.pid, :desk_refresh)
    assert has_element?(view, thread)

    Phoenix.PubSub.broadcast(
      Barkpark.PubSub,
      topic,
      {:document_changed, %{frame | project_id: c.project.id}}
    )

    assert eventually(fn -> has_element?(view, "#field-comments-excerpt-button.comment-add") end)
    refute has_element?(view, thread)
    view |> element(~s(#{@panel} [phx-value-status="resolved"])) |> render_click()
    assert has_element?(view, thread <> ~s([data-status="resolved"]), "Live reply")

    {:ok, _} =
      Content.apply_mutations(
        [
          %{"patch" => %{"id" => root, "type" => "studioComment", "set" => %{"state" => "open"}}},
          %{"publish" => %{"id" => root, "type" => "studioComment"}}
        ],
        "production",
        scope
      )

    assert eventually(fn ->
             has_element?(view, "#field-comments-excerpt-button.comment-count", "1")
           end)

    refute has_element?(view, thread)
  end

  test "a root between the retained comment windows counts on open and live refresh", c do
    scope = [workspace_id: c.ws.id, project_id: c.project.id]
    comment_schema!(scope)
    gap = seed_comment_cap(c)
    insert_comment_rows(c, [{"gap-root", %{"message" => "Between the pages"}}], gap)

    insert_comment_rows(
      c,
      [
        {"other-document", %{"documentId" => c.id <> "-b"}},
        {"other-type", %{"documentType" => c.type <> "_other"}}
      ],
      gap
    )

    other_project = TenancyFixtures.create_project!(c.ws, "comments-elsewhere")
    insert_comment_rows(%{c | project: other_project}, [{"other-project", %{}}], gap)
    insert_comment_rows(c, [{"other-dataset", %{}}], gap, "other")
    view = desk(c)

    view |> element(@header_button) |> render_click()
    path = assert_patch(view)
    badge = "#field-comments-excerpt-button"
    assert has_element?(view, badge <> ".comment-count", ~r/\A1\z/)
    refute has_element?(view, ~s(#{@panel} [data-thread="gap-root"]))

    insert_comment_rows(c, [{"gap-reply", %{"parentCommentId" => "gap-root"}}], gap)
    refresh_comments(view, c, "gap-reply")
    assert has_element?(view, badge <> ".comment-count", ~r/\A1\z/)

    read_only_seat!(c)
    render_patch(view, path)

    assert %Content.CallerContext{is_admin: false} =
             :sys.get_state(view.pid).socket.assigns.desk_viewer

    assert has_element?(view, badge <> ".comment-count", ~r/\A1\z/)

    draft = "drafts.gap-root"
    insert_comment_rows(c, [{draft, %{"state" => "resolved"}}], gap)
    refresh_comments(view, c, draft)
    assert has_element?(view, badge <> ".comment-add")

    for {field, visibility} <- [
          {"state", %{"private" => true}},
          {"parentCommentId", %{"visibility" => "owner_only"}},
          {"documentType", %{"private" => true}},
          {"documentId", %{"private" => true}},
          {"fieldPath", %{"private" => true}}
        ] do
      comment_schema!(scope, %{field => visibility})
      refresh_comments(view, c, draft)
      assert has_element?(view, badge <> ".comment-add")
      assert :sys.get_state(view.pid).socket.assigns.desk_comments.open == %{}
    end
  end

  for capped? <- [false, true] do
    test "badge cache is limited to schema fields with cap=#{capped?}", c do
      comment_schema!()
      at = if unquote(capped?), do: seed_comment_cap(c), else: DateTime.utc_now()

      insert_comment_rows(
        c,
        [
          {"excerpt-root", %{}},
          {"title-root", %{"fieldPath" => "title"}},
          {"unknown-root", %{"fieldPath" => "removedField"}},
          {"nested-root", %{"fieldPath" => "excerpt.nested"}}
        ],
        at
      )

      view = desk(c)

      assert :sys.get_state(view.pid).socket.assigns.desk_comments.open == %{
               "excerpt" => 1,
               "title" => 1
             }
    end
  end

  for {field, visibility} <- [
        {"state", %{"private" => true}},
        {"parentCommentId", %{"visibility" => "owner_only"}}
      ] do
    test "a resolved draft and its reply stay out of Open when #{field} is redacted", c do
      scope = [workspace_id: c.ws.id, project_id: c.project.id]
      comment_schema!(scope, %{unquote(field) => unquote(Macro.escape(visibility))})
      root = stored_comment!(c, "excerpt", "Published open root")
      reply = stored_comment!(c, "excerpt", "Reply", parent: root)
      draft = "drafts." <> root
      insert_comment_rows(c, [{draft, %{"state" => "resolved", "message" => "Resolved draft"}}])
      view = desk(c)
      view |> element(@header_button) |> render_click()
      path = assert_patch(view)
      view |> element(~s(#{@panel} [phx-value-status="resolved"])) |> render_click()
      assert has_element?(view, ~s(#{@panel} [data-thread="#{root}"]), "Reply")

      read_only_seat!(c)
      render_patch(view, path)
      view |> element(~s(#{@panel} [phx-value-status="open"])) |> render_click()

      assert has_element?(view, "#field-comments-excerpt-button.comment-add")
      comments = :sys.get_state(view.pid).socket.assigns.desk_comments
      assert comments.open == %{}
      refute Enum.any?(comments.threads, &(&1.state == "open"))
      refute has_element?(view, ~s(#{@panel} [data-thread="#{root}"]))
      refute has_element?(view, ~s(#{@panel} [data-thread="#{reply}"]))
      assert comments.threads == []
    end
  end

  test "two local posts between the retained comment windows survive reopening and refresh", c do
    comment_schema!()
    seed_comment_cap(c)
    view = desk(c)

    send_comment(view, "excerpt", "First local thread")
    assert_patch(view)
    assert has_element?(view, @panel, "First local thread")

    send_comment(view, "excerpt", "Second local thread")
    assert has_element?(view, @panel, "First local thread")
    assert has_element?(view, @panel, "Second local thread")

    view |> element(~s(#{@panel} button[aria-label="Close comments"])) |> render_click()
    assert_patch(view)
    view |> element(@header_button) |> render_click()
    assert_patch(view)
    assert has_element?(view, @panel, "First local thread")
    assert has_element?(view, @panel, "Second local thread")

    refresh_comments(view, c, "recent-1")
    assert has_element?(view, @panel, "First local thread")
    assert has_element?(view, @panel, "Second local thread")
    assert has_element?(view, "#field-comments-excerpt-button.comment-count", "2")
  end

  defp seed_comment_cap(c) do
    now = DateTime.utc_now()

    # The filler takes page slots but has no field to display, even if state is hidden.
    for {prefix, count, at} <- [
          {"old", 5_000, DateTime.add(now, -60)},
          {"recent", 1_000, DateTime.add(now, 300)}
        ] do
      rows =
        for n <- 1..count, do: {"#{prefix}-#{n}", %{"state" => "resolved", "fieldPath" => nil}}

      insert_comment_rows(c, rows, at)
    end

    # The sandbox's bulk inserts are invisible to autovacuum's planner stats.
    Repo.query!("ANALYZE documents")
    now
  end

  defp refresh_comments(view, c, id) do
    send(
      view.pid,
      {:document_changed,
       %{type: "studioComment", doc_id: id, workspace_id: c.ws.id, project_id: c.project.id}}
    )

    send(view.pid, :desk_refresh)
    render(view)
  end

  for filler_count <- [1_001, 5_001] do
    test "posting a thread shows it after #{filler_count} older comment records", c do
      comment_schema!()
      now = DateTime.utc_now()
      old = DateTime.add(now, -60, :second)
      insert_comment_rows(c, [{"old-root", %{"message" => "Old thread"}}], old)

      filler =
        for n <- 1..unquote(filler_count),
            do: {"resolved-#{n}", %{"state" => "resolved"}}

      insert_comment_rows(c, filler, DateTime.add(old, 1, :second))

      if unquote(filler_count) > 5_000 do
        # Put the post between the retained oldest and newest pages.
        recent =
          for n <- 1..1_001,
              do: {"recent-#{n}", %{"state" => "resolved"}}

        insert_comment_rows(c, recent, DateTime.add(now, 300, :second))
      end

      later = "later-root"

      insert_comment_rows(
        c,
        [{later, %{"message" => "Thread after the first page"}}],
        DateTime.add(now, 301, :second)
      )

      # The sandbox's bulk inserts are invisible to autovacuum's planner stats.
      Repo.query!("ANALYZE documents")
      view = desk(c)

      send_comment(view, "excerpt", "Posted in Desk")
      assert_patch(view)
      assert has_element?(view, @panel, "Posted in Desk")

      group = ~s(#{@panel} [data-field="excerpt"])
      assert has_element?(view, "#{group} article:first-of-type", "Old thread")
      assert has_element?(view, "#{group} article:nth-of-type(2)", "Posted in Desk")
      assert has_element?(view, ~s(#{group} article:last-of-type[data-thread="#{later}"]))

      view |> element(~s(#{@panel} button[aria-label="Close comments"])) |> render_click()
      assert_patch(view)
      view |> element(@header_button) |> render_click()
      assert_patch(view)
      assert has_element?(view, @panel, "Posted in Desk")
    end
  end

  defp insert_comment_rows(
         c,
         comments,
         at \\ ~U[2026-01-02 00:00:00.000000Z],
         dataset_name \\ "production"
       ) do
    {:ok, dataset} = Tenancy.get_or_create_dataset(c.project, dataset_name)

    rows =
      for {id, overrides} <- comments do
        content =
          Map.merge(
            %{
              "documentId" => c.id,
              "documentType" => c.type,
              "fieldPath" => "excerpt",
              "threadId" => id,
              "state" => "open"
            },
            overrides
          )

        %{
          doc_id: id,
          type: "studioComment",
          dataset: dataset_name,
          dataset_id: dataset.id,
          workspace_id: c.ws.id,
          project_id: c.project.id,
          status: if(Content.DraftId.draft?(id), do: "draft", else: "published"),
          content: content,
          rev: "comment-test-#{id}",
          inserted_at: at,
          updated_at: at
        }
      end

    for chunk <- Enum.chunk_every(rows, 500), do: Repo.insert_all(Document, chunk)
  end

  defp set_comment_state(id, state) do
    {:ok, comment} = Content.get_document(id, "studioComment", "production")
    content = Map.put(comment.content, "state", state)

    {1, _} =
      Repo.update_all(from(d in Document, where: d.id == ^comment.id), set: [content: content])
  end

  test "a reply's id and another document's thread resolve nothing", c do
    comment_schema!()
    root = stored_comment!(c, "excerpt", "Root")
    reply = stored_comment!(c, "excerpt", "Reply", parent: root)
    elsewhere = stored_comment!(c, "excerpt", "Elsewhere", document: c.id <> "-b")
    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)
    pressed = thread_press(view, root)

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
  end

  test "a status button refuses a root reparented or moved since the panel loaded", c do
    comment_schema!()
    reparented = stored_comment!(c, "excerpt", "Reparented")
    moved = stored_comment!(c, "excerpt", "Moved")
    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)

    insert_comment_rows(c, [
      {"drafts." <> reparented, %{"parentCommentId" => moved}},
      {"drafts." <> moved, %{"documentId" => c.id <> "-b"}}
    ])

    before = comment_rows()

    for id <- [reparented, moved] do
      resolve(view, id)
      assert comment_rows() == before
    end
  end

  test "a status button refuses a reparent between the comment read and patch", c do
    comment_schema!()
    root = stored_comment!(c, "excerpt", "Read before reparent")
    parent = stored_comment!(c, "excerpt", "New parent")
    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)
    {:ok, comment} = Content.get_document(root, "studioComment", "production")
    handler = {__MODULE__, make_ref()}
    test_pid = self()
    view_pid = view.pid
    reparented = Map.put(comment.content, "parentCommentId", parent)

    :ok =
      :telemetry.attach(
        handler,
        [:barkpark, :repo, :query],
        fn _, _, meta, _ ->
          if self() == view_pid and meta[:source] == "documents" and root in (meta[:params] || []) do
            :telemetry.detach(handler)

            {1, _} =
              Repo.update_all(from(d in Document, where: d.id == ^comment.id),
                set: [content: reparented, rev: "concurrent-reparent"]
              )

            send(test_pid, :reparented)
          end
        end,
        nil
      )

    try do
      resolve(view, root)
    after
      :telemetry.detach(handler)
    end

    assert_received :reparented

    assert {:ok, %{rev: "concurrent-reparent", content: ^reparented}} =
             Content.get_document(root, "studioComment", "production")

    assert_push_event(view, "desk:field-toast", %{title: "Could not update the comment"})
  end

  test "a viewer can send, resolve and re-open when the comment schema opts in", c do
    comment_schema!()
    root = stored_comment!(c, "excerpt", "Someone else's thread")
    make_token_read_only!(c)

    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)

    resolve(view, root)
    assert state_of(root) == "resolved"

    view |> element(~s(#{@panel} [phx-value-status="resolved"])) |> render_click()

    view
    |> element(~s(#{@panel} [data-thread="#{root}"] [phx-value-state="open"]))
    |> render_click()

    assert state_of(root) == "open"

    assert has_element?(view, "#field-comment-composer form")
    send_comment(view, "excerpt", "A viewer can post")
    assert has_element?(view, @panel, "A viewer can post")
  end

  test "resolving a saved comment draft reviews its message and resulting state before promotion",
       c do
    comment_schema!()
    id = stored_comment!(c, "excerpt", "Published message")
    {:ok, live} = Content.get_document(id, "studioComment", "production")

    {:ok, draft} =
      Content.upsert_document(
        "studioComment",
        %{"doc_id" => id, "content" => Map.put(live.content, "message", "Pending message")},
        "production"
      )

    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)
    resolve(view, id)
    assert has_element?(view, "#publish-review [data-field=message] ins", "Pending message")
    assert has_element?(view, "#publish-review [data-field=state] ins", "resolved")
    assert {:ok, ^live} = Content.get_document(id, "studioComment", "production")
    assert {:ok, pending} = Content.get_document(draft.doc_id, "studioComment", "production")
    assert {pending.rev, pending.content} == {draft.rev, draft.content}
    BarkparkWeb.PublishReviewTestHelpers.confirm(view)

    {:ok, published} = Content.get_document(id, "studioComment", "production")
    assert published.content == Map.put(draft.content, "state", "resolved")

    assert {:error, :not_found} =
             Content.get_document(draft.doc_id, "studioComment", "production")

    assert Repo.get_by!(Content.PublishApproval, published_rev: published.rev).draft_rev ==
             draft.rev
  end

  test "a viewer sees a resolved draft comment and the member's next publish keeps its state",
       c do
    comment_schema!()
    root = stored_comment!(c, "excerpt", "Published message")
    reply = stored_comment!(c, "excerpt", "Reply", parent: root)
    {:ok, published} = Content.get_document(root, "studioComment", "production")
    {:ok, original_reply} = Content.get_document(reply, "studioComment", "production")

    raw = "comment-member-" <> Ecto.UUID.generate()

    {:ok, _} =
      Auth.create_token(raw, "Comment editor", "production", ~w(read write publish), c.ws.id)

    editor_conn = Plug.Test.init_test_session(build_conn(), %{"api_token" => raw})

    {:ok, editor, _} =
      live(editor_conn, scoped_studio("/d/production/studio/studioComment/#{root}"))

    BarkparkWeb.EditorPost.hook(editor, "autosave", %{"doc" => %{"message" => "Pending edit"}})
    draft_id = Content.draft_id(root)
    assert {:ok, draft} = Content.get_document(draft_id, "studioComment", "production")
    assert draft.content["message"] == "Pending edit"

    make_token_read_only!(c)
    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)

    resolve(view, root)
    view |> element(~s(#{@panel} [phx-value-status="resolved"])) |> render_click()

    assert has_element?(view, ~s(#{@panel} [data-thread="#{root}"][data-status="resolved"]))

    assert {:ok, resolved} = Content.get_document(root, "studioComment", "production")
    assert resolved.content == Map.put(published.content, "state", "resolved")
    assert {:ok, resolved_draft} = Content.get_document(draft_id, "studioComment", "production")
    assert resolved_draft.content == Map.put(draft.content, "state", "resolved")
    refute resolved_draft.rev == draft.rev
    assert {:ok, ^original_reply} = Content.get_document(reply, "studioComment", "production")

    BarkparkWeb.PublishReviewTestHelpers.publish(editor)

    assert {:ok, edited} = Content.get_document(root, "studioComment", "production")
    assert edited.content == resolved_draft.content
    assert {:error, :not_found} = Content.get_document(draft_id, "studioComment", "production")
  end

  test "a viewer may resolve their own comment when the state field is reserved", c do
    comment_schema!([], %{}, %{"create" => true, "patchFields" => []})
    root = stored_comment!(c, "excerpt", "Someone else's comment")
    make_token_read_only!(c)

    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)

    before = comment_rows()
    push_state(view, c, root, "resolved")
    assert_comment_denied(view, before)

    refute has_element?(
             view,
             ~s(#{@panel} [data-thread="#{root}"] [phx-click="desk-comment-state"])
           )

    send_comment(view, "excerpt", "A comment of my own")
    assert has_element?(view, @panel, "A comment of my own")
    own = Enum.find(comment_rows(), &(&1.content["message"] == "A comment of my own"))

    assert has_element?(
             view,
             ~s(#{@panel} [data-thread="#{own.doc_id}"] [phx-click="desk-comment-state"])
           )

    push_state(view, c, own.doc_id, "resolved")
    assert state_of(own.doc_id) == "resolved"
  end

  test "a downgraded token cannot resolve, re-open or send comments without readerWrites", c do
    comment_schema!([], %{}, nil)
    open = stored_comment!(c, "excerpt", "Open thread")
    resolved = stored_comment!(c, "title", "Resolved thread")
    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)
    resolve(view, resolved)
    assert state_of(resolved) == "resolved"

    before = comment_rows()

    make_token_read_only!(c)

    push_state(view, c, open, "resolved")
    assert_comment_denied(view, before)
    assert has_element?(view, ~s(#{@panel} [data-thread="#{open}"][data-status="open"]))

    view |> element(~s(#{@panel} [phx-value-status="resolved"])) |> render_click()

    push_state(view, c, resolved, "open")
    assert_comment_denied(view, before)
    assert has_element?(view, ~s(#{@panel} [data-thread="#{resolved}"][data-status="resolved"]))

    BarkparkWeb.EditorPost.press(view, "desk-comment-post", %{
      "field" => "excerpt",
      "message" => "Denied send"
    })

    assert_comment_denied(view, before)
  end

  test "a viewer cannot see or push comment writes when readerWrites is absent", c do
    comment_schema!([], %{}, nil)
    root = stored_comment!(c, "excerpt", "Read this thread")
    make_token_read_only!(c)

    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)

    before = comment_rows()
    mark = BarkparkWeb.EditorPost.mark(view)

    render_hook(
      view,
      "desk-comment-post",
      Map.merge(mark, %{"field" => "excerpt", "message" => "Denied"})
    )

    assert_comment_denied(view, before)

    push_state(view, c, root, "resolved")
    assert_comment_denied(view, before)
    assert state_of(root) == "open"

    assert has_element?(view, @panel, "Read this thread")
    refute has_element?(view, ~s([phx-click="desk-comment-state"]))
    refute has_element?(view, ~s(button[aria-label="Add comment"]))
    refute has_element?(view, "#field-comment-composer")
  end

  defp push_state(view, c, id, state) do
    BarkparkWeb.EditorPost.press(view, "desk-comment-state", %{
      "id" => id,
      "state" => state,
      "scope" => Jason.encode!([c.ws.id, c.project.id])
    })
  end

  defp make_token_read_only!(c) do
    Auth.ApiToken
    |> Repo.get_by!(token_hash: Auth.ApiToken.hash_token(c.raw))
    |> Ecto.Changeset.change(permissions: ["read"])
    |> Repo.update!()
  end

  test "patching projects reloads threads and rejects stale status buttons with a matching id",
       c do
    other = TenancyFixtures.create_project!(c.ws, "comments-other")
    {:ok, _} = Tenancy.get_or_create_dataset(other, "production")
    a = [workspace_id: c.ws.id, project_id: c.project.id]
    b = [workspace_id: c.ws.id, project_id: other.id]

    {:ok, schema} = Content.get_schema(c.type, "production", a)

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => c.type, "title" => schema.title, "fields" => schema.fields},
        "production",
        b
      )

    {:ok, _} =
      Content.create_document(
        c.type,
        %{"doc_id" => c.id, "title" => "Other project"},
        "production",
        b
      )

    comment_schema!(a)
    comment_schema!(b)
    shared = stored_comment!(c, "excerpt", "Project A excerpt", scope: a)
    stored_comment!(c, "title", "Project A only", scope: a)
    ^shared = stored_comment!(c, "excerpt", "Project B excerpt", id: shared, scope: b)
    view = desk(c)

    view |> element("#field-comments-excerpt-button.comment-count") |> render_click()
    path_a = assert_patch(view)
    old_press = thread_press(view, shared)
    assert has_element?(view, "#{@panel} [data-focused]", "Project A excerpt")
    assert has_element?(view, @panel, "Project A only")
    view |> element(~s(#{@panel} [phx-value-status="resolved"])) |> render_click()

    path_b = String.replace(path_a, "/p/#{c.project.slug}/", "/p/#{other.slug}/")
    html = render_patch(view, path_b)
    refute html =~ "Project A"
    assert has_element?(view, @panel, "Project B excerpt")
    assert has_element?(view, "#{@panel} .dk-comments-status", "Open")
    refute has_element?(view, "#{@panel} [data-focused]")

    render_hook(
      view,
      "desk-comment-state",
      Map.merge(old_press, %{"id" => shared, "state" => "resolved"})
    )

    assert state_of(shared, a) == "open"
    assert state_of(shared, b) == "open"

    resolve(view, shared)
    assert state_of(shared, a) == "open"
    assert state_of(shared, b) == "resolved"

    render_patch(view, path_a)
    assert has_element?(view, @panel, "Project A excerpt")
    assert has_element?(view, @panel, "Project A only")
  end

  test "a custom read-and-admin seat receives redacted root and reply fields", c do
    comment_schema!(
      [],
      %{
        "message" => %{"private" => true},
        "authorEmail" => %{"private" => true},
        "createdAt" => %{"visibility" => "owner_only"}
      },
      nil
    )

    root = stored_comment!(c, "excerpt", "PRIVATE ROOT", author: "hiddenroot@example.com")

    stored_comment!(c, "excerpt", "PRIVATE REPLY",
      parent: root,
      author: "hiddenreply@example.com"
    )

    view = desk(c)
    view |> element(@header_button) |> render_click()
    path = assert_patch(view)
    assert has_element?(view, @panel, "PRIVATE ROOT")
    assert has_element?(view, @panel, "PRIVATE REPLY")
    assert has_element?(view, "#{@panel} .comment-item .comment-meta time")

    read_only_seat!(c)

    html = render_patch(view, path)

    for private <- [
          "PRIVATE ROOT",
          "PRIVATE REPLY",
          "hiddenroot",
          "hiddenreply",
          "2026-12-01T10:00:00.000Z"
        ] do
      refute html =~ private
    end

    assert has_element?(view, "#{@panel} .comment-item + .comment-item")

    assert %Content.CallerContext{is_admin: false, roles: roles} =
             :sys.get_state(view.pid).socket.assigns.desk_viewer

    assert "admin" in roles

    before = comment_rows()
    push_state(view, c, root, "resolved")
    assert_comment_denied(view, before)
    assert state_of(root) == "open"
  end

  test "phone field links close the inspector and desktop field links keep it open", c do
    comment_schema!()
    stored_comment!(c, "excerpt", "Go here")
    phone = desk(c)
    phone |> element(@header_button) |> render_click()
    assert_patch(phone)

    phone |> element("#{@panel} .dk-comment-field[data-phone]") |> render_click()
    assert assert_patch(phone) =~ "path=excerpt"
    refute has_element?(phone, @panel)
    assert has_element?(phone, "#editor-form #excerpt")

    desktop = desk(c)
    desktop |> element(@header_button) |> render_click()
    assert_patch(desktop)
    desktop |> element("#{@panel} .dk-comment-field:not([data-phone])") |> render_click()
    assert assert_patch(desktop) =~ "path=excerpt"
    assert has_element?(desktop, @panel)
  end

  test "a failed status update emits an accessible BarkUI warning", c do
    comment_schema!()
    root = stored_comment!(c, "excerpt", "Gone before resolve")
    view = desk(c)
    view |> element(@header_button) |> render_click()
    assert_patch(view)

    assert has_element?(view, ~s(link[rel="stylesheet"][href="/barkui/tokens.css"]))
    assert has_element?(view, ~s(#desk-panes[data-skin="evergreen"]))
    tokens = c.conn |> get("/barkui/tokens.css") |> response(200)
    assert tokens =~ ~s([data-skin="evergreen"])
    assert has_element?(view, "#{@panel} .comment-item .comment-meta")

    {:ok, comment} = Content.get_document(root, "studioComment", "production")
    Repo.delete!(comment)

    resolve(view, root)

    assert_push_event(view, "desk:field-toast", %{
      tone: "warning",
      target: "comments",
      title: "Could not update the comment"
    })
  end

  defp read_only_seat!(c) do
    {:ok, role} =
      Repo.insert(Role.changeset(%Role{}, %{name: "comment-reader", workspace_id: c.ws.id}))

    for action <- ~w(read admin) do
      Repo.insert!(
        RolePermission.changeset(%RolePermission{}, %{role_id: role.id, action: action})
      )
    end

    token = Repo.get_by!(Auth.ApiToken, token_hash: Auth.ApiToken.hash_token(c.raw))

    Repo.get_by!(Membership,
      workspace_id: c.ws.id,
      principal_id: token.id,
      principal_type: "api_token"
    )
    |> Ecto.Changeset.change(role: role.name)
    |> Repo.update!()
  end

  defp resolve(view, id) do
    view
    |> element(~s(#{@panel} [data-thread="#{id}"] [phx-value-state="resolved"]))
    |> render_click()
  end

  defp assert_comment_denied(view, before) do
    assert comment_rows() == before
    refute has_element?(view, ~s(#dk-flash [data-kind="error"]))
    assert has_element?(view, "#{@panel} [data-desk-comments-warning][role=alert]")

    assert_push_event(view, "desk:field-toast", %{
      tone: "warning",
      target: "comments",
      title: "You don't have access to do that."
    })
  end

  defp comment_rows, do: Content.Document |> Repo.all_by(type: "studioComment") |> MapSet.new()

  defp thread_press(view, id) do
    html = view |> element(~s(#{@panel} [data-thread="#{id}"])) |> render()

    [scope] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[phx-value-scope]")
      |> LazyHTML.attribute("phx-value-scope")
      |> Enum.uniq()

    view
    |> BarkparkWeb.EditorPost.marks()
    |> Map.take(["_bp_doc"])
    |> Map.put("scope", scope)
  end

  test "a dataset without the comment schema has no Comments button", c do
    view = desk(c)
    refute has_element?(view, @header_button)
  end
end
