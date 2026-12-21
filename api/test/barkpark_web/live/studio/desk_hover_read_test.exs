defmodule BarkparkWeb.Studio.DeskHoverReadTest do
  @moduledoc """
  A hover on a document row reads what its editor needs, and the click takes
  it (`Desk.HoverRead`, task-9ab81c8272e0aa6b, `/papers/desk-schema-skeleton`
  S2). Before, the hover read the row's read-only pane, which a click never
  shows (the last pane is the editor's), and the editor read the document
  and its draft again: two `documents` queries per click. Now none.

  The kept read goes the moment the page hears its document changed, so a
  save between the hover and the click is what the click shows. Only the
  load the click starts takes it: a rebuild after the page's own publish or
  discard reads the store (review round 1 of #29500), and the open document
  keeps no read. And one hover's read is out at a time: the latest hover
  waits for it.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.HoverRead
  alias BarkparkWeb.Studio.Desk.PaneComponent
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @dataset "production"
  @type_name "desk_hover_note"

  setup %{conn: conn} do
    {:ok, _schema} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Desk hover notes",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "summary", "title" => "Summary", "type" => "text"}
          ]
        },
        @dataset
      )

    n = System.unique_integer([:positive])
    ids = for i <- 1..3, do: "dhn-#{i}-#{n}"
    for {id, i} <- Enum.with_index(ids, 1), do: write(id, i, "About #{i}")

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    raw = "desk-hover-token-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-hover", @dataset, ["read", "write", "admin"], ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    on_exit(fn -> Application.delete_env(:barkpark, PaneComponent) end)
    {:ok, conn: conn, base: base, ids: ids}
  end

  defp write(id, i, summary) do
    {:ok, _doc} =
      Content.create_document(
        @type_name,
        %{"doc_id" => id, "title" => "Hover note #{i}", "content" => %{"summary" => summary}},
        @dataset
      )
  end

  # The tables one action reads, in any process (the page, its async reads).
  defp queries(fun) do
    me = self()
    id = "desk-hover-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _event, _measure, meta, _ -> send(me, {:desk_hover_query, meta[:source]}) end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(id)
    end

    drain([])
  end

  defp drain(acc) do
    receive do
      {:desk_hover_query, source} -> drain([source | acc])
    after
      0 -> acc
    end
  end

  defp href(base, id), do: "#{base}/#{@type_name};#{id}"

  defp hover(view, base, id),
    do: view |> element("#desk-panes") |> render_hook("warm", %{"href" => href(base, id)})

  defp click(view, base, id) do
    view
    |> element(~s([data-pane-index="1"] a[data-desk-row][href="#{href(base, id)}"]))
    |> render_click()

    render(view)
  end

  defp open_list(conn, base) do
    {:ok, view, _html} = live(conn, "#{base}/#{@type_name}")
    wait_for_rows(view, 60)
    view
  end

  defp wait_for_rows(view, 0), do: flunk("the list pane never showed its rows: #{render(view)}")

  defp wait_for_rows(view, tries) do
    unless has_element?(view, ~s([data-pane-index="1"] a[data-desk-row])) do
      Process.sleep(50)
      wait_for_rows(view, tries - 1)
    end
  end

  test "after a hover, the click runs no document read of its own", %{
    conn: conn,
    base: base,
    ids: [a, b, c]
  } do
    view = open_list(conn, base)
    # The first click pays what every page pays once.
    click(view, base, a)

    for {id, i} <- [{b, 2}, {c, 3}] do
      hover(view, base, id)
      render_async(view, 5_000)

      tables = queries(fn -> send(self(), {:html, click(view, base, id)}) end)
      assert_received {:html, html}

      assert html =~ ~s(data-pane-editing), "the editor landed for #{id}"
      assert html =~ "About #{i}", "the editor shows #{id}"

      assert Enum.count(tables, &(&1 == "documents")) == 0,
             "the hover read the document and its draft: #{inspect(Enum.frequencies(tables))}"

      # The one load it was for is over: no later rebuild names it.
      assert assigns(view).desk_kept_for == nil
    end

    # A kept hover read serves one editor load: none is left after it. (A
    # re-open then takes what the editor opened with, `KeptOpens`, S3.)
    refute Enum.any?(assigns(view).warm, &match?({_key, {%{editor_doc: _}, _at}}, &1))
  end

  test "a save between the hover and the click is what the click shows", %{
    conn: conn,
    base: base,
    ids: [a, b, _c]
  } do
    view = open_list(conn, base)
    click(view, base, a)

    hover(view, base, b)
    render_async(view, 5_000)

    # B saves the document. The page hears it before the click.
    write(b, 2, "Saved by B after the hover")
    html = click(view, base, b)

    assert html =~ ~s(data-pane-editing)
    assert html =~ "Saved by B after the hover"
    refute html =~ "About 2"
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  # An editor action, as the editor's button posts it.
  defp press(view, event) do
    key = PostIdentity.of(:sys.get_state(view.pid).socket)
    render_click(view, event, %{PostIdentity.key() => key})
    render(view)
  end

  test "a publish of the open document, hovered, shows it published", %{
    conn: conn,
    base: base,
    ids: [a, b, _c]
  } do
    view = open_list(conn, base)
    click(view, base, a)
    click(view, base, b)
    hover(view, base, b)
    render_async(view, 5_000)

    BarkparkWeb.PublishReviewTestHelpers.publish(view)

    assert assigns(view).editor_has_published == true, "the editor knows it is published"
    assert assigns(view).editor_is_draft == false
  end

  test "a discard of the open document's draft, hovered, shows the published version", %{
    conn: conn,
    base: base,
    ids: [a, b, _c]
  } do
    {:ok, _} = Content.publish_document(b, @type_name, @dataset)
    write(b, 2, "A draft edit to discard")

    view = open_list(conn, base)
    click(view, base, a)
    assert click(view, base, b) =~ "A draft edit to discard"
    hover(view, base, b)
    render_async(view, 5_000)

    html = press(view, "confirm-discard")

    refute html =~ "A draft edit to discard", "the discarded draft is not shown"
    assert assigns(view).editor_is_draft == false
  end

  test "one hover's read is out at a time; the latest hover is read when it lands", %{
    conn: conn,
    base: base,
    ids: [a, b, c]
  } do
    test = self()

    Application.put_env(:barkpark, PaneComponent,
      reader: fn
        %{kind: :doc, id: id} = pane, node, dataset, scope, title when id in [b, c] ->
          send(test, {:reading, id, self()})

          receive do
            :go -> PaneComponent.read(pane, node, dataset, scope, title)
          end

        pane, node, dataset, scope, title ->
          PaneComponent.read(pane, node, dataset, scope, title)
      end
    )

    view = open_list(conn, base)
    click(view, base, a)

    hover(view, base, b)
    assert_receive {:reading, ^b, first}, 5_000

    # C is hovered while B's read is out: no second read yet.
    hover(view, base, c)
    refute_receive {:reading, _id, _task}, 200

    send(first, :go)
    assert_receive {:reading, ^c, second}, 5_000
    send(second, :go)
    render_async(view, 5_000)

    kept = :sys.get_state(view.pid).socket.assigns.warm
    assert Enum.count(kept, &match?({{"doc:" <> _, _, _, _}, {%{}, _at}}, &1)) == 2
  end

  describe "docs/2: a kept document only under the key it was read under" do
    setup do
      now = System.monotonic_time(:millisecond)
      fetched = {%{doc_id: "drafts.x"}, true, false}
      entry = fn key, at -> {%{title: "X", editor_doc: {key, {"note", "x"}, fetched}}, at} end
      {:ok, entry: entry, now: now, fetched: fetched}
    end

    test "the same key, within 30 s, hands it", ctx do
      warm = %{{"doc:x", "note", "production", nil} => ctx.entry.(:key, ctx.now)}
      assert HoverRead.docs(warm, :key) == %{{"note", "x"} => ctx.fetched}
    end

    test "another key, or a read older than 30 s, hands nothing", ctx do
      warm = %{{"doc:x", "note", "production", nil} => ctx.entry.(:key, ctx.now)}
      assert HoverRead.docs(warm, :another_key) == %{}

      old = %{{"doc:x", "note", "production", nil} => ctx.entry.(:key, ctx.now - 31_000)}
      assert HoverRead.docs(old, :key) == %{}
    end

    test "only the load a click started takes it; every other load gets none", ctx do
      warm = %{{"doc:x", "note", "production", nil} => ctx.entry.(:key, ctx.now)}

      assert HoverRead.for_load(%{warm: warm, desk_kept_for: {"production", "note", "x"}}, :key) ==
               %{{"note", "x"} => ctx.fetched}

      assert HoverRead.for_load(%{warm: warm, desk_kept_for: nil}, :key) == %{}

      assert HoverRead.for_load(%{warm: warm, desk_kept_for: {"production", "note", "y"}}, :key) ==
               %{}

      assert HoverRead.for_load(%{warm: warm}, :key) == %{}
    end

    # task-9a702282b674013d: one document in two filtered lists, hovered 20 s
    # apart. `for_load/2` handed one read and `served_at/2` dated another, so
    # a kept re-open (`KeptOpens`, aged from that date) could serve a read
    # past 30 s. Both orders of the two lists' keys, as a map orders them.
    test "a doc hovered in two lists is dated by the read it is handed", ctx do
      old = {%{doc_id: "drafts.x", rev: "old"}, true, false}
      new = {%{doc_id: "drafts.x", rev: "new"}, true, false}
      row = fn fetched, at -> {%{title: "X", editor_doc: {:key, {"note", "x"}, fetched}}, at} end
      load = %{desk_kept_for: {"production", "note", "x"}}

      for {first, second} <- [{old, new}, {new, old}] do
        at = %{old => ctx.now - 20_000, new => ctx.now}

        warm = %{
          {"doc:x", "note", "production", "a"} => row.(first, at[first]),
          {"doc:x", "note", "production", "b"} => row.(second, at[second])
        }

        assigns = Map.put(load, :warm, warm)
        assert %{{"note", "x"} => handed} = HoverRead.for_load(assigns, :key)

        assert HoverRead.served_at(assigns, :key) == at[handed],
               "dated #{HoverRead.served_at(assigns, :key) - at[handed]} ms off the read it hands"
      end
    end

    # task-e7b0c74b2431720f: of two fresh reads of one document, the newer is
    # handed and dated, in both orders of the lists' keys. The older one has
    # less of its 30 s left, and may predate a write the page did not hear.
    test "a doc hovered in two lists hands its newer read", ctx do
      old = {%{doc_id: "drafts.x", rev: "old"}, true, false}
      new = {%{doc_id: "drafts.x", rev: "new"}, true, false}
      row = fn fetched, at -> {%{title: "X", editor_doc: {:key, {"note", "x"}, fetched}}, at} end
      load = %{desk_kept_for: {"production", "note", "x"}}

      for keys <- [["a", "b"], ["b", "a"]] do
        warm =
          Map.new(Enum.zip(keys, [row.(old, ctx.now - 20_000), row.(new, ctx.now)]), fn {k, r} ->
            {{"doc:x", "note", "production", k}, r}
          end)

        assigns = Map.put(load, :warm, warm)
        assert HoverRead.for_load(assigns, :key) == %{{"note", "x"} => new}
        assert HoverRead.served_at(assigns, :key) == ctx.now
      end
    end

    test "the open document keeps no editor read", ctx do
      key = {"doc:x", "note", "production", nil}
      warm = %{key => {:reading, ctx.now}}
      data = %{title: "X", editor_doc: {{"note", "x"}, ctx.fetched}}

      assert %{^key => {kept, _at}} =
               HoverRead.landed(warm, key, :key, data, {"production", "note", "x"})

      refute Map.has_key?(kept, :editor_doc)

      assert %{^key => {kept, _at}} = HoverRead.landed(warm, key, :key, data, nil)
      assert kept.editor_doc == {:key, {"note", "x"}, ctx.fetched}
    end

    test "its document's change drops it, a read still out too", ctx do
      warm = %{
        {"doc:x", "note", "production", nil} => ctx.entry.(:key, ctx.now),
        {"doc:y", "note", "production", nil} => {:reading, ctx.now}
      }

      assert HoverRead.drop_doc(warm, "drafts.x") |> Map.keys() == [
               {"doc:y", "note", "production", nil}
             ]

      assert HoverRead.drop_doc(warm, "y") |> Map.keys() == [
               {"doc:x", "note", "production", nil}
             ]
    end
  end
end
