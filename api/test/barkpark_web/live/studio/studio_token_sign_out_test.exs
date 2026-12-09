defmodule BarkparkWeb.Studio.StudioTokenSignOutTest do
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Barkpark.{Auth, Content, Tenancy}
  alias Barkpark.Auth.TokenSession

  @dataset "production"
  @type_name "sign_out_article"
  @doc_id "sign-out-article"

  setup %{conn: conn} do
    {workspace, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    {:ok, _} = Tenancy.get_or_create_dataset(project, @dataset)
    raw = "studio-sign-out-" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "studio-sign-out", @dataset, ["read", "write"], workspace.id)

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Article",
          "visibility" => "public",
          "fields" => [%{"name" => "title", "title" => "Title", "type" => "string"}]
        },
        @dataset
      )

    {:ok, _} =
      Content.create_document(
        @type_name,
        %{"doc_id" => @doc_id, "title" => "Published"},
        @dataset
      )

    {:ok, _} = Content.publish_document(@doc_id, @type_name, @dataset)

    path =
      "/w/#{workspace.slug}/p/#{project.slug}/d/#{@dataset}/studio/_desk/#{@type_name};#{@doc_id}"

    signed_in = post(conn, "/login", %{"token" => raw})
    assert redirected_to(signed_in, 302)

    {:ok, signed_in: signed_in, path: path, raw: raw, token: token}
  end

  test "signing out in another request stops the open editor from saving", ctx do
    {:ok, view, _} = live(recycle_scoped(ctx.signed_in), ctx.path)
    render_async(view, 5_000)
    type_title(view, "Before sign-out")
    assert stored_title() == "Before sign-out"

    monitor = Process.monitor(view.pid)
    signed_out = ctx.signed_in |> recycle_scoped() |> post("/logout")
    assert signed_out.status == 302

    receive do
      {:DOWN, ^monitor, :process, _, _} -> :closed
    after
      1_000 -> type_title(view, "After sign-out")
    end

    assert stored_title() == "Before sign-out"
    assert %{"error" => "You were signed out — sign in again"} = assert_redirect(view, "/login")
  end

  test "a stale editor cannot reconnect after sign-out", ctx do
    rendered = get(recycle_scoped(ctx.signed_in), ctx.path)
    assert html_response(rendered, 200)
    assert ctx.signed_in |> recycle_scoped() |> post("/logout") |> redirected_to(302)

    assert {:error, {:redirect, %{to: "/login", flash: flash}}} = live(rendered)

    assert %{"error" => "You were signed out — sign in again"} =
             Phoenix.LiveView.Utils.verify_flash(@endpoint, flash)
  end

  test "sign-out also closes a tab from before the cookie carried a socket id", ctx do
    old_session = %{"api_token_session" => get_session(ctx.signed_in, "api_token_session")}
    conn = Plug.Test.init_test_session(scoped_conn(), old_session)
    {:ok, view, _} = live(conn, ctx.path)

    assert ctx.signed_in |> recycle_scoped() |> post("/logout") |> redirected_to(302)

    assert %{"error" => "You were signed out — sign in again"} = assert_redirect(view, "/login")
  end

  test "sign-out leaves a separate sign-in with the same token connected", ctx do
    other_session = post(scoped_conn(), "/login", %{"token" => ctx.raw})
    {:ok, other_view, _} = live(recycle_scoped(other_session), ctx.path)
    render_async(other_view, 5_000)

    assert ctx.signed_in |> recycle_scoped() |> post("/logout") |> redirected_to(302)
    type_title(other_view, "Still signed in")

    assert stored_title() == "Still signed in"
  end

  test "revoking the bearer closes its browser token sessions", ctx do
    other_session = post(scoped_conn(), "/login", %{"token" => ctx.raw})
    {:ok, first, _} = live(recycle_scoped(ctx.signed_in), ctx.path)
    {:ok, second, _} = live(recycle_scoped(other_session), ctx.path)

    assert {:ok, _} = Auth.revoke_token(ctx.token)

    for view <- [first, second] do
      assert %{"error" => "Your access token was revoked — sign in again"} =
               assert_redirect(view, "/login")
    end
  end

  test "login registers the browser socket for a session-specific disconnect", ctx do
    session_id = get_session(ctx.signed_in, "api_token_session")
    socket_id = "user_socket:token_session:" <> TokenSession.hash_token(session_id)
    assert get_session(ctx.signed_in, "live_socket_id") == socket_id
    assert :ok = @endpoint.subscribe(socket_id)

    assert ctx.signed_in |> recycle_scoped() |> post("/logout") |> redirected_to(302)

    assert_received %Phoenix.Socket.Broadcast{topic: ^socket_id, event: "disconnect"}
  end

  test "the expiry sweep signs out an editor whose token session expired", ctx do
    {:ok, view, _} = live(recycle_scoped(ctx.signed_in), ctx.path)

    assert %{deleted: 1} =
             Auth.TokenSessionSweeper.sweep(DateTime.add(DateTime.utc_now(), 31, :day))

    assert %{"error" => "You were signed out — sign in again"} = assert_redirect(view, "/login")
  end

  defp type_title(view, title) do
    view |> form("#editor-form") |> render_change(%{"doc" => %{"title" => title}})
  end

  defp stored_title do
    {document, true, _} = Content.fetch_doc_with_draft(@type_name, @doc_id, @dataset)
    document.title
  end
end
