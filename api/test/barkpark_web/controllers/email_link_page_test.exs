defmodule BarkparkWeb.EmailLinkPageTest do
  @moduledoc """
  The page an emailed sign-in link opens, `/auth/magic/:token`.

    * Opening it changes nothing. The button on it uses the link and signs in.
    * Signing in takes the browser to an address without the link, so Reload
      and Back work. What a first sign-in reset is told once.
  """
  use BarkparkWeb.ConnCase, async: true

  import Barkpark.AccountsFixtures
  import Barkpark.TotpTestHelper
  import Ecto.Query

  alias Barkpark.{Accounts, Repo}
  alias Barkpark.Accounts.{User, UserEmailToken, UserSession}

  @refusal "This sign-in link is invalid or has expired"
  @panel "/w/default/p/default/studio/ecosystem-panel"

  defp email, do: "page-#{System.unique_integer([:positive])}@example.com"

  defp account!(:confirmed), do: register_user(email())
  defp account!(:unconfirmed), do: register_unconfirmed_user(email())

  defp link!(user) do
    {:ok, token, _user} = Accounts.build_login_token(user.email)
    "/auth/magic/" <> token
  end

  # The account, its sessions and its links, row by row.
  defp rows(user) do
    {Repo.get!(User, user.id),
     Repo.all(from s in UserSession, where: s.user_id == ^user.id, order_by: s.id),
     Repo.all(from t in UserEmailToken, where: t.user_id == ^user.id, order_by: t.id)}
  end

  defp next(conn, path), do: conn |> recycle_scoped() |> get(path)

  # Presses the page's button as a browser does: its action, its CSRF token and
  # the cookie the page set.
  defp press_button(page) do
    html = html_response(page, 200)
    [_, action] = Regex.run(~r/<form[^>]* action="(\/auth\/magic\/[^"]+)"/, html)
    [_, csrf] = Regex.run(~r/<input[^>]*name="_csrf_token"[^>]* value="([^"]+)"/, html)

    page
    |> recycle_scoped()
    |> put_private(:plug_skip_csrf_protection, false)
    |> post(action, %{"_csrf_token" => csrf})
  end

  describe "opening the link" do
    for kind <- [:confirmed, :unconfirmed],
        {name, method, times} <- [{"once", :get, 1}, {"ten times", :get, 10}, {"HEAD", :head, 3}] do
      @kind kind
      @method method
      @times times

      test "#{name} changes nothing, and the button then signs in (#{kind} account)" do
        user = account!(@kind)
        {:ok, _session} = Accounts.create_user_session_token(user)
        link = link!(user)
        before = rows(user)

        for _ <- 1..@times do
          conn = dispatch(scoped_conn(), @endpoint, @method, link)
          assert conn.status == 200
          refute get_session(conn, "user_session")
        end

        assert rows(user) == before
        {_user, [_session], [_link]} = before

        signed_in = scoped_conn() |> get(link) |> press_button()
        assert is_binary(get_session(signed_in, "user_session"))
        {now, _sessions, links} = rows(user)
        assert now.confirmed_at
        assert links == []
      end
    end

    test "is neither stored by the browser nor named to another site" do
      conn = get(scoped_conn(), link!(account!(:confirmed)))

      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
    end

    test "shows the page in Norwegian for a Norwegian browser" do
      html =
        scoped_conn()
        |> put_req_header("accept-language", "nb-NO,nb;q=0.9")
        |> get(link!(account!(:confirmed)))
        |> html_response(200)

      assert html =~ "Klikk nedenfor for å logge inn. Lenken virker én gang."
      assert html =~ ~r{<button[^>]*>Logg inn</button>}
    end

    test "says the same for a link that was used or never existed" do
      user = account!(:confirmed)
      used = link!(user)
      assert redirected_to(post(scoped_conn(), used)) == "/studio"

      for link <- [link!(user), used, "/auth/magic/never-issued"] do
        html = scoped_conn() |> get(link) |> html_response(200)
        assert html =~ "Click below to sign in. The link works once."
        assert html =~ ~s(action="#{link}")
      end
    end
  end

  describe "the button" do
    test "needs the CSRF token of the page; without it nothing changes" do
      user = account!(:unconfirmed)
      link = link!(user)
      before = rows(user)
      page = get(scoped_conn(), link)

      assert_error_sent(403, fn ->
        page
        |> recycle_scoped()
        |> put_private(:plug_skip_csrf_protection, false)
        |> post(link)
      end)

      assert rows(user) == before
      assert is_binary(page |> press_button() |> get_session("user_session"))
    end

    test "gives the same answer for a link that was used and one that never existed" do
      used = link!(account!(:confirmed))
      assert redirected_to(post(scoped_conn(), used)) == "/studio"

      for link <- [used, "/auth/magic/never-issued"] do
        page = get(scoped_conn(), link)
        refused = press_button(page)

        assert redirected_to(refused) == "/login/magic"
        refute get_session(refused, "user_session")
        assert refused |> next("/login/magic") |> html_response(200) =~ @refusal
      end
    end
  end

  describe "after signing in" do
    test "a confirmed account is on its way, away from the link" do
      signed_in = scoped_conn() |> get(link!(account!(:confirmed))) |> press_button()

      assert redirected_to(signed_in) == "/studio"
    end

    test "what a first sign-in reset is told once; Reload and Back go on to Studio" do
      login = get(scoped_conn(), "/login?" <> URI.encode_query(%{"return_to" => @panel}))
      signed_in = login |> next(link!(account!(:unconfirmed))) |> press_button()
      assert redirected_to(signed_in) == "/login/account-reset"

      told = next(signed_in, "/login/account-reset")
      html = html_response(told, 200)
      assert html =~ "Your email is confirmed"
      assert html =~ ~s(href="#{@panel}")
      refute html =~ "/auth/magic/"
      assert get_resp_header(told, "cache-control") == ["no-store"]

      again = next(told, "/login/account-reset")
      assert redirected_to(again) == "/studio"
      assert is_binary(get_session(again, "user_session"))
    end

    test "the reset page is only for the person it was reset for" do
      assert redirected_to(get(scoped_conn(), "/login/account-reset")) == "/studio"
    end

    test "the two-step page is on its own address and can be reloaded" do
      user = account!(:confirmed)
      secret = Accounts.totp_secret()
      {:ok, _user, _codes} = Accounts.enable_totp(user, secret, totp_code_stable!(secret))

      login = get(scoped_conn(), "/login?" <> URI.encode_query(%{"return_to" => @panel}))
      pending = login |> next(link!(user)) |> press_button()
      assert redirected_to(pending) == "/login/mfa"
      refute get_session(pending, "user_session")

      page = next(pending, "/login/mfa")
      assert html_response(page, 200) =~ "Two-step verification"
      page = next(page, "/login/mfa")
      html = html_response(page, 200)
      assert html =~ "Two-step verification"
      assert html =~ ~s(value="#{@panel}")

      signed_in =
        page
        |> recycle_scoped()
        |> post("/login/mfa", %{"code" => totp_code_stable!(secret), "return_to" => @panel})

      assert redirected_to(signed_in) == @panel
      assert is_binary(get_session(signed_in, "user_session"))
      assert redirected_to(next(signed_in, "/login/mfa")) == "/studio"
    end

    test "the two-step page without a sign-in waiting for its code goes to /login" do
      assert redirected_to(get(scoped_conn(), "/login/mfa")) == "/login"
    end
  end
end
