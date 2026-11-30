defmodule BarkparkWeb.Studio.FixedDocumentsMenuTest do
  @moduledoc """
  A type with fixed documents (`Content.FixedDocuments`) refuses a new
  document and the delete of a listed one with 409 `fixed_document`. The
  Studio offers no Duplicate on such a type and no Delete on a listed
  document; a delete the server refuses names the reason.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Content

  @dataset "production"
  @type_name "sidePage"
  @refused "This is a fixed document of its type, so it cannot be deleted."

  defp schema!(extra) do
    {:ok, _} =
      Content.upsert_schema(
        Map.merge(
          %{
            "name" => @type_name,
            "title" => "Side page",
            "visibility" => "public",
            "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
          },
          extra
        ),
        @dataset
      )
  end

  setup %{conn: conn} do
    schema!(%{})

    # "loose" is left over from before the list was set: it may still be deleted.
    for {id, title} <- [{"side-a", "Side A"}, {"loose", "Loose"}] do
      {:ok, _} =
        Content.create_document(@type_name, %{"doc_id" => id, "title" => title}, @dataset)
    end

    schema!(%{"fixedDocuments" => ["side-a"]})
    {:ok, conn: conn}
  end

  test "listed fixed document offers no Delete or Duplicate", %{conn: conn} do
    {:ok, _view, html} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/side-a"))

    refute html =~ ~s(phx-click="delete-doc")
    refute html =~ ~s(phx-click="duplicate-doc")
    assert html =~ ~s(phx-click="show-history")
  end

  test "an unlisted document of a fixed type offers Delete, never Duplicate", %{conn: conn} do
    {:ok, _view, html} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/loose"))

    assert html =~ ~s(phx-click="delete-doc")
    refute html =~ ~s(phx-click="duplicate-doc")
  end

  test "a forced delete of a listed document names the fixed-document refusal", %{conn: conn} do
    {:ok, view, _html} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/side-a"))

    _ = BarkparkWeb.EditorPost.press(view, "delete-doc", %{})
    html = BarkparkWeb.EditorPost.press(view, "confirm-delete", %{})

    assert html =~ @refused
    refute html =~ "Failed to delete"
    assert {:ok, _} = Content.get_document("side-a", @type_name, @dataset)
  end
end
