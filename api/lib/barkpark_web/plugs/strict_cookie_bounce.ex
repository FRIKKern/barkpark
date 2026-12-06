defmodule BarkparkWeb.Plugs.StrictCookieBounce do
  @moduledoc """
  One same-origin reload for a cross-site landing, so a `SameSite=Strict`
  session cookie still signs the browser in.

  The Studio session cookie is `SameSite=Strict` (see `BarkparkWeb.Endpoint`).
  A browser does not send a Strict cookie on a navigation another site started:
  a Studio link clicked in mail or chat, or the redirect back from an identity
  provider. Such a request would read as signed out, and an OIDC/OAuth callback
  would lose the `state` its sign-in stored in the session
  (`BarkparkWeb.SsoFlows.take/4` → `:no_session_state`).

  ## What it does

  A request is bounced when ALL of these hold:

    * the method is `GET`;
    * the path is on the READ-ONLY allowlist below;
    * `Sec-Fetch-Site: cross-site`, `Sec-Fetch-Mode: navigate` and
      `Sec-Fetch-Dest: document` (a top-level page load another site started);
    * the request carries no session cookie.

  The answer is a tiny `200` page (`no-store`) that reloads the SAME URL from
  this origin with `location.replace`, with a `<meta http-equiv="refresh">`
  fallback when scripts are off. That second request is same-origin, so the
  browser sends the Strict cookie and the real route runs with the session.

  It cannot loop: the reload is started by this origin's own document, so its
  `Sec-Fetch-Site` is `same-origin`, never `cross-site`. The page also keeps a
  per-tab marker keyed by the URL and shows a plain "Continue" link instead of
  reloading the SAME URL a second time within 10 seconds, should a browser
  ever report it otherwise. A different URL (a later SSO callback) is never
  held up by an earlier bounce.

  ## Only read-only pages are bounced

  A bounced request runs WITH the session, so a bounce turns a cross-site
  link into a signed-in request. That is only safe for a GET that changes
  nothing. A page inside a Barkifact frame can open such a link (the frame
  allows popups), so a GET that consumes something must never be bounced:
  `/login/ticket/:ticket`, `/auth/magic/:token`, `/grant/:token`, share links
  and every other path not listed here keep the plain Strict behaviour (they
  run signed out). Two filters, both must pass (`bounceable?/1`): the path
  is on the allowlist below, and the route it resolves to is a LiveView or
  one of the reviewed read-only controller actions in `@read_only_actions`.
  The path allowlist:

    * `/`, `/login`, `/login/magic` and `/invitations` (pages and forms only);
    * the token FORMS `/auth/reset/:token` and `/auth/confirm/:token` (the GET
      renders a form; the change happens on its same-origin POST, whose CSRF
      token must match the session the GET used);
    * Studio: `/studio/…`, `/w/:ws/p/:proj/studio/…` and
      `/w/:ws/p/:proj/d/:dataset/studio/…`;
    * the Barkifact shell, `/a/…`;
    * the SSO callbacks `/v1/auth/oidc/:org/callback` and
      `/v1/auth/social/:provider/callback`. They consume a one-time `state`,
      but only a state this browser's own session listed
      (`BarkparkWeb.SsoFlows`), which a third party can't plant.

  ## A landing that is NOT bounced never writes the session

  Browsers STORE a Strict cookie set on a cross-site navigation's response,
  though they did not SEND one. A page that runs signed out still writes a
  fresh session (the layout's `get_csrf_token/0` puts a CSRF token in it), and
  that fresh `__Host-bp_session` would REPLACE the browser's signed-in one:
  any site could sign a user out with a link. So a cross-site, cookie-less
  GET navigation that is not bounced runs with
  `configure_session(ignore: true)`: nothing is written back. The two GETs
  that exist to sign a browser in keep their write: `/login/ticket/:ticket`
  and `/auth/magic/:token`.

  ## What it never does

    * It never redirects anywhere else: the target is the request's own URL,
      read by the browser from `location.href`, so there is nothing to forge.
    * It never touches a request that already carries the session cookie, a
      same-origin or same-site request, a typed URL or bookmark
      (`Sec-Fetch-Site: none`, which sends Strict cookies), a non-GET, or a
      client that sends no `Sec-Fetch-*` headers (an API client, a crawler, an
      old browser). Those behave exactly as before.
    * A `POST` from another site (SAML's POST binding) is not bounced. It got
      no cookie under `SameSite=Lax` either, so nothing changes for it.
  """

  @behaviour Plug

  import Plug.Conn

  alias BarkparkWeb.Endpoint

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{method: "GET"} = conn, _opts) do
    cond do
      not cross_site_landing?(conn) or has_session_cookie?(conn) -> conn
      bounceable?(conn) -> bounce(conn)
      signs_in?(conn.path_info) -> conn
      true -> configure_session(conn, ignore: true)
    end
  end

  def call(conn, _opts), do: conn

  # Controller GETs under the allowlisted paths that are known to change
  # nothing. A LiveView route is read-only on GET by construction (its writes
  # are socket events), so it needs no entry. Any OTHER controller route under
  # an allowlisted path is NOT bounced until it is reviewed and added here:
  # a new GET under `/studio` can't quietly start running with the session.
  @read_only_actions MapSet.new([
                       {BarkparkWeb.PageController, :redirect_to_studio},
                       {BarkparkWeb.SessionController, :new},
                       {BarkparkWeb.SessionController, :magic_request_form},
                       {BarkparkWeb.SessionController, :reset_form},
                       {BarkparkWeb.SessionController, :confirm_form},
                       {BarkparkWeb.InvitationPageController, :index},
                       {BarkparkWeb.OidcController, :callback},
                       {BarkparkWeb.SocialController, :callback},
                       {BarkparkWeb.StudioRedirectController, :studio},
                       {BarkparkWeb.StudioRedirectController, :legacy_scoped},
                       {BarkparkWeb.AdminStudioRedirectController, :settings},
                       {BarkparkWeb.AdminStudioRedirectController, :connectors},
                       {BarkparkWeb.AdminStudioRedirectController, :plugins},
                       {BarkparkWeb.LegacyRedirectController, :onixedit_book}
                     ])

  @doc "The reviewed read-only controller actions (see `bounceable?/1`)."
  def read_only_actions, do: @read_only_actions

  @doc """
  True when this GET may be bounced: its path is on the allowlist AND the
  route it resolves to is a LiveView or a reviewed read-only controller
  action. `/a/…` (the Barkifact shell, a plugin route core can't name) is
  allowed by path: core reserves that prefix for the read-only shell.
  """
  def bounceable?(%Plug.Conn{path_info: path_info} = conn) do
    bounceable_path?(path_info) and read_only_route?(conn)
  end

  defp read_only_route?(%Plug.Conn{path_info: ["a" | _]}), do: true

  defp read_only_route?(conn) do
    case Phoenix.Router.route_info(BarkparkWeb.Router, "GET", conn.request_path, conn.host) do
      %{plug: Phoenix.LiveView.Plug} -> true
      %{plug: plug, plug_opts: action} -> MapSet.member?(@read_only_actions, {plug, action})
      _ -> false
    end
  end

  @doc "True for a path on the read-only allowlist (see the moduledoc)."
  def bounceable_path?([]), do: true
  def bounceable_path?(["login"]), do: true
  def bounceable_path?(["login", "magic"]), do: true
  def bounceable_path?(["invitations"]), do: true
  def bounceable_path?(["auth", "reset", _token]), do: true
  def bounceable_path?(["auth", "confirm", _token]), do: true
  def bounceable_path?(["studio" | _]), do: true
  def bounceable_path?(["w", _ws, "p", _proj, "studio" | _]), do: true
  def bounceable_path?(["w", _ws, "p", _proj, "d", _dataset, "studio" | _]), do: true
  def bounceable_path?(["a" | _]), do: true
  def bounceable_path?(["v1", "auth", "oidc", _org, "callback"]), do: true
  def bounceable_path?(["v1", "auth", "social", _provider, "callback"]), do: true
  def bounceable_path?(_), do: false

  @doc "The GETs that exist to sign a browser in; their session write is kept."
  def signs_in?(["login", "ticket", _ticket]), do: true
  def signs_in?(["auth", "magic", _token]), do: true
  def signs_in?(_), do: false

  @doc false
  def cross_site_landing?(conn) do
    header(conn, "sec-fetch-site") == "cross-site" and
      header(conn, "sec-fetch-mode") == "navigate" and
      header(conn, "sec-fetch-dest") == "document"
  end

  defp header(conn, name) do
    case get_req_header(conn, name) do
      [value | _] -> String.downcase(String.trim(value))
      [] -> nil
    end
  end

  defp has_session_cookie?(conn) do
    conn = fetch_cookies(conn)
    Map.has_key?(conn.req_cookies, Endpoint.session_key())
  end

  # Sobelow XSS.SendResp, accepted on purpose: the body is a fixed template
  # and no request data is written into it. The nonce is ours (CSP.nonce/0,
  # base64 of random bytes).
  # sobelow_skip ["XSS.SendResp"]
  defp bounce(conn) do
    nonce = BarkparkWeb.CSP.nonce()

    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("referrer-policy", "same-origin")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header(
      "content-security-policy",
      "default-src 'none'; script-src 'nonce-#{nonce}'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
    )
    |> put_resp_content_type("text/html", "utf-8")
    |> send_resp(200, page(nonce))
    |> halt()
  end

  @doc false
  def page(nonce) do
    """
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8">
    <meta name="robots" content="noindex">
    <noscript><meta http-equiv="refresh" content="0"></noscript>
    <title>Barkpark</title></head>
    <body><p id="m">Opening Barkpark…</p>
    <script nonce="#{nonce}">
    (function () {
      var k = "bp-strict-bounce:" + location.href, now = Date.now(), last = 0;
      try { last = Number(sessionStorage.getItem(k)) || 0; sessionStorage.setItem(k, String(now)); } catch (e) {}
      if (now - last < 10000) {
        var a = document.createElement("a");
        a.href = location.href; a.textContent = "Continue to Barkpark";
        var m = document.getElementById("m"); m.textContent = ""; m.appendChild(a);
        return;
      }
      location.replace(location.href);
    })();
    </script></body></html>
    """
  end
end
