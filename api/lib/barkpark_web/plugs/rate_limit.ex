defmodule BarkparkWeb.Plugs.RateLimit do
  @moduledoc """
  Per-token, method-class, and dataset-aware token-bucket rate limiting.

  Reads (`GET`/`HEAD`) and writes (other verbs) are billed against
  separate buckets. Limits come from
  `config :barkpark, :rate_limits` with per-dataset overrides in
  `datasets: %{"ds" => %{read: N, write: M}}` and per-token overrides in
  `tokens: %{"<api_token id>" => %{read: N}}`. A credential bucket is keyed on a
  RESOLVED token id — api_token or SCIM token, see `@principal_resolvers` —
  NEVER on the raw Authorization header. Unauthenticated callers, and callers
  presenting a bearer no resolver can verify, are bucketed by client IP,
  resolved through `Barkpark.RateLimiter.client_ip/1`
  — never `conn.remote_ip`, which behind the co-located Caddy is ALWAYS
  loopback and collapsed the whole anonymous internet into one shared bucket.

  A caller with no Bearer but a valid SESSION COOKIE (`session["api_token"]`
  or `session["user_session"]`) resolves its OWN bucket too, keyed distinctly
  from both the Bearer and IP cases -- see `session_principal_id/1`
  (task-2c31de0cf6597d32). That bucket's WRITE budget defaults to
  `:session_write_per_minute` (180/min) rather than `:write_per_minute`
  (60/min): a server-side proxy fronting many human editors through one
  egress IP and/or one shared credential (Barkpark Studio) otherwise collapses
  every editor into one 60/min bucket the moment two of them type at once.

  A Bearer token whose `owner_user_id` names ONE human -- a personal PAT, or
  an app token minted via `POST /v1/auth/app-tokens` (one per editor email,
  `owner_user_id` always set) -- gets that SAME wider default too, keyed
  `:owned` (task-2c31de0cf6597d32 follow-up): Studio's editors authenticate
  to Barkpark with a per-editor Bearer, not a session cookie, so the session
  branch alone left them on the flat 60/min default. A Bearer with no owner
  (a shared/service credential) stays `:verified`, at 60/min, unchanged.
  SCIM/anonymous budgets are untouched by either of these -- only a resolved
  SESSION or OWNED principal ever sees the wider default.

  A LOGIN-SESSION token sent as a Bearer (`POST /v1/auth/login`'s `token`,
  which `OptionalSessionToken` accepts as a bearer since task-ce99fd602a697010)
  is the same `:session` principal as the `user_session` cookie, keyed on the
  same user: it is how Barkpark Studio's account sign-in (J67) writes. Without
  its resolver every signed-in editor fell to the one per-IP 60/min bucket of
  the studio's egress address.

  A registered chat host (`Authorization: Host <cred>`) gets its own bucket
  too, keyed `token:host:<host id>`, but ONLY on a mount that opts in with
  `principal: :chat_host` — `pipeline :registered_chat_host` is the one
  (task-fd330c87f48b0b87). Its WRITE default is `:host_write_per_minute`
  (2400/min): the host posts one `/v1/chat-host/events` per text_delta, about
  20 a second per streaming turn, and on the anonymous 60/min a reply was
  refused mid-turn. A credential `ChatHosts.authenticate/1` does not accept
  stays on the IP bucket, and every other mount never reads the Host scheme.

  ## The `:browser` class — SHADOW ONLY (charter D2/D4 Gate A)

  A mount may pass `class: :browser` to meter a browser pipeline. That path is
  LOG-ONLY: a caller past the budget is served its 200, one line is logged, and
  a `would_429` measurement is emitted on `[:barkpark, :rate_limit, :shadow]`
  with `class: :browser` metadata — a DIMENSION on the existing route class,
  never a sixth class (charter D9). It refuses nobody unless a human sets
  `BARKPARK_RATE_LIMIT_BROWSER_ENFORCE=true` against observed shadow data.
  `BARKPARK_RATE_LIMIT_BROWSER_ENABLED=false` is the kill switch and skips the
  bucket entirely. The five HTML browser pipelines mount it (`:browser`,
  `:scoped_browser`, `:shared_studio_browser`, `:shared_paper_browser`,
  `:workspace_browser` — charter D7, slice 8).
  """

  import Plug.Conn

  require Logger

  alias Barkpark.{Content.Errors, RateLimiter}

  @read_methods ~w(GET HEAD)

  @shadow_event [:barkpark, :rate_limit, :shadow]

  # No interpolation, by design — see `browser_refuse/2`. The retry interval
  # travels in the `retry-after` header, which is where a client reads it.
  @html_429 """
  <!DOCTYPE html>
  <html lang="en"><head><meta charset="utf-8">
  <title>Too many requests</title></head>
  <body>
  <h1>Too many requests</h1>
  <p>You are reading faster than this server serves. Please retry after the
  interval given in this response's Retry-After header.</p>
  </body></html>
  """

  def init(opts), do: opts

  # THE MOUNT DECIDES THE CLASS, AND SILENCE MEANS "AS BEFORE".
  #
  # Every option-less `plug(BarkparkWeb.Plugs.RateLimit)` line in router.ex
  # has `opts` `[]` here and falls to the method
  # clause below — byte-identical keys, budgets and refusals to what those
  # pipelines got before `:browser` existed. A browser pipeline opts IN with
  # `plug(BarkparkWeb.Plugs.RateLimit, class: :browser)`, as the five HTML
  # browser pipelines in router.ex do (charter D7, slice 8).
  def call(conn, opts) do
    # ONE `RateLimiter.check/2` CALL SITE, DELIBERATELY.
    # `rate_limiter_scoped_key_coverage_test.exs` walks the AST of every module
    # that meters and pins the census of check/2 call sites (8 across the tree,
    # exactly ONE of them here). A second `check` call for the browser class
    # reds that census — so the browser class differs from the method classes in
    # what it PLANS (budget, key) and what it does when the bucket is empty, and
    # not in how it debits.
    case plan(conn, opts) do
      # The kill switch, and it short-circuits BEFORE any key is built: no
      # bucket is created and check/2 is never reached.
      :skip ->
        conn

      {class, per_minute, key} ->
        case RateLimiter.check(RateLimiter.scoped_key(conn, key), bucket_opts(per_minute)) do
          :ok -> conn
          :rate_limited -> limited(conn, class, key, per_minute)
        end
    end
  end

  # THE MOUNT DECIDES THE CLASS, AND SILENCE MEANS "AS BEFORE".
  #
  # Every option-less `plug(BarkparkWeb.Plugs.RateLimit)` line in router.ex
  # has `opts` `[]` here and falls to the method
  # clause — byte-identical keys, budgets and refusals to what those pipelines
  # got before `:browser` existed. A browser pipeline opts IN with
  # `plug(BarkparkWeb.Plugs.RateLimit, class: :browser)`, as the five HTML
  # browser pipelines in router.ex do (charter D7, slice 8).
  defp plan(conn, opts) do
    case class_opt(opts) do
      :browser -> browser_plan(conn)
      :presence_focus -> presence_focus_plan(conn)
      :view -> class_plan(conn, :view)
      :read -> class_plan(conn, :read)
      _ -> class_plan(conn, delivery_or(conn, method_class(conn.method)), principal_opt(opts))
    end
  end

  # `principal: :chat_host` — the ONE mount that accepts `Authorization: Host`
  # (`pipeline :registered_chat_host`). Any other mount leaves the Host scheme
  # unread, so a real host credential sent to, say, `/v1/auth/request-magic-link`
  # is anonymous there and spends its IP's budget, not the host's wider one.
  defp principal_opt(opts) when is_list(opts), do: Keyword.get(opts, :principal)
  defp principal_opt(%{} = opts), do: Map.get(opts, :principal)
  defp principal_opt(_), do: nil

  # A media DELIVERY GET (the bytes at /media/files, /media/renditions and their
  # mirrors, marked by `DeliveryAccept`) is billed to its own `:delivery` bucket
  # (task-fe397d8f5f0a2c47). A Paper with 168 videos and 232 images made ~400 GETs
  # from one reader; on the 300/min JSON read bucket 21 came back 429 and the
  # browser never retries a media src, so they stayed broken. Every Range request of
  # one <video> is a GET too. The bucket key carries the class, so the JSON read
  # bucket of the same reader is unchanged.
  defp delivery_or(conn, :read), do: if(conn.private[:bp_delivery], do: :delivery, else: :read)
  defp delivery_or(_conn, class), do: class

  defp class_opt(opts) when is_list(opts), do: Keyword.get(opts, :class)
  defp class_opt(%{} = opts), do: Map.get(opts, :class)
  defp class_opt(_), do: nil

  # `class: :read` bills a POST that only reads (the GROQ query endpoint takes
  # long queries as POST, as Sanity's does) to the read bucket.
  defp class_plan(conn, class, scheme \\ nil) do
    dataset = conn.path_params["dataset"]
    {principal_class, key, token_id} = bucket_key(conn, class, dataset, scheme)
    per_minute = limit_per_minute(class, dataset, principal_class, token_id)
    {class, per_minute, key}
  end

  # task-db8de40bbc928c54 — a REAL enforced class, unlike :browser's
  # shadow-only one: `limited/4`'s catch-all clause already refuses any
  # non-:browser class with the standard JSON 429, so no new refusal path is
  # needed. Its OWN key (bucket_key/3 embeds `class` into the key string for
  # every principal kind already) means a focus burst can never debit, or be
  # debited by, the write bucket the same principal's content saves use.
  defp presence_focus_plan(conn) do
    dataset = conn.path_params["dataset"]
    {_principal_class, key, _token_id} = bucket_key(conn, :presence_focus, dataset)
    per_minute = limit_per_minute(:presence_focus, dataset, nil)
    {:presence_focus, per_minute, key}
  end

  @doc false
  # Gate B's seam (`BarkparkWeb.LiveMeter`, charter D4): the /live socket meter
  # reads the SAME kill switch, per-minute budget and bucket shape as this
  # plug's `:browser` class, so the two gates cannot drift apart. `:skip` when
  # the class is switched off.
  @spec browser_budget() :: :skip | {pos_integer(), keyword()}
  def browser_budget do
    cfg = Application.get_env(:barkpark, :rate_limits, [])

    if browser_enabled?(cfg) do
      per_minute = browser_per_minute(cfg)
      {per_minute, bucket_opts(per_minute)}
    else
      :skip
    end
  end

  @doc false
  def shadow_event, do: @shadow_event

  defp browser_plan(conn) do
    cfg = Application.get_env(:barkpark, :rate_limits, [])

    if browser_enabled?(cfg) do
      per_minute = browser_per_minute(cfg)

      {_principal_class, key, _token_id} =
        bucket_key(conn, :browser, conn.path_params["dataset"])

      {:browser, per_minute, key}
    else
      :skip
    end
  end

  # THE SHADOW PATH — CHARTER D2, AND IT MAY NEVER REFUSE ANYBODY.
  #
  # An empty bucket on the browser class does NOT halt the conn. It logs one
  # line, emits a `would_429` measurement, and returns the conn untouched so the
  # request is served exactly as if no limiter ran. Promotion to enforcing is a
  # separate, explicit human decision against observed shadow data
  # (`:browser_enforce`, default false) — never a side effect of this slice
  # merging. A false-positive 429 on a real reader is the epic's one-way door,
  # and this clause is the door being held shut.
  #
  # `would_429` is a DIMENSION, never a sixth route class (charter D9): the
  # telemetry metadata carries `class: :browser` and the measurement is the
  # counter. Carrying it into RequestStats' per-class objects edits
  # `request_stats.ex`, which is outside this slice's fence; this event is the
  # seam that slice consumes.
  defp limited(conn, :browser, key, per_minute) do
    retry_after = retry_after_seconds(per_minute)

    Logger.warning(
      "rate_limit shadow would_429 class=browser key=#{key} " <>
        "per_minute=#{per_minute} retry_after=#{retry_after} " <>
        "method=#{conn.method} path=#{logged_path(conn)}"
    )

    :telemetry.execute(
      @shadow_event,
      %{would_429: 1},
      %{class: :browser, key: key, per_minute: per_minute, retry_after: retry_after}
    )

    if browser_enforce?(Application.get_env(:barkpark, :rate_limits, [])) do
      browser_refuse(conn, retry_after)
    else
      conn
    end
  end

  # THE 14 API PIPELINES: UNCHANGED, AND THAT MEANS THE BYTES TOO.
  #
  # This clause reaches `json_refuse/2` DIRECTLY, never the negotiating
  # `browser_refuse/2`. The first draft of this slice routed both classes
  # through one negotiating helper, and the comment here said "unchanged, still
  # a hard refusal" — true about WHETHER these pipelines refuse, false about
  # WHAT they return: an API caller sending `Accept: text/html` (every browser,
  # and curl with browser headers) started getting `<!DOCTYPE html>` where a
  # documented JSON envelope had always been. Charter D4 scopes the content
  # negotiation to the NEW `:browser` class — it is a property of that class,
  # not of refusal in general. `rate_limit_browser_shadow_test.exs` pins that
  # `Accept` has NO influence on a `:read`/`:write` refusal.
  defp limited(conn, class, key, per_minute),
    do: json_refuse(conn, retry_after_seconds(per_minute), budget(class, key, per_minute))

  # Content-negotiated refusal — REACHABLE ONLY FROM THE `:browser` CLASS, and
  # only once a human has set `:browser_enforce`. A browser asking for HTML gets
  # HTML; anything else on that class falls through to the same JSON envelope
  # the API classes use, so there is exactly one refusal body shape per
  # (class, accept) pair and no third one hiding in here.
  defp browser_refuse(conn, retry_after) do
    if wants_html?(conn) do
      # THE BODY IS A COMPILE-TIME LITERAL, AND THAT IS THE POINT.
      #
      # It used to interpolate `retry_after`, which made the argument to
      # `html/2` a runtime-computed binary — and Sobelow's XSS.HTML flags any
      # non-literal body regardless of provenance, so this module reddened the
      # Sobelow regression gate. An advisory red still TRANSFERS to main on
      # merge and becomes the next lane's inherited red, so "it blocks nothing"
      # was never a reason to ship it.
      #
      # Nothing is lost. Charter D4 asks for a content-negotiated HTML 429
      # "+ Retry-After", and Retry-After IS the header set on the line below —
      # the integer never needed to appear in the body. The page points the
      # reader at that header instead, which is the value a client should
      # actually obey.
      conn
      |> put_resp_header("retry-after", Integer.to_string(retry_after))
      |> put_status(429)
      |> Phoenix.Controller.html(@html_429)
      |> halt()
    else
      json_refuse(conn, retry_after)
    end
  end

  # THE PRE-BROWSER REFUSAL, MOVED AND NOT REWRITTEN. Byte-for-byte what
  # `call/2` did on main for a `:read`/`:write` 429: the `retry-after` header,
  # the `Errors.to_envelope` status, and the `%{error: …}` JSON body. It reads
  # nothing off the request, so no `Accept` value can change its output.
  defp json_refuse(conn, retry_after, budget \\ nil) do
    details =
      if budget,
        do: %{retry_after: retry_after, budget: budget},
        else: %{retry_after: retry_after}

    env = Errors.to_envelope({:error, :rate_limited, details}, conn)

    conn
    |> put_resp_header("retry-after", Integer.to_string(retry_after))
    |> put_status(env.status)
    |> Phoenix.Controller.json(%{error: Map.delete(env, :status)})
    |> halt()
  end

  defp wants_html?(conn) do
    conn
    |> get_req_header("accept")
    |> Enum.any?(&String.contains?(&1, "text/html"))
  end

  defp method_class(method) when method in @read_methods, do: :read
  defp method_class(_), do: :write

  # Kill switch + budget, same `config :barkpark, :rate_limits` keyword list the
  # read/write budgets already live in, so runtime.exs tunes all three through
  # one BARKPARK_RATE_LIMIT_* block. Shadow is ON by default because a shadow
  # that is off observes nothing; ENFORCE is off by default because D2 says so.
  # The shadow line names the request path, except on a `log: false` route
  # (`BarkparkWeb.Endpoint.request_log_level/1`): its path carries a secret
  # (a sign-in, reset or confirm link token), so the line names the route.
  defp logged_path(conn) do
    case Phoenix.Router.route_info(BarkparkWeb.Router, conn.method, conn.path_info, conn.host) do
      %{log: false, route: route} -> route
      _ -> conn.request_path
    end
  end

  defp browser_enabled?(cfg), do: Keyword.get(cfg, :browser_enabled, true) != false

  defp browser_enforce?(cfg), do: Keyword.get(cfg, :browser_enforce, false) == true

  defp browser_per_minute(cfg) do
    case Keyword.get(cfg, :browser_per_minute, 600) do
      n when is_integer(n) and n > 0 -> n
      _ -> 600
    end
  end

  # `principal_class` (`:session` | `:owned` | `:verified` | `:anonymous`,
  # from `bucket_key/3`) only ever widens the WRITE default, and only for a
  # bucket keyed on an editor's OWN resolved session or OWN owned token
  # (task-2c31de0cf6597d32 and its follow-up: Studio proxies many editors
  # through one server-side credential/egress IP, so without this every
  # editor shared one 60/min bucket). A dataset override, when set, still
  # wins outright — an operator clamping a specific dataset's abuse ceiling
  # means it regardless of who is asking. Plain Bearer/scim/anonymous(IP)
  # traffic is UNCHANGED: default_per_minute/3 only branches on `:session`
  # and `:owned`, so every other principal_class keeps the exact
  # byte-identical :write_per_minute default this function always returned.
  #
  # A token override (`tokens: %{"<api_token id>" => %{read: N}}`) wins over
  # both: it names one credential, such as a site's build token that
  # prerenders pages in parallel (task-96c1255dd45eeb41).
  defp limit_per_minute(class, dataset, principal_class, token_id \\ nil) do
    cfg = Application.get_env(:barkpark, :rate_limits, [])
    default = default_per_minute(cfg, class, principal_class)

    case token_override(cfg, token_id, class) || dataset_override(cfg, dataset, class) do
      nil -> default
      n when is_integer(n) and n > 0 -> n
      _ -> default
    end
  end

  defp token_override(_cfg, nil, _class), do: nil

  # `token_id` is the resolved principal, `"api:<api_token id>"` for an
  # api_token; the config names the api_token id alone.
  defp token_override(cfg, token_id, class) do
    id = String.replace_prefix(to_string(token_id), "api:", "")

    case Map.get(Keyword.get(cfg, :tokens, %{}) || %{}, id) do
      %{} = overrides -> Map.get(overrides, class)
      _ -> nil
    end
  end

  defp default_per_minute(cfg, :read, _principal_class),
    do: Keyword.get(cfg, :read_per_minute, 300)

  defp default_per_minute(cfg, :delivery, _principal_class),
    do: Keyword.get(cfg, :delivery_per_minute, 3_000)

  # `:session` (a cookie-resolved editor, task-2c31de0cf6597d32) and `:owned`
  # (a Bearer whose owner_user_id names that same ONE human, the follow-up)
  # are the same interactive-editor budget by the same config knob — the
  # distinction is HOW the principal was resolved, not what it should get.
  defp default_per_minute(cfg, :write, class) when class in [:session, :owned] do
    case Keyword.get(cfg, :session_write_per_minute, 180) do
      n when is_integer(n) and n > 0 -> n
      _ -> Keyword.get(cfg, :write_per_minute, 60)
    end
  end

  # A registered chat host (task-fd330c87f48b0b87). It posts one event per
  # text_delta, ~20 a second while a turn streams, plus a heartbeat every 15 s.
  # 2400/min refills 40 a second — two turns streaming at once at provider pace
  # — and a full bucket holds 2400, about 16 back-to-back 150-delta replies.
  # Fixed per host, not per IP: the host's credential, not its address, is the
  # thing an operator enrolled and can revoke.
  defp default_per_minute(cfg, :write, :host) do
    case Keyword.get(cfg, :host_write_per_minute, 2_400) do
      n when is_integer(n) and n > 0 -> n
      _ -> 2_400
    end
  end

  defp default_per_minute(cfg, :write, _principal_class),
    do: Keyword.get(cfg, :write_per_minute, 60)

  # task-db8de40bbc928c54 — generous and fixed (no :session widening the way
  # :write does): presence/focus churn is UI chrome, not a content write, so
  # it never needed `session_write_per_minute`'s per-editor reasoning. 600/min
  # = 10/sec, well above normal cursor/selection event cadence, bounded so a
  # genuinely runaway client still cannot flood the presence room forever.
  defp default_per_minute(cfg, :presence_focus, _principal_class),
    do: Keyword.get(cfg, :presence_focus_per_minute, 600)

  # task-5feac4e826cff9a5 — `POST .../v1/data/views/:dataset`. An anonymous
  # caller is one browser, keyed by IP: 60 views a minute is far above a
  # reader's pace and bounds a script inflating counts. A token caller is a
  # site's server forwarding every visitor's views, so it gets 6000.
  defp default_per_minute(cfg, :view, :anonymous),
    do: Keyword.get(cfg, :view_per_minute, 60)

  defp default_per_minute(cfg, :view, _principal_class),
    do: Keyword.get(cfg, :view_token_per_minute, 6_000)

  defp dataset_override(_cfg, nil, _class), do: nil

  defp dataset_override(cfg, dataset, class) do
    ds_map = Keyword.get(cfg, :datasets, %{}) || %{}

    case Map.get(ds_map, dataset) do
      %{} = overrides -> Map.get(overrides, class)
      _ -> nil
    end
  end

  defp bucket_opts(per_minute) do
    [capacity: per_minute, refill_per_sec: per_minute / 60.0]
  end

  # Returns `{principal_class, key}` — the class feeds `limit_per_minute/3`
  # (ONLY `:session` ever widens a budget; see there), the key is what
  # `check/2` debits exactly as before.
  defp bucket_key(conn, class, dataset, scheme \\ nil) do
    scope = dataset || "global"

    {principal_class, key, token_id} =
      case principal_id(conn, scheme) do
        nil ->
          # The trust boundary, NOT the raw peer. Every prod instance runs Caddy
          # on the box dialling localhost:4000, so `conn.remote_ip` is always
          # 127.0.0.1 for anonymous traffic and this bucket was ONE global
          # read/write budget for the entire internet — a single caller starved
          # every other anonymous caller. `client_ip/1` believes the chain only
          # when the peer is a trusted front and takes the rightmost non-proxy
          # hop, so a direct caller still cannot pick its own key.
          {:anonymous, "ip:#{RateLimiter.client_ip(conn)}:#{class}:#{scope}", nil}

        {:session, token_id} ->
          {:session, "token:#{token_id}:#{class}:#{scope}", token_id}

        {:owned, token_id} ->
          {:owned, "token:#{token_id}:#{class}:#{scope}", token_id}

        # No token_id: a host id is not an api_token id, so no `tokens:`
        # override can ever name it.
        {:host, host_id} ->
          {:host, "token:#{host_id}:#{class}:#{scope}", nil}

        token_id ->
          {:verified, "token:#{token_id}:#{class}:#{scope}", token_id}
      end

    # The per-test scope suffix used to be appended HERE, and this plug was the
    # ONLY metered surface that honoured it. It now lives in
    # `RateLimiter.scoped_key/2`, applied at the `check/2` call site above
    # exactly as the other seven sites apply it — so `bucket_key/3` returns the
    # production key and one helper owns the seam. The suffix is byte-identical
    # to what the clause removed from here produced.
    {principal_class, key, token_id}
  end

  # THE BUCKET KEY MAY ONLY BE DERIVED FROM A VERIFIED PRINCIPAL — AND EVERY
  # CREDENTIAL KIND THIS PLUG METERS NEEDS A RESOLVER IN THE LIST BELOW.
  #
  # This used to be `hash_token(raw)` straight off the Authorization header — a
  # bare :crypto.hash/2 with no verify and no Repo lookup, so the bucket key was
  # a pure function of a string the CALLER writes. Attaching a fresh random
  # bearer to every request minted a fresh full bucket every request, and every
  # throttle downstream of this plug became caller-selectable. It is the exact
  # shape `Barkpark.RateLimiter.client_ip/1` exists to close for the IP half
  # ("a bucket is only a limit if the client cannot choose its own key"), left
  # open on the token half: sanitising or re-hashing an unverified header does
  # not help, because the attacker still chooses among the sanitised values.
  #
  # The blast radius was not just the data API. `pipeline :user_auth` runs this
  # plug as its ONLY meter (router.ex: "RateLimit keys on IP here (anonymous),
  # which is the brute-force defense for login" — which was false the moment a
  # bearer was present), and `POST /v1/auth/request-reset` /
  # `/request-magic-link` each send one email to a caller-named third party per
  # request. `AuthWriteRateLimit` is mounted on `/v1/auth/register` ONLY, so a
  # rotating bearer turned those two routes into an unbounded outbound-mail
  # amplifier and burned the per-account login lockout across every account.
  #
  # THE HALF THAT IS EASY TO GET WRONG, and did get shipped wrong once: falling
  # back to the IP bucket for everything `Auth.verify_token/1` cannot resolve
  # treats "a credential of a DIFFERENT kind" as "no credential at all". A SCIM
  # bearer is a `Barkpark.Scim.Token`, not an `ApiToken`, so `pipeline :scim`
  # (which meters BEFORE `RequireScimToken` resolves anything) collapsed an
  # entire IdP's provisioning traffic — many requests from one egress address is
  # SCIM's normal operating mode — into the anonymous per-IP budget. 18 SCIM
  # tests went 429. `verify_token/1` is the resolver for ONE credential kind,
  # not the definition of "verified".
  #
  # So the invariant is two-sided, and both sides are load-bearing:
  #
  #   * a VERIFIED identity of ANY kind keys its own bucket;
  #   * the IP bucket is for callers who presented no identity this server can
  #     verify at all — an unresolvable bearer buys them nothing.
  #
  # @principal_resolvers IS THE REGISTRY. A new bearer-shaped credential kind
  # metered by this plug adds a line HERE, and
  # `RateLimitPrincipalCoverageTest` reds until it does: that test reads the
  # router, finds every pipeline mounting this plug, and refuses any credential
  # plug it does not know a resolver for. Order is cheapest-and-commonest
  # first; each is an indexed hash lookup and the first hit wins.
  #
  # Non-Bearer schemes never match the Bearer clause. `PreviewToken` reads
  # `Authorization: Preview <jwt>` and keys on IP. `RequireChatHost` reads
  # `Authorization: Host <cred>`, which `@host_resolvers` below resolves — but
  # only on a mount passing `principal: :chat_host` (task-fd330c87f48b0b87).
  #
  # COST, deliberately paid: up to one indexed `token_hash` lookup per resolver
  # per BEARER-carrying request, ahead of the meter. A LIVE credential stops at
  # its own resolver (one lookup for an api_token, two for a SCIM token); only a
  # bearer that resolves to nothing pays the full list. On `:api` and its
  # siblings the api_token lookup already happens a few plugs later
  # (`OptionalToken` → `Auth.verify_token/1`), so the marginal cost there is one
  # cached index hit — and under the rotating-bearer flood this closes, the
  # attacker used to reach that same lookup unthrottled with no limit ever
  # binding, so the change still REDUCES the database work a flood can force.
  # None of it runs for a request that presents no bearer, which is the whole
  # anonymous surface.
  @principal_resolvers [
    # kind, {module, function} resolving a raw bearer to a stable id, an
    # `{id, owner_user_id}` pair, or nil. The kind is part of the bucket key,
    # so ids from two credential tables can never collide into one bucket.
    # `Auth.verify_token_principal/1` returns the pair (api_token carries
    # `owner_user_id`); `Scim.resolve_token_id/1` returns a bare id — a SCIM
    # token has no owner concept, so it is never `:owned`.
    {"api", {Barkpark.Auth, :verify_token_principal}},
    # A login-session bearer (Studio account sign-in, J67): `{:session, id}`,
    # keyed "user:<id>" like the `user_session` cookie, so one human holding
    # both is one bucket. Ahead of SCIM because Studio typing is the hot path.
    {"user", {__MODULE__, :login_session_principal}},
    {"scim", {Barkpark.Scim, :resolve_token_id}}
  ]

  # `Authorization: Host <cred>`, read ONLY under `principal: :chat_host`. The
  # same `ChatHosts.authenticate/1` `RequireChatHost` runs next, so a revoked,
  # expired, unenrolled or made-up credential resolves to nil and keys on IP.
  @host_resolvers [{"host", {__MODULE__, :chat_host_principal}}]

  # Returns a bare id/kind-string for a `:verified` (Bearer-resolved, no
  # owner) principal, `{:owned, id}` for a Bearer-resolved principal whose
  # `owner_user_id` names ONE human (task-2c31de0cf6597d32 follow-up),
  # `{:session, id}` for a session-cookie-resolved one, or nil for anonymous.
  # The wrappers are how `bucket_key/3` tells the three apart — a
  # Bearer-presenting caller is `:verified`/`:owned` even if ITS token also
  # happens to ride a cookie elsewhere, because the Bearer branch always wins
  # here first (same precedence `OptionalSessionToken` documents for token
  # resolution).
  defp principal_id(conn, :chat_host),
    do: chat_host_principal_id(conn) || principal_id(conn, nil)

  defp principal_id(conn, _scheme) do
    case conn.assigns[:api_token] do
      # Free path: a plug ahead of us already resolved this bearer. Nothing in
      # the tree mounts RateLimit after token resolution today, so this is a
      # forward-compatibility branch, not the hot one. The struct already
      # carries owner_user_id, so this path gets the same :owned treatment as
      # the live resolver below, at zero extra cost.
      %Barkpark.Auth.ApiToken{id: id, owner_user_id: owner} when is_binary(id) ->
        if is_binary(owner), do: {:owned, "api:" <> id}, else: "api:" <> id

      _ ->
        verified_bearer_id(conn) || session_principal_id(conn)
    end
  end

  # Same shape `RequireChatHost` accepts: exactly one Authorization header.
  defp chat_host_principal_id(conn) do
    case get_req_header(conn, "authorization") do
      ["Host " <> raw] when byte_size(raw) > 0 -> resolve(raw, @host_resolvers)
      _ -> nil
    end
  end

  # A host credential to `{:host, host_id}`, or nil. Public only because
  # `@host_resolvers` applies it by {module, function}.
  @doc false
  def chat_host_principal(raw) when is_binary(raw) do
    case Barkpark.ChatHosts.authenticate(raw) do
      {:ok, %{id: id}} when is_binary(id) -> {:host, id}
      _ -> nil
    end
  end

  def chat_host_principal(_), do: nil

  defp verified_bearer_id(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> raw] when byte_size(raw) > 0 -> resolve(raw, @principal_resolvers)
      _ -> nil
    end
  end

  # THE SESSION HALF OF THE SAME INVARIANT — task-2c31de0cf6597d32.
  #
  # Every `:scoped_mutate`-shaped pipeline mounts RateLimit BEFORE the plug
  # that would actually resolve a session cookie (OptionalSessionToken /
  # RequireBearerOrSessionToken), for the same cheapest-first reason Bearer
  # resolution happens here instead of downstream. Left unresolved, a
  # session-cookie-only caller fell to the anonymous IP bucket — harmless for
  # one browser, but Barkpark Studio proxies MANY editors through one
  # server-side egress IP (and, before #22180, one shared Bearer token), so
  # every editor shared one write budget either way. Resolving the session
  # here, exactly like the Bearer branch above, gives each editor's own
  # credential its own bucket.
  #
  # Two session shapes, same precedence `OptionalSessionToken.call/2` already
  # uses (token wins when present): `session["api_token"]` (Studio's
  # token-sign-in cookie, `/login`) resolves through the SAME indexed
  # `Auth.verify_token_id/1` the Bearer branch already pays for — no new cost
  # shape. `session["user_session"]` (an account/SSO login, task-27006bc4)
  # resolves through `Accounts.verify_user_session/1`, which also runs again
  # downstream in `OptionalSessionToken` once that plug mounts — doubling one
  # lookup, the same price the Bearer branch already pays when `:api`'s
  # `OptionalToken` re-resolves the same token a few plugs later.
  #
  # `get_session/2` raises when `:fetch_session` has not run yet. Only the
  # `:scoped_mutate`/`:scoped_media_mutate`-shaped pipelines that mount
  # `:fetch_session` ahead of RateLimit can ever carry a session cookie worth
  # reading, so a conn without one simply has nothing to read — rescued, not
  # special-cased, so a pipeline ordering change can never 500 a request here.
  defp session_principal_id(conn) do
    case session_value(conn, "api_token") do
      raw when is_binary(raw) and raw != "" ->
        case Barkpark.Auth.verify_token_id(raw) do
          id when is_binary(id) -> {:session, "api:" <> id}
          _ -> session_user_principal_id(conn)
        end

      _ ->
        session_user_principal_id(conn)
    end
  end

  defp session_user_principal_id(conn) do
    case session_value(conn, "user_session") do
      raw when is_binary(raw) and raw != "" ->
        case login_session_principal(raw) do
          {:session, id} -> {:session, "user:" <> id}
          nil -> nil
        end

      _ ->
        nil
    end
  end

  # A login session (cookie value or bearer) to its user's id, or nil. Public
  # only because `@principal_resolvers` applies it by {module, function}.
  @doc false
  def login_session_principal(raw) when is_binary(raw) do
    case Barkpark.Accounts.verify_user_session(String.trim(raw)) do
      {%Barkpark.Accounts.User{id: id}, _session} when is_binary(id) -> {:session, id}
      _ -> nil
    end
  end

  def login_session_principal(_), do: nil

  defp session_value(conn, key) do
    get_session(conn, key)
  rescue
    # No :fetch_session upstream on this pipeline — nothing to read, same as
    # an absent cookie. See the moduledoc comment above session_principal_id/1.
    ArgumentError -> nil
  end

  defp resolve(_raw, []), do: nil

  defp resolve(raw, [{kind, {mod, fun}} | rest]) do
    case apply(mod, fun, [raw]) do
      # `verify_token_principal/1`'s shape: owned iff owner_user_id is set.
      {id, owner_user_id} when is_binary(id) and is_binary(owner_user_id) ->
        {:owned, kind <> ":" <> id}

      {id, _owner_user_id} when is_binary(id) ->
        kind <> ":" <> id

      # A login-session resolver: the editor's own session budget.
      {:session, id} when is_binary(id) ->
        {:session, kind <> ":" <> id}

      # The chat-host resolver: the host's own streaming budget.
      {:host, id} when is_binary(id) ->
        {:host, kind <> ":" <> id}

      # A bare-id resolver (e.g. Scim.resolve_token_id/1) — no owner concept.
      id when is_binary(id) ->
        kind <> ":" <> id

      _ ->
        resolve(raw, rest)
    end
  rescue
    # The limiter must never be the thing that 500s a request. A database blip
    # (or a test process without sandbox ownership) degrades to the IP bucket —
    # fail-CLOSED in the sense that matters here: the caller gets the SMALLER,
    # unforgeable budget, never a fresh one. Scoped to ONE resolver so a broken
    # one does not mask the rest.
    _ -> resolve(raw, rest)
  catch
    :exit, _ -> resolve(raw, rest)
  end

  # Which budget ran out (task-fba67efa7f61c678): a caller sharing a token with
  # a background writer got 429 on single edits and could not tell which bucket
  # was spent. Named by its class, size, dataset scope and the kind of principal
  # it is keyed on (a token, or the client's IP), never by an id or an address.
  defp budget(class, key, per_minute) do
    principal = if String.starts_with?(key, "ip:"), do: "ip", else: "token"

    %{
      class: to_string(class),
      per_minute: per_minute,
      scope: key |> String.split(":") |> List.last(),
      principal: principal
    }
  end

  defp retry_after_seconds(per_minute) when is_integer(per_minute) and per_minute > 0 do
    max(1, div(60 + per_minute - 1, per_minute))
  end

  defp retry_after_seconds(_), do: 60
end
