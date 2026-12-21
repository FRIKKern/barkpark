defmodule BarkparkWeb.SessionIssuer do
  @moduledoc """
  Issues the browser's account session. Every sign-in that sets a
  `user_session` cookie uses `mint_browser_session/3` to retire the browser's
  previous token session and install the new account session.

  `issue/3` also renders the standard JSON login response for API clients.
  """
  import Plug.Conn
  import Phoenix.Controller, only: [json: 2]

  alias Barkpark.{Accounts, Auth, Repo}
  alias BarkparkWeb.ErrorResponse
  alias BarkparkWeb.LoginReturn

  @doc """
  Issue a session for `user` and render the standard login response. `opts` are
  forwarded to `Accounts.create_user_session_token/2` (e.g. `mfa_verified: true`).
  `account_reset: true` adds the `account_reset` field: this sign-in confirmed
  the address and reset the account (`Accounts.consume_login_token/2`).
  """
  @spec issue(Plug.Conn.t(), Accounts.User.t(), keyword()) :: Plug.Conn.t()
  def issue(conn, user, opts \\ []) do
    {account_reset?, opts} = Keyword.pop(opts, :account_reset, false)
    {:ok, {conn, token}} = mint_browser_session(conn, user, opts)

    audit_session_mint(user, opts)
    audit_breakglass(user, Keyword.get(opts, :method))

    conn
    |> put_status(:created)
    |> json(token |> login_body(user) |> put_account_reset(account_reset?))
  end

  @doc "Revoke and clear the browser's token session, then mint and install the account session."
  @spec mint_browser_session(Plug.Conn.t(), Accounts.User.t(), keyword()) ::
          {:ok, {Plug.Conn.t(), binary()}} | {:error, Ecto.Changeset.t()}
  def mint_browser_session(conn, user, opts \\ []) do
    # Commit the retirement and the replacement together. Notify open LiveViews after commit.
    Repo.transact(fn ->
      revoke_browser_token_session(conn)
      conn = clear_token_session(conn)

      with {:ok, token} <- Accounts.create_user_session_token(user, actor_opts(conn) ++ opts) do
        conn =
          conn
          |> LoginReturn.forget()
          |> configure_session(renew: true)
          |> put_session("user_session", token)

        {:ok, {conn, token}}
      end
    end)
  end

  @doc "Revoke the browser's token session and return the number of rows revoked."
  @spec revoke_browser_token_session(Plug.Conn.t()) :: non_neg_integer()
  def revoke_browser_token_session(conn) do
    case get_session(conn, "api_token_session") do
      session_id when is_binary(session_id) and session_id != "" ->
        {:ok, count} = Auth.revoke_token_session(session_id)
        count

      _ ->
        :ok = Auth.TokenSession.disconnect_legacy(get_session(conn, "api_token"))
        0
    end
  end

  @doc "Remove the browser's token credential and its LiveView socket ID from the cookie session."
  @spec clear_token_session(Plug.Conn.t()) :: Plug.Conn.t()
  def clear_token_session(conn) do
    conn
    |> delete_session("api_token_session")
    |> delete_session("api_token")
    |> delete_session("live_socket_id")
  end

  # era-w2-org-require-mfa: when a governing org requires MFA and the user has
  # no factor, login still SUCCEEDS (the session is how they enrol) but the
  # body carries `mfa_enrolment_required: true` so clients route straight to
  # enrolment. The key is ADDITIVE and only present when true — with no org
  # requiring MFA the response is byte-identical to before.
  defp login_body(token, user) do
    if org_mfa_enrolment_blocked?(user) do
      %{token: token, user: %{id: user.id, email: user.email}, mfa_enrolment_required: true}
    else
      %{token: token, user: %{id: user.id, email: user.email}}
    end
  end

  defp put_account_reset(body, false), do: body

  defp put_account_reset(body, true) do
    Map.put(body, :account_reset, %{
      message:
        "This was the first time this address was confirmed, so the account was reset. " <>
          "The old password, other sessions, passkeys, linked logins, two-step sign-in and " <>
          "API tokens have stopped working. Set a new password to sign in with one. " <>
          "Content and workspaces are unchanged.",
      set_password_url: BarkparkWeb.Endpoint.url() <> "/login/reset"
    })
  end

  @doc """
  Is `user` held to org-MFA enrolment — governed by a `require_mfa` org
  (`Barkpark.Tenancy.org_requires_mfa_for_user?/1`, ANY-org-requires →
  enforce) with NO factor enrolled? The ONE predicate every session-mint
  chokepoint shares (era-w8-sso-mfa-binding): password/magic login flags the
  session, the SSO callbacks refuse to mint, and the LiveView `on_mount`
  hook refuses to mount.
  """
  @spec org_mfa_enrolment_blocked?(Accounts.User.t()) :: boolean()
  def org_mfa_enrolment_blocked?(%Accounts.User{} = user) do
    not Accounts.mfa_enrolled?(user) and
      Barkpark.Tenancy.org_requires_mfa_for_user?(user.id)
  end

  @doc """
  Must this sign-in PRESENT a factor that the door it came through cannot
  carry? Owner ruling #14 (task-f4cfc3e2ab4bd6b8): in an organization that
  requires MFA, a password, magic-link or social sign-in must present a TOTP
  code or a passkey. The TOTP arm is handled where the code is read; this is
  the rest — a governed user with a factor enrolled but no TOTP (passkey only),
  or (for social sign-in, which carries no code) any governed enrolled user.
  Those sign-ins are refused and the user is pointed at the passkey door
  (`POST /v1/auth/webauthn/login`, which mints an MFA-verified session) or
  the password + code door.

  `false` whenever no governing org requires MFA, and for a governed user with
  no factor yet (their session is how they enrol — `org_mfa_enrolment_blocked?/1`).
  """
  @spec org_factor_required?(Accounts.User.t(), :code_door | :no_code_door) :: boolean()
  def org_factor_required?(%Accounts.User{} = user, door) do
    cond do
      door == :code_door and user.totp_enabled -> false
      not Accounts.mfa_enrolled?(user) -> false
      true -> Barkpark.Tenancy.org_requires_mfa_for_user?(user.id)
    end
  end

  @doc """
  The refusal for `org_factor_required?/2`: audited, then 401 `mfa_required`
  (the code a two-step client already handles) with the doors that work.
  """
  @spec deny_org_factor_required(Plug.Conn.t(), Accounts.User.t(), String.t()) :: Plug.Conn.t()
  def deny_org_factor_required(conn, %Accounts.User{} = user, method) do
    Barkpark.Audit.emit(%{
      category: "auth",
      action: "mfa_failed",
      subject: user.id,
      actor_type: "user",
      actor_id: user.id,
      metadata: %{"context" => "login", "reason" => "org_require_mfa", "method" => method}
    })

    ErrorResponse.emit_fields(conn, 401, %{
      code: "mfa_required",
      message: "an organization you belong to requires a second factor at sign-in",
      hint: org_factor_hint(user)
    })
  end

  @doc "Where a governed user presents their factor, in words for a flash or a hint."
  @spec org_factor_hint(Accounts.User.t()) :: String.t()
  def org_factor_hint(%Accounts.User{totp_enabled: true}),
    do:
      "sign in with your password and the 6-digit code from your authenticator app, " <>
        "or with your passkey (POST /v1/auth/webauthn/login/challenge, then /v1/auth/webauthn/login)"

  def org_factor_hint(_user),
    do:
      "sign in with your passkey (POST /v1/auth/webauthn/login/challenge, then " <>
        "/v1/auth/webauthn/login; in the browser, the passkey button on /login)"

  @doc """
  Refuse an SSO session-mint for a governed factor-less user
  (era-w8-sso-mfa-binding). Audits the block, then forks on the caller: a
  browser (Accept: text/html) is redirected to `/login` with enrolment
  guidance — never landed in Studio; an API caller gets the SAME
  `403 mfa_enrolment_required` envelope `RequireOrgMfaEnrolment` emits, so
  clients handle one shape. No session token is created on this path —
  unlike `POST /v1/auth/login`, an IdP redirect has no enrolment story that
  needs the session, so the SSO door fails closed.
  """
  @spec deny_org_mfa_enrolment(Plug.Conn.t(), Accounts.User.t(), String.t(), binary() | nil) ::
          Plug.Conn.t()
  def deny_org_mfa_enrolment(conn, %Accounts.User{} = user, provider, org_id \\ nil) do
    Barkpark.Audit.emit(%{
      category: "auth",
      action: "mfa_enrolment_required",
      subject: user.id,
      actor_type: "user",
      actor_id: user.id,
      metadata: %{
        "reason" => "org_require_mfa",
        "provider" => provider,
        "organization_id" => org_id,
        "path" => conn.request_path
      }
    })

    if browser?(conn) do
      conn
      |> Phoenix.Controller.fetch_flash()
      |> Phoenix.Controller.put_flash(:error, org_mfa_enrolment_message())
      |> Phoenix.Controller.redirect(to: "/login")
    else
      conn
      |> ErrorResponse.emit_fields(403, %{
        code: "mfa_enrolment_required",
        message: "an organization you belong to requires MFA — enrol a factor to continue",
        hint:
          "enrol TOTP via POST /v1/auth/mfa/enroll + /verify, or a passkey via " <>
            "POST /v1/auth/webauthn/register/challenge + /register, then retry"
      })
    end
  end

  @doc """
  Is `user` refused THIS authentication method by org policy
  (era-bl-allowed-auth-methods)? The twin of `org_mfa_enrolment_blocked?/1`
  and, like it, the ONE predicate every session-mint chokepoint shares:
  password + magic-link login (API and browser) and passkey login consult it
  before a token is ever created.

  `false` — the zero-tax answer — whenever no governing org set an
  allow-list, so an ordinary org's login path is unchanged.
  """
  @spec auth_method_blocked?(Accounts.User.t(), String.t()) :: boolean()
  def auth_method_blocked?(%Accounts.User{} = user, method) when is_binary(method) do
    not Barkpark.Tenancy.auth_method_allowed_for_user?(user.id, method) and
      not breakglass_exempt?(user, method)
  end

  # Break-glass (BARKPARK_BREAKGLASS_EMAILS): a listed account keeps the local
  # doors that carry a second factor when its org allows only SSO, so someone
  # can still sign in when the IdP is down. The password door opens only for a
  # TOTP-armed account, which `login_with_mfa` then holds to its code.
  defp breakglass_exempt?(user, "password"), do: breakglass?(user) and user.totp_enabled
  defp breakglass_exempt?(user, "passkey"), do: breakglass?(user)
  defp breakglass_exempt?(_user, _method), do: false

  defp breakglass?(%Accounts.User{email: email}) when is_binary(email) do
    String.downcase(String.trim(email)) in Enum.map(
      Application.get_env(:barkpark, :breakglass_emails, []),
      &String.downcase(String.trim(&1))
    )
  end

  defp breakglass?(_user), do: false

  @doc """
  Record a `breakglass_login` audit event when `user` just signed in through
  `method` only because of the break-glass exemption. Called where a session
  that presented its second factor is minted.
  """
  @spec audit_breakglass(Accounts.User.t(), String.t() | nil) :: :ok
  def audit_breakglass(%Accounts.User{} = user, method) when method in ["password", "passkey"] do
    if breakglass_exempt?(user, method) and
         not Barkpark.Tenancy.auth_method_allowed_for_user?(user.id, method) do
      Barkpark.Audit.emit(%{
        category: "auth",
        action: "breakglass_login",
        subject: user.id,
        actor_type: "user",
        actor_id: user.id,
        metadata: %{"method" => method}
      })
    end

    :ok
  end

  def audit_breakglass(_user, _method), do: :ok

  @doc """
  Refuse a session-mint whose METHOD the user's org policy disallows
  (era-bl-allowed-auth-methods). Audits the block, then forks on the caller
  exactly like `deny_org_mfa_enrolment/4`: a browser (Accept: text/html) is
  redirected to `/login` with guidance, an API caller gets a
  `403 auth_method_not_allowed` envelope.

  403, not 401, and NOT the generic `invalid_credentials` 401: the credentials
  were CORRECT and the refusal is a policy decision the user must be told
  about, or they retype a working password forever. The check runs only AFTER
  the credential verified, so the refusal reveals nothing about an address
  that has no account.

  `provider` is the PRECISE door for the audit trail when it is finer-grained
  than the policy term — `"social:google"` gates on the coarse `"social"`
  method but is recorded exactly, so a reader of the trail can tell which
  provider was refused. Defaults to `method`.

  No session token exists on this path — the door fails closed.
  """
  @spec deny_auth_method(Plug.Conn.t(), Accounts.User.t(), String.t(), String.t() | nil) ::
          Plug.Conn.t()
  def deny_auth_method(conn, %Accounts.User{} = user, method, provider \\ nil)
      when is_binary(method) do
    allowed = Barkpark.Tenancy.org_allowed_auth_methods_for_user(user.id)

    Barkpark.Audit.emit(%{
      category: "auth",
      action: "auth_method_not_allowed",
      subject: user.id,
      actor_type: "user",
      actor_id: user.id,
      metadata: %{
        "reason" => "org_allowed_auth_methods",
        "method" => method,
        "provider" => provider || method,
        "allowed" => allowed,
        "path" => conn.request_path
      }
    })

    if browser?(conn) do
      conn
      |> Phoenix.Controller.fetch_flash()
      |> Phoenix.Controller.put_flash(:error, auth_method_message(method))
      |> Phoenix.Controller.redirect(to: "/login")
    else
      conn
      |> ErrorResponse.emit_fields(403, %{
        code: "auth_method_not_allowed",
        message: auth_method_message(method),
        hint: auth_method_hint(allowed)
      })
    end
  end

  @doc """
  The org sign-in policy for the doors that carry no second factor and are none
  of the policy's methods: API token paste (`"api_token"`) and the Barkpark
  Cloud handoff (`"cloud"`). Returns the refused conn, or nil to proceed.

  Off unless `:sign_in_policy_all_routes` is set
  (`BARKPARK_SIGN_IN_POLICY_ALL_ROUTES`), so these doors behave as before. On,
  a user whose org set `allowed_auth_methods` is refused, since neither door is
  on any list, and a user governed by a `require_mfa` org is refused because
  the door cannot present a factor.
  """
  @spec policy_refusal(Plug.Conn.t(), Accounts.User.t() | nil, String.t()) ::
          Plug.Conn.t() | nil
  def policy_refusal(conn, user, method) do
    cond do
      not Application.get_env(:barkpark, :sign_in_policy_all_routes, false) -> nil
      not match?(%Accounts.User{}, user) -> nil
      auth_method_blocked?(user, method) -> deny_auth_method(conn, user, method)
      org_mfa_enrolment_blocked?(user) -> deny_org_mfa_enrolment(conn, user, method)
      org_factor_required?(user, :no_code_door) -> deny_org_factor_required(conn, user, method)
      true -> nil
    end
  end

  @doc "The human-facing refusal shared by the API and browser doors."
  @spec auth_method_message(String.t()) :: String.t()
  def auth_method_message(method) do
    "#{method_label(method)} is disabled for your organization."
  end

  # The hint names what IS open rather than assuming SSO is the answer — an
  # org can equally have disabled SSO and left password on, and a hint that
  # said "use single sign-on" there would send the member to a closed door.
  # The user is past their credential check at this point, so naming their own
  # org's allowed methods reveals nothing they could not already probe.
  defp auth_method_hint([]),
    do: "no sign-in method is currently permitted — contact your organization's administrator"

  defp auth_method_hint(allowed) when is_list(allowed) do
    "permitted sign-in method(s) for your organization: " <> Enum.join(allowed, ", ")
  end

  defp auth_method_hint(_), do: "contact your organization's administrator"

  defp method_label("password"), do: "Password sign-in"
  defp method_label("magic_link"), do: "Magic-link sign-in"
  defp method_label("passkey"), do: "Passkey sign-in"
  defp method_label("sso"), do: "Single sign-on"
  defp method_label("social"), do: "Social sign-in"
  defp method_label("api_token"), do: "API token sign-in"
  defp method_label("cloud"), do: "Barkpark Cloud sign-in"
  defp method_label(other), do: "#{other} sign-in"

  @doc "The human-facing org-MFA enrolment guidance shared by the browser doors."
  @spec org_mfa_enrolment_message() :: String.t()
  def org_mfa_enrolment_message do
    "Your organization requires MFA. Enrol a factor first " <>
      "(POST /v1/auth/mfa/enroll or `bp auth mfa enroll`), then sign in again."
  end

  # A browser's form POST / redirect chain advertises text/html; API clients
  # (interop suite, SDKs) don't — they keep the JSON contract.
  defp browser?(conn) do
    conn
    |> get_req_header("accept")
    |> Enum.any?(&String.contains?(&1, "text/html"))
  end

  # Record the successful session mint on the tamper-evident audit trail. This
  # is the shared choke point for the interactive login paths (password + magic
  # link via AuthController, passkey via WebauthnController), so every one of
  # them lands a `session_minted` event identically. `mfa_verified` marks the
  # session as born strong-factor-fresh. Best-effort + fully isolated: an audit
  # hiccup must never fail the login that already succeeded.
  defp audit_session_mint(user, opts) do
    Barkpark.Audit.emit_best_effort(%{
      category: "auth",
      action: "session_minted",
      subject: user.id,
      actor_type: "user",
      actor_id: user.id,
      metadata: %{"mfa_verified" => Keyword.get(opts, :mfa_verified, false)}
    })
  end

  @doc """
  The actor-identity opts EVERY session mint stamps on its row.

  One definition for all six mint sites (this module, both arms of
  `SessionController`, and the OIDC / SAML / social callbacks). Each of them
  used to carry its own byte-identical `user_agent/1` next to its own
  `client_ip/1` — and the `client_ip/1` copies all read `conn.remote_ip`
  directly, which behind the co-located Caddy is ALWAYS the loopback hop. Every
  `user_sessions.ip_address` therefore recorded the proxy, identical for every
  user on the box, while looking entirely valid.

  The address now comes from `Barkpark.RateLimiter.client_ip_with_source/1` —
  the canonical `rate-limit-client-ip` resolver — which walks
  `x-forwarded-for` RIGHT-to-left past trusted hops and falls back to the
  verified peer. Crucially it does NOT read the header's leftmost value: that
  would replace a useless-but-honest address with a FORGEABLE one, and a
  forgeable audit trail is worse than a uniform one, because it gets believed.

  `ip_source` records which of the two the row holds, so a reader can tell a
  derived client address from a raw peer.
  """
  @spec actor_opts(Plug.Conn.t()) :: keyword()
  def actor_opts(conn) do
    {ip, source} = Barkpark.RateLimiter.client_ip_with_source(conn)

    [ip_address: ip, ip_source: Atom.to_string(source), user_agent: user_agent(conn)]
  end

  defp user_agent(conn) do
    case get_req_header(conn, "user-agent") do
      [ua | _] -> ua
      _ -> nil
    end
  end
end
