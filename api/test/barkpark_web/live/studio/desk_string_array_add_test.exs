defmodule BarkparkWeb.Studio.DeskStringArrayAddTest do
  @moduledoc """
  Plain Add item on an array of strings (`of: {type: string}`) adds an empty
  string, as the TanStack Studio does, never nil; and a post of the form
  that leaves the new row untyped keeps the empty string.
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
    type = "sadd_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Add #{type}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "notes", "title" => "Notes", "type" => "string"},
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

    id = "sadd-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => id, "title" => "Add", "tags" => ["one", "two"]},
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-sadd-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-sadd", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok, conn: conn, type: type, id: id, desk: "#{root}/_desk/#{type};#{id}"}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc.content || %{}
  end

  test "add item on a string array stores an empty string", c do
    {:ok, view, _html} = live(c.conn, c.desk)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, @form) end)

    EditorPost.press_on(
      view,
      element(view, ~s(#{@form} [phx-value-action="add_row"][phx-value-field="tags"]))
    )

    assert stored(c)["tags"] == ["one", "two", ""]

    # A post of the form, the new row left untyped.
    view
    |> form(@form, %{"doc" => %{"notes" => "typed"}})
    |> render_change(%{"_target" => ["doc", "notes"]})

    assert stored(c)["notes"] == "typed"
    assert stored(c)["tags"] == ["one", "two", ""]
  end
end
