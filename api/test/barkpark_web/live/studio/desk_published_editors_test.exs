defmodule BarkparkWeb.Studio.DeskPublishedEditorsTest do
  @moduledoc """
  task-3bab191d692cff29 — at `?perspective=published` the desk draws the
  published version of a paper and a sheet, read-only, as it does for the
  form (`PublishedView`) and as the TanStack Studio does for every type.

  A paper's canvas and a sheet's grid are their own editors (LiveComponents
  whose events never pass the page's guard), so the published view used to
  leave them live: the draft, editable, under a "published" perspective.
  Each document here has a draft that differs from its published version.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.Auth
  alias Barkpark.Content
  alias Barkpark.Tenancy

  @dataset "production"
  @published "?perspective=published"

  setup %{conn: conn} do
    raw = "pub-editors-" <> Ecto.UUID.generate()
    ws = Tenancy.get_default_workspace()
    {:ok, _} = Auth.create_token(raw, "pub-editors", @dataset, ~w(read write admin), ws.id)
    {ws, proj} = Barkpark.TenancyFixtures.ensure_default_scope!()

    {:ok,
     conn: Plug.Test.init_test_session(conn, %{"api_token" => raw}),
     base: "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/_desk"}
  end

  defp open(c, path) do
    {:ok, view, _} = live(c.conn, "#{c.base}/#{path}")
    render_async(view, 5_000)
    view
  end

  defp pane(view), do: view |> element("[data-pane-editing]") |> render()

  describe "a sheet" do
    setup do
      stop = fn ->
        for {_, pid, _, _} <-
              DynamicSupervisor.which_children(Barkpark.Plugins.Sheets.SessionSupervisor),
            is_pid(pid) do
          try do
            GenServer.stop(pid, :normal, 5_000)
          catch
            :exit, _ -> :ok
          end
        end
      end

      stop.()

      Application.put_env(:barkpark, Barkpark.Plugins.Sheets.Session,
        debounce_ms: 60_000,
        idle_stop_ms: 60_000
      )

      on_exit(fn ->
        stop.()
        Application.delete_env(:barkpark, Barkpark.Plugins.Sheets.Session)
      end)

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "sheet",
            "title" => "Sheets",
            "visibility" => "private",
            "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
          },
          @dataset
        )

      id = "pubsheet-#{System.unique_integer([:positive])}"
      tab = fn v -> %{"tabs" => [%{"name" => "Sheet 1", "cells" => %{"A1" => %{"v" => v}}}]} end

      {:ok, _} =
        Content.create_document(
          "sheet",
          %{"doc_id" => Content.draft_id(id), "title" => "Sheet P", "content" => tab.("PUBCELL")},
          @dataset
        )

      {:ok, _} = Content.publish_document(id, "sheet", @dataset)

      {:ok, _} =
        Content.upsert_document(
          "sheet",
          %{
            "doc_id" => Content.draft_id(id),
            "title" => "Sheet P",
            "content" => tab.("DRAFTCELL")
          },
          @dataset
        )

      %{sheet: "sheet;#{id}", id: id}
    end

    test "published: the published grid, with no write affordance", c do
      html = c |> open(c.sheet <> @published) |> pane()

      assert html =~ "PUBCELL"
      refute html =~ "DRAFTCELL"
      # An editable grid stamps its formula vocabulary; a read-only one does not.
      refute html =~ "data-fns="
    end

    test "published: a new publish while the grid is open redraws it", c do
      view = open(c, c.sheet <> @published)
      assert pane(view) =~ "PUBCELL"

      # The draft (DRAFTCELL) is published; the desk's refresh reads it again.
      {:ok, _} = Content.publish_document(c.id, "sheet", @dataset)
      send(view.pid, :desk_refresh)
      render_async(view, 5_000)

      html = pane(view)
      assert html =~ "DRAFTCELL"
      refute html =~ "PUBCELL"
      refute html =~ "data-fns="
    end

    test "published, never published: says so, and mounts no grid", c do
      id = "draftsheet-#{System.unique_integer([:positive])}"
      tab = %{"tabs" => [%{"name" => "Sheet 1", "cells" => %{"A1" => %{"v" => "ONLYDRAFT"}}}]}

      {:ok, _} =
        Content.create_document(
          "sheet",
          %{"doc_id" => Content.draft_id(id), "title" => "Sheet D", "content" => tab},
          @dataset
        )

      view = open(c, "sheet;#{id}" <> @published)
      html = pane(view)

      assert has_element?(view, "[data-pane-editing] [data-desk-published-none]", "Not published")
      refute html =~ "ONLYDRAFT"
      refute html =~ ~s(id="sheet-grid-)
    end

    test "drafts (control): the live, editable grid", c do
      html = c |> open(c.sheet) |> pane()

      assert html =~ "DRAFTCELL"
      assert html =~ "data-fns="
    end
  end

  describe "a paper" do
    setup do
      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "paper",
            "title" => "Papers",
            "visibility" => "public",
            "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
          },
          @dataset
        )

      n = System.unique_integer([:positive])
      slug = "pubpaper-#{n}"

      para = fn text ->
        [
          %{
            "id" => "p-1",
            "type" => "paragraph",
            "content" => [%{"type" => "text", "value" => text}]
          }
        ]
      end

      {:ok, _} =
        Content.upsert_paper(
          Barkpark.LabelFixtures.paper_attrs(%{
            slug: slug,
            dataset: @dataset,
            title: "Paper #{n}",
            blocks: para.("PUBPARA")
          })
        )

      {:ok, pub} = Content.get_document(slug, "paper", @dataset)

      {:ok, _} =
        Content.upsert_document(
          "paper",
          %{
            "doc_id" => Content.draft_id(slug),
            "title" => pub.title,
            "content" => Map.put(pub.content, "blocks", para.("DRAFTPARA"))
          },
          @dataset
        )

      %{paper: "paper;#{slug}"}
    end

    test "published: the published version, with no live canvas", c do
      view = open(c, c.paper <> @published)
      html = pane(view)

      assert html =~ "PUBPARA"
      refute html =~ "DRAFTPARA"
      assert has_element?(view, "[data-pane-editing] [data-desk-published-paper]")
      # No paper editor hook of any kind (canvas, editor, sortable, …).
      refute html =~ ~s(phx-hook="BarkparkPaper)
    end

    test "drafts (control): the live draft", c do
      html = c |> open(c.paper) |> pane()

      assert html =~ "DRAFTPARA"
      assert html =~ ~s(phx-hook="BarkparkPaper)
      refute html =~ "data-desk-published-paper"
    end
  end
end
