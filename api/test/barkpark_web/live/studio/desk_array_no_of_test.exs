defmodule BarkparkWeb.Studio.DeskArrayNoOfTest do
  @moduledoc """
  An `arrayOf` with no `of` drew editable string rows on the desk, as if it
  were an array of strings. What an item is cannot be told, so TanStack's
  `Fields.tsx` draws such an array read-only, one chip per item. The desk now
  does the same, posts nothing for it, and a save of another field keeps it.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "no_of_#{n}"

    # Schema writes refuse an `arrayOf` with no `of`; a row stored before
    # that check still has one, so the fields are written past the changeset.
    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      %{"name" => "notes", "title" => "Notes", "type" => "string"},
      %{"name" => "words", "title" => "Words", "type" => "arrayOf"}
    ]

    {:ok, row} =
      Content.upsert_schema(
        %{"name" => type, "title" => "No of", "visibility" => "public", "fields" => []},
        @dataset
      )

    {:ok, _} = row |> Ecto.Changeset.change(fields: fields) |> Barkpark.Repo.update()

    id = "no-of-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => "No of",
          "content" => %{"notes" => "n", "words" => ["a", "b"]}
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "no-of-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "no-of", @dataset, ~w(read write admin), ws_id)
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     type: type,
     id: id,
     path: "#{root}/_desk/#{type};#{id}"}
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc.content
  end

  @words ~s(#editor-form [data-field-name="words"])

  test "arrayOf with no of draws read-only chips", c do
    {:ok, view, _html} = live(c.conn, c.path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)

    assert has_element?(view, @words <> "[data-array-kind=read-only]")
    assert has_element?(view, @words <> " .tag", "a")
    assert has_element?(view, @words <> " .tag", "b")
    refute has_element?(view, @words <> " input")
    refute has_element?(view, @words <> " textarea")
    refute has_element?(view, @words <> " button")

    view
    |> element("#editor-form")
    |> render_change(%{"_target" => ["doc", "notes"], "doc" => %{"notes" => "n2"}})

    assert eventually(fn -> stored(c)["notes"] == "n2" end)
    assert stored(c)["words"] == ["a", "b"]
  end
end
