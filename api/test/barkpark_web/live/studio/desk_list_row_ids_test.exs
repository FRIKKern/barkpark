defmodule BarkparkWeb.Studio.DeskListRowIdsTest do
  @moduledoc """
  A desk list row's DOM id is keyed by its document, not by its place. With
  a positional id, a re-sort after focus is placed patches the focused row
  element with another document's row, and the focus names the wrong one.
  """
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Content.Document
  alias Barkpark.Repo
  alias Barkpark.Tenancy

  @dataset "production"
  @type_name "desk_rowid_note"
  @list ~s([data-pane-index="1"] .dk-row)

  setup %{conn: conn} do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Row id notes",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    n = System.unique_integer([:positive])
    now = DateTime.utc_now()

    # Last edited first (the default) is Gamma, Beta, Alpha; by title it is
    # the other way round. Inside the test's transaction every write shares
    # one timestamp, so the edits are dated by hand.
    for {title, age} <- [{"Alpha", 3}, {"Beta", 2}, {"Gamma", 1}] do
      {:ok, _} =
        Content.create_document(
          @type_name,
          %{"doc_id" => "dlr-#{String.downcase(title)}-#{n}", "title" => title},
          @dataset
        )

      {_, _} =
        Repo.update_all(
          from(d in Document, where: d.type == ^@type_name and d.title == ^title),
          set: [updated_at: DateTime.add(now, -age * 60, :second)]
        )
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    raw = "desk-rowid-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-rowid", @dataset, ~w(read write admin), ws_id)

    {:ok, conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}), base: base}
  end

  # Each row, top to bottom, as {its id, its title}.
  defp rows(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(@list)
    |> Enum.map(fn row ->
      [id] = LazyHTML.attribute(row, "id")
      title = row |> LazyHTML.query(".dk-row-title") |> LazyHTML.text() |> String.trim()
      {id, title}
    end)
  end

  defp await_titles(view, want, tries \\ 50) do
    render_async(view, 5_000)
    got = view |> rows() |> Enum.map(&elem(&1, 1))

    if got == want or tries == 0,
      do: got,
      else: Process.sleep(50) && await_titles(view, want, tries - 1)
  end

  test "row id stays with its document after a re-sort", %{conn: conn, base: base} do
    {:ok, view, _html} = live(conn, "#{base}/#{@type_name}")
    assert await_titles(view, ["Gamma", "Beta", "Alpha"]) == ["Gamma", "Beta", "Alpha"]

    before = rows(view)
    {gamma_id, "Gamma"} = hd(before)
    assert before |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> length() == 3

    # The menu's pick, for a sort the type offers: its title, A to Z.
    view
    |> element(~s([data-pane-index="1"] [role="menu"] [role="menuitemradio"]), "Sort by Created")
    |> render_click(%{"sort" => "title:asc"})

    assert await_titles(view, ["Alpha", "Beta", "Gamma"]) == ["Alpha", "Beta", "Gamma"]

    after_sort = rows(view)
    assert Enum.sort(after_sort) == Enum.sort(before), "each id still names its own document"
    assert List.last(after_sort) == {gamma_id, "Gamma"}
  end
end
