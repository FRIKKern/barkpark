defmodule BarkparkWeb.Studio.DeskArrayUntypedMemberTest do
  @moduledoc """
  An `arrayOf` whose `of` is a list of one member that names no type
  (`of: [%{"name" => "x"}]`) drew an empty list on the desk: no input, and
  the stored items hidden. It now draws them read-only, one chip each, as an
  untyped single `of` already did, and a save of another field keeps them.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @items [
    %{"_key" => "k1", "_type" => "x", "label" => "alpha"},
    %{"_key" => "k2", "_type" => "x", "label" => "beta"}
  ]

  # Schema writes refuse an untyped member, so the fields are written past the
  # changeset, as such a row already sits in a live database.
  defp stored_before_the_check(attrs) do
    {:ok, row} = Content.upsert_schema(Map.put(attrs, "fields", []), @dataset)
    {:ok, _} = row |> Ecto.Changeset.change(fields: attrs["fields"]) |> Barkpark.Repo.update()
  end

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "untyped_member_#{n}"

    stored_before_the_check(%{
      "name" => type,
      "title" => "Untyped member",
      "visibility" => "public",
      "fields" => [
        %{"name" => "title", "title" => "Title", "type" => "string"},
        %{"name" => "notes", "title" => "Notes", "type" => "string"},
        %{
          "name" => "things",
          "title" => "Things",
          "type" => "arrayOf",
          "of" => [%{"name" => "x"}]
        }
      ]
    })

    id = "untyped-member-#{n}"

    {:ok, _} =
      Content.create_document(
        type,
        %{"doc_id" => id, "title" => "Here", "content" => %{"notes" => "n", "things" => @items}},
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

  @field ~s(#editor-form [data-field-name="things"])

  test "one untyped member draws stored items as read-only chips", c do
    view = open(c)

    assert has_element?(view, @field <> "[data-array-kind=read-only]")
    assert has_element?(view, @field <> " .bp-array-read-only-items .tag", "alpha")
    assert has_element?(view, @field <> " .bp-array-read-only-items .tag", "beta")
    refute has_element?(view, @field <> " input:not([type=hidden])")
    refute has_element?(view, @field <> " button")
  end

  test "a save of another field keeps the stored items", c do
    view = open(c)

    view
    |> element("#editor-form")
    |> render_change(%{"_target" => ["doc", "notes"], "doc" => %{"notes" => "n2"}})

    assert eventually(fn -> stored(c)["notes"] == "n2" end)
    assert stored(c)["things"] == @items
  end
end
