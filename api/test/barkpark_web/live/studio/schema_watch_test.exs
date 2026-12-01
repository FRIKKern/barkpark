defmodule BarkparkWeb.Studio.SchemaWatchTest do
  @moduledoc """
  A Studio socket keeps the schema table's version, moved by a schema
  write's broadcast, instead of reading it in every callback
  (`BarkparkWeb.Studio.SchemaWatch`, task-5ebd32518e2aaae4). Before, a desk
  click read it twice (#29515) and a Studio patch once (#29820). A write
  that announces nothing is caught by the socket's own re-read after the
  TTL.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content

  @dataset "production"
  @type_name "schema_watch_note"

  setup %{conn: conn} do
    schema(@type_name, "Watch notes")

    n = System.unique_integer([:positive])
    ids = for i <- 1..3, do: "sw-#{i}-#{n}"

    for {id, i} <- Enum.with_index(ids, 1) do
      {:ok, _doc} =
        Content.create_document(@type_name, %{"doc_id" => id, "title" => "Watch #{i}"}, @dataset)
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    studio = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio"

    raw = "schema-watch-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "schema-watch", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, desk: studio <> "/_desk", studio: studio, ids: ids, n: n}
  end

  defp schema(name, title) do
    {:ok, _schema} =
      Content.upsert_schema(
        %{
          "name" => name,
          "title" => title,
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )
  end

  # The schema table's version reads (`SchemaCatalogCache.version/0`, the
  # one query on it with `xmin`) while `fun` runs, in any process.
  defp version_reads(fun) do
    me = self()
    id = {__MODULE__, make_ref()}

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _, _, meta, _ ->
        send(me, :query)

        if meta[:source] == "schema_definitions" and meta[:query] =~ "xmin",
          do: send(me, :version_read)
      end,
      nil
    )

    try do
      send(self(), {:result, fun.()})
    after
      :telemetry.detach(id)
    end

    assert_received {:result, result}
    {result, count(:version_read, 0)}
  end

  defp count(tag, n) do
    receive do
      ^tag -> count(tag, n + 1)
    after
      0 -> n
    end
  end

  defp click(view, desk, id) do
    href = "#{desk}/#{@type_name};#{id}"
    view |> element(~s([data-pane-index="1"] a[data-desk-row][href="#{href}"])) |> render_click()
    render(view)
  end

  # What the desk keeps (its tree, menus and frames), not the editor, which
  # reads its own schema every time.
  defp tree(view), do: inspect(:sys.get_state(view.pid).socket.assigns.desk)

  defp open_desk(ctx) do
    {:ok, view, _html} = live(ctx.conn, "#{ctx.desk}/#{@type_name}")
    wait_for_rows(view, 60)
    click(view, ctx.desk, hd(ctx.ids))
    view
  end

  defp wait_for_rows(view, 0), do: flunk("the list pane never showed its rows: #{render(view)}")

  defp wait_for_rows(view, tries) do
    unless has_element?(view, ~s([data-pane-index="1"] a[data-desk-row])) do
      Process.sleep(50)
      wait_for_rows(view, tries - 1)
    end
  end

  test "a schema saved in another process shows at the next click, with no version read", ctx do
    view = open_desk(ctx)
    [_a, b, c] = ctx.ids

    {_html, reads} = version_reads(fn -> click(view, ctx.desk, b) end)
    assert reads == 0, "#{reads} version reads in a desk click (2 before)"

    late = "Late watch notes #{ctx.n}"
    Task.async(fn -> schema("schema_watch_late_#{ctx.n}", late) end) |> Task.await()

    {html, _reads} = version_reads(fn -> click(view, ctx.desk, c) end)
    assert html =~ ~s(data-pane-editing)
    assert html =~ late, "the desk's types list shows the type saved since the page opened"
  end

  test "a plain Studio patch reads no version", ctx do
    {:ok, view, _html} = live(ctx.conn, "#{ctx.studio}/#{@type_name}")
    [a, b, _c] = ctx.ids
    render_patch(view, "#{ctx.studio}/#{@type_name}/#{a}")

    {_html, reads} =
      version_reads(fn -> render_patch(view, "#{ctx.studio}/#{@type_name}/#{b}") end)

    assert reads == 0, "#{reads} version reads in a Studio patch (1 before)"

    # 15: 14 as before #29820, + 1 for LiveScope's seat re-check
    # (task-37f642733136b783). A heartbeat's `pulse_events` write may land too.
    queries = count(:query, 0)
    assert queries <= 16, "#{queries} queries in a Studio patch (15 before the seat re-check)"
  end

  test "a schema write that announced nothing shows once the TTL has run", ctx do
    view = open_desk(ctx)
    [_a, b, c] = ctx.ids

    # No broadcast: raw SQL, as a seed or an operator would write it.
    Barkpark.Repo.query!(
      "UPDATE schema_definitions SET title = $1, updated_at = now() + interval '1 second' WHERE name = $2",
      ["Renamed watch notes #{ctx.n}", @type_name]
    )

    renamed = "Renamed watch notes #{ctx.n}"
    click(view, ctx.desk, b)
    refute tree(view) =~ renamed, "within the TTL the socket keeps the version it read"

    :sys.replace_state(view.pid, fn state ->
      update_in(state.socket.assigns.schema_watch.read_at, &(&1 - 60_000))
    end)

    click(view, ctx.desk, c)
    assert tree(view) =~ renamed, "past the TTL the next click reads the version again"
  end
end
