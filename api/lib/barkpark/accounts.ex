defmodule Barkpark.Accounts do
  @moduledoc """
  Core user accounts: registration, password login, login sessions, email
  verification + password reset, and TOTP MFA with recovery codes.

  The security invariants live here so HTTP controllers stay thin:

    * passwords are argon2id (`User`); login is constant-time and does a dummy
      verify for unknown emails (no account-existence leak);
    * session + email tokens are random 32-byte secrets stored only as SHA-256
      hashes — the plaintext is returned once and never persisted;
    * a password reset revokes every existing session ("sign out everywhere");
    * TOTP secrets are encrypted at rest; recovery codes are one-time and stored
      only as hashes.
  """
  import Ecto.Query, warn: false
  alias Barkpark.Audit
  alias Barkpark.Repo
  alias Barkpark.Accounts.{User, UserSession, UserEmailToken}
  alias Barkpark.Tenancy.Membership

  @rand_bytes 32
  @recovery_code_count 10

  # ── Registration & lookup ──────────────────────────────────────────────────

  # @canonical capability:user-auth aka:login,register,session,password,mfa,totp,accounts
  @doc "Register a new user. `{:ok, user}` or `{:error, changeset}`."
  @spec register_user(map()) :: {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def register_user(attrs) do
    %User{}
    |> User.registration_changeset(attrs)
    |> Repo.insert()
  end

  @doc "Changeset for live registration form validation."
  def change_user_registration(attrs \\ %{}),
    do: User.registration_changeset(%User{}, attrs)

  @spec get_user(binary() | nil) :: User.t() | nil
  def get_user(id) do
    # Guard the :binary_id cast: a non-UUID id would raise Ecto.Query.CastError
    # the moment a caller wires a raw path param in. A malformed id matches no
    # row -> nil, matching the guarded siblings (auth, media, tenancy, scim, ...).
    case Repo.uuid_or_nil(id) do
      nil -> nil
      uuid -> Repo.get(User, uuid)
    end
  end

  @spec get_user_by_email(String.t()) :: User.t() | nil
  def get_user_by_email(email) when is_binary(email),
    do: Repo.get_by(User, email: String.downcase(email))

  @doc "Lock an existing user against deletion for the caller's transaction."
  @spec lock_user_for_reference(binary()) :: boolean()
  def lock_user_for_reference(user_id) do
    Repo.exists?(from u in User, where: u.id == ^user_id, lock: "FOR KEY SHARE")
  end

  @doc """
  Workspace-scoped recipient-email typeahead for the Share-access sheet. Returns
  up to `opts[:limit]` (default 8) member emails whose address begins with
  `prefix`, ordered by email. PURE UX — the mint path still validates the
  recipient server-side.

  SCOPING (load-bearing): the searchable population is the CURRENT workspace's
  MEMBERS ONLY — an INNER JOIN to `workspace_memberships` on the `user`
  principal (`m.principal_id == u.id AND m.principal_type == "user" AND
  m.workspace_id == workspace_id`). NEVER the whole users table, NEVER
  cross-tenant. Fails CLOSED: a blank prefix or a nil/blank `workspace_id`
  returns `[]` (no member dump). The prefix's `%`/`_`/`\\` are escaped so a
  typed `%` matches literally and cannot wildcard-dump the roster. Projects
  EMAIL STRINGS ONLY — the User schema has no display name and no other column
  is exposed.
  """
  @spec search_by_email_prefix(String.t(), binary(), keyword()) :: [String.t()]
  def search_by_email_prefix(prefix, workspace_id, opts \\ [])

  def search_by_email_prefix(prefix, workspace_id, opts)
      when is_binary(prefix) and is_binary(workspace_id) and workspace_id != "" do
    case String.trim(prefix) do
      "" ->
        []

      trimmed ->
        pattern = escape_like(String.downcase(trimmed)) <> "%"
        limit = Keyword.get(opts, :limit, 8)

        Repo.all(
          from u in User,
            join: m in Membership,
            on:
              m.principal_id == u.id and m.principal_type == "user" and
                m.workspace_id == ^workspace_id,
            where: ilike(u.email, ^pattern),
            order_by: u.email,
            limit: ^limit,
            select: u.email
        )
    end
  end

  def search_by_email_prefix(_, _, _), do: []

  # Escape LIKE/ILIKE wildcards so a user-typed "%"/"_" matches literally (never
  # a roster dump). Backslash is Postgres' default LIKE escape char, so escape it
  # first, then the metacharacters.
  defp escape_like(str) do
    str
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end

  @doc """
  Return the user iff `email` + `password` match. Constant-time: an unknown
  email still runs a dummy argon2 verify so timing cannot distinguish
  "no such user" from "wrong password".
  """
  @spec get_user_by_email_and_password(String.t(), String.t()) :: User.t() | nil
  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = get_user_by_email(email)

    cond do
      # A locked account fails like any bad credential — NO distinct response,
      # so the lockout never widens the anti-enumeration oracle. The password
      # is still verified (constant-time) but the result is discarded.
      locked?(user) ->
        _ = User.valid_password?(user, password)
        nil

      User.valid_password?(user, password) ->
        reset_failed_logins(user)
        user

      true ->
        record_failed_login(user)
        nil
    end
  end

  @doc "Seconds a locked-out account stays locked once the threshold is crossed."
  def lockout_window_seconds, do: Application.get_env(:barkpark, :login_lockout_seconds, 900)

  @doc "Consecutive failed logins that trip the lockout."
  def max_failed_logins, do: Application.get_env(:barkpark, :max_failed_logins, 10)

  # nil user (unknown email) is never "locked" — the dummy verify still runs so
  # timing can't distinguish it.
  defp locked?(%User{locked_until: until}) when not is_nil(until),
    do: DateTime.compare(DateTime.utc_now(), until) == :lt

  defp locked?(_), do: false

  # Count a failure; once the threshold is crossed, stamp `locked_until`. No-op
  # for an unknown email (nothing to protect / would enable user enumeration).
  defp record_failed_login(%User{} = user) do
    n = (user.failed_login_count || 0) + 1
    locked? = n >= max_failed_logins()

    attrs =
      if locked? do
        %{
          failed_login_count: n,
          locked_until: DateTime.add(DateTime.utc_now(), lockout_window_seconds(), :second)
        }
      else
        %{failed_login_count: n}
      end

    user |> Ecto.Changeset.change(attrs) |> Repo.update()

    # The lockout TRIP is a distinct security event — a real account crossed the
    # failed-attempt threshold and is now locked. Only fired on the crossing
    # (a locked account short-circuits in `locked?/1` before ever reaching here),
    # so it is not re-emitted on every subsequent blocked attempt. This DOES
    # imply the account exists, but that is inherent to a lockout (you cannot
    # lock a non-existent account) and unlike the generic failed-login event it
    # takes 10 failures to provoke — no cheap enumeration oracle.
    if locked? do
      Audit.emit_best_effort(%{
        category: "auth",
        action: "account_locked",
        subject: user.id,
        actor_type: "user",
        actor_id: user.id,
        metadata: %{"failed_count" => n}
      })
    end

    :ok
  end

  defp record_failed_login(_), do: :ok

  # A successful login clears the counter + any lock.
  defp reset_failed_logins(%User{failed_login_count: 0, locked_until: nil}), do: :ok

  defp reset_failed_logins(%User{} = user) do
    user
    |> Ecto.Changeset.change(%{failed_login_count: 0, locked_until: nil})
    |> Repo.update()

    :ok
  end

  @doc """
  Change an existing user's password (verify current first), revoking all
  sessions. The current-password check spends the shared re-check budget
  (`reauthenticate/2`); past it the answer is `{:error, :reauth_rate_limited}`
  and nothing changes.
  """
  @spec update_user_password(User.t(), String.t(), map()) ::
          {:ok, User.t()}
          | {:error, Ecto.Changeset.t()}
          | {:error, :invalid_current}
          | {:error, :reauth_rate_limited}
  def update_user_password(%User{} = user, current_password, attrs) do
    case reauthenticate(user, current_password) do
      :ok ->
        # Drops the revoked-session count deliberately: this arity publishes no
        # claim about sessions, so it has nothing to carry it to.
        case do_reset_password(user, attrs) do
          {:ok, updated, _revoked} -> {:ok, updated}
          err -> err
        end

      {:error, :reauth_rate_limited} ->
        {:error, :reauth_rate_limited}

      {:error, :invalid_password} ->
        {:error, :invalid_current}
    end
  end

  @doc """
  Set (or clear, with `nil`/blank) an account's display name
  (task-cfb6ca3f5ffaf099). Not security-sensitive — no reauth, no session
  revocation. `Media.Storage.Actor.display/2` reads it to name another
  account's checkout-lock holder instead of the generic "another editor".
  """
  @spec update_display_name(User.t(), map()) ::
          {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def update_display_name(%User{} = user, attrs) do
    user
    |> User.display_name_changeset(attrs)
    |> Repo.update()
  end

  @doc """
  The display names of these accounts, `%{user_id => name}`, for the ones that
  set one (task-2eae7f4056c3a970): the roster names its people as the user menu
  names you. One query; unknown ids and unset names are simply absent.
  """
  @spec display_names([binary()]) :: %{binary() => String.t()}
  def display_names([]), do: %{}

  def display_names(ids) when is_list(ids) do
    from(u in User,
      where: u.id in ^ids and not is_nil(u.display_name) and u.display_name != "",
      select: {u.id, u.display_name}
    )
    |> Repo.all()
    |> Map.new()
  end

  # Owner ruling #34 item 1 (2026-10-03, task-d9e8f02056e39763): ONE per-user
  # budget for every door that re-checks a signed-in user's current password —
  # erase (JSON and Studio), password change, TOTP enrol/verify/disable, passkey
  # add and remove. Before, only Studio's erase form counted, so a session
  # holder could guess the password through any JSON re-check at the general
  # per-IP rate. Five attempts, refilled at one a minute (the erase form's old
  # numbers). Every attempt with a password spends one, right or wrong, so the
  # budget cannot be probed; a legitimate flow uses one or two. The key is the
  # user id, never the IP. The cost, stated: someone holding a session can
  # spend the budget and hold these actions shut for a few minutes; sign-in and
  # password reset do not draw on it.
  @reauth_capacity 5
  @reauth_refill_per_sec 1 / 60

  @doc """
  Re-check `password` as `user`'s current password before a sensitive action.

  Returns `:ok`, `{:error, :invalid_password}` (wrong, missing or empty), or
  `{:error, :reauth_rate_limited}` when the shared per-user budget is spent —
  then even the right password is refused. A missing or empty password spends
  nothing (it is not a guess).
  """
  @spec reauthenticate(User.t(), term()) ::
          :ok | {:error, :invalid_password} | {:error, :reauth_rate_limited}
  def reauthenticate(%User{} = user, password) when is_binary(password) and password != "" do
    cond do
      not reauth_attempt_allowed?(user) -> {:error, :reauth_rate_limited}
      User.valid_password?(user, password) -> :ok
      true -> {:error, :invalid_password}
    end
  end

  def reauthenticate(%User{}, _password), do: {:error, :invalid_password}

  # `scoped_key/2` is the identity outside tests and there is no conn here, so
  # the key is per user either way (the census in
  # rate_limiter_scoped_key_coverage_test.exs requires the call shape).
  defp reauth_attempt_allowed?(%User{id: id}) do
    Barkpark.RateLimiter.check(Barkpark.RateLimiter.scoped_key(nil, {:reauth_attempt, id}),
      capacity: @reauth_capacity,
      refill_per_sec: @reauth_refill_per_sec
    ) == :ok
  end

  # ── Sessions ───────────────────────────────────────────────────────────────

  @doc "Mint a session token for `user`. Returns the one-time plaintext bearer."
  @spec create_user_session_token(User.t(), keyword()) ::
          {:ok, binary()} | {:error, Ecto.Changeset.t()}
  def create_user_session_token(%User{} = user, opts \\ []) do
    plaintext = generate_token()
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)
    expires = DateTime.add(now, UserSession.default_validity_days() * 24 * 3600, :second)

    # A login that presented an MFA factor mints an already-fresh session, so a
    # sensitive action taken right after logging in isn't challenged again.
    mfa_verified_at = if Keyword.get(opts, :mfa_verified, false), do: now

    %UserSession{}
    |> UserSession.changeset(%{
      user_id: user.id,
      token_hash: UserSession.hash_token(plaintext),
      expires_at: expires,
      last_used_at: now,
      mfa_verified_at: mfa_verified_at,
      ip_address: Keyword.get(opts, :ip_address),
      ip_source: Keyword.get(opts, :ip_source),
      user_agent: Keyword.get(opts, :user_agent),
      saml_name_id: Keyword.get(opts, :saml_name_id),
      saml_session_index: Keyword.get(opts, :saml_session_index),
      saml_org_slug: Keyword.get(opts, :saml_org_slug),
      idp_mfa: Keyword.get(opts, :idp_mfa, false)
    })
    |> Repo.insert()
    |> case do
      {:ok, _} -> {:ok, plaintext}
      {:error, cs} -> {:error, cs}
    end
  end

  @doc "Resolve a session-token plaintext to its `%User{}` or nil (refreshes last_used_at)."
  @spec verify_user_session_token(binary()) :: User.t() | nil
  def verify_user_session_token(plaintext) do
    case verify_user_session(plaintext) do
      {%User{} = user, _session} -> user
      nil -> nil
    end
  end

  @doc """
  Like `verify_user_session_token/1` but returns BOTH the `%User{}` and the
  live `%UserSession{}` (with `last_used_at` freshly stamped), so callers on
  the step-up path can read/write the session's `mfa_verified_at`. Returns
  `nil` for an unknown, revoked, or expired token.
  """
  @spec verify_user_session(binary()) :: {User.t(), UserSession.t()} | nil
  def verify_user_session(plaintext) when is_binary(plaintext) do
    hash = UserSession.hash_token(plaintext)
    now = DateTime.utc_now()

    query =
      from t in UserSession,
        where: t.token_hash == ^hash and is_nil(t.revoked_at),
        where: is_nil(t.expires_at) or t.expires_at > ^now

    case Repo.one(query) do
      %UserSession{user_id: uid, last_used_at: prev} = session ->
        # era-w8-org-session-policy: enforce the strictest idle/absolute-lifetime
        # bound governing this user's orgs. FAIL CLOSED — a governed session that
        # is idle past the window, or older than the absolute lifetime, is treated
        # as no session (logged out). Checked BEFORE touching last_used_at so the
        # idle measurement uses the real prior-activity timestamp, not this
        # request. An all-nil policy (the default: no governing org sets a bound)
        # is always satisfied, so this path is byte-identical to before — zero-tax.
        policy = Barkpark.Tenancy.org_session_policy_for_user(uid)

        if UserSession.within_org_policy?(session, policy, now) do
          effective_last_used = maybe_touch_session_last_used(hash, prev, now)

          case Repo.get(User, uid) do
            %User{} = user -> {user, %{session | last_used_at: effective_last_used}}
            nil -> nil
          end
        else
          nil
        end

      nil ->
        nil
    end
  end

  def verify_user_session(_), do: nil

  # Throttled `last_used_at` stamp: RequireUserSession calls the verify on EVERY
  # request, so an unthrottled write amplifies to one UPDATE per request. Mirror
  # the API-token twin `Auth.touch_last_used/1` (60s window, same idiom) — skip
  # the redundant write when the column was stamped within the window. This is a
  # pure liveness/perf stamp, NOT security-relevant: the auth decision already
  # happened above, so skipping it never changes a login/session outcome.
  @session_last_used_throttle_seconds 60

  defp maybe_touch_session_last_used(hash, prev, now) do
    stale? =
      is_nil(prev) or
        DateTime.diff(now, prev, :second) > @session_last_used_throttle_seconds

    if stale? do
      stamped = DateTime.truncate(now, :microsecond)

      from(t in UserSession, where: t.token_hash == ^hash)
      |> Repo.update_all(set: [last_used_at: stamped])

      stamped
    else
      prev
    end
  end

  @doc """
  Revoke a single session by plaintext (idempotent). Returns `{:ok, revoked}` —
  the NUMBER OF ROWS the revoke actually stamped: 1 for a live session, 0 when
  there was nothing left to revoke (an already-revoked, expired or unknown
  token).

  The count is the post-condition the caller's receipt implies, so it is
  returned rather than swallowed here — a hardcoded `:ok` discarded the outcome
  AT THE SOURCE, leaving every caller's "signed out" claim unreadable in
  principle (PDS-D523, same widening as `revoke_all_user_sessions/1` in
  PDS-D503). Idempotence is preserved: 0 is a normal answer, not an error.
  """
  @spec revoke_user_session_token(binary()) :: {:ok, non_neg_integer()}
  def revoke_user_session_token(plaintext) when is_binary(plaintext) do
    hash = UserSession.hash_token(plaintext)
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    {revoked, ids} =
      from(t in UserSession,
        where: t.token_hash == ^hash and is_nil(t.revoked_at),
        select: t.id
      )
      |> Repo.update_all(set: [revoked_at: now])

    broadcast_session_teardown(ids)
    {:ok, revoked}
  end

  @doc """
  The id of the live (unrevoked) session row behind a session-token plaintext,
  or nil. A pure read (no `last_used_at` stamp), used by `BarkparkWeb.LiveAuth`
  to subscribe an open LiveView to that session's teardown topic.
  """
  @spec live_session_id(binary()) :: binary() | nil
  def live_session_id(plaintext) when is_binary(plaintext) do
    hash = UserSession.hash_token(String.trim(plaintext))

    Repo.one(
      from t in UserSession,
        where: t.token_hash == ^hash and is_nil(t.revoked_at),
        select: t.id
    )
  end

  def live_session_id(_), do: nil

  # A revoked session must also close the LiveViews it opened
  # (task-807307d827255d7e). Before this only API-token revocation reached an
  # open socket; logout, "sign out everywhere" and SAML single logout left
  # every open Studio tab reading and writing until it reconnected.
  # `BarkparkWeb.LiveAuth` subscribes each mounted LiveView to its session's
  # topic. Best-effort: a broadcast failure never fails the revoke.
  #
  # AFTER COMMIT when a caller asks for it (owner ruling #35, item 8). Inside
  # `with_session_teardown_after_commit/1` the ids are queued and sent only
  # once the caller's transaction has committed; a client that reconnects on
  # the teardown then re-authenticates against a revoked row. Without that
  # wrapper the teardown goes out at once, as before.
  @session_teardown_queue :barkpark_deferred_session_teardown

  @doc false
  @spec broadcast_session_teardown([binary()]) :: term()
  def broadcast_session_teardown(ids) when is_list(ids) do
    case Process.get(@session_teardown_queue) do
      queued when is_list(queued) ->
        if Repo.in_transaction?(),
          do: Process.put(@session_teardown_queue, queued ++ ids),
          else: send_session_teardown(ids)

      _ ->
        send_session_teardown(ids)
    end
  end

  @doc """
  Run `fun` so that every session teardown its transaction triggers is sent
  only AFTER the transaction commits.

  `revoke_all_user_sessions/1` (and the other session revokes) broadcast a
  disconnect to each revoked session's sockets. Called inside a
  `Repo.transaction`, that broadcast used to go out before the revoke
  committed: a client reconnecting in that window re-authenticated on the
  still-valid row and stayed signed in.

  Inside `fun`, a teardown raised while a transaction is open is queued. It is
  sent when `fun` returns `{:ok, _}` and dropped on any other result, a raise,
  a throw or an exit, so a rolled-back revoke sends nothing. A teardown raised
  outside any transaction is sent at once. Nesting runs `fun` as is; the
  outermost call sends. Same contract as `Barkpark.Content.Broadcast.with_deferred_queue/1`
  for content broadcasts.
  """
  @spec with_session_teardown_after_commit((-> term())) :: term()
  def with_session_teardown_after_commit(fun) when is_function(fun, 0) do
    if is_list(Process.get(@session_teardown_queue)) do
      fun.()
    else
      Process.put(@session_teardown_queue, [])

      try do
        fun.()
      else
        {:ok, _} = ok ->
          queued = Process.delete(@session_teardown_queue) || []
          send_session_teardown(queued)
          ok

        other ->
          other
      after
        Process.delete(@session_teardown_queue)
      end
    end
  end

  defp send_session_teardown(ids) do
    Enum.each(ids, fn id ->
      try do
        BarkparkWeb.Endpoint.broadcast(
          BarkparkWeb.UserSocket.session_disconnect_topic(id),
          "disconnect",
          %{}
        )
      rescue
        _ -> :ok
      catch
        _, _ -> :ok
      end
    end)
  end

  @doc """
  Revoke all of a user's live sessions ("sign out everywhere"). Returns
  `{:ok, revoked}` — the NUMBER OF ROWS the revoke actually stamped.

  The count is the post-condition every caller's receipt implies: a bare `:ok`
  reads identically whether three sessions died or zero did (PDS-D503). Callers
  that publish a "sessions were killed" claim MUST carry this number, not
  re-assert it from the fact the call returned.
  """
  @spec revoke_all_user_sessions(User.t()) :: {:ok, non_neg_integer()}
  def revoke_all_user_sessions(%User{id: uid}) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    {revoked, ids} =
      from(t in UserSession,
        where: t.user_id == ^uid and is_nil(t.revoked_at),
        select: t.id
      )
      |> Repo.update_all(set: [revoked_at: now])

    broadcast_session_teardown(ids)
    {:ok, revoked}
  end

  @doc """
  The user's ACTIVE sessions (not revoked, not expired), newest first — the
  "your devices" list. Each row carries device metadata (user_agent, ip,
  created/last-used) for the session-management surface.
  """
  @spec list_user_sessions(User.t()) :: [UserSession.t()]
  def list_user_sessions(%User{id: uid}) do
    now = DateTime.utc_now()

    Repo.all(
      from t in UserSession,
        where: t.user_id == ^uid and is_nil(t.revoked_at),
        where: is_nil(t.expires_at) or t.expires_at > ^now,
        order_by: [desc: t.inserted_at]
    )
  end

  @doc """
  Revoke ONE of `user`'s sessions by its id — self-scoped: a session id
  belonging to another user is `:not_found` (no cross-user probe). Idempotent
  on an already-revoked session.
  """
  @spec revoke_user_session_by_id(User.t(), binary()) :: :ok | :not_found
  def revoke_user_session_by_id(%User{id: uid}, session_id) do
    with {:ok, sid} <- Ecto.UUID.cast(session_id),
         %UserSession{} = session <- Repo.get_by(UserSession, id: sid, user_id: uid) do
      if is_nil(session.revoked_at) do
        now = DateTime.truncate(DateTime.utc_now(), :microsecond)
        {:ok, _} = session |> UserSession.changeset(%{revoked_at: now}) |> Repo.update()
        broadcast_session_teardown([session.id])
      end

      :ok
    else
      _ -> :not_found
    end
  end

  @doc """
  IdP-initiated Single Logout: revoke the SAML-born sessions an IdP
  `LogoutRequest` names — matched by NameID within the org's connection, and
  narrowed to the specific IdP session when a SessionIndex is supplied (an
  empty/absent index logs out all of that subject's sessions for the org, per
  the SAML profile). Returns the number revoked.
  """
  @spec revoke_saml_sessions(String.t(), String.t(), String.t() | nil) :: non_neg_integer()
  def revoke_saml_sessions(org_slug, name_id, session_index)
      when is_binary(org_slug) and is_binary(name_id) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    query =
      from(t in UserSession,
        where:
          t.saml_org_slug == ^org_slug and t.saml_name_id == ^name_id and
            is_nil(t.revoked_at)
      )

    query =
      case session_index do
        idx when is_binary(idx) and idx != "" -> where(query, [t], t.saml_session_index == ^idx)
        _ -> query
      end

    {count, ids} = Repo.update_all(select(query, [t], t.id), set: [revoked_at: now])
    broadcast_session_teardown(ids)
    count
  end

  # ── Email tokens: verify-email + password-reset ────────────────────────────

  @doc """
  Build a single-use email token for `context` (`"confirm"` / `"reset"`).
  Returns `{plaintext, token}` — the plaintext goes in the emailed link; only
  its hash is stored. Caller hands the plaintext to the mailer.
  """
  @spec build_email_token(User.t(), String.t()) ::
          {:ok, binary()} | {:error, Ecto.Changeset.t()}
  def build_email_token(%User{} = user, context) do
    case insert_email_token(user, context) do
      {:ok, plaintext, _row} -> {:ok, plaintext}
      {:error, cs} -> {:error, cs}
    end
  end

  defp insert_email_token(user, context) do
    plaintext = generate_token()
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)
    expires = DateTime.add(now, UserEmailToken.validity_seconds(context), :second)

    %UserEmailToken{}
    |> UserEmailToken.changeset(%{
      user_id: user.id,
      token_hash: UserEmailToken.hash_token(plaintext),
      context: context,
      sent_to: user.email,
      expires_at: expires
    })
    |> Repo.insert()
    |> case do
      {:ok, row} -> {:ok, plaintext, row}
      {:error, cs} -> {:error, cs}
    end
  end

  @doc """
  Mint a one-time sign-in link token for `user` on a platform operator's
  word (`bp auth login-link`, `POST /v1/auth/login-links`), for a box with no
  mail server: the operator hands the link over instead of a mailer.

  It is the magic-link `"login"` token, so it is single-use, short-lived,
  bound to `user` and stored only as its hash; `consume_login_token/1` and
  the `/auth/magic/:token` landing are its only consumers. Returns the
  plaintext and its expiry. The audit row names the operator token and never
  carries the token.
  """
  @spec build_operator_login_token(User.t(), Barkpark.Auth.ApiToken.t()) ::
          {:ok, binary(), DateTime.t()} | {:error, Ecto.Changeset.t()}
  def build_operator_login_token(%User{} = user, actor) do
    with {:ok, plaintext, row} <- insert_email_token(user, "login") do
      %{
        category: "auth",
        action: "login_link_minted_by_operator",
        subject: user.id,
        metadata: %{}
      }
      |> Map.merge(operator_actor(actor))
      |> Audit.emit_best_effort()

      {:ok, plaintext, row.expires_at}
    end
  end

  @doc """
  Build a single-use magic-link **login** token for the account with `email`.

  Returns `{:ok, plaintext, user}` when the email maps to a user (the caller
  mails the plaintext in the link), or `:no_user` when it does not. The caller
  MUST return an identical generic response either way — never leak whether the
  email exists (anti-enumeration, same discipline as request-reset/register).
  """
  @spec build_login_token(term()) ::
          {:ok, binary(), User.t()} | :no_user | {:error, Ecto.Changeset.t()}
  def build_login_token(email) when is_binary(email) do
    case get_user_by_email(email) do
      %User{} = user ->
        case build_email_token(user, "login") do
          {:ok, plaintext} -> {:ok, plaintext, user}
          {:error, _} = err -> err
        end

      _ ->
        :no_user
    end
  end

  def build_login_token(_), do: :no_user

  @doc """
  Consume a magic-link **login** token plaintext, returning the user. Single-use
  (the row is deleted) and expiry-bounded. Unknown, already-used, and expired
  tokens are all indistinguishable — every failure returns `:error`, so the
  consume path is not an existence oracle.

  The link proves the address, so the first one used on an UNCONFIRMED account
  confirms it and resets what was set up before
  (`Privacy.reclaim_unconfirmed/1`), answered as `{:reset, user}` so the caller
  can say so. The link and the reset commit together: on any failure nothing
  has changed and the link still works. A confirmed account is `{:ok, user}`
  and not touched, also when it was confirmed a moment before.

  `reset?` is asked about an unconfirmed user in that same transaction, with
  the account locked. A door that will refuse the sign-in answers `false`: the
  link is used, the account stays as it is, and the answer is `{:ok, user}`
  with `confirmed_at: nil`. That answer is never a sign-in.
  """
  @spec consume_login_token(term(), (User.t() -> boolean())) ::
          {:ok, User.t()} | {:reset, User.t()} | :error
  def consume_login_token(plaintext, reset? \\ fn _user -> true end)

  def consume_login_token(plaintext, reset?) when is_binary(plaintext) do
    with %UserEmailToken{user_id: uid} = tok <- fetch_email_token(plaintext, "login"),
         %User{} = user <- Repo.get(User, uid) do
      if is_nil(user.confirmed_at),
        do: use_first_login_link(tok, reset?),
        else: use_login_link(tok, user)
    else
      _ -> :error
    end
  end

  def consume_login_token(_, _), do: :error

  # Stale-guarded: of two uses racing on one link, the loser gets the same
  # `:error` as a used link, never a raised StaleEntryError.
  defp use_login_link(tok, user) do
    case Repo.delete(tok, stale_error_field: :id) do
      {:ok, _} -> {:ok, user}
      {:error, _changeset} -> :error
    end
  end

  # The user was read without a lock, so everything is decided again here: on the
  # locked account, and by asking `reset?` now. The link goes first, since a
  # reset deletes every email token of the user, this one included.
  defp use_first_login_link(tok, reset?) do
    result =
      Repo.transaction(fn ->
        Barkpark.Accounts.Privacy.lock_for_credential_revocation!()

        with %User{} = user <- lock_links_and_user(tok.user_id),
             {:ok, user} <- use_login_link(tok, user) do
          if is_nil(user.confirmed_at) and reset?.(user),
            do: reset_or_roll_back(user),
            else: {:ok, user}
        else
          _ -> Repo.rollback(:used)
        end
      end)

    case result do
      {:ok, answer} -> answer
      {:error, :used} -> :error
      # Not "used or expired": nothing changed and the link still works.
      {:error, {:reset_failed, _reason}} -> raise "the first email-link sign-in was rolled back"
    end
  end

  defp reset_or_roll_back(user) do
    case Barkpark.Accounts.Privacy.reclaim_unconfirmed(user) do
      {:ok, reset} -> {:reset, reset}
      {:error, reason} -> Repo.rollback({:reset_failed, reason})
    end
  end

  # The email tokens first, then the user: the order `confirm_user/1` takes them
  # in, so one simply waits for the other.
  defp lock_links_and_user(user_id) do
    Repo.all(
      from t in UserEmailToken,
        where: t.user_id == ^user_id,
        order_by: t.id,
        select: t.id,
        lock: "FOR UPDATE"
    )

    Repo.one(from u in User, where: u.id == ^user_id, lock: "FOR NO KEY UPDATE")
  end

  @doc "Confirm a user's email from a `\"confirm\"` token plaintext. Consumes the token."
  @spec confirm_user(term()) :: {:ok, User.t()} | :error
  def confirm_user(plaintext) when is_binary(plaintext) do
    with %UserEmailToken{user_id: uid} = tok <- fetch_email_token(plaintext, "confirm"),
         %User{} = user <- Repo.get(User, uid),
         {:ok, user} <- use_confirm_link(tok, user) do
      {:ok, user}
    else
      _ -> :error
    end
  end

  # Fail soft on a non-binary token (e.g. Phoenix parses `?token[]=x` into a list) —
  # route malformed input onto the existing :error → 422 path, never a 500.
  def confirm_user(_), do: :error

  # Stale-guarded like a sign-in link: a link used a moment ago is `:error`.
  defp use_confirm_link(tok, user) do
    Repo.transaction(fn ->
      case Repo.delete(tok, stale_error_field: :id) do
        {:ok, _} -> Repo.update!(User.confirm_changeset(user))
        {:error, _changeset} -> Repo.rollback(:used)
      end
    end)
  end

  @doc """
  Confirm a user that an identity provider has ALREADY vouched for, with no
  email-confirmation token.

  `confirm_user/1` needs the plaintext token from the confirmation email.
  IdP-driven provisioning (SSO JIT, OIDC, social login, SCIM) never has one:
  the provider verified the address, so the account is born confirmed. This
  is the one public door for that, so those callers stop reaching past this
  context with a raw `Repo.update!/1` on `User.confirm_changeset/2`.

  Call it ONLY on a user the caller just provisioned from a verified IdP
  assertion. It is not a way to skip email confirmation for a sign-up.
  """
  @spec confirm_provisioned_user(User.t()) :: User.t()
  def confirm_provisioned_user(%User{} = user),
    do: Repo.update!(User.confirm_changeset(user))

  # The password-reset-confirms-account step (task-5adb9639803f4fb7, see
  # `reset_user_password_counting/2`). An already-confirmed account is
  # returned untouched — a reset must never move `confirmed_at` backwards or
  # re-stamp it, and a confirmed account's later member-add must stay a
  # no-op reclaim (`Privacy.reclaim_unconfirmed/1`'s own first clause reads
  # the SAME field this sets).
  defp confirm_if_unconfirmed!(%User{confirmed_at: nil} = user),
    do: Repo.update!(User.confirm_changeset(user))

  defp confirm_if_unconfirmed!(%User{} = user), do: user

  @doc """
  Confirm an account's email on an OPERATOR's word, with no token
  (task-bb41f3a2f5a843a7). The doors are `mix barkpark.user.confirm <email>`
  and `Barkpark.Release.confirm_email/1`, both run on the box: there is no HTTP
  route, so only someone with shell access can vouch for an address.

  Seating an UNCONFIRMED account in a workspace reclaims it (owner ruling #7,
  `Members.add_user_member/4`): its password is replaced and its sessions
  deleted. A seeded editor at an address with no mailbox, or any account on a
  box with no SMTP, can never confirm by mail, so an operator confirms it here
  first and the seat becomes an invitation instead. The password is KEPT: the
  operator is vouching that the person who set it owns the address. Do not run
  it for an account you did not create or cannot vouch for.

  Pending confirm tokens are deleted. An already-confirmed account is returned
  as `{:ok, user, :already_confirmed}` and not touched.
  """
  @spec confirm_user_by_operator(String.t()) ::
          {:ok, User.t()} | {:ok, User.t(), :already_confirmed} | {:error, :not_found}
  def confirm_user_by_operator(email) when is_binary(email) do
    case get_user_by_email(String.trim(email)) do
      nil ->
        {:error, :not_found}

      %User{confirmed_at: %DateTime{}} = user ->
        {:ok, user, :already_confirmed}

      %User{} = user ->
        {:ok, confirm_account_by_operator(user)}
    end
  end

  @doc """
  `confirm_user_by_operator/1` for an account already in hand: confirm it on
  an operator's word, keep its password and sessions, delete its pending
  confirm tokens. `actor` names who vouched in the audit row: `nil` for the
  shell doors, an `%ApiToken{}` for `bp workspace member-add --keep_password`.
  An already-confirmed account is returned untouched.
  """
  @spec confirm_account_by_operator(User.t(), Barkpark.Auth.ApiToken.t() | nil) :: User.t()
  def confirm_account_by_operator(user, actor \\ nil)

  def confirm_account_by_operator(%User{confirmed_at: %DateTime{}} = user, _actor), do: user

  def confirm_account_by_operator(%User{} = user, actor) do
    {:ok, confirmed} =
      Repo.transaction(fn ->
        # The locks a first sign-in by email link takes, in the same order. The
        # audit record below may join this transaction.
        Barkpark.Accounts.Privacy.lock_for_credential_revocation!()

        Repo.delete_all(
          from t in UserEmailToken, where: t.user_id == ^user.id and t.context == "confirm"
        )

        Repo.update!(User.confirm_changeset(user))
      end)

    %{category: "auth", action: "email_confirmed_by_operator", subject: user.id, metadata: %{}}
    |> Map.merge(operator_actor(actor))
    |> Audit.emit_best_effort()

    confirmed
  end

  defp operator_actor(%{id: id}) when is_binary(id), do: %{actor_type: "api_token", actor_id: id}
  defp operator_actor(_), do: %{actor_type: "system"}

  @doc """
  Reset a password from a `"reset"` token plaintext, then revoke all sessions.

  Drops the revoked-session count — use `reset_user_password_counting/2` on any
  path whose receipt CLAIMS the sessions died (PDS-D503).
  """
  @spec reset_user_password(term(), map()) ::
          {:ok, User.t()} | {:error, Ecto.Changeset.t()} | :error
  def reset_user_password(plaintext, attrs) do
    case reset_user_password_counting(plaintext, attrs) do
      {:ok, user, _revoked} -> {:ok, user}
      other -> other
    end
  end

  @doc """
  `reset_user_password/2` widened by its post-condition: returns
  `{:ok, user, sessions_revoked}`, where `sessions_revoked` is the number of
  live sessions the reset actually stamped `revoked_at` on.

  This is what `POST /v1/auth/reset` reports. Without it the receipt is
  byte-identical whether "sign out everywhere" killed three sessions or none.
  """
  @spec reset_user_password_counting(term(), map()) ::
          {:ok, User.t(), non_neg_integer()} | {:error, Ecto.Changeset.t()} | :error
  def reset_user_password_counting(plaintext, attrs) when is_binary(plaintext) do
    with %UserEmailToken{user_id: uid} = tok <- fetch_email_token(plaintext, "reset"),
         %User{} = user <- Repo.get(User, uid) do
      # Atomic reset + token-consume: reset the password FIRST so a policy-failing
      # password rolls back and the token SURVIVES (the reset link stays usable).
      # A concurrent consume (StaleEntryError on delete) rolls back too → :error,
      # never a 500. Mirrors confirm_user/1 above.
      txn =
        Repo.transaction(fn ->
          Barkpark.Accounts.Privacy.lock_for_credential_revocation!()

          case do_reset_password(user, attrs, reset_mfa: true, keep_token_id: tok.id) do
            {:ok, reset_user, revoked} ->
              # The reset link proved mailbox control, and every credential a
              # prior holder set is about to be stripped below, so the address
              # is confirmed now (task-5adb9639803f4fb7). Without this, an
              # account that lost its confirm mail could reset its password
              # and still be refused at login (`email_unconfirmed`) — and a
              # LATER member-add would still see `confirmed_at: nil` and
              # reclaim it (`Privacy.reclaim_unconfirmed/1`), replacing the
              # password this reset just set. An already-confirmed account is
              # untouched (`confirm_if_unconfirmed!/1`'s second clause).
              reset_user = confirm_if_unconfirmed!(reset_user)

              # Owner ruling #13 (task-f4cfc3e2ab4bd6b8): recovery also removes
              # every passkey, social link and owned personal token — whatever a
              # thief added with a stolen session. Same transaction: a failed
              # revoke keeps the old password and the reset link.
              stripped = Barkpark.Accounts.Privacy.strip_added_credentials!(reset_user)

              case Repo.delete(tok, stale_error_field: :id) do
                {:ok, _} -> {reset_user, revoked, stripped}
                {:error, _cs} -> Repo.rollback(:stale)
              end

            {:error, changeset} ->
              Repo.rollback(changeset)
          end
        end)

      case txn do
        {:ok, {reset_user, revoked, stripped}} ->
          Enum.each(
            stripped.revoked_token_ids,
            &Barkpark.Auth.broadcast_socket_teardown(%Barkpark.Auth.ApiToken{id: &1})
          )

          Barkpark.Audit.emit(%{
            category: "auth",
            action: "reset_credentials_cleared",
            subject: reset_user.id,
            actor_type: "user",
            actor_id: reset_user.id,
            metadata: %{
              "passkeys" => stripped.passkeys,
              "social_links" => stripped.social_links,
              "api_tokens_revoked" => length(stripped.revoked_token_ids)
            }
          })

          {:ok, reset_user, revoked}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, changeset}

        {:error, :stale} ->
          :error
      end
    else
      _ -> :error
    end
  end

  # Fail soft on a non-binary token — mirrors confirm_user/1's catch-all above.
  def reset_user_password_counting(_, _), do: :error

  # `reset_mfa: true` (the forgot-password / account-recovery path) also wipes
  # TOTP + recovery codes — MEDIUM-8: a token-based reset must FULLY recover a
  # hijacked account, including any MFA the attacker enrolled. An authenticated
  # password CHANGE (update_user_password) keeps MFA intact (default false).
  defp do_reset_password(user, attrs, opts \\ []) do
    changeset = User.password_changeset(user, attrs)

    changeset =
      if Keyword.get(opts, :reset_mfa, false) do
        User.totp_changeset(changeset, %{
          totp_secret: nil,
          totp_enabled: false,
          recovery_codes_hashed: [],
          last_totp_at: nil
        })
      else
        changeset
      end

    case Repo.update(changeset) do
      {:ok, user} ->
        {:ok, revoked} = revoke_all_user_sessions(user)
        retire_credential_links(user, Keyword.get(opts, :keep_token_id))
        {:ok, user, revoked}

      err ->
        err
    end
  end

  # A reset or change consumed only the ONE reset link it was handed; every
  # other outstanding reset link and magic-login link kept working, so whoever
  # once read the mailbox could reset again (wiping TOTP) or sign in after the
  # owner recovered the account (task-07f85a21a3119c40). The link being consumed
  # (`keep_token_id`) is left for the caller's own stale-guarded delete.
  defp retire_credential_links(%User{id: uid}, keep_token_id) do
    query =
      from t in UserEmailToken, where: t.user_id == ^uid and t.context in ["reset", "login"]

    query =
      if is_binary(keep_token_id),
        do: from(t in query, where: t.id != ^keep_token_id),
        else: query

    Repo.delete_all(query)
  end

  defp fetch_email_token(plaintext, context) do
    hash = UserEmailToken.hash_token(plaintext)
    now = DateTime.utc_now()

    Repo.one(
      from t in UserEmailToken,
        where: t.token_hash == ^hash and t.context == ^context and t.expires_at > ^now
    )
  end

  # ── TOTP MFA ───────────────────────────────────────────────────────────────

  @doc "Generate a fresh TOTP secret (not yet stored) for enrolment."
  @spec totp_secret() :: binary()
  def totp_secret, do: NimbleTOTP.secret()

  @doc "Build the otpauth:// URI for an enrolment QR, given the user + secret."
  @spec totp_uri(User.t(), binary()) :: String.t()
  def totp_uri(%User{email: email}, secret) do
    NimbleTOTP.otpauth_uri("Barkpark:#{email}", secret, issuer: "Barkpark")
  end

  @doc """
  Confirm enrolment: verify `code` against the candidate `secret`, then persist
  it + enable TOTP and mint recovery codes. Returns `{:ok, user, recovery_codes}`
  with the plaintext one-time codes (shown once) or `:error` on a bad code.
  """
  @spec enable_totp(User.t(), binary(), String.t()) ::
          {:ok, User.t(), [String.t()]} | :error
  def enable_totp(%User{} = user, secret, code) when is_binary(code) do
    if NimbleTOTP.valid?(secret, code) do
      {codes, hashes} = generate_recovery_codes()

      {:ok, user} =
        user
        |> User.totp_changeset(%{
          totp_secret: secret,
          totp_enabled: true,
          recovery_codes_hashed: hashes
        })
        |> Repo.update()

      {:ok, user, codes}
    else
      :error
    end
  end

  @doc """
  Disable TOTP and clear recovery codes.

  `last_totp_at` IS PART OF THE WIPE, and this is the whole reason the
  attribute list is spelled out rather than inherited. The stamp is the
  replay guard for ONE secret (`totp_opts/1` feeds it to NimbleTOTP as
  `since:`, and `reused?/3` rejects any code whose 30s step is <= it). Carrying
  it across a disable attaches the OLD secret's consumed step to a BRAND NEW
  one: re-enrol inside the same 30s period as the last successful verify and
  the first `verify_totp/2` against the new secret returns `:error` on a
  perfectly valid code.

  The other two MFA-wipe paths — `do_reset_password/3` with `reset_mfa: true`
  and `Accounts.Privacy` erasure — already clear it. This one drifted, and
  nothing structurally holds the three together, so keep them in sync by hand:
  a field added to the TOTP set belongs in ALL THREE.
  """
  @spec disable_totp(User.t()) :: {:ok, User.t()}
  def disable_totp(%User{} = user) do
    user
    |> User.totp_changeset(%{
      totp_secret: nil,
      totp_enabled: false,
      recovery_codes_hashed: [],
      last_totp_at: nil
    })
    |> Repo.update()
  end

  @doc """
  Validate a live TOTP `code` (non-consuming predicate). Honours the user's
  last-consumed step so a replayed code reads as invalid here too. Prefer
  `verify_totp/2` on the login path — it atomically records consumption.
  """
  @spec valid_totp?(User.t(), String.t()) :: boolean()
  def valid_totp?(%User{totp_enabled: true, totp_secret: secret} = user, code)
      when is_binary(secret) and is_binary(code),
      do: totp_attempt_allowed?(user) and NimbleTOTP.valid?(secret, code, totp_opts(user))

  def valid_totp?(_, _), do: false

  @doc """
  Verify a live TOTP `code` AND consume its time-step so it cannot be replayed
  (MEDIUM-6). Returns `{:ok, user}` on a fresh, valid code; `:error` on an
  invalid code OR one already used in this-or-an-earlier 30s period.

  The consumption write is a COMPARE-AND-SWAP, not a plain update — it closes
  the read-then-write TOCTOU the red-team flagged (LOW): two concurrent verifies
  of the SAME code both pass `NimbleTOTP.valid?` against the same `last_totp_at`,
  then race to stamp it. The CAS advances `last_totp_at` only when the row still
  holds the value this caller read (`is_nil` or `== seen`), so exactly ONE racer
  wins; the loser sees zero rows updated and is rejected as a replay. The stamp
  is therefore also monotonic (a winner always moves it forward).
  """
  # ── CITED SAFE — class A, and the ordering guard is UPSTREAM, not missing
  # (clock-semantics wave, 2026-08-19). Read this before "fixing" the CAS.
  #
  # Provenance: swept as a candidate of the class-C bucket-key defect closed by
  # #12628 (8598c4efe7) and the atomicity defect closed by #12579 (e45f1377bb).
  # This site is neither: `last_totp_at` is an ABSOLUTE STORED INSTANT compared
  # against a persisted column, which is precisely the case where wall clock is
  # CORRECT and `System.monotonic_time` would be meaningless (process-local,
  # gone on restart, incomparable across nodes).
  #
  # (a) STRUCTURAL, before any consequence argument: the CAS below
  #     (`cas_last_totp/2`) is EQUALITY-only — `u.last_totp_at == ^seen` — with
  #     no ordering predicate, and the doc above asserts the stamp is
  #     monotonic. That assertion HOLDS, but not for the reason the code shape
  #     suggests. Ordering is enforced BEFORE the write, by NimbleTOTP's reuse
  #     gate: `reused?/3` (nimble_totp 1.0.0, lib/nimble_totp.ex:250-252) is
  #     `Integer.floor_div(time, period) <= Integer.floor_div(to_unix(since),
  #     period)` => reused => invalid. That is STRICT at step granularity, so
  #     acceptance requires floor(now/30) > floor(since/30), which arithmetically
  #     implies now > since. `totp_opts/1` below is what feeds `since:`.
  #
  # (b) PROVEN, not argued. An exhaustive sweep over a 3-step neighbourhood
  #     (121 x 121 = 14641 (time, since) pairs, each with its own matching code)
  #     found the accepted-with-time-<=-since set EMPTY. End to end: forcing
  #     `last_totp_at` 600 s into the FUTURE — arithmetically identical to a
  #     rewound host clock — makes `verify_totp/2` return `:error` with the
  #     stored value byte-identical; the CAS never runs at all.
  #     CLOCK STEP, both directions: BACKWARD fails CLOSED (the code is rejected
  #     as reuse before any write). FORWARD also fails closed for replay — it
  #     can only advance the consumed step, never rewind it. There is no
  #     direction in which a step admits a replayed code.
  #
  # So the absent `u.last_totp_at < ^now` predicate is REDUNDANT, not
  # absent-and-dangerous, and shipping it would be claiming a defect that does
  # not exist.
  #
  # RESIDUAL — a DEPENDENCY COUPLING, and this is the durable value of the note:
  # the ordering invariant is enforced by a third party's internals, not by
  # anything in this file. A nimble_totp version bump that loosens `reused?/3`
  # to `<`, anyone adding a `time:` option to the `valid?` call, or anyone
  # dropping `since:` from `totp_opts/1`, silently converts this redundant CAS
  # into the real defect — with no test here failing. If you touch any of those
  # three, add the ordering predicate.
  # CONTRAST, deliberately: cloud's twin does NOT rely on the dependency. It
  # stores a step INDEX and guards it in SQL —
  # `u.two_factor_last_step < ^step` in the WHERE at
  # cloud/lib/barkpark_cloud/accounts.ex:2186 — a different mechanism that
  # needs its own guard and has it.
  #
  # WHAT THIS VERDICT DOES NOT REST ON: the MEDIUM-6 / LOW red-team stamps
  # recorded in the doc above. Those graded the read-then-write race between two
  # concurrent verifiers; neither examined what a clock step does to the stamp.
  # The two grounds above are the upstream strict inequality and an exhaustive
  # sweep; neither leans on that history.
  @spec verify_totp(User.t(), String.t()) :: {:ok, User.t()} | :error
  def verify_totp(%User{totp_enabled: true, totp_secret: secret} = user, code)
      when is_binary(secret) and is_binary(code) do
    if totp_attempt_allowed?(user) and NimbleTOTP.valid?(secret, code, totp_opts(user)) do
      now = DateTime.truncate(DateTime.utc_now(), :microsecond)
      consume_totp_step(user, now)
    else
      :error
    end
  end

  def verify_totp(_, _), do: :error

  # task-4d52cfb35cbb0b08: THE PER-ACCOUNT TOTP ATTEMPT BUDGET. Every TOTP
  # check (the Studio /login/mfa step, the JSON MFA doors, step-up, disable)
  # spends one token from a per-user bucket: a burst of
  # `@totp_attempt_capacity`, refilling about 30 a day. Past it even the right
  # code is refused. Without it, POST /login/mfa (the :browser pipeline mounts
  # no RateLimit, and a correct password resets the password lockout) let a
  # password holder guess 6-digit codes as fast as the box answered. The
  # cloud's twin is TwoFactorRateLimiter's daily bound. The key is per USER,
  # never per IP, so rotating addresses buys nothing. The cost, stated: a
  # password holder can spend the budget and hold the account's second step
  # shut for a while; recovery codes and a password reset still work.
  @totp_attempt_capacity 10
  @totp_attempt_refill_per_sec 30 / 86_400

  defp totp_attempt_allowed?(%User{id: id}) do
    Barkpark.RateLimiter.check(Barkpark.RateLimiter.scoped_key(nil, {:totp_attempt, id}),
      capacity: @totp_attempt_capacity,
      refill_per_sec: @totp_attempt_refill_per_sec
    ) == :ok
  end

  # Atomic compare-and-swap on `last_totp_at`: advance to `now` ONLY if the row
  # still holds the value this caller read (`seen`). A concurrent verify that
  # already advanced the column leaves this WHERE unmatched → 0 rows → :error
  # (replay). Closes the verify_totp read-then-write race.
  defp consume_totp_step(%User{id: id, last_totp_at: seen} = user, now) do
    {count, _} =
      User
      |> where([u], u.id == ^id)
      |> cas_last_totp(seen)
      |> Repo.update_all(set: [last_totp_at: now])

    if count == 1 do
      {:ok, %{user | last_totp_at: now}}
    else
      :error
    end
  end

  # No ordering predicate here BY VERDICT, not by omission — clock-semantics
  # wave 2026-08-19 classified this class A / CITED SAFE. NimbleTOTP's strict
  # step gate makes `now > seen` a precondition of ever reaching this write; see
  # the block above `verify_totp/2` for the proof and for the dependency
  # coupling that is the residual.
  defp cas_last_totp(query, nil), do: where(query, [u], is_nil(u.last_totp_at))
  defp cas_last_totp(query, seen), do: where(query, [u], u.last_totp_at == ^seen)

  # Feed NimbleTOTP's `:since` so a code from the same/earlier period as the last
  # consumed step is rejected as reuse (one-time-use within the step window).
  defp totp_opts(%User{last_totp_at: nil}), do: []
  defp totp_opts(%User{last_totp_at: since}), do: [since: since]

  @doc """
  Consume a one-time recovery `code`: if its hash is in the user's list, remove
  it and return `{:ok, user}`; otherwise `:error`. Used as the MFA fallback.

  Consumption is a single atomic DB `UPDATE` — `array_remove(...)` gated by a
  `hash = ANY(recovery_codes_hashed)` membership predicate in the WHERE — NOT a
  read-modify-write. This mirrors the `verify_totp` compare-and-swap and closes
  the same TOCTOU: two concurrent logins with the SAME code both used to pass the
  in-memory `hash in hashes` check and race to `Repo.update`, minting two
  sessions; two DIFFERENT codes were a lost-update that could leave an
  already-consumed code back in the array (reusable). Postgres serializes the row
  UPDATE, so exactly ONE racer removes the hash (1 row) and the loser matches 0
  rows → `:error`. One-time-use holds under concurrency; no login outcome changes.
  """
  @spec consume_recovery_code(User.t(), String.t()) :: {:ok, User.t()} | :error
  def consume_recovery_code(%User{id: id, recovery_codes_hashed: hashes} = user, code)
      when is_binary(code) do
    hash = hash_recovery_code(code)

    {count, _} =
      from(u in User,
        where: u.id == ^id,
        where: fragment("? = ANY(?)", ^hash, u.recovery_codes_hashed),
        update: [
          set: [
            recovery_codes_hashed: fragment("array_remove(?, ?)", u.recovery_codes_hashed, ^hash)
          ]
        ]
      )
      |> Repo.update_all([])

    if count == 1 do
      remaining = List.delete(hashes, hash)

      # A one-time recovery code was just burned — a security-relevant fallback
      # authentication. Record it (with how many codes remain) so a run of
      # recovery-code use, or a user running low, is visible on the audit trail.
      Audit.emit_best_effort(%{
        category: "auth",
        action: "recovery_code_used",
        subject: id,
        actor_type: "user",
        actor_id: id,
        metadata: %{"remaining" => length(remaining)}
      })

      {:ok, %{user | recovery_codes_hashed: remaining}}
    else
      :error
    end
  end

  # ── Step-up MFA ──────────────────────────────────────────────────────────────

  @doc """
  True when `user` has ANY MFA factor armed (TOTP or a passkey) — i.e. sensitive
  actions on their sessions should require a recent step-up. Opt-in: a user who
  never enrolled a factor is not gated, so there is no added friction for the
  common case. Factor-agnostic so a passkey-only user is protected too.
  """
  @spec mfa_enrolled?(User.t()) :: boolean()
  def mfa_enrolled?(%User{totp_enabled: true}), do: true
  def mfa_enrolled?(%User{} = user), do: Barkpark.Accounts.Webauthn.has_passkey?(user)
  def mfa_enrolled?(_), do: false

  @doc """
  Present an MFA factor for a step-up challenge: a live TOTP `code` (consumed,
  replay-safe) or a one-time recovery code. Returns `{:ok, user, factor}` with
  `factor` in `:totp | :recovery`, or `:error` when neither matches.
  """
  @spec verify_step_up(User.t(), String.t()) ::
          {:ok, User.t(), :totp | :recovery} | :error
  def verify_step_up(%User{} = user, code) when is_binary(code) do
    case verify_totp(user, code) do
      {:ok, user} ->
        {:ok, user, :totp}

      :error ->
        case consume_recovery_code(user, code) do
          {:ok, user} -> {:ok, user, :recovery}
          :error -> :error
        end
    end
  end

  def verify_step_up(_, _), do: :error

  @doc """
  Stamp `mfa_verified_at = now` on a session after a successful step-up, marking
  it fresh for the step-up window. Returns the updated `%UserSession{}`.
  """
  @spec stamp_session_mfa(UserSession.t()) :: {:ok, UserSession.t()} | {:error, term()}
  def stamp_session_mfa(%UserSession{} = session) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    session
    |> UserSession.changeset(%{mfa_verified_at: now})
    |> Repo.update()
  end

  defp generate_recovery_codes do
    codes =
      for _ <- 1..@recovery_code_count do
        :crypto.strong_rand_bytes(6) |> Base.encode32(case: :lower, padding: false)
      end

    {codes, Enum.map(codes, &hash_recovery_code/1)}
  end

  defp hash_recovery_code(code),
    do: :crypto.hash(:sha256, code) |> Base.encode16(case: :lower)

  defp generate_token,
    do: :crypto.strong_rand_bytes(@rand_bytes) |> Base.url_encode64(padding: false)
end
