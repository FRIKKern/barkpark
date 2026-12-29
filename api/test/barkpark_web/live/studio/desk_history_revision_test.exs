defmodule BarkparkWeb.Studio.DeskHistoryRevisionTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  alias Barkpark.Content

  @dataset "production"

  test "a revision has a way back to History, including after a reload", %{conn: conn} do
    conn = with_default_workspace_admin(conn, @dataset)
    type = "note_#{System.unique_integer([:positive])}"
    id = "orchard"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Notes",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {:ok, _} = Content.create_document(type, %{"doc_id" => id, "title" => "Spring"}, @dataset)
    {:ok, _} = Content.publish_document(id, type, @dataset)

    {:ok, _} =
      Content.upsert_document(
        type,
        %{"doc_id" => Content.draft_id(id), "title" => "Summer"},
        @dataset
      )

    rev =
      Enum.find(Content.list_revisions(id, type, @dataset, limit: 10), &(&1.action == "publish"))

    path = scoped_studio("/d/#{@dataset}/studio/_desk/#{type};#{id}")
    history = path <> ",changesInspectorTab=history,inspect=sanity%2Fstructure%2Fhistory"
    revision = history <> ",rev=#{rev.id}"
    row = ~s([data-desk-revision="#{rev.id}"])
    back = "button[data-desk-revision-back]"

    {:ok, view, _} = live(conn, history)
    render_async(view, 5_000)
    refute has_element?(view, back)
    render_click(element(view, row))
    assert_patch(view, revision)

    {:ok, reloaded, _} = live(conn, revision)

    for page <- [view, reloaded] do
      render_async(page, 5_000)

      assert has_element?(
               page,
               ~s([data-desk-revision-form] fieldset[disabled] input[value="Spring"])
             )

      assert has_element?(page, "[data-desk-revision-footer]", "Revision from")
      assert has_element?(page, back, "History")

      render_click(element(page, back))
      assert_patch(page, history)
      render_async(page, 5_000)
      assert has_element?(page, row)
      assert has_element?(page, ~s(#editor-form input[value="Summer"]))
      refute has_element?(page, back)
      refute has_element?(page, "[data-desk-revision-footer]")
    end
  end
end
