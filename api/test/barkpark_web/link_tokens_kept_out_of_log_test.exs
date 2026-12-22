defmodule BarkparkWeb.LinkTokensKeptOutOfLogTest do
  @moduledoc """
  The emailed reset and confirm links, and the magic sign-in link, carry their
  token in the path: `/auth/reset/<token>`, `/auth/confirm/<token>`,
  `/auth/magic/<token>`. Whoever reads the request log could use a logged
  token, so these routes are `log: false` (`BarkparkWeb.Endpoint.request_log_level/1`
  then drops Phoenix's `GET /path` and `Sent 200` lines), and the browser
  rate-limit shadow line names the route, not the path.

  Each test also makes one logged request first, so a log that captured
  nothing cannot pass.

  `async: false`: the Logger level and the rate limits are global.
  """
  use BarkparkWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Barkpark.RateLimiterSandbox

  alias Barkpark.Accounts

  setup do
    previous = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous) end)

    {:ok, user} =
      Accounts.register_user(%{
        email: "log-#{System.unique_integer([:positive])}@example.com",
        password: "correct-horse-battery"
      })

    %{user: user}
  end

  test "a reset link's token never reaches the log, shown or submitted", %{user: user} do
    {:ok, raw} = Accounts.build_email_token(user, "reset")

    log =
      capture_log(fn ->
        get(scoped_conn(), "/login/reset")
        assert get(scoped_conn(), "/auth/reset/#{raw}").status == 200

        conn = post(scoped_conn(), "/auth/reset/#{raw}", %{"password" => "a-brand-new-password"})
        assert redirected_to(conn) == "/login"
      end)

    assert log =~ "GET /login/reset"
    refute log =~ raw
  end

  test "a confirm link's token never reaches the log, shown or submitted", %{user: user} do
    {:ok, raw} = Accounts.build_email_token(user, "confirm")

    log =
      capture_log(fn ->
        get(scoped_conn(), "/login")
        assert get(scoped_conn(), "/auth/confirm/#{raw}").status == 200
        assert post(scoped_conn(), "/auth/confirm/#{raw}") |> html_response(200) =~ "confirmed"
      end)

    assert log =~ "GET /login"
    refute log =~ raw
  end

  test "a sign-in link's token never reaches the log, shown or used", %{user: user} do
    {:ok, raw} = Accounts.build_email_token(user, "login")

    log =
      capture_log(fn ->
        get(scoped_conn(), "/login/magic")
        assert get(scoped_conn(), "/auth/magic/#{raw}").status == 200
        assert redirected_to(post(scoped_conn(), "/auth/magic/#{raw}")) == "/login/account-reset"
        assert redirected_to(post(scoped_conn(), "/auth/magic/#{raw}")) == "/login/magic"
      end)

    assert log =~ "GET /login/magic"
    refute log =~ raw
  end

  describe "the browser rate-limit shadow line" do
    setup :reset_rate_limiter!

    setup do
      :ets.delete_all_objects(:barkpark_rate_limiter)
      original = Application.get_env(:barkpark, :rate_limits)
      on_exit(fn -> Application.put_env(:barkpark, :rate_limits, original) end)

      Application.put_env(
        :barkpark,
        :rate_limits,
        Keyword.merge(original || [], browser_per_minute: 1, browser_enabled: true)
      )

      :ok
    end

    test "names the route of a link, never its token", %{user: user} do
      {:ok, raw} = Accounts.build_email_token(user, "login")

      log =
        capture_log(fn ->
          for _ <- 1..3, do: get(scoped_conn(), "/auth/magic/#{raw}")
        end)

      assert log =~ "would_429"
      assert log =~ "path=/auth/magic/:token"
      refute log =~ raw
    end
  end
end
