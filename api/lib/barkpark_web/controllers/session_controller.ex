defmodule BarkparkWeb.SessionController do
  @moduledoc """
  Browser-facing session controller. Lets a human paste their raw API
  token via `GET /login`, mints a revocable `Barkpark.Auth.TokenSession` on
  success and stores only its opaque id in `session["api_token_session"]`,
  and clears it via `POST /logout`.

  This is the canonical browser entry point for admin LiveViews; see
  `BarkparkWeb.LiveAuth` for the on_mount that consumes the session key.

  Ruling #16 rework half (task-57f23825b18ab55d): a cookie minted BEFORE this
  change still carries the raw token directly under the legacy
  `session["api_token"]` key and keeps working until it expires or the user
  signs out — `Barkpark.Auth.resolve_session_credential/2` is the one place
  that tolerates both shapes.
  """
  use BarkparkWeb, :controller

  alias Barkpark.Accounts.NotificationWithhold
  alias Barkpark.Sso.LoginOptions
  alias BarkparkWeb.LoginReturn
  alias BarkparkWeb.SessionIssuer

  @default_return_to "/studio"

  # Set by the sign-in that reset the account, read once by `account_reset/2`:
  # where the person goes next.
  @account_reset_key "account_reset_return_to"

  plug(:put_signin_locale)

  def new(conn, params) do
    return_to = sanitize_return_to(params["return_to"])

    # The Cloud ticket and the magic link come back on a new request with no
    # form, so they read return_to from the session (BarkparkWeb.LoginReturn).
    conn
    |> clear_stale_token_session()
    |> LoginReturn.remember(params["return_to"])
    |> render(:new, new_assigns(return_to))
  end

  defp clear_stale_token_session(conn) do
    with id when is_binary(id) and id != "" <- get_session(conn, "api_token_session"),
         :error <- Barkpark.Auth.verify_token_session(id) do
      SessionIssuer.clear_token_session(conn)
    else
      _ -> conn
    end
  end

  # The sign-in pages have no workspace of their own. Their language, in order
  # (lead ruling, run 8):
  #   1. the browser's Accept-Language (nb, no, nn → nb-NO);
  #   2. otherwise English. Never the Default workspace's locale.
  # A `return_to` into `/w/<slug>/…` does NOT pick the language (#22942): the
  # caller is anonymous, and answering in that workspace's locale told them
  # whether the slug exists. The workspace speaks its locale after sign-in.
  # Every action here renders or flashes, so the plug runs for all of them.
  defp put_signin_locale(conn, _opts) do
    (BarkparkWeb.AcceptLanguage.locale(conn) || Barkpark.Tenancy.default_locale())
    |> BarkparkWeb.StudioLocale.put_named()

    conn
  end

  def create(conn, %{"token" => raw_token} = params) when is_binary(raw_token) do
    return_to = sanitize_return_to(params["return_to"])
    trimmed = String.trim(raw_token)

    with {:ok, api_token} <- Barkpark.Auth.verify_token(trimmed),
         nil <- tasks_token_refusal(conn, api_token, return_to),
         nil <- SessionIssuer.policy_refusal(conn, token_owner(api_token), "api_token"),
         {:ok, session_id} <- Barkpark.Auth.create_token_session(trimmed, api_token) do
      sign_in_token_session(conn, session_id, return_to)
    else
      %Plug.Conn{} = refused ->
        refused

      _ ->
        conn
        |> put_flash(:error, gettext("Invalid API token."))
        |> render(:new, new_assigns(return_to))
    end
  end

  def create(conn, _params) do
    conn
    |> put_flash(:error, gettext("Token is required."))
    |> render(:new, new_assigns(@default_return_to))
  end

  defp sign_in_token_session(conn, session_id, return_to) do
    conn
    |> LoginReturn.forget()
    |> configure_session(renew: true)
    |> put_session("api_token_session", session_id)
    |> delete_session("live_socket_id")
    |> delete_session("api_token")
    |> put_flash(:info, gettext("Signed in."))
    |> redirect(to: return_to)
  end

  # A `["read","tasks"]` builder token moves tasks through the API and nothing
  # else (gh-36514). In Studio the reader arm would let it write comments and
  # readerWrites types, so it never gets a Studio session.
  defp tasks_token_refusal(conn, api_token, return_to) do
    if BarkparkWeb.Plugs.TasksScope.scoped?(api_token) do
      conn
      |> put_status(403)
      |> put_flash(:error, BarkparkWeb.Plugs.TasksScope.studio_refusal())
      |> render(:new, new_assigns(return_to))
    end
  end

  defp token_owner(%{owner_user_id: id}) when is_binary(id), do: Barkpark.Accounts.get_user(id)
  defp token_owner(_api_token), do: nil

  # Every render of :new carries the same assign set — error re-renders must
  # not lose the cloud button or the host line.
  defp new_assigns(return_to) do
    buttons = sso_buttons(return_to)

    [
      return_to: return_to,
      page_title: gettext("Sign in"),
      instance_host: instance_host(),
      cloud_login_href: cloud_login_href(),
      sso_buttons: buttons,
      sso_lead: Enum.any?(buttons, & &1.sso_only),
      sso_routing: LoginOptions.routing?(),
      passkey: LoginOptions.passkeys?()
    ]
  end

  # task-9963609c3ef5276f: one button per active connection when exactly one
  # org has SSO (Barkpark.Sso.LoginOptions decides). Each href keeps the
  # page's return_to. An org with both an OIDC and a SAML connection gets the
  # protocol in the SAML label so the two buttons differ.
  defp sso_buttons(return_to) do
    buttons = LoginOptions.buttons()
    both? = buttons |> Enum.map(& &1.protocol) |> Enum.uniq() |> length() > 1

    Enum.map(buttons, fn b ->
      %{
        href: sso_href(b.start_path, return_to),
        label: sso_label(b.provider, both? and b.protocol == :saml),
        protocol: b.protocol,
        provider: b.provider,
        sso_only: b.sso_only
      }
    end)
  end

  defp sso_label(:microsoft, false), do: gettext("Sign in with Microsoft")
  defp sso_label(:microsoft, true), do: gettext("Sign in with Microsoft (SAML)")
  defp sso_label(_generic, false), do: gettext("Sign in with single sign-on")
  defp sso_label(_generic, true), do: gettext("Sign in with single sign-on (SAML)")

  # /studio is where every SSO callback lands by default, so it needs no query.
  defp sso_href(start_path, @default_return_to), do: start_path

  defp sso_href(start_path, return_to),
    do: start_path <> "?" <> URI.encode_query(%{"return_to" => return_to})

  defp instance_host, do: URI.parse(BarkparkWeb.Endpoint.url()).host

  # "Log in with Barkpark Cloud": on a cloud-managed instance (runtime env
  # BARKPARK_CLOUD_URL → :cloud_login_url), deep-link to the control plane's
  # SPA carrying THIS instance's public origin. The SPA matches the origin
  # against the signed-in user's own fleet and round-trips a login ticket to
  # /login/ticket/:t — authorization stays entirely on the cloud's
  # studio-link route, so the href carries no secret. nil → no button.
  defp cloud_login_href do
    case Application.get_env(:barkpark, :cloud_login_url) do
      url when is_binary(url) and url != "" ->
        String.trim_trailing(url, "/") <>
          "/#/instance-login?url=" <> URI.encode_www_form(BarkparkWeb.Endpoint.url())

      _ ->
        nil
    end
  end

  @doc """
  Consume a single-use login ticket (dwb-7 "Studio one-click entry").

  `GET /login/ticket/:ticket` — atomically consumes the ticket (single-use +
  60s TTL, enforced in `Barkpark.Auth.consume_login_ticket/1`), mints a
  `Barkpark.Auth.TokenSession` for the bound RAW api_token exactly like
  `create/2` does for a pasted token, and redirects to the path `/login`
  stored in the session (`BarkparkWeb.LoginReturn`), else `/studio`. One
  click, no paste, works from a fresh browser.

  Consuming on GET is the magic-link tradeoff: mitigated by single-use + short
  TTL + `Cache-Control: no-store` (no proxy/history reuse) + `Referrer-Policy:
  no-referrer` (the ticket URL never leaks as a Referer to /studio). Every
  failure kind (unknown / used / expired) yields the SAME friendly flash — no
  oracle.
  """
  def ticket(conn, %{"ticket" => raw_ticket}) when is_binary(raw_ticket) do
    conn = no_store(conn)

    case Barkpark.Auth.consume_login_ticket(raw_ticket) do
      # USER-shaped ticket (cloud-identity-studio-handoff): the Barkpark Cloud
      # owner lands signed in AS their cloud account. JIT-provision mirrors
      # SSO (find-or-create by email); the Default-workspace OWNER grant is
      # legitimate because minting required the instance ADMIN token, and the
      # control plane only mints for the instance's own team.
      {:ok, {:user, email, _admin_token, role}} ->
        user = Barkpark.Sso.find_or_create_user(email)
        Barkpark.Auth.CloudSeat.ensure_default_membership(user, role)

        if refused = SessionIssuer.policy_refusal(conn, user, "cloud") do
          refused
        else
          mint_user_session(conn, user, LoginReturn.path(conn), [])
        end

      {:ok, raw_api_token} when is_binary(raw_api_token) ->
        with {:ok, api_token} <- Barkpark.Auth.verify_token(raw_api_token),
             nil <- tasks_token_refusal(conn, api_token, LoginReturn.path(conn)),
             nil <- SessionIssuer.policy_refusal(conn, token_owner(api_token), "api_token") do
          {:ok, session_id} = Barkpark.Auth.create_token_session(raw_api_token, api_token)

          sign_in_token_session(conn, session_id, LoginReturn.path(conn))
        else
          %Plug.Conn{} = refused ->
            refused

          {:error, :unauthorized} ->
            conn
            |> put_flash(:error, gettext("This sign-in link is invalid or has expired."))
            |> redirect(to: LoginReturn.login_path(conn))
        end

      {:error, :invalid} ->
        conn
        |> put_flash(:error, gettext("This sign-in link is invalid or has expired."))
        |> redirect(to: LoginReturn.login_path(conn))
    end
  end

  def ticket(conn, _params) do
    conn
    |> no_store()
    |> put_flash(:error, gettext("This sign-in link is invalid or has expired."))
    |> redirect(to: "/login")
  end

  @doc """
  Account sign-in (studio-user-login): email + password against the core auth
  system — the SAME `Accounts.get_user_by_email_and_password/2` the API login
  uses, so lockout and constant-time verification apply identically. A user
  with TOTP armed gets the second step (`mfa/2` below) via a short-lived
  pending marker in the session — the password is never round-tripped through
  the form. A factor-less user governed by a `require_mfa` org is blocked with
  enrolment guidance (the browser has no enrolment UI yet — that is the
  documented follow-up).
  """
  def account(conn, %{"email" => email, "password" => password} = params)
      when is_binary(email) and is_binary(password) and password != "" do
    return_to = sanitize_return_to(params["return_to"])

    case Barkpark.Accounts.get_user_by_email_and_password(email, password) do
      nil ->
        conn
        |> put_flash(:error, gettext("Email or password is incorrect."))
        |> render(:new, new_assigns(return_to))

      user ->
        complete_sign_in(conn, user, return_to, "password")
    end
  end

  # Email with no password (task-9963609c3ef5276f): an address on a verified
  # domain of an org with an active SSO connection goes to that org's IdP,
  # keeping return_to. This is the submit the login page's email routing makes
  # when it hides or empties the password field. Anything else still needs
  # both fields.
  def account(conn, %{"email" => email} = params) when is_binary(email) do
    return_to = sanitize_return_to(params["return_to"])

    case LoginOptions.route_for_email(email) do
      %{start_path: start_path} ->
        redirect(conn, to: sso_href(start_path, return_to))

      nil ->
        conn
        |> put_flash(:error, gettext("Email and password are required."))
        |> render(:new, new_assigns(return_to))
    end
  end

  def account(conn, params) do
    conn
    |> put_flash(:error, gettext("Email and password are required."))
    |> render(:new, new_assigns(sanitize_return_to(params["return_to"])))
  end

  @doc """
  `GET /login/account` sends the browser to `/login`. The form posts to this
  path, so after a failed sign-in the address bar shows it, and reloading the
  page used to answer 404. `return_to` is kept.
  """
  def account_page(conn, params) do
    case BarkparkWeb.ReturnTo.safe_path(params["return_to"]) do
      nil -> redirect(conn, to: "/login")
      path -> redirect(conn, to: "/login?" <> URI.encode_query(%{"return_to" => path}))
    end
  end

  # The shared post-authentication decision, reused by password (`account/2`)
  # AND magic-link (`magic_submit/2`) sign-in so both surfaces enforce the SAME second
  # factor — a magic link must never be a 2FA / org-MFA bypass. A TOTP-armed
  # user is routed to the second step (`mfa/2`); a governed factor-less user is
  # blocked with enrolment guidance (era-w2-org-require-mfa); otherwise the
  # session is minted directly.
  #
  # `method` names the door the user came through ("password" / "magic_link")
  # so the org allowed-auth-methods policy (era-bl-allowed-auth-methods) can
  # refuse it FIRST — before TOTP, before org-MFA, before any session token
  # exists. A refused method is a policy decision, not a credential failure,
  # so the flash says so instead of "email or password is incorrect".
  defp complete_sign_in(conn, user, return_to, method) do
    two_step_rule? = two_step_rule_applies?(user)

    cond do
      BarkparkWeb.SessionIssuer.auth_method_blocked?(user, method) ->
        conn
        |> put_flash(:error, BarkparkWeb.SessionIssuer.auth_method_message(method))
        |> render(:new, new_assigns(return_to))

      # An email link signs in confirmed accounts only. This one was left
      # unconfirmed by a rule that has changed since: ask for a new link.
      method == "magic_link" and is_nil(user.confirmed_at) and not two_step_rule? ->
        refuse_link(conn)

      user.totp_enabled ->
        conn
        |> put_session("studio_mfa_user", user.id)
        |> put_session("studio_mfa_at", System.system_time(:second))
        |> put_session("studio_mfa_method", method)
        |> second_step(return_to, method)

      # A passkey-only member presents the passkey at its own door (owner
      # ruling #14); a member with no factor enrols first.
      BarkparkWeb.SessionIssuer.org_factor_required?(user, :code_door) ->
        conn
        |> put_flash(
          :error,
          "Your organization requires a second factor: " <>
            BarkparkWeb.SessionIssuer.org_factor_hint(user) <> "."
        )
        |> render(:new, new_assigns(return_to))

      two_step_rule? ->
        conn
        |> put_flash(
          :error,
          "Your organization requires MFA. Enrol a factor first " <>
            "(POST /v1/auth/mfa/enroll or `bp auth mfa enroll`), then sign in again."
        )
        |> render(:new, new_assigns(return_to))

      true ->
        mint_user_session(conn, user, return_to, mfa_verified: false)
    end
  end

  # The browser leaves the link's address, so Reload and Back stay clear of the
  # used link. `LoginReturn` still holds the path for `mfa_page/2`.
  defp second_step(conn, _return_to, "magic_link"), do: redirect(conn, to: "/login/mfa")
  defp second_step(conn, return_to, _method), do: render_mfa(conn, return_to)

  defp render_mfa(conn, return_to),
    do: render(conn, :mfa, return_to: return_to, page_title: gettext("Two-step verification"))

  @doc """
  Magic-link sign-in — request it (`GET|POST /login/magic`). Browser twin of
  `POST /v1/auth/request-magic-link` (AuthController): the SAME anti-enumeration
  contract — whether or not the address has an account, the page shows the same
  confirmation. The emailed link is the same `/auth/magic/<token>` URL the JSON
  flow already sends (which `magic_form/2` below makes land in a browser).
  """
  def magic_request_form(conn, _params) do
    render(conn, :magic_request, page_title: gettext("Sign-in link"), sent: false)
  end

  def magic_request(conn, %{"email" => email}) when is_binary(email) do
    trimmed = String.trim(email)

    # Browser twin of AuthController.request_magic_link/2 — same three shapes,
    # same refusal to collapse a consented skip into a swallowed failure.
    case Barkpark.Accounts.build_login_token(trimmed) do
      {:ok, token, user} ->
        Barkpark.Accounts.UserNotifier.deliver_magic_link(
          user.email,
          BarkparkWeb.Endpoint.url() <> "/auth/magic/" <> token
        )

      :no_user ->
        NotificationWithhold.record("magic_link", :no_recipient_by_construction)

      {:error, changeset} ->
        NotificationWithhold.record("magic_link", :dispatch_crashed,
          user_id: Ecto.Changeset.get_field(changeset, :user_id),
          detail: "token_mint_failed"
        )
    end

    # The link lasts 15 minutes from now; so does the stored return_to.
    conn
    |> LoginReturn.refresh()
    |> render(:magic_request, page_title: gettext("Sign-in link"), sent: true)
  end

  def magic_request(conn, _params), do: redirect(conn, to: "/login/magic")

  @doc """
  Landing page for the sign-in link (`GET /auth/magic/:token`). Same shape as
  `confirm_form/2`: one button that POSTs to the same path. Opening the page, any
  number of times, changes nothing, and it looks the same for every token.
  """
  def magic_form(conn, %{"token" => token}) do
    conn
    |> no_store()
    |> render(:magic, page_title: gettext("Sign in"), token: token)
  end

  @doc """
  Magic-link sign-in — complete it (`POST /auth/magic/:token`), the only action
  that uses the link. Consumes the single-use login token (email possession = a
  factor), then rides the shared `complete_sign_in/4` decision so a TOTP-armed or
  org-governed user still meets the second factor. Every failure kind yields ONE
  generic flash (no oracle).

  The first sign-in on an unconfirmed account confirms and resets it
  (`Accounts.consume_login_token/2`). That person goes to `account_reset/2`,
  which says so, instead of straight to `return_to`.
  """
  def magic_submit(conn, %{"token" => token}) do
    conn = no_store(conn)

    case Barkpark.Accounts.consume_login_token(token, &email_link_resets?/1) do
      {:ok, user} ->
        complete_sign_in(conn, user, LoginReturn.path(conn), "magic_link")

      {:reset, user} ->
        conn
        |> assign(:account_reset, true)
        |> complete_sign_in(user, LoginReturn.path(conn), "magic_link")

      :error ->
        refuse_link(conn)
    end
  end

  defp refuse_link(conn) do
    conn
    |> put_flash(
      :error,
      gettext("This sign-in link is invalid or has expired — request a fresh one.")
    )
    |> redirect(to: "/login/magic")
  end

  @doc """
  What the first sign-in by email link reset, and a link to set a new password
  (`GET /login/account-reset`). Shown once, right after that sign-in; any other
  visit goes on to Studio.
  """
  def account_reset(conn, _params) do
    case get_session(conn, @account_reset_key) do
      return_to when is_binary(return_to) ->
        conn
        |> delete_session(@account_reset_key)
        |> no_store()
        |> render(:account_reset,
          page_title: gettext("Your email is confirmed"),
          return_to: return_to
        )

      _ ->
        redirect(conn, to: @default_return_to)
    end
  end

  defp email_link_resets?(user) do
    not SessionIssuer.auth_method_blocked?(user, "magic_link") and
      not two_step_rule_applies?(user)
  end

  # The browser's rule for members of an organization that requires two-step
  # sign-in. Decided here and nowhere else.
  defp two_step_rule_applies?(user), do: Barkpark.Tenancy.org_requires_mfa_for_user?(user.id)

  @doc """
  "Forgot password?" — browser twin of `POST /v1/auth/request-reset`
  (AuthController). Same anti-enumeration contract: whether or not the address
  has an account, the page shows the SAME confirmation. The emailed link is the
  same `/auth/reset/<token>` URL the API flow sends; `reset_form/2` below is
  what makes that link actually land somewhere in a browser.
  """
  def reset_request_form(conn, _params) do
    render(conn, :reset_request, page_title: gettext("Reset password"), sent: false)
  end

  def reset_request(conn, %{"email" => email}) when is_binary(email) do
    if user = Barkpark.Accounts.get_user_by_email(String.trim(email)) do
      {:ok, token} = Barkpark.Accounts.build_email_token(user, "reset")

      Barkpark.Accounts.UserNotifier.deliver_reset(
        user.email,
        BarkparkWeb.Endpoint.url() <> "/auth/reset/" <> token
      )
    else
      NotificationWithhold.record("reset", :no_recipient_by_construction)
    end

    render(conn, :reset_request, page_title: gettext("Reset password"), sent: true)
  end

  def reset_request(conn, _params), do: redirect(conn, to: "/login/reset")

  @doc """
  Landing page for the emailed reset link (`GET /auth/reset/:token`). The
  token is only VERIFIED on submit — rendering the form never consumes or
  oracles it (`reset_submit/2` gives every bad token the same generic error).
  """
  def reset_form(conn, %{"token" => token}) when is_binary(token) do
    conn
    |> no_store()
    |> render(:reset, page_title: gettext("Set a new password"), token: token)
  end

  def reset_submit(conn, %{"token" => token, "password" => password})
      when is_binary(token) and is_binary(password) do
    case Barkpark.Accounts.reset_user_password(token, %{password: password}) do
      {:ok, _user} ->
        conn
        |> configure_session(renew: true)
        |> put_flash(:info, gettext("Password updated — sign in with your new password."))
        |> redirect(to: "/login")

      {:error, %Ecto.Changeset{} = changeset} ->
        # Policy failure (too short, breached, …): the token survives — the
        # same link can be retried with a stronger password.
        conn
        |> put_flash(:error, password_error(changeset))
        |> no_store()
        |> render(:reset, page_title: gettext("Set a new password"), token: token)

      :error ->
        conn
        |> put_flash(
          :error,
          gettext("That reset link is invalid or has expired — request a fresh one.")
        )
        |> redirect(to: "/login/reset")
    end
  end

  def reset_submit(conn, _params), do: redirect(conn, to: "/login/reset")

  @doc """
  Landing page for the emailed confirmation link (`GET /auth/confirm/:token`,
  task-bd5e1aa94cf67a18). `AuthController.register/2` mails
  `build_url("/auth/confirm/", token)`, but nothing served that path in a
  browser — only the JSON `POST /v1/auth/verify-email` existed — so a new
  account could never confirm from the email it was told to open.

  Same GET-never-consumes shape as `reset_form/2`: this renders a page with a
  "Confirm email" button that POSTs to the same path. A GET alone proves
  nothing — an email-scanner's link-prefetch (Outlook Safe Links, Google's
  image/link proxies) fires a plain GET at every URL in a message within
  seconds of delivery, and a GET that consumed the token would burn it before
  the real recipient ever clicked.
  """
  def confirm_form(conn, %{"token" => token}) when is_binary(token) do
    conn
    |> no_store()
    |> render(:confirm, page_title: gettext("Confirm your email"), token: token, result: nil)
  end

  @doc """
  Confirms the account (`POST /auth/confirm/:token`) — the only action that
  consumes the token. `Accounts.confirm_user/1` is already single-use (the
  token row is deleted in the same transaction that stamps `confirmed_at`),
  so a reused link lands on the same `:error` arm as an expired or unknown
  one — no oracle distinguishing the three, same anti-enumeration posture as
  the rest of this module. Never a 500: `confirm_user/1` fails soft to
  `:error` on anything it cannot resolve.
  """
  def confirm_submit(conn, %{"token" => token}) when is_binary(token) do
    conn = no_store(conn)

    case Barkpark.Accounts.confirm_user(token) do
      {:ok, _user} ->
        render(conn, :confirm, page_title: gettext("Email confirmed"), token: token, result: :ok)

      :error ->
        render(conn, :confirm,
          page_title: gettext("Confirmation link expired"),
          token: token,
          result: :error
        )
    end
  end

  def confirm_submit(conn, _params), do: redirect(conn, to: "/login")

  defp password_error(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(
      &BarkparkWeb.Studio.StudioLive.Shared.translate_changeset_error/1
    )
    |> case do
      %{password: [msg | _]} -> gettext("Password %{message}.", message: msg)
      _ -> gettext("That password can't be used — pick a different one.")
    end
  end

  @doc """
  `GET /login/mfa`: the page of the second step, for a sign-in by email link.
  Without a sign-in waiting for its code it goes on to Studio or to `/login`.
  """
  def mfa_page(conn, _params) do
    cond do
      match?({:ok, _user_id}, pending_mfa_user(conn)) ->
        conn |> no_store() |> render_mfa(LoginReturn.path(conn))

      get_session(conn, "user_session") ->
        redirect(conn, to: @default_return_to)

      true ->
        redirect(conn, to: LoginReturn.login_path(conn))
    end
  end

  @doc """
  Second step of account sign-in: TOTP code or a recovery code against the
  pending user (5-minute window). Mirrors the API's `login_with_mfa` —
  `verify_totp` consumes the code (one-time per window), `consume_recovery_code`
  burns the recovery code.
  """
  def mfa(conn, params) do
    return_to = sanitize_return_to(params["return_to"])
    pending = pending_mfa_user(conn)

    with {:ok, user_id} <- pending,
         %Barkpark.Accounts.User{} = user <- Barkpark.Accounts.get_user(user_id),
         true <- mfa_factor_ok?(user, params["code"], params["recovery_code"]) do
      BarkparkWeb.SessionIssuer.audit_breakglass(user, get_session(conn, "studio_mfa_method"))

      conn
      |> delete_session("studio_mfa_user")
      |> delete_session("studio_mfa_at")
      |> delete_session("studio_mfa_method")
      |> mint_user_session(user, return_to, mfa_verified: true)
    else
      _ ->
        if match?({:ok, _user_id}, pending) do
          conn
          |> put_flash(:error, gettext("That code didn't work — try again."))
          |> render_mfa(return_to)
        else
          conn
          |> configure_session(renew: true)
          |> put_flash(:error, gettext("Sign-in expired — start again."))
          |> redirect(to: "/login")
        end
    end
  end

  # The user whose password or email link was accepted at most five minutes ago.
  defp pending_mfa_user(conn) do
    user_id = get_session(conn, "studio_mfa_user")
    at = get_session(conn, "studio_mfa_at")

    # RECENCY predicate (class A — `at` is a server-written instant stamped by
    # `complete_sign_in/3` on an earlier request and transmitted back through the
    # SIGNED session cookie, so the wall clock is the CORRECT source and must
    # stay). What was wrong is the SIDEDNESS: with only an upper bound, an
    # anchor LATER than now — what a backward wall-clock step on this node
    # produces — kept the 5-minute pending window open indefinitely. The floor
    # (`at <= now`) rejects a nonsensical anchor. Deliberately NOT `abs/1`:
    # every two-sided gate in this repo guards a REMOTE-supplied signature
    # timestamp, where two-sidedness is mandatory; `at` is ours.
    now = System.system_time(:second)

    if is_binary(user_id) and is_integer(at) and at <= now and now - at <= 300,
      do: {:ok, user_id},
      else: :error
  end

  defp mfa_factor_ok?(user, code, recovery) do
    (is_binary(code) and match?({:ok, _}, Barkpark.Accounts.verify_totp(user, code))) or
      (is_binary(recovery) and
         match?({:ok, _}, Barkpark.Accounts.consume_recovery_code(user, recovery)))
  end

  defp mint_user_session(conn, user, return_to, opts) do
    {:ok, {conn, _token}} = SessionIssuer.mint_browser_session(conn, user, opts)
    land(conn, return_to)
  end

  defp land(%{assigns: %{account_reset: true}} = conn, return_to) do
    conn
    |> put_session(@account_reset_key, return_to)
    |> redirect(to: "/login/account-reset")
  end

  defp land(conn, return_to) do
    conn
    |> put_flash(:info, gettext("Signed in."))
    |> redirect(to: return_to)
  end

  def delete(conn, _params) do
    # Revoke the account session server-side (not just the cookie) — parity
    # with DELETE /v1/auth/logout.
    user_revoked =
      case get_session(conn, "user_session") do
        token when is_binary(token) and token != "" ->
          {:ok, n} = Barkpark.Accounts.revoke_user_session_token(token)
          n

        _ ->
          0
      end

    # Ruling #16 rework half (task-57f23825b18ab55d): a token sign-in now
    # mints a revocable `Barkpark.Auth.TokenSession` holding the encrypted raw
    # bearer, so logout DELETES that row — a copied `_barkpark_key` cookie
    # stops authenticating the instant the user signs out, not merely when
    # the cookie itself expires or the token is separately revoked. The
    # legacy cookie carried the bearer itself. Close LiveViews using that
    # cookie without revoking the bearer used by other clients.
    token_session_revoked = SessionIssuer.revoke_browser_token_session(conn)

    # clear + renew, not `drop: true`: a dropped session deletes the cookie
    # the flash rides in, so the receipt below never reached the next page.
    # Clearing removes every credential key and renewing rotates the id.
    conn
    |> clear_session()
    |> configure_session(renew: true)
    |> put_flash(:info, sign_out_flash(user_revoked + token_session_revoked))
    |> redirect(to: after_sign_out_path())
  end

  # Where a signed-out browser lands. On a public-demo host /studio is open to
  # anonymous visitors, so it stays there. Everywhere else /studio sends an
  # anonymous browser on to /login through the DEFAULT workspace's Studio,
  # and that hop lost the receipt and set `return_to` to a workspace the
  # editor who just left may not belong to (task-429d3c7559ea8a3c). Landing
  # on /login directly shows the receipt, and signing back in resolves the
  # editor's own Studio.
  defp after_sign_out_path do
    if Application.get_env(:barkpark, :public_demo_studio, false) == true,
      do: "/studio",
      else: "/login"
  end

  # The receipt names what actually happened instead of asserting it. Both are
  # successes — the session is cleared either way, so a benign double sign-out is
  # never an error — but "a live session was revoked" and "there was nothing
  # left to revoke" no longer arrive at the user as the same sentence over a
  # count nobody read (PDS-D523).
  defp sign_out_flash(0), do: gettext("You were already signed out.")
  defp sign_out_flash(_revoked), do: gettext("Signed out.")

  # Harden the one-time-link response: never cached/stored, and the ticket URL
  # is never leaked onward as a Referer.
  defp no_store(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "no-referrer")
  end

  # Same-origin absolute paths only (BarkparkWeb.ReturnTo), else /studio.
  defp sanitize_return_to(path), do: BarkparkWeb.ReturnTo.safe_path(path) || @default_return_to
end
