defmodule BarkparkWeb.Studio.OldPageTest do
  @moduledoc """
  `OldPage`: a page that was open while the server was updated stores nothing,
  whatever it sends, and the person gets their words (task-80969198796a51dd).

  `setup` runs each test with `canonical_shape_writes` on and off: it is off as
  Barkpark is delivered.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import BarkparkWeb.ObjectRichText

  alias Barkpark.Content
  alias Barkpark.Content.LegacyRichHtml
  alias Barkpark.Content.PortableText
  alias BarkparkWeb.Studio.DeskLive
  alias BarkparkWeb.Studio.OldPage
  alias BarkparkWeb.Studio.StudioLive

  @moduletag :studio_live
  @views [DeskLive, StudioLive]

  setup %{conn: conn} = ctx do
    shapes = Application.get_env(:barkpark, :canonical_shape_writes)
    Application.put_env(:barkpark, :canonical_shape_writes, Map.get(ctx, :shapes, true))
    on_exit(fn -> Application.put_env(:barkpark, :canonical_shape_writes, shapes) end)

    c = setup_doc(conn)
    text = &%{"name" => &1, "title" => String.capitalize(&1), "type" => "richText"}
    row = %{"type" => "composite", "name" => "row", "title" => "Row", "fields" => [text.("rt")]}

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => c.type,
          "title" => "O",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            text.("text"),
            text.("body"),
            %{"name" => "meta", "type" => "composite", "fields" => [text.("rt")]},
            %{"name" => "items", "type" => "arrayOf", "of" => row},
            %{"name" => "links", "type" => "arrayOf", "of" => %{"type" => "string"}}
          ]
        },
        "production"
      )

    {:ok, _} =
      Content.upsert_document(
        c.type,
        %{"doc_id" => "drafts." <> c.id, "title" => "T0", "content" => content()},
        "production"
      )

    {:ok, c}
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

  defp content do
    %{
      "text" => blocks(),
      "body" => blocks(),
      "meta" => %{"rt" => blocks()},
      "items" => [%{"_key" => "i1", "rt" => blocks()}],
      "links" => ["a", "b"]
    }
  end

  defp whole(c) do
    {doc, draft?, published?} = Content.fetch_doc_with_draft(c.type, c.id, "production")
    {doc.title, doc.content, doc.rev, draft?, published?}
  end

  defp list(c, :desk), do: "#{c.root}/_desk/#{c.type}"
  defp list(c, :studio), do: "#{c.root}/#{c.type}"
  defp address(c, :desk), do: "#{c.root}/_desk/#{c.type};#{c.id}"
  defp address(c, :studio), do: "#{c.root}/#{c.type}/#{c.id}"

  # A page another version rendered: its session has no number, or that one.
  defp rendered_by(c, page), do: %{c | conn: Plug.Conn.put_private(c.conn, :studio_page, page)}

  # That page on a new socket. LiveViewTest always joins as a first connect, so
  # a reconnect is the state its mount would have, before the document loads.
  defp reconnected(c, surface, page \\ nil) do
    {:ok, view, _} = live(rendered_by(c, page).conn, list(c, surface))

    :sys.replace_state(view.pid, fn state ->
      flags = %{desk_rejoin?: true, editor_rejoined?: true}
      old = %{state.socket.assigns.old_page | again?: true, uri: nil}
      update_in(state.socket.assigns, &(&1 |> Map.merge(flags) |> Map.put(:old_page, old)))
    end)

    render_patch(view, address(c, surface))
    assert has_element?(view, "#old-page-asking")
    assert has_element?(view, "#editor-form")
    view
  end

  # What the cover has LiveView send: the form, then that it has asked.
  defp answer(view, fields \\ %{}) do
    view |> element("#editor-form") |> render_submit(fields)
  end

  defp old_drawing, do: blocks() |> PortableText.to_html() |> LegacyRichHtml.for_editor()

  for shapes <- [true, false], surface <- [:desk, :studio] do
    @surface surface
    @tag shapes: shapes

    test "#{surface}, shapes #{shapes}: nothing typed, the page is loaded again at its address",
         c do
      before = whole(c)
      view = reconnected(c, @surface)
      answer(view)
      assert_redirect(view, address(c, @surface))
      assert whole(c) == before
    end

    @tag shapes: shapes
    test "#{surface}, shapes #{shapes}: words not stored are shown to copy, and nothing is stored",
         c do
      before = whole(c)
      view = reconnected(c, @surface)

      answer(view, %{
        "doc" => %{
          "title" => "T0 more",
          "text" => String.replace(old_drawing(), "intro", "introXX &amp; so")
        },
        "doc[meta].rt" => "<p>in an object</p>",
        "doc[items][0].rt" => "<p>in a row</p>"
      })

      page = view |> element("#old-page") |> render() |> LazyHTML.from_fragment()
      shown = page |> LazyHTML.query("pre") |> Enum.map(&LazyHTML.text/1)
      assert [title, text, object, row] = shown
      assert title == "T0 more"
      assert text =~ "introXX & so"
      assert {object, row} == {"in an object", "in a row"}
      assert LazyHTML.text(page) =~ "Copy what you have just written, then reload."

      assert page |> LazyHTML.query("a[data-old-page-reload]") |> LazyHTML.attribute("href") ==
               [address(c, @surface)]

      # Nothing else can be used.
      refute has_element?(view, "#editor-form")
      assert whole(c) == before
    end
  end

  # The five ways the first version was got around, on one page after another.
  for surface <- [:desk, :studio] do
    @surface surface

    test "#{surface}: no way of writing gets through", c do
      before = whole(c)
      typed = String.replace(old_drawing(), "intro", "introXX")
      # A `data-` attribute in the text (2) is no way past, nor a number of
      # today drawn anywhere in it (1).
      marked = typed <> ~s(<p><a href="https://x.example/" data-new-tab="true">x</a></p>)

      sends = [
        &render_hook(&1, "autosave", %{"doc" => %{"text" => marked}, "_target" => ["doc", "text"]}),
        &answer(&1, %{"doc" => %{"text" => typed}}),
        # The toolbar (3).
        &render_hook(&1, "pt-block-insert", %{"field" => "text", "type" => "pic", "html" => typed}),
        &render_hook(&1, "pt-inline-insert", %{"field" => "text", "html" => typed}),
        # A list button (4).
        &render_hook(&1, "array_op", %{"action" => "add_row", "path" => "doc[links]"}),
        &render_hook(&1, "publish", %{}),
        &render_hook(&1, "reload-remote-doc", %{})
      ]

      # Each alone, and all of them in turn on one page.
      for send <- sends do
        send.(reconnected(c, @surface))
        assert whole(c) == before
      end

      view = reconnected(c, @surface)

      for send <- Enum.reject(sends, &(&1 == Enum.at(sends, 1))) do
        send.(view)
      end

      # Another tab's save, and a message a component sends: neither reaches it.
      send(view.pid, {:tree_codelist_pick, %{name: "doc[text]", value: "x", press: %{}}})
      _ = render(view)
      assert whole(c) == before
    end

    # Every event the two views handle, by the names in their source: a new one
    # is in here the day it is written.
    test "#{surface}: no event of the views does anything", c do
      before = whole(c)
      view = reconnected(c, @surface)
      # Told, so nothing is waited for while the events are sent.
      send(view.pid, {OldPage, :no_answer})
      drawn = render(view)

      events =
        for file <- ["desk_live.ex", "studio_live.ex"],
            source = File.read!(Path.join("lib/barkpark_web/live/studio", file)),
            [_, event] <- Regex.scan(~r/def handle_event\(\s*"([^"]+)"/, source),
            event != "save",
            uniq: true,
            do: event

      assert length(events) > 50, "found only #{length(events)} events: the search is broken"

      for event <- events do
        assert render_hook(view, event, %{"id" => c.id, "type" => c.type}) == drawn, event
      end

      assert whole(c) == before
    end
  end

  test "a page's first connect is never loaded again by itself, only told", c do
    before = whole(c)
    {:ok, view, _} = live(rendered_by(c, nil).conn, address(c, :desk))
    render_hook(view, "old-page-asked", %{})
    assert has_element?(view, "#old-page", "Barkpark has been updated.")
    assert has_element?(view, "a[data-old-page-reload]")
    assert whole(c) == before
  end

  test "no answer: the message over the page as it is, to read and copy", c do
    view = reconnected(c, :desk)
    send(view.pid, {OldPage, :no_answer})
    assert has_element?(view, ~s(#old-page[data-old-page="readable"]))
    assert has_element?(view, "#editor-form")
  end

  test "a page of this version is left alone, a page of a lower one is not", c do
    today = OldPage.session(c.conn)
    refute OldPage.old?(today)
    [{key, version}] = Map.to_list(today)
    assert OldPage.old?(%{key => version - 1})
    assert OldPage.old?(%{})

    {:ok, view, html} = live(c.conn, address(c, :studio))
    render_async(view, 5_000)
    refute html =~ "old-page"

    view
    |> form("#editor-form", %{"doc" => %{"title" => "T1"}})
    |> render_change(%{"_target" => ["doc", "title"]})

    assert {"T1", _, _, _, _} = whole(c)

    # Another version's page, by its number.
    reconnected(c, :desk, version - 1)
  end

  # Without the number, every page of the route would be locked; without the
  # gate, none would be stopped.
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
  end

  test "the stop a component gets: only on an old page's process" do
    socket = %Phoenix.LiveView.Socket{}
    assert OldPage.attach_component(socket) == socket
  end
end
