defmodule BarkparkWeb.Studio.DeskKeptOpensTest do
  @moduledoc """
  A document the desk's editor opened, and left unchanged, opens again with
  no read (`Desk.KeptOpens`, task-9ab81c8272e0aa6b,
  `/papers/desk-schema-skeleton` S3). Before, every re-open read the
  document and its draft again: two `documents` queries.

  A kept read goes when its document changes, open or left, and when this
  page wrote it (a publish moves its state): such a re-open reads again.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.KeptOpens
  alias BarkparkWeb.Studio.StudioLive.PostIdentity

  @dataset "production"
  @type_name "desk_kept_open_note"

  setup %{conn: conn} do
    {:ok, _schema} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Desk kept notes",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "summary", "title" => "Summary", "type" => "text"}
          ]
        },
        @dataset
      )

    n = System.unique_integer([:positive])
    ids = for i <- 1..3, do: "dko-#{i}-#{n}"
    for {id, i} <- Enum.with_index(ids, 1), do: write(id, i, "About #{i}")

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    raw = "desk-kept-token-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-kept", @dataset, ["read", "write", "admin"], ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, ids: ids}
  end

  defp write(id, i, summary) do
    {:ok, _doc} =
      Content.create_document(
        @type_name,
        %{"doc_id" => id, "title" => "Kept note #{i}", "content" => %{"summary" => summary}},
        @dataset
      )
  end

  # The `documents` queries one action runs, in any process.
  defp doc_reads(fun) do
    me = self()
    id = "desk-kept-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _event, _measure, meta, _ -> send(me, {:desk_kept_query, meta[:source]}) end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(id)
    end

    count(0)
  end

  defp count(n) do
    receive do
      {:desk_kept_query, "documents"} -> count(n + 1)
      {:desk_kept_query, _other} -> count(n)
    after
      0 -> n
    end
  end

  defp click(view, base, id) do
    href = "#{base}/#{@type_name};#{id}"
    view |> element(~s([data-pane-index="1"] a[data-desk-row][href="#{href}"])) |> render_click()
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

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp press(view, event) do
    key = PostIdentity.of(:sys.get_state(view.pid).socket)
    render_click(view, event, %{PostIdentity.key() => key})
    render(view)
  end

  test "a document opened before opens again with no read", %{
    conn: conn,
    base: base,
    ids: [a, b, _c]
  } do
    view = open_list(conn, base)
    click(view, base, a)
    click(view, base, b)

    reads = doc_reads(fn -> send(self(), {:html, click(view, base, a)}) end)
    assert_received {:html, html}

    assert html =~ ~s(data-pane-editing)
    assert html =~ "About 1"
    assert reads == 0, "#{reads} documents queries (2 on main)"
    assert assigns(view).desk_kept_for == nil
  end

  test "a document B changed while its editor was open is read again", %{
    conn: conn,
    base: base,
    ids: [a, b, _c]
  } do
    view = open_list(conn, base)
    click(view, base, a)
    write(a, 1, "Saved by B while A had it open")
    click(view, base, b)

    reads = doc_reads(fn -> send(self(), {:html, click(view, base, a)}) end)
    assert_received {:html, html}

    assert html =~ "Saved by B while A had it open"
    assert reads == 2
  end

  test "a document B changed after the editor left it is read again", %{
    conn: conn,
    base: base,
    ids: [a, b, _c]
  } do
    view = open_list(conn, base)
    click(view, base, a)
    click(view, base, b)
    write(a, 1, "Saved by B after A left it")

    html = click(view, base, a)
    assert html =~ "Saved by B after A left it"
    refute html =~ "About 1"
  end

  test "a document this page published is read again", %{
    conn: conn,
    base: base,
    ids: [a, b, _c]
  } do
    view = open_list(conn, base)
    click(view, base, a)
    press(view, "publish")
    assert assigns(view).editor_has_published
    click(view, base, b)

    reads = doc_reads(fn -> click(view, base, a) end)

    assert assigns(view).editor_has_published == true
    assert assigns(view).editor_is_draft == false
    assert reads >= 2, "the editor read the published document itself"
  end

  test "a draft this page discarded is not shown again on a re-open", %{
    conn: conn,
    base: base,
    ids: [a, b, _c]
  } do
    {:ok, _} = Content.publish_document(a, @type_name, @dataset)
    write(a, 1, "A draft edit to discard")

    view = open_list(conn, base)
    assert click(view, base, a) =~ "A draft edit to discard"
    press(view, "confirm-discard")
    click(view, base, b)

    html = click(view, base, a)
    refute html =~ "A draft edit to discard", "the discarded draft is not shown"
    assert assigns(view).editor_is_draft == false
  end

  test "a document left more than 30 s ago is read again", %{
    conn: conn,
    base: base,
    ids: [a, b, _c]
  } do
    view = open_list(conn, base)
    click(view, base, a)
    click(view, base, b)

    :sys.replace_state(view.pid, fn state ->
      update_in(state.socket.assigns.desk_opened, fn kept ->
        Map.new(kept, fn
          {key, %{left_at: at} = entry} when is_integer(at) ->
            {key, %{entry | left_at: at - 31_000}}

          other ->
            other
        end)
      end)
    end)

    assert doc_reads(fn -> click(view, base, a) end) == 2
  end

  describe "KeptOpens" do
    setup do
      doc = %{doc_id: "drafts.x", rev: "r1", updated_at: ~U[2026-11-29 10:00:00Z]}
      {:ok, doc: doc, target: {"production", "note", "x"}}
    end

    test "only the load a click started takes it, under its key, once left", ctx do
      kept = KeptOpens.opened(%{}, ctx.target, {ctx.doc, true, false}, :key)
      load = %{desk_kept_for: ctx.target, desk_opened: kept}

      # Still open: never handed (the open document is not a click's load).
      assert KeptOpens.for_load(load, :key) == %{}

      kept = KeptOpens.left(kept, ctx.target, {ctx.doc, true, false})
      load = %{load | desk_opened: kept}
      assert KeptOpens.for_load(load, :key) == %{{"note", "x"} => {ctx.doc, true, false}}
      assert KeptOpens.for_load(load, :another_key) == %{}
      assert KeptOpens.for_load(%{load | desk_kept_for: nil}, :key) == %{}
      assert KeptOpens.for_load(%{load | desk_kept_for: {"production", "note", "y"}}, :key) == %{}
    end

    test "left with another read than it opened with, it goes", ctx do
      kept = KeptOpens.opened(%{}, ctx.target, {ctx.doc, true, false}, :key)

      assert KeptOpens.left(kept, ctx.target, {%{ctx.doc | rev: "r2"}, true, false}) == %{}
      assert KeptOpens.left(kept, ctx.target, {ctx.doc, false, true}) == %{}
      assert KeptOpens.left(kept, ctx.target, {nil, false, false}) == %{}
    end

    test "its document's change drops it, open or left", ctx do
      kept = KeptOpens.opened(%{}, ctx.target, {ctx.doc, true, false}, :key)
      assert KeptOpens.drop_doc(kept, "drafts.x") == %{}
      assert KeptOpens.drop_doc(kept, "y") == kept

      left = KeptOpens.left(kept, ctx.target, {ctx.doc, true, false})
      assert KeptOpens.drop_doc(left, "x") == %{}
    end

    test "at most 8: the oldest opened goes", ctx do
      kept =
        Enum.reduce(1..9, %{}, fn i, kept ->
          KeptOpens.opened(kept, {"production", "note", "d#{i}"}, {ctx.doc, true, false}, :key)
        end)

      assert map_size(kept) == 8
      refute Map.has_key?(kept, {"note", "d1"})
      assert Map.has_key?(kept, {"note", "d9"})
    end
  end
end
