defmodule BarkparkCloud.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    # gh-9531 residual FAIL-CLOSED (task-eeabfd9bf3ed8371): resolve the two
    # deployment values that used to be compile-time module attributes once,
    # HERE, so a malformed PLATFORM_BASE_DOMAIN / TEMPLATES_REPO_URL refuses the
    # node at boot. Both readers RAISE rather than falling back to the
    # barkpark.cloud / upstream-repo defaults — a silent fallback IS the defect
    # in a new costume (the operator believes their zone/fork is set while the
    # plane keeps minting `*.barkpark.cloud` FQDNs and handing out OUR clone
    # URL). Without this the first observation of a typo would be a customer's
    # wrong site URL or a stranger's failed deploy. Unset env keeps the
    # historical literals, so this is a no-op for every deployment that has not
    # opted in.
    _ = BarkparkCloud.Registry.Barkpark.base_domain()
    _ = BarkparkCloud.Templates.repo()

    # Say ONCE, out loud, when this plane cannot send mail. Unlike the two reads
    # above this one WARNS rather than raising: a relay-less plane is a real
    # configuration (every laptop is one). See
    # `BarkparkCloud.Mailer.warn_if_undeliverable/0` for why the Delivery rows
    # this plane already writes cannot carry the signal on their own.
    _ = BarkparkCloud.Mailer.warn_if_undeliverable()

    # Platform-admin configuration warnings (counts and variable names only):
    # the legacy email list set without PLATFORM_ADMIN_USER_IDS, or id entries
    # that are not user ids. See `BarkparkCloud.PlatformAdmins`.
    _ = BarkparkCloud.PlatformAdmins.warn_at_boot()

    children =
      [
        # The control plane's only stateful dependency: its own Postgres,
        # which stores METADATA about many independent Barkpark instances
        # (never customer content). Identity/registry schemas land in
        # cloud-8/9; this skeleton just brings the Repo up.
        BarkparkCloud.Repo,
        # oban-substrate: the job + cron engine. Positioned right after Repo (its
        # only dependency) and before Events/web so recurring jobs can fire and
        # request handlers can enqueue the moment the plane is up. Config (queues
        # + Pruner + Cron) lives in config.exs; test.exs sets testing: :manual so
        # the Sandbox stays deterministic. `fetch_env!` so a missing/typo'd config
        # block fails loudly at boot rather than silently running a zero-queue
        # Oban. Oban supervises its own queues + plugins internally, so a queue
        # crash never takes down Repo or web under :one_for_one.
        {Oban, Application.fetch_env!(:barkpark_cloud, Oban)},
        # two-factor-auth: the ETS-backed 5/min limiter on the 2FA login
        # challenge (mirrors Coolify's RateLimiter::for('two-factor')). Started
        # in every env — in test it's a singleton with reset/0 for determinism.
        BarkparkCloud.Accounts.TwoFactorRateLimiter,
        # bp-login-ux: the ETS-backed rate limiter for the device-authorization
        # login flow (poll 20/min, start 10/min per IP, approve 10/min per user).
        # Same table-owning-GenServer shape as TwoFactorRateLimiter, its OWN table
        # (key shapes differ). Started in every env with reset/0 for test determinism.
        BarkparkCloud.DeviceAuth.RateLimiter,
        # pdf-bl-console-key-custody (PDF-D94): the ETS-backed ONE-TIME stash a
        # pasted agent provider key rides between the console POST and the Go
        # worker's claim. In-memory by LAW (never-keeps custody): a restart
        # empties it and the pending job fails honestly at claim time.
        BarkparkCloud.Registry.AgentKeyStash,
        # The warm-pool size the Go worker last reported on its job poll, so
        # GET /v1/operator/warm-pool can say whether the worker will use the
        # ready boxes. In memory: a restart reads "unknown" until the next poll.
        BarkparkCloud.Registry.WarmPoolTarget,
        # azure-retail-pricing: an ETS-backed ~24h cache of Azure's global,
        # UNAUTHENTICATED Retail Prices sheet (no tenant, no credential), read to
        # stamp real monthly USD onto the neutral catalog's azure server types.
        # Same table-owning-GenServer shape as TwoFactorRateLimiter above; started
        # in every env so the cache table exists (a pricing outage degrades to nil
        # prices, never a broken catalog).
        BarkparkCloud.Azure.Pricing,
        # The :pg scope behind the live dashboard's SSE stream
        # (BarkparkCloud.Events). Started here (not in web_children) so it is up
        # in EVERY env — including test, where broadcasts are harmless no-ops —
        # and is ready before the web listener accepts the first /v1/events
        # connection.
        BarkparkCloud.Events,
        # site-spawner D22: the driver Tasks that walk a static site deploy through
        # the box's six stages. Supervised so a crashed driver is contained (never
        # takes the plane down) — but crash RECOVERY does not live here: it lives
        # on the Deployment row (claim + epoch + heartbeat), which the
        # StaleDeploymentReaper sweeps and `Sites.Deploy.resume_orphaned/0`
        # re-drives. A supervisor that restarted the Task would resume a build the
        # DB no longer believes is claimed.
        {Task.Supervisor, name: BarkparkCloud.SiteDeploySupervisor}
      ] ++ web_children()

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: BarkparkCloud.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # The cloud-12a JSON API runs on Bandit serving BarkparkCloud.Web.Router. The
  # port comes from config; `server: false` (the test default) leaves the HTTP
  # listener out of the tree entirely, since the router is exercised directly via
  # Plug.Test — no live socket needed.
  defp web_children do
    config = Application.get_env(:barkpark_cloud, BarkparkCloud.Web.Endpoint, [])

    if Keyword.get(config, :server, true) do
      [{Bandit, plug: BarkparkCloud.Web.Router, port: Keyword.get(config, :port, 4100)}]
    else
      []
    end
  end
end
