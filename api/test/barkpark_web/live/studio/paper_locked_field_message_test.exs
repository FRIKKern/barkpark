defmodule BarkparkWeb.Studio.PaperLockedFieldMessageTest do
  @moduledoc """
  task-9f7b847fa87630b4: a Desk field lock refuses a paper edit with
  `{:read_only_fields, names}`. The paper editor says which field is locked,
  by its schema label, instead of a bare "Edit failed". Here the paper's
  title is locked and comes from its first heading, so rewriting that
  heading would move the title and is refused (#37319).

  The lock is checked before the reader's view of the paper, so the message
  leaves out a field this editor may not read: no label, no key.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Content, Repo}
  alias BarkparkWeb.Studio.StudioLive

  @dataset "production"
  @slug "2026-12-20-locked-title-paper"
  @title %{"name" => "title", "title" => "Title", "type" => "string", "readOnly" => true}
  @secret_label "Embargoed headline"

  defp mount!(conn, fields) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Papers", "visibility" => "public", "fields" => fields},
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

    {paper, view}
  end

  # A service token with global `admin` permission on a plain `member` seat in
  # the Studio's workspace: it writes but is no workspace admin, so Desk locks
  # apply ("token/foreign-member+perms[admin]" in caps_authorization_parity_test).
  defp member_seat_admin_token(conn) do
    {ws, _project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    raw = "member-seat-admin-" <> Ecto.UUID.generate()
    {:ok, token} = Barkpark.Auth.create_token(raw, "Member seat", @dataset, ~w(read write admin))
    {:ok, _} = Barkpark.Tenancy.Auth.create_membership(ws.id, token.id, "member", "api_token")
    Plug.Test.init_test_session(conn, %{"api_token" => raw})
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

  # The canvas batch, as the page sends it; returns the rendered error flash.
  defp send_batch!(view) do
    op = Map.delete(heading_op(socket_of(view)), "if_rev")

    render_hook(view, "paper-ops", %{
      "request_id" => Ecto.UUID.generate(),
      "if_rev" => socket_of(view).assigns.paper_rev,
      "ops" => [op]
    })

    view |> element("#studio-flash .flash-error") |> render()
  end

  defp unchanged!(paper) do
    stored = Repo.reload!(paper)
    assert stored.rev == paper.rev
    assert stored.title == "Locked title"
  end

  test "a single edit names the locked field", %{conn: conn} do
    {paper, view} = mount!(conn, [@title])
    socket = socket_of(view)

    assert {:reply, %{saved: false}, socket} =
             StudioLive.handle_event("paper-op", heading_op(socket), socket)

    assert socket.assigns.flash["error"] == "This field is locked: Title."
    assert socket.assigns.save_status == "Save failed"
    assert socket.assigns.last_paper_save_ok? == false
    unchanged!(paper)
  end

  test "a canvas batch names the locked field on the page", %{conn: conn} do
    {paper, view} = mount!(conn, [@title])

    flash = send_batch!(view)
    assert flash =~ "This field is locked: Title."
    refute render(view) =~ "Edit failed"
    assert socket_of(view).assigns.save_status == "Save failed"
    unchanged!(paper)
  end

  test "the message reads in Norwegian", %{conn: conn} do
    {paper, view} = mount!(conn, [@title])
    socket = socket_of(view)
    op = Map.put(heading_op(socket), "request_id", Ecto.UUID.generate())
    Gettext.put_locale(BarkparkWeb.Gettext, "nb_NO")

    assert {:reply, %{saved: false}, socket} = StudioLive.handle_event("paper-op", op, socket)

    assert socket.assigns.flash["error"] == "Dette feltet er låst: Title."
    unchanged!(paper)
  end

  test "a private locked field is not named, by label or key", %{conn: conn} do
    private_title = Map.merge(@title, %{"title" => @secret_label, "private" => true})
    {paper, view} = mount!(conn, [private_title])

    flash = send_batch!(view)
    assert flash =~ "This edit changes a locked field."
    refute flash =~ @secret_label
    refute flash =~ "title"
    unchanged!(paper)
  end

  test "a global-admin token on a member seat does not get a private field named",
       %{conn: conn} do
    private_title = Map.merge(@title, %{"title" => @secret_label, "private" => true})
    {paper, view} = conn |> member_seat_admin_token() |> mount!([private_title])
    refute BarkparkWeb.Studio.Caps.admin?(socket_of(view))

    flash = send_batch!(view)
    assert flash =~ "This edit changes a locked field."
    refute flash =~ @secret_label
    refute flash =~ "title"
    unchanged!(paper)
  end

  test "a mixed refusal names only the field this editor may read", %{conn: conn} do
    private_title = Map.merge(@title, %{"title" => @secret_label, "private" => true})
    body = %{"name" => "body", "title" => "Body text", "type" => "richText", "readOnly" => true}
    {paper, view} = mount!(conn, [private_title, body])

    flash = send_batch!(view)
    assert flash =~ "This field is locked: Body text."
    refute flash =~ @secret_label
    refute flash =~ "title"
    unchanged!(paper)
  end
end
