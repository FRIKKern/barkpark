defmodule BarkparkWeb.Studio.StudioRemoteSaveViewerRedactionTest do
  @moduledoc """
  task-53b6f8062ec07543 — a viewer's open Studio form takes another
  writer's save redacted.

  The editor clamp (task-df2ea2e004ff4caf, `ViewerClamp`) draws a viewer's
  form without its private fields. Another writer's save then reaches the
  open form as a `{:doc_updated, …}` frame (`Handlers.Lifecycle.doc_updated/2`),
  which built the form from the raw frame and pushed it: the private value
  the clamp kept out arrived with the next save. The frame now goes through
  the same clamp first. So does the document the Beta mode switch reads anew
  (`Shared.Paper.sync_editor_blocks/2`).

  `async: false` — the `:shares` registry is process-global.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Barkpark.TenancyFixtures

  alias Barkpark.Content

  @dataset "share-push-private-#{System.unique_integer([:positive])}"

  setup do
    Barkpark.SharingFixtures.snapshot_shares!()

    # A NON-default workspace: Default is an open public demo in test, offered
    # before the share arm, so a share there never grades `:share_read`.
    ws = create_workspace!("share-push-#{System.unique_integer([:positive])}")
    proj = create_project!(ws, "share-push-proj")
    scope = [workspace_id: ws.id, project_id: proj.id]

    Barkpark.SharingFixtures.plant_shares!("#{ws.slug}/#{proj.slug}/#{@dataset}:docs:read")

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "author",
          "title" => "Authors",
          "visibility" => "public",
          "fields" => [
            %{"name" => "name", "title" => "Name", "type" => "string"},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "email", "title" => "Email", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.create_document(
        "author",
        %{
          "_id" => "share-form-author",
          "title" => "Ada",
          "content" => %{
            "name" => "Ada Lovelace",
            "bio" => "Visible biography text",
            "email" => "ada-private@example.invalid"
          }
        },
        @dataset,
        scope
      )

    {:ok, _} = Content.publish_document("share-form-author", "author", @dataset, scope)

    %{ws: ws, proj: proj}
  end

  defp eventually(fun, tries \\ 200) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(10) && eventually(fun, tries - 1)
    end
  end

  defp save!(id, scope, bio, email) do
    {:ok, _} =
      Content.upsert_document(
        "author",
        %{
          "doc_id" => Content.draft_id(id),
          "title" => "Ada",
          "content" => %{"name" => "Ada Lovelace", "bio" => bio, "email" => email}
        },
        @dataset,
        scope
      )
  end

  test "ANONYMOUS share viewer: another writer's save arrives without the private field", %{
    conn: conn,
    ws: ws,
    proj: proj
  } do
    {:ok, view, html} =
      live(conn, "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/author/share-form-author")

    refute html =~ "ada-private@example.invalid"

    save!(
      "share-form-author",
      [workspace_id: ws.id, project_id: proj.id],
      "Bio two",
      "pushed-secret@example.invalid"
    )

    # The save reached the open form: its public field is there.
    assert eventually(fn -> render(view) =~ "Bio two" end)
    refute render(view) =~ "pushed-secret@example.invalid"
  end

  test "ANONYMOUS share viewer: the Beta mode switch reloads the form without the private field",
       %{conn: conn, ws: ws, proj: proj} do
    {:ok, view, html} =
      live(conn, "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/author/share-form-author")

    refute html =~ "ada-private@example.invalid"

    # `editor-set-mode` reads the document anew (`Paper.sync_editor_blocks/1`)
    # before it decides whether Beta is allowed.
    html = render_click(view, "editor-set-mode", %{"mode" => "beta"})

    assert html =~ "Visible biography text"
    refute html =~ "ada-private@example.invalid"
  end

  test "CONTROL: a write-capable socket's form takes the private field of the save", %{conn: conn} do
    ws = Barkpark.Tenancy.get_default_workspace()
    proj = Barkpark.Tenancy.get_default_project()
    scope = [workspace_id: ws.id, project_id: proj.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => "author",
          "title" => "Authors",
          "visibility" => "public",
          "fields" => [
            %{"name" => "name", "title" => "Name", "type" => "string"},
            %{"name" => "bio", "title" => "Bio", "type" => "string"},
            %{"name" => "email", "title" => "Email", "type" => "string", "private" => true}
          ]
        },
        @dataset,
        scope
      )

    {:ok, _} =
      Content.create_document(
        "author",
        %{"_id" => "demo-push-author", "title" => "Ada", "content" => %{"bio" => "Demo bio"}},
        @dataset,
        scope
      )

    {:ok, view, _html} =
      live(conn, "/w/#{ws.slug}/p/#{proj.slug}/d/#{@dataset}/studio/author/demo-push-author")

    save!("demo-push-author", scope, "Demo bio two", "editor-pushed@example.invalid")

    assert eventually(fn -> render(view) =~ "Demo bio two" end)
    assert render(view) =~ "editor-pushed@example.invalid"

    # The Beta mode switch's reload keeps it too.
    assert render_click(view, "editor-set-mode", %{"mode" => "beta"}) =~
             "editor-pushed@example.invalid"
  end
end
