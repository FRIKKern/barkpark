<!-- doc-tier: agent | canonical-for: core-auth-model | budget: 4000tok -->
# User accounts, sessions, MFA, encryption & visibility

Core auth adds user accounts, sessions, MFA, field encryption, redaction,
and row ownership. Without encrypted, private, or owner-scoped fields, reads
and writes are byte-identical to tokens-only Barkpark. See [Auth & roles](auth.md).

## User accounts

`Barkpark.Accounts` owns users. `register_user/1` hashes the password with
**argon2** (`Argon2.hash_pwd_salt`, NIF) and never stores the plaintext —
`hashed_password` starts `$argon2`. `get_user_by_email_and_password/2` verifies
in constant time (a dummy hash check for unknown emails defeats timing oracles).
Emails are lower-cased on write; duplicates are rejected by a unique constraint.

Email confirmation and password reset run through single-use, context-bound
tokens (`build_email_token/2` with context `"confirm"` / `"reset"`): a confirm
token cannot drive a reset, and consuming a token invalidates it. A consumed
reset revokes all live sessions. `POST /v1/auth/reset` reports the actual count
as `{ok: true, sessionsRevoked: n}` (`AuthController`, PDS-D503). Reset also
deletes the user's passkeys and social links and revokes their personal API
tokens (`Privacy.strip_added_credentials!/1`, ruling #13). Unowned tokens,
including Barkpark Cloud's credential, survive. `POST /v1/auth/tokens` requires
`current_password` in the body or MFA within the session's step-up window.
Otherwise it returns 401 `reauth_required`.

Scoped `POST /v1/members` returns `202 {invitation}` for confirmed accounts.
Invitees list with `GET /v1/auth/invitations`, gain a seat on
`POST /v1/auth/invitations/:id/accept`, and decline with
`DELETE /v1/auth/invitations/:id`. Admins list and withdraw at scoped
`/v1/invitations`. New or unconfirmed accounts gain seats immediately.
Reclaiming an unconfirmed account replaces its password, deletes sessions,
and sends no mail. The `201` includes `reclaimed: true` and
`account_reclaimed`. To preserve a seeded password, confirm first with
`mix barkpark.user.confirm <email>` or
`bin/barkpark eval 'Barkpark.Release.confirm_email("<email>")'` in a release,
or seat with `keep_password: true` (`bp workspace member-add <email>
--keep_password`): the operator vouches for the address, the account is
confirmed and seated, and the `201` says `password_kept: true`. Only an admin
token the operator allowlist admits may send it; others get
`403 required: platform_operator`.

Without mail, an operator signs a person in with
`POST /v1/auth/login-links {email}` (`bp auth login-link <email>`). It
returns a one-time `/auth/magic/<token>` URL to hand over. The token is the
magic-link `login` token: single-use, 15 minutes, bound to the account,
stored as its hash. The landing is kept out of the request log and still
asks for the account's second factor. Same gate as `keep_password`;
`409 account_unconfirmed` until the account is seated or confirmed.
Only the owner can rotate a user-owned token (`403 owner_only`). Admins can revoke it.
For users in multiple workspaces, PAT minting requires a `workspace` slug or
ID. A `422 workspace_required` lists the choices.

For CI, mint a workspace admin seat with `POST /v1/auth/tokens` and
`seat: "admin"`. Send a workspace slug or ID you administer, a non-blank
`name`, and either `ttl_seconds` or ISO-8601 `expires_at` within 90 days.
The same session step-up applies. The mint writes a
`workspace_admin_token_minted` audit event in that workspace.

## Sessions

`Barkpark.Accounts.UserSession` is the login bearer, separate from API tokens.

- **Hash-at-rest.** Only `token_hash` (SHA-256, lowercase hex) is stored; the
  plaintext is returned once at mint and is unrecoverable.
- **Absolute expiry.** `expires_at` bounds lifetime (default 30 days,
  `default_validity_days/0`). `verify_user_session_token/1` enforces
  `is_nil(expires_at) or expires_at > now` — the only expiry check on the read
  path.
- **Liveness.** `last_used_at` is refreshed on every successful verify.
- **A bearer too.** The `/v1/auth/login` token works as `Authorization: Bearer`
  on the data API. `x-requested-with` (CSRF) guards the session COOKIE only;
  `OptionalSessionToken` records `:current_user_via` so the hard gate can tell.
  `GET /v1/auth/token` answers a session bearer with `kind: "session"` and every
  seat (`can.read/write/publish/admin`, `publish` = `write`). A member seat
  writes, as in LiveView Studio; a member's self-minted PAT stays `["read"]`
  (`Auth.max_pat_permissions_for_role/1`, a minting policy). The scoped
  listen and presence streams take it too, from a member only and as the
  bearer only (`RequireTokenOrMemberSession`); listen re-checks the session
  and the seat mid-stream. The flat listen stays API-token only. The switcher's
  lists (`GET /api/workspaces`, `…/projects`, `…/datasets`) take it too, as the
  bearer, listing only what its user is seated in.
- **Kill switch.** `revoked_at` is set by `revoke_user_session_token/1`
  (single logout) and `revoke_all_user_sessions/1` (sign-out-everywhere).

### Expiry predicates (pure, opt-in)

`UserSession` exposes pure predicates for a future hardened verify path:

| Function | Meaning |
|---|---|
| `expired?(session, now \\ utc_now)` | absolute `expires_at` has passed (`nil` ⇒ never) |
| `idle_expired?(session, now)` | idle past `idle_timeout_seconds/0` measured from `last_used_at` |
| `active?(session, now)` | not revoked AND not expired AND not idle-expired |
| `idle_timeout_seconds/0` | idle window in seconds, or `nil` when disabled |

Idle logout is disabled. `idle_timeout_seconds/0` returns `nil`, so
`idle_expired?/2` returns `false`. Enforcing idle expiry in
`verify_user_session_token/1` could evict valid sessions and requires review.

### Login rate-limit

The router's `:user_auth` pipeline runs `BarkparkWeb.Plugs.RateLimit` by
client IP before `/v1/auth/*` handlers. Browser form POSTs to `/login/account`,
`/login/mfa`, `/login/reset`, and `/login/magic` share the same 60 writes
per IP per minute through `:browser_auth_write_meter`. Sign-in pages are unmetered.

## MFA (TOTP)

TOTP enrolment is a two-step confirm: `mfa_enroll` returns a secret, `mfa_verify`
confirms it with a current six-digit code before MFA is armed. The secret is
**encrypted at rest** via the field-encryption envelope (below), never stored in
the clear. Enrolment also issues one-time **recovery codes** — single-use
fallbacks accepted by `auth.login`'s `recovery_code` when the authenticator is
unavailable. `mfa_disable` (SDK `client.auth.disableMfa(password)`)
turns MFA off; it needs the account password and clears the secret + recovery codes.
Every door that re-checks the current password (erase, password change, TOTP
enrol/verify/disable, passkey add/remove, Studio's erase form) shares one
per-user budget, `Accounts.reauthenticate/2`: five attempts, refilled at one a
minute. Past it even the right password gets `429 reauth_rate_limited`.

### Studio sign-in rides these accounts

Studio's `GET /login` uses `POST /login/account` and `/login/mfa` for email,
password and TOTP or recovery. Studio issues the same user session as the API.
OIDC and SAML redirect HTML callers to Studio and return JSON to API callers.

SAML start sets a five-minute binding cookie. The ACS matches the signed
assertion to that request. `/v1/auth/saml/:slug/finish` takes a 60-second handle
and checks the cookie before signing in. Concurrent SAML starts in one browser
replace the cookie. The earlier tab gets a 401.

IdP-initiated sign-in sets the binding cookie at the ACS. Existing connections
keep it enabled. New connections default to off. Ops can set
`allow_idp_initiated` on the connection via IEx.

Studio uses user-type memberships (`Tenancy.Auth.authorize/3`). Flat admin
surfaces accept Default-workspace owners and admins. API-token paste and
login tickets serve machine callers. **Production Studio requires sign-in.**
`config :barkpark, :public_demo_studio` enables the anonymous Default-workspace
demo (dev/test true; prod opt-in via `BARKPARK_PUBLIC_DEMO_STUDIO=1`).
Otherwise anonymous browsers go to `/login`. Published papers stay public.

The machine path is the one-click login ticket (dwb-7):
`POST /v1/auth/login-tickets` (bearer) mints a single-use 60s ticket bound
to that raw token, and `GET /login/ticket/:t` consumes it atomically (one
winner), sets `session["api_token"]` and redirects to `/studio`.
Unknown/used/expired are indistinguishable (no oracle); the response is
`no-store` + `no-referrer`. See `BarkparkWeb.LoginTicketController`.
The `email` form (signs in AS that account and seats it Default owner) needs
`admin` and, once the operator allowlist is armed, a bearer it names
(`403 required: platform_operator`); a Cloud-managed box that arms it lists
Cloud's credential id in `BARKPARK_OPERATOR_TOKEN_IDS` (ruling #6, 2026-10-03).

Browser password-reset rides the same email tokens as the JSON flow:
`GET|POST /login/reset` ("Forgot password?", anti-enumeration — always the
same confirmation) and `GET|POST /auth/reset/:token` (the emailed link's
landing page; render never consumes the token, only submit verifies it).
Magic-link (passwordless) is the same shape: `GET|POST /login/magic`
(request, anti-enumeration) + `GET /auth/magic/:token` (consume →
`user_session`). Both browser landings are the emailed URLs of the JSON flow.
Magic-link consume takes the **same second-factor step as password
login** (`complete_sign_in/3`): a TOTP-armed user gets `/login/mfa`, an
org-governed factor-less user is blocked — magic-link is never a 2FA bypass
(the JSON `/magic-login` still issues directly; the browser surface is the
hardened one).
On a cloud-managed instance, `BARKPARK_CLOUD_URL` (→ `:cloud_login_url`)
puts a **Log in with Barkpark Cloud** button on `/login`: it deep-links to
`<cloud>/#/instance-login?url=<own-origin>`; the cloud SPA matches the
origin against the signed-in user's own fleet and rides the existing
studio-link mint back to `/login/ticket/:t` — the href carries no secret
and authorization stays on the cloud route. Unset → no button.
An external Studio (barkpark-studio) signs in the same way server-side: Cloud's
`/studio-signin` checks team membership and an exact callback allowlist
(`bp barkparks studio-callback add`), the box mints a `purpose: "exchange"`
ticket (audience + PKCE S256), and the Studio's server trades it at
`POST /v1/auth/login-tickets/exchange` for a login session. No door takes
another's ticket; only the Default workspace is ever seated.
Or the instance's OIDC: a start with `return_to` on a `BARKPARK_STUDIO_SSO_ORIGINS`
origin, `state` and PKCE gets a `purpose: "sso"` ticket for `/v1/auth/sso/exchange`.
`bp login --sso` returns to `http://127.0.0.1:<port>/callback` (RFC 8252,
unlisted), audience `bp-cli`.

### Org-wide required MFA (opt-in overlay)

`organizations.require_mfa` (default false; admin-portal toggle) forces factor
enrolment. **Governing rule: ANY-org-requires → enforce (strictest-wins)** — a
user is governed by every org reachable via their user-type workspace
memberships (`Tenancy.org_requires_mfa_for_user?/1`); one requiring org is
enough, a laxer org grants no bypass, org-less workspaces never govern. A
governed, factor-less user still logs in (the body adds
`mfa_enrolment_required: true`) but the session surface answers
`403 mfa_enrolment_required` except `/me`, `/logout`, and the TOTP/passkey
enrolment endpoints (`RequireOrgMfaEnrolment` in the `:require_user` pipeline).
Enrolling any factor opens the gate. Flag unset everywhere → byte-identical.
An enrolled governed user must PRESENT the factor at sign-in (owner ruling
#14, `SessionIssuer.org_factor_required?/2`): password and magic-link
sign-ins need the TOTP code, a passkey-only member signs in at the passkey
door, and a social sign-in (which carries no factor) is refused with 401
`mfa_required` naming those doors.

## Field encryption (at rest)

`Barkpark.Crypto.FieldCipher` wraps a value in an AES-256-GCM envelope
`%{"_bpenc" => 1 | 2, "k" => version, "v" => base64}`. The DEK scope is the GCM AAD;
content fields encrypt under scope `"dataset:" <> dataset`. `DataKeys` manages
the active DEK, versioned rotation, and rewrap. A content write seals version 2,
whose AAD also binds the type, the published doc id and the top-level field, so
an envelope copied to another document or field is refused (422
`validation_failed`). Version 1 (bare scope) envelopes still decrypt; a clone
re-seals for its own id.

**Ciphertext-at-rest is never auto-decrypted on read.** Normal reads — search,
drafts, broadcasts, export — keep ciphertext and never see plaintext.
Decryption is an explicit, privileged `Content.reveal_fields/..` call only.
Encrypting an already-encrypted envelope is a no-op (idempotent).

## Field visibility (redaction)

Visibility redaction has ONE chokepoint: `Barkpark.Content.Envelope.render/3`
(and `render_many/3`) — `@canonical capability:visibility-redaction`. Every read
surface (REST query, search, share-link, history, reference expansion) threads
its caller through here, so a `private` / `owner_only` / allowlisted field is
dropped before it can leave the system. Contract:

- `caller_context == nil` ⇒ no redaction (internal/writer paths carry the full
  doc by design).
- `caller_context.is_admin` ⇒ no redaction (admins see all; ciphertext is still
  NOT decrypted here).
- any other caller ⇒ encrypted-ciphertext fields are dropped (encrypted ⇒
  **private by default**), and declared `private` / `readable_by` fields drop
  unless the caller is authorized.

Redaction extends to the query itself: **filtering or ordering on a field the caller can't read returns `422 forbidden_field`** (`Errors.to_envelope/2`), not a silent empty page — otherwise filter/sort would be an oracle to binary-search or sort by a hidden field's value even though the body is redacted.

With no encrypted values and no visibility metadata, output is byte-identical to
the legacy `render/1`.

## Ownership (row-level)

`owner_scoped` field types let a document carry an owner principal; a non-admin
caller sees only rows they own on the surfaces threaded through the visibility
chokepoint. Like everything above it is opt-in: declare nothing and ownership is
inert. Ruling #9 (2026-10-03): a token with `owner_user_id` (PAT) acts as that
user (service tokens keep see-all), updates keep the stored owner, Studio
account sockets act as the signed-in user, and history/restore follow the
document's owner rule.

## HTTP surface & manifest

Routes (`api/lib/barkpark_web/router.ex`, `/v1/auth/*`):

| Verb | Method · Path | Tier | Gate |
|---|---|---|---|
| register | POST `/v1/auth/register` | none | `:user_auth` |
| login | POST `/v1/auth/login` | none | `:user_auth` |
| verify-email | POST `/v1/auth/verify-email` | none | `:user_auth` |
| request-reset | POST `/v1/auth/request-reset` | none | `:user_auth` |
| reset | POST `/v1/auth/reset` | none | `:user_auth` |
| me | GET `/v1/auth/me` | read | `:require_user` |
| logout | DELETE `/v1/auth/logout` | read | `:require_user` |
| mfa-enroll | POST `/v1/auth/mfa/enroll` | read | `:require_user` |
| mfa-verify | POST `/v1/auth/mfa/verify` | read | `:require_user` |
| mfa-disable | POST `/v1/auth/mfa/disable` | read | `:require_user` |

These appear in the capabilities manifest under the `auth` noun
(`Barkpark.Plugins.Capabilities`, `source: "core"`). The 5 public verbs are
tier `none` (an anonymous caller can discover login); the 5 session-gated verbs
are tier `read` (existence-hidden from anon, shown to any authenticated caller).

**Discovery only, not bp execution.** The session-gated verbs require a USER
session (`RequireUserSession`), not an `api_token`. `bp` authenticates with an
api_token and cannot drive a user-session verb — these are surfaced in the
manifest for documentation/discovery, not for `bp` execution.

> Manifest note: the Go golden fixtures under `docs/cli/fixtures/` are a frozen
> curated SUBSET that already omits some core nouns, so the `auth` noun does not
> require a fixture regen. If a future contract test round-trips the LIVE
> manifest against those fixtures, regenerate to include the `auth.*` commands.
