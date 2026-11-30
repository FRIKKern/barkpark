defmodule BarkparkWeb.Studio.DeskSchemaKeyTest do
  @moduledoc """
  A schema saved mid-session reaches the open desk at its next click
  (task-048d164f3ecb4edd). The desk built its tree once per dataset and scope
  and kept it, and since #29492 the editor's walk takes that tree too
  (`EditorBuild`): a type added or changed after the page opened showed only
  after a reload. The schema table's version is now part of the tree's key
  (`EditorBuild.schema_version/2`): a moved version rebuilds `@desk`, and a
  tree kept from before it is not handed to the walk.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias BarkparkWeb.Studio.Desk.EditorBuild

  @dataset "production"
  @type_name "desk_schema_key_note"

  setup %{conn: conn} do
    schema(@type_name, "Schema key notes")

    n = System.unique_integer([:positive])
    ids = for i <- 1..2, do: "dsk-#{i}-#{n}"

    for {id, i} <- Enum.with_index(ids, 1) do
      {:ok, _doc} =
        Content.create_document(
          @type_name,
          %{"doc_id" => id, "title" => "Key note #{i}"},
          @dataset
        )
    end

    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()
    base = "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"

    raw = "desk-schema-key-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "desk-schema-key", @dataset, ~w(read write admin), ws.id)
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})

    {:ok, conn: conn, base: base, ids: ids, n: n, ws: ws, proj: proj}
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

  test "a type saved after the page opened shows at the next click", ctx do
    {:ok, view, html} = live(ctx.conn, "#{ctx.base}/#{@type_name}")
    wait_for_rows(view, 60)
    click(view, ctx.base, hd(ctx.ids))

    late = "Late notes #{ctx.n}"
    refute html =~ late
    schema("desk_schema_key_late_#{ctx.n}", late)

    html = click(view, ctx.base, List.last(ctx.ids))

    assert html =~ ~s(data-pane-editing)
    assert html =~ late, "the desk's types list shows the type saved since the page opened"
  end

  test "a tree kept from before a schema save is not handed to the walk", ctx do
    assigns = %{
      __changed__: %{},
      desk_base: "/desk",
      current_workspace: ctx.ws,
      current_project: ctx.proj
    }

    scope = [workspace_id: ctx.ws.id, project_id: ctx.proj.id]
    tree = %{root: :the_desks_tree}
    assigns = Map.put(assigns, :desk, %{gated: EditorBuild.keep(tree, @dataset, scope, assigns)})
    socket = %Phoenix.LiveView.Socket{assigns: assigns}

    assert [gated: ^tree, editor_only: true, kept_docs: _] =
             EditorBuild.opts(socket, @dataset, scope: scope)

    schema("desk_schema_key_saved_#{ctx.n}", "Saved since")

    assert EditorBuild.opts(socket, @dataset, scope: scope) == [],
           "a schema saved since the tree was built: the full walk"
  end
end
