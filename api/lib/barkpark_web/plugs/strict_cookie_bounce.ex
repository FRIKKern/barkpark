defmodule BarkparkWeb.Plugs.StrictCookieBounce do
  @moduledoc """
  Keeps a `SameSite=Strict` session working for cross-site landings, and
  keeps a cross-site link from signing anyone out.

  The Studio session cookie is `SameSite=Strict` (see `BarkparkWeb.Endpoint`).
  A browser does not SEND a Strict cookie on a navigation another site
  started: a Studio link in mail or chat, the redirect back from an identity
  provider, an external Studio's "Sign in with Barkpark" start. Such a request
  would run signed out, and an SSO callback would lose the `state` its start
  stored in the session (`BarkparkWeb.SsoFlows`). The browser does STORE a
  Strict cookie set on such a response, so a signed-out page that writes a
  fresh session would replace the signed-in one.

  ## What it does

  A cross-site, cookie-less top-level page load (`GET` with
  `Sec-Fetch-Site: cross-site`, `Sec-Fetch-Mode: navigate`,
  `Sec-Fetch-Dest: document`, and no session cookie) gets a tiny `200` page
  (`no-store`) that reloads the SAME URL from this origin with
  `location.replace` (with scripts off, a plain "Continue" link: an automatic
  refresh could loop in a context with no real origin). The reload is same-origin, so the browser sends the Strict cookie
  and the real route runs as it would have under `SameSite=Lax`: Studio, the
  sign-in pages and their forms (whose CSRF token then matches the stored
  session), the SSO starts and callbacks, magic, ticket and grant links
  (which keep `return_to`), public pages. And because the real route runs
  WITH the cookie, a signed-out render can never write a fresh session over
  the signed-in one.

  So for a top-level GET navigation, Strict plus the bounce behaves exactly
  like today's `Lax`. Strict still holds for every non-GET, every
  subresource, fetch and frame request, and every request a page inside an
  opaque sandboxed frame makes itself. A popup or top-level navigation such a
  page starts is a GET navigation like any other, and gets the Lax behaviour.

  It cannot loop:

    * the reload is started by this origin's own document, so its
      `Sec-Fetch-Site` is `same-origin`;
    * a page that has no real origin (a popup that inherited a frame's
      sandbox: `window.origin` is `"null"` and storage throws) would reload as
      cross-site forever, so it shows a plain "Continue to Barkpark" link
      instead and never reloads;
    * a per-tab marker keyed by the URL shows the same link instead of
      reloading the SAME URL a second time within 10 seconds.

  Cost: a cross-site visit from mail or a search engine to a public page
  takes one extra same-origin round trip, and the real page sees this origin
  as its referrer. Crawlers send no `Sec-Fetch-*`, so they are untouched.
  Browsers without `Sec-Fetch-*` (Safari before 16.4) are not bounced; they
  get plain Strict behaviour.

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
    if cross_site_landing?(conn) and not has_session_cookie?(conn), do: bounce(conn), else: conn
  end

  def call(conn, _opts), do: conn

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
    <title>Barkpark</title></head>
    <body><p id="m">Opening Barkpark…</p>
    <noscript><p><a href="">Continue to Barkpark</a></p></noscript>
    <script nonce="#{nonce}">
    (function () {
      var k = "bp-strict-bounce:" + location.href, now = Date.now(), last = 0, opaque = false;
      try { last = Number(sessionStorage.getItem(k)) || 0; sessionStorage.setItem(k, String(now)); } catch (e) { opaque = true; }
      if (opaque || window.origin === "null" || now - last < 10000) {
        var a = document.createElement("a");
        a.href = location.href; a.target = "_blank"; a.rel = "noopener";
        a.textContent = "Open Barkpark in a new tab";
        var m = document.getElementById("m"); m.textContent = ""; m.appendChild(a);
        return;
      }
      location.replace(location.href);
    })();
    </script></body></html>
    """
  end
end
