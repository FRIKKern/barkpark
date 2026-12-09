defmodule BarkparkWeb.Studio.StudioTokenSignOutTest do
  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Barkpark.TotpTestHelper, only: [totp_code_stable!: 1]

  alias Barkpark.{Accounts, Auth, Content, Repo, Tenancy}
  alias Barkpark.Auth.TokenSession

  @dataset "production"
  @type_name "sign_out_article"
  @doc_id "sign-out-article"
  @redirect_timeout 5_000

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

    {:ok, signed_in: signed_in, path: path, raw: raw, token: token, workspace: workspace}
  end

  test "signing out in another request stops the open editor from saving", ctx do
    {:ok, view, _} = live(recycle_scoped(ctx.signed_in), ctx.path)
    render_async(view, 5_000)
    type_title(view, "Before sign-out")
    settle_editor_save(view)
    assert stored_title() == "Before sign-out"

    Process.flag(:trap_exit, true)
    signed_out = ctx.signed_in |> recycle_scoped() |> post("/logout")
    assert signed_out.status == 302

    assert %{"error" => "You were signed out — sign in again"} =
             assert_redirect(view, "/login", @redirect_timeout)

    assert_edit_refused(view, "After sign-out")
    assert stored_title() == "Before sign-out"
  end

  test "account sign-in retires the token session and blocks an old editor after logout", ctx do
    token_session = get_session(ctx.signed_in, "api_token_session")
    {:ok, view, _} = live(recycle_scoped(ctx.signed_in), ctx.path)
    stale_render = get(recycle_scoped(ctx.signed_in), ctx.path)
    render_async(view, 5_000)
    type_title(view, "Before account sign-in")
    settle_editor_save(view)
    assert stored_title() == "Before account sign-in"

    {pending, recovery_code} = begin_account_sign_in(ctx, recycle_scoped(ctx.signed_in))
    assert {:ok, _, _} = Auth.verify_token_session(token_session)

    Process.flag(:trap_exit, true)

    signed_in =
      pending
      |> recycle_scoped()
      |> post("/login/mfa", %{"recovery_code" => recovery_code, "return_to" => ctx.path})

    assert redirected_to(signed_in, 302) == ctx.path
    assert get_session(signed_in, "user_session")

    assert %{"error" => "You were signed out — sign in again"} =
             assert_redirect(view, "/login", @redirect_timeout)

    assert signed_in |> recycle_scoped() |> post("/logout") |> redirected_to(302)

    assert_edit_refused(view, "After account logout")
    assert stored_title() == "Before account sign-in"
    assert :error = Auth.verify_token_session(token_session)
    assert {:error, {:redirect, %{to: "/login"}}} = live(stale_render)
  end

  unless System.get_env("BP_STUDIO_BROWSER_TEST") == "1" do
    @tag skip: "Set BP_STUDIO_BROWSER_TEST=1 and install Playwright to run the browser test"
  end

  @tag :studio_browser
  test "the browser receives the sign-out flash while its LiveView handles logout", ctx do
    server = start_supervised!({Bandit, plug: @endpoint, ip: {127, 0, 0, 1}, port: 0})
    assert {:ok, {_, port}} = ThousandIsland.listener_info(server)

    handler = {__MODULE__, self()}

    :ok =
      :telemetry.attach(
        handler,
        [:phoenix, :live_view, :mount, :stop],
        &__MODULE__.report_browser_mount/4,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    script = Path.expand("../../../support/studio_token_sign_out_browser.mjs", __DIR__)

    browser =
      Port.open({:spawn_executable, System.find_executable("node")}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: [script, "http://localhost:#{port}", ctx.path]
      ])

    try do
      session = fetch_cookies(recycle_scoped(ctx.signed_in)).req_cookies
      assert Port.command(browser, Jason.encode!(session) <> "\n")

      assert_receive {^browser, {:data, output}}, 15_000
      assert output == "joined\n", output
      assert_receive {:browser_mount, view, transport}
      assert :ok = :sys.suspend(view)

      try do
        assert redirected_to(post(recycle_scoped(ctx.signed_in), "/logout"), 302)

        # The PubSub broadcast and this system message come from the same
        # process. The transport handles the broadcast before replying.
        try do
          :sys.get_state(transport)
        catch
          :exit, {reason, _} when reason in [:noproc, :normal, :shutdown] -> :closed
          :exit, {{:shutdown, :disconnected}, _} -> :closed
        end
      after
        if Process.alive?(view), do: :sys.resume(view)
      end

      assert browser_output(browser) == {0, ""}
    after
      if Port.info(browser), do: Port.close(browser)
    end
  end

  def report_browser_mount(
        _event,
        _measurements,
        %{socket: %{view: BarkparkWeb.Studio.DeskLive, transport_pid: transport}},
        test
      )
      when is_pid(transport),
      do: send(test, {:browser_mount, self(), transport})

  def report_browser_mount(_event, _measurements, _metadata, _test), do: :ok

  defp browser_output(browser, output \\ "") do
    receive do
      {^browser, {:data, data}} -> browser_output(browser, output <> data)
      {^browser, {:exit_status, status}} -> {status, output}
    after
      20_000 -> flunk("Playwright did not finish: #{output}")
    end
  end

  test "a stale editor cannot reconnect after sign-out", ctx do
    rendered = get(recycle_scoped(ctx.signed_in), ctx.path)
    assert html_response(rendered, 200)
    assert ctx.signed_in |> recycle_scoped() |> post("/logout") |> redirected_to(302)

    assert {:error, {:redirect, %{to: "/login", flash: flash}}} = live(rendered)

    assert %{"error" => "You were signed out — sign in again"} =
             Phoenix.LiveView.Utils.verify_flash(@endpoint, flash)
  end

  test "sign-out closes a tab whose cookie still carries the old transport id", ctx do
    session_id = get_session(ctx.signed_in, "api_token_session")

    old_session = %{
      "api_token_session" => session_id,
      "live_socket_id" => "user_socket:token_session:" <> TokenSession.hash_token(session_id)
    }

    conn = Plug.Test.init_test_session(scoped_conn(), old_session)
    {:ok, view, _} = live(conn, ctx.path)
    render_async(view, 5_000)

    assert ctx.signed_in |> recycle_scoped() |> post("/logout") |> redirected_to(302)

    assert %{"error" => "You were signed out — sign in again"} =
             assert_redirect(view, "/login", @redirect_timeout)
  end

  test "sign-out closes an editor using a legacy bearer cookie", ctx do
    legacy = Plug.Test.init_test_session(scoped_conn(), %{"api_token" => ctx.raw})
    {:ok, view, _} = live(legacy, ctx.path)
    render_async(view, 5_000)
    type_title(view, "Legacy editor")
    settle_editor_save(view)
    assert stored_title() == "Legacy editor"

    topic = "live_auth:legacy_token:" <> Auth.ApiToken.hash_token(ctx.raw)
    assert :ok = @endpoint.subscribe(topic)

    assert redirected_to(post(legacy, "/logout"), 302)
    assert_received %Phoenix.Socket.Broadcast{topic: ^topic, event: "signed_out"}

    assert %{"error" => "You were signed out — sign in again"} =
             assert_redirect(view, "/login", @redirect_timeout)

    assert {:ok, _} = Auth.verify_token(ctx.raw)
  end

  test "password and MFA sign-in replace expired browser token credentials", ctx do
    session_id = get_session(ctx.signed_in, "api_token_session")
    hash = TokenSession.hash_token(session_id)
    expired_at = DateTime.add(DateTime.utc_now(), -1, :second)

    assert {1, _} =
             Repo.update_all(from(s in TokenSession, where: s.session_hash == ^hash),
               set: [expires_at: expired_at]
             )

    assert :error = Auth.verify_token_session(session_id)

    conn =
      scoped_conn()
      |> Plug.Test.init_test_session(Map.put(get_session(ctx.signed_in), "api_token", ctx.raw))

    {pending, recovery_code} = begin_account_sign_in(ctx, conn)
    assert get_session(pending, "api_token_session") == session_id

    signed_in =
      pending
      |> recycle_scoped()
      |> post("/login/mfa", %{"recovery_code" => recovery_code, "return_to" => ctx.path})

    assert redirected_to(signed_in, 302) == ctx.path
    assert {:ok, view, _} = live(recycle_scoped(signed_in), ctx.path)
    render_async(view, 5_000)
    refute get_session(signed_in, "api_token_session")
    refute get_session(signed_in, "api_token")
    refute get_session(signed_in, "live_socket_id")

    # An account session minted by another sign-in door can still share an
    # older cookie with the expired token session.
    mixed_session = %{
      "user_session" => get_session(signed_in, "user_session"),
      "api_token_session" => session_id
    }

    assert {:ok, mixed_view, _} =
             live(Plug.Test.init_test_session(scoped_conn(), mixed_session), ctx.path)

    render_async(mixed_view, 5_000)
  end

  test "sign-out leaves a separate sign-in with the same token connected", ctx do
    other_session = post(scoped_conn(), "/login", %{"token" => ctx.raw})
    {:ok, other_view, _} = live(recycle_scoped(other_session), ctx.path)
    render_async(other_view, 5_000)

    assert ctx.signed_in |> recycle_scoped() |> post("/logout") |> redirected_to(302)
    type_title(other_view, "Still signed in")
    settle_editor_save(other_view)

    assert stored_title() == "Still signed in"
  end

  test "revoking the bearer closes its browser token sessions", ctx do
    other_session = post(scoped_conn(), "/login", %{"token" => ctx.raw})
    {:ok, first, _} = live(recycle_scoped(ctx.signed_in), ctx.path)
    {:ok, second, _} = live(recycle_scoped(other_session), ctx.path)
    render_async(first, 5_000)
    render_async(second, 5_000)

    assert {:ok, _} = Auth.revoke_token(ctx.token)

    for view <- [first, second] do
      assert %{"error" => "Your access token was revoked — sign in again"} =
               assert_redirect(view, "/login", @redirect_timeout)
    end
  end

  test "sign-out notifies the view without disconnecting its transport", ctx do
    session_id = get_session(ctx.signed_in, "api_token_session")
    hash = TokenSession.hash_token(session_id)
    topic = "live_auth:token_session:" <> hash
    old_transport_topic = "user_socket:token_session:" <> hash
    refute get_session(ctx.signed_in, "live_socket_id")
    assert :ok = @endpoint.subscribe(topic)
    assert :ok = @endpoint.subscribe(old_transport_topic)

    assert ctx.signed_in |> recycle_scoped() |> post("/logout") |> redirected_to(302)

    assert_received %Phoenix.Socket.Broadcast{topic: ^topic, event: "signed_out"}
    refute_received %Phoenix.Socket.Broadcast{topic: ^old_transport_topic, event: "disconnect"}
  end

  test "the expiry sweep signs out an editor whose token session expired", ctx do
    {:ok, view, _} = live(recycle_scoped(ctx.signed_in), ctx.path)
    render_async(view, 5_000)

    assert %{deleted: 1} =
             Auth.TokenSessionSweeper.sweep(DateTime.add(DateTime.utc_now(), 31, :day))

    assert %{"error" => "You were signed out — sign in again"} =
             assert_redirect(view, "/login", @redirect_timeout)
  end

  defp begin_account_sign_in(ctx, conn) do
    password = "correct-horse-battery"

    {:ok, user} =
      Accounts.register_user(%{email: "studio-sign-out@example.com", password: password})

    {:ok, _} = Tenancy.Auth.create_membership(ctx.workspace.id, user.id, "admin", "user")
    secret = NimbleTOTP.secret()

    {:ok, _, [recovery_code | _]} =
      Accounts.enable_totp(user, secret, totp_code_stable!(secret))

    pending =
      post(conn, "/login/account", %{
        "email" => user.email,
        "password" => password,
        "return_to" => ctx.path
      })

    assert html_response(pending, 200) =~ "Two-step verification"
    {pending, recovery_code}
  end

  defp type_title(view, title) do
    view |> form("#editor-form") |> render_change(%{"doc" => %{"title" => title}})
  end

  defp settle_editor_save(view) do
    # A save schedules a refresh that can start new pane reads after render_async/2.
    # Run it now so the reads return the shared sandbox checkout before the view exits.
    send(view.pid, :desk_refresh)
    BarkparkWeb.LiveSettle.settle!(view, barrier: &render_async(&1, 5_000))
  end

  defp assert_edit_refused(view, title) do
    result =
      try do
        type_title(view, title)
      catch
        :exit, {reason, _} when reason in [:noproc, :normal, :shutdown] -> :closed
      end

    assert result == :closed or match?({:error, {:redirect, %{to: "/login"}}}, result)
  end

  defp stored_title do
    {document, true, _} = Content.fetch_doc_with_draft(@type_name, @doc_id, @dataset)
    document.title
  end
end
