defmodule BarkparkWeb.Studio.OldPageTest do
  @moduledoc """
  `OldPage`: a page that was open while the server was updated stores nothing,
  whatever it sends, stays as it is, and says so (task-80969198796a51dd).

  `old_page_browser_test.exs` has the same in Chrome, where a reconnect is one.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.LegacyRichHtml
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.Components.FieldInputs
  alias BarkparkWeb.Components.Fields.CompositeField
  alias BarkparkWeb.Studio.ComponentReadMemo
  alias BarkparkWeb.Studio.DeskLive
  alias BarkparkWeb.Studio.OldPage
  alias BarkparkWeb.Studio.StudioLive
  alias Phoenix.LiveView.Lifecycle
  alias Phoenix.LiveView.Socket

  @moduletag :studio_live
  @views [DeskLive, StudioLive]
  @flag {OldPage, :old}

  setup %{conn: conn} do
    on_exit(fn -> Application.delete_env(:barkpark, OldPage) end)
    c = setup_doc(conn)
    text = &%{"name" => &1, "title" => String.capitalize(&1), "type" => "richText"}
    row = %{"type" => "composite", "name" => "row", "title" => "Row", "fields" => [text.("rt")]}

    schema!(c.type, [
      %{"name" => "title", "title" => "Title", "type" => "string"},
      text.("text"),
      Map.put(text.("canvas"), "editor", "blocks"),
      %{"name" => "items", "title" => "Items", "type" => "arrayOf", "of" => row},
      %{"name" => "links", "type" => "arrayOf", "of" => %{"type" => "string"}}
    ])

    content = %{
      "text" => blocks(),
      "canvas" => %{"blocks" => [paragraph("Canvas words")]},
      "items" => [%{"_key" => "i1", "rt" => blocks()}],
      "links" => ["a", "b"]
    }

    document!(c.type, c.id, content)
    {:ok, c}
  end

  defp schema!(type, fields) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => type, "title" => type, "visibility" => "public", "fields" => fields},
        "production"
      )
  end

  defp document!(type, id, content) do
    {:ok, _} =
      Content.upsert_document(
        type,
        %{"doc_id" => "drafts." <> id, "title" => "T0", "content" => content},
        "production"
      )
  end

  defp blocks do
    [
      block("k0", "intro"),
      %{"_type" => "pic", "_key" => "p1", "caption" => "Pic"},
      Map.update!(block("k2", "say "), "children", fn [span] ->
        [span, %{"_type" => "chip", "_key" => "o1", "label" => "Chip"}]
      end)
    ]
  end

  defp paragraph(text),
    do: %{
      "id" => "p1",
      "type" => "paragraph",
      "content" => [%{"type" => "text", "value" => text}]
    }

  defp whole(c) do
    {doc, draft?, published?} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    {doc.title, doc.content, doc.rev, draft?, published?}
  end

  defp list(c, :desk), do: "#{c.root}/_desk/#{c.type}"
  defp list(c, :studio), do: "#{c.root}/#{c.type}"
  defp address(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  defp address(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"

  # A page that was open while the server was updated, on its new socket.
  # LiveViewTest always joins as a first connect, so a reconnect is the state
  # its mount would have, before the document loads.
  defp reconnected(c, surface) do
    Application.delete_env(:barkpark, OldPage)
    conn = get(c.conn, list(c, surface))
    Application.put_env(:barkpark, OldPage, :next)
    {:ok, view, _} = live(conn)

    :sys.replace_state(view.pid, fn state ->
      Process.put(@flag, :arriving)
      flags = %{desk_rejoin?: true, editor_rejoined?: true}
      update_in(state.socket.assigns, &Map.merge(&1, flags))
    end)

    render_patch(view, address(c, surface))
    assert told?(view)
    view
  end

  defp told?(view), do: has_element?(view, "[data-old-page]", "What you write here is no longer")

  # The page sent nowhere, and the document it shows is still the one it had.
  defp stays(view) do
    _ = render(view)
    refute_redirected(view)
    assert told?(view)
  end

  defp old_drawing, do: blocks() |> PortableText.to_html() |> LegacyRichHtml.for_editor()

  for surface <- [:desk, :studio] do
    @surface surface

    # The five ways the first version was got around, each alone and then all
    # of them on one page.
    test "#{surface}: no way of writing gets through, and the page stays", c do
      before = whole(c)
      typed = String.replace(old_drawing(), "intro", "introXX")
      # A `data-` attribute in the text (2) is no way past, nor a number of
      # today drawn anywhere in it (1).
      marked = typed <> ~s(<p><a href="https://x.example/" data-new-tab="true">x</a></p>)

      sends = [
        &render_hook(&1, "autosave", %{"doc" => %{"text" => marked}, "_target" => ["doc", "text"]}),
        &(&1 |> element("#editor-form") |> render_submit(%{"doc" => %{"text" => typed}})),
        # The toolbar (3).
        &render_hook(&1, "pt-block-insert", %{"field" => "text", "type" => "pic", "html" => typed}),
        &render_hook(&1, "pt-inline-insert", %{"field" => "text", "html" => typed}),
        # The text on a canvas.
        &render_hook(&1, "field-block-ops", %{"field" => "canvas", "ops" => []}),
        # A list button (4).
        &render_hook(&1, "array_op", %{"action" => "add_row", "path" => "doc[links]"}),
        &render_hook(&1, "publish", %{}),
        &render_hook(&1, "reload-remote-doc", %{}),
        # A message a component sends.
        &send(&1.pid, {:tree_codelist_pick, %{name: "doc[text]", value: "x", press: %{}}})
      ]

      for send <- sends do
        view = reconnected(c, @surface)
        send.(view)
        stays(view)
        assert whole(c) == before
      end

      view = reconnected(c, @surface)
      for send <- sends, do: send.(view)
      stays(view)
      assert whole(c) == before
    end

    # Every event the two views handle, by the names in their source: a new one
    # is in here the day it is written.
    test "#{surface}: no event of the views does anything", c do
      before = whole(c)
      view = reconnected(c, @surface)
      drawn = render_hook(view, "no-such-event", %{})

      events =
        for file <- ["desk_live.ex", "studio_live.ex"],
            source = File.read!(Path.join("lib/barkpark_web/live/studio", file)),
            [_, event] <- Regex.scan(~r/def handle_event\(\s*"([^"]+)"/, source),
            uniq: true,
            do: event

      assert length(events) > 50, "found only #{length(events)} events: the search is broken"

      for event <- events do
        assert render_hook(view, event, %{"id" => c.id, "type" => c.type}) == drawn, event
      end

      stays(view)
      assert whole(c) == before
    end
  end

  test "another document pressed, or Back: not followed", c do
    view = reconnected(c, :desk)
    drawn = render(view)
    render_patch(view, list(c, :desk))
    assert render(view) == drawn
    stays(view)
  end

  test "an open item's dialog has the message and the button too", c do
    view = reconnected(c, :desk)

    assert has_element?(
             view,
             "[data-desk-item-dialog] [id$='-old-page'][data-old-page] a[href='']",
             "Reload"
           )

    assert has_element?(view, ".studio-shell > #old-page-notice a[href='']", "Reload")
  end

  test "a paper stays too", c do
    schema!("paper", [%{"name" => "title", "title" => "Title", "type" => "string"}])
    c = %{c | type: "paper"}

    {:ok, _} =
      Content.upsert_paper(
        Barkpark.LabelFixtures.paper_attrs(%{
          slug: c.id,
          dataset: "production",
          title: "T0",
          blocks: [paragraph("Paper words")]
        })
      )

    before = whole(c)
    view = reconnected(c, :desk)

    for event <- ~w(paper-op paper-ops paper-save-master save publish) do
      render_hook(view, event, %{"op" => %{"op" => "delete-block", "id" => "p1"}, "ops" => []})
    end

    stays(view)
    assert whole(c) == before
  end

  # Plugins-off: the Sheets session runtime.
  @tag :requires_plugins
  test "a sheet stays too, and its component's events are stopped", c do
    schema!("sheet", [%{"name" => "title", "title" => "Title", "type" => "string"}])
    c = %{c | type: "sheet"}
    cells = %{"A1" => %{"v" => "One"}, "B2" => %{"v" => "Two"}}
    document!("sheet", c.id, %{"tabs" => [%{"name" => "Data", "cells" => cells}]})

    before = whole(c)
    view = reconnected(c, :studio)
    grid = with_target(view, "#sheet-grid-#{c.id}")
    drawn = render_hook(grid, "no-such-event", %{})
    assert render_hook(grid, "cell-click", %{"ref" => "B2", "shift" => false}) == drawn
    stays(view)
    assert whole(c) == before
  after
    for {_, pid, _, _} <- Barkpark.SheetsSessionTestHelpers.session_children(),
        is_pid(pid),
        do: GenServer.stop(pid)
  end

  test "a page of this version is left alone; one of any other, or with no number, is not", c do
    today = OldPage.session(c.conn)
    refute OldPage.old?(today)
    [{key, version}] = Map.to_list(today)
    for page <- [version - 1, version + 1, nil], do: assert(OldPage.old?(%{key => page}))
    assert OldPage.old?(%{})

    {:ok, view, _} = live(c.conn, address(c, :studio))
    render_async(view, 5_000)
    refute has_element?(view, "[data-old-page]")

    view
    |> form("#editor-form", %{"doc" => %{"title" => "T1"}})
    |> render_change(%{"_target" => ["doc", "title"]})

    assert {"T1", _, _, _, _} = whole(c)
  end

  # Without the number, every page of the route would be stopped; without the
  # gate, none would.
  test "each route to the two views gives its page the number and has the gate first" do
    routes =
      for %{metadata: %{phoenix_live_view: {view, _, _, live_session}}, path: path} <-
            BarkparkWeb.Router.__routes__(),
          view in @views,
          do: {path, live_session.extra}

    assert length(routes) >= 4

    for {path, extra} <- routes do
      assert {OldPage, :session, []} == extra.session, path
      assert hd(Enum.map(extra.on_mount, & &1.id)) == {OldPage, :gate}, path
    end
  end

  # A component's events pass none of the page's hooks. One that handles events
  # and does not call `ComponentReadMemo.attach/1` as it mounts is red here.
  test "each LiveComponent of the app that handles events stops them on an old page" do
    {:ok, modules} = :application.get_key(:barkpark, :modules)

    components =
      for module <- modules,
          String.starts_with?(inspect(module), "BarkparkWeb."),
          Code.ensure_loaded?(module),
          function_exported?(module, :__live__, 0),
          module.__live__().kind == :component,
          function_exported?(module, :handle_event, 3),
          do: module

    assert length(components) >= 4

    missing =
      for module <- components,
          source = module.module_info(:compile)[:source] |> to_string() |> File.read!(),
          not (source =~ "ComponentReadMemo.attach"),
          do: module

    assert missing == []

    # First of the component's hooks, and only on an old page.
    hooks = fn ->
      socket = ComponentReadMemo.attach(%Socket{private: %{lifecycle: %Lifecycle{}}})
      Enum.map(socket.private.lifecycle.handle_event, & &1.id)
    end

    assert hooks.() == [:read_memo_reset_event]
    Process.put(@flag, :drawn)
    assert hooks.() == [:old_page, :read_memo_reset_event]
    Process.delete(@flag)
  end

  # An open page keeps what its editors drew, and posts it back. When this is
  # red, today's page draws the same text otherwise: raise `@version` in
  # `OldPage` if a page with the former drawing must not save, and write the
  # new drawing and the number here.
  test "what the text editors draw goes with the page's number" do
    span = &%{"_type" => "span", "_key" => &1, "text" => &2, "marks" => &3}

    text = [
      %{
        "_type" => "block",
        "_key" => "k1",
        "style" => "normal",
        "markDefs" => [
          %{"_type" => "note", "_key" => "m1", "text" => "n"},
          %{"_type" => "link", "_key" => "m2", "href" => "https://x.example/"}
        ],
        "children" => [
          span.("s1", "say ", []),
          %{"_type" => "chip", "_key" => "c1", "label" => "Chip"},
          span.("s2", "noted", ["m1", "highlight"]),
          span.("s3", " link", ["m2"])
        ]
      },
      %{"_type" => "pic", "_key" => "p1", "caption" => "Pic"}
    ]

    drawn =
      ~S(<p>say <span data-pt-object="{&quot;_key&quot;:&quot;c1&quot;,&quot;_type&quot;:&quot;chip&quot;,&quot;label&quot;:&quot;Chip&quot;}" contenteditable="false">Chip</span>) <>
        ~S(<span data-pt-def="m1"><span data-pt-mark="highlight">noted</span></span>) <>
        ~S(<a href="https://x.example/" data-pt-def="m2"> link</a></p>) <>
        ~S(<div data-pt-block="p1" data-pt-type="pic" class="bp-pt-block" contenteditable="false"><strong>pic</strong> Pic</div>)

    # A language's text is stored as HTML and drawn without what names a block.
    plain =
      ~S(<p>say <span>Chip</span><span><span>noted</span></span>) <>
        ~S(<a href="https://x.example/"> link</a></p><div><strong>pic</strong> Pic</div>)

    field = %{"name" => "text", "title" => "Text", "type" => "richText"}
    html = PortableText.to_html(text)

    top =
      render_component(&FieldInputs.input/1,
        field: field,
        editor_form: %{"text" => html},
        stored: text,
        doc_key: "d1"
      )

    [shown] =
      top
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("bp-rich-text-editor")
      |> LazyHTML.attribute("value")

    assert {OldPage.session(nil),
            %{
              top: shown,
              kept: LegacyRichHtml.for_editor(html, text, field),
              inside: CompositeField.drawn_html(text),
              language: LegacyRichHtml.for_editor(html)
            }} ==
             {%{"studio_page" => 1}, %{top: drawn, kept: drawn, inside: drawn, language: plain}}
  end
end
