defmodule BarkparkWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :barkpark

  require Logger

  defoverridable config: 2

  # Use the same hashes as the rendered script URLs, including after asset edits in dev.
  def config(:cache_static_manifest_latest = key, _default) do
    Map.merge(super(key, %{}) || %{}, BarkparkWeb.StaticAssets.tracked_manifest())
  end

  def config(key, default), do: super(key, default)

  # The session is stored in the cookie, signed AND encrypted.
  #
  # Owner ruling #16 (task-2bf444a2bc350136): the cookie is ENCRYPTED, not only
  # signed. It carries the Studio credential (`api_token` — a raw API token —
  # or `user_session`), and a signed-only cookie is base64 a reader can decode:
  # anyone who saw the cookie held a bearer token usable from anywhere, after
  # logout too. With `encryption_salt` the payload is AES-GCM sealed under a
  # key derived from `secret_key_base`. Every cookie minted before this change
  # fails to decrypt and reads as an empty session, so each user signs in once
  # more after the deploy. Making logout revoke the credential itself is the
  # follow-up the ruling names (revocable session token).
  #
  # The cookie is HOST-ONLY and SameSite=Strict.
  # Plugins can frame user-written pages on `<page>.media.<host>`, a
  # subdomain of the Studio host and so the SAME SITE. Two rules follow:
  #
  #   * `__Host-` prefix (on HTTPS): the browser refuses the cookie unless it
  #     is `Secure`, `Path=/` and carries no `Domain`, and nothing on a sibling
  #     or parent host can set or shadow a `__Host-` cookie. A page that tosses
  #     a `bp_session` cookie onto `.barkpark.cloud` is never read as ours.
  #   * `SameSite=Strict`: the cookie never rides a cross-site request. A
  #     cross-site top-level landing (a Studio link in mail, an SSO callback)
  #     is bounced once to a same-origin reload by
  #     `BarkparkWeb.Plugs.StrictCookieBounce`, which then carries the cookie.
  #
  # The name changed from `_barkpark_key`, so every browser signs in once more
  # after the deploy (the same one-time cost as ruling #16). Plain-HTTP dev
  # boxes get the unprefixed `bp_session`: browsers drop a `__Host-` cookie
  # that is not `Secure`. `scripts/cookie-scope-check.sh` and
  # `test/barkpark_web/studio_cookie_scope_test.exs` fail on any wider cookie.
  @session_base [
    store: :cookie,
    signing_salt: "czq4X2DQ",
    encryption_salt: "Qm7vR2pLx9Tc",
    same_site: "Strict",
    path: "/"
  ]

  @session_key_secure "__Host-bp_session"
  @session_key_plain "bp_session"

  # `:peer_data` + `:x_headers` are what make an IP-keyed budget on a LiveView
  # mount real. A plugin's anonymous LiveView door can START a process per
  # visitor-supplied value; without these two keys its connect_info carries no
  # address at all, every spawn bills ONE shared fallback bucket, and its
  # per-visitor spawn budget degrades into a global one — the exact shape such
  # a budget replaces. Declared on BOTH
  # transports: longpoll is a real fallback, not a curiosity, and a limiter
  # that only holds on websocket is a limiter with a documented bypass.
  # The trust boundary is NOT here — both fields go to
  # `Barkpark.RateLimiter.client_ip/1`, which decides which to believe.
  #
  # `max_frame_size` is the websock_adapter default (10 MB), stated here on
  # purpose (owner ruling #39): it is the LiveView door's half of the
  # per-document size cap, and leaving it implicit hid the limit from review.
  #
  # `compress: true` accepts the browser's `permessage-deflate` offer, so the
  # LiveView frames travel deflated. A Studio document join reply on the
  # gyldendal-no copy is 120 to 200 KB of JSON and deflates to about a tenth
  # (task-cca3c6d48e57097e). A browser that offers no extension gets plain
  # frames, as before. Each compressed socket keeps one deflate and one inflate
  # context for its lifetime.
  socket "/live", Phoenix.LiveView.Socket,
    websocket: [
      connect_info: [:peer_data, :x_headers, session: {__MODULE__, :session_options, []}],
      max_frame_size: 10_000_000,
      compress: true
    ],
    longpoll: [
      connect_info: [:peer_data, :x_headers, session: {__MODULE__, :session_options, []}]
    ]

  # Public realtime socket — carries SearchChannel for per-keystroke live search
  # (browser → API direct, one persistent connection, no per-keystroke TLS/Vercel
  # hop). No per-socket `check_origin` override on purpose: the websocket inherits
  # the endpoint-level allowlist from runtime.exs (barkpark.cloud + *.vercel.app +
  # BARKPARK_EXTRA_ORIGINS). Overriding it here is the Past-Mistake-#11 landmine —
  # a private list that drifts from the LiveView one and silently 403s. longpoll
  # off: a search keystroke stream has no use for the fallback transport.
  # `connect_info` is what makes the per-IP half of `UserSocket`'s connect
  # budget real: without it `connect/3` receives `%{}` and the budget can only
  # key on the token row, which every visitor of one flagship site shares.
  # `:peer_data` is the verified TCP peer and `:x_headers` the forwarded chain;
  # BOTH are handed to `Barkpark.RateLimiter.client_ip/1`, which decides which
  # one to believe — the header is never trusted on its own. check_origin
  # inheritance is unchanged (no per-socket override, Past-Mistake-#11), and
  # longpoll stays off.
  socket "/socket", BarkparkWeb.UserSocket,
    websocket: [connect_info: [:peer_data, :x_headers]],
    longpoll: false

  # Plugin sockets are not written here. A plugin declares them in its
  # `sockets/0` callback, and `BarkparkWeb.Endpoint.PluginSockets` mounts the
  # ones whose plugin `BARKPARK_PLUGINS` turns on at boot. Same check_origin
  # inheritance as /socket above: a plugin socket takes no per-socket override
  # (Past-Mistake-#11).
  @before_compile BarkparkWeb.Endpoint.PluginSockets

  # Serve at "/" the static files from "priv/static" directory.
  #
  # When code reloading is disabled (e.g., in production),
  # the `gzip` option is enabled to serve compressed
  # static files generated by running `phx.digest`.
  #
  # `no-cache` ≠ "don't cache": it means REVALIDATE every time — the browser
  # keeps the bytes but must ask (`If-None-Match`), and Plug.Static answers 304
  # off the etag when unchanged. Without it these unversioned assets shipped a
  # bare `cache-control: public`, so browsers heuristically served a STALE
  # Studio shell after a deploy until a hard refresh (the same live bug the
  # cloud console already fixed).
  #
  # BOTH keys are required — each covers a branch of
  # `Plug.Static.serve_static/5` the other cannot reach, mutation-proven, not
  # assumed. `cache_control_for_etags:` (default `"public"`) is the ONLY cache
  # header a 304 carries: the `{:fresh, conn}` branch sends without merging
  # `headers:`, so without this key every revalidation answers `public`.
  # `headers:` is merged on the 200 branch and is what overrides the
  # `?vsn=`-request header, which comes from a SEPARATE clause of
  # `put_cache_header/6` and defaults to `public, max-age=31536000, immutable`
  # — a fingerprinted URL would otherwise ship a year of immutable caching.
  # Same two-key discipline as
  # `cloud/lib/barkpark_cloud/web/router.ex:370-375` / `:415-422`.
  #
  # Stated cost, accepted: Plug.Static's etag is `phash2({size, mtime})`, so
  # every deploy mints fresh etags and the first post-deploy load is full 200s.
  # That IS the fix — the stale shell is what we are paying to lose.
  #
  # DO NOT add an etag-based freshness comparison here: the etag is a hash of
  # the served FILE's size+mtime, never content identity, so it cannot witness
  # staleness (cch charter D139).
  #
  # `gzip:` / `brotli:` serve the `.gz` / `.br` sibling of a file when the
  # client accepts it, and add `vary: Accept-Encoding`. The slot deploy
  # (deploy/instance-deploy.sh, sync_static_siblings) builds those siblings for
  # every `assets/*.js|css` and keeps them in step with the checkout; a file
  # without one is served as-is. Off in dev, where the files are edited live.

  # FIRST: a request for the sandbox host family (`<label>.media.<host>`,
  # `BarkparkWeb.SandboxHost`) is answered here and halts, before the static
  # files, the session, the request log or the router can run. Those hosts
  # serve untrusted plugin pages and must never serve Studio.
  plug BarkparkWeb.Plugs.SandboxHost

  # The root layout's stylesheets and body scripts, cut out of the template
  # at compile time and served under a content hash with a year of
  # `immutable` caching (BarkparkWeb.RootAssets, task-cca3c6d48e57097e).
  plug BarkparkWeb.Plugs.RootAssets

  # The `/assets` files the root layout links, under a content hash:
  # `/assets/v/<hash>/<name>` is cached for a year as `immutable` when the
  # hash matches the bytes on disk, and is `no-cache` otherwise. The plain
  # names below keep `no-cache` (BarkparkWeb.StaticAssets,
  # task-66122189b7af6ea2).
  plug BarkparkWeb.Plugs.StaticAssets, compress: not code_reloading?

  plug Plug.Static,
    at: "/barkui",
    from: {:barkpark, "priv/barkui"},
    only: ~w(tokens.css),
    cache_control_for_etags: "no-cache"

  plug Plug.Static,
    at: "/",
    from: :barkpark,
    gzip: not code_reloading?,
    brotli: not code_reloading?,
    only: BarkparkWeb.static_paths(),
    raise_on_missing_only: code_reloading?,
    headers: %{"cache-control" => "no-cache"},
    cache_control_for_etags: "no-cache"

  # Code reloading can be explicitly enabled under the
  # :code_reloader configuration of your endpoint.
  if code_reloading? do
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :barkpark
  end

  plug Phoenix.LiveDashboard.RequestLogger,
    param_key: "request_logger",
    cookie_key: "request_logger"

  plug Plug.RequestId

  plug Plug.Telemetry,
    event_prefix: [:phoenix, :endpoint],
    log: {__MODULE__, :request_log_level, []}

  # A NEW REQUEST STARTS WITH AN EMPTY READ MEMO (task-43754c756edf2af6).
  # Bandit serves every request on a keep-alive HTTP/1.1 connection in ONE
  # process, so the per-request memo `WriteScope.request_memo/3` keeps in the
  # process dictionary would otherwise answer request 2 with request 1's
  # dataset / schema resolutions — measured: after one request the memo key
  # was still set when the next request on the same process began.
  plug :reset_request_memo

  # P7 safe external sharing: when BARKPARK_SHARE_HOST (a tunnel domain) is set,
  # any request NOT from a local/LAN host may reach ONLY the public read/share
  # surfaces; everything else 404s. No-op (default-OFF) when unset. Runs after
  # Plug.Static (real assets served regardless) and before body parsing + Router.
  plug BarkparkWeb.Plugs.PublicShareGuard

  plug :parse_body

  plug Plug.MethodOverride
  plug BarkparkWeb.Plugs.Head
  # LOW-15: the session cookie is marked `Secure` when the endpoint is served
  # over HTTPS (driven by PHX_SCHEME at runtime via :barkpark, :session_secure),
  # so it is never sent back over plaintext HTTP. We deliberately do NOT
  # force_ssl (Golden Rule #5 — it causes 301 redirect loops on prod-HTTP); we
  # only flip the cookie flag. Resolved at request time so config/runtime.exs
  # wins without a recompile. The LiveView socket reads the session through the
  # same `session_options/0` (an MFA), because the cookie NAME depends on it too:
  # a socket reading `bp_session` while the page wrote `__Host-bp_session`
  # would see every signed-in browser as signed out.
  plug :secure_session
  # A cross-site page load carries no SameSite=Strict session cookie: reload
  # it once from this origin so it does (BarkparkWeb.Plugs.StrictCookieBounce).
  # Here rather than in each browser pipeline: router.ex may not grow.
  plug BarkparkWeb.Plugs.StrictCookieBounce
  plug BarkparkWeb.Plugs.DatasetCors

  # @sanity/client reads an error's message from fields Barkpark's envelope
  # did not carry (task-0db87287cc6fc325); added on the Sanity-shaped read paths.
  plug BarkparkWeb.Plugs.SanityErrorBody

  plug BarkparkWeb.Router

  defp reset_request_memo(conn, _opts) do
    Barkpark.Content.WriteScope.begin_request()
    # And no Idempotency claim held by the previous request on this process.
    Barkpark.Idempotency.forget_held_key()
    conn
  end

  defp secure_session(conn, _opts) do
    Plug.Session.call(conn, Plug.Session.init(session_options()))
  end

  @doc """
  The runtime session options: the base options, the cookie name from
  `session_key/0`, and `secure: true` when `:barkpark, :session_secure` is set
  (PHX_SCHEME=https in prod). Public so it can be asserted in tests.
  """
  def session_options do
    if session_secure?() do
      @session_base |> Keyword.put(:key, @session_key_secure) |> Keyword.put(:secure, true)
    else
      Keyword.put(@session_base, :key, @session_key_plain)
    end
  end

  @doc """
  The session cookie's name: `__Host-bp_session` over HTTPS, `bp_session` on a
  plain-HTTP box (a browser drops a `__Host-` cookie that is not `Secure`).
  """
  def session_key, do: if(session_secure?(), do: @session_key_secure, else: @session_key_plain)

  @doc """
  The cookie name and attributes for the browser completing SAML sign-in.
  Lax carries it on the top-level GET after the ACS redirects the IdP's POST.
  """
  def saml_binding_cookie_options do
    secure = session_secure?()
    name = if secure, do: "__Host-bp_saml_bind", else: "bp_saml_bind"

    {name,
     [
       secure: secure,
       http_only: true,
       path: "/",
       same_site: "Lax",
       max_age: Barkpark.Sso.Flow.saml_request_ttl_seconds()
     ]}
  end

  def put_saml_binding_cookie(conn, value) do
    {name, opts} = saml_binding_cookie_options()
    Plug.Conn.put_resp_cookie(conn, name, value, opts)
  end

  def clear_saml_binding_cookie(conn) do
    {name, opts} = saml_binding_cookie_options()
    Plug.Conn.put_resp_cookie(conn, name, "", Keyword.put(opts, :max_age, 0))
  end

  defp session_secure?, do: Application.get_env(:barkpark, :session_secure, false) == true

  # ── Low-trust doors cap the body AT THE PARSER (Run-4 Lane B) ─────────────
  #
  # The general cap is 100 MB (imports; media uploads, below). Two doors are
  # reachable by callers with no account: the ANONYMOUS form-submission door and the
  # OUTSIDER ticket door (`bptk_` keys). Their real caps — 64 KiB per form
  # body, 64 KiB per ticket message, 10 MiB per attachment — lived only in the
  # controllers, which run AFTER this parse, and a chunked request carries no
  # `content-length` for a pre-check to read. So one anonymous client could
  # make the server decode ~100 MB per request before the rate limit or the key
  # check ran. These caps stop the read at the door's own ceiling (plus
  # multipart slack for attachments); an oversize body gets the same enveloped
  # 413 `payload_too_large` the general cap answers. Pinned by
  # `test/barkpark_web/endpoint_low_trust_body_cap_test.exs`.
  @general_body_length 100_000_000
  @forms_submission_body_length 64 * 1024
  @ticket_attachment_body_length 11 * 1024 * 1024
  @ticket_body_length 1_000_000

  # The render dry-run (R4.4a) stores nothing, so DocumentSize never refuses
  # its body; validate and render each cost about 1 s per MB and the HTML can
  # be 35x the doc. 2 MiB keeps one call near 10 s and 200 MB of memory.
  # Pinned by `test/barkpark_web/controllers/bulldocs_render_test.exs`.
  @render_body_length 2 * 1024 * 1024

  @doc "The body cap of `POST /v1/plugins/bulldocs/render`, in bytes."
  def render_body_length, do: @render_body_length

  # The ecosystem panel upload keeps at most 2 MiB of HTML
  # (`Barkpark.EcosystemPanel.max_bytes/0`), checked in the controller after
  # the token check. 3 MiB leaves room for JSON escaping and `built_at`, and
  # stops a signed-out 5 MB post before it is decoded (issue #26605). Pinned
  # by `test/barkpark_web/endpoint_low_trust_body_cap_test.exs`.
  @ecosystem_snapshot_body_length 3 * 1024 * 1024

  # The media upload routes' in-memory cap: metadata fields only (altText,
  # caption, tags, …). The file part has its own cap,
  # `Barkpark.Media.upload_ceiling_bytes/0`.
  @media_field_body_length 1_000_000

  defp media_upload?(%Plug.Conn{path_info: ["media", "upload"]}), do: true
  defp media_upload?(%Plug.Conn{path_info: ["v1", "media", _ds, "upload"]}), do: true

  defp media_upload?(%Plug.Conn{path_info: ["w", _ws, "p", _proj, "v1", "media", _ds, "upload"]}),
    do: true

  defp media_upload?(_conn), do: false

  defp body_length(%Plug.Conn{
         path_info: ["v1", "plugins", "forms", "w", _, "p", _, "d", _, "sites", _, "submissions"]
       }),
       do: @forms_submission_body_length

  defp body_length(%Plug.Conn{path_info: ["v1", "tickets", _id, "attachments"]}),
    do: @ticket_attachment_body_length

  defp body_length(%Plug.Conn{path_info: ["v1", "tickets" | _]}), do: @ticket_body_length

  defp body_length(%Plug.Conn{path_info: ["v1", "plugins", "bulldocs", "render"]}),
    do: @render_body_length

  defp body_length(%Plug.Conn{path_info: ["v1", "plugins", "ecosystem-panel", "snapshot"]}),
    do: @ecosystem_snapshot_body_length

  defp body_length(%Plug.Conn{
         path_info: ["w", _ws, "p", _proj, "v1", "plugins", "ecosystem-panel", "snapshot"]
       }),
       do: @ecosystem_snapshot_body_length

  # The media upload routes (task-19d58b8926a7e8eb): a 268 MB TIFF from Sanity
  # was refused at the general 100 MB. Only a FILE part may be that big
  # (`BarkparkWeb.MediaMultipartParser`, streamed to a temp file in 1 MB
  # reads, so the cap bounds disk). What is held in memory — a JSON or
  # urlencoded body, text fields, part headers — keeps the small cap below.
  defp body_length(%Plug.Conn{path_info: ["media", "upload"]}), do: @media_field_body_length

  defp body_length(%Plug.Conn{path_info: ["v1", "media", _ds, "upload"]}),
    do: @media_field_body_length

  defp body_length(%Plug.Conn{path_info: ["w", _ws, "p", _proj, "v1", "media", _ds, "upload"]}),
    do: @media_field_body_length

  # The document data routes (owner ruling #39). One document is capped by
  # `Barkpark.Content.DocumentSize` in the changeset; the body cap stops the
  # server reading and decoding a 100 MB batch first. Three documents at the cap
  # fit in one request; a bigger batch is split by the caller.
  defp body_length(%Plug.Conn{path_info: ["v1", "data" | _]}), do: data_body_length()

  defp body_length(%Plug.Conn{path_info: ["w", _ws, "p", _proj, "v1", "data" | _]}),
    do: data_body_length()

  defp body_length(_conn), do: @general_body_length

  defp data_body_length do
    case Barkpark.Content.DocumentSize.max_bytes() do
      nil -> @general_body_length
      cap -> min(cap * 3, @general_body_length)
    end
  end

  # Bandit reads a body in 1 MB pieces and gives each piece `read_timeout`
  # to arrive, 15 s by default. A /v1/data body can be 30 MB (three documents
  # at the cap), and on 2026-11-18 the first 30 MB import batch to a new Azure
  # box failed with "Body read timeout" after 16 s (task-1e302921c7545cb0).
  # The document data routes wait 60 s per piece, the same as Thousand
  # Island's wait for the next request on an idle connection. Every other
  # route keeps the default.
  @data_read_timeout 60_000

  @doc """
  The per-read timeout `parse_body` gives the body of this request, in
  milliseconds: #{@data_read_timeout} on the document data routes and Plug's
  15_000 elsewhere. Public so it can be asserted in tests.
  """
  def body_read_timeout(%Plug.Conn{path_info: ["v1", "data" | _]}), do: @data_read_timeout

  def body_read_timeout(%Plug.Conn{path_info: ["w", _ws, "p", _proj, "v1", "data" | _]}),
    do: @data_read_timeout

  def body_read_timeout(_conn), do: 15_000

  # Since 1.20.5 Plug decodes a large JSON body in a process with a heap limit.
  # Its default is too low for the batches the data routes take. The limit
  # follows the body cap at the rate of Plug's guide, 2.5 million words per MB,
  # up to 75 million words. A very large body under the cap can still get a 413;
  # the answer says to split it. The ticket door keeps the default.
  #
  # The render route answers for a dense doc itself: a heatmap whose HTML is too
  # big gets `render_too_large`, and a smaller one its HTML. So its limit takes
  # any body under its cap. Measured with Jason 1.4.5, the densest JSON of 2 MiB,
  # a list of empty objects, needs 15 to 17 million words; 10 a byte is 21 million
  # (168 MB). Pinned by `test/barkpark_web/controllers/bulldocs_render_test.exs`.
  @default_json_heap_words 4_000_000
  @max_json_heap_words 75_000_000

  @doc """
  The heap limit `parse_body` gives the decoding of this request's JSON body,
  in words. Public so it can be asserted in tests.
  """
  def json_heap_words(%Plug.Conn{path_info: ["v1", "tickets" | _]}), do: @default_json_heap_words

  def json_heap_words(%Plug.Conn{path_info: ["v1", "plugins", "bulldocs", "render"]}),
    do: @render_body_length * 10

  def json_heap_words(conn) do
    div(body_length(conn) * 5, 2)
    |> max(@default_json_heap_words)
    |> min(@max_json_heap_words)
  end

  @doc """
  The level of Phoenix's request log lines (`GET /path`, `Sent 200 in …`), or
  `false` for none. A route declared `log: false` keeps its path out of the
  log entirely, not only its router line: such a path can carry a secret (a
  plugin's capability token, for one).
  """
  def request_log_level(%Plug.Conn{} = conn) do
    # Request telemetry runs before the Head plug rewrites HEAD to GET.
    method = if conn.method == "HEAD", do: "GET", else: conn.method

    case Phoenix.Router.route_info(BarkparkWeb.Router, method, conn.path_info, conn.host) do
      %{log: false} -> false
      _ -> :info
    end
  end

  defp parse_body(conn, _opts) do
    try do
      Plug.Parsers.call(
        conn,
        Plug.Parsers.init(
          parsers: parsers(conn),
          pass: ["*/*"],
          json_decoder: Phoenix.json_library(),
          length: body_length(conn),
          max_parse_heap_size: json_heap_words(conn),
          read_timeout: body_read_timeout(conn),
          # Tee the RAW body into conn.assigns[:raw_body] ONLY on the GitHub
          # webhook path, so BarkparkWeb.Plugs.GithubWebhookSignature can verify
          # the HMAC over the exact bytes GitHub signed. Every other path reads
          # straight through with no buffering — see the plug's @moduledoc.
          body_reader: {BarkparkWeb.Plugs.CacheBodyReader, :read_body, []}
        )
      )
    rescue
      Plug.Parsers.ParseError ->
        conn
        |> parse_error_json(400, %{code: "malformed", message: "invalid request body"})

      # A body over the 100 MB `length` cap raises RequestTooLargeError. Without
      # this branch it escapes parse_body → a generic 413 that is NOT the
      # canonical {error:{code,message,request_id}} envelope. Mirror the
      # ParseError branch so an oversize upload returns a typed, enveloped 413.
      #
      # The limit named in the message and hint is the one THIS route applied
      # (`body_length/1`): the code-keyed default hint says "100 MB", which told
      # an anonymous form poster refused at 64 KB to keep their 200 KB body.
      e in Plug.Parsers.RequestTooLargeError ->
        {message, hint} = too_large_copy(e, conn)

        BarkparkWeb.ErrorResponse.emit_custom(conn, 413, "payload_too_large", message, %{}, hint)
    end
  end

  # Plug raises one error for two limits: the size of the body, and the memory
  # decoding its JSON takes (`json_heap_words/1`). Only its text tells them apart;
  # endpoint_json_heap_test.exs goes red if Plug rewords it.
  defp too_large_copy(%{message: message}, conn) do
    if message =~ "max_parse_heap_size" do
      {"the JSON in the request body needs more memory to decode than this route allows",
       "The body is within the size limit, but holds too many small values. Split it into several smaller requests."}
    else
      limit = route_limit(conn)

      {"request body exceeds the maximum allowed size (#{limit} for this route)",
       "Reduce the request body — this route accepts at most #{limit}. Upload a smaller file or split the request."}
    end
  end

  # The media upload routes swap Plug's multipart parser for one with a file
  # cap and a field cap; `length` (`body_length/1`) still caps JSON and
  # urlencoded bodies.
  defp parsers(conn) do
    if media_upload?(conn) do
      file_length = Barkpark.Media.upload_ceiling_bytes()

      [
        :urlencoded,
        {BarkparkWeb.MediaMultipartParser,
         file_length: file_length, field_length: @media_field_body_length},
        :json
      ]
    else
      [:urlencoded, :multipart, :json]
    end
  end

  defp route_limit(conn) do
    if media_upload?(conn) do
      "#{format_bytes(Barkpark.Media.upload_ceiling_bytes())} for a file part, " <>
        "#{format_bytes(@media_field_body_length)} for anything else"
    else
      format_bytes(body_length(conn))
    end
  end

  defp format_bytes(bytes) when bytes >= 1_000_000 and rem(bytes, 1_000_000) == 0,
    do: "#{div(bytes, 1_000_000)} MB"

  defp format_bytes(bytes) when bytes >= 1024 * 1024,
    do: "#{Float.round(bytes / (1024 * 1024), 1)} MiB"

  defp format_bytes(bytes) when bytes >= 1024, do: "#{div(bytes, 1024)} KiB"
  defp format_bytes(bytes), do: "#{bytes} bytes"

  # Emit a canonical §9 error envelope from parse_body's rescue (it runs before
  # any controller, so there's no action_fallback here). Routes through the ONE
  # shared emitter, which stamps hint + request_id via Content.Errors and halts —
  # retiring this path's inline copy of the request_id logic.
  defp parse_error_json(conn, status, %{code: code, message: message}) do
    BarkparkWeb.ErrorResponse.emit_custom(conn, status, code, message)
  end
end
