defmodule BarkparkWeb.Studio.DeskFieldCommentsScopeTest do
  @moduledoc """
  Where a desk field comment belongs (`Desk.FieldComments`, issue #36123):
  on the document's published id, so a comment written on a draft is still
  the document's comment after the publish, and in the desk's workspace, so
  a comment stored elsewhere on the same dataset and id is never counted.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.DeskCommentsFixtures

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.TenancyFixtures

  @dataset "production"
  @panel ~s(aside.dk-inspector.comments[aria-label="Comments"])
  @header_button ~s(button.comments-btn[aria-label="Comments"])

  setup %{conn: conn}, do: {:ok, desk_setup(conn, "fcscope")}

  defp count(field), do: "#field-comments-#{field}-button.comment-count"
  defp add(field), do: "#field-comments-#{field}-button.comment-add"

  test "a comment written on a never-published draft is the document's after its publish", c do
    comment_schema!()
    id = c.id <> "-new"

    {:ok, _} =
      Content.create_document(c.type, %{"doc_id" => "drafts." <> id, "title" => "New"}, @dataset)

    url = String.replace_suffix(c.desk, c.id, id)
    view = desk(c, url)
    send_comment(view, "excerpt", "Before the publish.")
    assert_push_event(view, "desk:comment-posted", %{field: "excerpt"})

    # Stored against the published id, not the draft's.
    assert [stored] =
             Content.list_documents("studioComment", @dataset,
               perspective: :raw,
               filter_map: %{"documentType" => c.type, "fieldPath" => "excerpt"}
             )
             |> Enum.filter(&(&1.content["message"] == "Before the publish."))

    assert stored.content["documentId"] == id

    {:ok, _} = Content.publish_document(id, c.type, @dataset)
    assert {:error, _} = Content.get_document("drafts." <> id, c.type, @dataset)

    view = desk(c, url)
    assert has_element?(view, count("excerpt"), "1")
    view |> element(@header_button) |> render_click()
    assert_patch(view)
    assert has_element?(view, @panel, "Before the publish.")
  end

  # The same type and document id in a second, non-default workspace, and an
  # admin session there. A read that lost its workspace would fall back to the
  # default one, so the stray comments live there.
  defp second_workspace(c) do
    ws = TenancyFixtures.create_workspace!()
    project = TenancyFixtures.create_project!(ws)
    scope = [workspace_id: ws.id, project_id: project.id]
    f = fn name, t -> %{"name" => name, "title" => String.capitalize(name), "type" => t} end

    schema = %{
      "name" => c.type,
      "title" => "Comment #{c.type}",
      "visibility" => "public",
      "fields" => [f.("title", "string"), f.("excerpt", "text"), f.("flag", "boolean")]
    }

    {:ok, _} = Content.upsert_schema(schema, @dataset, scope)

    {:ok, _} =
      Content.create_document(c.type, %{"doc_id" => c.id, "title" => "B"}, @dataset, scope)

    raw = "desk-fcscope-b-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-fcscope-b", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(Phoenix.ConnTest.build_conn(), %{"api_token" => raw})
    desk = "/w/#{ws.slug}/p/#{project.slug}/d/#{@dataset}/studio/_desk/#{c.type};#{c.id}"
    %{c | conn: conn, desk: desk} |> Map.put(:scope, scope)
  end

  test "another workspace's comment on the same dataset and id is never counted or shown", c do
    b = second_workspace(c)
    comment_schema!()
    comment_schema!(b.scope)

    stored_comment!(c, "excerpt", "Elsewhere on excerpt")
    stored_comment!(c, "flag", "Elsewhere on flag")
    # CONTROL: the desk's own workspace is counted.
    stored_comment!(b, "flag", "Here on flag", scope: b.scope)

    view = desk(b)
    assert has_element?(view, count("flag"), "1")
    assert has_element?(view, add("excerpt"))
    refute has_element?(view, count("excerpt"))

    view |> element(@header_button) |> render_click()
    assert_patch(view)
    assert has_element?(view, @panel, "Here on flag")
    refute render(view) =~ "Elsewhere"
  end
end
