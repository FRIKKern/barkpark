defmodule BarkparkWeb.Studio.DeskStringArrayAddTest do
  @moduledoc """
  Add item on an array of strings stores an empty string, as the TanStack
  Studio does, not `nil`; and a post of the form without typing in the new
  row keeps it an empty string.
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

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Add #{type}",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{
              "name" => "highlights",
              "title" => "Highlights",
              "type" => "arrayOf",
              "ordered" => true,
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
        %{"doc_id" => id, "title" => "Add", "highlights" => ["Point one"]},
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-sadd-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-sadd", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: conn,
     type: type,
     id: id,
     desk: {"#{root}/_desk/#{type};#{id}", "[data-pane-editing] #editor-form"},
     studio: {"#{root}/#{type}/#{id}", "#editor-form"}}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    (doc.content || %{})["highlights"]
  end

  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: add item on a string array stores an empty string", c do
      {url, sel} = Map.fetch!(c, @surface)
      {:ok, view, _html} = live(c.conn, url)
      render_async(view, 5_000)
      assert eventually(fn -> has_element?(view, sel) end)

      EditorPost.press_on(
        view,
        element(view, ~s(#{sel} button[phx-value-action="add_row"][phx-value-field="highlights"]))
      )

      assert stored(c) == ["Point one", ""]

      # The form posted with nothing typed in the new row.
      view
      |> form(sel, %{"doc" => %{"title" => "Add"}})
      |> render_change(%{"_target" => ["doc", "title"]})

      assert stored(c) == ["Point one", ""]
      refute nil in stored(c)
    end
  end
end
