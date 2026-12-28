defmodule BarkparkWeb.Studio.StudioClassicSelectOptionsTest do
  @moduledoc """
  Classic keeps showing a choice whose title is a list of text, such as
  `["News"]`. Without it, an edit of the title alone loses a stored number.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Content

  @dataset "production"
  @type_name "classic_choices"
  @doc_id "classic-choices-1"

  setup %{conn: conn}, do: {:ok, conn: with_default_workspace_admin(conn, @dataset)}

  test "an edit of the title keeps a stored number", %{conn: conn} do
    field = %{
      "name" => "category",
      "type" => "select",
      "options" => [%{"value" => 7, "title" => ["Seven"]}, 8]
    }

    view = open(conn, field, 7)
    edit_title(view)

    assert stored().title == "Updated title"
    assert stored().content["category"] === 7

    assert has_element?(
             view,
             ~s(select[name="doc[category]"] option[value="7"][selected]),
             "Seven"
           )
  end

  # An old bug stored one string for a checkbox list in an object. It is drawn
  # as one tick, also when the list's only choice has such a title.
  test "a list in an object that holds an old string opens and is kept", %{conn: conn} do
    field = %{
      "name" => "details",
      "type" => "composite",
      "fields" => [
        %{
          "name" => "topics",
          "type" => "arrayOf",
          "of" => %{
            "type" => "select",
            "options" => [%{"value" => "news", "title" => ["News"]}]
          }
        }
      ]
    }

    view = open(conn, field, %{"topics" => "news"})

    assert has_element?(
             view,
             ~s(#editor-form input[type="checkbox"][name^="doc[details"][value="news"][checked])
           )

    edit_title(view)
    assert stored().title == "Updated title"
    assert stored().content["details"] == %{"topics" => "news"}
  end

  defp open(conn, field, value) do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Classic choices",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "type" => "string"}, field]
        },
        @dataset
      )

    {:ok, _} =
      Content.create_document(
        @type_name,
        %{"doc_id" => @doc_id, "title" => "Reading", "content" => %{field["name"] => value}},
        @dataset
      )

    {:ok, view, _} =
      live(conn, scoped_studio("/d/#{@dataset}/studio/#{@type_name}/#{@doc_id}"))

    view
  end

  # Posts the drawn form as it stands, with only the title changed.
  defp edit_title(view) do
    view
    |> form("#editor-form", %{"doc" => %{"title" => "Updated title"}})
    |> render_change(%{"_target" => ["doc", "title"]})
  end

  defp stored do
    {doc, _, _} = Content.fetch_doc_with_draft(@type_name, @doc_id, @dataset)
    doc
  end
end
