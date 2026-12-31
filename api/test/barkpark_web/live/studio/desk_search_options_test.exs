defmodule BarkparkWeb.Studio.DeskSearchOptionsTest do
  @moduledoc """
  The desk's search box is a combobox over its hits, as the TanStack Studio's
  (keyboard.spec.ts J19): the focus stays in the box, the hits are options in
  a listbox, the first is lit as they come (`aria-activedescendant`).
  ArrowDown and ArrowUp move the light in the browser with nothing sent
  (`bp-desk.js`, `__desk_search_light.test.mjs`). Enter identifies the hit
  by its type, document id and the query that produced the list.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @type_name "dso_note"
  @input "#desk-search-input"

  setup %{conn: conn} do
    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Option notes",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    for {id, title} <- [{"dso-a", "Optic one"}, {"dso-b", "Optic two"}, {"dso-c", "Optic three"}] do
      {:ok, _} =
        Content.create_document(@type_name, %{"doc_id" => id, "title" => title}, @dataset)
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "dso-token-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "dso", @dataset, ~w(read write admin), ws_id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"}
  end

  defp searched(conn, base, q) do
    {:ok, view, _html} = live(conn, base)
    render_async(view, 5_000)
    view |> form("#desk-search-form") |> render_change(%{"value" => q})
    view
  end

  defp attr(view, selector, name) do
    view
    |> element(selector)
    |> render()
    |> then(&Regex.run(~r/^<[^>]*\s#{name}="([^"]*)"/, &1))
    |> then(&(&1 && List.last(&1)))
  end

  defp lit(view), do: attr(view, @input, "aria-activedescendant")

  defp options(view) do
    view
    |> element(~s(#desk-search-hits [role="listbox"]))
    |> render()
    |> then(&Regex.scan(~r/<a[^>]*role="option"[^>]*>/, &1))
    |> Enum.map(fn [tag] ->
      {Regex.run(~r/id="([^"]+)"/, tag) |> List.last(),
       Regex.run(~r/aria-selected="([^"]+)"/, tag) |> List.last()}
    end)
  end

  test "the box is a combobox, its hits options in a listbox, the first lit", %{
    conn: conn,
    base: base
  } do
    view = searched(conn, base, "optic")

    assert attr(view, @input, "role") == "combobox"
    assert attr(view, @input, "aria-expanded") == "true"
    listbox = attr(view, ~s(#desk-search-hits [role="listbox"]), "id")
    assert attr(view, @input, "aria-controls") == listbox

    assert [{first, "true"}, {_, "false"}, {_, "false"}] = options(view)
    assert lit(view) == first
  end

  test "the keys stay in the browser: the box sends no key event, the form carries the document",
       %{conn: conn, base: base} do
    view = searched(conn, base, "optic")

    assert attr(view, @input, "phx-keydown") == nil

    for name <- ~w(shown hit_type hit_id) do
      assert has_element?(view, ~s(#desk-search-form input[type="hidden"][name="#{name}"]))
    end

    refute has_element?(view, ~s(#desk-search-form [name="lit"]))
  end

  defp selection(view, option) do
    %{
      "shown" => attr(view, "#desk-search-options", "data-query"),
      "hit_type" => attr(view, "#" <> option, "data-hit-type"),
      "hit_id" => attr(view, "#" <> option, "data-hit-doc")
    }
  end

  defp stays_open(%{proxy: {ref, topic, _}} = view) do
    refute_receive {^ref, {:patch, ^topic, _}}, 100
    refute_push_event(view, "bp:focus-new-doc", %{})
    assert has_element?(view, "#dk-search-dialog #desk-search-input")
  end

  test "Enter opens the lit hit", %{conn: conn, base: base} do
    view = searched(conn, base, "optic")
    [_, {second, _}, _] = options(view)
    href = attr(view, "#" <> second, "href")

    # The browser moved the light down one: the form says so.
    params = Map.merge(selection(view, second), %{"value" => "optic", "lit" => "1"})
    view |> form("#desk-search-form") |> render_submit(params)
    assert_patch(view, href)
    # Its first field takes the focus once its editor is drawn (`bp-desk.js`).
    assert_push_event(view, "bp:focus-new-doc", %{id: "dso-" <> _})
  end

  test "an empty box is no combobox list: nothing expanded, nothing lit", %{
    conn: conn,
    base: base
  } do
    {:ok, view, _html} = live(conn, base)
    render_async(view, 5_000)
    assert attr(view, @input, "aria-expanded") == "false"
    assert lit(view) == nil
  end

  test "an invalid index cannot override a valid selection of the first hit", %{
    conn: conn,
    base: base
  } do
    view = searched(conn, base, "optic")
    first = attr(view, "#" <> lit(view), "href")

    params = Map.merge(selection(view, lit(view)), %{"value" => "optic", "lit" => "9"})
    view |> form("#desk-search-form") |> render_submit(params)
    assert_patch(view, first)
  end

  test "neither a legacy index nor a missing or mismatched identity opens a hit", %{
    conn: conn,
    base: base
  } do
    view = searched(conn, base, "optic")
    selected = selection(view, lit(view))

    for params <- [
          %{"lit" => "1"},
          %{"lit" => "9"},
          %{selected | "hit_id" => "gone"},
          %{selected | "hit_type" => "other"},
          %{selected | "shown" => "old"}
        ] do
      render_submit(view, "desk-search-open", Map.put(params, "value", "optic"))
      stays_open(view)
    end
  end

  test "a reordered list opens the same document even when its row changes", %{
    conn: conn,
    base: base
  } do
    view = searched(conn, base, "optic")
    [_, {second, _}, _] = options(view)
    selected = selection(view, second)
    href = attr(view, "#" <> second, "href")

    add_notes(["Optic aaa"])

    view |> form("#desk-search-form") |> render_change(%{"value" => "optic"})
    refute selection(view, second) == selected
    params = Map.merge(selected, %{"value" => "optic", "lit" => "1"})
    render_submit(view, "desk-search-open", params)
    assert_patch(view, href)
  end

  defp add_notes(titles) do
    for title <- titles do
      id = title |> String.downcase() |> String.replace(" ", "-")

      {:ok, _} =
        Content.create_document(@type_name, %{"doc_id" => id, "title" => title}, @dataset)
    end
  end

  for timing <- [:before_debounce, :before_patch] do
    test "Enter on Solur #{timing} cannot open Solstol", %{conn: conn, base: base} do
      add_notes(["Sol", "Solur"])

      view = searched(conn, base, "sol")
      selected = selection(view, "desk-search-hit-1")
      assert selected == %{"shown" => "sol", "hit_type" => @type_name, "hit_id" => "solur"}

      add_notes(["Solseng", "Solstol"])

      if unquote(timing) == :before_patch do
        view |> form("#desk-search-form") |> render_change(%{"value" => "sols"})
      end

      params = Map.merge(selected, %{"value" => "sols", "lit" => "1"})
      render_submit(view, "desk-search-open", params)
      stays_open(view)
      assert has_element?(view, "#desk-search-hit-0", "Solseng")
      assert has_element?(view, "#desk-search-hit-1", "Solstol")

      current = selection(view, "desk-search-hit-1")
      href = attr(view, "#desk-search-hit-1", "href")
      render_submit(view, "desk-search-open", Map.put(current, "value", "sols"))
      assert_patch(view, href)
      assert_push_event(view, "bp:focus-new-doc", %{id: "solstol", search: true})
    end
  end
end
