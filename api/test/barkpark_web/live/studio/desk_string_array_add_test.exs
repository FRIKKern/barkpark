defmodule BarkparkWeb.Studio.DeskStringArrayAddTest do
  @moduledoc """
  Add item on a string array (`of: {type: string}`) stores an empty string,
  as the TanStack Studio does. Before, the new row was stored as nil, and the
  nil stayed after the form was posted.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "dsa_#{n}"
    id = "dsa-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "DSA #{type}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "tags",
              "title" => "Tags",
              "type" => "arrayOf",
              "of" => %{"type" => "string"}
            }
          ]
        },
        @dataset
      )

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => id, "title" => "Here", "content" => %{"tags" => ["a"]}},
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "dsa-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "dsa", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok, conn: conn, root: root, type: type, id: id}
  end

  defp tags(c) do
    {doc, _draft?, _published?} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    (doc.content || %{})["tags"]
  end

  test "add item on a string array stores an empty string", c do
    {:ok, view, _html} = live(c.conn, "#{c.root}/#{c.type}/#{c.id}")

    BarkparkWeb.EditorPost.press_on(
      view,
      element(view, ~s(#editor-form button.bp-array-btn-add[phx-value-field="tags"]))
    )

    assert tags(c) == ["a", ""]

    # The form is posted without typing in the new row.
    view
    |> element("#editor-form")
    |> render_change(%{
      "_target" => ["doc", "title"],
      "doc" => %{"title" => "Here", "tags" => %{"0" => "a", "1" => ""}}
    })

    assert tags(c) == ["a", ""]
    refute nil in tags(c)
  end
end
