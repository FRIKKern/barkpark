defmodule BarkparkWeb.LiveAuth do
  @moduledoc """
  `on_mount` hooks for LiveView auth.

  ## Hooks

    * `:admin` — requires the `"admin"` permission. Used by `/studio/settings`
      and any LiveView that exposes plugin-secret reveal/audit, schema CRUD,
      or other privileged surfaces.

    * `:scoped_admin` — the TARGET-workspace admin gate for the scoped admin
      live_sessions (`/w/:workspace_slug/...` — connectors W26, D219-D222).
      `:admin` above answers a GLOBAL question (token permissions[] / the
      Default-workspace role), which is the wrong question on a scoped URL:
      a flat-global-admin principal that is only a MEMBER of workspace B
      could mount B's scoped admin LiveViews (the W24-proven escalation).
      This hook resolves the workspace FROM THE URL PARAMS — the same
      workspace the page writes to — and requires an owner/admin membership
      role THERE (`Tenancy.Auth.workspace_admin?/2`), for token and user
      principals alike. Fail-closed on a missing/unknown slug or a
      non-admin role. The dev browser token stays instance-root (nil
      outside `:dev`), so the local self-hosted host is unaffected.

    * `:ops` — requires the `"ops"` *or* `"admin"` permission (Phase 8 WI5).
      Used by the `/admin/bokbasen` operations console. Admin tokens
      retain ops capabilities; this is purely an *additive* role so a
      future operator persona can be granted publish-ops access without
      exposing the full admin surface (settings reveal, schema CRUD).

    * `:require_org_mfa` — org-require-MFA on the LiveView surface
      (era-w8-sso-mfa-binding), defence-in-depth behind the session-mint
      chokepoints: a `user_session` cookie resolving to a user who is
      governed by a `require_mfa` org and has NO factor enrolled is halted
      to `/login` with enrolment guidance — carrying the requested Studio
      destination as a validated `?return_to=` when there is one
      (era-bl-mfa-returnto-parity), so enrolling and signing in lands on
      the deep link the notifier email pointed at rather than `/studio`.
      Covers cookie reuse — a session
      minted before the org flipped `require_mfa` on, or the deliberately
      flagged `POST /v1/auth/login` enrolment session (which the API
      surface gates via `RequireOrgMfaEnrolment`, but LiveViews never ran
      a plug). Anonymous and api_token-only sessions pass untouched — the
      other hooks own those gates — and an undecidable `user_session` is
      already treated as logged out by `user_from_session/1` (fail
      closed). Runs in the scoped + admin + plugin Studio live_sessions
      (router.ex).

  Both hooks resolve the browser credential via `Barkpark.Auth.
  resolve_session_credential/2`, which tries `session["api_token_session"]`
  (a revocable session row, ruling #16 rework half, task-57f23825b18ab55d)
  then falls back to the legacy `session["api_token"]` raw bearer for one
  release, and halt with a redirect to `/studio` on failure.

  Tests inject the session token with `Plug.Test.init_test_session/2`.

  Browser sessions are bootstrapped at `GET /login` (see
  `BarkparkWeb.SessionController`), where a human pastes their raw API
  token. The controller mints a `Barkpark.Auth.TokenSession` and stores only
  its opaque id under `session["api_token_session"]`. `POST /logout` deletes
  that row, disconnects its LiveViews, and clears the session.

  A failed `on_mount` redirects to `/studio` with an error flash. To
  recover, the user navigates to `/login` and pastes a valid token.
  """

  import Phoenix.LiveView
  import Phoenix.Component, only: [assign: 3]

  use Gettext, backend: BarkparkWeb.Gettext

  alias Barkpark.Auth
  alias BarkparkWeb.Studio.ReturnTo
  alias BarkparkWeb.StudioLocale

  # A chat-session deep link (`/studio/chat/:id`) — the shape the notifier emails
  # point at (charter D69). ONLY these earn a `return_to` round-trip; the bare
  # `/studio/chat` new-chat landing (no resource to return to) and every other
  # admin surface keep the `/studio` funnel, so the gate suite stays byte-stable.
  @chat_deep_link ~r{^/studio/chat/[^/?#]+$}

  def on_mount(hook, params, session, socket)
      when hook in [:admin, :scoped_admin, :ops, :fetch_api_token] do
    {socket, credential} = resolve_browser_credential(session, socket)

    cond do
      tasks_scoped?(credential) or tasks_scoped?(dev_credential()) ->
        put_denial_locale(params, session)
        refuse_tasks_token(socket)

      credential == :error and connected?(socket) and
        not blank?(session["api_token_session"]) and is_nil(user_from_session(session)) ->
        put_denial_locale(params, session)
        signed_out(socket)

      true ->
        mount(hook, params, session, socket, credential)
    end
  end

  def on_mount(:require_org_mfa, _params, session, socket) do
    case user_session_from_session(session) do
      # A session born from the IdP's MFA (`idp_mfa`) stands in for a factor.
      {_user, %{idp_mfa: true}} ->
        {:cont, socket}

      {%Barkpark.Accounts.User{} = user, _session} ->
        if BarkparkWeb.SessionIssuer.org_mfa_enrolment_blocked?(user) do
          {:halt,
           socket
           |> put_flash(:error, BarkparkWeb.SessionIssuer.org_mfa_enrolment_message())
           |> redirect(to: mfa_denial_target(socket))}
        else
          {:cont, socket}
        end

      _ ->
        {:cont, socket}
    end
  end

  @doc """
  True when a resolved credential is a `["read","tasks"]` builder token
  (gh-36514). Such a token never gets a Studio socket: the reader arm would let
  it write comments and readerWrites types, which the HTTP clamp refuses. A
  session minted before `/login` refused it, and a dev token that is one, are
  both caught here.
  """
  @spec tasks_scoped?(term()) :: boolean()
  def tasks_scoped?({:ok, token, _raw}), do: BarkparkWeb.Plugs.TasksScope.scoped?(token)
  def tasks_scoped?(_credential), do: false

  @doc "The dev fallback credential, without the socket subscription."
  def dev_credential, do: Auth.resolve_session_credential(nil, dev_browser_token_fallback())

  @doc "Halt a mount that carries a builder token, and say why."
  def refuse_tasks_token(socket) do
    {:halt,
     socket
     |> put_flash(:error, BarkparkWeb.Plugs.TasksScope.studio_refusal())
     |> redirect(to: "/login")}
  end

  defp mount(:admin, params, session, socket, credential) do
    authorize(socket, session, credential, ["admin"], fn ->
      put_denial_locale(params, session)
      gettext("Admin access required")
    end)
  end

  # W26 (charter D219-D222) — authorize against the workspace IN THE URL, not a
  # flat/Default-pinned one. The membership ROLE in the target workspace is the
  # grant for BOTH principal arms (`workspace_admin?/2`, role-only — NOT
  # `authorize/3(:admin)`, whose token arm folds global permissions back in and
  # would reopen the hole). Fronts the `:scoped_plugin_admin` and
  # `:scoped_admin_studio` live_sessions (router.ex); the flat sessions and the
  # global-registry `:scoped_admin_studio_dataset` stay on `:admin`.
  #
  # The decision is RE-RUN on every live patch that moves the URL to another
  # workspace (r4a LiveView authz sweep). `on_mount` runs once per socket, but a
  # client may `live_patch` to any URL that routes to the SAME LiveView in the
  # SAME live_session — and `/w/:workspace_slug/...` is a param of that route.
  # Without the hook an owner/admin of workspace A (any workspace; they can
  # create their own) who is a plain member of B mounted `/w/A/.../settings`
  # and patched to `/w/B/.../settings`: `LiveScope` re-checks READ for B and
  # passes, so the page ran as an admin page for B (B's settings, B's chat
  # sessions). The hook attaches here, FIRST in the on_mount chain, so it runs
  # before `LiveScope`'s own handle_params hook and before the LiveView's.
  defp mount(:scoped_admin, params, session, socket, credential) do
    case scoped_target_workspace(params) do
      %{id: _} = ws ->
        case scoped_admin_authorize(socket, session, ws, credential) do
          {:cont, socket} -> {:cont, arm_scoped_admin_reauth(socket, session, ws)}
          halted -> halted
        end

      nil ->
        scoped_admin_deny(socket, session)
    end
  end

  defp mount(:ops, params, session, socket, credential) do
    authorize(socket, session, credential, ["ops", "admin"], fn ->
      put_denial_locale(params, session)
      gettext("Operator access required")
    end)
  end

  defp mount(:fetch_api_token, _params, session, socket, credential) do
    session_id = session["api_token_session"]
    legacy_raw = session["api_token"]
    explicit_present? = Auth.session_credential_present?(session_id, legacy_raw)

    # Server-only provenance: a failed/revoked effective credential must not be
    # indistinguishable from a genuinely anonymous Studio mount. This includes
    # both an explicit session credential and the configured dev-browser
    # fallback. Most public Studio remains intentionally open in demo posture,
    # but a reconnect that still attempts an invalidated bearer may never
    # inherit that authority. The dev fallback is only even TRIED when no
    # explicit session credential was presented — a presented-but-dead
    # explicit credential must not silently fall through to it.
    token_credential_present? =
      explicit_present? or
        (is_binary(dev_browser_token_fallback()) and dev_browser_token_fallback() != "")

    socket =
      socket
      |> assign(:current_user, user_from_session(session))
      |> assign(:api_token_credential_present?, token_credential_present?)
      |> arm_session_teardown(session)

    {socket, resolved} =
      if explicit_present?, do: {socket, credential}, else: resolve_dev_credential(socket)

    {:cont, socket} =
      case resolved do
        {:ok, api_token, raw} ->
          {:cont,
           socket
           |> assign(:api_token, api_token)
           |> assign(:api_token_raw, raw)}

        :error ->
          {:cont,
           socket
           |> assign(:api_token, nil)
           |> assign(:api_token_raw, "")}
      end

    # Whether this viewer passes the `:ops` gate, once per mount, so the
    # Studio chrome can leave out the links that gate refuses
    # (task-f859c5f7f3a0f9f5).
    {:cont,
     assign(
       socket,
       :ops_access?,
       ops_access?(socket.assigns[:api_token], socket.assigns[:current_user])
     )}
  end

  @doc false
  def resolve_browser_credential(session, socket) do
    session_id = session["api_token_session"]
    # Subscribe before verifying so a concurrent logout either reaches this
    # process or has already deleted the row when verification runs.
    socket = arm_token_session_teardown(socket, session_id, session["api_token"])
    watch_bearer(socket, browser_credential(session))
  end

  defp browser_credential(session) do
    Auth.resolve_session_credential(session["api_token_session"], session["api_token"])
  end

  # studio-user-login: resolve the account session (`user_session` cookie,
  # minted by /login/account or an SSO callback) to its User — the principal
  # LiveScope's membership gate accepts. nil when absent/invalid.
  defp user_from_session(session) do
    case user_session_from_session(session) do
      {user, _session} -> user
      nil -> nil
    end
  end

  defp user_session_from_session(session) do
    case session["user_session"] do
      raw when is_binary(raw) and raw != "" ->
        case Barkpark.Accounts.verify_user_session(String.trim(raw)) do
          {%Barkpark.Accounts.User{}, _} = found -> found
          _ -> nil
        end

      _ ->
        nil
    end
  end

  # In dev, Studio gets the seeded token automatically — media upload and the
  # :admin/:ops gates all fall back to it — so the host never needs a separate
  # /login step. Production always requires POST /login.
  #
  # THE CONFIG KEY IS THE SWITCH, NOT `Mix.env()`. `:dev_browser_token` is set
  # in exactly one place, `config/dev.exs` — never in config.exs, prod.exs,
  # test.exs or runtime.exs. So test stays fail-closed (the anonymous-403
  # contract tests depend on that) and a release never carries the key at all,
  # because dev.exs is not loaded into one. This is the idiom the sibling
  # conn-pipeline arm has always used:
  # `BarkparkWeb.Plugs.OptionalSessionToken.token_from_dev_config/0` reads the
  # key bare, with no env guard, and its moduledoc states the same reasoning.
  #
  # gh-8461 — DO NOT REINTRODUCE A RUNTIME `Mix.` CALL HERE. The previous
  # `if Mix.env() == :dev` raised, in an OTP release:
  #
  #     ** (UndefinedFunctionError) function Mix.env/0 is undefined
  #        (module Mix is not available)
  #
  # Mix is a build-time tool; `mix release` does not ship it (see
  # `cloud/lib/barkpark_cloud/release.ex`, whose moduledoc says so outright).
  # `resolve_dev_credential/1` calls this in every environment, so
  # every `:admin`/`:ops`/`:scoped_admin` Studio mount 500'd in the Docker image
  # while both `mix phx.server` paths — local dev AND the Hetzner systemd prod
  # box, which runs `mix phx.server`, not a release — never saw it. That split
  # is why it went unseen from 827a3e90f0 (2026-05-25) until an outsider running
  # the container image reported it on 2026-07-31. `ReleaseSafetyTripwireTest`
  # now fails on any runtime `Mix.*` call from a release-reachable module.
  defp dev_browser_token_fallback do
    case Application.get_env(:barkpark, :dev_browser_token) do
      raw when is_binary(raw) and raw != "" -> raw
      _ -> nil
    end
  end

  # Dev token first: the host running Barkpark locally always gets
  # admin+ops, even if the browser is carrying a stale/insufficient
  # session credential from earlier manual testing. In non-dev envs
  # `dev_browser_token_fallback/0` is nil, so this is a no-op there and
  # the real session credential (or the user_session path) decides.
  # OWNER RULING 2026-10-03 #2, the LiveView twin of `RequireAdmin`: the
  # `:admin` gate (flat admin LiveViews: settings, plugin settings, …) also
  # needs the token's holder to still have admin authority where it acts — a
  # demoted or removed seat no longer opens them. The `:ops` gate is untouched.
  defp admin_seat_ok?(["admin"], api_token),
    do: BarkparkWeb.Plugs.RequireAdmin.admin_seat?(%{assigns: %{}}, api_token)

  defp admin_seat_ok?(_allowed_perms, _api_token), do: true

  # task-7efa49ea242a3e04 — `:admin`/`:ops` run FIRST in the on_mount chain,
  # before `StudioChrome.on_mount` ever sets the workspace locale, so a
  # denial flash from either hook used to be hardcoded English for every
  # member regardless of their workspace's language. Both hooks also front
  # some `/w/:workspace_slug/...` live_sessions (`:scoped_plugin_ops`,
  # `:scoped_admin_studio_dataset`, router.ex) alongside the pure-global ones
  # (`/studio/settings`), so `scoped_target_workspace/1` — the SAME resolver
  # `:scoped_admin` uses — is tried first; a route with no workspace_slug
  # param (and the actual authorization decision in `authorize_user/3`,
  # unchanged, still checks the DEFAULT workspace, not this one) takes the
  # locale of the caller's OWN workspace — the one `ScopeResolver` lands them
  # in, which is where the denial redirect sends them (task-d8e3d76ad251bf73:
  # an nb member opening /studio/tickets was told "Admin access required" in
  # Default's English). Default answers only when nothing resolves (anonymous,
  # or no membership).
  #
  # Called from the denial flash builder, so this runs only on a denial: an
  # admin who passes pays for no extra lookup.
  defp put_denial_locale(params, session),
    do: put_caller_locale(scoped_target_workspace(params), session)

  # The denial speaks the URL workspace's language only to a member of it.
  # Anyone else gets their own workspace's language, for a real slug and for
  # one that names nothing alike: the flash used to tell a caller with no seat
  # whether a slug exists, and its language (task-ef77135faa4cff66).
  defp put_caller_locale(target, session) do
    principal = denial_principal(session)

    ws =
      if target && Barkpark.Tenancy.Auth.member?(principal, target.id),
        do: target,
        else: BarkparkWeb.Studio.ScopeResolver.resolve_workspace(principal)

    StudioLocale.put(ws)
  end

  # The same precedence `ScopeResolver.principal/1` uses: a verified session
  # token wins over the account session.
  defp denial_principal(session) do
    case browser_credential(session) do
      {:ok, api_token, _raw} -> api_token
      _ -> user_from_session(session)
    end
  end

  defp authorize(socket, session, credential, allowed_perms, denial_flash) do
    {socket, dev_credential} = resolve_dev_credential(socket)
    candidates = [dev_credential, credential]

    granted =
      Enum.find_value(candidates, fn
        {:ok, api_token, _raw} ->
          if token_grant?(allowed_perms, api_token), do: api_token

        :error ->
          nil
      end)

    case granted do
      nil ->
        authorize_user(socket, session, denial_flash)

      api_token ->
        {:cont, assign(socket, :api_token, api_token)}
    end
  end

  @doc false
  def resolve_dev_credential(socket) do
    watch_bearer(socket, Auth.resolve_session_credential(nil, dev_browser_token_fallback()))
  end

  defp watch_bearer(socket, {:ok, %Auth.ApiToken{id: id} = token, _raw} = credential) do
    topic = BarkparkWeb.UserSocket.disconnect_topic(id)
    watched = Map.get(socket.assigns, :watched_bearer_topics, [])

    if connected?(socket) and topic not in watched do
      Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)

      # Revocation can commit between the initial verification and the
      # subscription. Once subscribed, any later revocation reaches the view.
      if Auth.token_live?(token) do
        socket =
          socket |> assign(:watched_bearer_topics, [topic | watched]) |> ensure_teardown_hook()

        {socket, credential}
      else
        Phoenix.PubSub.unsubscribe(Barkpark.PubSub, topic)
        {socket, :error}
      end
    else
      {socket, credential}
    end
  end

  defp watch_bearer(socket, :error), do: {socket, :error}

  defp arm_token_session_teardown(socket, session_id, legacy_raw) do
    with true <- connected?(socket),
         nil <- socket.assigns[:token_sign_out_topic],
         topic when is_binary(topic) <- Auth.TokenSession.sign_out_topic(session_id, legacy_raw) do
      socket.endpoint.subscribe(topic)

      socket
      |> assign(:token_sign_out_topic, topic)
      |> ensure_teardown_hook()
    else
      _ -> socket
    end
  end

  # The ACCOUNT-session twin (task-807307d827255d7e): logout, "sign out
  # everywhere" and SAML single logout revoke `user_sessions` rows, and
  # `Barkpark.Accounts` broadcasts "disconnect" on each revoked row's topic.
  # Subscribe a connected socket that was mounted on a live account session,
  # and route the broadcast through the same teardown hook. Idempotent.
  defp arm_session_teardown(socket, session) do
    with true <- connected?(socket),
         false <- Map.get(socket.assigns, :session_teardown_armed?, false),
         raw when is_binary(raw) and raw != "" <- session["user_session"],
         sid when is_binary(sid) <- Barkpark.Accounts.live_session_id(raw) do
      Phoenix.PubSub.subscribe(
        Barkpark.PubSub,
        BarkparkWeb.UserSocket.session_disconnect_topic(sid)
      )

      socket
      |> assign(:session_teardown_armed?, true)
      |> ensure_teardown_hook()
    else
      _ -> socket
    end
  end

  # One handle_info hook serves both the token and the session topics.
  defp ensure_teardown_hook(socket) do
    if Map.get(socket.assigns, :teardown_hook_attached?, false) do
      socket
    else
      socket
      |> assign(:teardown_hook_attached?, true)
      |> attach_hook(:live_auth_revocation, :handle_info, &revocation_teardown/2)
    end
  end

  # task-7efa49ea242a3e04 — unlike the on_mount denial flashes above, these
  # broadcasts need no locale resolution of their own: `handle_info` runs in the
  # SAME long-lived LiveView process as the `mount`/`handle_params` that got
  # this far, which only happens after `StudioChrome.on_mount` already put
  # the workspace's locale into THIS process's Gettext dictionary. `gettext/1`
  # here reads whatever that earlier call set.
  defp revocation_teardown(
         %Phoenix.Socket.Broadcast{event: "disconnect", topic: "user_socket:user_session:" <> _},
         socket
       ) do
    signed_out(socket)
  end

  defp revocation_teardown(
         %Phoenix.Socket.Broadcast{event: "signed_out", topic: topic},
         %{assigns: %{token_sign_out_topic: topic, api_token: %Auth.ApiToken{}}} = socket
       ) do
    signed_out(socket)
  end

  defp revocation_teardown(
         %Phoenix.Socket.Broadcast{event: "signed_out", topic: topic},
         %{assigns: %{token_sign_out_topic: topic}} = socket
       ),
       do: {:halt, socket}

  defp revocation_teardown(
         %Phoenix.Socket.Broadcast{event: "disconnect", topic: topic},
         socket
       )
       when is_binary(topic) do
    active_topic =
      case socket.assigns[:api_token] do
        %Auth.ApiToken{id: id} when is_binary(id) -> BarkparkWeb.UserSocket.disconnect_topic(id)
        _ -> nil
      end

    cond do
      topic == active_topic ->
        {:halt,
         socket
         |> put_flash(:error, gettext("Your access token was revoked — sign in again"))
         |> redirect(to: "/login")}

      # A view may watch a verified bearer before a workspace gate grants
      # access through a different credential.
      topic in Map.get(socket.assigns, :watched_bearer_topics, []) ->
        {:halt, socket}

      true ->
        {:cont, socket}
    end
  end

  defp revocation_teardown(_msg, socket), do: {:cont, socket}

  defp signed_out(socket) do
    {:halt,
     socket
     |> put_flash(:error, gettext("You were signed out — sign in again"))
     |> redirect(to: "/login")}
  end

  # studio-user-login: the account-session arm of the admin/ops gates. Users
  # carry no permissions[] — the grant is the membership ROLE, and the flat
  # admin surfaces (/studio/settings, /studio/org-admin, /admin/*) operate in
  # the DEFAULT-workspace context (the tenancy contract's flat posture), so
  # the bar is an owner/admin-grade role THERE, checked through the same
  # Tenancy.Auth.authorize/3 chokepoint (:admin action). An org-scoped
  # self-serve admin surface is the separate follow-up.
  defp authorize_user(socket, session, denial_flash) do
    with %Barkpark.Accounts.User{} = user <- user_from_session(session),
         true <- admin_page?(user) do
      {:cont, socket |> assign(:current_user, user) |> arm_session_teardown(session)}
    else
      _ ->
        {:halt,
         socket
         |> put_flash(:error, denial_flash.())
         |> redirect(to: denial_target(socket, session))}
    end
  end

  # ── :scoped_admin (W26) ────────────────────────────────────────────────────

  # The SAME resolver LiveScope calls (live_scope.ex) — one slug→workspace
  # truth, never a second resolver. nil (unknown slug / missing param) is a
  # deny: an unresolvable target workspace can never be authorized against.
  defp scoped_target_workspace(%{"workspace_slug" => slug}) when is_binary(slug) and slug != "",
    do: Barkpark.Tenancy.get_workspace_by_slug(slug)

  defp scoped_target_workspace(_params), do: nil

  # Token arm first (mirrors `authorize/4`): the first candidate that verifies
  # AND holds the grant wins and rides the socket as `:api_token` (LiveScope's
  # read gate + the LVs' per-write re-gates read it). No token grant → the
  # user-session arm decides. The dev fallback is the local host's
  # instance-root credential — exempt from the membership check by design
  # ([[local-dev-host-is-admin]]); `dev_browser_token_fallback/0` is nil
  # outside :dev, so the exemption is inert in test/prod.
  defp scoped_admin_authorize(socket, session, ws, credential) do
    {socket, dev_credential} = resolve_dev_credential(socket)

    granted =
      Enum.find_value([{:dev_root, dev_credential}, {:session, credential}], fn
        {kind, {:ok, api_token, _raw}} ->
          if scoped_admin_grant?(kind, api_token, ws), do: api_token

        {_kind, :error} ->
          nil
      end)

    case granted do
      nil ->
        scoped_admin_authorize_user(socket, session, ws)

      api_token ->
        {:cont, assign(socket, :api_token, api_token)}
    end
  end

  # Same-workspace patches (ChatLive switching sessions, the settings tabs) are
  # the hot path and cost nothing: the URL slug is compared with the slug that
  # was admitted. Only a slug CHANGE re-runs the full gate, with the SAME
  # session the mount used, so the token/user/dev-root arms are identical.
  defp arm_scoped_admin_reauth(socket, session, ws) do
    socket
    |> assign(:scoped_admin_workspace_slug, ws.slug)
    |> attach_hook(:scoped_admin_reauth, :handle_params, fn params, _uri, socket ->
      if params["workspace_slug"] == socket.assigns[:scoped_admin_workspace_slug] do
        {:cont, socket}
      else
        case scoped_target_workspace(params) do
          %{id: _} = target ->
            {socket, credential} = watch_bearer(socket, browser_credential(session))

            case scoped_admin_authorize(socket, session, target, credential) do
              {:cont, socket} ->
                {:cont, assign(socket, :scoped_admin_workspace_slug, target.slug)}

              halted ->
                halted
            end

          nil ->
            scoped_admin_deny(socket, session)
        end
      end
    end)
  end

  defp scoped_admin_grant?(:dev_root, api_token, _ws),
    do: Auth.has_permission?(api_token, "admin")

  # A session token's grant is its membership ROLE in the target workspace —
  # never its global permissions[]. A flat-global-admin token that is only a
  # member (or non-member) of the URL workspace is denied here.
  defp scoped_admin_grant?(:session, %Auth.ApiToken{seat_scope: "workspace_admin"}, _ws),
    do: false

  defp scoped_admin_grant?(:session, api_token, ws),
    do: Barkpark.Tenancy.Auth.workspace_admin?(api_token, ws.id)

  @doc """
  Whether `principal` may open the admin pages: those of workspace `ws`, or without
  one the pages that name no workspace. The mounts above ask this, and so does
  `BarkparkWeb.ChatSenderAccess` for a message that waited: a new rule about who may
  open them goes in here.
  """
  @spec admin_page?(term(), Barkpark.Tenancy.Workspace.t() | nil) :: boolean()
  def admin_page?(principal, ws \\ nil)

  def admin_page?(%Auth.ApiToken{} = token, nil), do: token_grant?(["admin"], token)
  def admin_page?(%Barkpark.Accounts.User{} = user, nil), do: default_workspace_admin?(user)

  def admin_page?(%Auth.ApiToken{} = token, ws),
    do: scoped_admin_grant?(if(dev_root?(token), do: :dev_root, else: :session), token, ws)

  def admin_page?(%Barkpark.Accounts.User{} = user, ws),
    do: Barkpark.Tenancy.Auth.workspace_admin?(user, ws.id)

  def admin_page?(_principal, _ws), do: false

  defp dev_root?(token) do
    case dev_browser_token_fallback() do
      raw when is_binary(raw) -> token.token_hash == Auth.ApiToken.hash_token(raw)
      nil -> false
    end
  end

  # User-session arm: same role-only bar, against the TARGET workspace — a
  # Default-workspace admin who is only a member of the URL workspace is
  # denied, and a legit target-workspace admin needs NO Default role at all
  # (the D207 over-tight lockout this clause also fixes).
  defp scoped_admin_authorize_user(socket, session, ws) do
    with %Barkpark.Accounts.User{} = user <- user_from_session(session),
         true <- admin_page?(user, ws) do
      {:cont, socket |> assign(:current_user, user) |> arm_session_teardown(session)}
    else
      # The TARGET workspace is already resolved here (it is this function's
      # own `ws` argument) — a denied member still gets the denial in THEIR
      # workspace's language, not English, before StudioChrome ever mounts.
      _ -> scoped_admin_deny(socket, session, ws)
    end
  end

  # `ws` is `nil` from the two call sites where the URL's workspace_slug
  # never resolved at all, and the target workspace from
  # `scoped_admin_authorize_user/3`. `put_caller_locale/2` answers a member of
  # the target in its language (task-7efa49ea242a3e04) and everyone else, for
  # a real slug and a missing one alike, in their own.
  defp scoped_admin_deny(socket, session, ws \\ nil) do
    put_caller_locale(ws, session)

    {:halt,
     socket
     |> put_flash(:error, gettext("Admin access required"))
     |> redirect(to: "/studio")}
  end

  # D69 — the email-notification promise. An ANONYMOUS visitor bounced off a chat
  # deep link (`/studio/chat/:id`, the notifier's link) is sent to `/login` with
  # a validated `return_to`, so signing in lands them back on that exact session.
  # Everyone else keeps the `/studio` funnel: an authenticated-but-insufficient
  # token would only loop through login (it already has a session), and a bare
  # section landing has no resource to return to. Falls back to `/studio` when
  # the request path is unavailable (a connected patch has no request URI).
  defp denial_target(socket, session) do
    with true <- anonymous?(session),
         %URI{path: path} = uri when is_binary(path) <- requested_uri(socket),
         true <- Regex.match?(@chat_deep_link, path),
         dest when is_binary(dest) <- ReturnTo.sanitize_dest(path <> query_suffix(uri.query)) do
      ReturnTo.with_return_to("/login", dest)
    else
      _ -> "/studio"
    end
  end

  # era-bl-mfa-returnto-parity — the `:require_org_mfa` twin of `denial_target/2`.
  # The halt is UNCHANGED (`/login`, same flash, same population); this only
  # decides whether the requested destination rides along as a validated
  # `?return_to=`, so an MFA-required-but-unenrolled admin who followed a
  # notifier deep link lands back on it after enrolling instead of `/studio`.
  #
  # `ReturnTo.sanitize_dest/1` is the ONE validator — the same open-redirect
  # guard `denial_target/2` uses. No second validator was written: external
  # URLs, `//host` authority tricks, `/studioevil` prefix tricks and
  # dot-segment traversal all return nil here and leave the halt at bare
  # `/login`, whose `@default_return_to` is `/studio`.
  #
  # It deliberately does NOT reuse `denial_target/2` itself: that function's
  # first clause is `anonymous?(session)`, and this population is exactly the
  # complement (a `user_session` is present by construction), so it would
  # always funnel to `/studio` — and `/studio` is a DIFFERENT place from the
  # `/login` this hook must keep sending people.
  #
  # The allow-list here is `sanitize_dest/1`'s full grammar (flat `/studio…`
  # plus the scoped `/w/:ws/p/:proj[/d/:ds]/studio…`), not `denial_target/2`'s
  # narrower `@chat_deep_link`. That narrowing is a property of the ANONYMOUS
  # arm — it keeps the pre-D69 `/studio` funnel byte-stable for every other
  # anonymous denial — and it has no counterpart here, where the pre-fix
  # target was `/login` for every path alike.
  defp mfa_denial_target(socket) do
    with %URI{path: path} = uri when is_binary(path) <- requested_uri(socket),
         dest when is_binary(dest) <- ReturnTo.sanitize_dest(path <> query_suffix(uri.query)) do
      ReturnTo.with_return_to("/login", dest)
    else
      _ -> "/login"
    end
  end

  defp anonymous?(session) do
    blank?(session["api_token_session"]) and blank?(session["api_token"]) and
      blank?(session["user_session"])
  end

  defp blank?(value), do: not (is_binary(value) and value != "")

  # The path the browser asked for — exposed by `get_connect_info/2` ONLY on the
  # dead (HTTP) render, which is exactly the cold email-click that must round-trip.
  # A connected socket's connect_info is the endpoint's session-only map (no
  # `:uri`), so this returns nil there and the caller funnels to `/studio`.
  defp requested_uri(socket) do
    get_connect_info(socket, :uri)
  rescue
    _ -> nil
  end

  defp query_suffix(query) when is_binary(query) and query != "", do: "?" <> query
  defp query_suffix(_query), do: ""

  @doc """
  Whether a viewer would pass the `:ops` gate (`on_mount(:ops, …)`): a bearer holding `ops` or
  `admin`, or an account that administers the Default workspace. The same two
  arms as `authorize/4` + `authorize_user/3`, read from the credentials the
  Studio already holds, so its chrome can leave out a link the gate refuses
  (task-f859c5f7f3a0f9f5).
  """
  @spec ops_access?(Auth.ApiToken.t() | nil, Barkpark.Accounts.User.t() | nil) :: boolean()
  def ops_access?(api_token, user) do
    token_ops?(api_token) or default_workspace_admin?(user)
  end

  @doc """
  Whether `token` passes the token arm of the `:admin` gate (`on_mount(:admin, …)`):
  it holds `admin` AND still has its admin seat. The gate's own rule, so a view
  that re-checks an open socket asks what a fresh mount asks.
  """
  @spec admin_token?(term()) :: boolean()
  def admin_token?(%Auth.ApiToken{} = token), do: token_grant?(["admin"], token)
  def admin_token?(_token), do: false

  defp token_grant?(allowed_perms, token) do
    Enum.any?(allowed_perms, &Auth.has_permission?(token, &1)) and
      admin_seat_ok?(allowed_perms, token)
  end

  defp token_ops?(%Auth.ApiToken{} = token),
    do: Enum.any?(["ops", "admin"], &Auth.has_permission?(token, &1))

  defp token_ops?(_token), do: false

  defp default_workspace_admin?(%Barkpark.Accounts.User{} = user) do
    case Barkpark.Tenancy.get_default_workspace() do
      %{id: ws_id} -> Barkpark.Tenancy.Auth.authorize(user, ws_id, :admin) == :ok
      _ -> false
    end
  end

  defp default_workspace_admin?(_user), do: false

  @doc """
  Whether `path` is a LiveView route behind the `:ops` gate, read from the
  router's own live_session `on_mount` list, so any plugin's ops console
  answers without a list of paths to keep in step.
  """
  @spec ops_gated_path?(String.t()) :: boolean()
  def ops_gated_path?(path) when is_binary(path) do
    case Phoenix.Router.route_info(BarkparkWeb.Router, "GET", path, "") do
      %{phoenix_live_view: {_view, _action, _opts, %{extra: %{on_mount: hooks}}}} ->
        Enum.any?(hooks, &match?(%{id: {BarkparkWeb.LiveAuth, :ops}}, &1))

      _ ->
        false
    end
  end

  def ops_gated_path?(_path), do: false
end
