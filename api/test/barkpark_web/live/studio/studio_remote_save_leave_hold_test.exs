defmodule BarkparkWeb.Studio.StudioRemoteSaveLeaveHoldTest do
  @moduledoc """
  Another writer's save reaches a non-admin writer's open editor while the
  leave question holds it (task-53b6f8062ec07543). The writer is not a
  viewer there: the frame must not be redacted, or the save after Stay
  deletes the private field. Found by rev-35817 on #35889 at 837a88d35d.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Content}
  alias BarkparkWeb.ObjectRichText

  @ds "production"

  setup do
    ws = create_workspace!("lsp-#{System.unique_integer([:positive])}")
    p1 = create_project!(ws, "lsp-one")
    p2 = create_project!(ws, "lsp-two")

    for {p, id} <- [{p1, "kept-doc"}, {p2, "other-doc"}] do
      opts = [workspace_id: ws.id, project_id: p.id]

      {:ok, _} =
        Content.upsert_schema(
          %{
            "name" => "post",
            "title" => "Post",
            "visibility" => "public",
            "fields" => [
              %{"name" => "title", "title" => "Title", "type" => "string"},
              %{"name" => "notes", "title" => "Notes", "type" => "string"},
              %{"name" => "secret", "title" => "Secret", "type" => "string", "private" => true}
            ]
          },
          @ds,
          opts
        )

      {:ok, _} =
        Content.create_document(
          "post",
          %{
            "doc_id" => id,
            "title" => "T0",
            "content" => %{"notes" => "one two three", "secret" => "held-secret-value"}
          },
          @ds,
          opts
        )
    end

    conn = fn perms ->
      raw = "lsp-" <> Ecto.UUID.generate()
      {:ok, _} = Auth.create_token(raw, "lsp", @ds, perms, ws.id)
      Plug.Test.init_test_session(scoped_conn(), %{"api_token" => raw})
    end

    {:ok, ws: ws, p1: p1, p2: p2, conn: conn, base: "/w/#{ws.slug}/p/"}
  end

  defp at(c, :studio, :one), do: c.base <> "lsp-one/d/#{@ds}/studio/post/kept-doc"
  defp at(c, :studio, :two), do: c.base <> "lsp-two/d/#{@ds}/studio/post/other-doc"
  defp dialog(:studio), do: "#studio-leave-dialog"

  defp open(conn, path) do
    {:ok, view, _html} = live(conn, path)
    render_async(view, 5_000)
    assert ObjectRichText.eventually(fn -> has_element?(view, "#editor-form") end)
    view
  end

  defp posts(view, title, notes, target \\ "doc[title]") do
    view
    |> element("#editor-form")
    |> render_change(%{
      "_target" => [target],
      "doc" => %{"title" => title, "notes" => notes},
      "_bp_seen" => Jason.encode!(%{"v" => 2})
    })
  end

  defp assigns(view), do: :sys.get_state(view.pid).socket.assigns

  defp stored(c) do
    {:ok, d} =
      Content.get_document("drafts.kept-doc", "post", @ds,
        workspace_id: c.ws.id,
        project_id: c.p1.id
      )

    d.content
  end

  # The Studio only: the desk mounts for admins (`shares_admin?`), and an
  # admin is never redacted, so no non-admin writer reaches it.
  for surface <- [:studio] do
    test "#{surface}: a non-admin writer under the leave question keeps the private field across a remote save, Stay and save",
         c do
      surface = unquote(surface)
      a = open(c.conn.(~w(read write)), at(c, surface, :one))
      b = open(c.conn.(~w(read write admin)), at(c, surface, :one))

      ObjectRichText.inside(a, fn -> posts(b, "T0", "one twB three", "doc[notes]") end, fn ->
        posts(a, "T0", "one twA three", "doc[notes]")
      end)

      render_patch(a, at(c, surface, :two))
      assert has_element?(a, dialog(surface))

      # A third writer's save of the held doc, its private field unchanged.
      {:ok, _} =
        Content.upsert_document(
          "post",
          %{
            "doc_id" => "drafts.kept-doc",
            "title" => "T0",
            "content" => Map.merge(stored(c), %{"notes" => "one twC three"})
          },
          @ds,
          workspace_id: c.ws.id,
          project_id: c.p1.id
        )

      assert ObjectRichText.eventually(fn ->
               (assigns(a)[:editor_store_doc] || %{})
               |> Map.get(:content, %{})
               |> Map.get("notes") ==
                 "one twC three"
             end)

      _ = :sys.get_state(a.pid)

      a
      |> element(~s(#{dialog(surface)} button[phx-click="desk-leave-stay"][data-modal-focus]))
      |> render_click()

      refute has_element?(a, dialog(surface))
      posts(a, "T-stay", "one twA three")
      assert ObjectRichText.eventually(fn -> stored(c)["notes"] == "one twA three" end)
      assert stored(c)["secret"] == "held-secret-value"
    end
  end
end
