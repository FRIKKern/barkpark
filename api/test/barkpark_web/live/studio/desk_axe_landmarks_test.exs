defmodule BarkparkWeb.Studio.DeskAxeLandmarksTest do
  @moduledoc """
  #33641: two axe rules on /_desk, pinned without a browser.

    * `aria-valid-attr-value` on `#dk-tasks-btn`: every id the button names
      in an `aria-*` IDREF attribute is in the page.
    * `page-has-heading-one`: the page has exactly one `<h1>`, with no
      document open, with one open, with the Tasks sidebar open, and on Vision
      (which brings its own).
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @idrefs ~w(aria-controls aria-labelledby aria-describedby aria-owns aria-activedescendant aria-details aria-errormessage aria-flowto)

  setup %{conn: conn} do
    n = System.unique_integer([:positive])
    type = "axe_h1_#{n}"

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => type,
          "title" => "Axe h1 #{n}",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "desk-axe-" <> Ecto.UUID.generate()
    ws_id = Tenancy.get_default_workspace().id
    {:ok, _} = Auth.create_token(raw, "desk-axe", @dataset, ~w(read write admin), ws_id)

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk",
     type: type}
  end

  defp h1s(html), do: html |> LazyHTML.from_document() |> LazyHTML.query("h1") |> Enum.count()

  # `#dk-tasks-btn`'s `aria-controls`, nil when the attribute is absent.
  defp tasks_controls(html) do
    [btn] = html |> LazyHTML.from_document() |> LazyHTML.query("#dk-tasks-btn") |> Enum.to_list()

    case LazyHTML.attribute(btn, "aria-controls") do
      [] -> nil
      [value] -> value
    end
  end

  # The ids `#dk-tasks-btn` names that are not in the page.
  defp dangling_idrefs(html) do
    doc = LazyHTML.from_document(html)

    case Enum.to_list(LazyHTML.query(doc, "#dk-tasks-btn")) do
      [] ->
        :no_button

      [btn] ->
        for attr <- @idrefs,
            [value] <- [LazyHTML.attribute(btn, attr)],
            id <- String.split(value),
            Enum.empty?(LazyHTML.query_by_id(doc, id)),
            do: {attr, id}
    end
  end

  test "no document open: one h1, and the Tasks button names only ids in the page", c do
    html = c.conn |> get(c.base) |> html_response(200)
    assert h1s(html) == 1
    assert dangling_idrefs(html) == []

    {:ok, view, _} = live(c.conn, c.base)
    assert h1s(render(view)) == 1
    assert dangling_idrefs(render(view)) == []
    assert tasks_controls(render(view)) == nil

    view |> element("#dk-tasks-btn") |> render_click()
    assert has_element?(view, "aside#dk-tasks")
    assert h1s(render(view)) == 1
    assert dangling_idrefs(render(view)) == []
    assert tasks_controls(render(view)) == "dk-tasks"

    view |> element("#dk-tasks-btn") |> render_click()
    refute has_element?(view, "aside#dk-tasks")
    assert tasks_controls(render(view)) == nil
  end

  test "a revision that is not found: still one h1", c do
    id = "axe-h1-#{System.unique_integer([:positive])}"
    {:ok, _} = Content.create_document(c.type, %{"doc_id" => id, "title" => "Book"}, @dataset)

    {:ok, view, _} = live(c.conn, "#{c.base}/#{c.type};#{id},rev=abc123")
    render_async(view, 5_000)
    assert has_element?(view, "[data-pane-editing] [data-desk-revision-missing]")
    refute has_element?(view, "[data-pane-editing] #editor-form")
    assert h1s(render(view)) == 1
  end

  test "a document open: still one h1", c do
    id = "axe-h1-#{System.unique_integer([:positive])}"
    {:ok, _} = Content.create_document(c.type, %{"doc_id" => id, "title" => "Book"}, @dataset)

    {:ok, view, _} = live(c.conn, "#{c.base}/#{c.type};#{id}")
    render_async(view, 5_000)
    assert has_element?(view, "[data-pane-editing] #editor-form")
    assert h1s(render(view)) == 1
    assert dangling_idrefs(render(view)) == []
  end

  test "Vision: its own h1 is the only one", c do
    {:ok, view, _} = live(c.conn, c.base <> "/_tools/vision")
    assert has_element?(view, "h1", "Vision")
    assert h1s(render(view)) == 1
  end
end
