defmodule BarkparkWeb.Studio.PaperLockedFieldMessageTest do
  @moduledoc """
  task-9f7b847fa87630b4: a Desk field lock refuses a paper edit with
  `{:read_only_fields, names}`. The paper editor says which field is locked,
  by its schema label, instead of a bare "Edit failed". Here the paper's
  title is locked and comes from its first heading, so rewriting that
  heading would move the title and is refused (#37319).
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Content, Repo}
  alias BarkparkWeb.Studio.StudioLive

  @dataset "production"
  @slug "2026-12-20-locked-title-paper"

  setup %{conn: conn} do
    title = %{"name" => "title", "title" => "Title", "type" => "string", "readOnly" => true}

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Papers", "visibility" => "public", "fields" => [title]},
        @dataset
      )

    heading = %{"id" => "h-1", "type" => "heading", "level" => 1, "text" => "Locked title"}

    body = %{
      "id" => "p-1",
      "type" => "paragraph",
      "content" => [%{"type" => "text", "value" => "Body text."}]
    }

    attrs = %{slug: @slug, dataset: @dataset, blocks: [heading, body]}
    {:ok, paper} = Content.upsert_paper(Barkpark.LabelFixtures.paper_attrs(attrs))
    assert paper.title == "Locked title"

    {:ok, view, _html} =
      live(conn, scoped_studio("/d/#{@dataset}/studio/paper/#{paper.doc_id}"))

    {:ok, paper: paper, view: view}
  end

  defp socket_of(view), do: :sys.get_state(view.pid).socket

  defp heading_op(socket) do
    %{
      "op" => "patch-block",
      "id" => "h-1",
      "if_rev" => socket.assigns.paper_rev,
      "patch" => %{"text" => "A new title"}
    }
  end

  defp unchanged!(paper) do
    stored = Repo.reload!(paper)
    assert stored.rev == paper.rev
    assert stored.title == "Locked title"
  end

  test "a single edit names the locked field", %{paper: paper, view: view} do
    socket = socket_of(view)

    assert {:reply, %{saved: false}, socket} =
             StudioLive.handle_event("paper-op", heading_op(socket), socket)

    assert socket.assigns.flash["error"] == "This field is locked: Title."
    assert socket.assigns.save_status == "Save failed"
    assert socket.assigns.last_paper_save_ok? == false
    unchanged!(paper)
  end

  test "a canvas batch names the locked field on the page", %{paper: paper, view: view} do
    op = Map.delete(heading_op(socket_of(view)), "if_rev")

    render_hook(view, "paper-ops", %{
      "request_id" => Ecto.UUID.generate(),
      "if_rev" => socket_of(view).assigns.paper_rev,
      "ops" => [op]
    })

    html = render(view)
    assert html =~ "This field is locked: Title."
    refute html =~ "Edit failed"
    assert socket_of(view).assigns.save_status == "Save failed"
    unchanged!(paper)
  end

  test "the message reads in Norwegian", %{paper: paper, view: view} do
    socket = socket_of(view)
    op = Map.put(heading_op(socket), "request_id", Ecto.UUID.generate())
    Gettext.put_locale(BarkparkWeb.Gettext, "nb_NO")

    assert {:reply, %{saved: false}, socket} = StudioLive.handle_event("paper-op", op, socket)

    assert socket.assigns.flash["error"] == "Dette feltet er låst: Title."
    unchanged!(paper)
  end
end
