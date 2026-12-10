defmodule BarkparkWeb.AppTokenController do
  @moduledoc """
  Admin-gated mint of a member-shaped, workspace-bound app token (mobile
  charter D4) — the instance half of the two-endpoint app-token exchange.

  `POST /v1/auth/app-tokens` — bearer-authed (`:require_token` verified the
  token and assigned `:api_token`), then gated on the bearer holding `admin`
  (the `mint_login_ticket` idiom: a lesser token gets the same generic
  unauthorized, no privilege oracle). The expected caller is the Barkpark Cloud
  control plane using the STORED per-instance admin token server-side — the
  member never sees an admin credential, only the minted member-shaped token.

  What one mint does, in order:

    1. JIT-provisions the cloud identity: `Sso.find_or_create_user/1` (race-safe,
       charter D5) plus an idempotent `member` workspace membership for the USER
       principal — the "your cloud account is a member on your instance" seat.
       ONLY when no workspace is named (the Default Workspace), or in a named
       workspace the caller declares as the box's provisioning workspace
       (`provision_seat: true`). Any other named workspace, the Default one
       included, mints only for a user already seated there (#36383).
    2. Mints via the EXISTING `Auth.create_token/5` — atomic token +
       `role=member` membership for the TOKEN principal (D9: member-shaped
       row-level; `role_for_permissions/1` only grants `admin` when the list
       carries `admin`, which this endpoint can never mint).

  SECURITY — the permission set is capped by a hard allowlist
  (`read`/`write`/`chat`, ratified R2). A body asking for `admin` (or anything
  else) is a 422, never a policy decision: `RequireChatAccess` checks `admin`
  FIRST and resolves such a token to `:global`, so a single smuggled `admin`
  entry would mint a tenant-less operator credential through a member-reachable
  proxy. Deliberately NOT delegated to `Auth.create_chat_token/3` — that is the
  connector mint and its `["chat"]` set is D48-frozen; this endpoint mints the
  app-token set and nothing else.

  The plaintext token is returned ONCE in the 201 body and is never recoverable
  after (only its SHA256 hash is persisted). The raw token is NEVER logged and
  never audited — the audit event records THAT a mint happened.

  Wave 2 (mob-w2-app-token-revoke) adds the lifecycle twin: `delete/2`
  (admin-bearer revoke by presented token or logout-everywhere by email) and
  `delete_current/2` (self-revoke — the bearer kills itself). Both only ever
  SET `revoked_at`; `Auth.verify_token/1` already rejects revoked rows in its
  WHERE clause, so revocation is fail-closed with zero read-path changes.
  """
  use BarkparkWeb, :controller

  plug(BarkparkWeb.Plugs.RefuseScopedAdminToken when action != :delete_current)

  alias Barkpark.{Accounts, Audit, Auth, RateLimiter, Sso, Tenancy}
  alias Barkpark.Auth.SelfMinted
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.ErrorResponse

  @app_token_permissions ~w(read write chat)
  @app_token_prefix "bpapp_"

  # D7 sibling bucket on the instance side: `{:app_token_revoke, ip}`, 10/min —
  # the same budget as the Cloud proxy's `app_token_revoke:<ip>` window, so a
  # runaway logout loop is braked at both layers.
  @revoke_bucket_capacity 10

  @doc """
  Mint an app token bound to a workspace, as `email`'s JIT-provisioned identity.

  Body: `{"email": string, "workspace": slug-or-id?, "permissions": list?,
  "label": string?, "dataset": string?}`.

    * `email` is required — the cloud account the token is minted FOR.
    * `workspace` (slug or id) defaults to the Default Workspace; fail-closed
      422 when neither resolves (a workspace-less `chat`-carrying token is the
      tenant-less credential this surface must never mint).
    * `provision_seat` (boolean, default false) — JIT-seat the user in the
      named workspace. Without it a named workspace (the Default one included)
      mints only for a user who already holds an owner/admin/member seat there;
      anyone else gets the same 422 as an unknown workspace, and nothing is
      created.
    * `permissions` defaults to `#{inspect(@app_token_permissions)}` and must be
      a non-empty subset of it — `admin` is unmintable here by construction.
    * `dataset` defaults to `"production"`; `label` to `"app:" <> email`.

  201 → `{"token": raw, "workspace_id": ..., "permissions": [...],
  "expires_at": null, "seat": "provisioned" | "existing"}` — the Cloud proxy
  relays all but `seat`, which tells it this instance enforced the
  existing-seat rule.
  """
  def create(conn, params) do
    token = conn.assigns.api_token

    if Auth.has_permission?(token, "admin") do
      mint(conn, params)
    else
      # mint_login_ticket idiom: a non-admin bearer gets the same generic
      # unauthorized as a bad token — this route never confirms tiers.
      ErrorResponse.emit(conn, {:error, :unauthorized})
    end
  end

  @doc """
  `POST /v1/auth/app-tokens/member` — the member-only mint (#36383): the same
  path as `create/2`, but it never seats anyone. `provision_seat` is dropped
  from the body, so the named workspace mints only for a user already seated
  there. No workspace gets the same 422 as an unknown one (never the Default
  Workspace's JIT seat). A non-admin bearer is refused exactly as on `create/2`.

  The route itself is the capability: an instance without it 404s in the
  router, before any controller code runs, so Cloud never needs its release.
  """
  def create_member(conn, params) do
    cond do
      not Auth.has_permission?(conn.assigns.api_token, "admin") ->
        ErrorResponse.emit(conn, {:error, :unauthorized})

      workspace_named?(params) ->
        mint(conn, Map.delete(params, "provision_seat"))

      true ->
        unprocessable(conn, "workspace could not be resolved")
    end
  end

  @doc """
  DELETE /v1/auth/app-tokens — admin-bearer-gated revoke, the mint's lifecycle
  twin (mob-w2-app-token-revoke). Sets `revoked_at` only; `Auth.verify_token/1`
  already filters revoked rows in its WHERE clause, so a revoked token fails
  closed on its next use with ZERO read-path changes.

  Body, EXACTLY one of (enforced: both keys → 422; an empty `"token"` → 422
  naming the field, never a silent logout-everywhere):

    * `{"token": raw}` — revoke exactly that token. Unknown raw → the same
      canonical 404 whatever the reason (nonexistent and foreign join one
      not-found oracle). Idempotent: re-revoking an already-revoked token is
      another 200.
    * `{"email": email}` — logout-everywhere WITHIN THE WORKSPACES THE BEARER
      ADMINISTERS: revoke every LIVE `app:<email>`-labelled token bound to one
      of them. 200 `{"revoked_count": n}` (0 included).

  Tokens carrying `admin` are never revocable through this path (422) — the
  stored custody credential cannot be killed by a label collision or a smuggled
  body. Rate-bucketed per IP (D7 idiom). Non-admin bearers get the same generic
  unauthorized as an invalid token (the mint's oracle discipline).

  ## "logout-everywhere" MEANS EVERYWHERE THE CALLER GOVERNS
  (task-ea8cae3258ea4bd3)

  The email arm used to select instance-wide, and the gate above it —
  `Auth.has_permission?(bearer, "admin")` — reads `token.permissions` and no
  workspace at all. An admin of workspace A therefore logged workspace B's
  users out of every phone session, knowing only an email address. The
  narrowing lives in `Auth.revoke_app_tokens_for_email/2`, which now takes the
  bearer and keeps only rows in workspaces where it is an ADMIN MEMBER.

  The BY-RAW arm above is deliberately NOT narrowed, and the asymmetry is the
  point: possession of the plaintext secret is itself the authorization there,
  exactly as in `delete_current/2`, and the Cloud control plane's relayed
  single-device logout (`Registry.revoke_app_token/3` with `{:token, raw}`)
  depends on it. A selector the caller can guess (an email) and a selector the
  caller must already hold (the secret) are different powers.
  """
  # ANCHORED DELETE/REVOKE ROW — EDITING THIS BODY REDS A GATE IN scripts/.
  # This action is a NARROW row in @exclusion_anchors
  # (scripts/pds-elixir-receipt-census.exs). Any edit inside these clauses, a
  # `mix format` reflow included, moves its def fingerprint and fails
  # EXCLUSION-ANCHORS-FRESH. Re-derive IN THE SAME COMMIT, READING the three
  # values out of the STDOUT of
  #   elixir scripts/pds-elixir-receipt-census.exs --exclusion-keys
  # and never typing them from a log. Editing that register is a DECLARED
  # allowed cross-fence edit for the lane that moved it — the ruling, its
  # limits and the steps: docs/ops/exclusion-anchor-rederive.md
  def delete(conn, params) do
    bearer = conn.assigns.api_token

    cond do
      revoke_rate_limited?(conn) ->
        rate_limited(conn)

      not Auth.has_permission?(bearer, "admin") ->
        ErrorResponse.emit(conn, {:error, :unauthorized})

      true ->
        revoke(conn, params)
    end
  end

  @doc """
  GET /v1/auth/app-tokens — admin-bearer-gated enumerate
  (jf-backlog-apptoken-revoke-upstream).

  Never returns a raw secret: only `token_hash` is stored, and it is not
  returned either. Mirrors `ShareController.list_tokens/2`'s posture rather than
  inventing a second shape.

  ## BOTH ARMS ARE SCOPED TO THE BEARER'S ADMIN WORKSPACES
  (task-71787769f1d03e51, then task-aa07355fa8a53355)

  The admin gate here is `Auth.has_permission?/2` — PERMISSION-only, with no
  tenancy predicate (the same property `Plugs.RequireAdmin` has). So any
  admin-permissioned token, in any workspace or none, reaches this route. What
  it then READS is confined by `Auth.list_app_tokens/2`, which takes the bearer
  and keeps only rows in workspaces where it is an ADMIN MEMBER — the same
  `Tenancy.Auth.workspace_admin?/2` predicate both revoke selectors on this
  controller use, so all THREE selectors answer the same way. `?email=` narrows
  WHAT is selected; it no longer decides WHO may see it.

  ## THE RULING ON THE UNFILTERED SWEEP (task-aa07355fa8a53355)

  This section used to be headed "WHAT THIS READ PATH STILL DOES NOT DO" and
  said the unfiltered sweep was "still unscoped, deliberately" — an admin of
  workspace A running `GET /app-tokens` with no filter saw every app token row
  on the instance, label withheld — with `task-aa07355fa8a53355` named as the
  open owner of the question. That row was decided, verbatim:

  > orchestrator, delegated; owner informed 2026-09-01 — RULED option 1: GET
  > /v1/auth/app-tokens is scoped to the bearer's ADMIN workspaces
  > (Tenancy.Auth.workspace_admin?/2, the same predicate both revoke arms use)
  > with labels UN-REDACTED there; an instance-wide view belongs to the
  > operator tier only, not to any `admin` permission bit.

  THERE IS NO INSTANCE-WIDE ARM TO BUILD HERE, and that is a fact about this
  tree rather than a deferral of work: `api/` has no operator predicate at all
  today — `Barkpark.Tenancy.Auth` exposes `member?/2`, `workspace_admin?/2` and
  `authorize/3`, all membership-derived, and nothing above them. The operator
  tier lives in `cloud/`. Building `?scope=instance` (the ruling's option 3)
  would mean first minting an operator predicate on the instance side, which is
  `task-c7e2b87f1bbca815`'s subject, not this route's. Until that exists, the
  honest shape of this endpoint is the scoped one, and an operator who wants an
  instance-wide inventory reads the database.

  ## THE LABEL IS NO LONGER REDACTED — THE GATE CARRIES IT NOW

  `label_redacted` is on the envelope and is now ALWAYS `false`. The key is
  KEPT rather than dropped: it is a published response field, a client keying
  on it must keep parsing, and a disappearing key reads as "unknown" where a
  literal `false` reads as "nothing was withheld". (Nothing in `internal/`,
  `js/`, `web/` or `docs/` reads it — only this repo's own tests do — so the
  key is retained for wire compatibility with clients outside the tree, not to
  serve a known reader.)

  The redaction existed for ONE stated reason, quoted from the paragraph it
  replaces: "the admin gate here is permission-only, with no tenancy
  predicate", so an unfiltered list that returned labels "would hand one
  workspace's admin EVERY USER'S EMAIL ADDRESS on the instance — a DIRECTORY,
  not a lifecycle verb." That premise is now false. The rows a caller can see
  are the rows in workspaces it already administers, whose members' addresses
  it can already read from the membership tables; withholding the label there
  hides nothing and costs the operator the one field that says WHOSE token a
  row is. A directory of the instance is no longer reachable from this route at
  all — not because the label is hidden, but because the ROWS are.

  What a caller gets is therefore everything the enumerate route exists for:
  `id` (revoke by it), `label`, `workspace_id`, `permissions`, `dataset` and
  the dates — for its own workspaces. An operator can still find and retire a
  custom-labelled token, including one the `?email=` filter can never match,
  which was the whole defect this route was built for.

  Non-admin bearers get the same generic unauthorized as an invalid token, the
  mint's oracle discipline.
  """
  def index(conn, params) do
    if Auth.has_permission?(conn.assigns.api_token, "admin") do
      case list_email_filter(params) do
        {:ok, opts} ->
          # The bearer is the SELECTOR's first argument, not a post-filter here:
          # `Auth.list_app_tokens/2` confines to workspaces it administers from
          # the same predicate both revoke arms use, on EVERY arm. Narrowing in
          # the controller would have left the next caller of that function
          # holding the instance-wide read (task-71787769f1d03e51).
          rows =
            conn.assigns.api_token
            |> Auth.list_app_tokens(opts)
            |> Enum.map(&app_token_json/1)

          # Always `false`, never computed from the filter. The flag used to be
          # `not filtered?` — the posture that redacted the sweep's labels
          # because its gate was permission-only. The gate is membership-scoped
          # now (task-aa07355fa8a53355), so there is nothing to withhold and no
          # branch to get wrong. The KEY stays for wire compatibility: a client
          # keying on it keeps parsing, and a literal `false` states "nothing
          # withheld" where an absent key would read as "unknown".
          json(conn, %{tokens: rows, label_redacted: false})

        {:error, message} ->
          unprocessable(conn, message)
      end
    else
      ErrorResponse.emit(conn, {:error, :unauthorized})
    end
  end

  @doc """
  DELETE /v1/auth/app-tokens/:id — admin-bearer-gated revoke by row id, the
  escape hatch for a token whose label no longer matches the email convention.

  A malformed or unknown id is a clean 404 (no existence oracle). Idempotent:
  re-revoking an already-revoked row is another 200, matching the by-raw arm.

  Unlike the by-raw and by-email arms this does NOT 422 an `admin`-permissioned
  token — see `Auth.revoke_app_token_by_id/2` for why an explicit row id is not
  the collision this rule was written against.

  ## The id must name a row the bearer administers (task-ea8cae3258ea4bd3)

  A FOREIGN row id joins the same not-found oracle as a missing one and a
  non-castable one: all three reach the single `ErrorResponse.emit(conn,
  {:error, :not_found})` call site below, byte-identical. Without that, this
  arm was the shorter path to the same cross-tenant harm as the email arm: at
  the time `index/2` handed an admin every id on the instance, and this route
  does not even spare `admin`-permissioned rows. `index/2` is scoped now too
  (task-aa07355fa8a53355), so that supply is gone — but the guard here is what
  makes an id from ANY source (a log line, a support ticket, an older client)
  useless, and it does not lean on the list route being narrow.
  """
  def delete_by_id(conn, %{"id" => id}) do
    cond do
      revoke_rate_limited?(conn) ->
        rate_limited(conn)

      not Auth.has_permission?(conn.assigns.api_token, "admin") ->
        ErrorResponse.emit(conn, {:error, :unauthorized})

      true ->
        case Auth.revoke_app_token_by_id(id, conn.assigns.api_token) do
          # THE RECEIPT, and it describes the STORE rather than the request
          # (jf-backlog-apptoken-revoke-upstream). `revoke_token/1` returns the
          # UPDATED row, so `revoked_at` is the timestamp the write actually
          # produced — not a literal echoed back from the caller's own params.
          # The success marker is the house one (auth_controller.ex:179/:218,
          # bulldocs_intents_controller.ex:50) and is what makes this routed
          # write JUDGED by the receipt census instead of an undisposed arrival.
          # Spelled only in the code below, never in this comment: the census
          # counts textual occurrences, and a mention here would register as a
          # PHANTOM site that names no emitter.
          # A revoke route that could not be audited would be the one thing this
          # endpoint exists to prevent.
          {:ok, token} ->
            json(conn, %{
              ok: true,
              revoked: not is_nil(token.revoked_at),
              id: token.id,
              revoked_at: token.revoked_at
            })

          {:error, :not_found} ->
            ErrorResponse.emit(conn, {:error, :not_found})

          {:error, _} ->
            ErrorResponse.emit(conn, {:error, :not_found})
        end
    end
  end

  @doc """
  DELETE /v1/auth/app-tokens/current — self-revoke: the bearer kills ITSELF
  (possession is the authorization; no admin required). The phone's
  cloud-independent logout. Admin bearers are refused (422) so the stored
  custody credential can never self-destruct through a member-shaped path.
  After the 200, the same bearer is rejected by `:require_token` — a repeat
  call is the HTTP-level proof of fail-closed.
  """
  # ANCHORED DELETE/REVOKE ROW — EDITING THIS BODY REDS A GATE IN scripts/.
  # This action is a NARROW row in @exclusion_anchors
  # (scripts/pds-elixir-receipt-census.exs). Any edit inside these clauses, a
  # `mix format` reflow included, moves its def fingerprint and fails
  # EXCLUSION-ANCHORS-FRESH. Re-derive IN THE SAME COMMIT, READING the three
  # values out of the STDOUT of
  #   elixir scripts/pds-elixir-receipt-census.exs --exclusion-keys
  # and never typing them from a log. Editing that register is a DECLARED
  # allowed cross-fence edit for the lane that moved it — the ruling, its
  # limits and the steps: docs/ops/exclusion-anchor-rederive.md
  def delete_current(conn, _params) do
    token = conn.assigns.api_token

    cond do
      revoke_rate_limited?(conn) ->
        rate_limited(conn)

      Auth.has_permission?(token, "admin") ->
        unprocessable(conn, "admin tokens cannot self-revoke through the app-token path")

      true ->
        case Auth.revoke_token(token, token) do
          # RECEIPT LAW (pds w40): `Auth.revoke_token/1` returns the UPDATED row
          # (auth.ex:200-225) — its own audit block already dereferences
          # `revoked.id`. The old body was a literal `true` that stayed true even
          # if the stamp never landed; `revoked` now descends from the persisted
          # `revoked_at` and stays truthy, so the wire contract is unchanged.
          {:ok, revoked} ->
            json(conn, %{
              revoked: not is_nil(revoked.revoked_at),
              id: revoked.id,
              revoked_at: revoked.revoked_at
            })

          _ ->
            unprocessable(conn, "could not revoke token")
        end
    end
  end

  # EXACTLY-ONE-OF, enforced rather than documented: with both keys present the
  # token clause below used to match first and silently win, so a body naming two
  # different victims killed one of them without saying which.
  defp revoke(conn, %{"token" => _, "email" => _}) do
    unprocessable(conn, ~s(body must carry exactly one of "token" or "email", not both))
  end

  defp revoke(conn, %{"token" => raw}) when is_binary(raw) and raw != "" do
    case Auth.get_api_token_by_raw(raw) do
      nil ->
        ErrorResponse.emit(conn, {:error, :not_found})

      %{permissions: perms} = token ->
        if "admin" in (perms || []) do
          unprocessable(conn, "admin tokens cannot be revoked through the app-token path")
        else
          case Auth.revoke_token(token, conn.assigns.api_token) do
            # RECEIPT LAW (pds w40): same callee, same repair as
            # `delete_current/2` above — the admin revoke-by-raw path answered
            # with a literal `true` that could not distinguish a landed stamp
            # from an unobserved one (auth.ex:200-225).
            {:ok, revoked} ->
              json(conn, %{
                revoked: not is_nil(revoked.revoked_at),
                id: revoked.id,
                revoked_at: revoked.revoked_at
              })

            _ ->
              unprocessable(conn, "could not revoke token")
          end
        end
    end
  end

  # A present-but-empty (or non-string) "token" is a caller bug, not a request to
  # revoke nothing: name the field instead of falling through to the generic
  # "token or email" message.
  defp revoke(conn, %{"token" => raw}) when not (is_binary(raw) and raw != "") do
    unprocessable(conn, ~s("token" must be a non-empty string))
  end

  defp revoke(conn, %{"email" => email}) when is_binary(email) do
    case String.trim(email) do
      "" ->
        unprocessable(conn, "email must be a non-empty string")

      trimmed ->
        json(conn, %{
          revoked_count: Auth.revoke_app_tokens_for_email(trimmed, conn.assigns.api_token)
        })
    end
  end

  defp revoke(conn, _params) do
    unprocessable(conn, ~s(body must carry "token" or "email"))
  end

  # The bucket key comes from RateLimiter.client_ip/1 — the ONE trust boundary
  # for x-forwarded-for (it was the limiter's to draw, not this controller's).
  # The earlier first-hop read here was inherited from the pulse limiter and was
  # not a limit at all: Caddy APPENDS, so a caller reaching this endpoint
  # directly could send its own header and rotate its bucket key per request.
  # The resolver believes the chain only from a trusted front and takes the
  # rightmost non-proxy hop. The Cloud control plane's relayed address
  # (Registry.revoke_app_token/3) still wins — a whole team does not share one
  # bucket keyed on the single Cloud egress IP — provided that egress address is
  # listed in BARKPARK_TRUSTED_PROXIES; unlisted, it is correctly disbelieved.
  # THE 429 MUST CARRY THE REMEDY ITS OWN HINT NAMES (task-57081836b628df35).
  #
  # `Content.Errors`'s code-keyed hint for "rate_limited" reads "Back off and
  # retry after the Retry-After header's value" — and `Errors.put_hint/1`
  # dispatches on the CODE STRING ALONE, so that sentence is served at EVERY
  # emitter of the code. The two rate-limit PLUGS (`TicketRateLimit`,
  # `AuthWriteRateLimit`) honour it: they emit `{:error, :rate_limited,
  # %{retry_after: s}}` AND set the header. These three revoke gates emitted the
  # bare `{:error, :rate_limited}` and set NO header, so the refusal sent the
  # caller to read a value off a header the response does not carry — a named
  # remedy the caller cannot take, which is the defect this task governs.
  # EXPOSE rather than un-name: the bucket's refill rate makes the wait
  # computable, so it is published as the header AND `details.retry_after` —
  # the same pair the plugs emit, from the same expression.
  @revoke_retry_after_seconds max(
                                1,
                                div(60 + @revoke_bucket_capacity - 1, @revoke_bucket_capacity)
                              )

  defp rate_limited(conn) do
    conn
    |> Plug.Conn.put_resp_header("retry-after", Integer.to_string(@revoke_retry_after_seconds))
    |> ErrorResponse.emit({:error, :rate_limited, %{retry_after: @revoke_retry_after_seconds}})
  end

  defp revoke_rate_limited?(conn) do
    key = {:app_token_revoke, RateLimiter.client_ip(conn)}

    RateLimiter.check(
      RateLimiter.scoped_key(conn, key),
      capacity: @revoke_bucket_capacity,
      refill_per_sec: @revoke_bucket_capacity / 60
    ) == :rate_limited
  end

  defp mint(conn, params) do
    with {:ok, email} <- fetch_email(params),
         :ok <- label_names_email(params, email),
         :ok <- may_mint_for(conn.assigns.api_token, email),
         {:ok, permissions} <- fetch_permissions(params),
         {:ok, provision_seat?} <- fetch_provision_seat(params),
         {:ok, workspace} <- resolve_workspace(params),
         :ok <- may_mint_into(conn.assigns.api_token, workspace),
         :ok <- may_mint_for_user(conn.assigns.api_token, email, workspace),
         {:ok, _binding} <-
           Auth.inherit_dataset_binding(
             conn.assigns.api_token,
             fetch_dataset(params),
             dataset_named?(params)
           ),
         {:ok, user, seat} <- seat_user(params, workspace, email, provision_seat?) do
      raw = @app_token_prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
      label = fetch_label(params, email)
      dataset = fetch_dataset(params)

      # `class: :app` — app tokens keep today's no-expiry mint: no max age and
      # no configured default apply until the App shape exists
      # (task-a0f8cfd7f4800236).
      # `owner_user_id` (owner ruling #32 item 3, 2026-10-03): the token is the
      # USER's credential, so erasing the user revokes it. The member seat
      # above stays — it is what the token acts through.
      case Auth.create_token(raw, label, dataset, permissions, workspace.id,
             class: :app,
             owner_user_id: user.id,
             # The bearer's own user, only when the bearer is itself
             # self-minted: the row is `self_minted` only when that is the
             # user the token is for.
             minted_by_user_id: SelfMinted.minted_by(conn.assigns.api_token),
             dataset_bound: dataset_named?(params),
             actor: conn.assigns.api_token
           ) do
        {:ok, minted} ->
          # Credential lifecycle event (the `revoke_token` twin): THAT a mint
          # happened, for whom, into which workspace — never the token value.
          Audit.emit(%{
            category: "token",
            action: "app_token_minted",
            subject: minted.id,
            actor_type: "user",
            actor_id: user.id,
            workspace_id: workspace.id,
            # No raw email (owner ruling #32 item 2): audit_events is
            # append-only and hash-chained, so an email written here would
            # outlive erasure. The user is named by id; the default label
            # `app:<email>` is recorded as `app:<user id>`.
            metadata: %{
              "user_id" => user.id,
              "label" => audit_label(label, email, user.id),
              "permissions" => permissions,
              "seat" => seat
            }
          })

          conn
          |> put_status(:created)
          |> json(%{
            token: raw,
            workspace_id: workspace.id,
            permissions: permissions,
            expires_at: nil,
            seat: seat
          })

        {:error, _changeset} ->
          unprocessable(conn, "could not mint token")
      end
    else
      {:error, :email_required} ->
        unprocessable(conn, "email is required and must be a non-empty string")

      {:error, :invalid_permissions} ->
        unprocessable(
          conn,
          "permissions must be a non-empty subset of #{inspect(@app_token_permissions)}"
        )

      {:error, :invalid_provision_seat} ->
        unprocessable(conn, "provision_seat must be a boolean")

      {:error, :workspace_not_found} ->
        unprocessable(conn, "workspace could not be resolved")

      {:error, :dataset_binding} ->
        ErrorResponse.emit(conn, {:error, :dataset_binding})

      {:error, :label_mismatch} ->
        unprocessable(
          conn,
          "a label starting with \"app:\" must be \"app:\" followed by the email"
        )

      {:error, :operator_account} ->
        ErrorResponse.emit_fields(conn, :forbidden, %{
          code: "forbidden",
          required: "platform_operator",
          message: "only the instance operator mints an app token for an operator account"
        })
    end
  end

  defp audit_label(label, email, user_id) when is_binary(label),
    do: String.replace(label, email, user_id)

  defp audit_label(label, _email, _user_id), do: label

  # task-60ed926e61d3d048: `RequirePlatformOperator` resolves an app token's
  # identity from `owner_user_id` (stamped above, #21569) and no longer reads
  # the label. A minted token's owner is the user for `email`, so (2) is the
  # load-bearing guard: a token FOR an email on the armed operator allowlist is
  # minted only by a bearer the allowlist already names — otherwise any minting
  # admin could hand itself the operator's identity. (1) keeps the `app:` label
  # namespace honest: such a label must name THIS token's email. Labels outside
  # the "app:" namespace are unaffected.
  defp label_names_email(%{"label" => label}, email) when is_binary(label) do
    case String.downcase(String.trim(label)) do
      "app:" <> named ->
        if named == String.downcase(email), do: :ok, else: {:error, :label_mismatch}

      _ ->
        :ok
    end
  end

  defp label_names_email(_params, _email), do: :ok

  defp may_mint_for(bearer, email) do
    %{emails: operator_emails} = BarkparkWeb.Plugs.RequirePlatformOperator.allowlist()

    if String.downcase(email) in operator_emails and
         not BarkparkWeb.Plugs.RequirePlatformOperator.permits?(bearer),
       do: {:error, :operator_account},
       else: :ok
  end

  defp fetch_email(%{"email" => email}) when is_binary(email) do
    case String.trim(email) do
      "" -> {:error, :email_required}
      trimmed -> if trimmed =~ "@", do: {:ok, trimmed}, else: {:error, :email_required}
    end
  end

  defp fetch_email(_), do: {:error, :email_required}

  defp fetch_permissions(%{"permissions" => perms}) when is_list(perms) do
    if perms != [] and Enum.all?(perms, &(is_binary(&1) and &1 in @app_token_permissions)) do
      # Keep the canonical order (and dedupe) so the minted list is stable
      # whatever order the caller sent.
      {:ok, Enum.filter(@app_token_permissions, &(&1 in perms))}
    else
      {:error, :invalid_permissions}
    end
  end

  defp fetch_permissions(%{"permissions" => _}), do: {:error, :invalid_permissions}
  defp fetch_permissions(_), do: {:ok, @app_token_permissions}

  # `workspace` accepts a slug (the Cloud proxy sends its stored bootstrap
  # workspace slug) or an id; absent/null falls back to the Default Workspace.
  # No resolvable workspace → fail closed (422), never an unbound token.
  defp resolve_workspace(params) do
    case params["workspace"] do
      slug_or_id when is_binary(slug_or_id) and slug_or_id != "" ->
        # A slug or an id is text. 16 raw bytes also cast as an id, and those
        # may not be: they name nothing.
        case Tenancy.SlugText.text?(slug_or_id) &&
               (Tenancy.get_workspace_by_slug(slug_or_id) ||
                  Tenancy.get_workspace_by_id(slug_or_id)) do
          %Tenancy.Workspace{} = workspace -> {:ok, workspace}
          _ -> {:error, :workspace_not_found}
        end

      _ ->
        case Tenancy.get_default_workspace() do
          nil -> {:error, :workspace_not_found}
          workspace -> {:ok, workspace}
        end
    end
  end

  # `provision_seat` (boolean, optional): the caller declares the named workspace
  # is the box's own provisioning workspace, where a JIT seat is the product. The
  # Cloud control plane sends it ONLY next to its stored bootstrap slug, never
  # next to a workspace its user asked for (#36383).
  defp fetch_provision_seat(params) do
    case Map.get(params, "provision_seat") do
      nil -> {:ok, false}
      flag when is_boolean(flag) -> {:ok, flag}
      _ -> {:error, :invalid_provision_seat}
    end
  end

  # WHO the token is minted FOR, and whether minting may seat them (#36383).
  #
  # JIT MEMBER (charter D5) stays ONLY where it was the product: no `workspace`
  # named (the Default Workspace), or the caller declared the named one the
  # provisioning workspace. Naming the Default Workspace by slug or id is NOT
  # enough: that would let any caller self-seat there. Then the identity is
  # found-or-created and given an idempotent `member` seat (`create_membership`
  # hits the unique index on an existing seat and leaves it as-is — the
  # `Sso.jit_provision/3` pattern).
  #
  # Any OTHER named workspace mints only for a user who ALREADY holds a
  # member-or-above seat there: no user row and no seat is ever created. A
  # stranger, a lesser role and an unknown workspace all get the SAME refusal
  # as `resolve_workspace/1`'s, so this route is no oracle for either a
  # workspace's existence or its member list.
  defp seat_user(params, workspace, email, provision_seat?) do
    if provision_seat? or not workspace_named?(params) do
      user = Sso.find_or_create_user(email)
      _ = TenancyAuth.create_membership(workspace.id, user.id, "member", "user")
      {:ok, user, "provisioned"}
    else
      existing_seat(email, workspace)
    end
  end

  @mintable_seat_roles ~w(owner admin member)

  defp existing_seat(email, workspace) do
    with %Accounts.User{id: user_id} = user <- Accounts.get_user_by_email(email),
         role when role in @mintable_seat_roles <-
           TenancyAuth.membership_role(user_id, workspace.id, :user) do
      {:ok, user, "existing"}
    else
      _ -> {:error, :workspace_not_found}
    end
  end

  defp workspace_named?(%{"workspace" => ws}) when is_binary(ws) and ws != "", do: true
  defp workspace_named?(_params), do: false

  # A WORKSPACE-BOUND admin bearer mints only into a workspace it administers —
  # the predicate its revoke and list siblings already use
  # (`Auth.administrable_by?` -> `Tenancy.Auth.workspace_admin?/2`). Without it a
  # token bound to B minted (and JIT-seated an email) into A. A foreign workspace
  # answers exactly like an unresolvable one, so the route confirms nothing about
  # workspaces the caller cannot administer. An UNBOUND (instance-level) admin
  # bearer — the Cloud control plane's stored per-instance credential — is
  # unchanged, and so is one bound to the seeded Default workspace (the
  # instance-admin binding the expiry suite names "fleet support").
  defp may_mint_into(%{workspace_id: bound} = bearer, %{id: ws_id}) when is_binary(bound) do
    cond do
      instance_admin_binding?(bound) -> :ok
      TenancyAuth.workspace_admin?(bearer, ws_id) -> :ok
      true -> {:error, :workspace_not_found}
    end
  end

  defp may_mint_into(_bearer, _workspace), do: :ok

  # Minting FOR ANOTHER USER. The minted token carries `owner_user_id` and acts
  # as that user (`CallerContext.from_token/2`), so a bearer may mint one for
  # someone other than its own owner user only:
  #
  #   * into a workspace it administers by its OWN seat
  #     (`Tenancy.Auth.workspace_admin?/2`), or
  #   * when the platform operator allowlist names it
  #     (`RequirePlatformOperator.listed?/1`).
  #
  # `listed?/1` is false for everyone while the allowlist is unset, so on such
  # an instance only the own-seat arm is left. The instance-admin binding that
  # `may_mint_into/2` lets through (an unbound token, or one bound to the
  # Default workspace) is NOT enough here on its own. The refusal is the same
  # 422 as an unresolvable workspace, as `may_mint_into/2` answers.
  #
  # Minting for yourself (the bearer's own owner user) is unchanged. Only such
  # a mint by a bearer that is itself self-minted comes out `self_minted`
  # (`Barkpark.Auth.SelfMinted.minted_by/1`).
  defp may_mint_for_user(bearer, email, %{id: ws_id}) do
    cond do
      own_user?(bearer, email) -> :ok
      TenancyAuth.workspace_admin?(bearer, ws_id) -> :ok
      BarkparkWeb.Plugs.RequirePlatformOperator.listed?(bearer) -> :ok
      true -> {:error, :workspace_not_found}
    end
  end

  defp own_user?(%{owner_user_id: uid}, email) when is_binary(uid) do
    match?(%Accounts.User{id: ^uid}, Accounts.get_user_by_email(email))
  end

  defp own_user?(_bearer, _email), do: false

  # A token bound to the seeded Default workspace is the instance-level admin
  # credential (the Cloud control plane's stored per-instance token, "fleet
  # support"); only a token bound to ANOTHER workspace is a tenant's credential.
  defp instance_admin_binding?(bound) do
    case Tenancy.get_default_workspace() do
      %{id: ^bound} -> true
      _ -> false
    end
  end

  defp fetch_label(%{"label" => label}, _email) when is_binary(label) and label != "" do
    label
  end

  defp fetch_label(_, email), do: "app:" <> email

  defp fetch_dataset(%{"dataset" => dataset}) when is_binary(dataset) and dataset != "",
    do: dataset

  defp fetch_dataset(_), do: "production"

  # A NAMED dataset is a binding the caller asked for (task-4418b517649a58ce);
  # the "production" fallback above is a default, never a binding. `nil`, not
  # `false`, when absent, so an unbound app token reads exactly like every row
  # minted before the column existed.
  defp dataset_named?(%{"dataset" => dataset}) when is_binary(dataset) and dataset != "",
    do: true

  defp dataset_named?(_), do: nil

  defp unprocessable(conn, message) do
    conn
    |> ErrorResponse.emit_fields(:unprocessable_entity, %{code: "unprocessable", message: message})
  end

  # The list filter reuses the mint's OWN email discipline (trim, non-empty,
  # must contain "@") so a caller cannot narrow by a shape the mint would never
  # have produced — one convention, not two.
  defp list_email_filter(%{"email" => email}) when is_binary(email) do
    case String.trim(email) do
      "" ->
        {:error, "email must be a non-empty string"}

      trimmed ->
        if trimmed =~ "@",
          do: {:ok, [email: trimmed]},
          else: {:error, ~s(email must look like an address)}
    end
  end

  defp list_email_filter(%{"email" => _}), do: {:error, ~s("email" must be a string)}
  defp list_email_filter(_), do: {:ok, []}

  # One row. The raw secret is never stored (only `token_hash`) and the hash is
  # not returned either — an enumerate route must not hand out anything
  # replayable.
  #
  # This took a `filtered?` second argument and nil-ed `label` unless the caller
  # had supplied the address. That branch is gone with the redaction it served
  # (task-aa07355fa8a53355): every row reaching here is in a workspace the
  # bearer administers, so `label` is the real one. A `nil` label now means the
  # ROW has none, which is the statement the old shape could not make.
  defp app_token_json(token) do
    %{
      id: token.id,
      label: token.label,
      permissions: token.permissions || [],
      dataset: token.dataset,
      workspace_id: token.workspace_id,
      revoked_at: token.revoked_at,
      inserted_at: token.inserted_at
    }
  end

  # A dataset-bound admin token on a workspace-level read: observed or refused
  # (`DatasetBoundAdminReads`). Declared at the end so no line above moves
  # (line-cited anchors stay true); a controller plug runs before the action
  # wherever it is declared.
  plug(BarkparkWeb.Plugs.DatasetBoundAdminReads, [surface: "tokens"] when action in [:index])

  # A dataset-bound admin token on a workspace-level write: observed or refused
  # (`DatasetBoundAdminWrites`). Declared at the end so no line above moves.
  plug(
    BarkparkWeb.Plugs.DatasetBoundAdminWrites,
    [surface: "tokens_write", own_token_param: "id"]
    when action in [:create, :create_member, :delete, :delete_by_id]
  )
end
