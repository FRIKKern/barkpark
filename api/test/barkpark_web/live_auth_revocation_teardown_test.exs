defmodule BarkparkWeb.LiveAuthRevocationTeardownTest do
  @moduledoc """
  Realtime authz sweep (r4a): an open LiveView ignored token revocation.

  `Auth.revoke_token/1` broadcasts "disconnect" on the token's
  `UserSocket.disconnect_topic/1`, which only the search WebSocket listened
  to. A Studio LiveView verified the bearer once at mount, so after a revoke
  the open socket kept reading (pane navigation, live document pushes) until
  the browser reconnected. LiveAuth now subscribes a connected socket to that
  topic and redirects it to /login on the broadcast.
  """
  use BarkparkWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Barkpark.TenancyFixtures

  alias Barkpark.{Accounts, Auth, Tenancy}

  setup %{conn: conn} do
    ws = create_workspace!("lv-revoke-#{System.unique_integer([:positive])}")
    proj = create_project!(ws, "default")
    {:ok, _} = Tenancy.get_or_create_dataset(proj, "production")
    {:ok, conn: conn, ws: ws}
  end

  defp token!(ws, perms, role) do
    raw = "lv-revoke-" <> Ecto.UUID.generate()
    {:ok, tok} = Auth.create_token(raw, "lv-revoke", "production", perms, ws.id)

    case Tenancy.Auth.membership(tok, ws.id) do
      nil -> {:ok, _} = Tenancy.Auth.create_membership(ws.id, tok.id, role)
      _ -> :ok
    end

    {raw, tok}
  end

  test "revoking the token closes an open Studio LiveView", %{conn: conn, ws: ws} do
    {raw, tok} = token!(ws, ["read", "write"], "member")
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    {:ok, view, _} = live(conn, "/w/#{ws.slug}/p/default/d/production/studio")

    {:ok, _} = Auth.revoke_token(tok)

    assert_redirect(view, "/login", 2_000)
  end

  test "revoking the token closes an open scoped admin LiveView", %{conn: conn, ws: ws} do
    {raw, tok} = token!(ws, ["read", "write", "admin"], "admin")
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    {:ok, view, _} = live(conn, "/w/#{ws.slug}/p/default/studio/settings")

    {:ok, _} = Auth.revoke_token(tok)

    assert_redirect(view, "/login", 2_000)
  end

  test "revoking a bearer that failed the admin gate keeps the account view open", %{
    conn: conn,
    ws: ws
  } do
    {raw, token} = token!(ws, ["read"], "member")
    refute Tenancy.Auth.workspace_admin?(token, ws.id)

    {:ok, user} =
      Accounts.register_user(%{email: "revocation-admin@example.com", password: "test-password"})

    {:ok, _} = Tenancy.Auth.create_membership(ws.id, user.id, "admin", "user")
    {:ok, account_session} = Accounts.create_user_session_token(user)

    conn =
      Plug.Test.init_test_session(conn, %{"api_token" => raw, "user_session" => account_session})

    {:ok, view, _} = live(conn, "/w/#{ws.slug}/p/default/studio/settings")

    assert {:ok, _} = Auth.revoke_token(token)
    assert :sys.get_state(view.pid).socket.assigns.current_user.id == user.id
  end

  test "a mount refuses a bearer revoked during its verification", %{ws: ws} do
    {raw, token} = token!(ws, ["read", "write"], "member")
    {:ok, session_id} = Auth.create_token_session(raw, token)
    handler = {__MODULE__, self()}
    Process.put(handler, token)

    :ok =
      :telemetry.attach(
        handler,
        [:barkpark, :repo, :query],
        &__MODULE__.revoke_after_verification/4,
        handler
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    socket = %Phoenix.LiveView.Socket{
      endpoint: @endpoint,
      transport_pid: self(),
      private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}, live_temp: %{}},
      assigns: %{__changed__: %{}, flash: %{}}
    }

    result =
      BarkparkWeb.LiveAuth.on_mount(
        :fetch_api_token,
        %{"workspace_slug" => ws.slug},
        %{"api_token_session" => session_id},
        socket
      )

    assert_received :revoked_during_verification
    assert {:halt, %{redirected: {:redirect, %{to: "/login"}}}} = result
  end

  def revoke_after_verification(_event, _measurements, metadata, handler) do
    case metadata do
      %{source: "api_tokens", query: "SELECT " <> _, result: {:ok, %{num_rows: 1}}} ->
        if token = Process.delete(handler) do
          {:ok, _} = Auth.revoke_token(token)
          send(self(), :revoked_during_verification)
        end

      _ ->
        :ok
    end
  end

  test "a live token's Studio socket stays up (control)", %{conn: conn, ws: ws} do
    {raw, _tok} = token!(ws, ["read", "write"], "member")
    conn = Plug.Test.init_test_session(conn, %{"api_token" => raw})
    {:ok, view, _} = live(conn, "/w/#{ws.slug}/p/default/d/production/studio")

    assert render(view) =~ "studio"
    assert Process.alive?(view.pid)
  end
end
