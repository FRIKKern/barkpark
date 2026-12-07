defmodule BarkparkWeb.Studio.DeskEditorBuildTest do
  @moduledoc """
  A desk click reads only what the desk does not already hold
  (`Desk.EditorBuild`, task-9ab81c8272e0aa6b, `/papers/desk-schema-skeleton`
  S1). The editor load ran the Studio's whole pane walk: its tree (the schema
  list, the type census, the desk document) and the list page in front of
  the editor, both of which the desk already has. On main a click on a
  document row here ran 15 queries, 5 of them on `documents`; now 9, and the
  editor's own two (the document and its draft) are the only `documents`
  reads. Task-048d164f3ecb4edd keyed the tree on the schema table's version,
  read in each of a click's two callbacks (11); since task-5ebd32518e2aaae4
  the socket keeps it (`SchemaWatch`), and a click is 9 again. (A
  `pulse_events` write from the page's heartbeat can land in the window; the
  bound allows one.)

  The desk's tree is handed in only when it was built for the same dataset,
  scope, locale, workspace and project rows and schema table; anything else
  walks in full.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.EditorBuild

  @dataset "production"
  @type_name "desk_build_note"

  setup %{conn: conn} do
    {:ok, _schema} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Desk build notes",
          "visibility" => "public",
          "fields" => [
            %{"name" => "title", "title" => "Title", "type" => "string"},
            %{"name" => "summary", "title" => "Summary", "type" => "text"}
          ]
        },
        @dataset
      )

    n = System.unique_integer([:positive])
    ids = for i <- 1..3, do: "dbn-#{i}-#{n}"

    for {id, i} <- Enum.with_index(ids, 1) do
      {:ok, _doc} =
        Content.create_document(
          @type_name,
          %{
            "doc_id" => id,
            "title" => "Build note #{i}",
            "content" => %{"summary" => "About #{i}"}
          },
          @dataset
        )
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    raw = "desk-build-token-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-build", @dataset, ["read", "write", "admin"], ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, ids: ids}
  end

  # The queries one action runs, by table.
  defp queries(fun) do
    me = self()
    id = "desk-build-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      id,
      [:barkpark, :repo, :query],
      fn _event, _measure, meta, _ -> send(me, {:desk_build_query, meta[:source]}) end,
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
      {:desk_build_query, source} -> drain([source | acc])
    after
      0 -> acc
    end
  end

  defp click(view, base, id) do
    href = "#{base}/#{@type_name};#{id}"
    view |> element(~s([data-pane-index="1"] a[data-desk-row][href="#{href}"])) |> render_click()
    render(view)
  end

  defp open_list(conn, base) do
    {:ok, view, _html} = live(conn, "#{base}/#{@type_name}")
    # The list pane reads in `start_async`.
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

  test "a click reads the document, not the Studio's tree and list again", %{
    conn: conn,
    base: base,
    ids: [a, b, c]
  } do
    view = open_list(conn, base)
    # The first click pays what every page pays once.
    click(view, base, a)

    for id <- [b, c] do
      tables = queries(fn -> send(self(), {:html, click(view, base, id)}) end)
      assert_received {:html, html}

      assert html =~ ~s(data-pane-editing), "the editor landed for #{id}"
      assert html =~ "Build note", "the list pane still shows its rows"

      assert Enum.count(tables, &(&1 == "documents")) == 2,
             "only the document and its draft: #{inspect(Enum.frequencies(tables))}"

      # 9 on S1, + 1 for LiveScope's seat re-check (task-37f642733136b783),
      # + 1 for scheduled publish lookup, + 2 for DeskLive.follow's viewer
      # check on final-document chains (#35937 round 5); + 1 spare for a
      # heartbeat `pulse_events` write.
      assert length(tables) <= 14,
             "#{length(tables)} queries per click (15 before S1, 11 before the schema watch, 13 with final-doc viewer check): #{inspect(Enum.frequencies(tables))}"
    end
  end

  describe "opts/3: the desk's tree only for the walk it was built for" do
    setup do
      {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()

      assigns = %{
        __changed__: %{},
        desk_base: "/desk",
        current_workspace: ws,
        current_project: proj
      }

      scope = [workspace_id: ws.id, project_id: proj.id]
      tree = %{root: :the_desks_tree}
      kept = EditorBuild.keep(tree, @dataset, scope, assigns)
      {:ok, assigns: Map.put(assigns, :desk, %{gated: kept}), scope: scope, tree: tree, ws: ws}
    end

    defp socket(assigns), do: %Phoenix.LiveView.Socket{assigns: assigns}

    test "the same dataset, scope, locale and rows take it", ctx do
      assert EditorBuild.opts(socket(ctx.assigns), @dataset, scope: ctx.scope) ==
               [gated: ctx.tree, editor_only: true, kept_docs: %{}]
    end

    test "another dataset, scope, caller or workspace row walks in full", ctx do
      walk = fn assigns, dataset, scope ->
        EditorBuild.opts(socket(assigns), dataset, scope: scope)
      end

      assert walk.(ctx.assigns, "staging", ctx.scope) == [], "another dataset"

      assert walk.(
               ctx.assigns,
               @dataset,
               Keyword.put(ctx.scope, :project_id, Ecto.UUID.generate())
             ) ==
               [],
             "another project"

      assert walk.(ctx.assigns, @dataset, ctx.scope ++ [caller_context: :someone_else]) == [],
             "another caller"

      newer = %{ctx.ws | updated_at: :saved_since}

      assert walk.(%{ctx.assigns | current_workspace: newer}, @dataset, ctx.scope) == [],
             "the workspace changed since the tree was built"

      Gettext.with_locale(BarkparkWeb.Gettext, "nb_NO", fn ->
        assert walk.(ctx.assigns, @dataset, ctx.scope) == [], "another locale"
      end)
    end

    test "the Studio, and a desk with no kept tree, walk in full", ctx do
      assert EditorBuild.opts(socket(Map.delete(ctx.assigns, :desk_base)), @dataset,
               scope: ctx.scope
             ) ==
               []

      assert EditorBuild.opts(socket(%{ctx.assigns | desk: %{}}), @dataset, scope: ctx.scope) ==
               []
    end
  end
end
