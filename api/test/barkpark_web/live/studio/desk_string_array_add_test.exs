defmodule BarkparkWeb.Studio.DeskStringArrayAddTest do
  @moduledoc """
  Add item on a string array (`of: {type: string}`) stores an empty string,
  as the TanStack Studio does. It stored nil, and the nil stayed after the
  form was posted without typing in the new row.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "sadd_#{n}"
    id = "sadd-#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "String add #{n}",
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
    raw = "sadd-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "sadd", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok, conn: conn, root: root, type: type, id: id}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp stored_tags(c) do
    {doc, _draft?, _published?} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    (doc.content || %{})["tags"]
  end

  test "add item on a string array stores an empty string", c do
    {:ok, view, _html} = live(c.conn, "#{c.root}/_desk/#{c.type};#{c.id}")
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "[data-pane-editing] #editor-form") end)

    EditorPost.press_on(
      view,
      element(view, ~s(#editor-form button.bp-array-btn-add[phx-value-field="tags"]))
    )

    assert has_element?(view, ~s(#editor-form input[type="text"][name="doc[tags][1]"]))
    assert stored_tags(c) == ["a", ""]

    # The whole form, as the browser posts it on a title change: the new row
    # was never typed in, so it posts as "".
    EditorPost.change(view, %{
      "_target" => ["doc", "title"],
      "doc" => %{"title" => "Typed", "tags" => %{"0" => "a", "1" => ""}}
    })

    assert stored_tags(c) == ["a", ""]
  end
end
