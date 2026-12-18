defmodule BarkparkWeb.Studio.FixedDocumentsMenuTest do
  @moduledoc """
  A type with `fixedDocuments` (`Barkpark.Content.FixedDocuments`): Barkpark
  refuses a new document of the type and the delete of a listed one. The
  Studio offers no Duplicate on the type and no Delete on a listed document,
  and a delete pressed anyway names the refusal instead of "Failed to delete".
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Content

  @dataset "production"
  @admin_token "fixed-documents-menu-admin"
  @type_name "fixedPage"

  defp admin_conn(conn) do
    {:ok, _} =
      Barkpark.Auth.create_token(
        @admin_token,
        "fixed documents menu admin",
        @dataset,
        ["read", "write", "admin"],
        Barkpark.TenancyFixtures.default_workspace_id!()
      )

    Plug.Test.init_test_session(conn, %{"api_token" => @admin_token})
  end

  defp schema!(extra) do
    {:ok, _} =
      Content.upsert_schema(
        Map.merge(
          %{
            "name" => @type_name,
            "title" => "Fixed page",
            "icon" => "document",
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

    # "about" is listed; "leftover" was there before the list was set.
    for {id, title} <- [{"about", "About us"}, {"leftover", "Old page"}] do
      {:ok, _} =
        Content.create_document(@type_name, %{"doc_id" => id, "title" => title}, @dataset)

      {:ok, _} = Content.publish_document(id, @type_name, @dataset)
    end

    schema!(%{"fixedDocuments" => ["about"]})

    {:ok, conn: admin_conn(conn)}
  end

  defp open(conn, id) do
    {:ok, view, html} = live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/#{id}"))
    {view, html}
  end

  test "listed fixed document offers no Delete or Duplicate", %{conn: conn} do
    {_view, html} = open(conn, "about")

    refute html =~ ~s(phx-click="delete-doc")
    refute html =~ ~s(phx-click="duplicate-doc")
    assert html =~ ~s(phx-click="show-history")
  end

  test "an unlisted document of the type keeps Delete, still without Duplicate", %{conn: conn} do
    {_view, html} = open(conn, "leftover")

    assert html =~ ~s(phx-click="delete-doc")
    refute html =~ ~s(phx-click="duplicate-doc")
  end

  test "a delete pressed on a listed document names the refusal", %{conn: conn} do
    {view, _html} = open(conn, "about")

    BarkparkWeb.EditorPost.press(view, "delete-doc")
    BarkparkWeb.EditorPost.press(view, "confirm-delete", %{"disconnect" => "true"})
    html = render(view)

    assert html =~ "“About us” is a fixed document of its type and cannot be deleted."
    refute html =~ "Failed to delete"
    assert {:ok, _} = Content.get_document("about", @type_name, @dataset)
  end
end
