defmodule BarkparkWeb.Studio.DeskListRowIdsTest do
  @moduledoc """
  A desk list row's DOM id is keyed by its document, not its place. With a
  place id, a re-sort makes LiveView patch the same element with another
  document's row, and the focused element names a different document.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @post "drid_post"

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
          {"drid-g", "Gamma", "1"},
          {"drid-a", "Alpha", "3"},
          {"drid-b", "Beta", "2"}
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
    {:ok, conn: conn, base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"}
  end

  defp sign_in(conn) do
    raw = "drid-token-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Auth.create_token(raw, "drid", @dataset, ["read", "write", "admin"], ws.id)
    Plug.Test.init_test_session(conn, %{"api_token" => raw})
  end

  # Each row's element id with its title, top to bottom.
  defp rows(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s([data-pane-index="1"] .dk-row[id]))
    |> Enum.map(fn row ->
      [id] = LazyHTML.attribute(row, "id")
      {id, row |> LazyHTML.query(".dk-row-title") |> LazyHTML.text() |> String.trim()}
    end)
  end

  # A pick re-reads the list in its own task: poll for the order itself.
  defp await_titles(view, want, tries \\ 50) do
    render_async(view, 5_000)
    got = view |> rows() |> Enum.map(&elem(&1, 1))

    if got == want or tries == 0,
      do: got,
      else: Process.sleep(50) && await_titles(view, want, tries - 1)
  end

  test "row id stays with its document after a re-sort", %{conn: conn, base: base} do
    {:ok, view, _html} = live(sign_in(conn), "#{base}/#{@post}")
    assert await_titles(view, ["Alpha", "Beta", "Gamma"]) == ["Alpha", "Beta", "Gamma"]

    before = rows(view)
    {alpha, "Alpha"} = Enum.at(before, 0)
    assert String.ends_with?(alpha, "-doc-drid-a"), "the row id names its document: #{alpha}"

    view
    |> element(~s([data-pane-index="1"] [role="menu"] [role="menuitemradio"]), "Sort by Created")
    |> render_click()

    assert await_titles(view, ["Beta", "Alpha", "Gamma"]) == ["Beta", "Alpha", "Gamma"]

    later = rows(view)
    assert {alpha, "Alpha"} == Enum.at(later, 1), "Alpha moved down and kept its id"
    assert Map.new(later) == Map.new(before), "every id still belongs to the same document"
  end
end
