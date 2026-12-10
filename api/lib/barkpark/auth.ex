defmodule Barkpark.Auth do
  @moduledoc "Context for API token authentication."

  import Ecto.Query
  alias Barkpark.Accounts.User
  alias Barkpark.Audit
  alias Barkpark.Repo
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Auth.LoginTicket
  alias Barkpark.Auth.SeatTokens
  alias Barkpark.Auth.TokenExpiry
  alias Barkpark.Auth.TokenSession
  alias Barkpark.Sharing
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  # Ruling #16 rework half (task-57f23825b18ab55d) — default validity of a
  # browser token-session row, in days. Mirrors `Accounts.UserSession`'s own
  # 30-day default; the underlying api_token's own `expires_at`/`revoked_at`
  # are re-checked on every `verify_token_session/1` call regardless, so this
  # is a ceiling on an otherwise-forgotten row, not the only revocation path.
  @token_session_default_validity_days 30

  # dwb-7 login-ticket TTL: 60s. A one-time handoff URL is used immediately
  # (control plane mints it, browser opens it), so the window is deliberately
  # tiny — single-use + short TTL are the two mitigations for consuming on GET.
  @login_ticket_ttl_seconds 60

  # Upper bound on rows one `sweep_login_tickets_batch/1` statement removes, so
  # a cold first pass over a never-swept table is not one giant transaction.
  @default_sweep_batch_limit 5_000

  # P5 share-edit token TTL policy (owner decision 2026-06-09): default 7 days,
  # hard cap 1 year. Write access is higher-risk than the anonymous read share,
  # so an edit token always expires. The cap is `Barkpark.Auth.TokenExpiry`'s
  # share max (365 days); above it a ttl is REFUSED, no longer clamped
  # (task-a0f8cfd7f4800236).
  @share_token_default_ttl 7 * 24 * 3600

  # The ONLY surfaces an edit token may cover. Papers-edit is out of scope (it
  # rides the Bulldocs shared-secret ingest API, a different auth model).
  @editable_surfaces ~w(docs media)

  def verify_token(raw_token) do
    hash = ApiToken.hash_token(raw_token)
    now = DateTime.utc_now()

    # Revocation + expiry are enforced in the WHERE clause, not post-filter:
    # a revoked or expired token must look identical to a missing one
    # (`{:error, :unauthorized}`), with no opportunity to leak its existence.
    #
    # `kind == "api"` is the fail-closed ticket-key boundary (Barkpark Tickets,
    # charter Decision 1): a low-trust `kind == "ticket"` key is filtered out
    # HERE, at the single choke point, so EVERY consumer of verify_token/1 —
    # RequireToken, OptionalToken, RequireBearerOrSessionToken, the login-ticket
    # mint, session auth, share-edit resolution — rejects a ticket key with zero
    # further edits. Revocation-style (WHERE, not post-filter) so a ticket key is
    # indistinguishable from a missing token. `Tickets.Keys.verify/1`
    # (kind == "ticket") is the ONLY resolver that accepts one.
    SeatTokens.live_api_tokens(now)
    |> where([t], t.token_hash == ^hash)
    |> Repo.one()
    |> case do
      nil -> {:error, :unauthorized}
      token -> {:ok, token}
    end
  end

  @doc """
  Recheck an already-verified token by row id with the `verify_token/1`
  liveness rules for a long-lived connection.

  A socket cannot rely on the revocation teardown broadcast alone: bulk
  revokers (`Barkpark.Scim` deprovision, `Repo.update_all` paths) set
  `revoked_at` without one, and natural expiry has no event at all. Callers
  recheck each frame.
  """
  @spec token_live?(term()) :: boolean()
  def token_live?(%ApiToken{id: id}) when is_binary(id) do
    case Repo.uuid_or_nil(id) do
      nil ->
        false

      uuid ->
        DateTime.utc_now()
        |> SeatTokens.live_api_tokens()
        |> where([t], t.id == ^uuid)
        |> Repo.exists?()
    end
  end

  def token_live?(_token), do: false

  @doc """
  Resolve a raw bearer to its `ApiToken` id, or nil.

  The IDENTITY half of `verify_token/1` — same WHERE clause, same fail-closed
  `kind == "api"` boundary, no `%ApiToken{}` handed to the caller. Exists for
  `BarkparkWeb.Plugs.RateLimit`, which needs a stable per-credential key and
  nothing else, and which registers this alongside `Scim.resolve_token_id/1`
  as one entry in its resolver list.
  """
  @spec verify_token_id(binary()) :: binary() | nil
  def verify_token_id(raw_token) when is_binary(raw_token) do
    case verify_token(raw_token) do
      {:ok, %ApiToken{id: id}} -> id
      _ -> nil
    end
  end

  def verify_token_id(_), do: nil

  @doc """
  Resolve a raw bearer to `{id, owner_user_id}`, or nil.

  Sibling of `verify_token_id/1` above — same WHERE clause, same fail-closed
  `kind == "api"` boundary, same `verify_token/1` call, just one more field off
  the struct `Repo.one()` already loaded. No second query.

  For `BarkparkWeb.Plugs.RateLimit` (task-2c31de0cf6597d32): a token that
  `owner_user_id` names as ONE human's — a personal PAT, or an app token
  minted via `POST /v1/auth/app-tokens` (`AppTokenController.mint/2` sets
  `owner_user_id: user.id` on every mint, one per editor email) — gets its own
  write budget instead of sharing the flat per-token default with every other
  caller of a shared/service credential.
  """
  @spec verify_token_principal(binary()) :: {binary(), binary() | nil} | nil
  def verify_token_principal(raw_token) when is_binary(raw_token) do
    case verify_token(raw_token) do
      {:ok, %ApiToken{id: id, owner_user_id: owner_user_id}} -> {id, owner_user_id}
      _ -> nil
    end
  end

  def verify_token_principal(_), do: nil

  # ── dwb-7: single-use login handoff tickets ─────────────────────────────

  @doc """
  Mint a single-use, 60s login ticket bound to `raw_api_token` (dwb-7).

  The caller must prove possession of a LIVE api_token — this re-verifies it
  (`verify_token/1`), so a revoked/expired token cannot mint. The opaque ticket
  is stored only as its SHA-256 hash; the raw api_token is held encrypted at
  rest (`Barkpark.EncryptedBinary`) so `consume_login_ticket/1` can later drop
  the RAW token into the session (what LiveAuth verifies). Returns
  `{:ok, raw_ticket}` — the raw ticket is returned ONCE and never recoverable —
  or `{:error, :unauthorized}` for a bad/expired/revoked token.

  Never log the returned ticket or the api_token; never place the api_token in a
  URL. Only the ticket travels in the handoff URL.

  A USER-shaped ticket (cloud-identity-studio-handoff) carries `opts[:user_email]`
  — consuming it JIT-provisions that account and mints a `user_session` (the
  Barkpark Cloud "same account on your instance" handoff). Because consuming
  grants a Default-workspace OWNER, minting one requires the bearer to hold the
  `admin` permission (the control plane's stored per-instance admin token) —
  a read-only token minting a user ticket would be privilege escalation.

  An EXCHANGE ticket (`purpose: "exchange"`, "Sign in with Barkpark Cloud" for an
  external Studio) is a user-shaped ticket that only
  `consume_exchange_ticket/3` accepts — never `GET /login/ticket/:t`. It must
  carry `audience` (the Studio origin) and `code_challenge` (PKCE S256); a
  malformed one is `{:error, :invalid_exchange}`, and an unknown `purpose` is
  refused the same way rather than minted as a browser ticket.
  """
  @spec mint_login_ticket(binary(), keyword()) ::
          {:ok, binary()} | {:error, :unauthorized | :invalid_exchange}
  def mint_login_ticket(raw_api_token, opts \\ [])

  def mint_login_ticket(raw_api_token, opts) when is_binary(raw_api_token) do
    user_email = presence(opts[:user_email])
    user_role = ticket_role(presence(opts[:user_role]))
    purpose = presence(opts[:purpose])

    case verify_token(raw_api_token) do
      {:ok, token} ->
        cond do
          user_email != nil and not has_permission?(token, "admin") ->
            {:error, :unauthorized}

          purpose == "exchange" and user_email == nil ->
            {:error, :invalid_exchange}

          purpose not in [nil, "browser", "exchange"] ->
            {:error, :invalid_exchange}

          true ->
            insert_login_ticket(raw_api_token, user_email, user_role, purpose, opts)
        end

      {:error, :unauthorized} ->
        {:error, :unauthorized}
    end
  end

  def mint_login_ticket(_, _), do: {:error, :unauthorized}

  defp insert_login_ticket(raw_api_token, user_email, user_role, purpose, opts) do
    exchange? = purpose == "exchange"
    raw_ticket = "bplt_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    now = DateTime.utc_now()

    attrs = %{
      ticket_hash: hash_ticket(raw_ticket),
      api_token: raw_api_token,
      user_email: user_email,
      user_role: user_email && user_role,
      purpose: if(exchange?, do: "exchange"),
      audience: if(exchange?, do: presence(opts[:audience])),
      code_challenge: if(exchange?, do: presence(opts[:code_challenge])),
      expires_at: DateTime.add(now, @login_ticket_ttl_seconds)
    }

    case %LoginTicket{} |> LoginTicket.changeset(attrs) |> Repo.insert() do
      {:ok, _ticket} -> {:ok, raw_ticket}
      {:error, _changeset} when exchange? -> {:error, :invalid_exchange}
      {:error, _changeset} -> {:error, :unauthorized}
    end
  end

  # Owner ruling #26: the role a user-shaped ticket seats its consumer at. A
  # recognised Cloud team role passes through; any other PRESENT value is read
  # as the least privilege ("member") — fail closed, never an owner by typo.
  # ABSENT stays nil: the pre-ruling shape an older control plane mints.
  defp ticket_role(nil), do: nil
  defp ticket_role(role) when role in ["owner", "admin", "member"], do: role
  defp ticket_role(_other), do: "member"

  defp presence(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp presence(_), do: nil

  @doc """
  Atomically consume a login ticket, returning the bound RAW api_token (dwb-7).

  THE CONSUME IS THE RETENTION BOUNDARY. The winning statement DELETES the row
  rather than stamping `used_at` on it, so the moment a consume wins, the bound
  bearer is gone from `login_tickets` for every reader — a `Repo.one/1` load, a
  dump, a replica, a backup. `Barkpark.Auth.LoginTicketSweeper` used to be that
  boundary for spent rows and it cannot be: a sweeper is a cadence, and any
  cadence leaves a window in which a consumed, finished handoff still holds a
  live re-entry credential. #16543 measured that window's contents by run
  (`Barkpark.Auth.LoginTicketSweeperTest`, "the retention question"): the
  recovered bearer returned **201** from `POST /v1/auth/login-tickets` where a
  garbage bearer returns 401. Deleting at consume takes that window to zero for
  the spent arm. The sweeper keeps the EXPIRED-BUT-UNUSED arm, which has no
  consume event to hook; its residue is stated in that module's doc.

  Single-use is enforced by a race-safe `DELETE ... WHERE used_at IS NULL AND
  not-expired` whose `select:` RETURNING hands the winner the row it removed:
  under Postgres READ COMMITTED two concurrent consumes serialize on the row
  lock, and after the winner commits the loser's re-check finds the row gone,
  so EXACTLY ONE wins (count == 1) and a loser never sees the bearer. The
  `is_nil(t.used_at)` clause is retained deliberately — rows spent by the
  pre-#16555 stamping consume still exist in a deployed database and must stay
  unconsumable until the sweeper takes them.

  An unknown, already-used, or expired ticket all return the SAME
  `{:error, :invalid}` — no oracle distinguishes the failure kinds, and
  deleting the row collapses no distinction that was ever exposed.
  """
  @spec consume_login_ticket(binary()) ::
          {:ok, binary() | {:user, binary(), binary(), binary() | nil}} | {:error, :invalid}
  def consume_login_ticket(raw_ticket) when is_binary(raw_ticket) do
    hash = hash_ticket(raw_ticket)
    now = DateTime.utc_now()

    # `select:` (NOT the `:returning` opt — the *_all callbacks silently ignore
    # it and yield `{count, nil}`) both returns the winner's payload and routes
    # it through the schema type, so the EncryptedBinary ciphertext comes back
    # DECRYPTED as the raw api_token. DELETE ... RETURNING hands back the row
    # as it was, which is why the bearer can be delivered by the same statement
    # that destroys it — an `UPDATE ... SET api_token = NULL` could not:
    # Postgres RETURNING on an UPDATE yields the NEW values, so the winner
    # would get `nil` back.
    query =
      from t in LoginTicket,
        where:
          t.ticket_hash == ^hash and is_nil(t.used_at) and t.expires_at > ^now and
            is_nil(t.purpose),
        select: {t.api_token, t.user_email, t.user_role}

    case Repo.delete_all(query) do
      # user-shaped (cloud-identity handoff): the consumer mints a
      # user_session for this email instead of dropping the token in. The
      # fourth element is the carried Cloud team role (nil = pre-ruling #26).
      {1, [{raw_api_token, user_email, user_role}]} when is_binary(user_email) ->
        {:ok, {:user, user_email, raw_api_token, user_role}}

      {1, [{raw_api_token, nil, _role}]} ->
        {:ok, raw_api_token}

      _ ->
        {:error, :invalid}
    end
  end

  def consume_login_ticket(_), do: {:error, :invalid}

  @doc """
  Atomically consume an EXCHANGE ticket ("Sign in with Barkpark Cloud" for an
  external Studio) — the server-to-server twin of `consume_login_ticket/1`.

  Same single-use DELETE ... RETURNING claim, restricted to
  `purpose = 'exchange'`, so a browser ticket is never exchangeable and (the
  other half, in `consume_login_ticket/1`) an exchange ticket never opens a
  browser session. The bindings are checked AFTER the claim: a ticket presented
  with the wrong `audience` or a `code_verifier` that does not answer its S256
  challenge is BURNED, not left for a second guess. Every failure kind is the
  same `{:error, :invalid}`.

  Returns `{:ok, {user_email, user_role}}`.
  """
  @spec consume_exchange_ticket(term(), term(), term()) ::
          {:ok, {binary(), binary() | nil}} | {:error, :invalid}
  def consume_exchange_ticket(raw_ticket, audience, code_verifier)
      when is_binary(raw_ticket) and is_binary(audience) and is_binary(code_verifier) do
    hash = hash_ticket(raw_ticket)
    now = DateTime.utc_now()

    query =
      from t in LoginTicket,
        where:
          t.ticket_hash == ^hash and is_nil(t.used_at) and t.expires_at > ^now and
            t.purpose == "exchange",
        select: {t.user_email, t.user_role, t.audience, t.code_challenge}

    case Repo.delete_all(query) do
      {1, [{email, role, bound_audience, challenge}]}
      when is_binary(email) and is_binary(bound_audience) and is_binary(challenge) ->
        if Plug.Crypto.secure_compare(bound_audience, audience) and
             Plug.Crypto.secure_compare(challenge, pkce_s256(code_verifier)) do
          {:ok, {email, role}}
        else
          {:error, :invalid}
        end

      _ ->
        {:error, :invalid}
    end
  end

  def consume_exchange_ticket(_, _, _), do: {:error, :invalid}

  @doc """
  Mint an SSO ticket: the instance's own OIDC callback hands a Studio the login
  session it just minted for `email` (task-8bdf1b15305af840). The ticket binds
  that session bearer, the Studio origin (`audience`) and the Studio server's
  PKCE S256 `code_challenge`, and lives 60 s like every login ticket.

  `purpose: "sso"` keeps it out of both other doors: the browser consume takes
  only purpose-less tickets and `consume_exchange_ticket/3` only "exchange", so
  an SSO ticket never reaches the Cloud handoff's seating.
  """
  @spec mint_sso_ticket(binary(), binary(), binary(), binary()) ::
          {:ok, binary()} | {:error, :invalid_exchange}
  def mint_sso_ticket(session_token, email, audience, code_challenge) do
    raw_ticket = "bplt_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    %LoginTicket{}
    |> LoginTicket.changeset(%{
      ticket_hash: hash_ticket(raw_ticket),
      api_token: session_token,
      user_email: email,
      purpose: "sso",
      audience: audience,
      code_challenge: code_challenge,
      expires_at: DateTime.add(DateTime.utc_now(), @login_ticket_ttl_seconds)
    })
    |> Repo.insert()
    |> case do
      {:ok, _ticket} -> {:ok, raw_ticket}
      {:error, _changeset} -> {:error, :invalid_exchange}
    end
  end

  @doc """
  Consume an SSO ticket (`mint_sso_ticket/4`) for its login session. The same
  single-use claim as `consume_exchange_ticket/3`, restricted to
  `purpose = 'sso'`. A wrong `audience` or `code_verifier` burns the ticket
  AND revokes the session it carried, so a refused exchange leaves no live
  session behind. Every failure is `{:error, :invalid}`.
  """
  @spec consume_sso_ticket(term(), term(), term()) ::
          {:ok, {binary(), binary()}} | {:error, :invalid}
  def consume_sso_ticket(raw_ticket, audience, code_verifier)
      when is_binary(raw_ticket) and is_binary(audience) and is_binary(code_verifier) do
    hash = hash_ticket(raw_ticket)
    now = DateTime.utc_now()

    query =
      from t in LoginTicket,
        where:
          t.ticket_hash == ^hash and is_nil(t.used_at) and t.expires_at > ^now and
            t.purpose == "sso",
        select: {t.api_token, t.user_email, t.audience, t.code_challenge}

    case Repo.delete_all(query) do
      {1, [{session, email, bound_audience, challenge}]} ->
        if Plug.Crypto.secure_compare(bound_audience, audience) and
             Plug.Crypto.secure_compare(challenge, pkce_s256(code_verifier)) do
          {:ok, {session, email}}
        else
          Barkpark.Accounts.revoke_user_session_token(session)
          {:error, :invalid}
        end

      _ ->
        {:error, :invalid}
    end
  end

  def consume_sso_ticket(_, _, _), do: {:error, :invalid}

  defp pkce_s256(verifier),
    do: Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)

  @doc """
  Delete expired or spent login tickets. Returns the count removed.

  A SPENT OR EXPIRED ROW STILL HOLDS A LIVE CREDENTIAL. An earlier version of
  this docstring argued the opposite — that a dead row "carries no live secret
  (its api_token is only reachable by a WINNING consume, which never happens
  again), so retention is a hygiene concern, not a security one". That was a
  claim about the CONSUME PATH, and it was wrong about the row. Measured, not
  reasoned (`Barkpark.Auth.LoginTicketSweeperTest`, "the retention question"):

    * `api_token` is a `Barkpark.EncryptedBinary` field, so a plain
      `Repo.one/1` load DECRYPTS the column — the consume path is not the only
      reader. The bytes at rest are ciphertext (verified), but every reader
      holding the Cloak key gets the plaintext bearer back: a dump, a replica,
      a backup, any code with `Repo`.
    * Presenting that recovered bearer to `POST /v1/auth/login-tickets` (a
      route that returns 401 for a garbage bearer and for no bearer) returns
      **201** — from a SPENT row and from an EXPIRED-BUT-UNUSED row alike. It
      does not merely authenticate; it mints a fresh handoff ticket.
    * Consuming a ticket does not revoke the bound token. It cannot: the bound
      token is the operator's real long-lived api_token, which is the entire
      point of the handoff.
    * The expired-but-unused arm is in this sweep's predicate
      (`expires_at <= now` with `used_at` still nil) and was never consumed at
      all, so a reachability-through-consume argument never even reaches it.

  So retention here is a SECURITY concern: every un-swept row is a re-entry
  credential retained forever against a documented 60-second life. That is why
  `Barkpark.Auth.LoginTicketSweeper` runs this every minute.

  WHAT THIS SWEEP IS STILL FOR (task-62e7b342b85e88fe): the SPENT arm is no
  longer the sweep's to hold. `consume_login_ticket/1` DELETES the row it wins,
  so a consume produces no spent row at all and the cadence is not the
  retention floor for one. Two things keep `used_at IS NOT NULL` in this
  predicate: rows spent by the pre-#16555 stamping consume, which exist in any
  already-deployed database, and defence in depth if a future consume path
  reintroduces a stamp. The arm this sweep genuinely owns is
  EXPIRED-BUT-UNUSED — a ticket nobody ever consumed has no consume event to
  hook — and its accepted residue is stated in `Barkpark.Auth.LoginTicketSweeper`.

  Unbounded: deletes the whole eligible backlog in one statement. Production
  drives `sweep_login_tickets_batch/1` instead; this form is kept for tests and
  for a deliberate one-shot purge.
  """
  @spec sweep_login_tickets() :: non_neg_integer()
  def sweep_login_tickets do
    now = DateTime.utc_now()

    {count, _} =
      LoginTicket
      |> where([t], not is_nil(t.used_at) or t.expires_at <= ^now)
      |> Repo.delete_all()

    count
  end

  @doc """
  ONE BOUNDED PASS of `sweep_login_tickets/0` — deletes at most
  `:login_ticket, :sweep_batch_limit` rows (default #{@default_sweep_batch_limit}),
  OLDEST first, and returns how many it removed.

  `sweep_login_tickets/0` is a single unbounded DELETE. That is fine for a
  table swept regularly; it is not fine for the first pass over a table that
  has never been swept at all, which is exactly the state `login_tickets` was
  in (`Barkpark.Auth.LoginTicketSweeper` explains why). The subquery picks the
  oldest `limit` eligible ids and the outer DELETE removes just those, so one
  statement is bounded no matter how deep the backlog is. Returning 0 means
  "nothing eligible left" and is the loop's terminator.

  Same predicate as the unbounded form — `used_at IS NOT NULL OR expires_at <=
  now` — so the two are never eligible for different rows. "Oldest" is
  `expires_at ASC`, the column the create migration indexed.
  """
  @spec sweep_login_tickets_batch(DateTime.t()) :: non_neg_integer()
  def sweep_login_tickets_batch(now \\ DateTime.utc_now()) do
    victims =
      from t in LoginTicket,
        where: not is_nil(t.used_at) or t.expires_at <= ^now,
        order_by: [asc: t.expires_at],
        limit: ^sweep_batch_limit(),
        select: t.id

    {count, _} =
      from(t in LoginTicket, where: t.id in subquery(victims))
      |> Repo.delete_all()

    count
  end

  defp sweep_batch_limit do
    Application.get_env(:barkpark, :login_ticket, [])
    |> Keyword.get(:sweep_batch_limit, @default_sweep_batch_limit)
  end

  @doc false
  @spec hash_ticket(binary()) :: binary()
  def hash_ticket(raw_ticket) do
    :crypto.hash(:sha256, raw_ticket) |> Base.encode16(case: :lower)
  end

  @doc "The login-ticket TTL in seconds (the mint response's `expires_in`)."
  @spec login_ticket_ttl_seconds() :: pos_integer()
  def login_ticket_ttl_seconds, do: @login_ticket_ttl_seconds

  @doc """
  Revoke an API token — sets `revoked_at` to now so `verify_token/1` rejects
  it without a DB delete. Accepts an `ApiToken` struct or a token id. Idempotent
  on an already-revoked token (re-stamps `revoked_at`).

  `actor` is the principal that asked for the revoke (an `%ApiToken{}` or a
  `%User{}`); the `token_revoked` audit row names it. `nil` records
  `actor_type: "system"`, which is right for sweeps and retire jobs.

  `context` is for a caller that revokes as part of a bigger act:
  `:workspace_id` and `:metadata` join the audit row, and
  `after_commit: true` skips the socket teardown so the caller sends it with
  `broadcast_socket_teardown/1` once its transaction commits.
  """
  @spec revoke_token(ApiToken.t() | binary(), ApiToken.t() | User.t() | nil, map()) ::
          {:ok, ApiToken.t()} | {:error, :not_found | Ecto.Changeset.t()}
  def revoke_token(token, actor \\ nil, context \\ %{})

  def revoke_token(%ApiToken{} = token, actor, context) do
    token
    |> Ecto.Changeset.change(revoked_at: DateTime.utc_now() |> DateTime.truncate(:second))
    |> Repo.update()
    |> case do
      {:ok, revoked} = ok ->
        # A revoke is a standing-credential lifecycle event — audit it. `subject`
        # is the token id; `owner_user_id` distinguishes a user PAT from a
        # machine/share token for the audit reader.
        Audit.emit(
          actor
          |> audit_actor()
          |> Map.merge(Map.take(context, [:workspace_id]))
          |> Map.merge(%{
            category: "token",
            action: "token_revoked",
            subject: revoked.id,
            metadata:
              Map.merge(Map.get(context, :metadata, %{}), %{
                "owner_user_id" => revoked.owner_user_id,
                "share_scope" => revoked.share_scope
              })
          })
        )

        unless Map.get(context, :after_commit), do: broadcast_socket_teardown(revoked)

        ok

      err ->
        err
    end
  end

  def revoke_token(token_id, actor, context) when is_binary(token_id) do
    # Guard the UUID cast: the id column is :binary_id, so a non-UUID token_id
    # (e.g. from `DELETE /v1/shares/tokens/garbage`) would raise
    # Ecto.Query.CastError → an opaque 400 (phoenix_ecto maps that struct to 400;
    # it is NOT Ecto.CastError). A malformed id can't identify any row, so it's a
    # clean not_found.
    case Repo.uuid_or_nil(token_id) do
      nil ->
        {:error, :not_found}

      uuid ->
        case Repo.get(ApiToken, uuid) do
          nil -> {:error, :not_found}
          token -> revoke_token(token, actor, context)
        end
    end
  end

  # The audit actor fields for a token lifecycle row. A token or a user names
  # itself; no actor is the instance acting on its own (a sweep or a job).
  defp audit_actor(%ApiToken{id: id}), do: %{actor_type: "api_token", actor_id: id}
  defp audit_actor(%User{id: id}), do: %{actor_type: "user", actor_id: id}
  defp audit_actor(_), do: %{actor_type: "system"}

  # Revocation has to reach ALREADY-OPEN sockets, not just the next HTTP
  # request. `verify_token/1`'s WHERE clause is re-run per request, so the HTTP
  # door closes on its own; `BarkparkWeb.UserSocket.connect/3` runs it EXACTLY
  # ONCE and then never again, so a revoked credential kept answering search
  # frames and streaming live document pushes for as long as the holder stayed
  # connected. `UserSocket.id/1` now returns a token-derived topic — the handle
  # Phoenix's own disconnect mechanism needs — and this is the broadcast
  # against it, so teardown is caused by the revoke itself with no action
  # required from the client.
  #
  # WHO STAMPS `api_tokens.revoked_at` (the full census on main, derived with
  # `git grep -n "revoked_at" -- 'api/lib/**'` and filtered to the api_tokens
  # table — other tables' `revoked_at` columns, e.g. user_sessions, grants,
  # share_links, are NOT this hook's business):
  #
  #   * `revoke_token/1` (right above) — the audited primitive.
  #   * `revoke_app_tokens_for_email/2` and `revoke_app_token_by_id/2` — funnel
  #     through `revoke_token/1`, so they audit and tear down sockets.
  #   * `revoke_share_tokens/3` (this module, share-token section) — funnels too,
  #     as of this change; it WAS a bare `update_all` that skipped both effects.
  #   * `Barkpark.Plugins.Tickets.Keys.revoke/2` — ticket keys ARE api_tokens
  #     rows (kind-fenced), stamped via that module's own `stamp/3`. Does NOT
  #     funnel: no `token_revoked` audit row, no teardown broadcast.
  #   * `Barkpark.Scim.revoke_owner_tokens/2` — bulk `update_all` over a
  #     deprovisioned user's owner-bound PATs. Does NOT funnel either, but it
  #     emits its OWN `token/user_tokens_revoked` audit event; the teardown
  #     broadcast is still missed.
  #
  # So this hook covers every revoke in THIS module, not every revoke in the
  # tree. The last two live in other lanes' files — do not silently widen this
  # claim back to "every revoke" without re-running that grep.
  #
  # BEST-EFFORT ON PURPOSE: a pubsub or endpoint hiccup must never make a
  # revoke fail. The DB row is the source of truth for every other consumer,
  # and a revoke that rolled back because a socket could not be notified would
  # be strictly worse than one whose notification was missed.
  #
  # Public so a caller that revokes inside a transaction
  # (`Barkpark.Accounts.Privacy.erase_subject/1`) can re-send the teardown
  # after commit, when the revoke is visible to a reconnecting socket.
  @doc false
  @spec broadcast_socket_teardown(ApiToken.t()) :: :ok
  def broadcast_socket_teardown(%ApiToken{id: id}) when is_binary(id) do
    BarkparkWeb.Endpoint.broadcast(BarkparkWeb.UserSocket.disconnect_topic(id), "disconnect", %{})
    :ok
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end

  def broadcast_socket_teardown(_token), do: :ok

  # ── Browser token sessions (ruling #16 rework half, task-57f23825b18ab55d) ─
  #
  # A token sign-in used to store the RAW api_token in the Phoenix session, so
  # logging out cleared the cookie but left the token itself (and any copy of
  # the cookie made beforehand) valid until the token was separately revoked.
  # This mints a server-side row instead — the cookie carries only its opaque
  # session id — so logout can actually kill it. See `TokenSession`'s
  # moduledoc and the creating migration for why logout DELETES the row
  # rather than only flagging `revoked_at`.

  @doc """
  Mint a browser token-session for `api_token`, binding `raw_token` (the
  bearer the caller just verified). Returns the opaque session id the
  caller uses as the browser session credential.
  """
  @spec create_token_session(binary(), ApiToken.t()) ::
          {:ok, binary()} | {:error, Ecto.Changeset.t()}
  def create_token_session(raw_token, %ApiToken{} = api_token) when is_binary(raw_token) do
    plaintext = "bpts_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)
    expires = DateTime.add(now, @token_session_default_validity_days * 24 * 3600, :second)

    %TokenSession{}
    |> TokenSession.changeset(%{
      api_token_id: api_token.id,
      session_hash: TokenSession.hash_token(plaintext),
      raw_token: raw_token,
      expires_at: expires,
      last_used_at: now
    })
    |> Repo.insert()
    |> case do
      {:ok, _} -> {:ok, plaintext}
      {:error, cs} -> {:error, cs}
    end
  end

  @doc """
  Resolve a browser token-session's opaque session id to its live
  `%ApiToken{}` and the raw bearer it was minted with. Returns `:error` for
  an unknown, revoked, or expired session row, OR one whose underlying
  api_token is itself no longer live.

  THE UNDERLYING TOKEN'S LIVENESS IS RE-CHECKED BY CALLING `verify_token/1`
  ON THE DECRYPTED RAW BEARER — not by re-reading the preloaded `ApiToken`
  struct's fields against a second, hand-written copy of `verify_token/1`'s
  WHERE clause. Two copies of "is this api_token still live" (kind == "api",
  not revoked, not expired) can drift: a future change to `verify_token/1`'s
  checks (a new revocation signal, a new kind) would silently NOT apply to a
  session-cookie-minted caller unless this function's own copy were updated
  in lockstep, and nothing would catch the gap. Calling `verify_token/1`
  itself makes that impossible by construction — there is exactly one place
  that decides whether an api_token is live, and both the legacy raw-cookie
  arm of `resolve_session_credential/2` and this one route through it
  (pinned in `CapsAuthorizationParityTest`, both hops).
  """
  @spec verify_token_session(binary()) :: {:ok, ApiToken.t(), binary()} | :error
  def verify_token_session(plaintext) when is_binary(plaintext) do
    hash = TokenSession.hash_token(plaintext)
    now = DateTime.utc_now()

    query =
      from s in TokenSession,
        where: s.session_hash == ^hash and is_nil(s.revoked_at),
        where: is_nil(s.expires_at) or s.expires_at > ^now

    case Repo.one(query) do
      %TokenSession{raw_token: raw, last_used_at: prev} ->
        case verify_token(raw) do
          {:ok, token} ->
            maybe_touch_token_session_last_used(hash, prev, now)
            {:ok, token, raw}

          {:error, :unauthorized} ->
            :error
        end

      nil ->
        :error
    end
  end

  def verify_token_session(_), do: :error

  @token_session_last_used_throttle_seconds 60

  defp maybe_touch_token_session_last_used(hash, prev, now) do
    stale? =
      is_nil(prev) or
        DateTime.diff(now, prev, :second) > @token_session_last_used_throttle_seconds

    if stale? do
      stamped = DateTime.truncate(now, :microsecond)

      from(s in TokenSession, where: s.session_hash == ^hash)
      |> Repo.update_all(set: [last_used_at: stamped])

      :ok
    else
      :ok
    end
  end

  @doc """
  Delete a browser token-session by its opaque session id (idempotent).
  Called at logout — a DELETE, not a `revoked_at` flag: the row holds an
  encrypted-at-rest raw bearer, so leaving it readable (even flagged) keeps a
  live credential retained, the same lesson `Barkpark.Auth.LoginTicket`'s
  moduledoc already states. Returns `{:ok, n}`, the number of rows actually
  removed (0 for an unknown/already-gone session id — not an error).
  """
  @spec revoke_token_session(binary()) :: {:ok, non_neg_integer()}
  def revoke_token_session(plaintext) when is_binary(plaintext) do
    hash = TokenSession.hash_token(plaintext)

    {:ok,
     TokenSession.delete_and_disconnect(from s in TokenSession, where: s.session_hash == ^hash)}
  end

  def revoke_token_session(_), do: {:ok, 0}

  @doc """
  Delete `token_sessions` rows that are expired (`expires_at <= now`) or
  flagged revoked (`revoked_at` not nil — the idempotent kill-switch flag
  `revoke_token_session/1` does not itself rely on, since logout DELETES;
  this is the backstop for any OTHER path that flags rather than deletes).
  Single unbounded `DELETE`; see `sweep_token_sessions_batch/1` for the
  bounded form `Barkpark.Auth.TokenSessionSweeper` actually drives.

  A live row holds a Cloak-encrypted raw bearer — the same retention
  concern `LoginTicketSweeper`'s moduledoc documents for `login_tickets` —
  so an expired-but-unswept row is a live, decryptable credential retained
  past its stated life, not a hygiene-only concern.
  """
  @spec sweep_token_sessions(DateTime.t()) :: {:ok, non_neg_integer()}
  def sweep_token_sessions(now \\ DateTime.utc_now()) do
    expired = from s in TokenSession, where: s.expires_at <= ^now or not is_nil(s.revoked_at)
    {:ok, TokenSession.delete_and_disconnect(expired)}
  end

  @doc """
  ONE BOUNDED PASS of `sweep_token_sessions/1` — deletes at most
  `:token_session, :sweep_batch_limit` (default 5_000) rows, OLDEST
  `expires_at` first, and returns how many it removed. Mirrors
  `Barkpark.PreviewToken.sweep_batch/1`'s shape exactly: the subquery picks
  the oldest eligible ids and the outer DELETE removes just those, so one
  statement is bounded no matter how deep the backlog is. Returning 0 means
  "nothing left eligible" and is the sweeper's loop terminator.
  """
  @spec sweep_token_sessions_batch(DateTime.t()) :: non_neg_integer()
  def sweep_token_sessions_batch(now \\ DateTime.utc_now()) do
    victims =
      from(s in TokenSession,
        where: s.expires_at <= ^now or not is_nil(s.revoked_at),
        order_by: [asc: s.expires_at],
        limit: ^token_session_sweep_batch_limit(),
        select: s.id
      )

    TokenSession.delete_and_disconnect(from s in TokenSession, where: s.id in subquery(victims))
  end

  @default_token_session_sweep_batch_limit 5_000

  defp token_session_sweep_batch_limit do
    Application.get_env(:barkpark, :token_session, [])
    |> Keyword.get(:sweep_batch_limit, @default_token_session_sweep_batch_limit)
  end

  @doc """
  True when EITHER the new session-id key or the legacy raw-token key holds a
  non-blank string — independent of whether either actually verifies. Lets a
  caller distinguish "no explicit browser credential was presented" (where a
  configured dev-browser fallback may still apply) from "a credential was
  presented but is dead" (where it must not silently fall through to the dev
  fallback — that would reopen the provenance hole `LiveAuth`'s
  `:fetch_api_token` moduledoc already documents).
  """
  @spec session_credential_present?(term(), term()) :: boolean()
  def session_credential_present?(session_id, legacy_raw) do
    present?(session_id) or present?(legacy_raw)
  end

  defp present?(v), do: is_binary(v) and v != ""

  @doc """
  Resolve a browser session's api-token credential: the new revocable
  session id (`session_id`) if present and live, else the legacy raw bearer
  (`legacy_raw`) — a cookie minted before this change, tolerated for one
  release (ruling #16 rework half). Returns `{:ok, ApiToken.t(), raw ::
  binary()}` (the raw bearer, needed for `data-token=`) or `:error`.

  This is the ONE resolver every browser-session read call-site funnels
  through (`LiveAuth`, `OptionalSessionToken`, `RequireBearerOrSessionToken`,
  `PaperViewer`) — so there is exactly one place that knows the session
  cookie's two possible shapes, not N copies of a fallback chain.
  """
  @spec resolve_session_credential(term(), term()) :: {:ok, ApiToken.t(), binary()} | :error
  def resolve_session_credential(session_id, _legacy_raw)
      when is_binary(session_id) and session_id != "" do
    verify_token_session(session_id)
  end

  def resolve_session_credential(_session_id, legacy_raw)
      when is_binary(legacy_raw) and legacy_raw != "" do
    case verify_token(legacy_raw) do
      {:ok, token} -> {:ok, token, legacy_raw}
      _ -> :error
    end
  end

  def resolve_session_credential(_session_id, _legacy_raw), do: :error

  # ── Token rotation (task-e78edcc2145ed3df) ──────────────────────────────

  # Default grace window: the old secret keeps working for 24h so a deploy can
  # swap it without an outage. 0 is the compromise path (dead now). The cap
  # keeps a "rotation" from being a way to hold two live secrets indefinitely.
  @rotation_default_grace 24 * 3600
  @rotation_max_grace 7 * 24 * 3600

  # The label the Cloud provisioner gives the instance admin credential it then
  # stores encrypted as the instance's admin token (internal/cli/cloud/warmpool.go
  # `adminTokenStep`; `GET /v1/barkparks/:id/credentials` hands it back). The
  # instance cannot see Cloud's copy, so this provision-time label is the signal
  # that a token is the one Cloud holds (task-7d4d405e0ee4bcbf). An adopted box
  # whose credential was minted by hand does not carry it.
  @cloud_admin_label "barkpark cloud admin"

  @doc false
  def cloud_admin_label, do: @cloud_admin_label

  @doc """
  True when `token` is the instance admin credential Barkpark Cloud stores:
  the provision-time label `#{inspect(@cloud_admin_label)}` on a token holding
  `admin`. Rotating or revoking it leaves Cloud holding a dead secret.
  """
  @spec cloud_held_admin?(term()) :: boolean()
  def cloud_held_admin?(%ApiToken{label: @cloud_admin_label} = token),
    do: has_permission?(token, "admin")

  def cloud_held_admin?(_token), do: false

  @doc false
  def rotation_default_grace, do: @rotation_default_grace
  @doc false
  def rotation_max_grace, do: @rotation_max_grace

  @doc """
  Rotate a live api token: mint a successor carrying the SAME label, name,
  kind, permissions, dataset, workspace binding, owner, expiry and every
  workspace seat (same role), and put the old token on a grace clock.

  Returns `{:ok, {raw_successor, successor, old}}` — the raw secret exists only
  in this return value (the row stores its hash), and the old secret is never
  read, because only its hash was ever stored.

  ## The grace window IS `expires_at`

  `verify_token/1` — the one choke point every HTTP, LiveView and socket-connect
  path resolves a bearer through — already rejects `expires_at <= now` in its
  WHERE clause. So the window is set as
  `old.expires_at = min(old.expires_at, now + grace)`: the old token stops
  authenticating at the window's end with no job, no cron and no new read-path
  code. The `min` means a rotation can never EXTEND the old token's life.

  `Barkpark.Auth.RotationRetireWorker` is enqueued for the same instant and
  stamps `revoked_at` through `revoke_token/1` — the record, the
  `token_revoked` audit row, and the socket teardown. The teardown is why the
  job is not decoration: `UserSocket.connect/3` verifies once, so an open socket
  outlives an expiry but not a revoke broadcast. `grace_seconds: 0` revokes in
  this call instead (the compromise path).

  ## Authority

  The caller (the controller) has already applied revoke's gate: an owner/admin
  of the path workspace, and the token holds a seat there. Rotation hands the
  caller a SECRET, which revoke never does, so two ceilings are added here and
  a failure of either is `{:error, :forbidden}`:

    * every permission the token carries must be one the actor's own token
      carries — rotation cannot turn an admin-of-this-workspace into the holder
      of an instance-`admin` secret;
    * the actor must be `Tenancy.Auth.workspace_admin?/2` in EVERY workspace the
      token is bound to or seated in — an admin of A cannot mint a live secret
      for a credential whose reach extends into B.

  The successor inherits its permissions, scope and kind from the old token.

  `{:error, :not_rotatable}` — revoked, expired, or not an `api`-kind token.
  `{:error, :invalid_grace}` — not an integer in `0..#{@rotation_max_grace}`.

  ## A new expiry

  `expires_in_days: n` renews the successor until `now + n days`. Omit it to
  keep the old expiry. `{:error, :invalid_expiry}` means `n` was invalid.
  `{:error, {:expiry_exceeds_max, class, days}}` means it exceeded the class limit.

  ## The Cloud-held credential

  `{:error, :cloud_held_credential}` protects the admin token Barkpark Cloud
  stores. `force: true` rotates it, labels the successor
  `"#{@cloud_admin_label} (rotated)"`, and records `"forced_cloud_held"` in the
  audit event. Use `mint_delegated_token/3` to mint a second admin token.
  """
  @spec rotate_token(binary(), ApiToken.t(), keyword()) ::
          {:ok, {binary(), ApiToken.t(), ApiToken.t()}}
          | {:error, :not_found | :not_rotatable | :forbidden | :invalid_grace | term()}
  def rotate_token(token_id, %ApiToken{} = actor, opts \\ []) when is_binary(token_id) do
    grace = Keyword.get(opts, :grace_seconds, @rotation_default_grace)
    workspace_id = Keyword.get(opts, :workspace_id)
    force? = Keyword.get(opts, :force, false) == true
    expires_in_days = Keyword.get(opts, :expires_in_days)

    with :ok <- SeatTokens.authorize_rotation(actor),
         :ok <- validate_grace(grace),
         :ok <- validate_expires_in_days(expires_in_days),
         uuid when is_binary(uuid) <- Repo.uuid_or_nil(token_id) || {:error, :not_found} do
      Repo.transaction(fn ->
        lock_token_tables!()

        # Privacy holds the global/Default chain while revoking or redacting tokens.
        if token = Repo.get(ApiToken, uuid) do
          if token.owner_user_id || token.created_by || match?("app:" <> _, token.label),
            do: Audit.lock_chain!(nil)

          if token.owner_user_id,
            do: Barkpark.Accounts.lock_user_for_reference(token.owner_user_id)
        end

        old = Repo.one(from t in ApiToken, where: t.id == ^uuid, lock: "FOR UPDATE")
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        seats = token_seats(uuid)

        with %ApiToken{} <- old || {:error, :not_found},
             :ok <- rotatable(old, now),
             :ok <- owner_may_rotate(old, actor),
             :ok <- within_ceiling(old, seats, actor),
             forced_cloud? = cloud_held_admin?(old),
             :ok <-
               if(forced_cloud? and not force?, do: {:error, :cloud_held_credential}, else: :ok),
             {:ok, expires_at} <- successor_expiry(old, expires_in_days, now),
             raw = mint_raw(old),
             {:ok, successor} <- insert_successor(old, raw, forced_cloud?, expires_at),
             :ok <- copy_seats(seats, successor.id),
             retire_at = retire_at(old, now, grace),
             {:ok, old} <-
               old
               |> Ecto.Changeset.change(expires_at: retire_at, expiry_warned_days: 0)
               |> Repo.update(),
             {:ok, _job} <- enqueue_retire(old.id, retire_at),
             {:ok, _event} <-
               audit_rotation(old, successor, actor, workspace_id, retire_at, forced_cloud?) do
          {raw, successor, old}
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
      |> case do
        {:ok, {raw, successor, old}} when grace == 0 ->
          # After commit: the old token is already dead (expires_at = now);
          # this stamps the record and tears its open sockets down now.
          {:ok, old} = revoke_token(old)
          {:ok, {raw, successor, old}}

        {:ok, result} ->
          {:ok, result}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  defp validate_grace(g) when is_integer(g) and g >= 0 and g <= @rotation_max_grace, do: :ok
  defp validate_grace(_), do: {:error, :invalid_grace}

  defp validate_expires_in_days(nil), do: :ok
  defp validate_expires_in_days(n) when is_integer(n) and n > 0, do: :ok
  defp validate_expires_in_days(_), do: {:error, :invalid_expiry}

  defp successor_expiry(%ApiToken{expires_at: exp}, nil, _now), do: {:ok, exp}

  defp successor_expiry(%ApiToken{} = old, days, now) do
    old
    |> SeatTokens.expiry_class()
    |> TokenExpiry.resolve(DateTime.add(now, days * 86_400, :second), now: now)
  end

  defp rotatable(%ApiToken{kind: "api", revoked_at: nil, expires_at: nil}, _now), do: :ok

  defp rotatable(%ApiToken{kind: "api", revoked_at: nil, expires_at: %DateTime{} = exp}, now) do
    if DateTime.compare(exp, now) == :gt, do: :ok, else: {:error, :not_rotatable}
  end

  defp rotatable(_token, _now), do: {:error, :not_rotatable}

  # OWNER RULING 2026-10-03 #7: rotation HANDS OVER a live secret whose
  # successor keeps `owner_user_id`, so a workspace admin rotating a member's
  # PAT received a working copy of the member's credential (and acted AS the
  # member wherever `ResolveTokenOwner` maps it) while killing the member's
  # own. A user-owned token is rotated only by a token of the SAME owner;
  # admins revoke it instead. Machine tokens (no owner) are unchanged.
  defp owner_may_rotate(%ApiToken{owner_user_id: nil}, _actor), do: :ok

  defp owner_may_rotate(%ApiToken{owner_user_id: uid}, %ApiToken{owner_user_id: uid})
       when is_binary(uid),
       do: :ok

  defp owner_may_rotate(_old, _actor), do: {:error, :owner_only}

  defp within_ceiling(%ApiToken{} = old, seats, %ApiToken{} = actor) do
    perms_ok? = Enum.all?(old.permissions || [], &(&1 in (actor.permissions || [])))

    workspaces =
      [old.workspace_id | Enum.map(seats, & &1.workspace_id)]
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    if perms_ok? and within_dataset_binding?(old, actor) and
         Enum.all?(workspaces, &TenancyAuth.workspace_admin?(actor, &1)),
       do: :ok,
       else: {:error, :forbidden}
  end

  @doc """
  True when `token` reaches no further than `actor` in datasets: `actor` is
  not bound to a dataset, or `token` is bound to the same one. Rotation uses
  it, because the successor's secret goes to the actor. Seat restore uses it
  for the caller and for each predecessor a seat comes from.
  """
  @spec within_dataset_binding?(ApiToken.t(), term()) :: boolean()
  def within_dataset_binding?(%ApiToken{} = token, actor) do
    case inherit_dataset_binding(actor, token.dataset, token.dataset_bound) do
      {:ok, {dataset, bound}} -> dataset == token.dataset and bound == token.dataset_bound
      {:error, _} -> false
    end
  end

  @doc """
  `:ok` when `actor` may revoke `token_id`: it administers the token's home
  workspace and every workspace the token holds a seat in. A revoke kills the
  token in ALL of them, so a seat in the caller's own workspace is not enough
  (task-9987bbd86dbed475). This is the workspace half of `rotate_token/3`'s
  ceiling; the permission half does not apply, because a revoke hands the
  caller nothing. `{:error, :not_found}` for an id that names no token.
  """
  @spec revoke_within_ceiling(binary(), term()) :: :ok | {:error, :forbidden | :not_found}
  def revoke_within_ceiling(token_id, actor) when is_binary(token_id) do
    with uuid when is_binary(uuid) <- Repo.uuid_or_nil(token_id),
         %ApiToken{} = token <- Repo.get(ApiToken, uuid) do
      workspaces =
        [token.workspace_id | Enum.map(token_seats(uuid), & &1.workspace_id)]
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      if not is_nil(actor) and Enum.all?(workspaces, &TenancyAuth.workspace_admin?(actor, &1)),
        do: :ok,
        else: {:error, :forbidden}
    else
      _ -> {:error, :not_found}
    end
  end

  defp token_seats(token_id) do
    Barkpark.Tenancy.Membership
    |> where([m], m.principal_type == "api_token" and m.principal_id == ^token_id)
    |> Repo.all()
  end

  # A PAT (the only mint that sets `name`) keeps its leak-scanner prefix.
  defp mint_raw(%ApiToken{name: name}) do
    body = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
    if is_nil(name), do: body, else: pat_token_prefix() <> body
  end

  # A forced rotation of the Cloud-held credential gives the successor a label
  # that no longer claims Cloud holds it — Cloud keeps the OLD secret.
  defp insert_successor(%ApiToken{} = old, raw, forced_cloud?, expires_at) do
    label = if forced_cloud?, do: @cloud_admin_label <> " (rotated)", else: old.label

    # Rotation is owner-only for an owned token (`owner_may_rotate/2`), so the
    # successor keeps the predecessor's `self_minted`.
    %ApiToken{dataset_id: old.dataset_id, self_minted: old.self_minted}
    |> ApiToken.changeset(%{
      token_hash: ApiToken.hash_token(raw),
      label: label,
      name: old.name,
      kind: old.kind,
      dataset: old.dataset,
      dataset_bound: old.dataset_bound,
      permissions: old.permissions,
      workspace_id: old.workspace_id,
      share_scope: old.share_scope,
      seat_scope: old.seat_scope,
      owner_user_id: old.owner_user_id,
      created_by: old.created_by,
      expires_at: expires_at
    })
    |> Repo.insert()
  end

  defp copy_seats(seats, successor_id) do
    Enum.reduce_while(seats, :ok, fn seat, :ok ->
      case TenancyAuth.create_membership(seat.workspace_id, successor_id, seat.role, "api_token") do
        {:ok, _} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp retire_at(%ApiToken{expires_at: exp}, now, grace) do
    candidate = DateTime.add(now, grace, :second)

    case exp do
      nil -> candidate
      exp -> if DateTime.compare(exp, candidate) == :lt, do: exp, else: candidate
    end
  end

  defp enqueue_retire(token_id, retire_at) do
    %{"token_id" => token_id}
    |> Barkpark.Auth.RotationRetireWorker.new(scheduled_at: retire_at)
    |> Oban.insert()
  end

  # Ids and the window only — never a secret, never a hash.
  defp audit_rotation(old, successor, actor, workspace_id, retire_at, forced_cloud?) do
    Audit.emit(%{
      category: "token",
      action: "token_rotated",
      subject: old.id,
      actor_type: "api_token",
      actor_id: actor.id,
      workspace_id: workspace_id,
      metadata: %{
        "old_token_id" => old.id,
        "new_token_id" => successor.id,
        "old_token_expires_at" => DateTime.to_iso8601(retire_at),
        "new_token_expires_at" =>
          successor.expires_at && DateTime.to_iso8601(successor.expires_at),
        "forced_cloud_held" => forced_cloud?
      }
    })
  end

  @doc """
  Resolve a RAW bearer to its `%ApiToken{}` row regardless of revocation or
  expiry — `verify_token/1`'s administrative sibling (mob-w2-app-token-revoke).
  `verify_token/1` is the fail-closed auth choke point and filters
  revoked/expired rows in its WHERE clause; this lookup exists so a lifecycle
  surface (the app-token revoke route) can act on an already-dead row — an
  idempotent re-revoke must find the row it already killed. Same
  `kind == "api"` boundary: a low-trust ticket key stays invisible here too.
  """
  @spec get_api_token_by_raw(binary()) :: ApiToken.t() | nil
  def get_api_token_by_raw(raw_token) when is_binary(raw_token) do
    hash = ApiToken.hash_token(raw_token)

    ApiToken
    |> where([t], t.token_hash == ^hash)
    |> where([t], t.kind == "api")
    |> Repo.one()
  end

  @doc """
  Revoke every LIVE `app:<email>`-labelled api token THE ACTOR MAY ADMINISTER —
  the "logout everywhere" half of the app-token revoke path
  (mob-w2-app-token-revoke). Tokens carrying `admin` are excluded fail-safe: a
  label collision must never let a member-reachable proxy revoke the stored
  custody credential. Returns the revoke count (0 is a fine, idempotent
  answer); each revoke goes through `revoke_token/1`, so every one is
  individually audited.

  ## `actor` IS REQUIRED, AND THE ARITY IS THE POINT (task-ea8cae3258ea4bd3)

  This used to be `revoke_app_tokens_for_email/1` and its selection set was
  "every live app token for this email, ON THE INSTANCE". Three predicates —
  label, `kind`, not-already-revoked — and none of them tenancy. The only gate
  above it is `has_permission?(bearer, "admin")`, a flat membership test over
  `token.permissions` that reads no workspace at all, so an admin token in
  workspace A, knowing nothing but an email address, logged workspace B's users
  out of every phone session they held. Repeatable, and the route's rate
  limiter slows that without scoping it.

  The constraint lives HERE, in the query layer, and `actor` has no default —
  the unscoped form is no longer spellable. A controller-side narrowing would
  have left the next caller of this function holding the same instance-wide
  weapon, and this module is exactly where a "revoke tokens by label" helper
  gets reached for again.

  The predicate is `Tenancy.Auth.workspace_admin?/2`, never
  `Tenancy.Auth.authorize/3`: authorize/3's api_token arm is `member? AND the
  token's GLOBAL permissions[]`, so a global-admin token holding a plain
  `member` row in workspace B would PASS `authorize(tok, B, :admin)` while
  `workspace_admin?(tok, B)` denies. It is also NOT `actor.workspace_id ==
  token.workspace_id` — the predicate #12404 proposed and arpss-w8 rejected,
  because that denies an admin who legitimately holds admin seats in several
  workspaces. Same predicate, same reasoning, as `ShareLinkController`.

  A row with a NULL `workspace_id` is administrable by nobody and is skipped.
  That is fail-closed rather than a fallback, and it strands nothing in
  practice: `AppTokenController.resolve_workspace/1` 422s a mint that cannot
  resolve a workspace, so an app token with no workspace cannot be minted
  through this surface in the first place.

  Denial SHAPE, per the law in `BarkparkWeb.ShareLinkController`: the caller
  named an email, not a workspace, so there is no target to 403 about. Foreign
  rows are simply absent from the set and the count reports what actually
  happened — a 403 here would confirm that the address holds a live token
  somewhere on the instance, which is the disclosure the route already refuses
  to make.
  """
  @spec revoke_app_tokens_for_email(String.t(), ApiToken.t()) :: non_neg_integer()
  def revoke_app_tokens_for_email(email, %ApiToken{} = actor) when is_binary(email) do
    label = "app:" <> email

    ApiToken
    |> where([t], t.label == ^label)
    |> where([t], t.kind == "api")
    |> where([t], is_nil(t.revoked_at))
    |> Repo.all()
    |> Enum.reject(&("admin" in (&1.permissions || [])))
    |> Enum.filter(&administrable_by?(&1, actor))
    |> Enum.reduce(0, fn token, acc ->
      case revoke_token(token) do
        {:ok, _} -> acc + 1
        _ -> acc
      end
    end)
  end

  @doc """
  Owner ruling #26 (2026-10-03, "Match role, revoke"): take a Cloud user OFF
  this instance when they are removed from the team that owns it. Called by the
  control plane with the stored instance admin token
  (`POST /v1/auth/cloud-users/deprovision`).

  For the account with `email`:

    * every live user session is revoked (Studio signs them out now);
    * every workspace seat the account holds is dropped together with its
      pending access requests;
    * every live api token it OWNS (`owner_user_id`) is revoked — the tokens
      it minted for itself in Studio, admin-grade ones included, which is the
      escalation the ruling closes;
    * every live `app:<email>` app token is revoked (the mobile exchange's
      label), except an `admin`-permissioned one, which that path never mints.

  The account row itself is KEPT (soft deprovision, like SCIM's default): its
  documents keep their author, and a later re-invite re-seats it. Unknown email
  is a no-op answer, never an error. Returns the counts it changed.
  """
  @spec deprovision_cloud_user(String.t()) :: {:ok, map()}
  def deprovision_cloud_user(email) when is_binary(email) do
    email = String.trim(email)

    case Barkpark.Accounts.get_user_by_email(email) do
      nil ->
        {:ok, %{found: false, sessions_revoked: 0, memberships_dropped: 0, tokens_revoked: 0}}

      %{id: user_id} = user ->
        # The control plane retries until the operation succeeds. Each step
        # is idempotent, and the receipt counts the changes from this run.
        {:ok, sessions} = Barkpark.Accounts.revoke_all_user_sessions(user)

        {:ok, {dropped, _}} =
          Tenancy.Members.delete_user_memberships(user_id, Tenancy.Membership)

        label = "app:" <> email

        tokens =
          from(t in ApiToken,
            where: is_nil(t.revoked_at) and t.kind == "api",
            where:
              t.owner_user_id == ^user_id or
                (t.label == ^label and not fragment("'admin' = ANY(?)", t.permissions))
          )
          |> Repo.all()
          |> Enum.count(fn token -> match?({:ok, _}, revoke_token(token)) end)

        {:ok,
         %{
           found: true,
           sessions_revoked: sessions,
           memberships_dropped: dropped,
           tokens_revoked: tokens
         }}
    end
  end

  # The ONE tenancy predicate both app-token revoke selectors share, so the
  # by-email and by-id arms cannot drift apart. A NULL workspace_id denies:
  # `workspace_admin?/2` reaches `membership/3`, whose `is_binary(workspace_id)`
  # guard fails, and lands on that function's terminal `nil` — a deny, never a
  # raise.
  defp administrable_by?(%ApiToken{workspace_id: ws_id}, %ApiToken{} = actor) do
    TenancyAuth.workspace_admin?(actor, ws_id)
  end

  @doc """
  Every app token (`kind == "api"`) IN THE WORKSPACES `actor` ADMINISTERS,
  newest first, for the admin enumerate route. Optionally narrowed further to
  one `email` by the SAME label convention the mint uses. The workspace
  confinement is UNCONDITIONAL — it is not a property of the `:email` arm.

  ## Why enumeration had to exist (jf-backlog-apptoken-revoke-upstream)

  `revoke_app_tokens_for_email/2` matches `label == "app:" <> email` EXACTLY,
  and the mint's optional `label` REPLACES that default
  (`AppTokenController.fetch_label/2`). So a custom-labelled app token was
  unreachable by email — and with no list route and no revoke-by-id ROUTE, it
  could not be revoked at all unless the operator still held the raw string.
  A credential nobody can enumerate is a credential nobody can retire.

  Returns rows, never raw secrets: `token_hash` is the only stored form and the
  caller renders a redacted view.

  ## `actor` IS REQUIRED — the LIST door is where authorization looks like
  configuration (task-71787769f1d03e51)

  This was `list_app_tokens/1`, taking `opts` and no actor at all, while BOTH
  of its siblings on this controller — `revoke_app_tokens_for_email/2` and
  `revoke_app_token_by_id/2` — already took one. That asymmetry is the shape of
  the class, not an accident of this module: a BY-ID lookup naturally has the
  id AND the caller in hand, so scoping it reads as authorization. A LIST takes
  FILTERS, and "which filters" reads as a query question. So the missing
  argument here was the caller, and it did not look missing.

  What the unscoped form granted, over HTTP:
  `GET /v1/auth/app-tokens?email=<addr>` answered, for an ARBITRARY address,
  whether it holds a live app token anywhere on the instance — and because
  `AppTokenController.index/2` treats a supplied filter as licence to skip
  redaction, it answered with the UNREDACTED `label`, plus `workspace_id`
  (which tenants that address belongs to), `permissions`, `dataset`, `id` and
  the dates. `revoke_app_tokens_for_email/2` returns a bare count, and its
  docstring says why in as many words: "a 403 here would confirm that the
  address holds a live token somewhere on the instance, which is the disclosure
  the route already refuses to make." The route did not refuse it — one HTTP
  GET away on the same controller, this function granted exactly the
  confirmation its sibling withholds. A refusal a neighbour grants is not a
  refusal.

  Same predicate as both revoke arms — the private `administrable_by?/2` ->
  `Tenancy.Auth.workspace_admin?/2` — so the THREE selectors cannot drift
  again, and a NULL `workspace_id` row is administrable by nobody and absent
  (fail-closed, exactly as the write arms document).

  ## THE SCOPE IS BOTH ARMS NOW — THE RULING (task-aa07355fa8a53355)

  This section used to read "THE SCOPE IS THE `?email=` ARM ONLY", and said
  "the unfiltered sweep is left exactly as it was, label redaction and all",
  because the question of who may see an instance-wide inventory was open. It
  was decided, verbatim:

  > orchestrator, delegated; owner informed 2026-09-01 — RULED option 1: GET
  > /v1/auth/app-tokens is scoped to the bearer's ADMIN workspaces
  > (Tenancy.Auth.workspace_admin?/2, the same predicate both revoke arms use)
  > with labels UN-REDACTED there; an instance-wide view belongs to the
  > operator tier only, not to any `admin` permission bit.

  So the filter moved OUT of the `by_email?` branch and now runs on every
  return path. The two arms differ in WHAT they select, never in WHO may see
  it — which is the property that let the old split rot: a reader had to hold
  both branches in mind to know whether the caller was confined.

  This is not a tightening of the `?email=` arm's justification, it is the
  removal of an exception. The GATE on this route is
  `has_permission?(token, "admin")` — the same permission-only test
  `BarkparkWeb.Plugs.RequireAdmin` applies, a flat read of the token's global
  `permissions[]` with NO membership requirement at all. `workspace_admin?/2`
  is membership-and-role. So an `admin`-permissioned token holding zero
  memberships passes the gate, reaches this function, and is administrator of
  nothing: it now gets `[]` on BOTH arms, matching the write twin, which hands
  such a caller `revoked_count: 0`.

  The cost the ruling accepted, stated plainly: an operator whose admin token
  is seated in one workspace can no longer inventory the whole instance from
  this route. That reach was never earned by the `admin` permission bit — it
  was an artifact of a selector that read no workspace. An instance-wide view
  is an OPERATOR-tier question, and this module has no operator predicate to
  gate one with (see `BarkparkWeb.AppTokenController.index/2`, which names the
  row that would have to build it).

  (Do not restate this as a bypass in `Tenancy.Auth.authorize/3`. `authorize/3`
  IS membership-gated — `member?/2 and permits?/2`. Its documented, load-bearing
  divergence from `workspace_admin?/2` is a different thing: both read
  membership, and they differ on whether the GRANT comes from the token's
  global `permissions[]` or from the membership ROLE, which is why a
  global-admin token seated in workspace B as a plain `member` passes
  `authorize(tok, B, :admin)` and correctly fails `workspace_admin?(tok, B)`.
  The permission-only reach on this route comes from the ROUTE'S OWN gate, not
  from `authorize/3`.)

  Denial SHAPE, per the law in `BarkparkWeb.ShareLinkController`: the caller
  named an email, not a workspace, so there is no target to 403 about. Foreign
  rows are simply ABSENT, and the 200 response for a provisioned foreign
  address is byte-identical to the 200 for an address that exists nowhere — a
  status-code difference would rebuild the oracle this closes.

  WHAT THAT GUARANTEE IS NOT, stated so nobody reads it as more than it is: the
  denial is byte-identical in the RESPONSE, not in the WORK. Because the
  predicate runs after `Repo.all`, a provisioned foreign address loads one row
  and costs one `workspace_admin?/2` membership query before dropping it, while
  an address that exists nowhere costs none. Same bytes, different timing — a
  noisy residue, and the SAME shape `revoke_app_tokens_for_email/2` already
  has, inherited from the twin rather than introduced here. Closing it means
  joining the workspace set into the WHERE clause, which is the same change a
  paginator would force (see the comment on the filter below); until someone
  needs constant time, this is where it lives.
  """
  @spec list_app_tokens(ApiToken.t(), keyword()) :: [ApiToken.t()]
  def list_app_tokens(%ApiToken{} = actor, opts) when is_list(opts) do
    query =
      ApiToken
      |> where([t], t.kind == "api")

    # `:email` is a FILTER and nothing more. It used to double as the scope
    # trigger — a `by_email?` boolean that decided both what was selected and
    # whether the caller was confined — and that coupling was the defect
    # `task-aa07355fa8a53355` closed: the unfiltered branch fell through
    # unscoped. There is now ONE return path and it is filtered on it, so no
    # later edit can add a third arm that forgets.
    query =
      case Keyword.get(opts, :email) do
        email when is_binary(email) and email != "" ->
          where(query, [t], t.label == ^("app:" <> email))

        _ ->
          query
      end

    query
    |> order_by([t], desc: t.inserted_at)
    |> Repo.all()
    # Post-`Repo.all` filtering, matching `revoke_app_tokens_for_email/2`
    # exactly so the twin selectors read the same. IF A LIMIT IS EVER ADDED,
    # IT MUST NOT GO IN THE QUERY ABOVE: the database would take 50 rows
    # instance-wide and this filter would then hand back the 3 of them the
    # caller administers, so a full page of the caller's own tokens would look
    # like a near-empty account. A paginator has to push the workspace set
    # into the WHERE clause first, which also removes this hop.
    |> Enum.filter(&administrable_by?(&1, actor))
  end

  @doc """
  Revoke ONE app token by its row id — the escape hatch for a token whose label
  no longer matches the email convention.

  Scoped to `kind == "api"`, the same boundary `get_api_token_by_raw/1` keeps: a
  non-app row answers `{:error, :not_found}` rather than being revoked through
  this door, so the app-token surface cannot reach a share/ticket credential.

  ## Admin-permissioned tokens ARE revocable here, unlike the email path

  `revoke_app_tokens_for_email/2` rejects `admin` rows, and the controller's
  by-raw arm 422s them. That rule exists for a stated reason — a custody
  credential "cannot be killed by a label collision or a smuggled body". An
  explicit row id is neither: it names one row, chosen by an admin bearer, with
  no collision surface. Carrying the rejection over would leave the WORST case
  of this gap — a custom-labelled admin app token — permanently unrevocable,
  which is the defect, not a protection against it.

  ## `actor` IS REQUIRED — this arm is the by-email hole's twin
  (task-ea8cae3258ea4bd3)

  This was `revoke_app_token_by_id/1`: a bare `Repo.get/2` under the same
  permission-only `has_permission?(bearer, "admin")` gate, i.e. any admin token
  in any workspace could revoke ANY app token on the instance — and unlike the
  email arm it does not even exclude `admin`-permissioned rows, by the
  deliberate reasoning above. `GET /v1/auth/app-tokens` enumerates every id
  instance-wide, so scoping only the email arm would have left a two-request
  bypass through this same controller. Both selectors take the constraint, from
  the same private predicate, so neither can be tightened without the other.

  Denial SHAPE, per the law in `BarkparkWeb.ShareLinkController`: an opaque row
  id belonging to a foreign tenant answers `{:error, :not_found}` — the SAME
  return value, reaching the SAME emitter, as a missing row and a non-castable
  id. Not a 403: distinguishing "exists but not yours" from "does not exist"
  turns a revoke route into an existence oracle over every credential on the
  instance.
  """
  @spec revoke_app_token_by_id(binary(), ApiToken.t()) :: {:ok, ApiToken.t()} | {:error, atom()}
  def revoke_app_token_by_id(token_id, %ApiToken{} = actor) when is_binary(token_id) do
    # Same UUID cast guard as revoke_token/1: the id column is :binary_id, so a
    # non-UUID would raise Ecto.Query.CastError -> an opaque 400 instead of a clean
    # not_found.
    case Repo.uuid_or_nil(token_id) do
      nil ->
        {:error, :not_found}

      uuid ->
        case Repo.get(ApiToken, uuid) do
          %ApiToken{kind: "api"} = token ->
            if administrable_by?(token, actor),
              do: revoke_token(token),
              else: {:error, :not_found}

          _ ->
            {:error, :not_found}
        end
    end
  end

  @doc """
  Mint an API token. When `workspace_id` is given (the tenancy-aware path),
  the token is bound to that workspace AND a `Barkpark.Tenancy.Membership`
  row is created in the same transaction — role derived from permissions
  ("admin" perm → "admin", else "member"). The token + membership commit
  atomically, so a failed membership insert rolls the token back.

  ## `workspace_id` — NO implicit Default-Workspace fallback (SECURITY)

  When `workspace_id` is `nil` (or omitted) the token is minted WORKSPACE-LESS:
  `insert_token_with_membership/4` is skipped entirely and NO
  `Barkpark.Tenancy.Membership` row is ever created. This is the same posture
  `create_personal_access_token/3` and `create_claude_session_token/3` already
  hold — `create_token/5` was the last of the three mints still carrying the
  fallback (task-e0e6454b8b2045ae).

  There used to be an unconditional `|| default_workspace_id()` here. It bound
  the token to the seeded Default Workspace AND handed it a membership row in
  that workspace with ZERO relationship check between the caller and it: a
  caller that simply forgot to thread a workspace got a seat at whatever tenant
  happens to hold the default seat. A caller that WANTS the instance default
  must now resolve it itself and pass it — `Barkpark.Auth.PublicRead`, the one
  caller that meant it, does exactly that. There is no default to fall into.

  ## `opts` — mint-time expiry (task-a0f8cfd7f4800236)

    * `:expires_at` — `nil` (default), a `DateTime`, or `:no_expiry`. Resolved
      by `Barkpark.Auth.TokenExpiry.resolve/3`: over the class max →
      `{:error, {:expiry_exceeds_max, class, days}}` (never clamped); `nil` →
      the configured class default, which SHIPS nil, so an opts-less call mints
      exactly what it minted before this option existed.
    * `:class` — `:api` / `:share` / `:app`; inferred from `permissions` when
      absent (`public-read` → `:share`). The app-token mint passes `:app`.
    * `:dataset_bound` — `true` when the mint request NAMED `dataset`; the
      token is then refused on every other dataset
      (`BarkparkWeb.Plugs.RequireToken.dataset_off_binding?/2`). Absent → NULL,
      unbound, today's behaviour (task-4418b517649a58ce).
    * `:actor` — the minting principal. `:no_expiry` is admitted only when it
      is an `%ApiToken{}` holding the flat `"admin"` permission, and the mint +
      its `token/token_no_expiry_opt_out` audit row commit together.
    * `:id` — the row id to use instead of a generated one. The seed admin
      token takes it from `BARKPARK_SEED_ADMIN_TOKEN_ID`, so the operator can
      list the id in `BARKPARK_OPERATOR_TOKEN_IDS` before the first boot.
    * `:owner_user_id` — the user this credential is FOR.
    * `:minted_by_user_id` — the user who performed the mint, when a user did.
      The row's `self_minted` is true only when it equals `:owner_user_id`
      (`self_minted?/1`).
  """
  def create_token(raw_token, label, dataset, permissions, workspace_id \\ nil, opts \\ []) do
    ws_id = workspace_id

    class =
      Keyword.get_lazy(opts, :class, fn -> TokenExpiry.class_for_permissions(permissions) end)

    request = Keyword.get(opts, :expires_at)
    actor = Keyword.get(opts, :actor)

    with {:ok, {dataset, dataset_bound}} <-
           inherit_dataset_binding(actor, dataset, Keyword.get(opts, :dataset_bound)),
         {:ok, expires_at} <-
           TokenExpiry.resolve(class, request, admin?: no_expiry_admin?(actor)) do
      token_attrs = %{
        token_hash: ApiToken.hash_token(raw_token),
        label: label,
        dataset: dataset,
        dataset_bound: dataset_bound,
        permissions: permissions,
        workspace_id: ws_id,
        expires_at: expires_at,
        # `:owner_user_id` — the user this credential is FOR (an app token
        # minted for a person), so `Accounts.Privacy.erase_subject/1` revokes
        # it with the rest of their access. nil (absent) for machine tokens.
        owner_user_id: Keyword.get(opts, :owner_user_id)
      }

      base = %ApiToken{id: Keyword.get(opts, :id), self_minted: self_minted?(opts)}

      insert = fn ->
        if is_nil(ws_id) do
          insert_api_token(base, token_attrs)
        else
          insert_token_with_membership(base, token_attrs, ws_id, permissions)
        end
      end

      if request == :no_expiry,
        do: insert_with_no_expiry_audit(insert, class, actor),
        else: insert.()
    end
  end

  @doc """
  The dataset and binding of a token minted by `actor`. A minted token never
  reaches further than the token that minted it.

  When `actor` is an `%ApiToken{}` bound to a dataset, the new token is bound
  to that dataset. A request that names the same dataset, or names none, gets
  `{:ok, {bound, true}}`. A request that names another dataset (`named?` is
  true) gets `{:error, :dataset_binding}`. Any other actor keeps the request
  as it is: `{:ok, {dataset, named?}}`.

  `create_token/6` applies this to its `:actor`. The mints that write their
  own rows (`create_claude_session_token/3`, `Barkpark.Access.mint/2`, the
  share-edit mint) call it directly.
  """
  @spec inherit_dataset_binding(term(), binary() | nil, boolean() | nil) ::
          {:ok, {binary() | nil, boolean() | nil}} | {:error, :dataset_binding}
  def inherit_dataset_binding(%ApiToken{dataset_bound: true, dataset: bound}, dataset, named?)
      when is_binary(bound) do
    if named? == true and dataset != bound,
      do: {:error, :dataset_binding},
      else: {:ok, {bound, true}}
  end

  def inherit_dataset_binding(_actor, dataset, named?), do: {:ok, {dataset, named?}}

  # The opt-out is the INSTANCE admin bit — the flat permission
  # `BarkparkWeb.Plugs.RequireAdmin` reads — not a workspace role: a
  # never-expiring credential is an exception to instance policy, so a
  # workspace owner holding a read/write PAT may not grant it to themselves.
  defp no_expiry_admin?(%ApiToken{} = actor), do: has_permission?(actor, "admin")
  defp no_expiry_admin?(_), do: false

  # Mint + audit row in ONE transaction: an opt-out that cannot be audited is
  # not minted (Audit.emit's rollback takes the insert down with it).
  defp insert_with_no_expiry_audit(insert, class, %ApiToken{} = actor) do
    Repo.transaction(fn ->
      with {:ok, token} <- insert.(),
           {:ok, _event} <-
             Audit.emit(%{
               category: "token",
               action: "token_no_expiry_opt_out",
               subject: token.id,
               actor_type: "api_token",
               actor_id: actor.id,
               workspace_id: token.workspace_id,
               metadata: %{"kind" => to_string(class), "label" => token.label}
             }) do
        token
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # ── Admin-to-admin mint (task-7d4d405e0ee4bcbf) ─────────────────────────────

  # The permissions an admin may hand on. `ops`, `chat` and the share/public
  # shapes have their own mints and are not delegated here.
  @delegable_permissions ~w(read write admin)

  @doc false
  def delegable_permissions, do: @delegable_permissions

  @doc """
  Mint a workspace-bound token for `workspace_id` on behalf of `actor`, an api
  token that ALREADY holds the flat `"admin"` permission AND is a workspace
  admin (`Tenancy.Auth.workspace_admin?/2`) there. This is the CLI path that
  restores an admin credential without SSH.

  It does not conflict with the 2026-09-02 cap on the PAT self-mint
  (`@pat_allowed_elevated_permissions`): that cap stops a WORKSPACE ROLE from
  turning into the instance-wide `admin` bit. Here the actor already holds
  that bit, and the minted set is capped at the actor's own permissions
  (literal membership, the same rule `rotate_token/3`'s ceiling uses), so
  nothing is escalated.

  The token goes through `create_token/6`, which writes the
  `workspace_memberships` row in the same transaction (role from
  `role_for_permissions/1`, so an `admin` token is seated as `admin`). A
  `token_minted` audit row commits with it — ids, label and permissions,
  never the secret.

  `opts`: `:label` (required), `:permissions` (required, a non-empty subset of
  `#{inspect(@delegable_permissions)}`), `:dataset` (default `"production"`),
  `:dataset_bound` (true when the request named `dataset` — see `create_token/6`),
  `:expires_at` (`nil` → the class default, a `DateTime`, or `:no_expiry`),
  `:also_seat` (workspace ids, default `[]`).

  `:also_seat` seats the new token in more workspaces, with the same role as
  its home seat, in the same transaction. The actor must be a workspace admin
  in each of them, so a token never gains a seat its minter lacks. Barkpark
  Cloud uses it to carry every seat of the admin token it rotates. The audit
  row names those workspace ids as `also_seated`.

  Errors: `:admin_required` (no flat admin), `:not_workspace_admin`,
  `{:not_workspace_admin, workspace_id}` (an `:also_seat` workspace),
  `{:invalid_permissions, bad}`, `{:escalation, perms}` (requested permissions
  the actor lacks), `:dataset_binding` (the actor is bound to a dataset and the
  request names another, see `inherit_dataset_binding/3`), `:missing_label`,
  the `TokenExpiry` reasons, or a changeset.
  """
  @spec mint_delegated_token(ApiToken.t(), binary(), keyword()) ::
          {:ok, {binary(), ApiToken.t()}} | {:error, term()}
  def mint_delegated_token(%ApiToken{} = actor, workspace_id, opts)
      when is_binary(workspace_id) do
    label = opts |> Keyword.get(:label) |> to_string() |> String.trim()
    perms = opts |> Keyword.get(:permissions, []) |> Enum.uniq()
    dataset = Keyword.get(opts, :dataset, "production")
    also_seat = opts |> Keyword.get(:also_seat, []) |> Enum.uniq() |> List.delete(workspace_id)

    with :ok <- if(has_permission?(actor, "admin"), do: :ok, else: {:error, :admin_required}),
         :ok <- delegate_workspace_admin(actor, workspace_id),
         :ok <- also_seat_admin(actor, also_seat),
         :ok <- delegable(perms),
         :ok <- within_actor(perms, actor),
         :ok <- if(label == "", do: {:error, :missing_label}, else: :ok) do
      raw = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      mint_opts = [
        expires_at: Keyword.get(opts, :expires_at),
        actor: actor,
        dataset_bound: Keyword.get(opts, :dataset_bound)
      ]

      Repo.transaction(fn ->
        with {:ok, token} <- create_token(raw, label, dataset, perms, workspace_id, mint_opts),
             :ok <- seat_also(token, also_seat),
             {:ok, _event} <- audit_token_minted(token, actor, also_seat) do
          token
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
      |> case do
        {:ok, token} -> {:ok, {raw, token}}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  def mint_delegated_token(_actor, _workspace_id, _opts), do: {:error, :admin_required}

  defp delegate_workspace_admin(actor, workspace_id) do
    if TenancyAuth.workspace_admin?(actor, workspace_id),
      do: :ok,
      else: {:error, :not_workspace_admin}
  end

  defp also_seat_admin(actor, workspace_ids) do
    case Enum.find(workspace_ids, &(not TenancyAuth.workspace_admin?(actor, &1))) do
      nil -> :ok
      ws_id -> {:error, {:not_workspace_admin, ws_id}}
    end
  end

  # The same role as the home seat `create_token/6` writes.
  defp seat_also(%ApiToken{} = token, workspace_ids) do
    role = TenancyAuth.role_for_permissions(token.permissions)

    Enum.reduce_while(workspace_ids, :ok, fn ws_id, :ok ->
      case TenancyAuth.create_membership(ws_id, token.id, role, "api_token") do
        {:ok, _} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp delegable([]), do: {:error, {:invalid_permissions, []}}

  defp delegable(perms) do
    case Enum.reject(perms, &(is_binary(&1) and &1 in @delegable_permissions)) do
      [] -> :ok
      bad -> {:error, {:invalid_permissions, bad}}
    end
  end

  defp within_actor(perms, %ApiToken{} = actor) do
    case Enum.reject(perms, &has_permission?(actor, &1)) do
      [] -> :ok
      missing -> {:error, {:escalation, missing}}
    end
  end

  @doc """
  Write the `token_minted` audit row for `token`, naming `actor` (an
  `%ApiToken{}`, a `%User{}`, or `nil` for the instance itself). Ids, label,
  permissions and expiry only, never the secret. The delegated, read, chat and
  fleet-support mints call this. `also_seat` is the workspace ids the
  delegated mint seated the token in besides its home workspace.
  """
  @spec audit_token_minted(ApiToken.t(), ApiToken.t() | User.t() | nil, [binary()]) ::
          {:ok, term()} | {:error, term()}
  def audit_token_minted(%ApiToken{} = token, actor, also_seat \\ []) do
    metadata = %{
      "label" => token.label,
      "permissions" => token.permissions,
      "expires_at" => token.expires_at && DateTime.to_iso8601(token.expires_at)
    }

    metadata = if also_seat == [], do: metadata, else: Map.put(metadata, "also_seated", also_seat)

    Audit.emit(
      Map.merge(audit_actor(actor), %{
        category: "token",
        action: "token_minted",
        subject: token.id,
        workspace_id: token.workspace_id,
        metadata: metadata
      })
    )
  end

  # ── Connectors: the per-install chat token (D36/D48) ───────────────────────

  # THE ONLY PLACE the connector chat permission set is written. HARDCODED, in
  # ONE place, on purpose.
  #
  # `create_token/5` above does NOT hardcode anything — it mints whatever
  # permission list it is handed. Before this extraction the `["chat"]` literal
  # lived in `ChatTokenController`, which made the HTTP endpoint safe and left
  # every IN-PROCESS caller (a LiveView, a Mix task, a plugin) one keystroke from
  # `["admin"]` — and `TenancyAuth.role_for_permissions/1` would then escalate the
  # minted token's own membership row to `admin`: a token that can mint more
  # tokens. Studio's Connect button is exactly such an in-process caller.
  #
  # Consequences of ANY change to this list, both proven in
  # `chat_token_controller_test.exs`:
  #   * adding "admin" → `RequireChatAccess.chat_scope/1` checks `admin` FIRST →
  #     `:global` → `StudioChat` stamps `owner_workspace_id = NULL` → every bridge
  #     session becomes TENANT-LESS and any other `:global` caller reads them all.
  #   * that suite reds with `expected owner_workspace_id=…, got nil` and a
  #     literal `CROSS-TENANT LEAK` assertion. It now protects BOTH callers.
  @chat_permissions ["chat"]

  @doc """
  The permission set every connector chat token carries — `#{inspect(["chat"])}`,
  and nothing else. Exposed so callers (the controller's 201 body, the LiveView)
  can ECHO it without re-declaring it.
  """
  @spec chat_permissions() :: [String.t()]
  def chat_permissions, do: @chat_permissions

  @doc """
  Mint a workspace-bound `chat` API token (Connectors D36/D48) — the ONE mint
  path for a connector install's credential, shared by the HTTP endpoint
  (`ChatTokenController`) and the in-process Studio connect loop.

  The raw token is returned ONCE (only its SHA-256 hash is persisted) and must
  never be logged, never assigned to a LiveView socket, and never put in a URL.
  It rides the connect POST body over loopback to the bridge, which seals it into
  `connector_installs.chat_token_ref`.

  `label` is load-bearing for CONNECTORS: `Barkpark.Connectors.Catalog.token_label/2`
  produces `connector:<provider>:<install_key>`, and that label is the ONLY handle
  DISCONNECT has on the token — the bridge holds no token id and the sealed
  `chat_token_ref` is never opened by Elixir.

  Fail-closed on a missing workspace: a `chat` token with a NULL `workspace_id`
  is precisely the tenant-less operator credential this whole wave exists to
  delete, so it is an error, never a Default-workspace fallback.

  `actor` (an `%ApiToken{}`, a `%User{}` or `nil`) is named on the
  `token_minted` audit row.
  """
  @spec create_chat_token(String.t(), String.t(), binary(), ApiToken.t() | User.t() | nil) ::
          {:ok, binary(), ApiToken.t()} | {:error, :workspace_required | term()}
  def create_chat_token(label, dataset, workspace_id, actor \\ nil)

  def create_chat_token(label, dataset, workspace_id, actor)
      when is_binary(label) and is_binary(dataset) and is_binary(workspace_id) and
             workspace_id != "" do
    raw = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

    case create_token(raw, label, dataset, @chat_permissions, workspace_id, actor: actor) do
      {:ok, %ApiToken{} = token} ->
        audit_token_minted(token, actor)
        {:ok, raw, token}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def create_chat_token(_label, _dataset, _workspace_id, _actor),
    do: {:error, :workspace_required}

  @doc """
  Every LIVE (non-revoked) api_token in `workspace_id` carrying `label` — the
  disconnect side of `create_chat_token/3`.

  Scoped to the workspace on purpose: two workspaces could each connect a bot and
  (pathologically) land the same `install_key`, and one tenant must never revoke
  another's credential.
  """
  @spec live_tokens_by_label(binary(), String.t()) :: [ApiToken.t()]
  def live_tokens_by_label(workspace_id, label)
      when is_binary(workspace_id) and is_binary(label) do
    case Repo.uuid_or_nil(workspace_id) do
      nil ->
        []

      uuid ->
        ApiToken
        |> where([t], t.workspace_id == ^uuid)
        |> where([t], t.label == ^label)
        |> where([t], is_nil(t.revoked_at))
        |> Repo.all()
    end
  end

  def live_tokens_by_label(_workspace_id, _label), do: []

  @doc """
  Relabel an api_token in place (Connectors D179) — a plain changeset update on
  the `label` column, nothing else touched.

  The Add-to-Slack flow (D62/D63) mints its workspace chat token BEFORE the OAuth
  callback learns the team_id, so it is labelled `connector:slack:oauth`. Once the
  callback lands the install, `Barkpark.Connectors.Catalog.token_label/2` gives the
  canonical `connector:slack:<install_key>`, and this reconciles the token to it so
  DISCONNECT can revoke it by the same single label as every other provider.

  A RELABEL, never a revoke: the credential the live install is authenticating
  with must keep working. `label` has no uniqueness constraint, so there is no
  conflict path; relabelling to the current label is a clean no-op update.
  """
  @spec relabel_token(ApiToken.t(), String.t()) ::
          {:ok, ApiToken.t()} | {:error, Ecto.Changeset.t()}
  def relabel_token(%ApiToken{} = token, new_label) when is_binary(new_label) do
    token
    |> Ecto.Changeset.change(label: new_label)
    |> Repo.update()
  end

  # A token is SELF-MINTED only when a user minted it for that same user. Both
  # ids come from the server side of the mint (the session user, the bearer's
  # owner), never from a request body. Anything else, a missing minter
  # included, is false.
  defp self_minted?(opts) do
    owner = Keyword.get(opts, :owner_user_id)
    is_binary(owner) and Keyword.get(opts, :minted_by_user_id) == owner
  end

  defp insert_token_with_membership(base, token_attrs, ws_id, permissions) do
    role = SeatTokens.membership_role(token_attrs[:seat_scope], permissions)

    Repo.transaction(fn ->
      with {:ok, token} <- insert_api_token(base, token_attrs),
           {:ok, _membership} <- TenancyAuth.create_membership(ws_id, token.id, role) do
        token
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  @doc false
  @spec insert_api_token(ApiToken.t(), map()) ::
          {:ok, ApiToken.t()} | {:error, Ecto.Changeset.t()}
  def insert_api_token(%ApiToken{} = base, attrs) do
    if Repo.in_transaction?() do
      lock_token_tables!()
      base |> ApiToken.changeset(attrs) |> Repo.insert()
    else
      Repo.transact(fn -> insert_api_token(base, attrs) end)
    end
  end

  # Match workspace restore's relation order before touching api_tokens.
  defp lock_token_tables! do
    Repo.query!("LOCK TABLE public.users IN ROW SHARE MODE", [])
    Tenancy.Members.lock_workspace_table_for_seats!()
  end

  @doc """
  Tokens bound to `dataset` **inside `workspace_id`** — SECRET-FREE rows.

  THE FENCE IS THE FIRST ARGUMENT, and it is not optional. `dataset` is a
  per-tenant STRING: every workspace on an instance has a `"production"`, so
  the old dataset-only `list_tokens/1` answered "every token on the box that
  happens to share this dataset name" while reading like the tenant inventory.
  It took no actor, crossed every workspace, and returned whole `%ApiToken{}`
  structs — `token_hash` included. Nothing on a request path called it, which
  is exactly why it had to be closed BEFORE one did.

  Two rails, both load-bearing:

    * `workspace_id` is REQUIRED and a nil/malformed id answers `[]` — it never
      falls back to the Default workspace. A fence with a permissive nil arm is
      not a fence: the next caller that forgets to thread a workspace would get
      the Default tenant's credentials instead of a denial.
    * The select list is SECRET-FREE, mirroring the fenced twin
      `Barkpark.Tenancy.Members.list_workspace_tokens/1` ("Secrets are never
      selected"). Rows come back as MAPS, not structs, so `token_hash` cannot
      be reached even by accident. A consequence worth stating: these rows are
      NOT `%ApiToken{}`, so `revoke_token/1` must be called with `row.id` (its
      binary-id clause), never with the row.

  `Members.list_workspace_tokens/1` remains the workspace ROSTER (it joins
  memberships and carries the seat `role`). This door is the narrower
  dataset-within-workspace question the seed bootstrap and the cloud warmpool
  provisioning recipe ask.
  """
  @spec list_tokens(binary() | nil, binary()) :: [map()]
  def list_tokens(workspace_id, dataset) do
    case Repo.uuid_or_nil(workspace_id) do
      nil ->
        []

      uuid ->
        ApiToken
        |> where([t], t.dataset == ^dataset and t.workspace_id == ^uuid)
        |> select([t], %{
          id: t.id,
          label: t.label,
          name: t.name,
          kind: t.kind,
          permissions: t.permissions,
          dataset: t.dataset,
          workspace_id: t.workspace_id,
          revoked_at: t.revoked_at,
          expires_at: t.expires_at,
          last_used_at: t.last_used_at,
          inserted_at: t.inserted_at
        })
        |> Repo.all()
    end
  end

  # ── PAT fast-follow: self-service Personal Access Tokens ───────────────

  # PAT TTL policy: default 30 days; above the api max age (365 days,
  # `Barkpark.Auth.TokenExpiry`) a ttl is refused, not clamped. A PAT is a
  # longer-lived self-service credential than the dev token, so it always
  # carries a finite horizon (mirrors cloud/'s bounded expiry).
  @pat_default_ttl 30 * 24 * 3600
  @pat_token_prefix "bppat_"

  defp pat_token_prefix, do: @pat_token_prefix

  # Members mint read tokens. Only admins and owners mint write tokens
  # (Coolify's ApiTokenPolicy, app/Policies/ApiTokenPolicy.php).
  #
  # THE CEILING IS `write`, NEVER `admin` (ruling 2026-09-02; orchestrator
  # ruling A, delegated, owner informed 2026-09-01). WHY: a token's `"admin"`
  # permission is the FLAT, INSTANCE-WIDE bit `BarkparkWeb.Plugs.RequireAdmin`
  # reads — `Auth.has_permission?(token, "admin")`, with no workspace anywhere
  # in the check. It is not, and never was, a workspace-role artefact. Deriving
  # it from a workspace role (which the HTTP self-mint began doing in #14245)
  # handed it to whoever happened to be `owner` of SOME workspace — and a
  # workspace creator is always the owner of the one they just created. Such a
  # token cleared every `[:api, :require_admin]` route on the INSTANCE: run
  # secrets in cleartext (`GET /v1/secrets/:name`), `POST /v1/admin/self-update`,
  # `/v1/admin/rollback`, secrets write/delete, `/v1/plugins/settings` CRUD,
  # `POST /v1/shares`, bundle import.
  #
  # Workspace-scoped administrative authority lives on the MEMBERSHIP ROLE and
  # is read by `Tenancy.Auth.workspace_admin?/2` — that axis is untouched by
  # this cap, and so is `RequireAdmin`, which stays the flat instance tier by
  # design (docs/auth.md, "Hierarchy — permission ⟂ membership"). The cap is at
  # MINT, not at CHECK: pre-existing `["read", "write", "admin"]` rows (the
  # instance operator's own credential, the `demo` seed's dev token) keep
  # working untouched — no migration, no revoke, no backfill.
  @pat_admin_roles ~w(owner admin)
  @pat_allowed_member_permissions ~w(read)
  @pat_allowed_elevated_permissions ~w(read write)

  @doc """
  Mint a self-service Personal Access Token, ROLE-GATED on the minting admin's
  workspace role. The `:role` opt is the minter's workspace role (the Studio
  pane passes the current admin's role); a `member` may mint only `["read"]`,
  an `owner`/`admin` may mint up to `["read", "write"]` — never `"admin"`. A
  request to mint above the role returns `{:error, :forbidden}` (the server is
  the authority — never trust a client-supplied permission set).

  `"admin"` is UNMINTABLE here at every role (ruling 2026-09-02): it is the
  flat, instance-wide permission `BarkparkWeb.Plugs.RequireAdmin` reads with no
  workspace in the check, so it can never be legitimately derived from a
  workspace membership role. `create_personal_access_token(_, ["admin"],
  role: "owner")` is `{:error, :forbidden}`. See
  `@pat_allowed_elevated_permissions` for the full rationale.

  Unlike `create_token/5`, this sets `name` (user-facing) + `created_by` (audit)
  + a bounded `expires_at`, and prefixes the raw token with `#{@pat_token_prefix}`
  for leak-scanner recognisability. Returns `{:ok, {raw_token, %ApiToken{}}}` —
  the raw token is shown ONCE and never recoverable after.

  `opts`: `:role` (default `"member"`), `:workspace_id`, `:dataset`
  (default `"production"`), `:created_by`, `:ttl` (seconds; `nil` = never;
  default 30 days; over 365 days is refused, never clamped), `:owner_user_id` (bind the token to a
  USER identity — set ONLY by the session-gated self-mint, hard-bound to the
  authenticated caller; never a client-supplied value), `:minted_by_user_id`
  (the session user; the row is `self_minted` when it equals `:owner_user_id`).

  `:expires_at` (task-9d2cdfae246cc486) — a caller-REQUESTED expiry
  (`TokenExpiry.request()`: `nil` | a `DateTime.t()`), taking precedence over
  `:ttl` when given. Resolved through the SAME `TokenExpiry.resolve/3` every
  other mint route uses, so a requested expiry over the `:api` class's 365-day
  max is refused (`{:error, {:expiry_exceeds_max, :api, 365}}`), never
  clamped, and a non-future expiry is `{:error, :expiry_not_in_future}`.
  Omitted (the default for every caller before this option existed) keeps the
  exact `:ttl`-based 30-day horizon unchanged.

  ## `:workspace_id` — NO implicit Default-Workspace fallback (SECURITY)

  When `:workspace_id` is omitted (or `nil`), the token is minted
  WORKSPACE-LESS — `insert_token_with_membership/4` is skipped entirely and no
  `Tenancy.Membership` row is ever created. There used to be an unconditional
  `|| default_workspace_id()` fallback here; it let any caller that forgot to
  resolve a real workspace (the self-service mint was the one that did) hand
  the minted token a membership in the seeded Default Workspace with ZERO
  relationship check. The caller MUST resolve and pass its own real
  `:workspace_id` to get a workspace-bound token — there is no default to fall
  into. (Every other caller already passes `:workspace_id` explicitly; grep
  `create_personal_access_token` before relying on this.)
  """
  @spec create_personal_access_token(binary(), [binary()], keyword()) ::
          {:ok, {binary(), ApiToken.t()}}
          | {:error, :forbidden | :expiry_required | TokenExpiry.reason() | Ecto.Changeset.t()}
  def create_personal_access_token(name, permissions, opts \\ [])
      when is_binary(name) and is_list(permissions) do
    seat_scope = opts[:seat_scope]
    role = Keyword.get(opts, :role, "member")

    with :ok <- authorize_pat_permissions(role, permissions),
         :ok <- SeatTokens.authorize_mint(seat_scope, opts),
         {:ok, expires_at} <- pat_expires_at(seat_scope, opts) do
      raw = @pat_token_prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
      ws_id = Keyword.get(opts, :workspace_id)

      token_attrs = %{
        token_hash: ApiToken.hash_token(raw),
        name: name,
        label: name,
        dataset: Keyword.get(opts, :dataset, "production"),
        permissions: permissions,
        workspace_id: ws_id,
        seat_scope: seat_scope,
        created_by: Keyword.get(opts, :created_by),
        expires_at: expires_at,
        # ag-bp-user-identity-auth: optional owner USER binding. NULL for a
        # machine PAT; set only by the session-gated self-mint, which HARD-BINDS
        # it to current_user.id (never a caller-supplied param).
        owner_user_id: Keyword.get(opts, :owner_user_id)
      }

      base = %ApiToken{self_minted: self_minted?(opts)}

      result =
        if is_nil(ws_id) do
          insert_api_token(base, token_attrs)
        else
          insert_token_with_membership(base, token_attrs, ws_id, permissions)
        end

      with {:ok, token} <- result, do: {:ok, {raw, token}}
    end
  end

  # Best-effort, throttled `last_used_at` stamp for a verified token. Called from
  # RequireToken so operators can spot dead tokens. Once/minute resolution — a
  # chatty token does not trigger a write per request. Errors are swallowed:
  # stamping liveness must never break auth.
  @pat_last_used_throttle_seconds 60

  @doc false
  @spec touch_last_used(ApiToken.t()) :: :ok
  def touch_last_used(%ApiToken{id: id, last_used_at: prev}) do
    now = DateTime.utc_now()

    stale? =
      is_nil(prev) or DateTime.diff(now, prev, :second) > @pat_last_used_throttle_seconds

    if stale? do
      stamp = DateTime.truncate(now, :microsecond)

      try do
        ApiToken
        |> where([t], t.id == ^id)
        |> Repo.update_all(set: [last_used_at: stamp])
      rescue
        _ -> :ok
      end
    end

    :ok
  end

  def touch_last_used(_), do: :ok

  @doc """
  The MAXIMUM PAT permission tier `role` may mint — the same
  `@pat_admin_roles` / allowed-permissions split `authorize_pat_permissions/2`
  gates on, exposed so a caller (the session-gated self-mint) can DERIVE the
  permission set from the caller's REAL workspace role instead of a hardcoded
  literal, without duplicating the role/permission mapping. `owner`/`admin`
  get `#{inspect(@pat_allowed_elevated_permissions)}`; every other role
  (including `nil` — no membership resolved) gets
  `#{inspect(@pat_allowed_member_permissions)}`, mirroring
  `@pat_allowed_member_permissions`'s deliberate member cap.

  NO ROLE REACHES `"admin"` (ruling 2026-09-02). A workspace role is a
  WORKSPACE fact; the `"admin"` permission is the INSTANCE-wide bit
  `RequireAdmin` checks before the seat. Mapping one onto the other is the
  escalation this cap closes — an owner of any workspace, including one they
  created a second ago, otherwise walked out of this function holding the
  instance. Workspace-admin authority is `Tenancy.Auth.workspace_admin?/2`
  (the membership role), not a token permission.
  """
  @spec max_pat_permissions_for_role(String.t() | nil) :: [String.t()]
  def max_pat_permissions_for_role(role) when role in @pat_admin_roles,
    do: @pat_allowed_elevated_permissions

  def max_pat_permissions_for_role(_role), do: @pat_allowed_member_permissions

  # Gate the requested permission set against the minter's workspace role. The
  # elevated set tops out at `write`, so an explicitly-requested `["admin"]` is
  # `{:error, :forbidden}` at EVERY role — this is the same allowed set
  # `max_pat_permissions_for_role/1` publishes, never a second opinion.
  defp authorize_pat_permissions(role, permissions) do
    allowed =
      if role in @pat_admin_roles,
        do: @pat_allowed_elevated_permissions,
        else: @pat_allowed_member_permissions

    if Enum.all?(permissions, &(&1 in allowed)) and permissions != [] do
      :ok
    else
      {:error, :forbidden}
    end
  end

  defp pat_expires_at("workspace_admin", opts), do: SeatTokens.mint_expiry(opts)

  # `:expires_at` (task-9d2cdfae246cc486) takes precedence when the caller
  # supplied one — resolved through the SAME TokenExpiry policy every other
  # mint route uses, so it is capped (REFUSED over the :api max, never
  # clamped) exactly like them. Absent, falls through to the pre-existing
  # :ttl-based 30-day default, byte-identical to every caller before this
  # option existed (none of them pass :expires_at).
  defp pat_expires_at(nil, opts) do
    case Keyword.fetch(opts, :expires_at) do
      {:ok, request} -> TokenExpiry.resolve(:api, request)
      :error -> pat_ttl_expires_at(Keyword.get(opts, :ttl, @pat_default_ttl))
    end
  end

  # `:ttl nil` stays "never" (an in-process, trusted-caller choice — no HTTP
  # route reaches it). A positive ttl over the api max age is REFUSED naming
  # the max (task-a0f8cfd7f4800236) — it used to be silently clamped to 1 year.
  # A non-positive/non-integer ttl still falls back to the 30-day default.
  defp pat_ttl_expires_at(nil), do: {:ok, nil}

  defp pat_ttl_expires_at(ttl) do
    ttl = if is_integer(ttl) and ttl > 0, do: ttl, else: @pat_default_ttl
    TokenExpiry.resolve(:api, DateTime.add(DateTime.utc_now(), ttl, :second))
  end

  # ── P5: scoped-share EDIT tokens ───────────────────────────────────────

  @doc """
  Mint a SCOPED, REVOCABLE edit token for a `(workspace, project, dataset)`
  scope that is currently `:edit`-shared for the requested `surfaces`
  (subset of `#{inspect(@editable_surfaces)}`).

  The token is deliberately INERT everywhere except that exact shared scope:

    * its permissions are OPAQUE (`"share-edit-<surface>"`) — NOT `"write"` /
      `"admin"` — so it satisfies no global perm tier and cannot drive the flat
      mutate route or any membership-gated route;
    * it gets NO `Membership` row (a plain `Repo.insert`, not
      `insert_token_with_membership/4`), so every normal scoped route denies it;
    * `share_scope` byte-binds it to one `"ws/proj/dataset"`.

  Defense-in-depth: refuses to mint unless the scope is live-`:edit`-shared for
  every requested surface RIGHT NOW. `opts`: `:ttl` (seconds, default 7 days;
  over 365 days is refused, never clamped), `:label`. Returns `{:ok, {raw_token, %ApiToken{}}}` — the
  raw token is shown ONCE and never recoverable after.
  """
  @spec create_share_token(binary(), binary(), binary(), [binary() | atom()], keyword()) ::
          {:ok, {binary(), ApiToken.t()}} | {:error, term()}
  def create_share_token(ws_slug, proj_slug, dataset, surfaces, opts \\ [])

  def create_share_token(ws_slug, proj_slug, dataset, surfaces, opts)
      when is_binary(ws_slug) and is_binary(proj_slug) and is_binary(dataset) and
             is_list(surfaces) do
    surfaces = surfaces |> Enum.map(&to_string/1) |> Enum.uniq()

    with :ok <- validate_edit_share(ws_slug, proj_slug, dataset, surfaces),
         %Tenancy.Workspace{} = ws <-
           Tenancy.get_workspace_by_slug(ws_slug) || {:error, :unknown_scope},
         %Tenancy.Project{} <-
           Tenancy.get_project(ws_slug, proj_slug) || {:error, :unknown_scope},
         {:ok, expires_at} <- share_expires_at(opts[:ttl]) do
      raw = "bpshare_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      attrs = %{
        token_hash: ApiToken.hash_token(raw),
        label: opts[:label] || "share-edit #{ws_slug}/#{proj_slug}/#{dataset}",
        dataset: dataset,
        # permissions are NON-OVERRIDABLE — derived only from validated surfaces,
        # never caller-supplied (a caller could otherwise inject "admin").
        permissions: Enum.map(surfaces, &"share-edit-#{&1}"),
        workspace_id: ws.id,
        share_scope: "#{ws_slug}/#{proj_slug}/#{dataset}",
        expires_at: expires_at
      }

      with {:ok, token} <- insert_api_token(%ApiToken{}, attrs), do: {:ok, {raw, token}}
    else
      {:error, reason} -> {:error, reason}
    end
  end

  def create_share_token(_ws, _proj, _ds, _surfaces, _opts), do: {:error, :invalid_args}

  @doc """
  Hard-revoke (stamp `revoked_at`) every share token bound to the exact
  `(ws, proj, dataset)` scope. Called from `Sharing.remove_share/3` so deleting
  a share also kills its edit tokens. Returns `{:ok, count_revoked}` — the
  number of rows this call actually revoked, so a repeat call is `{:ok, 0}`.

  SELECTS then funnels each row through `revoke_token/1` rather than issuing one
  bulk `update_all`. A bulk stamp closes the HTTP door (`verify_token/1` re-runs
  its `revoked_at` predicate per request) but skips BOTH of `revoke_token/1`'s
  side effects: the `token/token_revoked` audit row and the socket teardown
  broadcast. Killing a standing credential with no audit trail is the defect
  this shape exists to prevent — keep the funnel.
  """
  @spec revoke_share_tokens(binary(), binary(), binary()) :: {:ok, non_neg_integer()}
  def revoke_share_tokens(ws_slug, proj_slug, dataset)
      when is_binary(ws_slug) and is_binary(proj_slug) and is_binary(dataset) do
    scope = "#{ws_slug}/#{proj_slug}/#{dataset}"

    count =
      ApiToken
      |> where([t], t.share_scope == ^scope and is_nil(t.revoked_at))
      |> Repo.all()
      |> Enum.reduce(0, fn token, acc ->
        case revoke_token(token) do
          {:ok, _} -> acc + 1
          _ -> acc
        end
      end)

    {:ok, count}
  end

  @doc """
  List share tokens (those carrying a `share_scope`), newest first, optionally
  filtered to one scope. Returns the rows — callers MUST NOT expose `token_hash`.
  """
  @spec list_share_tokens(binary() | nil) :: [ApiToken.t()]
  def list_share_tokens(scope \\ nil) do
    query =
      ApiToken
      |> where([t], not is_nil(t.share_scope))
      |> order_by([t], desc: t.inserted_at)

    query = if scope, do: where(query, [t], t.share_scope == ^scope), else: query
    Repo.all(query)
  end

  defp validate_edit_share(ws, proj, dataset, surfaces) do
    cond do
      surfaces == [] ->
        {:error, :no_surfaces}

      Enum.any?(surfaces, &(&1 not in @editable_surfaces)) ->
        {:error, :unsupported_surface}

      Sharing.access_for(ws, proj, dataset) != :edit ->
        {:error, :not_edit_shared}

      not Enum.all?(surfaces, &Sharing.shared?(ws, proj, dataset, &1)) ->
        {:error, :surface_not_shared}

      true ->
        :ok
    end
  end

  # A share-edit token ALWAYS expires. A missing/non-positive ttl is the 7-day
  # default; a positive ttl over the share max age (365 days) is REFUSED naming
  # the max (task-a0f8cfd7f4800236) — it used to be silently clamped to it.
  defp share_expires_at(ttl) do
    ttl = if is_integer(ttl) and ttl > 0, do: ttl, else: @share_token_default_ttl
    TokenExpiry.resolve(:share, DateTime.add(DateTime.utc_now(), ttl, :second))
  end

  # ── scc-w12: Claude-chat loopback session tokens (charter D63) ──────────

  # D63 session-credential TTL policy: this token exists only to give ONE
  # Studio Claude-chat subprocess hands over Barkpark (`bp mcp serve`), so its
  # horizon is HOURS, never days — deliberately a NEW constant pair
  # (`clamp_ttl/1`'s share floor is 7 DAYS; reusing it would leave a crashed
  # session's credential live for a week). Revocation in the chat Session's
  # terminate clauses is the primary teardown; this expiry is the crash
  # backstop.
  @claude_session_default_ttl 4 * 3600
  @claude_session_max_ttl 24 * 3600
  # Curated REAL permissions — the task/doc/search verbs the loopback needs
  # ride the ordinary `read`/`write` tiers; `chat` lets the loopback reach
  # `/v1/chat` (herd-s4). The mint is workspace-bound (below), so
  # `RequireChatAccess` resolves it to `{:workspace, ws}` — fail-closed tenant
  # inheritance by construction, never instance-global. NEVER `share-edit-*`
  # (opaque share perms), NEVER `admin`, NEVER caller-supplied.
  @claude_session_permissions ~w(read write chat)
  @claude_session_token_prefix "bpcs_"

  @doc """
  Mint the SHORT-LIVED ApiToken a Studio Claude-chat session injects into its
  loopback `bp mcp serve` subprocess (charter D63, scc-w12-mcp-loopback).

  Modeled on `create_share_token/5`'s insert block: `kind` stays `"api"` (so
  `verify_token/1` accepts it — an `Access.mint/2` grant token is PROVEN
  rejected there), permissions are the curated
  `#{inspect(@claude_session_permissions)}` (never `admin`, never
  `share-edit-*`, never caller-supplied — `opts` deliberately has no
  `:permissions` key), the label names the session (`claude-session <sid>`),
  and the row is workspace-scoped with a plain `Repo.insert` — NO membership
  row, mirroring the share token's deliberately inert posture on
  membership-gated routes.

  AUTHORIZED UP FRONT: `minter` — the chat admin's `%ApiToken{}` / `%User{}`
  principal — must pass `Tenancy.Auth.authorize/3` for `:write` on the target
  workspace, so the minted token can never exceed the human's own rights. A
  nil, unknown, or under-privileged minter refuses (`{:error, :forbidden}`),
  fail-closed.

  TTL: `opts[:ttl]` seconds, default #{div(@claude_session_default_ttl, 3600)}h,
  hard-capped at #{div(@claude_session_max_ttl, 3600)}h. Expiry is the crash
  backstop; `revoke_token/1` (idempotent) in the Session's terminate clauses
  is the primary teardown.

  ATTRIBUTION FAILS CLOSED: `:workspace_id`, else the minter token's own
  workspace binding, else `{:error, :no_workspace}` — there is NO fall-through
  to the seeded Default workspace. `:dataset` defaults to `"production"`.
  `opts`: `:ttl`, `:workspace_id`, `:dataset`. Returns
  `{:ok, {raw_token, %ApiToken{}}}` — the raw token is written ONLY into the
  session's temp mcp-config env block, never logged, never recoverable.
  """
  @spec create_claude_session_token(term(), binary(), keyword()) ::
          {:ok, {binary(), ApiToken.t()}} | {:error, term()}
  def create_claude_session_token(minter, session_id, opts \\ [])

  def create_claude_session_token(minter, session_id, opts) when is_binary(session_id) do
    ws_id =
      concrete_workspace_id(Keyword.get(opts, :workspace_id)) ||
        concrete_workspace_id(minter_workspace_id(minter))

    with ws_id when is_binary(ws_id) <- ws_id || {:error, :no_workspace},
         :ok <- TenancyAuth.authorize(minter, ws_id, :write),
         {:ok, {dataset, dataset_bound}} <-
           inherit_dataset_binding(
             minter,
             Keyword.get(opts, :dataset, "production"),
             if(Keyword.has_key?(opts, :dataset), do: true)
           ) do
      raw =
        @claude_session_token_prefix <>
          Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

      now = DateTime.utc_now() |> DateTime.truncate(:second)

      attrs = %{
        token_hash: ApiToken.hash_token(raw),
        label: "claude-session #{session_id}",
        dataset: dataset,
        dataset_bound: dataset_bound,
        # NON-OVERRIDABLE curated permissions — a caller can never inject
        # "admin" (or anything else) here.
        permissions: @claude_session_permissions,
        workspace_id: ws_id,
        expires_at: DateTime.add(now, clamp_claude_session_ttl(opts[:ttl]))
      }

      with {:ok, token} <- insert_api_token(%ApiToken{}, attrs), do: {:ok, {raw, token}}
    else
      {:error, reason} -> {:error, reason}
    end
  end

  def create_claude_session_token(_minter, _session_id, _opts), do: {:error, :invalid_args}

  defp minter_workspace_id(%ApiToken{workspace_id: ws_id}), do: ws_id
  defp minter_workspace_id(_), do: nil

  # THE TWO HALVES OF ONE BOUNDARY NOW AGREE (task-1db81c1568866df8). This
  # predicate is deliberately the same one
  # `Barkpark.StudioChat.Provider.Claude.cloud_workspace_id!/1` (claude.ex,
  # `defp cloud_workspace_id!`) applies before it will spawn a cloud turn:
  # a concrete binary passes; `nil`, `""` and the `"global"` sentinel do not.
  # There it RAISES ("refusing to spawn an unattributed cloud turn"); here it
  # yields nil so the `with` above answers `{:error, :no_workspace}` and every
  # caller's fail-soft mint-refused branch runs. Same verdict, two shapes.
  #
  # DO NOT RESTORE THE `|| default_workspace_id()` FALLBACK. It was here, and
  # it made the `{:error, :no_workspace}` arm DEAD CODE: an unbound minter
  # called with no `:workspace_id` was silently issued a credential stamped
  # with the seeded Default workspace it never selected. That was never a
  # privilege escalation — `TenancyAuth.authorize/3` below still had to pass
  # for Default — it was a MIS-ATTRIBUTION, and the attribution is what the
  # audit trail reads afterwards. A refused mint is fail-soft at every caller
  # (a chat spawns without hands); a mis-attributed one is silent forever.
  defp concrete_workspace_id(id) when is_binary(id) and id != "" and id != "global", do: id
  defp concrete_workspace_id(_), do: nil

  defp clamp_claude_session_ttl(ttl) when is_integer(ttl) and ttl > 0,
    do: min(ttl, @claude_session_max_ttl)

  defp clamp_claude_session_ttl(_), do: @claude_session_default_ttl

  # `token.permissions || []` keeps this total: a nil permissions array (e.g. a
  # NULL DB column) denies (false) instead of raising `ArgumentError` on
  # `permission in nil`. nil permissions → deny, never raise.
  def has_permission?(token, permission) do
    permission in (token.permissions || [])
  end
end
