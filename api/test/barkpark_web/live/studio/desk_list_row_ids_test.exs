defmodule BarkparkWeb.Studio.DeskListRowIdsTest do
  @moduledoc """
  A desk list row's DOM id is keyed by its document, not by its place. With a
  place-keyed id, a re-sort makes LiveView patch the same element with another
  document's row, so an element that held focus (or that the search box's
  `aria-activedescendant` names) now names a different document.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @post "dri_post"

  setup %{conn: conn} do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @post,
          "title" => "Row id posts",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "rating", "title" => "Rating", "type" => "string"}
          ],
          "desk" => %{
            "orderings" => [
              %{
                "name" => "ratingDesc",
                "title" => "Rating, highest",
                "field" => "rating",
                "direction" => "desc"
              }
            ]
          }
        },
        @dataset
      )

    # Created in this order; the declared order (rating, highest) is another.
    for {id, title, rating} <- [
          {"dri-g", "Gamma", "1"},
          {"dri-a", "Alpha", "3"},
          {"dri-b", "Beta", "2"}
        ] do
      {:ok, _} =
        Content.create_document(
          @post,
          %{"doc_id" => id, "title" => title, "content" => %{"rating" => rating}},
          @dataset
        )

      Process.sleep(5)
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"
    {:ok, conn: sign_in(conn), base: base}
  end

  defp sign_in(conn) do
    raw = "dri-token-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Auth.create_token(raw, "dri", @dataset, ["read", "write", "admin"], ws.id)
    Plug.Test.init_test_session(conn, %{"api_token" => raw})
  end

  # The list's rows, top to bottom, as {row element id, row title}.
  defp rows(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s([data-pane-index="1"] .dk-row))
    |> Enum.map(fn row ->
      [id] = LazyHTML.attribute(row, "id")
      {id, row |> LazyHTML.query(".dk-row-title") |> LazyHTML.text() |> String.trim()}
    end)
  end

  defp titles(view), do: view |> rows() |> Enum.map(&elem(&1, 1))

  # A pick re-reads the list in its own task: poll for the order itself.
  defp await_titles(view, want) do
    Enum.any?(1..100, fn _ ->
      render_async(view, 5_000)
      titles(view) == want or (Process.sleep(50) && false)
    end)

    titles(view)
  end

  test "row id stays with its document after a re-sort", %{conn: conn, base: base} do
    {:ok, view, _html} = live(conn, "#{base}/#{@post}")
    assert await_titles(view, ["Alpha", "Beta", "Gamma"]) == ["Alpha", "Beta", "Gamma"]

    before = rows(view)
    {alpha, "Alpha"} = hd(before)
    assert String.ends_with?(alpha, "-item-dri-a"), "the row id names its document: #{alpha}"

    view
    |> element(~s([data-pane-index="1"] [role="menu"] [role="menuitemradio"]), "Sort by Created")
    |> render_click()

    assert await_titles(view, ["Beta", "Alpha", "Gamma"]) == ["Beta", "Alpha", "Gamma"]

    after_sort = rows(view)
    assert Map.new(after_sort) == Map.new(before), "every row id follows its document"
    assert {alpha, "Alpha"} in after_sort
    refute hd(after_sort) == {alpha, "Alpha"}
  end
end
