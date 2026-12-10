defmodule BarkparkWeb.Studio.DeskFieldCommentsTest do
  @moduledoc """
  A field's Add comment on the desk (`Desk.FieldComments`), as the TanStack
  Studio's (`Comments.tsx` `FieldComments`): a button right after the
  field's Field actions, one composer outside the form, and a send that
  stores a `studioComment` the way TanStack writes it. With an open thread
  the field's button is its count, "Open comments".
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.Studio.Desk.FieldComments

  @dataset "production"
  @form "[data-pane-editing] #editor-form"
  @composer "#field-comment-composer"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "fcomment_#{n}"
    f = fn name, t -> %{"name" => name, "title" => String.capitalize(name), "type" => t} end

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Comment #{type}",
          "visibility" => "public",
          "fields" => [f.("title", "string"), f.("excerpt", "text"), f.("flag", "boolean")]
        },
        @dataset
      )

    id = "fcomment-#{n}"
    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Target"}, @dataset)

    {:ok, _} =
      Content.create_document(type, %{"doc_id" => id <> "-b", "title" => "Other"}, @dataset)

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-fcomment-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-fcomment", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok, conn: conn, raw: raw, type: type, id: id, desk: "#{root}/_desk/#{type};#{id}"}
  end

  # TanStack's comment schema (fixtures/barkpark-schema/studioComment.json):
  # read seats may create comments through the API.
  defp comment_schema!(reader_writes \\ %{"create" => true, "patchFields" => ["state"]}) do
    fields =
      for {name, t} <- [
            {"documentId", "string"},
            {"documentType", "string"},
            {"fieldPath", "string"},
            {"threadId", "string"},
            {"parentCommentId", "string"},
            {"state", "string"},
            {"message", "text"},
            {"mentions", "tags"},
            {"authorEmail", "string"},
            {"createdAt", "string"}
          ],
          do: %{"name" => name, "type" => t}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "studioComment",
          "title" => "Studio comment",
          "visibility" => "private",
          "readerWrites" => reader_writes,
          "fields" => fields
        },
        @dataset
      )
  end

  defp desk(c) do
    {:ok, view, _html} = live(c.conn, c.desk)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, @form) end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp attrs(html, selector, name),
    do: html |> LazyHTML.from_document() |> LazyHTML.query(selector) |> LazyHTML.attribute(name)

  # The field is the browser's to write on the composer (bp-desk-comments.js).
  defp send_comment(view, field, message) do
    view
    |> form("#{@composer} form", %{"message" => message})
    |> render_submit(%{"field" => field})
  end

  defp comments(c) do
    Content.list_documents("studioComment", @dataset,
      perspective: :raw,
      filter_map: %{"documentId" => c.id}
    )
  end

  test "every field draws Add comment right after its Field actions, in the Tab order", c do
    comment_schema!()
    view = desk(c)
    html = render(view)

    actions =
      attrs(html, "#{@form} .field > .field-actions > button[data-desk-field]", "data-desk-field")

    assert "title" in actions and "excerpt" in actions and "flag" in actions

    # The very next sibling of each field's Field actions, so the Tab after
    # Field actions is Add comment, and the one after it the field's input.
    after_actions =
      attrs(
        html,
        ~s(#{@form} .field > .field-actions + .field-comments > button.comment-add[aria-label="Add comment"][popovertarget="field-comment-composer"]),
        "data-desk-comment-field"
      )

    assert after_actions == actions

    # One composer for the form, beside it, not in it: its text is no field's.
    assert has_element?(
             view,
             "#{@composer}[popover] textarea#field-comment-composer-message[name=message][readonly][phx-update=ignore][aria-label]"
           )

    assert [_] =
             attrs(html, "#{@composer} input[type=hidden][data-desk-comment-identity]", "value")

    assert [_] = attrs(html, "#editor-tabpanel > #{@composer}", "id")
    assert attrs(html, "#editor-form #{@composer}", "id") == []
  end

  test "a dataset without the comment schema draws no Add comment", c do
    html = render(desk(c))

    assert attrs(html, "#{@form} .field-actions", "class") != []
    assert attrs(html, ".field-comments", "class") == []
    assert attrs(html, @composer, "id") == []
  end

  test "a send stores a studioComment as TanStack writes it; the field's button becomes its count",
       c do
    comment_schema!()
    view = desk(c)

    [identity] =
      attrs(render(view), "#{@composer} input[type=hidden][data-desk-comment-identity]", "value")

    send_comment(view, "excerpt", "  Look here, @ada@example.com.  ")

    assert_push_event(view, "desk:comment-posted", %{
      field: "excerpt",
      identity: ^identity,
      message: "Look here, @ada@example.com."
    })

    assert [stored] = comments(c)
    assert "comment-" <> _ = stored.doc_id
    content = stored.content

    assert %{
             "documentId" => id,
             "documentType" => type,
             "fieldPath" => "excerpt",
             "state" => "open",
             "message" => "Look here, @ada@example.com.",
             "mentions" => ["ada@example.com"]
           } = content

    assert {id, type} == {c.id, c.type}
    assert content["threadId"] == stored.doc_id
    assert is_binary(content["createdAt"])
    refute Map.has_key?(content, "parentCommentId")

    # Published at once: no draft is left.
    assert {:error, _} =
             Content.get_document("drafts." <> stored.doc_id, "studioComment", @dataset)

    count =
      ~s(#{@form} .field-actions + .field-comments[data-has] > #field-comments-excerpt-button)

    assert has_element?(
             view,
             ~s(#{count}.comment-count[aria-label="Open comments"]),
             "1"
           )

    assert has_element?(
             view,
             ~s(#field-comment-add-excerpt.comment-add[popovertarget="field-comment-composer"][aria-label="Add comment"][data-desk-comment-field="excerpt"])
           )

    assert_patch(view)
    assert has_element?(view, "[data-desk-comments-panel]", "Look here, @ada@example.com.")

    # Posting a second comment on the same field increments the count cleanly.
    send_comment(view, "excerpt", "Second comment on excerpt.")

    assert_push_event(view, "desk:comment-posted", %{
      field: "excerpt",
      identity: ^identity,
      message: "Second comment on excerpt."
    })

    assert length(comments(c)) == 2

    assert has_element?(
             view,
             ~s(#{count}.comment-count[aria-label="Open comments"]),
             "2"
           )

    assert has_element?(view, "[data-desk-comments-panel]", "Second comment on excerpt.")

    # The other fields still offer Add comment.
    assert has_element?(view, ~s(#field-comments-title-button.comment-add))
  end

  test "FieldComments.control/1 renders Open comments and View comment(s) when href is given" do
    one =
      render_component(&FieldComments.control/1, %{
        name: "excerpt",
        title: "Excerpt",
        count: 1,
        href: "/desk/doc?inspect=comments"
      })

    assert attrs(one, "#field-comments-excerpt-button.comment-count", "aria-label") == [
             "Open comments"
           ]

    assert attrs(one, "#field-comments-excerpt-button.comment-count", "title") == ["View comment"]
    assert attrs(one, "#field-comments-excerpt-button.comment-count", "popovertarget") == []

    assert [patch_cmd] = attrs(one, "#field-comments-excerpt-button.comment-count", "phx-click")
    assert patch_cmd =~ "/desk/doc?inspect=comments"
    assert one =~ ">1</button>"

    two =
      render_component(&FieldComments.control/1, %{
        name: "excerpt",
        title: "Excerpt",
        count: 2,
        href: "/desk/doc?inspect=comments"
      })

    assert attrs(two, "#field-comments-excerpt-button.comment-count", "aria-label") == [
             "Open comments"
           ]

    assert attrs(two, "#field-comments-excerpt-button.comment-count", "title") == [
             "View comments"
           ]

    assert two =~ ">2</button>"

    no_href =
      render_component(&FieldComments.control/1, %{
        name: "excerpt",
        title: "Excerpt",
        count: 1,
        href: nil
      })

    assert attrs(no_href, "#field-comments-excerpt-button.comment-count", "popovertarget") == [
             "field-comment-composer"
           ]

    assert attrs(no_href, "#field-comments-excerpt-button.comment-count", "aria-label") == [
             "Add comment"
           ]

    assert attrs(no_href, "#field-comments-excerpt-button.comment-count", "title") == [
             "Add comment"
           ]

    assert attrs(no_href, "#field-comments-excerpt-button.comment-count", "phx-click") == []
    assert no_href =~ ">1</button>"
  end

  test "an empty text, a field the schema lacks, and another document's post write nothing", c do
    comment_schema!()
    view = desk(c)

    send_comment(view, "excerpt", "   \n ")
    send_comment(view, "nosuch", "Hello")

    other = String.replace(BarkparkWeb.EditorPost.marks(view)["_bp_doc"], c.id, c.id <> "-b")

    render_hook(view, "desk-comment-post", %{
      "_bp_doc" => other,
      "field" => "excerpt",
      "message" => "Hello"
    })

    assert comments(c) == []
    assert has_element?(view, "#field-comments-excerpt-button.comment-add")
  end

  test "a read seat cannot post when the comment schema only allows status changes", c do
    comment_schema!(%{"patchFields" => ["state"]})
    view = desk(c)

    hash = Barkpark.Auth.ApiToken.hash_token(c.raw)

    {:ok, _} =
      Barkpark.Auth.ApiToken
      |> Barkpark.Repo.get_by!(token_hash: hash)
      |> Ecto.Changeset.change(permissions: ["read"])
      |> Barkpark.Repo.update()

    BarkparkWeb.EditorPost.press(view, "desk-comment-post", %{
      "field" => "excerpt",
      "message" => "Hello"
    })

    assert_comment_warning(view, "You don't have access to do that.")
    assert comments(c) == []
  end

  test "a full workspace refuses a comment, as /v1 answers 402, and writes nothing", c do
    comment_schema!()
    view = desk(c)
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Barkpark.Tenancy.Quota.set_quota(ws, Barkpark.Tenancy.Quota.usage(ws.id))

    send_comment(view, "excerpt", "Hello")

    assert_comment_warning(
      view,
      "This workspace has reached its document quota. Delete documents or ask an admin to raise it."
    )

    assert comments(c) == []
    assert has_element?(view, "#field-comments-excerpt-button.comment-add")
  end

  defp assert_comment_warning(view, message) do
    refute has_element?(view, ~s(#dk-flash [data-kind="error"]))

    assert_push_event(view, "desk:field-toast", %{
      tone: "warning",
      target: "comments",
      title: ^message
    })
  end
end
