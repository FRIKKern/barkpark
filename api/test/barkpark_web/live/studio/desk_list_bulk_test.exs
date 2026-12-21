defmodule BarkparkWeb.Studio.DeskListBulkTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Repo, TenancyFixtures}
  alias Barkpark.Content.Document

  @dataset "production"
  @type_name "desk_bulk_item"
  @pane ~s([data-pane-index="1"])
  @list ~s(#{@pane} [role="list"])
  @bar ~s(#{@pane} [role="region"][aria-label="Bulk actions"])

  setup tags do
    {workspace, project} = TenancyFixtures.ensure_default_scope!()

    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"}
      | Map.get(tags, :extra_fields, [])
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Bulk items",
          "visibility" => "public",
          "fields" => fields
        },
        @dataset
      )

    base = "/w/#{workspace.slug}/p/#{project.slug}/d/#{@dataset}/studio"

    %{
      workspace: workspace,
      project: project,
      base: base,
      scope: [workspace_id: workspace.id, project_id: project.id]
    }
  end

  @tag extra_fields: [
         %{"name" => "author", "type" => "reference", "validation" => %{"required" => true}}
       ]
  test "bulk publish shows the schema refusal and keeps the draft", c do
    seed_rows(c, 1, [1])
    view = open_list(c)
    select_documents(view)
    view |> element(checkbox(1)) |> render_click()
    publish(view)

    assert_push_event(
      view,
      "desk:bulk-toast",
      %{title: "Published 0 of 1", description: "1 failed: author: Required"},
      5_000
    )

    assert_draft(c, 1)
  end

  test "Select documents shows row checkboxes and Publish selected publishes the inclusive range",
       c do
    seed_rows(c, 4, 1..4)
    view = open_list(c)

    refute has_element?(view, @bar)
    refute has_element?(view, ~s|#{@list} label:not([inert]) input[type="checkbox"]|)
    select_documents(view)

    for position <- 1..4 do
      assert has_element?(
               view,
               checkbox(position) <> ~s([aria-label="Select Bulk item #{position}"])
             )
    end

    view |> element(checkbox(1)) |> render_click()
    view |> element(checkbox(3)) |> render_click(%{"range" => "true"})

    assert has_element?(view, @bar <> ~s( [role="status"]), "3 selected")
    for position <- 1..3, do: assert(has_element?(view, checkbox(position) <> "[checked]"))
    refute has_element?(view, checkbox(4) <> "[checked]")

    publish(view)
    assert_push_event(view, "desk:bulk-toast", %{title: "Published 3 of 3"}, 5_000)

    for position <- 1..3, do: assert_published(c, position)
    assert_draft(c, 4)
    refute has_element?(view, @bar)
  end

  test "a reverse Shift-click across windows ticks 500 contiguous rows from the anchor", c do
    seed_rows(c, 505, [5, 6, 250, 505])
    view = open_list(c)
    view |> element(@list) |> render_hook("more", %{})
    render_async(view, 5_000)
    assert has_element?(view, @list <> ~s([data-row-window="505"]))
    select_documents(view)

    move_window(view, 505)
    view |> element(checkbox(505)) |> render_click()
    assert has_element?(view, @bar <> ~s( [role="status"]), "1 selected")

    move_window(view, 1)
    refute has_element?(view, checkbox(505))
    view |> element(checkbox(1)) |> render_click(%{"range" => "true"})

    assert has_element?(view, @bar <> ~s( [role="status"]), "500 selected")
    assert has_element?(view, checkbox(6) <> "[checked]")
    refute has_element?(view, checkbox(5) <> "[checked]")

    move_window(view, 250)
    assert has_element?(view, checkbox(250) <> "[checked]")

    publish(view)

    assert_push_event(
      view,
      "desk:bulk-toast",
      %{title: "Published 3 of 500", description: "497 had no changes to publish."},
      5_000
    )

    for position <- [6, 250, 505], do: assert_published(c, position)
    assert_draft(c, 5)
  end

  test "a caller downgraded to read-only gets the same bulk publish refusal as classic Studio",
       c do
    seed_rows(c, 3, 1..3)
    {conn, token} = sign_in(c)
    {:ok, classic, _} = live(conn, "#{c.base}/open/#{@type_name}/#{doc_id(1)}")
    view = open_list(conn, c.base)
    select_documents(view)
    view |> element(checkbox(1)) |> render_click()
    view |> element(checkbox(3)) |> render_click(%{"range" => "true"})
    assert has_element?(view, @bar <> ~s( [role="status"]), "3 selected")

    Repo.update!(Ecto.Changeset.change(token, permissions: ["read"]))
    render_click(classic, "bulk-publish", %{})
    assert flash_error(classic) == "You don't have access to do that."

    publish(view)
    assert flash_error(view) == flash_error(classic)
    assert has_element?(view, ~s(#dk-flash [data-kind="error"]), flash_error(classic))
    assert has_element?(view, @bar <> ~s( [role="status"]), "3 selected")
    refute_push_event(view, "desk:bulk-toast", %{}, 100)
    for position <- 1..3, do: assert_draft(c, position)
  end

  defp seed_rows(c, count, drafts) do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    rows =
      for position <- 1..count do
        id = doc_id(position)
        draft? = position in drafts
        title = "Bulk item #{position}"
        at = DateTime.add(now, -position, :second)

        %{
          type: @type_name,
          doc_id: if(draft?, do: "drafts." <> id, else: id),
          title: title,
          status: if(draft?, do: "draft", else: "published"),
          content: %{"title" => title},
          dataset: @dataset,
          workspace_id: c.workspace.id,
          project_id: c.project.id,
          rev: "rev-#{id}",
          inserted_at: at,
          updated_at: at
        }
      end

    for chunk <- Enum.chunk_every(rows, 500), do: Repo.insert_all(Document, chunk)
  end

  defp doc_id(position), do: "bulk-item-#{position}"

  defp sign_in(c) do
    raw = "desk-bulk-" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "Desk bulk", @dataset, ~w(read write admin), c.workspace.id)

    {Plug.Test.init_test_session(c.conn, %{"api_token" => raw}), token}
  end

  defp open_list(c) do
    {conn, _token} = sign_in(c)
    open_list(conn, c.base)
  end

  defp open_list(conn, base) do
    {:ok, view, _} = live(conn, "#{base}/_desk/#{@type_name}")
    render_async(view, 5_000)
    view
  end

  defp select_documents(view) do
    assert has_element?(view, ~s(#{@pane} button[aria-label="List options"]))
    item = ~s(#{@pane} [role="menu"][aria-label="List options"] [role="menuitemradio"])
    view |> element(item <> ~s([aria-checked="false"]), "Select documents") |> render_click()
    assert has_element?(view, item <> ~s([aria-checked="true"]), "Stop selecting")
  end

  defp checkbox(position) do
    ~s|#{@list} [aria-posinset="#{position}"] label:not([inert]) input[type="checkbox"]|
  end

  defp move_window(view, position) do
    index = position - 1
    view |> element(@list) |> render_hook("rows-window", %{"first" => index, "last" => index})
  end

  defp publish(view) do
    view |> element(@bar <> " button", "Publish selected") |> render_click()

    if has_element?(view, "#approve-publication"),
      do: BarkparkWeb.PublishReviewTestHelpers.confirm(view)
  end

  defp flash_error(view), do: :sys.get_state(view.pid).socket.assigns.flash["error"]

  defp assert_published(c, position) do
    assert {%{title: "Bulk item " <> _}, false, true} =
             Content.fetch_doc_with_draft(@type_name, doc_id(position), @dataset, c.scope)
  end

  defp assert_draft(c, position) do
    assert {%{}, true, false} =
             Content.fetch_doc_with_draft(@type_name, doc_id(position), @dataset, c.scope)
  end
end
