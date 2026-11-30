defmodule BarkparkWeb.Studio.DeskDocFrameTest do
  @moduledoc """
  A desk document pane loads in its type's form (task-701530cce0789b8f,
  `/papers/desk-schema-skeleton`): the click's patch draws the held pane with
  the type's field labels in schema order, each over a bone for its kind
  (`Desk.DocFrame`), and the list the row sits in holds the same markup in a
  `<template>` for the frame `bp-desk.js` draws at the click.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content

  @dataset "production"
  @type_name "desk_frame_post"

  setup %{conn: conn} do
    {:ok, _schema} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Desk frame posts",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Headline", "type" => "string"},
            %{"name" => "summary", "title" => "Summary", "type" => "text"},
            %{
              "name" => "body",
              "title" => "Body",
              "type" => "array",
              "of" => [%{"type" => "block"}]
            },
            %{"name" => "cover", "title" => "Cover", "type" => "image"},
            %{
              "name" => "tags",
              "title" => "Tags",
              "type" => "array",
              "of" => [%{"type" => "string"}]
            },
            %{
              "name" => "author",
              "title" => "Author",
              "type" => "reference",
              "to" => [%{"type" => "author"}]
            },
            %{"name" => "featured", "title" => "Featured", "type" => "boolean"},
            %{"name" => "secret", "title" => "Secret", "type" => "string", "hidden" => true}
          ]
        },
        @dataset
      )

    n = System.unique_integer([:positive])

    for {id, title} <- [{"dfp-a-#{n}", "Alpha post"}, {"dfp-b-#{n}", "Beta post"}] do
      {:ok, _doc} =
        Content.create_document(@type_name, %{"doc_id" => id, "title" => title}, @dataset)
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    raw = "desk-frame-token-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-frame", @dataset, ["read", "write", "admin"], ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, a: "dfp-a-#{n}", b: "dfp-b-#{n}"}
  end

  @rows [
    {"Headline", "line"},
    {"Summary", "text"},
    {"Body", "rich"},
    {"Cover", "box"},
    {"Tags", "block"},
    {"Author", "chip"},
    {"Featured", "switch"}
  ]

  # Each row of a frame: its label and the kind its bone draws.
  defp frame_rows(frame) do
    frame
    |> LazyHTML.query(".dk-docframe-row")
    |> Enum.map(fn row ->
      label = row |> LazyHTML.query(".editor-field-label") |> LazyHTML.text() |> String.trim()
      [bone] = row |> LazyHTML.query(".dk-bone") |> LazyHTML.attribute("class")
      [kind] = Regex.run(~r/dk-docframe-(\w+)/, bone, capture: :all_but_first)
      {label, kind}
    end)
  end

  # A template's content is not in the tree LazyHTML queries: read its HTML
  # again on its own.
  defp template_inner(html, selector) do
    template = html |> LazyHTML.from_fragment() |> LazyHTML.query(selector) |> LazyHTML.to_html()

    case Regex.run(~r{\A<template[^>]*>(.*)</template>\z}s, template, capture: :all_but_first) do
      [inner] -> String.trim(inner)
      nil -> nil
    end
  end

  test "the held pane draws the type's form; the list's template holds the same markup", c do
    {:ok, view, _html} = live(c.conn, "#{c.base}/#{@type_name};#{c.a}")
    render_async(view, 5_000)

    beta = "#{c.base}/#{@type_name};#{c.b}"
    row = ~s([data-pane-index="1"] a[data-desk-row][href="#{beta}"])
    html = render(view)

    assert html
           |> LazyHTML.from_fragment()
           |> LazyHTML.query(row)
           |> LazyHTML.attribute("data-desk-type") ==
             [@type_name],
           "the row names the type it opens, for `bp-desk.js` to find its frame"

    template =
      template_inner(
        html,
        ~s([data-pane-index="1"] template[data-desk-doc-frame="#{@type_name}"])
      )

    assert template, "the list pane holds the row type's frame"
    assert frame_rows(LazyHTML.from_fragment(template)) == @rows

    patch = view |> element(row) |> render_click()

    held =
      patch |> LazyHTML.from_fragment() |> LazyHTML.query(~s(#desk-panes > [data-pane-index="2"]))

    assert LazyHTML.attribute(held, "data-pane-editing") == [], "held for the editor"

    frame = LazyHTML.query(held, ".pane-body > .dk-docframe")
    assert frame_rows(frame) == @rows, "labels in schema order, a bone per kind; no hidden field"

    assert LazyHTML.query(held, ".pane-body > .dk-skeleton:not(.dk-docframe)") |> Enum.count() ==
             0,
           "not the list's generic bones"

    assert frame |> LazyHTML.query("[data-frame-title]") |> Enum.map(&LazyHTML.text/1) ==
             ["Beta post", "Beta post"],
           "the document's title in the title bar and the big title"

    # What `bp-desk.js` makes of the template: the row's title written into
    # each title bone, the bone's class gone.
    clicked =
      Regex.replace(
        ~r{<span class="dk-bone" data-frame-title(="")?>\s*</span>},
        template,
        ~s(<span class="" data-frame-title="">Beta post</span>)
      )

    assert clicked != template, "the template has title bones"

    assert LazyHTML.to_html(frame) == clicked |> LazyHTML.from_fragment() |> LazyHTML.to_html(),
           "the held pane and the click frame are the same markup"

    assert view
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.query(~s(#desk-panes > [data-pane-index="2"]))
           |> LazyHTML.attribute("data-pane-editing") == [""],
           "the editor lands after the patch"
  end
end
