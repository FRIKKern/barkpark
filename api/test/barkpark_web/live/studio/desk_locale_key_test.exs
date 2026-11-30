defmodule BarkparkWeb.Studio.DeskLocaleKeyTest do
  @moduledoc """
  A workspace's locale changed mid-session reaches the open desk's tree at
  the next patch, and the editor keeps taking it (task-e0a94fe8a3314523).
  The desk kept its tree while the dataset, scope and schema matched, but the
  editor takes it only under `EditorBuild.key/3`, which also holds the
  locale and the workspace and project rows. After a locale change the desk
  kept the tree in the old language, and the key never matched it again:
  every editor open walked in full until a remount. The patch now puts the
  workspace's locale, as the Studio's `handle_params` does, and `@desk` is
  rebuilt whenever that key moves.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @type_name "desk_locale_key_note"

  setup %{conn: conn} do
    {:ok, _schema} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Locale key notes",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    n = System.unique_integer([:positive])
    ids = for i <- 1..3, do: "dlk-#{i}-#{n}"

    for {id, i} <- Enum.with_index(ids, 1) do
      {:ok, _doc} =
        Content.create_document(
          @type_name,
          %{"doc_id" => id, "title" => "Locale note #{i}"},
          @dataset
        )
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    {:ok, _} = Tenancy.set_workspace_locale(ws, "en")
    on_exit(fn -> Tenancy.set_workspace_locale(ws.id, "en") end)

    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    raw = "desk-locale-key-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-locale-key", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, ids: ids, ws: ws}
  end

  defp doc_reads(fun) do
    me = self()
    id = "desk-locale-key-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _event, _measure, meta, _ -> send(me, {:desk_locale_query, meta[:source]}) end,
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
      {:desk_locale_query, "documents"} -> count(n + 1)
      {:desk_locale_query, _other} -> count(n)
    after
      0 -> n
    end
  end

  defp click(view, base, id) do
    href = "#{base}/#{@type_name};#{id}"
    view |> element(~s([data-pane-index="1"] a[data-desk-row][href="#{href}"])) |> render_click()
    render(view)
  end

  defp wait_for_rows(view, 0), do: flunk("the list pane never showed its rows: #{render(view)}")

  defp wait_for_rows(view, tries) do
    unless has_element?(view, ~s([data-pane-index="1"] a[data-desk-row])) do
      Process.sleep(50)
      wait_for_rows(view, tries - 1)
    end
  end

  # The desk's tree, as the panes it draws next and the editor take it. (A
  # pane already on screen keeps the read it drew from.)
  defp desk_root_title(view), do: :sys.get_state(view.pid).socket.assigns.desk.root.title

  test "after a locale change, the next patch draws the tree in it and the editor takes it",
       ctx do
    {:ok, view, _html} = live(ctx.conn, "#{ctx.base}/#{@type_name}")
    wait_for_rows(view, 60)
    [a, b, c] = ctx.ids
    click(view, ctx.base, a)
    assert desk_root_title(view) in ["Content", "Structure"]

    {:ok, _} = Tenancy.set_workspace_locale(ctx.ws.id, "nb-NO")

    # The page takes the workspace's row again, as a re-scope assigns it
    # (`Handlers.Scope`): the same workspace, saved since.
    fresh = Tenancy.get_workspace_by_id(ctx.ws.id)

    :sys.replace_state(view.pid, fn state ->
      put_in(state.socket.assigns.current_workspace, fresh)
    end)

    # The next click is a same-workspace patch: the tree is drawn in Norwegian.
    click(view, ctx.base, b)

    assert desk_root_title(view) in ["Innhold", "Struktur"],
           "the desk's tree follows the new locale"

    # And the editor takes that tree: only its document and draft are read,
    # not the Studio's tree and list page (5 `documents` reads on a full walk).
    assert doc_reads(fn -> click(view, ctx.base, c) end) == 2
  end
end
