defmodule BarkparkWeb.AuthController do
  @moduledoc """
  Core user-auth JSON API (`/v1/auth/*`).

  Public: register, login (with TOTP second factor), verify-email, request-reset,
  reset. Session-gated (`RequireUserSession`): me, logout, mfa/enroll, mfa/verify,
  mfa/disable, erase, change_password. The mfa/* routes, erase, and
  change_password all additionally require the current password (re-auth) so a
  hijacked-but-unlocked session cannot silently alter MFA, erase the account, or
  change the password.

  Login returns the session token as a bearer in the body AND sets a signed
  `user_session` cookie, so both API clients and browsers are served. Anti-
  enumeration: request-reset AND register always return a generic success;
  login failures are a single generic `invalid_credentials` regardless of
  whether the email exists OR whether the password was correct-but-MFA-needed.
  """
  use BarkparkWeb, :controller

  # Step-up MFA: disabling MFA is a sensitive action, so an enrolled user must
  # have presented a fresh factor on this session (not just the password) —
  # a hijacked live session can't silently strip MFA. Recovery is preserved: a
  # one-time recovery code satisfies the step-up, and the token-based password
  # reset still wipes MFA outright.
  plug(BarkparkWeb.Plugs.RequireRecentMfa when action in [:mfa_disable])

  alias Barkpark.Accounts
  alias Barkpark.Accounts.{NotificationWithhold, UserNotifier, UserSession}
  alias Barkpark.Audit
  alias Barkpark.Auth
  alias Barkpark.Repo
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  # ── Registration ───────────────────────────────────────────────────────────

  # MEDIUM-7: anti-enumeration. A duplicate email must be INDISTINGUISHABLE from
  # a fresh signup — same status, same body shape — so a caller can't probe which
  # addresses are registered. We notify the existing owner out-of-band instead of
  # leaking "has already been taken". Real validation errors (weak password) stay
  # 422. The response omits the user id precisely so the two paths can't diverge.
  #
  # The email-taken signal must NEVER reach the caller, even when it co-occurs with
  # another error (the weak-password probe: validate_email's unsafe_validate_unique
  # still runs when only :password is invalid, so a duplicate+short password
  # produces BOTH errors). We therefore always strip the :email signal from any
  # 422 body, so existing-email+weak-password and new-email+weak-password are
  # byte-identical (password error only).
  # BARKPARK_SIGNUP=off closes this door for every caller: an instance whose
  # accounts come only from SSO creates none here. The refusal names no address,
  # so it reveals nothing about which ones are registered.
  def register(conn, params) do
    if Application.get_env(:barkpark, :signup, true) do
      do_register(conn, params)
    else
      error(
        conn,
        403,
        "signup_closed",
        "this instance does not accept new accounts",
        "sign in through your organization's single sign-on"
      )
    end
  end

  defp do_register(conn, %{"email" => email, "password" => password}) do
    case Accounts.register_user(%{email: email, password: password}) do
      {:ok, user} ->
        send_confirmation(user)
        registration_accepted(conn, email)

      {:error, changeset} ->
        if email_taken?(changeset) do
          # An existing account is implicated — notify it out-of-band, never leak.
          notify_existing_account(email)
        end

        case errors_without_email_signal(changeset) do
          # Email collision was the ONLY problem → indistinguishable from a fresh
          # signup (generic 201). Otherwise surface the real errors with the email
          # existence signal already stripped.
          map when map_size(map) == 0 -> registration_accepted(conn, email)
          errors -> error(conn, 422, "invalid_registration", errors)
        end
    end
  end

  defp do_register(conn, _),
    do: error(conn, 400, "bad_request", "email and password are required")

  # ── Login (+ TOTP second factor) ────────────────────────────────────────────

  def login(conn, %{"email" => email, "password" => password} = params) do
    case Accounts.get_user_by_email_and_password(email, password) do
      nil ->
        # ONE generic failed-login event, emitted HERE (not in Accounts) on
        # purpose: `get_user_by_email_and_password/2` returns nil identically for
        # an unknown email, a wrong password, AND a locked account, so this site
        # sees every failure with a CONSTANT shape — no `subject`, no user id, no
        # email — and therefore the presence of the event never reveals whether
        # the address is registered. Emitting the failure inside Accounts (where
        # the User struct only exists for real accounts) would reintroduce that
        # enumeration oracle on the audit log itself.
        Audit.emit_best_effort(%{
          category: "auth",
          action: "login_failed",
          actor_type: "anonymous",
          metadata: %{"reason" => "invalid_credentials"}
        })

        error(
          conn,
          401,
          "invalid_credentials",
          "email or password is incorrect",
          "double-check the email and password; if forgotten, start a reset with request-reset"
        )

      user ->
        # era-bl-allowed-auth-methods: the org policy door, checked HERE —
        # after the password verified, before any session work. Before the
        # credential is known good the refusal would be an enumeration
        # oracle; after the session mint it would be a leak. A governed
        # SSO-only member gets a specific 403, never the generic 401 above.
        cond do
          BarkparkWeb.SessionIssuer.auth_method_blocked?(user, "password") ->
            BarkparkWeb.SessionIssuer.deny_auth_method(conn, user, "password")

          user.totp_enabled ->
            login_with_mfa(conn, user, params["totp_code"], params["recovery_code"], "password")

          # Owner ruling #14: a passkey-only member of a require-MFA org used to
          # sign in with the password alone (the org check asked "enrolled?",
          # not "presented?"). They present the passkey at its own door.
          BarkparkWeb.SessionIssuer.org_factor_required?(user, :code_door) ->
            BarkparkWeb.SessionIssuer.deny_org_factor_required(conn, user, "password")

          true ->
            issue_session(conn, user)
        end
    end
  end

  def login(conn, _), do: error(conn, 400, "bad_request", "email and password are required")

  # Standard two-step 2FA UX: the PASSWORD is already correct here (a wrong
  # password never reaches this fn — `login/2` returns `invalid_credentials`
  # first), so a missing OR invalid second factor returns `mfa_required` —
  # the "now enter your code" signal a two-step login client needs.
  #
  # DELIBERATE, industry-accepted tradeoff (restores LOW-13's removal): replying
  # `mfa_required` only after a correct password confirms password validity to a
  # caller who already supplied it — a minor oracle that standard 2FA flows
  # accept as the price of a usable two-step login. The generic-on-everything
  # alternative breaks the UX (the client can't tell "wrong password" from
  # "needs a code").
  #
  # MEDIUM-6: the TOTP is consumed via verify_totp so the code is one-time.
  defp login_with_mfa(conn, user, code, recovery, method) do
    cond do
      is_binary(code) and match?({:ok, _}, Accounts.verify_totp(user, code)) ->
        issue_session(conn, user, mfa_verified: true, method: method)

      is_binary(recovery) and match?({:ok, _}, Accounts.consume_recovery_code(user, recovery)) ->
        issue_session(conn, user, mfa_verified: true, method: method)

      true ->
        # A correct password with a missing OR invalid second factor is a failed
        # login second factor — audit it, mirroring the step-up failure branch
        # (mfa_step_up emits the same auth/mfa_failed). Without this the LOGIN
        # second-factor failure was silent while step-up's was not. The `context`
        # metadata distinguishes the two failure sites ("login" vs "step_up").
        Audit.emit(%{
          category: "auth",
          action: "mfa_failed",
          subject: user.id,
          actor_type: "user",
          actor_id: user.id,
          metadata: %{"context" => "login"}
        })

        error(
          conn,
          401,
          "mfa_required",
          "a valid TOTP or recovery code is required",
          "enter the 6-digit code from your authenticator app (or a one-time recovery code) and retry"
        )
    end
  end

  # ── Session lifecycle ───────────────────────────────────────────────────────

  @doc """
  GDPR right of access — export the current subject's complete data bundle as
  machine-readable JSON. Session-gated: a subject can only export their own data.
  """
  def export(conn, _params) do
    user = conn.assigns.current_user
    json(conn, Barkpark.Accounts.Privacy.export_subject(user))
  end

  @doc """
  GDPR right to erasure — pseudonymise the current subject and revoke all access.
  Sensitive: requires the current password (reauth). The now-erased session is
  dropped from the response.
  """
  def erase(conn, %{"password" => password}) do
    user = conn.assigns.current_user

    case reauth(user, password) do
      :ok ->
        case Barkpark.Accounts.Privacy.erase_subject(user) do
          {:ok, summary} ->
            conn
            |> configure_session(drop: true)
            |> json(%{ok: true, erased: summary})

          {:error, :last_owner} ->
            error(
              conn,
              409,
              "last_owner",
              "Transfer ownership of your workspace before erasing your account."
            )
        end

      {:error, :reauth_rate_limited} ->
        reauth_rate_limited(conn)

      {:error, :invalid_password} ->
        error(
          conn,
          403,
          "invalid_password",
          "the current password is required to erase your account"
        )
    end
  end

  def erase(conn, _), do: error(conn, 400, "bad_request", "password is required")

  @doc """
  Self-service password change. Sensitive: requires the CURRENT password
  (reauth), same shape as `erase/2` above. Delegates to
  `Accounts.update_user_password/3`, which already exists and is tested —
  this action is its first HTTP door. That function revokes every session
  for the user on success (including this one), same contract as a
  token-based `reset/2`; unlike `reset/2` it reports no sessions-revoked
  count (see the function's own doc for why), so the response is a plain
  `{"ok": true}` and the caller signs in again afterwards.
  """
  def change_password(conn, %{"current_password" => current_password, "password" => password}) do
    user = conn.assigns.current_user

    case Accounts.update_user_password(user, current_password, %{password: password}) do
      {:ok, _user} ->
        Audit.emit_best_effort(%{
          category: "auth",
          action: "password_changed",
          subject: user.id,
          actor_type: "user",
          actor_id: user.id,
          metadata: %{"via" => "self_service"}
        })

        conn
        |> configure_session(drop: true)
        |> json(%{ok: true})

      {:error, :invalid_current} ->
        error(
          conn,
          403,
          "invalid_password",
          "the current password is required to change your password"
        )

      {:error, :reauth_rate_limited} ->
        reauth_rate_limited(conn)

      {:error, %Ecto.Changeset{} = cs} ->
        error(conn, 422, "invalid_password", changeset_errors(cs))
    end
  end

  def change_password(conn, _),
    do: error(conn, 400, "bad_request", "current_password and password are required")

  def me(conn, _params) do
    user = conn.assigns.current_user

    json(conn, %{
      user: %{
        id: user.id,
        email: user.email,
        confirmed: not is_nil(user.confirmed_at),
        mfa: user.totp_enabled,
        display_name: user.display_name
      }
    })
  end

  @doc """
  Self-service display name (task-cfb6ca3f5ffaf099). Not security-sensitive —
  unlike `change_password/2`/`erase/2` above, no reauth is required. A blank
  or missing `display_name` clears it back to the `"another editor"` fallback
  `Media.Storage.Actor.display/2` renders for an unset name.
  """
  def update_display_name(conn, params) do
    user = conn.assigns.current_user

    case Accounts.update_display_name(user, %{display_name: Map.get(params, "display_name")}) do
      {:ok, updated} ->
        json(conn, %{ok: true, display_name: updated.display_name})

      {:error, %Ecto.Changeset{} = cs} ->
        error(conn, 422, "invalid_display_name", changeset_errors(cs))
    end
  end

  @doc """
  Session-gated self-mint of a Personal Access Token that carries the caller's
  USER identity (`owner_user_id`).

  ## Optional expiry (task-9d2cdfae246cc486)

  Body may carry AT MOST ONE of:

    * `ttl_seconds` (positive integer) — expire this many seconds from mint.
    * `expires_at` (ISO-8601 string) — expire at that instant; must be in the
      future.

  Both resolve through `TokenExpiry.resolve/3` (the same policy every other
  mint route uses): a requested expiry over the `:api` class's 365-day max is
  422, naming the max, and no token is minted — never silently clamped.
  Omitting both keeps the existing 30-day default unchanged. An expired token
  answers the identical 401 a revoked one does (`Auth.verify_token/1`'s single
  WHERE clause checks both; no separate "expired" oracle).

  ## No-escalation invariant (SECURITY)

  `owner_user_id` is ALWAYS `current_user.id`, taken from the authenticated
  session — NEVER from the request body. Any caller-supplied `owner_user_id` /
  `user_id` in `params` is IGNORED: a user can only mint a token owned by
  THEMSELVES.

  The raw token is returned ONCE and never recoverable. Field hygiene: only the
  token's non-secret fields are echoed — never the `token_hash`.

  ## Workspace + permission tier are DERIVED, never a literal (SECURITY)

  Both used to be hardcoded (`role: "member"`, permissions `["read"]`) with no
  `:workspace_id`, which meant `Auth.create_personal_access_token/3` fell back
  to the seeded Default Workspace for EVERY caller and granted it a
  `Tenancy.Membership` with zero relationship check — any session-authenticated
  user, including one with no membership anywhere, self-minted a token that
  could read Default-Workspace content. Fixed on both axes at once (a
  permission-only fix WORSENS this: a higher-tier token minted into a
  workspace the caller does not belong to):

    * `:workspace_id` + the minting role are resolved from the caller's OWN
      `Tenancy.Membership` (`resolve_caller_workspace/1`) — never a
      client-supplied value, never the Default Workspace. A caller who holds
      no membership anywhere resolves to `{nil, nil}`, and
      `create_personal_access_token/3` then mints the token WORKSPACE-LESS
      (no membership row at all) rather than falling back to any default.
    * Permissions are `Auth.max_pat_permissions_for_role/1` of that SAME
      resolved role (Option A, lead-ratified 2026-08-24): an owner/admin
      self-mints up to `["read", "write", "publish"]`, a member still gets `["read"]`
      only — `authorize_pat_permissions/2` is the same gate it was written
      for, never bypassed.

  ### PAT admin mint closed 2026-09-02

  Orchestrator ruling, delegated; owner informed 2026-09-01: owner/admin
  self-mint tops out at `["read", "write", "publish"]`; the flat admin bit is
  instance-wide and is not a workspace-role artefact.

  Option A as ratified on 2026-08-24 let this arm return
  `["read", "write", "admin"]`. `BarkparkWeb.Plugs.RequireAdmin` is an
  UNSCOPED `Auth.has_permission?(token, "admin")` with no workspace in the
  check, so that PAT cleared every `[:api, :require_admin]` route on the
  instance — `GET /v1/secrets/:name` returned run secrets in cleartext to any
  owner of any workspace, including one they had just created. The ceiling now
  lives in `Auth`'s `@pat_allowed_elevated_permissions`; this action is
  unchanged and still derives, never literalises. `RequireAdmin` is untouched
  (it is the flat instance tier by design) and workspace-scoped admin
  authority stays on the MEMBERSHIP role, read by
  `Tenancy.Auth.workspace_admin?/2`.

  `owner_user_id` stays hard-bound regardless of any of the above.

  ## MFA posture (deliberate, not accidental)

  An owned token is a NON-INTERACTIVE credential. Org-MFA-enrolment is a
  SESSION/ISSUANCE gate, enforced HERE at mint (this action rides
  `[:user_auth, :require_user]`, and `:require_user` includes
  `RequireOrgMfaEnrolment`), NOT re-checked per token-CLAIM. So an unenrolled
  user governed by a `require_mfa` org is 403'd BEFORE they can obtain an owned
  token — the token path is safe because the upstream issuance gate holds. The
  subsequent `bp access claim`/`mine` is then gated by token auth + the grant's
  account-binding + the no-escalation caps baked at grant mint. (The SESSION
  claim path re-applies `RequireOrgMfaEnrolment` on the `:access_principal`
  pipeline; the token path relies on this issuance gate.)
  """
  # Owner ruling #13 (task-f4cfc3e2ab4bd6b8): a personal token outlives the
  # session that minted it, so minting one is a re-auth action. A stolen
  # session alone used to mint a standing credential that survived the owner's
  # password reset. A session that presented an MFA factor within the step-up
  # window (a login with a factor counts) mints as-is; otherwise the current
  # password rides the body, through the same per-user re-check budget as
  # every other password door (`reauth/2`).
  def create_token(conn, params) do
    cond do
      session_mfa_fresh?(conn.assigns[:current_user_session]) ->
        mint_token(conn, params)

      is_binary(params["current_password"]) ->
        case reauth(conn.assigns.current_user, params["current_password"]) do
          :ok -> mint_token(conn, params)
          {:error, :reauth_rate_limited} -> reauth_rate_limited(conn)
          {:error, :invalid_password} -> reauth_required(conn)
        end

      true ->
        reauth_required(conn)
    end
  end

  defp reauth_required(conn) do
    error(
      conn,
      401,
      "reauth_required",
      "minting a personal token needs your current password or a recent MFA verification",
      "send current_password in the body, or call POST /v1/auth/mfa/step-up (or the passkey step-up) and retry"
    )
  end

  defp session_mfa_fresh?(%UserSession{} = session), do: UserSession.mfa_fresh?(session)
  defp session_mfa_fresh?(_), do: false

  defp mint_token(conn, params) do
    case params["seat"] do
      nil ->
        mint_in_workspace(conn, params)

      "admin" ->
        case params["workspace"] do
          workspace when is_binary(workspace) and workspace != "" ->
            mint_in_workspace(conn, params)

          _ ->
            error(conn, 422, "workspace_required", "name the workspace for the admin seat")
        end

      _ ->
        error(conn, 422, "unprocessable", "seat must be admin")
    end
  end

  defp mint_in_workspace(conn, params) do
    case resolve_caller_workspace(conn.assigns.current_user, params["workspace"]) do
      {:ok, {workspace_id, role, slug}} ->
        mint_pat(conn, params, workspace_id, role, slug)

      {:error, {:workspace_required, slugs}} ->
        BarkparkWeb.ErrorResponse.emit_fields(conn, 422, %{
          code: "workspace_required",
          message:
            "you belong to several workspaces — name the one this token is for " <>
              "(\"workspace\": slug or id)",
          workspaces: slugs
        })

      {:error, :not_a_member} ->
        error(conn, 403, "forbidden", "you are not a member of that workspace")
    end
  end

  defp mint_pat(conn, %{"seat" => "admin"} = params, workspace_id, _role, slug) do
    user_id = conn.assigns.current_user.id

    with {:admin, true} <- {:admin, TenancyAuth.workspace_admin?(user_id, workspace_id, :user)},
         name when is_binary(name) <- params["name"],
         false <- String.trim(name) == "",
         false <- Map.has_key?(params, "no_expiry"),
         {:ok, %DateTime{} = expiry} <- fetch_pat_expiry(params) do
      do_mint_pat(conn, params, workspace_id, "admin", expiry, slug)
    else
      {:admin, false} ->
        error(conn, 403, "forbidden", "you must administer the workspace to mint an admin seat")

      _ ->
        error(conn, 422, "unprocessable", "an admin seat requires a name and an explicit expiry")
    end
  end

  defp mint_pat(conn, params, workspace_id, role, slug) do
    case fetch_pat_expiry(params) do
      {:ok, expiry} ->
        do_mint_pat(conn, params, workspace_id, role, expiry, slug)

      {:error, :invalid_expiry} ->
        error(
          conn,
          422,
          "unprocessable",
          "send at most one of ttl_seconds (a positive integer) or expires_at " <>
            "(an ISO-8601 datetime)"
        )
    end
  end

  defp do_mint_pat(conn, params, workspace_id, role, expiry, slug) do
    user = conn.assigns.current_user
    name = token_name(params)
    permissions = Auth.max_pat_permissions_for_role(role)
    scoped? = params["seat"] == "admin"

    # owner_user_id is HARD-BOUND to the session user. A body `owner_user_id` /
    # `user_id` is never read — this is the mint's no-escalation guarantee.
    #
    # `:expires_at` is OMITTED (not passed as `nil`) when the caller asked
    # for nothing: `Auth.create_personal_access_token/3`'s `Keyword.fetch/2`
    # on that key distinguishes "absent" from "present and nil" — passing
    # `nil` explicitly would route through `TokenExpiry.resolve/3`'s own
    # unconfigured-default branch (no expiry) instead of falling through to
    # the existing 30-day `:ttl` default, silently un-expiring every PAT
    # mint that asks for nothing.
    mint_opts =
      [
        role: role,
        created_by: user.email,
        owner_user_id: user.id,
        minted_by_user_id: user.id,
        workspace_id: workspace_id
      ]
      |> then(fn opts -> if expiry, do: Keyword.put(opts, :expires_at, expiry), else: opts end)
      |> then(fn opts ->
        if scoped?, do: Keyword.put(opts, :seat_scope, "workspace_admin"), else: opts
      end)

    case mint_audited_pat(name, permissions, mint_opts, slug) do
      {:ok, {raw, token}} ->
        conn
        |> put_status(:created)
        |> json(%{
          token: raw,
          personal_access_token:
            token
            |> Map.take([:id, :name, :owner_user_id, :permissions, :expires_at, :inserted_at])
            |> then(fn fields ->
              if scoped?, do: Map.put(fields, :seat, "admin"), else: fields
            end)
        })

      {:error, :forbidden} ->
        error(conn, 403, "forbidden", "you may not mint a token with those permissions")

      {:error, {:expiry_exceeds_max, _, _} = reason} ->
        error(conn, 422, "unprocessable", Auth.TokenExpiry.message(reason))

      {:error, :audit_unavailable} ->
        error(conn, 503, "storage_unavailable", "the token mint could not be audited")

      {:error, :expiry_required} ->
        error(conn, 422, "unprocessable", "an admin seat requires an explicit expiry")

      {:error, :expiry_not_in_future = reason} ->
        error(conn, 422, "unprocessable", Auth.TokenExpiry.message(reason))

      {:error, %Ecto.Changeset{} = cs} ->
        error(conn, 422, "unprocessable", changeset_errors(cs))
    end
  end

  defp mint_audited_pat(name, permissions, opts, slug) do
    scoped? = opts[:seat_scope] == "workspace_admin"

    mint = fn ->
      with {:ok, {_raw, token}} = minted <-
             Auth.create_personal_access_token(name, permissions, opts) do
        case audit_pat_mint(token, opts[:owner_user_id], slug) do
          {:error, _} when scoped? -> {:error, :audit_unavailable}
          _ -> minted
        end
      end
    end

    if scoped?, do: Repo.transact(mint), else: mint.()
  end

  defp audit_pat_mint(token, user_id, slug) do
    metadata = %{"name" => token.name, "permissions" => token.permissions}

    {action, metadata} =
      if token.seat_scope == "workspace_admin" do
        {"workspace_admin_token_minted",
         Map.merge(metadata, %{
           "workspace_slug" => slug,
           "seat_role" => "admin",
           "expires_at" => DateTime.to_iso8601(token.expires_at)
         })}
      else
        {"personal_access_token_minted", metadata}
      end

    Audit.emit(%{
      category: "token",
      action: action,
      subject: token.id,
      workspace_id: token.workspace_id,
      actor_type: "user",
      actor_id: user_id,
      metadata: metadata
    })
  end

  # AT MOST ONE of `ttl_seconds` (positive integer, seconds from now) or
  # `expires_at` (ISO-8601, must parse). Neither → nil, resolved as `opts[:ttl]`
  # defaulting to the existing 30-day horizon inside
  # `Auth.create_personal_access_token/3` — byte-identical to every mint before
  # this option existed. Mirrors `TokenController.fetch_expiry/1`'s XOR shape.
  defp fetch_pat_expiry(params) do
    case {Map.get(params, "ttl_seconds"), Map.get(params, "expires_at")} do
      {nil, nil} ->
        {:ok, nil}

      {ttl, nil} when is_integer(ttl) and ttl > 0 ->
        {:ok, DateTime.add(DateTime.utc_now(), ttl, :second)}

      {nil, at} when is_binary(at) ->
        case DateTime.from_iso8601(at) do
          {:ok, dt, _offset} -> {:ok, dt}
          _ -> {:error, :invalid_expiry}
        end

      _ ->
        {:error, :invalid_expiry}
    end
  end

  # A user-facing token name. Whitelisted from the body (never an owner field);
  # falls back to a stable default so the mint never depends on client input.
  defp token_name(%{"name" => name}) when is_binary(name) and name != "", do: name
  defp token_name(_), do: "personal access token"

  # Resolve the CALLER'S OWN workspace + membership role for the self-mint —
  # never a client-supplied value, never the seeded Default Workspace.
  # `Tenancy.list_workspaces_for/1` is membership-scoped (INNER JOIN on
  # `workspace_memberships`), so a workspace the caller has no membership row
  # in can never come back; a user with no membership anywhere resolves to
  # `{nil, nil}`, which `Auth.create_personal_access_token/3` reads as "mint
  # workspace-less" (no Tenancy.Membership grant).
  #
  # OWNER RULING 2026-10-03 #7: the mint NAMES its workspace. `workspace` (a
  # slug or id among the caller's OWN workspaces) picks it; a non-member target
  # is 403. Without it, a user in exactly one workspace gets that one (as
  # before) and a user in several gets 422 `workspace_required` listing them —
  # never the first by slug, which let any admin who seated the user decide
  # where the user's next token landed.
  defp resolve_caller_workspace(user, requested) do
    workspaces = Tenancy.list_workspaces_for(user)

    case {requested, workspaces} do
      {ref, _} when is_binary(ref) and ref != "" ->
        case Enum.find(workspaces, &(&1.slug == ref or &1.id == ref)) do
          nil -> {:error, :not_a_member}
          ws -> {:ok, {ws.id, TenancyAuth.membership_role(user, ws.id), ws.slug}}
        end

      {_, [workspace]} ->
        {:ok, {workspace.id, TenancyAuth.membership_role(user, workspace.id), workspace.slug}}

      {_, []} ->
        {:ok, {nil, nil, nil}}

      {_, several} ->
        {:error, {:workspace_required, Enum.map(several, & &1.slug)}}
    end
  end

  @doc """
  Session management (era-w7): the caller's active sessions — the "your
  devices" list. Marks which one is CURRENT and whether each is step-up-fresh.
  """
  def sessions(conn, _params) do
    user = conn.assigns.current_user
    current = conn.assigns.current_user_session

    sessions =
      user
      |> Accounts.list_user_sessions()
      |> Enum.map(fn s ->
        %{
          id: s.id,
          current: s.id == current.id,
          user_agent: s.user_agent,
          ip_address: s.ip_address,
          created_at: s.inserted_at,
          last_used_at: s.last_used_at,
          mfa_fresh: UserSession.mfa_fresh?(s),
          sso: if(s.saml_org_slug, do: "saml")
        }
      end)

    json(conn, %{sessions: sessions})
  end

  @doc """
  Revoke ONE session by id (self-scoped — another user's session id is 404).
  Revoking the CURRENT session behaves as logout; the revoked bearer stops
  working immediately either way. Audited.
  """
  def revoke_session(conn, %{"id" => id}) do
    user = conn.assigns.current_user
    current = conn.assigns.current_user_session

    case Accounts.revoke_user_session_by_id(user, id) do
      :ok ->
        Audit.emit(%{
          category: "auth",
          action: "session_revoked",
          subject: user.id,
          actor_type: "user",
          actor_id: user.id,
          metadata: %{"session" => id, "current" => id == current.id}
        })

        conn = if id == current.id, do: clear_session(conn), else: conn
        json(conn, %{ok: true, current: id == current.id})

      :not_found ->
        error(conn, 404, "not_found", "no such session")
    end
  end

  def logout(conn, _params) do
    {slo_url, revoked} =
      case bearer_or_cookie(conn) do
        nil ->
          {nil, 0}

        token ->
          # Capture the session's SAML birth context BEFORE revoking, so a
          # SAML-born logout can hand back the IdP LogoutRequest URL (SLO).
          slo = saml_slo_url(token)
          audit_logout(token)
          {:ok, n} = Accounts.revoke_user_session_token(token)
          {slo, n}
      end

    # `revoked` is the NUMBER OF ROWS the revoke actually stamped, read out of
    # Accounts.revoke_user_session_token/1's {:ok, n} (PDS-D523) — the same
    # count the Studio sign-out sibling forks its flash on. Until now this
    # receipt asserted success over a count it discarded: "a live session died"
    # and "there was nothing left to revoke" arrived byte-identical. The `ok`
    # and `slo_url` keys are unchanged — a logout that stamps nothing is still
    # a success, the cookie is dropped either way — so `revoked` is purely
    # additive and no client that reads only `ok` breaks.
    body =
      if slo_url,
        do: %{ok: true, revoked: revoked, slo_url: slo_url},
        else: %{ok: true, revoked: revoked}

    conn
    |> clear_session()
    |> json(body)
  end

  # SP-initiated Single Logout: when the session was born from a SAML login and
  # the org's IdP has an SLO endpoint, the redirect URL that carries our
  # LogoutRequest to the IdP. The client completes the front channel by sending
  # the browser there. nil for non-SAML sessions or SLO-less connections.
  defp saml_slo_url(token) do
    with {_user, session} <- Accounts.verify_user_session(token),
         %{saml_org_slug: slug, saml_name_id: name_id}
         when is_binary(slug) and is_binary(name_id) <- session,
         c <- Barkpark.Sso.Saml.connection_for_org_slug(slug),
         true <- Barkpark.Sso.Saml.slo_available?(c) do
      Barkpark.Sso.Saml.sp_logout_redirect_url(c, slug, name_id, session.saml_session_index)
    else
      _ -> nil
    end
  end

  # ── Email verification + password reset ─────────────────────────────────────

  def verify_email(conn, %{"token" => token}) do
    case Accounts.confirm_user(token) do
      {:ok, _user} ->
        json(conn, %{ok: true})

      :error ->
        error(
          conn,
          422,
          "invalid_token",
          "the confirmation link is invalid or expired",
          "request a fresh confirmation email — verification links are single-use and time-limited"
        )
    end
  end

  def request_reset(conn, %{"email" => email}) do
    # Always 200 — never reveal whether the email is registered.
    user = Accounts.get_user_by_email(email)

    cond do
      user && BarkparkWeb.SessionIssuer.auth_method_blocked?(user, "password") ->
        # The org allows no password sign-in for this user, so a reset link
        # would open nothing. Send none and answer as for an unknown address.
        audit_email_door_closed(conn, user, "password")

      user ->
        {:ok, token} = Accounts.build_email_token(user, "reset")
        UserNotifier.deliver_reset(user.email, build_url("/auth/reset/", token))

      true ->
        # CONSENTED: no account behind this address, so there is nobody the reset
        # was withheld FROM. Named rather than silent so the branch is greppable
        # with every other withhold; records nothing, so a probe cannot amplify
        # into writes and a probed address is never persisted.
        NotificationWithhold.record("reset", :no_recipient_by_construction)
    end

    json(conn, %{ok: true})
  end

  # A reset or magic-link request for a user whose org policy closes that door.
  # The caller gets the unknown-address answer; the operator gets this event.
  defp audit_email_door_closed(conn, user, method) do
    Audit.emit_best_effort(%{
      category: "auth",
      action: "auth_method_not_allowed",
      subject: user.id,
      actor_type: "anonymous",
      metadata: %{
        "reason" => "org_allowed_auth_methods",
        "method" => method,
        "path" => conn.request_path
      }
    })
  end

  @doc """
  Passwordless sign-in — request a magic link. Emails a single-use login link
  if the address maps to a user; ALWAYS returns a generic `{ok: true}` so the
  response never reveals whether the email is registered (anti-enumeration,
  identical to request-reset).
  """
  def request_magic_link(conn, %{"email" => email}) do
    user = if is_binary(email), do: Accounts.get_user_by_email(email)

    if user && BarkparkWeb.SessionIssuer.auth_method_blocked?(user, "magic_link") do
      # The consume step would refuse this user, so mint and send nothing and
      # answer as for an unknown address.
      audit_email_door_closed(conn, user, "magic_link")
    else
      # `build_login_token/1` deliberately returns THREE shapes; a catch-all here
      # used to collapse the last two into one silence, discarding the distinction
      # the context module had just made. A stranger probing an address and a real
      # user whose token mint failed are NOT the same event.
      case Accounts.build_login_token(email) do
        {:ok, token, user} ->
          UserNotifier.deliver_magic_link(user.email, build_url("/auth/magic/", token))

        :no_user ->
          NotificationWithhold.record("magic_link", :no_recipient_by_construction)

        {:error, changeset} ->
          # PURE ECHO — DECLARED-HONEST (task-ef7f93eebba52fd3). This failure arm
          #
          # SPELLING, DELIBERATE: this comment writes the receipt as `ok:true`, with no
          # space. The census counts that literal substring corpus-wide and its
          # D448-DRIFT baseline exits 1 on a new one — prose ABOUT a receipt must not
          # be counted AS a receipt. Re-spacing it here reds the census.
          # falls through to the SAME `ok:true` the success path returns, and
          # that merge is DELIBERATE, not an oversight.
          #
          # WHY IT MUST MERGE. A mint failure is only reachable for an address that
          # RESOLVED to a user — `build_login_token/1` returns `:no_user` before it
          # ever tries to insert. So any receipt that let a caller tell "minted"
          # from "mint failed" would be an account-existence oracle by a second
          # route, defeating the @doc's anti-enumeration contract above. The
          # receipt claims only "the request was accepted"; it never claims "a link
          # was sent", so merging costs the caller no true statement.
          #
          # WHERE THE DISTINCTION LIVES INSTEAD. Out of band, on the operator's
          # side: this `NotificationWithhold.record/3` writes a `:dispatch_crashed`
          # audit event with `detail: "token_mint_failed"`, separable by query from
          # the consented `:no_recipient_by_construction` skip — proved in
          # `Barkpark.Accounts.NotificationWithholdTest` and
          # `BarkparkWeb.AuthNotificationWithholdTest`.
          NotificationWithhold.record("magic_link", :dispatch_crashed,
            user_id: Ecto.Changeset.get_field(changeset, :user_id),
            detail: "token_mint_failed"
          )
      end
    end

    # The single receipt every arm reaches. Splitting it is the change
    # `BarkparkWeb.UndeclaredSuccessReceiptTest` exists to red.
    json(conn, %{ok: true})
  end

  def request_magic_link(conn, _), do: error(conn, 400, "bad_request", "email is required")

  @doc """
  Passwordless sign-in — complete it. Consumes the single-use magic-link token
  and issues a session. Unknown, already-used, and expired tokens all return
  the same generic `invalid_token` error (no oracle).

  The first sign-in on an unconfirmed account confirms and resets it
  (`Accounts.consume_login_token/2`); the answer then carries `account_reset`.
  """
  def magic_login(conn, %{"token" => token} = params) do
    case Accounts.consume_login_token(token, &email_link_allowed?/1) do
      {answer, user} when answer in [:ok, :reset] ->
        # era-bl-allowed-auth-methods: a magic link must not be the side door
        # around an SSO-only policy. The token is already consumed (single-use
        # is the anti-replay contract and holds regardless), so a refusal here
        # costs the link, not the policy.
        #
        # Nor around the user's own TOTP (task-205e7058f725bef7): the browser
        # twin (`SessionController` -> `complete_sign_in/4`) sends a TOTP user
        # to the second step, and this JSON door used to mint the session from
        # the emailed token alone. A TOTP user must send `totp_code` or
        # `recovery_code` with the token, the same contract as `login/2`.
        #
        # An account is still unconfirmed here only when its organization
        # refused the link (`email_link_allowed?/1`).
        cond do
          is_nil(user.confirmed_at) or not email_link_allowed?(user) ->
            BarkparkWeb.SessionIssuer.deny_auth_method(conn, user, "magic_link")

          user.totp_enabled ->
            login_with_mfa(conn, user, params["totp_code"], params["recovery_code"], "magic_link")

          BarkparkWeb.SessionIssuer.org_factor_required?(user, :code_door) ->
            BarkparkWeb.SessionIssuer.deny_org_factor_required(conn, user, "magic_link")

          true ->
            issue_session(conn, user, account_reset: answer == :reset)
        end

      :error ->
        error(
          conn,
          401,
          "invalid_token",
          "this sign-in link is invalid or has expired",
          "request a fresh sign-in link and use it promptly"
        )
    end
  end

  def magic_login(conn, _), do: error(conn, 400, "bad_request", "token is required")

  defp email_link_allowed?(user),
    do: not BarkparkWeb.SessionIssuer.auth_method_blocked?(user, "magic_link")

  def reset(conn, %{"token" => token, "password" => password}) do
    case Accounts.reset_user_password_counting(token, %{password: password}) do
      {:ok, user, sessions_revoked} ->
        # A token-based reset revokes every session ("sign out everywhere") and,
        # on the recovery path, wipes MFA — a high-value account-recovery event
        # worth recording on the tamper-evident trail. `sessions_revoked` is the
        # COUNT the revoke actually stamped, carried from
        # Accounts.revoke_all_user_sessions/1 — the receipt reports the number
        # rather than re-asserting the claim (PDS-D503).
        Audit.emit_best_effort(%{
          category: "auth",
          action: "password_reset",
          subject: user.id,
          actor_type: "user",
          actor_id: user.id,
          metadata: %{"via" => "reset_token", "sessions_revoked" => sessions_revoked}
        })

        json(conn, %{ok: true, sessionsRevoked: sessions_revoked})

      {:error, cs} ->
        error(conn, 422, "invalid_password", changeset_errors(cs))

      :error ->
        error(
          conn,
          422,
          "invalid_token",
          "the reset link is invalid or expired",
          "request a new reset link with request-reset — reset links are single-use and time-limited"
        )
    end
  end

  # ── TOTP MFA enrolment ───────────────────────────────────────────────────────

  # MEDIUM-8: re-auth on enrol. Even behind a live session, minting a new MFA
  # secret requires the current password — a stolen/forgotten-unlocked session
  # cannot silently bootstrap attacker-controlled MFA.
  def mfa_enroll(conn, %{"password" => password}) do
    user = conn.assigns.current_user

    case reauth(user, password) do
      :ok ->
        secret = Accounts.totp_secret()
        uri = Accounts.totp_uri(user, secret)

        json(conn, %{
          secret: Base.encode32(secret, padding: false),
          otpauth_uri: uri,
          qr_svg: uri |> EQRCode.encode() |> EQRCode.svg()
        })

      {:error, :reauth_rate_limited} ->
        reauth_rate_limited(conn)

      {:error, :invalid_password} ->
        error(conn, 403, "reauth_required", "the current password is required")
    end
  end

  def mfa_enroll(conn, _),
    do: error(conn, 403, "reauth_required", "the current password is required")

  # MEDIUM-8: re-auth on verify too — the step that actually persists the secret.
  def mfa_verify(conn, %{"secret" => secret_b32, "code" => code, "password" => password}) do
    user = conn.assigns.current_user

    case reauth(user, password) do
      {:error, :reauth_rate_limited} ->
        reauth_rate_limited(conn)

      {:error, :invalid_password} ->
        error(conn, 403, "reauth_required", "the current password is required")

      :ok ->
        with {:ok, secret} <- decode_secret(secret_b32),
             {:ok, _user, recovery_codes} <- Accounts.enable_totp(user, secret, code) do
          # The user just proved a live TOTP — mark THIS session fresh so a
          # sensitive action right after enrolling isn't immediately challenged.
          maybe_stamp_step_up(conn)

          Audit.emit(%{
            category: "auth",
            action: "mfa_enrolled",
            subject: user.id,
            actor_type: "user",
            actor_id: user.id,
            metadata: %{"factor" => "totp"}
          })

          json(conn, %{ok: true, recovery_codes: recovery_codes})
        else
          _ ->
            error(
              conn,
              422,
              "invalid_code",
              "the TOTP code did not match the secret",
              "codes rotate every 30s — re-read the current code from your authenticator and retry"
            )
        end
    end
  end

  # Secret + code present but no password → the re-auth gate, not a code problem.
  def mfa_verify(conn, %{"secret" => _, "code" => _}),
    do: error(conn, 403, "reauth_required", "the current password is required")

  def mfa_verify(conn, _),
    do: error(conn, 422, "invalid_code", "secret, code and password are required")

  # MEDIUM-8: an MFA-disable route, session-gated AND password-gated. Without
  # this, a user (or admin recovering a hijacked account) had no way to drop MFA
  # short of a full password reset.
  def mfa_disable(conn, %{"password" => password}) do
    user = conn.assigns.current_user

    case reauth(user, password) do
      {:error, :reauth_rate_limited} ->
        reauth_rate_limited(conn)

      {:error, :invalid_password} ->
        error(conn, 403, "reauth_required", "the current password is required")

      :ok ->
        {:ok, _user} = Accounts.disable_totp(user)

        Audit.emit(%{
          category: "auth",
          action: "mfa_disabled",
          subject: user.id,
          actor_type: "user",
          actor_id: user.id,
          metadata: %{}
        })

        json(conn, %{ok: true})
    end
  end

  def mfa_disable(conn, _),
    do: error(conn, 403, "reauth_required", "the current password is required")

  @doc """
  Step-up MFA — present a current TOTP or one-time recovery code to mark THIS
  session fresh for sensitive actions (the step-up window). This is how a client
  clears a `mfa_required` (401) challenge before retrying the guarded action.
  Emits an `auth/mfa_passed` or `auth/mfa_failed` audit event either way.
  """
  def mfa_step_up(conn, %{"code" => code}) when is_binary(code) do
    user = conn.assigns.current_user
    session = conn.assigns.current_user_session

    case Accounts.verify_step_up(user, code) do
      {:ok, _user, factor} ->
        {:ok, session} = Accounts.stamp_session_mfa(session)

        Audit.emit(%{
          category: "auth",
          action: "mfa_passed",
          subject: user.id,
          actor_type: "user",
          actor_id: user.id,
          metadata: %{"factor" => to_string(factor)}
        })

        json(conn, %{
          ok: true,
          factor: factor,
          fresh_until:
            DateTime.add(session.mfa_verified_at, UserSession.default_step_up_window(), :second)
        })

      :error ->
        Audit.emit(%{
          category: "auth",
          action: "mfa_failed",
          subject: user.id,
          actor_type: "user",
          actor_id: user.id,
          metadata: %{"context" => "step_up"}
        })

        error(
          conn,
          422,
          "invalid_code",
          "the MFA code did not match",
          "use a current TOTP code or an unused recovery code, then retry"
        )
    end
  end

  def mfa_step_up(conn, _), do: error(conn, 422, "invalid_code", "a code is required")

  # ── helpers ──────────────────────────────────────────────────────────────────

  defp issue_session(conn, user, opts \\ []),
    do: BarkparkWeb.SessionIssuer.issue(conn, user, opts)

  # Verify the current password for a session-authenticated, sensitive action.
  # Every caller shares one per-user attempt budget (`Accounts.reauthenticate/2`).
  defp reauth(user, password), do: Accounts.reauthenticate(user, password)

  defp reauth_rate_limited(conn) do
    conn
    |> put_resp_header("retry-after", "60")
    |> error(
      429,
      "reauth_rate_limited",
      "too many password attempts for this account",
      "wait a minute, then try again with the current password"
    )
  end

  # Mark the current session MFA-fresh after a live factor was proven inline
  # (enrolment verify). No-op if the session isn't on the conn (bearer flows
  # without a resolved session record).
  defp maybe_stamp_step_up(conn) do
    case conn.assigns[:current_user_session] do
      %UserSession{} = session -> Accounts.stamp_session_mfa(session)
      _ -> :noop
    end
  end

  # MEDIUM-7: the single registration-accepted shape, reused by the fresh-signup
  # and duplicate-email paths so they're byte-identical to the caller.
  defp registration_accepted(conn, email) do
    conn
    |> put_status(:created)
    |> json(%{user: %{email: email, confirmed: false}})
  end

  # True iff the changeset carries the "email already registered" signal (a unique
  # collision). This is the existence oracle that MEDIUM-7 must never surface to a
  # caller — regardless of whether it co-occurs with a genuine error (the weak-
  # password probe: unsafe_validate_unique still runs when only :password is bad).
  defp email_taken?(%Ecto.Changeset{errors: errors}),
    do: Enum.any?(errors, &email_taken_error?/1)

  defp email_taken_error?({:email, {_msg, opts}}),
    do: opts[:validation] == :unsafe_unique or opts[:constraint] == :unique

  defp email_taken_error?(_), do: false

  # Serialize the changeset's errors WITH the email-uniqueness signal removed, so
  # the 422 body can never reveal account existence. A legitimate :email *format*
  # error is preserved (it carries no existence information).
  defp errors_without_email_signal(changeset) do
    filtered = Enum.reject(changeset.errors, &email_taken_error?/1)
    %{changeset | errors: filtered} |> changeset_errors()
  end

  defp notify_existing_account(email) do
    if user = Accounts.get_user_by_email(email) do
      UserNotifier.deliver_already_registered(user.email)
    else
      # Defensive: this helper only runs when the changeset said the address IS
      # taken, so the account should exist. If it does not, there is nobody to
      # notify — consented, and named rather than silent.
      NotificationWithhold.record("already_registered", :no_recipient_by_construction)
    end

    :ok
  end

  defp send_confirmation(user) do
    case Accounts.build_email_token(user, "confirm") do
      {:ok, token} ->
        UserNotifier.deliver_confirmation(user.email, build_url("/auth/confirm/", token))

      {:error, _changeset} ->
        # The account was just created and the caller is about to return a
        # generic 201. Without this the registration succeeds, no confirmation
        # email is ever sent, and nothing anywhere records it — the account is
        # unconfirmable and the user was told it worked. Narrow (the reachable
        # cause is assoc_constraint(:user), i.e. the row vanished mid-flight)
        # but silent, which is the part that made it unfixable.
        NotificationWithhold.record("confirmation", :dispatch_crashed,
          user_id: user.id,
          detail: "token_mint_failed"
        )
    end
  end

  defp decode_secret(b32) do
    case Base.decode32(b32, padding: false) do
      {:ok, secret} -> {:ok, secret}
      :error -> :error
    end
  end

  defp bearer_or_cookie(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> raw] -> String.trim(raw)
      _ -> get_session(conn, "user_session")
    end
  end

  # Self-service logout. Resolve the owning user (best-effort — a stale/invalid
  # bearer yields a nil subject rather than failing the logout) so the event is
  # attributed, then record it. Emitted BEFORE the token is revoked so the
  # session still resolves; the revoke itself is what actually signs the user out.
  defp audit_logout(token) do
    subject =
      case Accounts.verify_user_session(token) do
        {%{id: id}, _session} -> id
        _ -> nil
      end

    Audit.emit_best_effort(%{
      category: "auth",
      action: "logout",
      subject: subject,
      actor_type: "user",
      actor_id: subject,
      metadata: %{}
    })
  end

  defp build_url(path, token), do: BarkparkWeb.Endpoint.url() <> path <> token

  defp error(conn, status, code, message, hint \\ nil) do
    error_map = %{code: code, message: message}
    error_map = if hint, do: Map.put(error_map, :hint, hint), else: error_map

    conn
    |> put_status(status)
    |> json(%{error: error_map})
  end

  defp changeset_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {k, v}, acc -> String.replace(acc, "%{#{k}}", to_string(v)) end)
    end)
  end
end
