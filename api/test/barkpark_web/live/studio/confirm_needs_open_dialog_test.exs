defmodule BarkparkWeb.Studio.ConfirmNeedsOpenDialogTest do
  @moduledoc """
  A delete or unpublish confirm counts only while its dialog is open and
  the document is in the state the dialog showed (#26387).

  The confirm is a plain event: a stale page, a second tab or a replayed
  push can send it with no dialog open. `confirm-delete` then deleted the
  open document, and `confirm-unpublish` with `disconnect` rewrote every
  referrer of a document that was no longer published.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Content
  alias BarkparkWeb.EditorPost

  @dataset "production"
  @type_name "post"

  setup %{conn: conn} do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Post",
          "icon" => "file-text",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "rel", "title" => "Related", "type" => "reference", "refType" => "post"}
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.create_document(
        @type_name,
        %{"doc_id" => "cg-target", "title" => "Target", "content" => %{}},
        @dataset
      )

    {:ok, _} =
      Content.create_document(
        @type_name,
        %{"doc_id" => "cg-referrer", "title" => "Referrer", "content" => %{"rel" => "cg-target"}},
        @dataset
      )

    {:ok, _} = Content.publish_document("cg-referrer", @type_name, @dataset)

    {:ok, _} =
      Content.add_edge("cg-referrer", "cg-target", "references",
        dataset: @dataset,
        plugin_source: nil
      )

    {:ok, conn: conn}
  end

  defp open(conn),
    do: live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/cg-target"))

  defp referrer_rel do
    {:ok, doc} = Content.get_document("cg-referrer", @type_name, @dataset)
    doc.content["rel"]
  end

  test "confirm-delete without an open dialog deletes nothing", %{conn: conn} do
    {:ok, view, _html} = open(conn)

    _ = EditorPost.press(view, "confirm-delete", %{"disconnect" => "true"})

    assert {:ok, _} = Content.get_document("drafts.cg-target", @type_name, @dataset)
    assert referrer_rel() == "cg-target"
  end

  test "confirm-unpublish with disconnect on an unpublished document rewrites no referrer",
       %{conn: conn} do
    {:ok, view, _html} = open(conn)

    _ = EditorPost.press(view, "confirm-unpublish", %{"disconnect" => "true"})

    assert referrer_rel() == "cg-target"
  end

  test "confirm-unpublish after the document was unpublished elsewhere rewrites no referrer",
       %{conn: conn} do
    {:ok, _} = Content.publish_document("cg-target", @type_name, @dataset)

    {:ok, _} =
      Content.add_edge("cg-referrer", "cg-target", "references",
        dataset: @dataset,
        plugin_source: nil
      )

    {:ok, view, _html} = open(conn)

    html = EditorPost.press(view, "unpublish", %{})
    assert html =~ ~s(data-test-id="unpublish-guard-modal")

    {:ok, _} = Content.unpublish_document("cg-target", @type_name, @dataset, force: true)

    _ = EditorPost.press(view, "confirm-unpublish", %{"disconnect" => "true"})

    assert referrer_rel() == "cg-target"
  end
end
