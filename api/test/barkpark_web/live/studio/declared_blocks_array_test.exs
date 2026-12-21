defmodule BarkparkWeb.Studio.DeclaredBlocksArrayTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, TenancyFixtures}
  alias BarkparkWeb.EditorPost

  @dataset "production"
  @rows [%{"_key" => "a", "label" => "One"}, %{"_key" => "b", "label" => "Two"}]

  setup do
    n = System.unique_integer([:positive])
    type = "builder_#{n}"
    id = "builder-#{n}"

    {:ok, schema} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Builder",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "type" => "string"},
            %{
              "name" => "blocks",
              "type" => "arrayOf",
              "ordered" => true,
              "of" => %{
                "type" => "composite",
                "fields" => [%{"name" => "label", "type" => "string"}]
              }
            }
          ]
        },
        @dataset
      )

    {:ok, doc} =
      Content.create_document(
        type,
        %{"doc_id" => id, "title" => "Builder"},
        @dataset
      )

    {:ok, draft, _} =
      Content.upsert_draft(doc, type, schema, %{"blocks" => @rows}, @dataset)

    %{type: type, id: id, doc: draft, schema: schema}
  end

  test "a title save leaves the rows without generated ids", c do
    assert c.doc.content["blocks"] == @rows

    {:ok, saved, _} =
      Content.upsert_draft(c.doc, c.type, c.schema, %{"title" => "Renamed"}, @dataset)

    assert saved.title == "Renamed"
    assert saved.content["blocks"] == @rows
    refute Map.has_key?(saved.content, "body")
    refute Map.has_key?(saved.content, "preview")
  end

  test "a move and a subsequent text edit persist by row key", c do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    token = Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(token, "builder", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(c.conn, %{"api_token" => token})
    path = "/w/#{ws.slug}/p/#{project.slug}/d/#{@dataset}/studio/_desk/#{c.type};#{c.id}"
    {:ok, view, _} = live(conn, path)
    render_async(view, 5_000)

    EditorPost.press(view, "array_op", %{
      "action" => "move_row",
      "field" => "blocks",
      "path" => "doc[blocks]",
      "index" => "0",
      "to" => "1"
    })

    assert stored(c) == Enum.reverse(@rows)

    view
    |> form("#editor-form")
    |> render_change(%{"doc[blocks][0].label" => "Edited", "_target" => ["doc[blocks][0].label"]})

    assert stored(c) == [%{"_key" => "b", "label" => "Edited"}, hd(@rows)]
  end

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc.content["blocks"]
  end
end
