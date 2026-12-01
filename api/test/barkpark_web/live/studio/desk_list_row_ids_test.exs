defmodule BarkparkWeb.Studio.DeskListRowIdsTest do
  @moduledoc """
  A desk list row's DOM id names its document, not its place. With a place
  id, a re-sort made LiveView patch the focused row element with another
  document's row, so the focus named a different document.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @type_name "desk_row_ids_note"
  @list ~s(section.pane.list)

  setup do
    {:ok, _schema} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Row id notes",
          "visibility" => "public",
          "desk" => %{
            "orderings" => [%{"field" => "title", "direction" => "asc"}],
            "sortOrderings" => [
              %{
                "name" => "titleDesc",
                "title" => "Title, Z first",
                "by" => [%{"field" => "title", "direction" => "desc"}]
              }
            ]
          },
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    n = System.unique_integer([:positive])

    for title <- ["Apple", "Banana", "Cherry"] do
      {:ok, _doc} =
        Content.create_document(
          @type_name,
          %{
            "doc_id" => "dri-#{String.downcase(title)}-#{n}",
            "title" => title,
            "content" => %{}
          },
          @dataset
        )
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    {:ok, base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk", n: n}
  end

  defp admin(conn) do
    raw = "desk-row-ids-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Auth.create_token(raw, "desk-row-ids", @dataset, ~w(read write admin), ws.id)
    Plug.Test.init_test_session(conn, %{"api_token" => raw})
  end

  # Each row element's id with the title it draws, top to bottom.
  defp rows(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(@list <> ~s( [role="listitem"].dk-row))
    |> Enum.map(fn row ->
      [id] = LazyHTML.attribute(row, "id")
      title = row |> LazyHTML.query(".dk-row-title") |> LazyHTML.text() |> String.trim()
      {id, title}
    end)
  end

  test "row id stays with its document after a re-sort", %{conn: conn, base: base, n: n} do
    {:ok, view, _html} = live(admin(conn), "#{base}/#{@type_name}")
    render_async(view, 5_000)

    before = rows(view)
    assert Enum.map(before, &elem(&1, 1)) == ["Apple", "Banana", "Cherry"]
    {apple_id, "Apple"} = hd(before)
    assert String.ends_with?(apple_id, "-item-dri-apple-#{n}")

    view
    |> element(~s([data-pane-kind="list"] [role="menuitemradio"]), "Sort by Title, Z first")
    |> render_click()

    render_async(view, 5_000)

    after_sort = rows(view)
    assert Enum.map(after_sort, &elem(&1, 1)) == ["Cherry", "Banana", "Apple"]

    assert List.last(after_sort) == {apple_id, "Apple"},
           "the row id moved with its document, not stayed at the top place"

    assert Enum.sort(after_sort) == Enum.sort(before),
           "every document keeps the row id it had before the re-sort"
  end
end
