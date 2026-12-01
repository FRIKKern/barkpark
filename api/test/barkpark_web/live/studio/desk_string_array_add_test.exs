defmodule BarkparkWeb.Studio.DeskStringArrayAddTest do
  @moduledoc """
  Add item on an array of strings stores an empty string, as the TanStack
  Studio does. Before, the new row was `nil`, and it stayed `nil` after the
  form was posted with nothing typed in it.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy
  alias BarkparkWeb.EditorPost

  @dataset "production"
  @form "[data-pane-editing] #editor-form"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "strarr_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Strings #{type}",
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

    id = "strarr-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => id, "title" => "Here", "content" => %{"tags" => ["a"]}},
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "strarr-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "strarr", @dataset, ~w(read write admin), ws_id)
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     type: type,
     id: id,
     desk: "#{root}/_desk/#{type};#{id}"}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp tags(c) do
    {doc, _draft?, _published?} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    (doc.content || %{})["tags"]
  end

  test "add item on a string array stores an empty string", c do
    {:ok, view, _html} = live(c.conn, c.desk)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, @form) end)

    EditorPost.press_on(
      view,
      element(view, ~s(#{@form} button.bp-array-btn-add[phx-value-field="tags"]))
    )

    assert tags(c) == ["a", ""]
    assert has_element?(view, ~s(#{@form} input[type="text"][name="doc[tags][1]"]))

    # The form posted as the page sends it, with nothing typed in the new row.
    view
    |> form(@form)
    |> render_change(%{"_target" => ["doc", "tags", "1"]})

    assert tags(c) == ["a", ""]
  end
end
