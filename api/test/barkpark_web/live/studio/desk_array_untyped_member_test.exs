defmodule BarkparkWeb.Studio.DeskArrayUntypedMemberTest do
  @moduledoc """
  An `arrayOf` whose `of` is a list of one member that names no type
  (`of: [{"name": "w"}]`) drew an empty list on the desk: no inputs, the
  stored items hidden. TanStack's `Fields.tsx` draws them read-only, one chip
  each, as the desk already does for a single untyped `of`
  (`untyped_array_of_test.exs`). A save of another field keeps the array.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"

  # Schema writes refuse a member with no type, so the fields are written
  # past the changeset, as such a row already sits in a live database.
  defp stored_before_the_check(attrs, dataset) do
    {:ok, row} = Content.upsert_schema(Map.put(attrs, "fields", []), dataset)
    {:ok, row} = row |> Ecto.Changeset.change(fields: attrs["fields"]) |> Barkpark.Repo.update()
    {:ok, row}
  end

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "untyped_member_#{n}"

    {:ok, _} =
      stored_before_the_check(
        %{
          "name" => type,
          "title" => "Untyped member",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "notes", "title" => "Notes", "type" => "string"},
            %{
              "name" => "words",
              "title" => "Words",
              "type" => "arrayOf",
              "of" => [%{"name" => "w"}]
            }
          ]
        },
        @dataset
      )

    id = "untyped-member-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{
          "doc_id" => id,
          "title" => "Untyped member",
          "content" => %{"notes" => "n", "words" => ["alpha", "beta"]}
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "untyped-member-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "untyped-member", @dataset, ~w(read write admin), ws_id)
    root = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     type: type,
     id: id,
     path: "#{root}/_desk/#{type};#{id}"}
  end

  defp open(c) do
    {:ok, view, _html} = live(c.conn, c.path)
    render_async(view, 5_000)
    assert eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp eventually(fun), do: Enum.any?(1..200, fn _ -> fun.() or (Process.sleep(10) && false) end)

  defp stored(c) do
    {doc, _, _} = Content.fetch_doc_with_draft(c.type, c.id, @dataset)
    doc.content
  end

  @words ~s(#editor-form [data-field-name="words"])

  test "one untyped member draws stored items as read-only chips", c do
    view = open(c)

    assert has_element?(view, @words <> ~s([data-array-kind="read-only"]))

    for item <- ~w(alpha beta) do
      assert has_element?(view, @words <> " .bp-array-read-only-items .tag", item)
    end

    refute has_element?(view, @words <> " input:not([type=hidden])")
    refute has_element?(view, @words <> " button")
  end

  test "a save of another field keeps the array as stored", c do
    view = open(c)

    view
    |> element("#editor-form")
    |> render_change(%{"_target" => ["doc", "notes"], "doc" => %{"notes" => "n2"}})

    assert eventually(fn -> stored(c)["notes"] == "n2" end)
    assert stored(c)["words"] == ["alpha", "beta"]
  end
end
