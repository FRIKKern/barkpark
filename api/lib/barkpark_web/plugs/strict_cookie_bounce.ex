defmodule BarkparkWeb.Plugs.StrictCookieBounce do
  @moduledoc """
  Keeps a `SameSite=Strict` session working for cross-site landings, without
  letting a link act as the signed-in user or sign them out.

  The Studio session cookie is `SameSite=Strict` (see `BarkparkWeb.Endpoint`).
  A browser does not SEND a Strict cookie on a navigation another site
  started: a Studio link in mail or chat, the redirect back from an identity
  provider, an external Studio's "Sign in with Barkpark" start. Such a request
  would run signed out, and an SSO callback would lose the `state` its start
  stored in the session (`BarkparkWeb.SsoFlows`). The browser does STORE a
  Strict cookie set on such a response, so a signed-out page that writes a
  fresh session would replace the signed-in one.

  ## What it does

  For a cross-site, cookie-less top-level page load (`GET` with
  `Sec-Fetch-Site: cross-site`, `Sec-Fetch-Mode: navigate`,
  `Sec-Fetch-Dest: document`, and no session cookie), one of two things:

    * **Bounce** (the default). The answer is a tiny `200` page (`no-store`)
      that reloads the SAME URL from this origin with `location.replace`
      (a `<meta http-equiv="refresh">` fallback when scripts are off). That
      reload is same-origin, so the browser sends the Strict cookie and the
      real route runs as it would have under `SameSite=Lax`: Studio, the
      sign-in pages and their forms (whose CSRF token then matches the stored
      session), the SSO starts and callbacks, magic and ticket links (which
      keep `return_to`), public pages.
    * **Run signed out, writing nothing** (`configure_session(ignore: true)`)
      for the few GETs that ACT AS the signed-in user and must never be
      started by another site: `/grant/:token` (claiming a grant joins a
      workspace). A Barkifact page can open links (its frame allows popups),
      so these never get the cookie from a cross-site start, and the
      `ignore` keeps their signed-out render from replacing the session.
      `never_bounce?/1` is the list.

  So for a GET navigation, Strict plus the bounce behaves like `Lax` (today's
  behaviour) everywhere except the never-bounce GETs, where it is stricter.
  Every non-GET, every subresource, fetch and frame request, and every
  request from an opaque-origin sandboxed frame keeps the full Strict rule.

  It cannot loop: the reload is started by this origin's own document, so its
  `Sec-Fetch-Site` is `same-origin`. The page also keeps a per-tab marker
  keyed by the URL and shows a plain "Continue" link instead of reloading the
  SAME URL a second time within 10 seconds, should a browser ever report it
  otherwise.

  ## What it never does

    * It never redirects anywhere else: the target is the request's own URL,
      read by the browser from `location.href`, and nothing from the request
      is written into the page.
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
      never_bounce?(conn.path_info) -> configure_session(conn, ignore: true)
      true -> bounce(conn)
    end
  end

  def call(conn, _opts), do: conn

  @doc """
  The GETs that act as the signed-in user and so are never bounced: they run
  signed out on a cross-site start and write no session.
  """
  def never_bounce?(["grant", _token]), do: true
  def never_bounce?(_), do: false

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
