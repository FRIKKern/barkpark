defmodule BarkparkWeb.Studio.DeskOpenToEditorTest do
  @moduledoc """
  A click on a document row shows one look from the frame `bp-desk.js`
  draws at the click until the editor lands (task-32a5956065c81200).

  The click's own patch draws the pane on hold for the editor, and the
  editor follows a message later (`{:desk_edit, _}`): the reply, and so the
  URL the browser pushes, does not wait for the load (Back and a rejoin act
  on the new URL). The held pane draws what the frame draws: the row's title
  and the frame head's controls (`Desk.FrameHead`) over the type's form in
  bones (`Desk.DocFrame`), and never a read-only copy of the form, not even
  for a hovered row whose read the page already holds.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content

  @dataset "production"
  @type_name "desk_open_note"

  setup %{conn: conn} do
    {:ok, _schema} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Desk open notes",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "summary", "title" => "Summary", "type" => "string"}
          ]
        },
        @dataset
      )

    n = System.unique_integer([:positive])

    for {id, title} <- [{"don-a-#{n}", "Alpha note"}, {"don-b-#{n}", "Beta note"}] do
      {:ok, _doc} =
        Content.create_document(
          @type_name,
          %{"doc_id" => id, "title" => title, "content" => %{"summary" => "About " <> title}},
          @dataset
        )
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    raw = "desk-open-token-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-open", @dataset, ["read", "write", "admin"], ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, a: "don-a-#{n}", b: "don-b-#{n}"}
  end

  # The HTML the click's own patch drew, before any later message.
  defp click_row(view, href),
    do:
      view
      |> element(~s([data-pane-index="1"] a[data-desk-row][href="#{href}"]))
      |> render_click()

  # The title `bp-desk.js`'s frame gives the pane the row opens.
  defp desk_title(view, href) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s([data-pane-index="1"] a[data-desk-row][href="#{href}"]))
    |> LazyHTML.attribute("data-desk-title")
    |> hd()
  end

  defp doc_pane(html) do
    html
    |> LazyHTML.from_fragment()
    |> LazyHTML.query(~s(#desk-panes > [data-pane-index="2"]))
  end

  # What the frame `bp-desk.js` draws at the click holds: the title, then
  # the frame head's controls, by class.
  # (A template's content is not in the tree LazyHTML queries: its HTML is
  # read again on its own.)
  defp frame_head(html) do
    template =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("template#desk-frame-head")
      |> LazyHTML.to_html()

    ~r{\A<template[^>]*>(.*)</template>\z}s
    |> Regex.run(template, capture: :all_but_first)
    |> case do
      [inner] -> inner |> String.trim() |> LazyHTML.from_fragment() |> Enum.to_list()
      nil -> []
    end
    |> Enum.flat_map(&LazyHTML.attribute(&1, "class"))
  end

  # The template's focus button's icon, as HTML.
  defp frame_icon(html) do
    [_, inner] =
      Regex.run(~r{<template id="desk-frame-head">\s*<button[^>]*>(.*?)</button>}s, html)

    inner |> LazyHTML.from_fragment() |> LazyHTML.to_html()
  end

  defp header(pane) do
    pane
    |> LazyHTML.query(".pane-header > *")
    |> Enum.map(&(LazyHTML.attribute(&1, "class") |> hd()))
  end

  defp held_like_the_frame(pane, html, title) do
    refute LazyHTML.query(pane, "[data-desk-read-only]") |> Enum.any?(),
           "no read-only copy of the form"

    assert LazyHTML.attribute(pane, "data-pane-editing") == [],
           "the click's patch does not wait for the editor's load"

    assert pane
           |> LazyHTML.query(".dk-docframe .editor-field-label")
           |> Enum.map(&String.trim(LazyHTML.text(&1))) ==
             ["Title", "Summary"],
           "the frame's form: the type's labels (`Desk.DocFrame`)"

    assert LazyHTML.text(LazyHTML.query(pane, ".pane-header-title")) |> String.trim() == title,
           "the title the frame takes from the row (`data-desk-title`)"

    assert header(pane) == ["pane-header-title" | frame_head(html)],
           "the frame head's controls, and nothing else"

    held_icon = pane |> LazyHTML.query(".pane-header .dk-focus > *") |> LazyHTML.to_html()
    assert held_icon =~ "<", "the held pane's focus button draws an icon"
    assert held_icon == frame_icon(html), "the focus button's own icon"
  end

  test "a hovered row's held pane looks as the frame does, not a read-only copy of the form", c do
    {:ok, view, html} = live(c.conn, "#{c.base}/#{@type_name};#{c.a}")
    render_async(view, 5_000)
    assert frame_head(html) == ["dk-split dk-focus icon-btn", "dk-close icon-btn"]

    beta = "#{c.base}/#{@type_name};#{c.b}"
    view |> element("#desk-panes") |> render_hook("warm", %{"href" => beta})
    render_async(view, 5_000)

    title = desk_title(view, beta)
    assert title == "Beta note"
    patch = click_row(view, beta)
    held_like_the_frame(doc_pane(patch), patch, title)

    assert view |> render() |> doc_pane() |> LazyHTML.attribute("data-pane-editing") == [""],
           "the editor lands after the patch"
  end

  test "a row not hovered: its held pane looks as the frame does until the editor lands", c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{@type_name};#{c.a}")
    render_async(view, 5_000)

    beta = "#{c.base}/#{@type_name};#{c.b}"
    title = desk_title(view, beta)
    patch = click_row(view, beta)
    held_like_the_frame(doc_pane(patch), patch, title)

    assert view |> render() |> doc_pane() |> LazyHTML.attribute("data-pane-editing") == [""],
           "the editor lands after the patch"
  end
end
