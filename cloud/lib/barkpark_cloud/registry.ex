defmodule BarkparkCloud.Registry do
  @moduledoc """
  The Barkparks registry context — the metadata store behind "one dashboard of
  all your Barkparks", and the seam the warm-pool (cloud-6) registers a new live
  server into.

  Everything here is Team-scoped: a Barkpark belongs to a Team, and the list /
  lookup functions take a Team so one Team can never see another's instances.

  Four moving parts:

    * `Barkpark`   — the registry row (one per instance). `register_barkpark/2`
      creates it (quota-gated), and `register_managed_barkpark/3` (go-live) and
      `adopt_barkpark/3` (`POST /v1/internal/barkparks`, the off-box warm-pool
      provisioner's own door) are the two shipped write paths that ride it;
      `upsert_health/2` lands the agent's health report.
    * `Provider`   — a connected cloud account. `connect_provider/3` encrypts the
      account token at rest (`Vault`) before storing it.
    * `AgentEvent` — the append-only agent event stream (`record_event/3`,
      `recent_events/2`).
    * `AgentToken` — revocable agent bearer tokens. `mint_agent_token/3` returns
      the plaintext ONCE and stores only its hash; `verify_agent_token/1` returns
      the Barkpark for a valid (unrevoked, unexpired) token; `revoke_agent_token/1`.
  """
  import Ecto.Query, warn: false
  require Logger

  alias BarkparkCloud.Repo
  alias BarkparkCloud.Accounts.{Team, TeamMembership, User}
  alias BarkparkCloud.Billing
  alias BarkparkCloud.Billing.Subscription
  alias BarkparkCloud.GitHub.CommitDistance
  alias BarkparkCloud.FailureCopy
  alias BarkparkCloud.Notifications
  alias BarkparkCloud.Notifications.AbandonmentPolicy
  alias BarkparkCloud.Notifications.DeploymentFailedPolicy
  alias BarkparkCloud.Workers.DeploymentAlertWorker

  alias BarkparkCloud.Registry.{
    AgentEvent,
    AgentToken,
    AppTokenWorkspace,
    Barkpark,
    Deployment,
    DomainVerification,
    FleetSettings,
    HostnameClaim,
    Provider,
    ProvisionJob,
    Site,
    Vault,
    WarmServer
  }

  # The warm-pool defaults a provision job carries to the Go worker when the
  # Barkpark row doesn't pin a region / server_type of its own. These mirror the
  # warm-pool's own defaults (internal/cli/cloud) — Nuremberg, the cax11 ARM box.
  @default_region "nbg1"
  @default_server_type "cax11"

  # A barkpark row that has NEVER phoned home (last_seen_at nil) and is older
  # than this stops holding a name claim against custom-host attachment — see
  # provisioning_fqdn_taken?/2. Every live instance reports within a minute of
  # provisioning, so 7 days of silence-from-birth is unambiguous abandonment.
  #
  # SILENCE-FROM-BIRTH IS NOT ABANDONMENT ON ITS OWN. Measured 2026-08-08, this
  # clock alone was 0-for-3 on live data: all three rows it would have released
  # were on live subscriptions and one was still being polled every ~15 minutes
  # with its decrypted admin bearer token. `provisioning_fqdn_claim/2` therefore
  # guards it with three further legs; this constant is only the LAST of six.
  @abandoned_claim_after_days 7

  # A `usage_samples` row inside this window is proof of an IN-FLIGHT
  # platform→instance transmission (the sampler writes one row per checkable
  # instance every ~15 min, crontab 7,22,37,52), so it is a hard block on
  # releasing the row's name claim. Sized well above the sampler's own period so
  # a couple of missed sweeps cannot look like silence — see claim_leg/2.
  @recent_sample_window_hours 24

  # The five terminal reasons `reap_stale_deployments/0` stamps. Named so the
  # alert fan-out below can pair a reaped row with the reason it was just written
  # (a bulk `update_all` returns ids, not the row it wrote) without the two
  # drifting apart. `FailureCopy.classify/1` has a clause for each.
  @no_build_source_reason "no build source (upload an artifact via `bp deploy` or connect a GitHub repo)"
  @no_content_binding_reason "no content binding (create the site with `--dataset <workspace>/<project>/<dataset>`)"
  @stale_builder_reason "exceeded max deploy claim attempts (stale builder lease)"
  @instance_unreachable_reason "instance unreachable — deploy could not be delivered; check instance health"

  # THE REFUSED DRIVER SPAWN (pass 0c). A box-driven row's FIRST driver is
  # spawned by `Sites.Deploy.TaskStarter.start/1`; when the supervisor refuses
  # the child (max_children, a dead supervisor) the row is never claimed, so it
  # keeps `claim_epoch == 0` and `claimed_at` nil — outside EVERY claimed_at-gated
  # pass below, and outside the orphan sweep's old `claim_epoch > 0` scope. The
  # row is queued forever. `list_orphaned_static_deployments/0` now re-attempts
  # such a row each sweep; this reason is what a row gets when those re-attempts
  # have burned the same budget a claimed row gets.
  #
  # Word choice is load-bearing in two directions: it must NOT start with
  # "exceeded max deploy claim attempts" (nothing ever claimed this row — that
  # sentence would accuse a builder lease that never existed, and
  # `DeployLedger.classify/2` would file it as STALE_LEASE), and it MUST carry
  # "exceeded max" + "attempts" so `FailureCopy`'s generic retry clause already
  # renders it without a new clause over there.
  @spawn_refused_reason "exceeded max deploy start attempts — the deploy driver was never spawned (the control plane refused the child), so this build was never claimed; deploy again to retry"

  # THE MINT THAT NEVER GOT ITS BYTES (pass 0d, ssw9-bl-stale-reaper-prebuilt-mint).
  # A PREBUILT row (charter D86/D87) is minted by `POST /v1/sites/:id/deploy
  # {"source":"prebuilt"}` and deliberately starts NO driver — `Web.Router`'s
  # `start_box_build(true, _)` returns `:ok` without spawning one, because the
  # client must first build OFF the box with the minted `build_id` baked in and
  # then PUT the tarball to the artifact route, which is what starts the driver.
  #
  # So the row sits `queued` with `claim_epoch == 0`, `claimed_at` nil and
  # `artifact_sha256` nil — the SAME shape a refused driver spawn leaves behind,
  # which is why pass (0c) used to reap it and stamp @spawn_refused_reason. That
  # sentence is a LIE for this row in both halves: nothing refused a spawn (there
  # was no spawn to refuse — this lane starts none by design), and "deploy again
  # to retry" sends its owner to look at the control plane's build capacity when
  # the missing thing is their own upload (a failed local build, a killed CI job,
  # a closed laptop). Same for pass (0a)'s "no build source": a prebuilt row's
  # build source is the dist the client holds, not an artifact_url or a repo.
  #
  # Word choice is load-bearing three ways: it must NOT carry "exceeded max" +
  # "attempts" (that is `FailureCopy`'s generic retry class AND, anchored,
  # `DeployLedger.classify/2`'s STALE_LEASE — neither is true here), it must NOT
  # carry "no build source" (pass 0a's token, whose copy names a repo and
  # `bp deploy`), and it MUST carry the distinctive token
  # "prebuilt artifact was never uploaded" that `FailureCopy.classify/1`'s own
  # clause keys on so the dashboard and CLI render the missing upload and its cure.
  @prebuilt_upload_missing_reason "the prebuilt artifact was never uploaded — this deploy was minted for an off-box build and its bytes never arrived; run `bp cloud site deploy <site> --prebuilt <dist>` again"

  # Stale-claim recovery. A claimed job whose `claimed_at` is older than this is
  # treated as abandoned (the worker crashed, or its succeed/fail report failed in
  # transit and — per the worker contract — it tore down its half-built box and
  # LEFT the row "claimed") and is re-claimable by claim_next_job. The threshold
  # is the Go worker's DefaultProvisionTimeout (8m — internal/provisioner) plus a
  # margin for the box teardown + the report round-trip, so a still-running job is
  # NEVER yanked out from under a live worker. Overridable via
  # `config :barkpark_cloud, :provision_stale_after_seconds` (e.g. to match a
  # non-default worker ProvisionTimeout). Default: 12 minutes.
  @default_stale_after_seconds 12 * 60

  # Support-provision stale-claim recovery (task-314de6aa36248bea). The
  # `provision_support` chain legitimately runs far past the generic threshold:
  # the Go worker's DefaultSupportProvisionTimeout is 30 minutes (the roster-verify
  # budget alone is 10, and the CLI's provisioning roster row carries the matching
  # ttl_s=1800 — internal/cli/cloud_support_cmd.go). Threshold = that 30-minute
  # worker budget + 5 minutes margin for teardown + the report round-trip, so a
  # HEALTHY support chain is never re-pended mid-flight (a re-pend double-claims:
  # two billed boxes for one add). Every OTHER kind keeps
  # @default_stale_after_seconds exactly. Overridable via
  # `config :barkpark_cloud, :support_provision_stale_after_seconds`.
  # Default: 35 minutes.
  @default_support_stale_after_seconds 35 * 60

  # The attempt budget: claim_next_job bumps `attempts` on every (re)claim, and a
  # stale job whose attempts have already reached this cap is transitioned to
  # "failed" ("exceeded max provision attempts") instead of being handed out
  # again — so a permanently-failing job stops looping. Overridable via
  # `config :barkpark_cloud, :max_provision_attempts`.
  @default_max_provision_attempts 3

  # Deployment stale-claim recovery. A deployment claimed by an off-box builder
  # (status "building") whose `claimed_at` is older than this is treated as
  # abandoned (the builder crashed, or its success/failure report was lost in
  # transit) and requeued/failed by reap_stale_deployments. Sized above a typical
  # build+push so a still-running builder is NEVER yanked. Overridable via
  # `config :barkpark_cloud, :deployment_stale_after_seconds`. Default: 15 minutes.
  @default_deployment_stale_after_seconds 15 * 60

  # Queued-age ALARM horizon (jpf-w1-queue-age-alarm) — how long a `queued`
  # container-site deployment may sit unclaimed before clients surface it as
  # `deploy_stalled`. One third of the reaper threshold above ON PURPOSE: the
  # reaper mutates builder LEASES (its passes are all claimed_at-gated — a row
  # no builder ever claimed has claimed_at nil and is invisible to it by
  # design), while this number judges exactly that never-claimed orphan class,
  # read-only, and must fire well before anyone would call a builder lease
  # abandoned. Default: 5 minutes.
  @default_queued_deploy_alarm_after_seconds 5 * 60

  # The deploy claim budget: claim_next_deployment bumps `claim_epoch` on every
  # (re)claim, and a stale "building" row whose epoch has already reached this cap
  # is transitioned to "failed" ("exceeded max deploy claim attempts") instead of
  # being requeued again — so a permanently-crashing build stops looping.
  # Overridable via `config :barkpark_cloud, :max_deploy_claims`.
  @default_max_deploy_claims 5

  # THE MINT→UPLOAD GRACE WINDOW (pass 0d). What has to happen between a prebuilt
  # mint and its upload is THE CLIENT'S WHOLE BUILD: `site-deploy.sh` bakes
  # BARKPARK_BUILD_ID into the bytes and HEALTH asserts the served marker BY
  # VALUE, so the id has to be minted BEFORE the build runs. The window therefore
  # has to cover a cold `npm ci` + framework build on whatever machine the client
  # is on, plus a tarball of up to `max_artifact_bytes` over its uplink — minutes
  # normally, tens of minutes on a cold CI runner.
  #
  # It is deliberately NOT expressed in the reaper's other horizons: both
  # `deployment_stale_after_seconds/0` (15m) and the `max_deploy_claims/0`
  # product (75m) measure a BUILDER'S LEASE ON OUR OWN FLEET, and reusing either
  # would silently re-time a client's build whenever fleet tuning moved. 60
  # minutes is roughly 4x the slowest cold CI build this lane is sized for and is
  # still a BOUND: past it the client is gone, and the row is the zombie
  # `create_failed_deployment/3` exists to avoid. Overridable via
  # `config :barkpark_cloud, :prebuilt_upload_grace_seconds`.
  @default_prebuilt_upload_grace_seconds 60 * 60

  # gh-6: max concurrent branch previews per site — bounded resource. When a push
  # to a NEW branch would exceed this, the oldest preview branch is evicted
  # (its deployments cancelled + host de-registered) before the new one is minted,
  # with an honest eviction line on the new preview's console. Overridable via
  # `config :barkpark_cloud, :max_previews_per_site`.
  @default_max_previews_per_site 5

  # Warm-pool (dwb-10) stale-claim threshold. A warm row that has been `claimed`
  # (an assign popped it) or `retiring` (the reconciler popped it) for longer than
  # this is treated as abandoned (the worker crashed between the claim and
  # consuming/deleting the row) and is DELETED by reap_stale_warm_claims — pure
  # bookkeeping, the Go worker owns the box's lifecycle. Sized like the provision
  # stale threshold: the worker's DefaultProvisionTimeout (8m) plus margin for the
  # assign chain (DNS/ACME/health poll) so a still-running assign is NEVER reaped.
  # Overridable via `config :barkpark_cloud, :warm_stale_after_seconds`.
  @default_warm_stale_after_seconds 12 * 60

  # Health / staleness detection knobs (the ServerManagerJob analog). The
  # push-only ingest cannot notice an agent going SILENT, so the StalenessWorker
  # scans for online rows whose last heartbeat is older than the staleness
  # threshold and flips them offline after a small debounce.
  #
  #   @default_health_stale_after_seconds — seconds since last_seen_at before a
  #     heartbeat counts as missed. 180s ≈ 3 agent ticks (the agent reports
  #     ~every 60s), the gap analysis's "sentinel_push_interval_seconds * 3"
  #     floor — absorbs a slow tick without false-alarming.
  #   @default_health_down_after_count — consecutive missed ticks before the
  #     offline flip + alert. Default 2 — a straight port of Coolify's
  #     `unreachable_count >= 2` gate (ServerConnectionCheckJob.php:155).
  @default_health_stale_after_seconds 180
  @default_health_down_after_count 2

  # dwb-16: hard cap on a job's live-console array. Append-only, oldest dropped —
  # so a chatty/looping worker can never grow the provision_jobs row unbounded.
  # 300 lines is generous for a single provision's narration while staying small.
  @max_console_lines 300

  # dwb-16: hard cap on a SINGLE console line. A longer line is TRUNCATED to this
  # many characters (never rejected — see `validate_console_line/1`), and the
  # entry then carries `"truncated_from" => <original length>` so the reader can
  # see that the line it is being shown is a prefix, not the whole line.
  @max_console_line_chars 2_000

  # Same append-only bound for a job's step-transition array (mirrors
  # @max_console_lines, oldest dropped). ~5 steps × 3 statuses + retries fits easily.
  @max_step_entries 100

  # stw9 (charter D56/D57): the site kinds that BIND to a content dataset and are
  # therefore eligible for publish-to-live (a minted content-publish secret) and
  # for the scheduled freshness sweep. `static` builds the content into files;
  # `node` fetches the same content and serves it via SSR — both go stale when the
  # content or the template moves. `container` binds no dataset and is excluded.
  @content_bound_kinds ~w(static node)

  # dr-w11: how many sites ONE `reconcile_content_webhooks/1` tick may touch. Each
  # site costs a cross-host list read against its box plus, at most, one POST, so
  # the bound is what keeps an hourly fleet sweep from turning into an unbounded
  # fan-out the moment the fleet grows. 25 comfortably covers today's 13 sites in
  # a single tick and still walks the whole roster within an hour at 10x that.
  @content_webhook_reconcile_limit 25

  ## Barkparks

  @doc """
  Register a Barkpark for `team` from `attrs`. The Team is taken from the first
  argument (struct or id) — `attrs` need not (and should not) carry `:team_id`.

  Returns `{:ok, %Barkpark{}}` or `{:error, %Ecto.Changeset{}}` (e.g. the slug
  already exists in this team).

  usage-limits-quotas: this is the MAIN-instance create path, so the per-plan
  instance quota is enforced here — the backstop for a MAIN (go-live / adopt /
  agent register). A team already AT its plan ceiling gets `{:error,
  :limit_reached}` (Coolify's `serverLimitReached`, the API altitude the UI can't
  route around). The friendly HTTP 403 in the router's `go_live/1` is the front
  door; this guard catches the agent/internal register path too.
  Only a team with an ACTIVE subscription is quota-gated; an
  unsubscribed team is `false` here (the go-live 402 is what stops it).

  PDF-D86 (the ONE documented exception): a fleet SUPPORT insert does NOT flow
  through this guard — `register_support_barkpark/2` inserts via
  `insert_barkpark/2` directly, so a support can be added to a main that already
  saturates the ceiling. Supports are subordinate runners, not billable mains;
  the exception is role-scoped to support inserts and lives in exactly one place
  (that function), so a MAIN can never ride it.
  """
  @spec register_barkpark(Team.t() | binary(), map()) ::
          {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t() | :limit_reached}
  def register_barkpark(team, attrs) do
    # The transaction's VALUE carries the outcome; `Repo.rollback/1` is
    # deliberately not used. `adopt_barkpark/3` calls this from INSIDE its own
    # `Repo.transaction`, where a rollback would sink the caller's transaction
    # instead of returning it a decision — and that caller's `with/else` already
    # rolls back on `{:error, reason}` itself.
    case Repo.transaction(fn -> register_barkpark_txn(team, attrs) end) do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  # THE QUOTA CHECK AND THE INSERT ARE ONE ATOMIC ACT (acpc-bl-cloud-registry-
  # barkpark-limit-toctou). They used to be two uncoordinated calls:
  #
  #     if Billing.barkpark_limit_reached?(team), do: ..., else: insert_barkpark(...)
  #
  # Two registrations for the same team arriving at the ceiling both evaluated
  # `barkpark_limit_reached?/1` before either inserted, both read the same count,
  # both saw `false`, and both inserted — one box over the plan ceiling, per
  # racing pair. Not admin-gated: go-live, adopt and agent-register all reach it,
  # and unlike the api-side twin this one guards a PAID boundary, so the overshoot
  # is billable capacity given away.
  #
  # THE INVARIANT IS ENFORCED BY THE DATABASE, not by a wider application check —
  # an application-level check can never be atomic against another node. The team
  # row is taken `FOR UPDATE` first, so concurrent registrations for the SAME team
  # serialize: the second blocks until the first commits, then counts a table that
  # already includes the first's row.
  #
  # WHY A ROW LOCK AND NOT A CONSTRAINT. The rejected alternatives, recorded:
  #
  #   * CHECK constraint — cannot express this invariant. The ceiling is not a
  #     constant: it is `Billing.limits()[subscription.plan]`, read at call time
  #     from application config, and a CHECK may not read another table.
  #   * counter column on `teams` + CHECK — expressible, but it duplicates a fact
  #     the `barkparks` table already holds, and every writer that inserts or
  #     deletes a box (including the FK cascades) becomes responsible for keeping
  #     the mirror true. A denormalised counter that drifts is a worse failure
  #     than the race it fixes.
  #   * partial unique / exclusion constraint — has no rank to key on; the boxes
  #     are not numbered 1..N.
  #   * `pg_advisory_xact_lock(hashtext("team:" <> tid))` — equivalent
  #     serialization and the idiom `api/`'s task mutations use. Rejected only
  #     because the real team row exists and locking it is narrower: it takes no
  #     shared hash space, and it cannot collide with an unrelated advisory key.
  #
  # SCOPE: the lock is per-TEAM, so registrations for different teams do not
  # contend at all. It is NOT a global registration lock.
  defp register_barkpark_txn(team, attrs) do
    _ = lock_team_for_quota(team)

    if Billing.barkpark_limit_reached?(team) do
      {:error, :limit_reached}
    else
      insert_barkpark(team, attrs)
    end
  end

  # Take the team row `FOR UPDATE` so the count-then-insert below is serialized
  # per team. Held until the enclosing transaction commits — including an OUTER
  # one (`adopt_barkpark/3`), which is correct: the quota decision must not be
  # observable to a racing writer before the row that satisfies it is committed.
  #
  # A missing or non-UUID team returns nil rather than raising: the insert that
  # follows fails its `team_id` FK anyway, and the error a caller gets should be
  # the changeset it would have got before this lock existed, not a new
  # `Ecto.Query.CastError` from the lock. `Repo.uuid_or_nil/1` is the codebase's
  # one home for that guard.
  defp lock_team_for_quota(team) do
    case Repo.uuid_or_nil(team_id(team)) do
      nil ->
        nil

      tid ->
        Repo.one(from(t in Team, where: t.id == ^tid, select: t.id, lock: "FOR UPDATE"))
    end
  end

  # The bare create — changeset + insert, NO quota check. `register_barkpark/2`
  # gates it behind `barkpark_limit_reached?/1` for every MAIN insert; the ONLY
  # other caller is `register_support_barkpark/2`, which reaches it directly so a
  # SUPPORT insert is quota-exempt (PDF-D86). Keep this private: a new caller that
  # skips the quota must be a deliberate, documented exception, not an accident.
  defp insert_barkpark(team, attrs) do
    changeset = Barkpark.changeset(%Barkpark{}, put_team_id(attrs, team))

    changeset
    # `mode: :savepoint` because BOTH callers now run inside a transaction
    # (`register_barkpark/2` for the quota lock, `register_support_barkpark/2` for
    # the fleet write). Without it a unique-constraint violation aborts the whole
    # enclosing transaction, and `Repo.transaction` answers `{:error, :rollback}`
    # instead of the `{:error, %Ecto.Changeset{}}` every caller matches on —
    # which is exactly how `insert_with_url_reservation/4`'s clean-label retry
    # decides to fall back to the suffixed FQDN. The savepoint keeps the
    # constraint error a VALUE the caller can read, as it was before the lock.
    |> Repo.insert(mode: :savepoint)
    |> claim_url_host(changeset)
  end

  # The provisioning half of the hostname_claims backstop: the new row's url
  # host is claimed in the SAME transaction as the insert (both callers of
  # `insert_barkpark/2` run inside one). `barkparks_url_unique_idx` only sees
  # url-vs-url; this claim also refuses a url host that another row already
  # serves as its `custom_host` — the collision no per-column index can see.
  #
  # A refused claim deletes the row it just inserted (same transaction, nothing
  # references it yet) and answers the SAME changeset error the url index
  # gives — `{:url, "is already provisioned", constraint: :unique}` — so
  # `insert_with_url_reservation/4` falls back to the suffixed FQDN and the
  # worker route renders its usual 422, never a 500.
  defp claim_url_host({:ok, %Barkpark{url: url} = bp}, changeset) do
    case hostname_claim_key(url) do
      nil ->
        {:ok, bp}

      host ->
        case claim_hostname(host, {:barkpark, bp.id}, "url", []) do
          :ok ->
            {:ok, bp}

          :taken ->
            Repo.delete!(bp)

            {:error,
             changeset
             |> Map.put(:action, :insert)
             |> Ecto.Changeset.add_error(:url, "is already provisioned",
               constraint: :unique,
               constraint_name: "hostname_claims_host_unique_idx"
             )}
        end
    end
  end

  defp claim_url_host(other, _changeset), do: other

  @doc """
  The key a hostname is claimed under in `hostname_claims`: `host` (a bare
  hostname or an origin such as `https://h:4000/x`) run through the SAME
  normaliser the provisioning-FQDN leg of `custom_host_taken?/2` compares with
  (`normalize_claim_host/1`), or `nil` when nothing is left to claim.

  `nil` for a nil value, for anything that normalises to `""` (`"   "`,
  `"https://"`, `"https:///"`, `"https://:443"`, `"."`), and for a residue with
  no letter or digit in it (`"-"`, `".-"`, from `"https://-/"`): that is not a
  hostname anyone can serve, so it claims nothing. This is what keeps the
  table's `host <> ''` CHECK unreachable from the backfill and from live writes.

  Public for one caller outside this module: the `create_hostname_claims`
  migration's backfill, which must key existing rows exactly as live writes
  key new ones.
  """
  @spec hostname_claim_key(term()) :: String.t() | nil
  def hostname_claim_key(host) when is_binary(host) do
    norm = normalize_claim_host(host)
    if norm =~ ~r/[a-z0-9]/, do: norm, else: nil
  end

  def hostname_claim_key(_), do: nil

  # Claim `host` for `barkpark_id` in ONE statement. The UNIQUE index on
  # `hostname_claims.host` is the arbiter: a concurrent claim of the same host
  # blocks on the uncommitted key and, once the holder commits, meets the
  # conflict. `ON CONFLICT … DO UPDATE … WHERE` turns that conflict into a
  # VALUE instead of a raised unique_violation, so the enclosing transaction is
  # not aborted and the caller can answer its own refusal shape.
  #
  # The conflict arm updates (i.e. the claim succeeds) only when the existing
  # claim is ALREADY this barkpark's (an idempotent re-attach, or attaching the
  # host the row already serves as its url), or when it is a `"url"` claim held
  # by one of `takeover_ids` — rows the caller's pre-check has already judged
  # abandoned. Anything else → 0 rows → `:taken`.
  #
  # `owner` is `{:barkpark, id}` (kinds `"url"` / `"custom_host"`) or
  # `{:site, id}` (kind `"site_domain"`); the table's owner CHECK pins which
  # column each kind fills. A takeover moves the claim to the new owner and
  # clears the other owner column.
  defp claim_hostname(host, owner, kind, takeover_ids) do
    now = DateTime.utc_now()
    {barkpark_id, site_id} = claim_owner_columns(owner)

    may_update =
      dynamic(
        [c],
        ^own_claim_filter(owner) or (c.kind == "url" and c.barkpark_id in ^takeover_ids)
      )

    on_conflict =
      from(c in HostnameClaim,
        where: ^may_update,
        update: [
          set: [barkpark_id: ^barkpark_id, site_id: ^site_id, kind: ^kind, updated_at: ^now]
        ]
      )

    row = %{
      id: Ecto.UUID.generate(),
      host: host,
      barkpark_id: barkpark_id,
      site_id: site_id,
      kind: kind,
      inserted_at: now,
      updated_at: now
    }

    case Repo.insert_all(HostnameClaim, [row], on_conflict: on_conflict, conflict_target: :host) do
      {1, _} -> :ok
      {0, _} -> :taken
    end
  end

  defp claim_owner_columns({:barkpark, id}), do: {id, nil}
  defp claim_owner_columns({:site, id}), do: {nil, id}

  defp own_claim_filter({:barkpark, id}), do: dynamic([c], c.barkpark_id == ^id)
  defp own_claim_filter({:site, id}), do: dynamic([c], c.site_id == ^id)

  # Claim every host in `hosts` for `site`, stopping at the first refusal.
  # `:ok` or `:taken`. Each host takes over the abandoned-url holders the pre-check
  # already judged (read before it, by the caller).
  defp claim_site_hosts(%Site{id: site_id}, hosts, takeovers) do
    Enum.reduce_while(hosts, :ok, fn host, :ok ->
      case claim_hostname(host, {:site, site_id}, "site_domain", Map.get(takeovers, host, [])) do
        :ok -> {:cont, :ok}
        :taken -> {:halt, :taken}
      end
    end)
  end

  # Release this site's claim on `domain` (keyed like every claim), and only
  # this site's — a claim some other owner holds is never touched.
  defp release_site_host(%Site{id: site_id}, domain) do
    case hostname_claim_key(domain) do
      nil ->
        :ok

      host ->
        Repo.delete_all(
          from(c in HostnameClaim, where: c.host == ^host and c.site_id == ^site_id)
        )

        :ok
    end
  end

  @doc """
  Copy every existing SITE domain into `hostname_claims` as a `"site_domain"`
  claim. Called by the `add_site_domains_to_hostname_claims` migration;
  idempotent, so it also re-lists pre-existing collisions later
  (`bin/barkpark_cloud eval "BarkparkCloud.Registry.backfill_site_domain_claims(BarkparkCloud.Repo)"`).

  NEVER RAISES on a collision: each claim is `INSERT … ON CONFLICT DO NOTHING`.
  A domain whose host is already claimed by another owner is skipped, left on
  the site row as it is, and logged at warning level naming both sides.

  PRECEDENCE on a pre-existing collision: the claim already in the table holds.
  Barkpark claims (url host, custom_host) were backfilled by the
  `create_hostname_claims` migration and have been written live ever since, so
  a site domain that collides with one is the one skipped. A custom_host is a
  deliberate attach that the V2 DNS-ownership proof guards, and the barkpark it
  names is the box the name already routes to — moving that claim to a site in
  a migration would silently change who owns a live hostname. Between two sites
  (only possible for rows older than the cross-site trigger), the older site
  (by `inserted_at`) holds.

  Returns `%{claimed: n, skipped: [%{host, site_id, held_by, held_as}]}`.
  """
  @spec backfill_site_domain_claims(module()) :: %{claimed: non_neg_integer(), skipped: [map()]}
  def backfill_site_domain_claims(repo) do
    rows =
      repo.all(
        from(s in Site, order_by: [asc: s.inserted_at, asc: s.id], select: {s.id, s.domains})
      )

    candidates =
      for {id, domains} <- rows,
          host <- (domains || []) |> Enum.map(&hostname_claim_key/1) |> Enum.uniq(),
          host != nil,
          do: {host, id}

    now = DateTime.utc_now()

    result =
      Enum.reduce(candidates, %{claimed: 0, skipped: []}, fn {host, id}, acc ->
        row = %{
          id: Ecto.UUID.generate(),
          host: host,
          site_id: id,
          kind: "site_domain",
          inserted_at: now,
          updated_at: now
        }

        case repo.insert_all(HostnameClaim, [row], on_conflict: :nothing, conflict_target: :host) do
          {1, _} ->
            %{acc | claimed: acc.claimed + 1}

          {0, _} ->
            case repo.one(
                   from(c in HostnameClaim,
                     where: c.host == ^host,
                     select: {c.site_id, c.barkpark_id, c.kind}
                   )
                 ) do
              {^id, _, _} ->
                acc

              {held_site, held_bp, held_as} ->
                held_by = held_site || held_bp
                owner = if held_site, do: "site", else: "barkpark"

                Logger.warning(
                  "hostname_claims site backfill: SKIPPED pre-existing collision on #{host} — " <>
                    "site #{id} (site_domain) left unclaimed; held by #{owner} #{held_by} (#{held_as})"
                )

                skip = %{host: host, site_id: id, held_by: held_by, held_as: held_as}
                %{acc | skipped: acc.skipped ++ [skip]}
            end
        end
      end)

    Logger.info(
      "hostname_claims site backfill: #{result.claimed} claim(s) written, " <>
        "#{length(result.skipped)} pre-existing collision(s) skipped"
    )

    result
  end

  @doc """
  THE PROD-DUPLICATE HOSTNAME CENSUS (task-b51e13714022da8f) — the audit the
  `add_domain_cross_site_uniqueness` migration deferred to and nobody wrote.

  Every hostname that more than one OWNER serves, read straight off the owning
  columns (`sites.domains`, `barkparks.url`, `barkparks.custom_host`) — never off
  `hostname_claims`, because a pre-existing collision is exactly the host the
  claim backfills SKIPPED, so the claims table holds only one side of it. Each
  column is keyed through `hostname_claim_key/1`, the normaliser live claims use,
  so the census and the claim doors agree on what "the same host" means.

  An owner is `{kind, id}`: a box whose url and custom_host key to the same host
  is ONE owner, not a duplicate. Returns rows sorted by host:

      %{host:, cross_team: boolean, teams: [team_id],
        holders: [%{kind: "site" | "barkpark", id:, slug:, team_id:, column:}]}

  `cross_team: true` is the fact the reclaim decision turns on: a hostname two
  TEAMS hold. READ-ONLY; it writes and repairs nothing. Run it with
  `mix barkpark_cloud.duplicate_hostnames` (or, on a release,
  `bin/barkpark_cloud eval "BarkparkCloud.Registry.duplicate_hostname_census() |> IO.inspect(limit: :infinity)"`).
  """
  @spec duplicate_hostname_census() :: [map()]
  def duplicate_hostname_census do
    site_holders =
      from(s in Site, select: {s.id, s.slug, s.team_id, s.domains})
      |> Repo.all()
      |> Enum.flat_map(fn {id, slug, team_id, domains} ->
        for host <- (domains || []) |> Enum.map(&hostname_claim_key/1) |> Enum.uniq(),
            host != nil,
            do: {host, %{kind: "site", id: id, slug: slug, team_id: team_id, column: "domains"}}
      end)

    box_holders =
      from(b in Barkpark, select: {b.id, b.slug, b.team_id, b.url, b.custom_host})
      |> Repo.all()
      |> Enum.flat_map(fn {id, slug, team_id, url, custom_host} ->
        for {column, value} <- [{"url", url}, {"custom_host", custom_host}],
            host = hostname_claim_key(value),
            host != nil,
            do: {host, %{kind: "barkpark", id: id, slug: slug, team_id: team_id, column: column}}
      end)

    (site_holders ++ box_holders)
    |> Enum.group_by(fn {host, _} -> host end, fn {_, holder} -> holder end)
    |> Enum.flat_map(fn {host, holders} ->
      holders = Enum.uniq_by(holders, &{&1.kind, &1.id})

      if length(holders) > 1 do
        teams = holders |> Enum.map(& &1.team_id) |> Enum.uniq()

        [
          %{
            host: host,
            cross_team: length(teams) > 1,
            teams: teams,
            holders: Enum.sort_by(holders, &{&1.kind, &1.id})
          }
        ]
      else
        []
      end
    end)
    |> Enum.sort_by(& &1.host)
  end

  # The `"url"` claims on `host` held by OTHER barkparks whose row STILL shows
  # that url host, read BEFORE the pre-check. If the pre-check then answers
  # "free", it walked every such row and judged it abandoned, so these holders
  # may be taken over. Two filters, both load-bearing:
  #
  #   * read BEFORE the pre-check — a row provisioned in between would otherwise
  #     land in the set without the pre-check ever judging it;
  #   * the row's own url must key to `host` — a claim whose row the pre-check
  #     cannot see (any state where the claim and the column disagree) is never
  #     taken over; it refuses, which is the backstop's whole job.
  #
  # `self_id` nil (a SITE door: a site is never a barkpark) excludes nobody —
  # conditionally, never `!= ^nil`, which SQL answers NULL for every row.
  defp url_claim_holders(host, self_id) do
    HostnameClaim
    |> join(:inner, [c], b in Barkpark, on: b.id == c.barkpark_id)
    |> where([c], c.host == ^host and c.kind == "url")
    |> exclude_claim_holder(self_id)
    |> select([c, b], {c.barkpark_id, b.url})
    |> Repo.all()
    |> Enum.filter(fn {_id, url} -> hostname_claim_key(url) == host end)
    |> Enum.map(fn {id, _url} -> id end)
  end

  defp exclude_claim_holder(query, nil), do: query
  defp exclude_claim_holder(query, id), do: where(query, [c], c.barkpark_id != ^id)

  @doc """
  Copy every existing barkpark hostname claim into `hostname_claims`. Called by
  the `create_hostname_claims` migration; idempotent, so it is also the tool
  that RE-LISTS pre-existing collisions later
  (`bin/barkpark_cloud eval "BarkparkCloud.Registry.backfill_hostname_claims(BarkparkCloud.Repo)"`).

  NEVER RAISES on a collision. Each claim is `INSERT … ON CONFLICT DO NOTHING`;
  a claim whose host is already held by a DIFFERENT barkpark is skipped, left
  exactly as it is on the barkparks row, and logged at warning level naming
  both rows. Only new writes are refused by the index; pre-existing duplicates
  stay. `custom_host` claims go in before `url` claims, so on a collision the
  customer's deliberate claim holds the host and the platform-minted url is the
  one skipped (the known case: a ghost row whose url another row now serves as
  its custom_host).

  Returns `%{claimed: n, skipped: [%{host, kind, barkpark_id, held_by, held_as}]}`.
  """
  @spec backfill_hostname_claims(module()) :: %{claimed: non_neg_integer(), skipped: [map()]}
  def backfill_hostname_claims(repo) do
    rows =
      repo.all(
        from(b in Barkpark,
          order_by: [asc: b.inserted_at, asc: b.id],
          select: {b.id, b.url, b.custom_host}
        )
      )

    candidates =
      for({id, _url, ch} <- rows, key = hostname_claim_key(ch), do: {key, id, "custom_host"}) ++
        for({id, url, _ch} <- rows, key = hostname_claim_key(url), do: {key, id, "url"})

    now = DateTime.utc_now()

    result =
      Enum.reduce(candidates, %{claimed: 0, skipped: []}, fn {host, id, kind}, acc ->
        row = %{
          id: Ecto.UUID.generate(),
          host: host,
          barkpark_id: id,
          kind: kind,
          inserted_at: now,
          updated_at: now
        }

        case repo.insert_all(HostnameClaim, [row], on_conflict: :nothing, conflict_target: :host) do
          {1, _} ->
            %{acc | claimed: acc.claimed + 1}

          {0, _} ->
            case repo.one(
                   from(c in HostnameClaim,
                     where: c.host == ^host,
                     select: {c.barkpark_id, c.kind}
                   )
                 ) do
              # The row's own other column (its url host IS its custom_host):
              # one claim, not a collision.
              {^id, _} ->
                acc

              {held_by, held_as} ->
                Logger.warning(
                  "hostname_claims backfill: SKIPPED pre-existing collision on #{host} — " <>
                    "barkpark #{id} (#{kind}) left unclaimed; held by barkpark #{held_by} (#{held_as})"
                )

                skip = %{
                  host: host,
                  kind: kind,
                  barkpark_id: id,
                  held_by: held_by,
                  held_as: held_as
                }

                %{acc | skipped: acc.skipped ++ [skip]}
            end
        end
      end)

    Logger.info(
      "hostname_claims backfill: #{result.claimed} claim(s) written, " <>
        "#{length(result.skipped)} pre-existing collision(s) skipped"
    )

    result
  end

  # cch-w58 (DELETED): `upsert_barkpark/2` used to live here, documented by both
  # its own @doc and the moduledoc as "the warm-pool's idempotent write path". It
  # had ZERO production callers repo-wide — only two tests — and the warm pool has
  # always written through OTHER functions: a new row via `adopt_barkpark/3`
  # (`POST /v1/internal/barkparks`, worker token) or `register_managed_barkpark/3`
  # (go-live), and updates via `succeed_job/3` / `record_agent_report/2`. Two
  # alternatives were rejected: (ii) marking it test-only in its @doc keeps a
  # public create-or-update door — one that casts `:url` from arbitrary attrs
  # (cch-w58-bl-barkparks-url-has-no-scheme-guard) — alive for nothing but its own
  # tests; (iii) wiring the warm pool to it would REPLACE a shipped, exercised
  # write path with an unexercised one to justify the function, and the warm pool
  # needs no create-or-update (its create is a one-shot adopt/go-live). Its only
  # non-mirror coverage — that a NEW row is quota-blocked while an UPDATE is not —
  # moved onto the shipped paths in
  # `test/barkpark_cloud/billing_limits_test.exs` ("the internal/provisioner
  # NEW-ROW path (adopt_barkpark/3) is also quota-blocked").

  @doc """
  EVERY Barkpark row across ALL teams, newest first — the fleet-ops view behind
  `GET /v1/internal/barkparks` (worker-token only; never a user surface). The
  `bp cloud hetzner instance` admin verbs cross-check this against the live
  Hetzner servers and DNS zone, so it deliberately ignores team scoping.
  """
  @spec all_barkparks() :: [Barkpark.t()]
  def all_barkparks do
    Barkpark
    |> order_by([b], desc: b.inserted_at)
    |> Repo.all()
  end

  @doc """
  ADOPT an already-running box as a managed row (the standalone → SaaS-tenant
  path, `bp cloud hetzner instance adopt`): one registered row with `host` and
  `health_status: "unknown"` in a single transaction, optionally landing the
  instance's admin token (Vault-encrypted here, like `succeed_job/3`).

  The health value is `"unknown"`, NOT `"up"`: adoption records an operator's
  intent, not a measurement — no agent report has arrived, so `last_seen_at`
  stays NULL and there is nothing to call healthy. The row goes green the first
  time `POST /v1/agent/report` lands (`record_agent_report/2`).

  Rides `register_barkpark/2`, so the per-plan instance quota and the
  slug/url unique constraints all apply — an adopted instance is a first-class
  tenant, not a side door around billing.
  """
  @spec adopt_barkpark(Team.t() | binary(), map(), keyword()) ::
          {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t() | :limit_reached}
  def adopt_barkpark(team, attrs, opts \\ []) do
    admin_token = Keyword.get(opts, :admin_token)

    Repo.transaction(fn ->
      with {:ok, bp} <- register_barkpark(team, attrs),
           live_attrs =
             %{host: Map.get(attrs, :host) || Map.get(attrs, "host"), health_status: "unknown"}
             |> maybe_put_admin_token(admin_token),
           {:ok, live} <- bp |> Barkpark.health_changeset(live_attrs) |> Repo.update() do
        live
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc """
  Register a MANAGED (go-live) Barkpark for `team`, assigning a CLEAN
  `<slug>.barkpark.cloud` FQDN when the slug is neither reserved nor already
  claimed, and falling back to the globally-unique `<slug>-<team_short_id>` form
  otherwise.

  Clean-first, suffix-on-collision. The fallback is RACE-SAFE: the
  `barkparks_url_unique_idx` decides a concurrent clean-claim, and the loser
  retries with its suffixed url — which is unique by construction, so it can
  never collide. A reserved slug (e.g. `api`, `www`) skips the clean attempt
  entirely. Returns `{:ok, %Barkpark{}}` or `{:error, %Ecto.Changeset{}}`.

  `opts` may carry `template:` — the dwb-4 content-template slug (validated by
  the caller against `known_templates/0`) persisted on the row and folded into
  the provision-job claim payload so the worker bootstraps the instance content.
  """
  @spec register_managed_barkpark(Team.t() | binary(), String.t(), String.t(), keyword()) ::
          {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def register_managed_barkpark(team, name, slug, opts \\ []) do
    attrs = %{
      name: name,
      slug: slug,
      mode: "managed",
      health_status: "unknown",
      agent_status: "offline"
    }

    attrs =
      case Keyword.get(opts, :template) do
        t when is_binary(t) and t != "" -> Map.put(attrs, :template, t)
        _ -> attrs
      end

    # Provider-neutral launch config (charter Decision 9). `provider` is folded in
    # only when given (the schema default is hetzner, so a provider-less caller —
    # e.g. the adopt/self-host paths — stays Hetzner). `region`/`server_type` are
    # folded in only when a non-blank value was pinned, so a bare launch leaves
    # them NULL and the claim payload falls back to the warm-pool defaults.
    attrs =
      attrs
      |> maybe_put_launch_opt(:provider, Keyword.get(opts, :provider))
      |> maybe_put_launch_opt(:region, Keyword.get(opts, :region))
      |> maybe_put_launch_opt(:server_type, Keyword.get(opts, :server_type))

    insert_with_url_reservation(team, attrs, slug, &register_barkpark(team, &1))
  end

  # The ONE clean-first/suffix-on-collision url reservation dance, shared by
  # mains AND supports (a support's url is its reservation from birth, same as a
  # main's — `mint_studio_link/2` needs it, and the worker turns its first label
  # into the DNS record). `insert_fun` is the role-specific write (mains:
  # `register_barkpark/2` with the quota backstop; supports: the quota-exempt
  # fleet transaction) so the dance stays identical while the insert differs.
  # RACE-SAFE exactly as before: `barkparks_url_unique_idx` decides a concurrent
  # clean-claim and the loser retries with its suffixed url — unique by
  # construction, so it can never collide.
  defp insert_with_url_reservation(team, attrs, slug, insert_fun) when is_binary(slug) do
    tid = team_id(team)
    suffixed = Barkpark.provisioning_url({slug, tid})
    candidate = if Barkpark.reserved?(slug), do: suffixed, else: Barkpark.clean_url(slug)

    case insert_fun.(Map.put(attrs, :url, candidate)) do
      {:ok, barkpark} ->
        {:ok, barkpark}

      # usage-limits-quotas: the quota backstop fired in register_barkpark/2 — the
      # team is at its plan ceiling. Surface it unchanged so the router's go_live
      # `with/else` maps it to a 403 (never a 500 from an unmatched clause).
      # (Supports never produce it — PDF-D86 — so the clause simply never matches.)
      {:error, :limit_reached} = err ->
        err

      {:error, %Ecto.Changeset{} = cs} ->
        # Clean label was already claimed (by any team) → fall back to the
        # globally-unique suffixed FQDN. Only retry on a `url` uniqueness clash,
        # and only when we actually tried the clean form.
        if candidate != suffixed and url_conflict?(cs) do
          insert_fun.(Map.put(attrs, :url, suffixed))
        else
          {:error, cs}
        end
    end
  end

  # A non-binary slug can't derive a url candidate — hand the attrs straight to
  # the insert so ITS changeset names the real error (slug can't be blank),
  # instead of a FunctionClauseError out of provisioning_url/1.
  defp insert_with_url_reservation(_team, attrs, _slug, insert_fun), do: insert_fun.(attrs)

  @doc """
  Is `host` the recorded host of a barkpark owned by a team OTHER than
  `team_id`? The support register path refuses such a host (r4a cloud authz
  sweep): the platform worker SSHes to a support's host as root, so a host
  another team holds is never a valid support for this one. nil / blank → false.
  """
  @spec host_held_by_other_team?(String.t() | nil, binary()) :: boolean()
  def host_held_by_other_team?(host, team_id) when is_binary(host) and host != "" do
    Repo.exists?(from(b in Barkpark, where: b.host == ^host and b.team_id != ^team_id))
  end

  def host_held_by_other_team?(_host, _team_id), do: false

  @doc """
  Register a SUPPORT machine as a fleet group row bound to a main (Personal Dev
  Fleet Wave C, PDF-D61). The support is an ordinary `barkparks` row carrying the
  three fleet columns — `fleet_role: "support"`, `fleet_parent_id` = the main's
  id, and the opaque `fleet_token_id` (the minted ledger token id for later
  revocation, NEVER the secret).

  QUOTA-EXEMPT (PDF-D86 — the ONE documented exception to the create-time
  backstop): this inserts via `insert_barkpark/2` directly, NOT through
  `register_barkpark/2`, so `Billing.barkpark_limit_reached?/1` is deliberately
  skipped for support inserts. A trial team's ceiling (1) is saturated by its
  main, so gating supports on it would make add-support impossible — yet a support
  is a subordinate runner, not a billable main. The bypass is role-scoped by
  construction: it lives only here, and only a `fleet_role: "support"` row is
  written. A MAIN insert (go-live / adopt / agent register) still flows through
  `register_barkpark/2` and is still blocked at the ceiling. The slug/url unique
  constraints still apply. The fleet fields are stamped via `fleet_changeset/2`
  in the SAME transaction, so a support row can never exist half-bound
  (registered but role-less); any error rolls the whole thing back and is
  surfaced unchanged for the router to map.

  `attrs` is `%{name, slug, host, parent_id, token_id, server_type?}`. `host` is
  NIL for a CP-provisioned support (the row is written FIRST, then the
  `provision_support` job fills the box in — PDF-D83); a `server_type` folds the
  chosen size onto the row so the claim payload carries it. The CALLER (router)
  has already verified `parent_id` belongs to `team` — this is the write, not the
  authorization.

  FULL PUBLIC IDENTITY: the support's `url` is reserved HERE, at registration,
  through the exact clean-first/suffix-on-collision dance mains run
  (`insert_with_url_reservation/4`) — a support fronts the public internet like
  a main now, so `mint_studio_link/2` works and the claim payload's `slug`
  derives from the reserved url's first label (the DNS record the worker stands
  up). Both register modes get it: a support's url is its reservation from
  birth.
  """

  @spec register_support_barkpark(Team.t() | binary(), map()) ::
          {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def register_support_barkpark(team, attrs) do
    slug = Map.get(attrs, :slug)

    base =
      %{
        name: Map.get(attrs, :name),
        slug: slug
      }
      |> maybe_put_launch_opt(:host, Map.get(attrs, :host))
      |> maybe_put_launch_opt(:server_type, Map.get(attrs, :server_type))

    fleet = %{
      fleet_role: "support",
      fleet_parent_id: Map.get(attrs, :parent_id),
      fleet_token_id: Map.get(attrs, :token_id)
    }

    insert_with_url_reservation(team, base, slug, fn base_with_url ->
      Repo.transaction(fn ->
        # insert_barkpark/2 (NOT register_barkpark/2) — the PDF-D86 quota bypass:
        # support inserts skip barkpark_limit_reached?/1, mains do not.
        with {:ok, bp} <- insert_barkpark(team, base_with_url),
             {:ok, support} <- bp |> Barkpark.fleet_changeset(fleet) |> Repo.update() do
          support
        else
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end)
  end

  defp url_conflict?(%Ecto.Changeset{errors: errors}) do
    Enum.any?(errors, fn
      {:url, {_msg, opts}} -> Keyword.get(opts, :constraint) == :unique
      _ -> false
    end)
  end

  # Fold a launch-config value into the register attrs only when it is a non-blank
  # binary — a nil/blank opt leaves the column to its schema default / NULL (the
  # claim payload's warm-pool fallback), so a bare launch is byte-identical to the
  # pre-provider-neutral behavior.
  defp maybe_put_launch_opt(attrs, key, value) do
    case value do
      v when is_binary(v) and v != "" -> Map.put(attrs, key, v)
      _ -> attrs
    end
  end

  @doc """
  The decrypted 4-field Azure service-principal credentials for a barkpark's team,
  or `nil` when there is no connected Azure provider row for the team or the stored
  ciphertext won't decrypt/decode (fail-closed — the worker then resolves an
  incomplete-credentials provider and the job fails with an honest error, never a
  crash).

  Resolved at CLAIM time so a ROTATED credential is always the one handed to the
  worker, and it is the single sanctioned plaintext crossing — sent ONLY over the
  worker-token internal channel (TLS in prod), never serialized to a user surface. Newest connected Azure
  provider wins (mirrors the router's `provider_of_kind/2`).
  """
  @spec resolved_azure_credentials_for_barkpark(Barkpark.t()) :: map() | nil
  def resolved_azure_credentials_for_barkpark(%Barkpark{team_id: tid}) do
    Provider
    |> where([p], p.team_id == ^tid and p.kind == "azure")
    |> order_by([p], desc: p.inserted_at)
    |> limit(1)
    |> Repo.one()
    |> case do
      %Provider{encrypted_token: ciphertext} ->
        with {:ok, json} <- Vault.decrypt(ciphertext),
             {:ok, creds} when is_map(creds) <- Jason.decode(json) do
          creds
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  @doc """
  The decrypted Cloudflare credential for a `team` — `{:ok, %{token:,
  account_id:, zone_id:}}` from the newest connected `cloudflare` Provider, or
  `{:error, :no_cloudflare_provider}` when the team has connected none.

  This is the D52 per-team credential seam: the CF DNS writers thread `token`
  and `zone_id` in as ARGUMENTS, so a concurrent deploy for a DIFFERENT team can
  never race over a shared `Application.put_env`. The stored `encrypted_token`
  is `Vault.decrypt`'d then parsed — Cloudflare accepts EITHER a bare API-token
  string OR a JSON blob `{api_token, account_id?, zone_id?}` (Provider validates
  this at connect time), so both shapes decode here to the same map (`account_id`
  / `zone_id` are `nil` for a bare token). A present-but-undecryptable /
  unparseable ciphertext fails closed as `{:error, :cloudflare_credential_unreadable}`
  (never a crash, never a silent standalone-bypass).

  `team` is a `Team`, a team id binary, or anything `team_id/1` resolves.
  """
  @spec resolve_cloudflare_credential(Team.t() | binary()) ::
          {:ok, %{token: String.t(), account_id: String.t() | nil, zone_id: String.t() | nil}}
          | {:error, :no_cloudflare_provider | :cloudflare_credential_unreadable}
  def resolve_cloudflare_credential(team) do
    tid = team_id(team)

    Provider
    |> where([p], p.team_id == ^tid and p.kind == "cloudflare")
    |> order_by([p], desc: p.inserted_at)
    |> limit(1)
    |> Repo.one()
    |> case do
      %Provider{encrypted_token: ciphertext} ->
        with {:ok, plaintext} <- Vault.decrypt(ciphertext),
             {:ok, creds} <- parse_cloudflare_credential(plaintext) do
          {:ok, creds}
        else
          _ -> {:error, :cloudflare_credential_unreadable}
        end

      _ ->
        {:error, :no_cloudflare_provider}
    end
  end

  # Cloudflare's stored credential is EITHER a JSON blob {api_token, account_id?,
  # zone_id?} or a bare token string (Provider.validate_credential_shape gates
  # both). A JSON object without a non-blank api_token is rejected (it can't
  # authenticate); a non-object / non-JSON string is a bare token.
  defp parse_cloudflare_credential(plaintext) when is_binary(plaintext) do
    case Jason.decode(plaintext) do
      {:ok, %{"api_token" => api_token} = blob} when is_binary(api_token) and api_token != "" ->
        {:ok,
         %{
           token: api_token,
           account_id: blank_to_nil(blob["account_id"]),
           zone_id: blank_to_nil(blob["zone_id"])
         }}

      {:ok, %{}} ->
        # A JSON object that carries no usable api_token can't authenticate.
        :error

      _ ->
        case String.trim(plaintext) do
          "" -> :error
          token -> {:ok, %{token: token, account_id: nil, zone_id: nil}}
        end
    end
  end

  defp parse_cloudflare_credential(_), do: :error

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_), do: nil

  @doc "List a Team's Barkparks, newest first. Scoped — never crosses teams."
  @spec list_barkparks(Team.t() | binary()) :: [Barkpark.t()]
  def list_barkparks(team) do
    team_id = team_id(team)

    Barkpark
    |> where([b], b.team_id == ^team_id)
    |> order_by([b], desc: b.inserted_at)
    |> Repo.all()
  end

  @doc "List Barkparks across every Team the user belongs to, newest first."
  @spec list_barkparks_for_user(User.t()) :: [{Barkpark.t(), binary()}]
  def list_barkparks_for_user(%User{} = user) do
    Barkpark
    |> join(:inner, [b], membership in TeamMembership,
      on: membership.team_id == b.team_id and membership.user_id == ^user.id
    )
    |> order_by([b], desc: b.inserted_at)
    |> preload([b], :team)
    |> select([b, membership], {b, membership.role})
    |> Repo.all()
  end

  @doc """
  Fetch a Barkpark by id, or nil. Guards the UUID cast: the PK is `:binary_id`,
  so a raw non-UUID path param would otherwise raise `Ecto.Query.CastError` →
  HTTP 500. A malformed id can't identify any row, so it's a clean nil (→ 404).
  """
  @spec get_barkpark(binary()) :: Barkpark.t() | nil
  def get_barkpark(id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> Repo.get(Barkpark, uuid)
      :error -> nil
    end
  end

  def get_barkpark(_), do: nil

  @doc """
  Resolve a registered instance from the PUBLIC HOSTNAME it answers on — the
  lookup key an instance-initiated "Sign in with Barkpark Cloud" has, and the
  only one it has. The instance-side login page knows its own address; it does
  NOT know its control-plane UUID (that id is never shipped to a box), so
  `get_barkpark/1` cannot serve this door.

  Accepts a bare hostname (`acme.example.com`) or a full origin
  (`https://acme.example.com:443/login`) — `normalize_claim_host/1` is the SAME
  normaliser the hostname-claim guard uses, so a name that is "taken" over there
  resolves to the same row here. Matching is over the ONE hostname namespace a
  box answers on:

    * `custom_host` — the operator-attached name, stored already-normalised;
    * `url` — the provisioning FQDN, stored as a full `https://<host>` origin,
      so the candidate origins are reconstructed in Elixir rather than
      normalised in SQL (both forms are index-served equality, not a `LIKE`).

  NOT team-scoped: the caller has no team in hand at this door (the browser
  arrives from the instance, not from a console team context). Resolution is
  therefore deliberately separated from AUTHORIZATION — the router checks
  `Accounts.get_membership/2` against the row's `team_id` before anything is
  minted, and answers the same 404 for "no such host" and "not your instance"
  so this function can never be used as an existence oracle.

  Blank/non-binary input, and a host that normalises to `""`, are nil.
  """
  @spec get_barkpark_by_public_host(binary()) :: Barkpark.t() | nil
  def get_barkpark_by_public_host(host) when is_binary(host) do
    case normalize_claim_host(host) do
      "" ->
        nil

      norm ->
        claimed_barkpark(norm) || matched_barkpark(norm)
    end
  end

  def get_barkpark_by_public_host(_), do: nil

  # task-7ebf8c0480297e7d: THE ARBITER FIRST. When two rows hold one host (a
  # ghost row's url beside another team's custom_host, the live
  # gyldendal.barkpark.cloud case), `hostname_claims` records which one owns
  # it. The column match alone ordered by age and handed the host to the OLDER
  # row, the ghost: the real owner's members got a 404 at studio-signin.
  defp claimed_barkpark(norm) do
    case hostname_claim_key(norm) do
      nil ->
        nil

      key ->
        Barkpark
        |> join(:inner, [b], c in HostnameClaim, on: c.barkpark_id == b.id)
        |> where([_b, c], c.host == ^key)
        |> limit(1)
        |> Repo.one()
    end
  end

  # No barkpark claims the host (rows provisioned before the claims table, a
  # site-domain claim): the column match, oldest first, as before.
  defp matched_barkpark(norm) do
    origins = ["https://" <> norm, "https://" <> norm <> "/", "http://" <> norm]

    Barkpark
    |> where([b], b.custom_host == ^norm or b.url in ^origins)
    |> order_by([b], asc: b.inserted_at)
    |> limit(1)
    |> Repo.one()
  end

  @doc """
  azh-w6 (S14c): the team's existing Barkpark with this exact `name`, or nil —
  the resurrect live-twin guard. Because Remove (deprovision) DELETES the
  registry row, a still-present row named the same as an archive you're trying to
  resurrect means a LIVE twin is running: resurrecting would stand up (and bill)
  a second box under the same identity, so the router 422s instead. Team-scoped —
  never crosses teams. Newest first so a (defensive) duplicate resolves
  deterministically.
  """
  @spec get_barkpark_by_name(Team.t() | binary(), binary()) :: Barkpark.t() | nil
  def get_barkpark_by_name(team, name) when is_binary(name) do
    tid = team_id(team)

    Barkpark
    |> where([b], b.team_id == ^tid and b.name == ^name)
    |> order_by([b], desc: b.inserted_at)
    |> limit(1)
    |> Repo.one()
  end

  def get_barkpark_by_name(_team, _name), do: nil

  @doc """
  usage-limits-quotas: the live count of a Team's registered instances — the
  quota numerator `Billing.barkpark_limit_reached?/1` compares against the plan
  ceiling. A cheap `SELECT count(*) WHERE team_id = $1` — no denormalised counter,
  so no drift (Coolify computes the same `count()` live). Counts ALL rows,
  including reconciler-suspended ones: a suspended overflow box is still "held"
  (re-enabled on re-upgrade), so a downgraded team can't create around its own
  suspended overflow.
  """
  @spec count_barkparks(Team.t() | binary()) :: non_neg_integer()
  def count_barkparks(team) do
    tid = team_id(team)

    Barkpark
    |> where([b], b.team_id == ^tid)
    |> Repo.aggregate(:count, :id)
  end

  @doc """
  Delete a Barkpark row (the dashboard's "remove instance"). The FK cascade
  (`on_delete: :delete_all` on sites / provision_jobs / deployments-via-sites)
  removes its children in the same statement.

  CONTROL-PLANE SCOPE ONLY: this deregisters the instance from the dashboard —
  it does NOT tear down the underlying managed server (that needs the Go
  worker's deprovision path, a follow-up). The caller (router) gates this so a
  LIVE managed box is not silently stranded; failed / never-provisioned rows are
  safe to remove outright (a failed provision already tore its half-built box
  down per the worker contract).

  ssw8, SECOND DOOR (this row). Every site of this instance has its public-read
  CONTENT TOKEN revoked on the box FIRST, exactly as `delete_site/1` does for one
  site — because the FK cascade (`sites.barkpark_id` is `on_delete: :delete_all`)
  removes those site rows in the same statement WITHOUT ever calling
  `delete_site/1`. Before this, deleting an instance stranded one never-expiring
  public-read credential per site on a box the control plane no longer tracks:
  the same defect ssw8 measured, reached by a different door.

  ORDER IS LOAD-BEARING for the same reason it is in `delete_site/1`: the site
  rows ARE the pointers (`bootstrap_workspace`/`bootstrap_project` name the
  scope, `slug` names the label), and after `Repo.delete/1` nothing in this
  database can name what to revoke.

  A box that cannot confirm the revoke does NOT block the delete — the CP row is
  the truth — but it is never SILENT either: `revoke_barkpark_site_read_tokens/1`
  logs a warning naming the box slug and every `site-read-<slug>` label that may
  still be live, and `mix barkpark_cloud.site_read_tokens` finds them afterwards.
  The return shape is unchanged on purpose (six router call sites); the
  machine-readable report is available to any caller that wants it by calling
  `revoke_barkpark_site_read_tokens/1` itself — which is what the DEPROVISION arm
  does, so its outcomes land on the audit trail.
  """
  @spec delete_barkpark(Barkpark.t()) :: {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def delete_barkpark(%Barkpark{} = barkpark) do
    _ = deregister_barkpark_content_webhooks(barkpark)
    _ = revoke_barkpark_site_read_tokens(barkpark)
    Repo.delete(barkpark)
  end

  # The empty report — the shape `deregister_barkpark_content_webhooks/1` returns
  # for an instance with no sites. An EMPTY report and an ALL-`:ok` report are
  # different facts.
  @empty_content_webhook_report %{ok: [], noop: [], error: []}

  @doc """
  Deregister the content-publish webhook of EVERY site this instance is about to
  cascade away — the webhook half of the second door `revoke_barkpark_site_read_tokens/1`
  already closed for credentials (task-e360d05a2708fdb0).

  WHY IT IS NEEDED AT ALL. `sites.barkpark_id` is `on_delete: :delete_all`, so an
  instance delete removes its site rows in the DATABASE, without `delete_site/1`
  — and `delete_site/1` is where the deregister lives. Every content-bound site on
  a removed instance therefore left a `site-autodeploy-<id>` row on a box the
  control plane no longer tracks, pointed at a per-site receiver that answers 404
  forever, re-probed by the box's HALF-OPEN auto-disable latch until it gives up.
  The instance row was also the last thing that could NAME the box, so nothing
  could reap it afterwards either.

  ORDER IS LOAD-BEARING, exactly as it is in `delete_site/1`: the site rows ARE
  the pointers (`bootstrap_dataset` names the list route, the site id names the
  row), and after `Repo.delete/1` nothing in this database can name what to
  delete.

  BEST-EFFORT, NEVER BLOCKING, NEVER SILENT. A box that is down does not make its
  instance undeletable — the CP row is the truth — but every unconfirmed
  deregister is logged with the box slug and the `site-autodeploy-<id>` names that
  may still be live. Returns `%{ok: [slug], noop: [slug], error: [slug]}`:

    * `:ok`    — the box confirms no row by this site's name remains
    * `:noop`  — the site has no content binding (or its instance row is gone),
                 so there is nothing to deregister
    * `:error` — the delete was refused, OR the box's list could not be read at
                 all. An unreadable list is NOT a clean bill of health.
  """
  @spec deregister_barkpark_content_webhooks(Barkpark.t()) :: %{
          ok: [String.t()],
          noop: [String.t()],
          error: [String.t()]
        }
  def deregister_barkpark_content_webhooks(%Barkpark{} = barkpark) do
    outcomes =
      barkpark
      |> list_sites()
      |> Enum.map(fn site -> {deregister_content_webhook(site), site} end)

    report =
      Enum.reduce(outcomes, @empty_content_webhook_report, fn {outcome, site}, acc ->
        Map.update!(acc, outcome, &[site.slug | &1])
      end)
      |> Map.new(fn {outcome, slugs} -> {outcome, Enum.reverse(slugs)} end)

    if report.error != [] do
      names = Enum.map_join(for({:error, s} <- outcomes, do: s), ", ", &content_webhook_name/1)

      Logger.warning(
        "instance delete on #{barkpark.slug}: #{length(report.error)} content-publish " <>
          "webhook(s) could not be confirmed deregistered — #{names} may still be live on the " <>
          "box, and the site rows that named them are being deleted. Sweep with " <>
          "`mix barkpark_cloud.content_webhooks`."
      )
    end

    report
  end

  @doc """
  Delete a Site row — the CP half of a site delete. Cascades the site's
  deployments (`on_delete: :delete_all`). The BOX half (stop slots + disarm the
  Caddy route + delete the tree) is a separate `Sites.Deploy.teardown/2` the
  caller must run FIRST, or a still-serving box is orphaned by the deregister.

  stw9 (charter D56): the site's content-publish webhook is DEREGISTERED from the
  box first, best-effort. Skipping it is what produced guerrilla's 6 orphan
  `site-autodeploy-*` rows — endpoints whose every delivery 404s against a
  receiver that no longer resolves, until the box auto-disables them. A box that
  is down (or a webhook already gone) never blocks the delete: the CP row is the
  truth, and the leftover is reaped afterwards by
  `mix barkpark_cloud.content_webhooks`.

  WHICH IS *NOT* THE RECONCILER, and this doc said it was until stw10's second
  review measured it. `reconcile_content_webhooks/1` enumerates
  `list_content_webhook_sites/1` — a query over the LIVE `sites` table — and only
  ever issues `:put`/`:post`. A site that has been deleted has left that table, so
  the sweep never looks at its box row and could not delete one if it did. The
  reap is the mix task above: it enumerates the BOX's `site-autodeploy-*` rows and
  keeps only the ones whose site id still exists (`orphan_content_webhooks/1`).

  ssw8 (charter D40, deferred then and paid here): the site's public-read CONTENT
  TOKEN is REVOKED on the box in the same breath, and for the same reason —
  except a live credential is not merely noisy, it is an access grant that
  outlives the thing it was minted for. Measured on guerrilla 2026-07-28: 18 live
  `site-read-*` rows against 12 sites, six of them credentials for sites that no
  longer exist. Every site ever spawned and deleted left one.

  ORDER IS LOAD-BEARING. The revoke runs BEFORE `Repo.delete/1` because the site
  row IS the pointer: `bootstrap_workspace`/`bootstrap_project` name the scope the
  revoke route lives under and `slug` names the label. Delete first and the
  credential is still live with nothing in this database left to find it by.

  WHAT A FAILED REVOKE DOES. It does NOT block the delete — a box that is down
  would otherwise make its sites undeletable, and the CP row is the truth. But it
  is never SILENT either, which is the whole difference from the webhook above: a
  webhook orphan is a failing delivery the box eventually disables by itself,
  while a token orphan is a working credential nothing expires. So the outcome
  travels back to the caller in the ok-tuple as a third element, and the router
  turns `:error` into a 200 that says so and NAMES the leftover (box slug +
  `site-read-<slug>` label) — the pointer the deleted row can no longer hold.

  Returns `{:ok, site, %{read_token: :ok | :noop | :error}}`:

    * `:ok`    — the box confirms no live token by this site's label remains
                 (revoked now, or already gone / never minted)
    * `:noop`  — this site has no content binding, so there is nothing to revoke
    * `:error` — the revoke could not be CONFIRMED; assume the credential is live
  """
  @spec delete_site(Site.t()) ::
          {:ok, Site.t(), %{read_token: :ok | :noop | :error}}
          | {:error, Ecto.Changeset.t()}
          | {:error, :foreign_key_constraint, String.t()}
  def delete_site(%Site{} = site) do
    _ = deregister_content_webhook(site)
    read_token = revoke_site_read_token(site)

    case Repo.delete(site) do
      {:ok, deleted} -> {:ok, deleted, %{read_token: read_token}}
      {:error, changeset} -> {:error, changeset}
    end
  rescue
    # W70 S2 (D848/D856) — the INVERSE ORPHAN made typed. This is a bare
    # `Repo.delete` on a struct with no declared constraint, so a child FK that
    # regressed from CASCADE to RESTRICT/NO ACTION does not surface as
    # `{:error, changeset}` — the DATABASE raises `Ecto.ConstraintError` here,
    # AFTER the caller already tore the box down. Rather than let that crash
    # become an untyped 500 `server_error`, catch the foreign_key case and hand
    # the caller a typed tuple naming the constraint. `ConstraintError.message`
    # is a ~12-line developer blob (SQL, the changeset hint, the whole struct) —
    # it MUST NOT reach a user, so we surface only the constraint NAME and let
    # the router compose the two-halves sentence. Any OTHER constraint type
    # (unique/check/exclusion) is not something this row can hit and is re-raised
    # untouched so a genuine bug still crashes loudly.
    e in Ecto.ConstraintError ->
      case e do
        %Ecto.ConstraintError{type: :foreign_key, constraint: constraint} ->
          {:error, :foreign_key_constraint, constraint}

        other ->
          reraise other, __STACKTRACE__
      end
  end

  @doc """
  Land an agent health report onto `barkpark`. Accepts a subset of
  `%{health_status, version, git_commit, agent_status, last_seen_at}` — the
  narrow `health_changeset` means a health report can't rename the Barkpark or
  move it between Teams.
  """
  @spec upsert_health(Barkpark.t(), map()) ::
          {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def upsert_health(%Barkpark{} = barkpark, attrs) do
    barkpark
    |> Barkpark.health_changeset(attrs)
    |> Repo.update()
  end

  ## Health / staleness — the server-side detection of a SILENT agent (the
  ## ServerManagerJob analog). The push-only ingest above (upsert_health) only
  ## ever flips a row TOWARDS online; nothing notices when /v1/agent/report
  ## simply stops arriving. These functions back BarkparkCloud.Health.StalenessWorker.

  @doc """
  Barkparks that are CANDIDATES for a staleness flip — the worker's per-tick
  scan. Two gates apply to EVERY row:

    * `mode ∈ managed/byo` — instances WE operate (a `self_hosted` box is the
      Team's own responsibility, never alerted on);
    * the team has an `active` Subscription — Coolify's `stripe_invoice_paid`
      gate; we don't monitor (or alert on) an unpaid fleet.

  On top of those, a row qualifies through exactly ONE of two arms:

    * WENT SILENT — `agent_status == "online"` and the last heartbeat is older
      than `threshold`. Once the worker flips the row `offline` it leaves this
      arm, which IS the natural backoff (never re-incremented, never re-alerted
      — Barkpark has no active-probe channel to re-test it; the agent re-arms it
      via the report path).
    * NEVER REPORTED — `last_seen_at IS NULL` and the row was created before
      `threshold`: a box we provisioned or adopted whose agent has never sent a
      byte. This arm deliberately does NOT require `agent_status == "online"`,
      because nothing in `cloud/lib` writes `"online"` without co-writing
      `last_seen_at` in the same changeset (the only producer is the
      `POST /v1/agent/report` handler) — requiring it made the arm unreachable
      and the promise in this docstring untrue. Its backoff is the alert latch
      instead of the status flip: once `unreachable_notification_sent` is set the
      row leaves the candidate set, exactly one alert per never-reported box.

  Returns full `%Barkpark{}` structs, longest-silent first — never-reported rows
  sort ahead of rows with a stale heartbeat (`asc_nulls_first`), since a box that
  has never answered has been silent since it was created.
  """
  @spec stale_online_barkparks(DateTime.t()) :: [Barkpark.t()]
  def stale_online_barkparks(%DateTime{} = threshold) do
    from(b in Barkpark,
      join: s in Subscription,
      on: s.team_id == b.team_id and s.status == "active",
      where: b.mode in ["managed", "byo"],
      where:
        (b.agent_status == "online" and not is_nil(b.last_seen_at) and
           b.last_seen_at < ^threshold) or
          (is_nil(b.last_seen_at) and b.inserted_at < ^threshold and
             b.unreachable_notification_sent == false),
      order_by: [asc_nulls_first: b.last_seen_at]
    )
    |> Repo.all()
  end

  @doc """
  Increment a Barkpark's consecutive missed-heartbeat counter. Returns the
  updated row. Narrow write via `staleness_changeset/2` — cannot touch identity.
  """
  @spec bump_unreachable(Barkpark.t()) :: {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def bump_unreachable(%Barkpark{} = bp) do
    bp
    |> Barkpark.staleness_changeset(%{unreachable_count: bp.unreachable_count + 1})
    |> Repo.update()
  end

  @doc """
  Flip a silent Barkpark to offline: `agent_status → "offline"`, `health_status
  → "unknown"` (NOT `"down"` — we cannot probe; the agent is simply silent, and
  `"unknown"` is the honest state), and LATCH `unreachable_notification_sent` so
  the outage is alerted exactly ONCE. The online-only scan filter then drops this
  row from future ticks (the natural backoff).
  """
  @spec mark_offline(Barkpark.t()) :: {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def mark_offline(%Barkpark{} = bp) do
    bp
    |> Barkpark.staleness_changeset(%{
      agent_status: "offline",
      health_status: "unknown",
      unreachable_notification_sent: true
    })
    |> Repo.update()
  end

  @doc """
  Land an agent report AND reset the reachability bookkeeping in one call — the
  ingest path's recovery hook. Wraps `upsert_health/2`, then zeroes
  `unreachable_count` and clears the alert latch.

  Returns `{:recovered, bp}` when this report ENDED a latched outage (the
  StalenessWorker had flipped the box offline + alerted), else `{:ok, bp}`. A
  failed health upsert short-circuits with its `{:error, cs}`. The router's
  `POST /v1/agent/report` handler calls this to re-arm the latch; the recovery
  EMAIL itself is emitted by the handler's existing `maybe_dispatch_health_flip`
  (unknown→up ⇒ `:agent_reachable`), so this function stays mail-free.
  """
  @spec record_agent_report(Barkpark.t(), map()) ::
          {:ok, Barkpark.t()} | {:recovered, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def record_agent_report(%Barkpark{} = bp, attrs) do
    was_latched = bp.unreachable_notification_sent
    attrs = stamp_git_commit_first_seen(bp, attrs)

    with {:ok, bp} <- upsert_health(bp, attrs),
         {:ok, bp} <-
           bp
           |> Barkpark.staleness_changeset(%{
             unreachable_count: 0,
             unreachable_notification_sent: false
           })
           |> Repo.update() do
      if was_latched, do: {:recovered, bp}, else: {:ok, bp}
    end
  end

  # dr-w22-bl — the ONE datum the 14-day `agent_events` history is actually
  # asked for, materialised onto the row so a PAT-reachable surface can answer
  # it. `GET /v1/barkparks/:id/events` is `Auth.require_user` and pages at 200
  # rows (≈3 h of a 14-day record); `GET /v1/barkparks` is
  # `require_user_or_pat` + `require_ability("read")`. Stamping here means the
  # wider surface answers "since when has this box served this commit?" without
  # paging anything and without widening the events route's auth.
  #
  # THE RULE, and both of its refusals:
  #
  #   * stored sha and incoming sha are BOTH non-empty and DIFFER → stamp `now`.
  #     This is the only case where we OBSERVED the transition, so it is the
  #     only case we can date.
  #   * stored sha is nil/empty (a fresh row, an offline agent, an agent that
  #     predates `git_commit` in the report) → REFUSE. That sha may have been
  #     running for days before the first beat carrying it reached us; stamping
  #     `now` would report a weeks-old commit as freshly deployed. NULL means
  #     UNMEASURED, and this is the case that makes that promise true.
  #   * same sha as the row already carries → REFUSE, and DO NOT re-stamp. A
  #     steady box beats every 60 s; a re-stamp would turn "first seen" into
  #     "last seen", which the row already has under its own name.
  #
  # `Map.drop/2` is not tidiness. `attrs` on the live path is built by the
  # `POST /v1/agent/report` handler from named report fields, but this function
  # is public and the column must be SERVER-COMPUTED on every call — dropping
  # both the atom and the string spelling first means a caller-supplied value
  # can never reach `health_changeset/2`.
  defp stamp_git_commit_first_seen(%Barkpark{} = bp, attrs) do
    attrs = Map.drop(attrs, [:git_commit_first_seen_at, "git_commit_first_seen_at"])

    stored = presence(bp.git_commit)

    {key, incoming} =
      cond do
        Map.has_key?(attrs, :git_commit) -> {:git_commit_first_seen_at, attrs[:git_commit]}
        Map.has_key?(attrs, "git_commit") -> {"git_commit_first_seen_at", attrs["git_commit"]}
        true -> {:git_commit_first_seen_at, nil}
      end

    incoming = presence(incoming)

    if stored && incoming && stored != incoming do
      # THE KEY SPELLING IS NOT COSMETIC. `Ecto.Changeset.cast/4` REFUSES a map
      # with mixed atom and string keys outright (`Ecto.CastError`), so putting
      # an atom key into a string-keyed attrs map does not merely fail to stamp —
      # it makes the whole health report raise, and the live
      # `POST /v1/agent/report` path would 500 on the one beat that changes the
      # sha. The stamp therefore takes its spelling from the `git_commit` key it
      # was derived from.
      Map.put(attrs, key, DateTime.truncate(DateTime.utc_now(), :microsecond))
    else
      attrs
    end
  end

  defp presence(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp presence(_), do: nil

  @doc """
  Seconds since `last_seen_at` before a heartbeat counts as missed. Default
  #{@default_health_stale_after_seconds}s (≈3 agent ticks); overridable via
  `config :barkpark_cloud, :health_stale_after_seconds` (tests set it low).
  """
  @spec health_stale_after_seconds() :: pos_integer()
  def health_stale_after_seconds do
    Application.get_env(
      :barkpark_cloud,
      :health_stale_after_seconds,
      @default_health_stale_after_seconds
    )
  end

  @doc """
  Consecutive missed ticks before the offline flip + alert. Default
  #{@default_health_down_after_count} (Coolify's `unreachable_count >= 2`);
  overridable via `config :barkpark_cloud, :health_down_after_count`.
  """
  @spec health_down_after_count() :: pos_integer()
  def health_down_after_count do
    Application.get_env(
      :barkpark_cloud,
      :health_down_after_count,
      @default_health_down_after_count
    )
  end

  ## Billing suspension — the teeth behind a lapsed subscription.

  @doc """
  Suspend every MANAGED Barkpark a `team` owns — the billing-lapse enforcement
  (Coolify-anchor: `Team::subscriptionEnded()` walks `team->servers` and disables
  each). `reason` is `"billing_lapsed"` | `"billing_past_due"`.

  One bulk `UPDATE` (`Repo.update_all`), not a per-row changeset loop, so a fleet
  of N boxes is suspended in a single statement. IDEMPOTENT: the
  `suspended == false` guard means a second call suspends nothing (count 0) and
  never re-stamps `suspended_at`. Only `mode == "managed"` rows are touched —
  self-hosted / byo instances aren't ours to disable (Coolify-anchor: a
  self-hosted install is exempt from billing entirely).

  Returns `{:ok, count}` — the number of rows newly suspended.
  """
  @spec suspend_team_barkparks(Team.t() | binary(), String.t()) :: {:ok, non_neg_integer()}
  def suspend_team_barkparks(team, reason) when is_binary(reason) do
    tid = team_id(team)
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    {count, _} =
      Barkpark
      |> where([b], b.team_id == ^tid and b.suspended == false and b.mode == "managed")
      |> Repo.update_all(
        set: [suspended: true, suspended_reason: reason, suspended_at: now, updated_at: now]
      )

    {:ok, count}
  end

  @doc """
  Lift suspension on every Barkpark a `team` owns, WHATEVER suspended it. Bulk
  `UPDATE`, idempotent via the `suspended == true` guard (a second call clears
  nothing). Clears the reason + timestamp. Returns `{:ok, count}`.

  NOT THE BILLING PATH ANY MORE (cch-w55-s4). This used to read "billing
  recovered" and was called by both billing recovery sites; being reason- and
  mode-blind, it lifted `"quota_exceeded"` flags a downgrade had set and revived
  `self_hosted` rows `suspend_team_barkparks/2` refuses to touch. Billing now
  calls `resume_billing_suspended/1`. Nothing in `lib/` calls this function
  today — it is kept as the deliberate BLANKET lift (an operator-scale "clear
  every suspension for this team"), and a new caller must mean that, not
  "recover a payer". If you want the billing axis, you want the other one.
  """
  @spec resume_team_barkparks(Team.t() | binary()) :: {:ok, non_neg_integer()}
  def resume_team_barkparks(team) do
    tid = team_id(team)
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    {count, _} =
      Barkpark
      |> where([b], b.team_id == ^tid and b.suspended == true)
      |> Repo.update_all(
        set: [suspended: false, suspended_reason: nil, suspended_at: nil, updated_at: now]
      )

    {:ok, count}
  end

  @doc """
  cch-w55-s4: lift ONLY the suspensions a paid invoice is entitled to lift — the
  billing axis, on `mode == "managed"` rows. The reason-and-mode-scoped twin of
  `suspend_team_barkparks/2`, and the one the billing recovery paths call.

  WHY IT IS NOT `resume_team_barkparks/1`. That function's entire `where` is
  `team_id and suspended == true`: no reason scope and no mode scope, while its
  suspend twin has both. So a paid invoice used to clear a `"quota_exceeded"`
  flag the billing axis never set — a team downgraded from `support_plus` to
  `supporter` ended with FIVE live boxes on a three-box plan, with nothing
  scheduled to re-suspend them — and it revived a `self_hosted` row that
  `suspend_team_barkparks/2` had refused to touch (count 0).

  WHY BOTH REASONS, not just `"billing_lapsed"`. `Billing.maybe_enforce/1`
  stamps `"billing_past_due"` when a grace window elapses. A resume scoped to
  `"billing_lapsed"` alone would strand those boxes FOREVER — trading an
  over-grant for a permanent under-restore (it reds
  `billing_lifecycle_test.exs`'s dunning-recovery arms). The billing axis owns
  exactly these two reasons, and this function lifts exactly them.

  One bulk `UPDATE`; idempotent (a second call clears nothing, count 0).
  Returns `{:ok, count}`.
  """
  @spec resume_billing_suspended(Team.t() | binary()) :: {:ok, non_neg_integer()}
  def resume_billing_suspended(team) do
    tid = team_id(team)
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    {count, _} =
      Barkpark
      |> where(
        [b],
        b.team_id == ^tid and b.suspended == true and b.mode == "managed" and
          b.suspended_reason in ["billing_lapsed", "billing_past_due"]
      )
      |> Repo.update_all(
        set: [suspended: false, suspended_reason: nil, suspended_at: nil, updated_at: now]
      )

    {:ok, count}
  end

  ## Quota reconciler suspension — the reversible plan-ceiling enforcement.
  #
  # A SEPARATE axis from the bulk billing-lapse suspend above: these single-row
  # helpers stamp/clear the `"quota_exceeded"` reason (driven by
  # `Billing.reconcile_plan_limit/1`).
  #
  # HOW FAR THE INDEPENDENCE ACTUALLY GOES (cch-w55-s4 retraction). This comment
  # used to assert that "a downgrade suspend and a billing-lapse suspend never
  # restore each other." That holds in the SUSPEND direction only: each side
  # stamps its own reason and neither clears the other's. In the RESTORE
  # direction it was FALSE — `resume_team_barkparks/1` is reason-blind and did
  # clear `"quota_exceeded"` rows whenever a billing recovery ran. The billing
  # recovery paths now call `resume_billing_suspended/1` above, which IS
  # reason-scoped, so the independence holds both ways for those callers; a
  # direct `resume_team_barkparks/1` call remains blanket by design and is not
  # the billing axis. All three helpers below reuse main's `suspend_changeset`
  # and `suspended*` columns — no new schema.

  @doc """
  usage-limits-quotas: a Team's QUOTA-suspended instances (reason
  `"quota_exceeded"`), OLDEST first. The downgrade reconciler suspends
  NEWEST-first; the recovery sweep re-enables in this (oldest-first) order so the
  earliest-bought boxes come back first. Deliberately scoped to the quota reason
  so a billing-lapsed box is never listed here (and so never auto-restored).
  """
  @spec list_quota_suspended_barkparks(Team.t() | binary()) :: [Barkpark.t()]
  def list_quota_suspended_barkparks(team) do
    tid = team_id(team)

    Barkpark
    |> where([b], b.team_id == ^tid and b.suspended_reason == ^Billing.quota_suspended_reason())
    |> order_by([b], asc: b.inserted_at)
    |> Repo.all()
  end

  @doc """
  usage-limits-quotas: stamp `barkpark`'s reconciler-suspension marker with
  `reason` (Coolify's reversible force-disable). CONTROL-PLANE truth only — flips
  the flags the dashboard renders and the agent gate reads; physically pausing
  the on-box agent is a Go-worker follow-up (the same boundary
  `delete_barkpark/1` documents). Reuses the narrow `suspend_changeset`.
  """
  @spec suspend_barkpark(Barkpark.t(), String.t()) ::
          {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def suspend_barkpark(%Barkpark{} = barkpark, reason) when is_binary(reason) do
    barkpark
    |> Barkpark.suspend_changeset(%{
      suspended: true,
      suspended_reason: reason,
      suspended_at: DateTime.truncate(DateTime.utc_now(), :microsecond)
    })
    |> Repo.update()
  end

  @doc """
  usage-limits-quotas: clear `barkpark`'s suspension marker — the reversible
  recovery half (re-enable exactly what a downgrade suspended). Clears the reason
  and timestamp too, so a restored box carries no stale suspension state.
  """
  @spec unsuspend_barkpark(Barkpark.t()) :: {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def unsuspend_barkpark(%Barkpark{} = barkpark) do
    barkpark
    |> Barkpark.suspend_changeset(%{suspended: false, suspended_reason: nil, suspended_at: nil})
    |> Repo.update()
  end

  # dwb-4: the content-template catalog the go-live handler validates against.
  # MIRRORS the Go worker's embedded catalog (internal/provisioner/catalog —
  # TestCatalogCarriesTheShippedTemplates locks that side to this exact SET); an
  # unknown slug must be rejected HERE, at launch (a 4xx), never discovered on a
  # burned box mid-provision. One slug per line: new templates insert at the
  # head (scaffy add-site-template), and the Go lock compares as a set.
  @known_templates [
    # new content-template slugs land here (head of list)
    "astro-search-starter",
    "blog-starter",
    "place-directory",
    "search-starter",
    "website-starter"
  ]

  @doc """
  The valid content-template slugs a launch may carry (dwb-4), mirroring
  the Go worker's embedded catalog (`catalog.Names()`).
  """
  @spec known_templates() :: [String.t()]
  def known_templates, do: @known_templates

  @doc "Is `slug` a known content-template? (dwb-4 launch validation.)"
  @spec known_template?(String.t()) :: boolean()
  def known_template?(slug) when is_binary(slug), do: slug in @known_templates
  def known_template?(_), do: false

  ## Provisioning jobs — the queue bridging this control plane and the Go worker

  @doc """
  Enqueue a `pending` provision job for `barkpark` — the async half of go-live,
  and the target of the Retry path. After the pay + registry write, this is what
  hands the work to the off-box Go warm-pool provisioner.

  IDEMPOTENT under double-submit (dwb-11): if an ACTIVE (pending/claimed)
  provision job already exists for this barkpark, returns `{:error,
  :already_provisioning}` rather than enqueuing a second one — a double-click
  Retry can NEVER open a second concurrent provision (and bill a second box). The
  app-level `active_provision_job?/1` check is the friendly fast path; the partial
  unique index `provision_jobs_one_active_per_barkpark_kind_idx` is the atomic
  race backstop (two truly-concurrent enqueues that both pass the check collide on
  insert, and the loser's constraint error is translated to the same
  `:already_provisioning`). A terminal succeeded/failed job never blocks — a
  legitimate retry after a failure still enqueues.
  """
  @spec enqueue_provision_job(Barkpark.t() | binary()) ::
          {:ok, ProvisionJob.t()} | {:error, :already_provisioning | Ecto.Changeset.t()}
  def enqueue_provision_job(barkpark) do
    bp_id = barkpark_id(barkpark)

    if active_job_of_kind?(bp_id, "provision") do
      {:error, :already_provisioning}
    else
      %ProvisionJob{}
      |> ProvisionJob.changeset(%{barkpark_id: bp_id, status: "pending"})
      |> Repo.insert()
      |> translate_active_job_conflict(:already_provisioning)
    end
  end

  @doc """
  Enqueue a `pending` DEPROVISION job for `barkpark` — the Remove path. The Go
  worker drains it, deletes the Hetzner box (resolved by its `host` IP from the
  `barkpark-managed` label list) + the DNS record, and reports back; on success
  the control plane deletes the barkpark row (`succeed_deprovision_job/1`).

  Guarded against a duplicate concurrent removal: if an ACTIVE (pending/claimed)
  deprovision job already exists for this barkpark, returns `{:error,
  :already_deprovisioning}` rather than enqueuing a second one.
  """
  @spec enqueue_deprovision_job(Barkpark.t() | binary()) ::
          {:ok, ProvisionJob.t()} | {:error, :already_deprovisioning | Ecto.Changeset.t()}
  def enqueue_deprovision_job(barkpark) do
    bp_id = barkpark_id(barkpark)

    if active_deprovision_job?(bp_id) do
      {:error, :already_deprovisioning}
    else
      %ProvisionJob{}
      |> ProvisionJob.changeset(%{barkpark_id: bp_id, kind: "deprovision", status: "pending"})
      |> Repo.insert()
      # dwb-11: the app-level check above is check-then-insert; two concurrent
      # Removes can both pass it. The partial unique index is the atomic backstop
      # — translate the loser's constraint error to the same dedup signal so a
      # racing double-remove is idempotent, never two teardown jobs.
      |> translate_active_job_conflict(:already_deprovisioning)
    end
  end

  @doc false
  def active_deprovision_job?(barkpark_id),
    do: active_job_of_kind?(barkpark_id, "deprovision")

  @doc """
  Enqueue a `pending` ATTACH-DOMAIN job for `barkpark` — the custom-domain
  attach path (instance custom domains). The Go worker drains it, upserts the
  platform DNS A record (platform-zone hosts) or re-verifies the customer's own
  DNS already points at the box (external FQDNs, attach-domain V2), wires the
  box (extra origin + Caddy vhost + restarts), and reports back; the
  `custom_host` itself was already persisted by
  `set_custom_host/2` before this enqueue, so the job's success just flips the
  job row.

  Guarded against a duplicate concurrent attach: if an ACTIVE (pending/claimed)
  attach-domain job already exists for this barkpark, returns `{:error,
  :already_attaching}` rather than enqueuing a second one (the partial unique
  index is the atomic race backstop, exactly as for deprovision).
  """
  @spec enqueue_attach_domain_job(Barkpark.t() | binary()) ::
          {:ok, ProvisionJob.t()} | {:error, :already_attaching | Ecto.Changeset.t()}
  def enqueue_attach_domain_job(barkpark) do
    bp_id = barkpark_id(barkpark)

    if active_job_of_kind?(bp_id, "attach_domain") do
      {:error, :already_attaching}
    else
      %ProvisionJob{}
      |> ProvisionJob.changeset(
        Map.merge(
          %{barkpark_id: bp_id, kind: "attach_domain", status: "pending"},
          ownership_snapshot(bp_id)
        )
      )
      |> Repo.insert()
      |> translate_active_job_conflict(:already_attaching)
    end
  end

  @doc """
  azh-w6 (S14c): enqueue a `pending` RESURRECT job for `barkpark` — the
  portable-archive restore path. `bundle_ref` names the object-storage archive
  the Go worker pulls + rehydrates onto the fresh box; it rides the job (not the
  barkpark row) and is threaded into the worker's resurrect claim payload.

  Same one-active-per-kind guard as provision/deprovision: an ACTIVE
  (pending/claimed) resurrect job already in flight for this barkpark returns
  `{:error, :already_resurrecting}` rather than enqueuing a second restore (the
  partial unique index is the atomic race backstop, as elsewhere).
  """
  @spec enqueue_resurrect_job(Barkpark.t() | binary(), String.t()) ::
          {:ok, ProvisionJob.t()} | {:error, :already_resurrecting | Ecto.Changeset.t()}
  def enqueue_resurrect_job(barkpark, bundle_ref) when is_binary(bundle_ref) do
    bp_id = barkpark_id(barkpark)

    if active_job_of_kind?(bp_id, "resurrect") do
      {:error, :already_resurrecting}
    else
      %ProvisionJob{}
      |> ProvisionJob.changeset(%{
        barkpark_id: bp_id,
        kind: "resurrect",
        status: "pending",
        bundle_ref: bundle_ref
      })
      |> Repo.insert()
      |> translate_active_job_conflict(:already_resurrecting)
    end
  end

  @support_box_cap_default 3

  @doc """
  Owner ruling #37 (2026-10-03): how many CP-PROVISIONED support boxes `team`
  may hold — its operator-set `support_box_cap`, else the platform default
  (`config :barkpark_cloud, :support_box_cap_default`, #{@support_box_cap_default}
  when unset). Register-only supports (the team's own boxes) never count.
  """
  @spec support_box_cap(map()) :: non_neg_integer()
  def support_box_cap(%{support_box_cap: cap}) when is_integer(cap) and cap >= 0, do: cap

  def support_box_cap(_team),
    do: Application.get_env(:barkpark_cloud, :support_box_cap_default, @support_box_cap_default)

  @doc """
  The team's CP-provisioned support boxes: support rows that carry a
  `provision_support` job (pending, claimed, done or failed — a failed one may
  still hold a box until it tears down, so it counts). Register-only supports
  have no such job and are not counted.
  """
  @spec count_provisioned_supports(Ecto.UUID.t()) :: non_neg_integer()
  def count_provisioned_supports(team_id) do
    Repo.one(
      from b in Barkpark,
        as: :bp,
        where: b.team_id == ^team_id and b.fleet_role == "support",
        where:
          exists(
            from j in ProvisionJob,
              where: j.barkpark_id == parent_as(:bp).id and j.kind == "provision_support"
          ),
        select: count(b.id)
    )
  end

  @doc """
  Register a support row AND enqueue its `provision_support` job under the
  team's support-box cap (owner ruling #37), in ONE transaction that holds the
  team row lock — so two concurrent requests cannot both pass a cap of N with N
  boxes held. `{:error, {:support_cap_reached, cap, count}}` names the ceiling.
  """
  def provision_support_capped(team, attrs) do
    Repo.transaction(fn ->
      locked = Repo.one!(from t in Team, where: t.id == ^team.id, lock: "FOR UPDATE")
      cap = support_box_cap(locked)
      held = count_provisioned_supports(team.id)

      cond do
        held >= cap ->
          Repo.rollback({:support_cap_reached, cap, held})

        true ->
          with {:ok, support} <- register_support_barkpark(team, attrs),
               {:ok, job} <- enqueue_support_provision_job(support) do
            {support, job}
          else
            {:error, reason} -> Repo.rollback(reason)
          end
      end
    end)
  end

  @doc "Operator-only: set (or with `nil`, clear) a team's support-box cap."
  def set_support_box_cap(%Team{} = team, cap) when is_nil(cap) or is_integer(cap) do
    team |> Team.support_cap_changeset(%{support_box_cap: cap}) |> Repo.update()
  end

  @doc """
  PDF-D83 (Personal Dev Fleet MVP-0): enqueue a `pending` PROVISION_SUPPORT job
  for `barkpark` — the CP-side inversion of add-support. The support row is
  written FIRST (host nil), then this enqueues the job the Go provisioner drains
  to stand up the box server-side (no local Hetzner token). The support's parent
  main and the parent's admin token travel in the CLAIM payload, not on this row.

  Same one-active-per-kind guard as provision/deprovision/resurrect: an ACTIVE
  (pending/claimed) `provision_support` job already in flight for this barkpark
  returns `{:error, :already_provisioning}` rather than enqueuing a second box
  (the partial unique index is the atomic race backstop, as elsewhere).
  """
  @spec enqueue_support_provision_job(Barkpark.t() | binary()) ::
          {:ok, ProvisionJob.t()} | {:error, :already_provisioning | Ecto.Changeset.t()}
  def enqueue_support_provision_job(barkpark) do
    bp_id = barkpark_id(barkpark)

    if active_job_of_kind?(bp_id, "provision_support") do
      {:error, :already_provisioning}
    else
      %ProvisionJob{}
      |> ProvisionJob.changeset(%{
        barkpark_id: bp_id,
        kind: "provision_support",
        status: "pending"
      })
      |> Repo.insert()
      |> translate_active_job_conflict(:already_provisioning)
    end
  end

  @doc """
  PDF-D94 (`pdf-bl-console-key-custody`): enqueue a `pending` PUSH_AGENT_KEY job
  for `barkpark` — the console paste-a-key path. The job row carries ONLY the
  routing fact (barkpark_id + kind); the key itself is stashed in-memory by the
  ROUTER (`AgentKeyStash.put/3`, keyed by the job id this returns) so nothing
  durable ever holds key material (D62 amended: NEVER KEEPS).

  Same one-active-per-kind guard as the other kinds: an ACTIVE (pending/claimed)
  `push_agent_key` job already in flight for this barkpark returns
  `{:error, :already_delivering}` — one key in transit per box at a time.
  """
  @spec enqueue_agent_key_push_job(Barkpark.t() | binary()) ::
          {:ok, ProvisionJob.t()} | {:error, :already_delivering | Ecto.Changeset.t()}
  def enqueue_agent_key_push_job(barkpark) do
    bp_id = barkpark_id(barkpark)

    if active_job_of_kind?(bp_id, "push_agent_key") do
      {:error, :already_delivering}
    else
      %ProvisionJob{}
      |> ProvisionJob.changeset(
        Map.merge(
          %{barkpark_id: bp_id, kind: "push_agent_key", status: "pending"},
          ownership_snapshot(bp_id)
        )
      )
      |> Repo.insert()
      |> translate_active_job_conflict(:already_delivering)
    end
  end

  @doc """
  isu-w5 (task-509f5fd02bc48f9c): enqueue a `pending` ENABLE_APPLY job for
  `barkpark` — the retro-arm rail that flips `BARKPARK_SELF_UPDATE_APPLY=1` on a
  live managed box (+ app restart) so its one-click/autoupdate executor works.
  New boxes provision with the flag; this repairs the pre-flag cohort instead of
  leaving them silently skipped by the rollout.

  Same one-active-per-kind guard as the other kinds: an ACTIVE (pending/claimed)
  `enable_apply` job already in flight for this barkpark returns
  `{:error, :already_arming}` — one arming in transit per box at a time, so the
  hourly unarmed re-measurement never piles up duplicate jobs.
  """
  @spec enqueue_enable_apply_job(Barkpark.t() | binary()) ::
          {:ok, ProvisionJob.t()} | {:error, :already_arming | Ecto.Changeset.t()}
  def enqueue_enable_apply_job(barkpark) do
    bp_id = barkpark_id(barkpark)

    if active_job_of_kind?(bp_id, "enable_apply") do
      {:error, :already_arming}
    else
      %ProvisionJob{}
      |> ProvisionJob.changeset(
        Map.merge(
          %{barkpark_id: bp_id, kind: "enable_apply", status: "pending"},
          ownership_snapshot(bp_id)
        )
      )
      |> Repo.insert()
      |> translate_active_job_conflict(:already_arming)
    end
  end

  @doc """
  THE AUTO-ENQUEUE (task-509f5fd02bc48f9c criterion 2): file an enable-apply job
  for a box that was just MEASURED unarmed — but only when the repair is
  actually consented and deliverable. The admin's autoupdate opt-in IS the
  consent (a managed box is cloud-operated by definition), so the gate is:

    * `autoupdate_enabled` — the team asked for unattended updates; arming is
      what makes that ask real. A box opted OUT is never touched.
    * not `suspended` — never SSH into a suspended customer's box.
    * a non-blank `host` — nowhere to deliver otherwise.

  Best-effort AND quiet on dedup: `{:error, :already_arming}` means the rail is
  already carrying this box (the hourly sweep re-reports unarmed until the job
  lands) and is returned as `:ok`-shaped `{:ok, :already_arming}` so callers on
  measurement paths never treat it as a failure. A box outside the gate returns
  `{:ok, :skipped}`.
  """
  @spec maybe_enqueue_enable_apply_job(Barkpark.t()) ::
          {:ok, ProvisionJob.t() | :already_arming | :skipped} | {:error, Ecto.Changeset.t()}
  def maybe_enqueue_enable_apply_job(%Barkpark{} = bp) do
    eligible? =
      bp.autoupdate_enabled == true and bp.suspended == false and
        is_binary(bp.host) and bp.host != ""

    if eligible? do
      case enqueue_enable_apply_job(bp) do
        {:ok, job} -> {:ok, job}
        {:error, :already_arming} -> {:ok, :already_arming}
        {:error, cs} -> {:error, cs}
      end
    else
      {:ok, :skipped}
    end
  end

  # dwb-11: map a lost race on the one-active-job-per-barkpark-kind partial unique
  # index to a clean dedup atom. Any OTHER changeset error (or the {:ok, _} happy
  # path) passes through unchanged — only the money-path collision is rewritten.
  defp translate_active_job_conflict({:ok, _} = ok, _atom), do: ok

  defp translate_active_job_conflict({:error, %Ecto.Changeset{errors: errors}} = err, atom) do
    if Enum.any?(errors, fn {_field, {_msg, opts}} ->
         Keyword.get(opts, :constraint_name) ==
           "provision_jobs_one_active_per_barkpark_kind_idx"
       end) do
      {:error, atom}
    else
      err
    end
  end

  @doc """
  Cancel every still-PENDING deprovision job for `team`'s barkparks — the
  money-path guard the trial→paid conversion calls (dwb-13). If the trial-expiry
  worker enqueued a teardown just before a team subscribed, this deletes those
  not-yet-claimed jobs so a now-paying team's boxes are never torn down. Only
  `pending` rows are deleted — a `claimed` job is already mid-teardown at the Go
  worker and is not ours to yank. Returns the count deleted.
  """
  @spec cancel_pending_deprovision_jobs(Team.t() | binary()) :: non_neg_integer()
  def cancel_pending_deprovision_jobs(team) do
    tid = team_id(team)

    {count, _} =
      from(j in ProvisionJob,
        join: b in Barkpark,
        on: b.id == j.barkpark_id,
        where: b.team_id == ^tid and j.kind == "deprovision" and j.status == "pending"
      )
      |> Repo.delete_all()

    count
  end

  @doc """
  True when `barkpark` has a PROVISION job still in flight (pending or claimed) —
  the guard the Remove path uses for a not-yet-live (host nil) instance: deleting
  the registry row mid-provision would let the worker bring a box up that the
  control plane then can't see (succeed_job no-ops on the missing barkpark),
  leaving a LIVE, BILLED box with no row and no deprovision job. The DELETE route
  refuses (409) while a provision is in flight.
  """
  @spec active_provision_job?(Barkpark.t() | binary()) :: boolean()
  def active_provision_job?(barkpark), do: active_job_of_kind?(barkpark_id(barkpark), "provision")

  @doc """
  True when `barkpark` has ANY job in flight (pending or claimed) whose
  completion would touch infrastructure only this row still names — the guard
  every "refuse to delete the row mid-flight" site wants (task-688ebffc4b0aa50a).

  A DENYLIST, NOT AN ALLOWLIST, and that is the entire point. This guard has now
  been wrong TWICE for the same reason: it named the kinds its author knew and
  silently failed to cover the rest. First `"provision"` alone missed
  `"provision_support"` — a support is never enqueued under `"provision"`
  (PDF-D83) — and both of its call sites accept support rows, since
  `DELETE /v1/barkparks/:id` matches on team alone with no `fleet_role` filter and
  `POST /v1/internal/barkparks/:id/deprovision` takes any row at all. Then
  `["provision", "provision_support"]` missed `"resurrect"`, which
  `ProvisionJob`'s own moduledoc describes as recreating a machine as a
  provision. Six kinds exist today; there will be a seventh, and an allowlist
  fails it silently the same way.

  So the set is inverted: everything blocks EXCEPT the kinds proven safe. A newly
  added kind is covered by default and has to be argued OUT, not remembered IN.
  This is the discipline `reap_stale_provision_jobs/0` already uses with its
  `j.kind != "provision_support"` catch-all arm.

  EXCLUDED, each because completing it strands nothing this row names:

    * `"deprovision"` — it IS the teardown. Blocking on it would refuse the very
      operation that cleans up, and `enqueue_deprovision_job/1`'s own dedup guard
      already prevents a second one.
    * `"push_agent_key"` — writes a key to a box that already exists and is
      already named. It creates no infrastructure, so it can strand none.

  Everything else blocks: `provision`, `provision_support`, `resurrect`, and
  `attach_domain`. `attach_domain` is in the set deliberately — its worker upserts
  an A record (`AttachDomainWith`), so a row deleted mid-flight strands DNS
  pointing at a box nothing can see. That narrows, but does not close, the race
  filed as task-c1014bb6c82298c2: a job already CLAIMED when the delete lands is
  past any check the control plane can make.

  NOTE ON REACH: every call site consults this only on the NOT-YET-LIVE arm (a
  live `host` routes to a deprovision job first), so the kind that actually bites
  today is `resurrect` — the one kind that can be in flight while `host` is still
  nil. The wider set is future-proofing, and is the reason a seventh kind will not
  need this doc rewritten.
  """
  @spec active_job_blocking_delete?(Barkpark.t() | binary()) :: boolean()
  def active_job_blocking_delete?(barkpark),
    do: active_job_except_kinds?(barkpark_id(barkpark), ["deprovision", "push_agent_key"])

  # Both predicates below differ only in how they constrain `kind`, so the whole
  # WHERE is composed as one dynamic and interpolated at the TOP LEVEL — Ecto
  # rejects a dynamic nested inside an `and`, which is what a first cut here did.
  defp active_job_of_kind?(barkpark_id, kind) do
    active_job?(dynamic([j], j.barkpark_id == ^barkpark_id and j.kind == ^kind))
  end

  defp active_job_except_kinds?(barkpark_id, kinds) do
    active_job?(dynamic([j], j.barkpark_id == ^barkpark_id and j.kind not in ^kinds))
  end

  defp active_job?(kind_scope) do
    from(j in ProvisionJob,
      where: ^kind_scope,
      where: j.status in ["pending", "claimed"],
      limit: 1,
      select: 1
    )
    |> Repo.one()
    |> case do
      nil -> false
      _ -> true
    end
  end

  @doc """
  Atomically claim the next claimable provision job for `claim_token`. This is
  the worker's pull, and it is the canonical Postgres job-claim: one transaction
  that SELECTs the oldest claimable row `FOR UPDATE SKIP LOCKED LIMIT 1` and
  UPDATEs that same locked row to `claimed`. The row-level lock makes the claim
  self-evidently race-safe — a second worker polling concurrently SKIPs the
  locked row and grabs the next claimable one, so two workers can never claim the
  same job (no CAS retry loop needed; the database serializes the contention).

  A row is *claimable* when it is either:

    * `pending` — never claimed, OR
    * `claimed` but STALE — `claimed_at` older than the staleness threshold
      (`stale_after_seconds/1` — PER-KIND: `provision_support` uses the
      35-minute support budget, every other kind the generic worker provision
      timeout + margin).
      A stale claim means the worker crashed or its succeed/fail report failed in
      transit and — per the worker contract — it tore down its box and LEFT the
      row "claimed"; re-claiming it runs a fresh attempt. A FRESH `claimed` row
      (within the threshold) is NOT re-claimable, so a live worker is never raced.

  Stale recovery is BOUNDED by `attempts`: every (re)claim bumps `attempts`. A
  stale row whose `attempts` have already reached `max_provision_attempts/0` is
  transitioned to `"failed"` ("exceeded max provision attempts") instead of being
  handed out again, and the claim moves on to the next claimable row — so a
  permanently-failing job stops looping forever.

  Returns `{job, barkpark}` for the claimed job, or `nil` when nothing is
  claimable (the worker's 204 / sleep path).
  """
  @spec claim_next_job(String.t(), String.t()) :: {ProvisionJob.t(), Barkpark.t()} | nil
  def claim_next_job(claim_token, kind \\ "provision")
      when is_binary(claim_token) and is_binary(kind) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)
    stale_before = DateTime.add(now, -stale_after_seconds(kind), :second)
    max_attempts = max_provision_attempts()

    result =
      Repo.transaction(fn ->
        claim_loop(claim_token, kind, now, stale_before, max_attempts)
      end)

    case result do
      {:ok, claim} -> claim
      {:error, _} -> nil
    end
  end

  @doc """
  Atomically claim the next claimable DEPROVISION job — the Remove path's worker
  pull. Same machinery as `claim_next_job/2`, filtered to `kind: "deprovision"`.
  """
  @spec claim_next_deprovision_job(String.t()) :: {ProvisionJob.t(), Barkpark.t()} | nil
  def claim_next_deprovision_job(claim_token) when is_binary(claim_token),
    do: claim_next_job(claim_token, "deprovision")

  @doc """
  Atomically claim the next claimable ATTACH-DOMAIN job — the custom-domain
  attach path's worker pull. Same machinery as `claim_next_job/2`, filtered to
  `kind: "attach_domain"`.
  """
  @spec claim_next_attach_domain_job(String.t()) :: {ProvisionJob.t(), Barkpark.t()} | nil
  def claim_next_attach_domain_job(claim_token) when is_binary(claim_token),
    do: claim_next_job(claim_token, "attach_domain")

  @doc """
  azh-w6 (S14c): atomically claim the next claimable RESURRECT job — the
  portable-archive restore worker's pull. Same machinery as `claim_next_job/2`,
  filtered to `kind: "resurrect"` (so a resurrect job is never handed to a
  provision worker and vice-versa).
  """
  @spec claim_next_resurrect_job(String.t()) :: {ProvisionJob.t(), Barkpark.t()} | nil
  def claim_next_resurrect_job(claim_token) when is_binary(claim_token),
    do: claim_next_job(claim_token, "resurrect")

  @doc """
  PDF-D83: atomically claim the next claimable PROVISION_SUPPORT job — the fleet
  support provisioner's pull. Same machinery as `claim_next_job/2`, filtered to
  `kind: "provision_support"` (so a support job is never handed to a main-provision
  worker and vice-versa). The router folds the pinned support map — parent url +
  admin token, dataset, workspace, name — onto the claim payload.
  """
  @spec claim_next_support_provision_job(String.t()) :: {ProvisionJob.t(), Barkpark.t()} | nil
  def claim_next_support_provision_job(claim_token) when is_binary(claim_token),
    do: claim_next_job(claim_token, "provision_support")

  @doc """
  PDF-D94: atomically claim the next claimable PUSH_AGENT_KEY job — the agent-key
  delivery worker's pull. Same machinery as `claim_next_job/2`, filtered to
  `kind: "push_agent_key"`. The ROUTER pops the in-memory key for the claimed job
  id (`AgentKeyStash.take/1` — delete-on-read) and folds it onto the claim
  payload; a missing stash entry (CP restart, expiry, second hand-out) fails the
  job honestly at the route instead of delivering nothing.
  """
  @spec claim_next_agent_key_job(String.t()) :: {ProvisionJob.t(), Barkpark.t()} | nil
  def claim_next_agent_key_job(claim_token) when is_binary(claim_token),
    do: claim_next_job(claim_token, "push_agent_key")

  @doc """
  isu-w5: atomically claim the next claimable ENABLE_APPLY job — the retro-arm
  worker's pull. Same machinery as `claim_next_job/2`, filtered to
  `kind: "enable_apply"` so no other drain grabs it.
  """
  @spec claim_next_enable_apply_job(String.t()) :: {ProvisionJob.t(), Barkpark.t()} | nil
  def claim_next_enable_apply_job(claim_token) when is_binary(claim_token),
    do: claim_next_job(claim_token, "enable_apply")

  # Lock the oldest claimable row (pending, or claimed-but-stale); concurrent
  # claimers SKIP LOCKED past it. If a stale row has burned through its attempt
  # budget, fail it and recurse to the next claimable row (so an over-budget job
  # never blocks a younger pending one); otherwise (re)claim it, bumping attempts.
  defp claim_loop(claim_token, kind, now, stale_before, max_attempts) do
    locked =
      from(j in ProvisionJob,
        where:
          j.kind == ^kind and
            (j.status == "pending" or
               (j.status == "claimed" and j.claimed_at < ^stale_before)),
        order_by: [asc: j.inserted_at, asc: j.id],
        limit: 1,
        lock: "FOR UPDATE SKIP LOCKED"
      )

    case Repo.one(locked) do
      nil ->
        nil

      %ProvisionJob{status: "claimed", attempts: attempts} = job when attempts >= max_attempts ->
        # A stale claim that already exhausted its attempt budget: fail it (don't
        # hand it out again) and keep looking for another claimable job.
        {:ok, _failed} =
          job
          |> ProvisionJob.changeset(%{
            status: "failed",
            error: "exceeded max #{kind} attempts (#{max_attempts})"
          })
          |> Repo.update()

        claim_loop(claim_token, kind, now, stale_before, max_attempts)

      %ProvisionJob{} = job ->
        barkpark = Repo.get(Barkpark, job.barkpark_id)

        case ownership_drift(job, barkpark) do
          nil ->
            {:ok, claimed} =
              job
              |> ProvisionJob.changeset(%{
                status: "claimed",
                claim_token: claim_token,
                claimed_at: now,
                attempts: job.attempts + 1
              })
              |> Repo.update()

            {claimed, barkpark}

          reason ->
            discard_for_ownership!(job, reason)
            claim_loop(claim_token, kind, now, stale_before, max_attempts)
        end
    end
  end

  # task-0cf611238d4ad597 CQ7c (owner ruling #36). These kinds SSH to the
  # barkpark's `host` as root: push an agent key, add a Caddy vhost for a custom
  # domain, flip self-update on. Registration refuses a host another team holds,
  # but only at registration. So the claim re-checks, at the moment the worker
  # would act, that the row still belongs to the team it was enqueued for, that
  # its host has not moved, and that no OTHER team's barkpark now records the
  # same host. A job that fails any of these is failed with the reason and never
  # reaches the worker.
  @ownership_checked_kinds ~w(push_agent_key attach_domain enable_apply)

  @doc "The job kinds whose claim re-checks host ownership (CQ7c)."
  @spec ownership_checked_kinds() :: [String.t()]
  def ownership_checked_kinds, do: @ownership_checked_kinds

  # The team + host to record on a job of a checked kind at enqueue. Read from
  # the row as it is NOW, not from a struct the caller may have held for a while.
  defp ownership_snapshot(bp_id) do
    case Repo.get(Barkpark, bp_id) do
      %Barkpark{team_id: tid, host: host} -> %{enqueued_team_id: tid, enqueued_host: host}
      nil -> %{}
    end
  end

  # nil when the job may run; otherwise the reason it may not. A missing row, or
  # a row that lost its host, is left to the existing paths: each claim route
  # already fails a host-less job with its own "no host" reason. A NULL snapshot
  # (a job enqueued before the columns existed) skips the two equality checks.
  defp ownership_drift(%ProvisionJob{kind: kind} = job, %Barkpark{} = bp)
       when kind in @ownership_checked_kinds do
    cond do
      not is_nil(job.enqueued_team_id) and job.enqueued_team_id != bp.team_id ->
        "the barkpark moved to another team after the job was enqueued"

      not is_nil(job.enqueued_host) and not is_nil(bp.host) and job.enqueued_host != bp.host ->
        "the barkpark's host changed after the job was enqueued"

      host_held_by_other_team?(bp.host, bp.team_id) ->
        "the host is recorded on another team's barkpark"

      true ->
        nil
    end
  end

  defp ownership_drift(_job, _barkpark), do: nil

  defp discard_for_ownership!(%ProvisionJob{} = job, reason) do
    {:ok, _failed} =
      job
      |> ProvisionJob.changeset(%{
        status: "failed",
        error:
          "ownership re-check refused the job: " <> reason <> ". Nothing was run on the host."
      })
      |> Repo.update()

    # A key push carries its key in memory, keyed by the job id. The job will
    # never be claimed, so drop the key now instead of waiting for its TTL.
    if job.kind == "push_agent_key", do: _ = BarkparkCloud.Registry.AgentKeyStash.take(job.id)

    Logger.warning(
      "[registry] discarded #{job.kind} job #{job.id} for barkpark #{job.barkpark_id}: " <>
        reason
    )
  end

  # claim-fence (bp-c55): read a provision job FOR UPDATE so the guard + write in
  # succeed_job / fail_job / release_job / succeed_deprovision_job run under a row
  # lock, exactly like do_transition_deployment_fenced. A swept-and-re-claimed
  # job's stale worker then serializes behind (and is fenced out by) the live one.
  defp lock_provision_job(id) do
    from(j in ProvisionJob, where: j.id == ^id, lock: "FOR UPDATE") |> Repo.one()
  end

  # claim-fence (bp-c55): when the worker supplied the claim_token it is holding,
  # a transition whose token no longer matches the row's is a stale ghost — the
  # job was swept and re-claimed by another worker, so this caller must be fenced
  # out. A nil/blank token (today's deployed Go fleet, which doesn't echo it yet)
  # skips the check: the status-only behavior is unchanged — the Stage 1 compat
  # window. Only after Stage 2 (the Go worker echoes the token) does the server
  # effectively require it.
  defp stale_claim?(%ProvisionJob{claim_token: row_token}, supplied)
       when is_binary(supplied) and supplied != "",
       do: row_token != supplied

  defp stale_claim?(_job, _supplied), do: false

  @doc """
  Mark provision job `id` succeeded with the provisioned host `ip`, and flip the
  owning Barkpark to live: `health_status: "up"`, `host: ip`, and
  `agent_status: "offline"` (the on-box agent hasn't phoned home yet — that's a
  separate signal the agent report later flips to online).

  IDEMPOTENT + status-guarded, keyed on the job's current status:

    * `"claimed"` (the normal path) — flip the job to `"succeeded"` AND upsert the
      barkpark to up, atomically (see the transaction below).
    * `"succeeded"` (a RETRIED/duplicate succeed) — return `{:ok, job}` WITHOUT
      re-running the barkpark health/host upsert or any other side-effect. This is
      what self-heals a LOST-RESPONSE split-brain: the box was already committed
      live, the worker's HTTP response was dropped, the worker re-POSTs, and this
      re-POST returns 200 so the worker KEEPS the box (no double work, no teardown
      of a box the control plane already holds live).
    * any other TERMINAL state (`"failed"` — from the attempt cap or an explicit
      fail) — return `{:error, :conflict}` (→ 409). "failed" is genuinely terminal:
      we do NOT flip it to "succeeded" and do NOT touch the barkpark. The Go worker
      treats the 4xx as "the control plane gave up on this job — tear down the
      orphan box", which is correct.

  Returns `{:ok, %ProvisionJob{}}`, `{:error, :not_found}` when no job has that id,
  or `{:error, :conflict}` for a succeed against a terminal non-succeeded job.

  `opts` may carry `:admin_token` — the per-instance admin bearer the worker
  minted on the box (instance-admin-token). When present (a non-empty binary) it
  is encrypted at rest (`Vault.encrypt/1`) and persisted on the barkpark row in
  the SAME transaction as the host/health flip, so the owner can later retrieve
  it from the product instead of SSHing in. Absent/blank → the ip-only path is
  unchanged (back-compat; the column stays nil).

  `opts` may also carry `:bootstrap` (dwb-4) — the content-bootstrap outputs map
  the worker reported (`%{"workspace" => …, "project" => …, "dataset" => …,
  "read_token" => …, "env" => %{…}}`). The plain slugs land as columns; the read
  token and the env map (which contains the read token) are Vault-encrypted in
  the SAME transaction. Absent → the columns stay nil.

  `opts` may also carry `:token_id` (task-5866ec745efcd7f7) — the OPAQUE id of
  the ledger token a provision_support worker minted on the parent main. It
  persists as `fleet_token_id` on the SUPPORT row (mirroring how the CLI
  register path sets it via `register_support_barkpark/2`) so `bp cloud support
  remove` can later revoke the token — the CP row is the sole durable token-id
  holder (PDF-D68). Persisted ONLY when the owning row is `fleet_role:
  "support"`; on any other row the value is ignored (a main never carries a
  token id). Absent → the column stays nil (older workers, back-compat).
  """
  # The job kinds the Go worker reports through
  # POST /v1/internal/provision-jobs/:id/succeed (task-83e74d3465d7b12d).
  @provision_succeed_kinds ~w(provision resurrect provision_support)

  @spec succeed_job(binary(), String.t(), keyword()) ::
          {:ok, ProvisionJob.t()}
          | {:error, :not_found | :conflict | :stale_claim | Ecto.Changeset.t()}
  def succeed_job(id, ip, opts \\ []) when is_binary(id) and is_binary(ip) and is_list(opts) do
    admin_token = Keyword.get(opts, :admin_token)
    bootstrap = Keyword.get(opts, :bootstrap)
    token_id = Keyword.get(opts, :token_id)
    claim_token = Keyword.get(opts, :claim_token)

    case uuid_or_nil(id) do
      nil ->
        {:error, :not_found}

      _uuid ->
        # claim-fence (bp-c55): the read + guard + write run in ONE transaction
        # with a FOR UPDATE row lock (mirrors do_transition_deployment_fenced) so
        # a swept-and-re-claimed job's stale worker can't flip the row under the
        # live claimant. The idempotent/terminal short-circuits run BEFORE the
        # token check — an already-succeeded job re-POSTed by its own (now-stale)
        # worker must still get its 200.
        result =
          Repo.transaction(fn ->
            case lock_provision_job(id) do
              nil ->
                Repo.rollback(:not_found)

              # task-83e74d3465d7b12d: only a job this route exists for may run
              # the barkpark upsert below. attach_domain, enable_apply,
              # push_agent_key and deprovision each have their own succeed route.
              # A mis-routed one here used to reset the LIVE row to health
              # "unknown" / agent "offline" with host = the posted ip (and a
              # deprovision job read "succeeded" while its box lived on).
              %ProvisionJob{kind: kind} when kind not in @provision_succeed_kinds ->
                Repo.rollback(:conflict)

              # IDEMPOTENT: an already-succeeded job. Return it unchanged — NO
              # re-upsert of the barkpark, no error. A dropped response + worker
              # re-POST lands here and gets a 200, so the worker keeps the box.
              %ProvisionJob{status: "succeeded"} = job ->
                job

              # STATUS GUARD: a job in a terminal NON-succeeded state ("failed").
              # Terminal is terminal — don't resurrect it, don't touch the barkpark.
              %ProvisionJob{status: "failed"} ->
                Repo.rollback(:conflict)

              %ProvisionJob{} = job ->
                if stale_claim?(job, claim_token) do
                  Repo.rollback(:stale_claim)
                else
                  # ONE transaction: the job-status flip AND the barkpark
                  # health/host upsert commit or roll back together. Before this,
                  # the flip ran first and the health upsert's result was DISCARDED
                  # — so a failing upsert (e.g. the global :url unique index, or a
                  # validation) left the job "succeeded" but the barkpark still
                  # provisioning/host=nil: a silent split-brain where the customer
                  # is billed for a box the dashboard never shows. Now either both
                  # land or neither does, and the upsert failure surfaces (logged +
                  # the whole call returns {:error, changeset}).
                  with {:ok, job} <-
                         job
                         |> ProvisionJob.changeset(%{status: "succeeded", result_ip: ip})
                         |> Repo.update(),
                       {:ok, _barkpark} <-
                         upsert_succeeded_barkpark(job, ip, admin_token, bootstrap, token_id) do
                    job
                  else
                    {:error, reason} -> Repo.rollback(reason)
                  end
                end
            end
          end)

        case result do
          {:ok, job} ->
            {:ok, job}

          {:error, reason} when reason in [:not_found, :conflict, :stale_claim] ->
            {:error, reason}

          {:error, reason} ->
            Logger.error(
              "succeed_job: rolled back job #{id} — barkpark health upsert failed: " <>
                inspect(reason)
            )

            {:error, reason}
        end
    end
  end

  # The barkpark-side half of a successful provision, run INSIDE succeed_job's
  # transaction: land the provisioned `ip` on the owning barkpark. The health
  # value is "unknown", NOT "up": a successful provision means the machine was
  # created, not that anything answered — no agent report has arrived and
  # `last_seen_at` is still NULL. The row goes green on the first
  # `POST /v1/agent/report` (`record_agent_report/2`). A missing barkpark row
  # (the FK is on_delete: :delete_all, so this is the deleted-mid-provision edge)
  # is treated as a no-op success — there is nothing to flip and the job flip
  # should still stand.
  defp upsert_succeeded_barkpark(
         %ProvisionJob{barkpark_id: barkpark_id},
         ip,
         admin_token,
         bootstrap,
         token_id
       ) do
    case Repo.get(Barkpark, barkpark_id) do
      nil ->
        {:ok, nil}

      %Barkpark{} = barkpark ->
        %{health_status: "unknown", host: ip, agent_status: "offline"}
        |> maybe_put_admin_token(admin_token)
        |> maybe_put_bootstrap(bootstrap)
        |> maybe_put_fleet_token_id(barkpark, token_id)
        |> then(&upsert_health(barkpark, &1))
    end
  end

  # instance-admin-token: when the worker reported the minted admin token, encrypt
  # it (Vault — the same at-rest seam as the provider token) and fold it into the
  # provision-success write. A missing/blank token leaves the attrs untouched so
  # the ip-only succeed path is unchanged.
  defp maybe_put_admin_token(attrs, token) when is_binary(token) and token != "" do
    Map.put(attrs, :admin_token_encrypted, Vault.encrypt(token))
  end

  defp maybe_put_admin_token(attrs, _token), do: attrs

  # dwb-4: fold the worker-reported bootstrap outputs into the provision-success
  # write. Plain slugs land as columns; the read token — and the env map, which
  # CONTAINS the read token — are Vault-encrypted (the env map as one JSON blob).
  # A missing/blank/non-map payload leaves the attrs untouched (back-compat).
  defp maybe_put_bootstrap(attrs, %{} = boot) do
    attrs
    |> put_bootstrap_plain(:bootstrap_workspace, boot["workspace"])
    |> put_bootstrap_plain(:bootstrap_project, boot["project"])
    |> put_bootstrap_plain(:bootstrap_dataset, boot["dataset"])
    |> put_bootstrap_encrypted(:bootstrap_read_token_encrypted, boot["read_token"])
    |> put_bootstrap_env(boot["env"])
  end

  defp maybe_put_bootstrap(attrs, _), do: attrs

  defp put_bootstrap_plain(attrs, key, v) when is_binary(v) and v != "",
    do: Map.put(attrs, key, v)

  defp put_bootstrap_plain(attrs, _key, _v), do: attrs

  defp put_bootstrap_encrypted(attrs, key, v) when is_binary(v) and v != "",
    do: Map.put(attrs, key, Vault.encrypt(v))

  defp put_bootstrap_encrypted(attrs, _key, _v), do: attrs

  defp put_bootstrap_env(attrs, %{} = env) when map_size(env) > 0 do
    Map.put(attrs, :bootstrap_env_encrypted, Vault.encrypt(Jason.encode!(env)))
  end

  defp put_bootstrap_env(attrs, _), do: attrs

  # task-5866ec745efcd7f7: fold the provision_support worker's reported ledger
  # token id into the provision-success write — but ONLY onto a SUPPORT row
  # (mirroring register_support_barkpark/2's custody: a main never carries a
  # token id, and the value is an OPAQUE revocation handle, never a secret).
  # A missing/blank id, or a non-support row, leaves the attrs untouched so the
  # ip-only succeed path is unchanged (back-compat with pre-fix workers).
  defp maybe_put_fleet_token_id(attrs, %Barkpark{fleet_role: "support"}, token_id)
       when is_binary(token_id) and token_id != "" do
    Map.put(attrs, :fleet_token_id, token_id)
  end

  defp maybe_put_fleet_token_id(attrs, _barkpark, _token_id), do: attrs

  @doc """
  Mark provision job `id` failed with `error`. The owning Barkpark stays in its
  provisioning state (health_status unchanged) — a fail is terminal here (no
  retries/backoff, YAGNI), and a human (or a re-launch) is the recovery path.

  IDEMPOTENT + status-guarded, keyed on the job's current status:

    * `"failed"` (a RETRIED/duplicate fail) — return `{:ok, job}` unchanged (→ 200),
      no re-write. A dropped fail-response + worker re-POST self-heals here.
    * `"succeeded"` — return `{:error, :conflict}` (→ 409). Do NOT un-succeed a job
      whose box is already live: a straggler fail must never tear down a live box.
    * `"claimed"` / `"pending"` (the normal path) — flip to `"failed"`.

  Returns `{:ok, %ProvisionJob{}}`, `{:error, :not_found}`, or `{:error, :conflict}`
  for a fail against an already-succeeded job.
  """
  @spec fail_job(binary(), String.t(), keyword()) ::
          {:ok, ProvisionJob.t()}
          | {:error, :not_found | :conflict | :stale_claim | Ecto.Changeset.t()}
  def fail_job(id, error, opts \\ []) when is_binary(id) and is_list(opts) do
    claim_token = Keyword.get(opts, :claim_token)

    case uuid_or_nil(id) do
      nil ->
        {:error, :not_found}

      _uuid ->
        # claim-fence (bp-c55): FOR UPDATE read + guard + write in one transaction.
        # The idempotent/terminal short-circuits run BEFORE the token check.
        Repo.transaction(fn ->
          case lock_provision_job(id) do
            nil ->
              Repo.rollback(:not_found)

            # IDEMPOTENT: an already-failed job. Return it unchanged — no re-write,
            # so a retried/duplicate fail (lost response) self-heals to 200.
            %ProvisionJob{status: "failed"} = job ->
              job

            # STATUS GUARD: never un-succeed a live box. A straggler fail for a job
            # that already succeeded is a 409, and the barkpark is left up.
            %ProvisionJob{status: "succeeded"} ->
              Repo.rollback(:conflict)

            %ProvisionJob{} = job ->
              if stale_claim?(job, claim_token) do
                Repo.rollback(:stale_claim)
              else
                case job
                     |> ProvisionJob.changeset(%{status: "failed", error: error})
                     |> Repo.update() do
                  {:ok, updated} -> updated
                  {:error, cs} -> Repo.rollback(cs)
                end
              end
          end
        end)
    end
  end

  @doc """
  dwb-14: record one worker-reported step transition on a provision job's
  narration array. `step` ∈ create|secure|configure|content|verify|ready,
  `status` ∈ started|progress|done|failed; `detail` is an optional short string
  (a failure reason, a `verify` probe result like "verify.login: 401 in 182ms",
  or — for `progress` — the live human caption). The `at` timestamp is
  stamped HERE (server clock — the single source of truth for elapsed-time
  rendering), never trusted from the worker.

  Two shapes (dwb-19):

    * `started`/`done`/`failed` — APPEND a new entry (one entry per real
      transition). Append-only + CAPPED at `@max_step_entries` (oldest dropped)
      so a chatty/looping worker can't grow the row unbounded.
    * `progress` — the LIVE sub-caption. It does NOT append; it UPDATES the
      matching in-flight `started` entry's `detail` IN PLACE, so `steps` stays
      one entry per transition while the active step narrates the current
      sub-boundary. A `progress` for a step with no in-flight `started` entry
      (never started, or already done/failed → terminal) is a NO-OP `{:ok,
      job}` — refresh-safe telemetry, never a resurrection.

  Best-effort telemetry, NOT control flow: it records regardless of the job's
  current status (a late report after a job already succeeded/failed is still a
  truthful record). Returns `{:ok, job}`, `{:error, :not_found}` for an unknown
  id, or `{:error, :invalid_step}` for an unknown step/status pair. Never raises
  on a normal report.
  """
  @spec append_provision_step(binary(), term(), term(), term()) ::
          {:ok, ProvisionJob.t()} | {:error, :not_found | :invalid_step}
  def append_provision_step(id, step, status, detail \\ nil) when is_binary(id) do
    with {:ok, {step, status}} <- ProvisionJob.validate_step(step, status),
         %ProvisionJob{} = job <- uuid_or_nil(id) && Repo.get(ProvisionJob, id) do
      steps = job.steps || []

      new_steps =
        cond do
          # C8 (D53): the `verify` gate narrates ONE probe per `progress` report
          # (verify.api → verify.login → verify.studio), and each is a DISCRETE
          # fact worth keeping — not a single caption overwriting the last. Persist
          # them as their own `progress` entries so `provision_steps` carries one
          # row per probe and C3's `.bp-tl-probes` checklist populates (the /new +
          # instance-detail renderer already folds `progress` entries into probe
          # rows — no app.js change). Every OTHER step keeps the dwb-19 in-place
          # caption semantics byte-identical (progress UPDATES the in-flight
          # `started` entry, never grows the array).
          status == "progress" and step == "verify" ->
            append_verify_probe(steps, norm_step_detail(detail))

          status == "progress" ->
            update_inflight_detail(steps, step, norm_step_detail(detail))

          true ->
            entry = %{
              "step" => step,
              "status" => status,
              "detail" => norm_step_detail(detail),
              "at" => DateTime.to_iso8601(DateTime.utc_now())
            }

            cap_steps(steps ++ [entry])
        end

      job
      |> ProvisionJob.changeset(%{steps: new_steps})
      |> Repo.update()
    else
      :error -> {:error, :invalid_step}
      nil -> {:error, :not_found}
      false -> {:error, :not_found}
      {:error, _} = err -> err
    end
  end

  # C8 (D53): a `verify` probe report persists as its OWN `progress` entry
  # (step "verify", status "progress", the probe caption as `detail`, server
  # stamp) so each probe is a durable row the timeline renderer turns into a
  # checklist item. A blank/nil probe caption is dropped (no empty rows). Capped
  # like every other append so a chatty gate can't grow the array unbounded.
  defp append_verify_probe(steps, nil), do: steps

  defp append_verify_probe(steps, detail) do
    entry = %{
      "step" => "verify",
      "status" => "progress",
      "detail" => detail,
      "at" => DateTime.to_iso8601(DateTime.utc_now())
    }

    cap_steps(steps ++ [entry])
  end

  # dwb-19: a `progress` caption updates the LATEST in-flight `started` entry for
  # `step`, in place — never a new array entry. If that step's latest entry is
  # not `started` (already done/failed, or the step never started) the caption is
  # dropped (return the array unchanged) so a stray/late progress can't grow the
  # array or resurrect a finished step. Walks from the end so the most recent
  # `started` for the step wins.
  defp update_inflight_detail(steps, _step, nil), do: steps

  defp update_inflight_detail(steps, step, detail) do
    last =
      steps
      |> Enum.with_index()
      |> Enum.filter(fn {e, _i} -> Map.get(e, "step") == step end)
      |> List.last()

    case last do
      {%{"status" => "started"} = entry, i} ->
        List.replace_at(steps, i, Map.put(entry, "detail", detail))

      _ ->
        steps
    end
  end

  # A step detail is a non-empty binary or nil — blank/non-binary collapses to nil
  # so the narration array never carries "" or garbage.
  defp norm_step_detail(detail) when is_binary(detail) do
    if String.trim(detail) == "", do: nil, else: detail
  end

  defp norm_step_detail(_), do: nil

  @doc """
  dwb-16: APPEND one worker-reported LIVE console line to a provision job. Like
  `append_provision_step/4` this is best-effort telemetry — it records what the
  worker narrated regardless of the job's current status (a late line after a job
  succeeded/failed is still a truthful record), and NEVER raises on a normal
  report. The array is APPEND-ONLY and CAPPED at `@max_console_lines` (oldest
  dropped) so a chatty/looping worker can't grow the row unbounded. Each element
  is `%{"line" => line, "at" => iso8601}`.

  BOTH BOUNDS DISCLOSE THEMSELVES rather than discarding silently, because a
  console that hides what it dropped reads as a complete log when it is a tail:

    * an oversized line is TRUNCATED to `@max_console_line_chars` (never
      rejected) and its entry carries `"truncated_from" => <original length>`;
    * past the line cap, the oldest SURVIVING entry carries
      `"dropped_before" => <cumulative count>`.

  Returns `{:ok, job}` with the appended array, `{:error, :not_found}` for an
  unknown id, or `{:error, :invalid}` for a missing/blank line (the router 422s
  it rather than persisting garbage). Length is NOT a rejection reason: the
  builder latches its console channel off after three non-2xx replies, so 422ing
  a long line would silence the rest of the build's narration too.
  """
  @spec append_provision_console(binary(), term()) ::
          {:ok, ProvisionJob.t()} | {:error, :not_found | :invalid}
  def append_provision_console(id, raw_line) when is_binary(id) do
    with {:ok, line} <- validate_console_line(raw_line),
         %ProvisionJob{} = job <- uuid_or_nil(id) && Repo.get(ProvisionJob, id) do
      entry =
        %{"line" => line, "at" => DateTime.to_iso8601(DateTime.utc_now())}
        |> Map.merge(console_line_meta(raw_line))

      console = cap_console((job.console || []) ++ [entry])

      job
      |> ProvisionJob.changeset(%{console: console})
      |> Repo.update()
    else
      :error -> {:error, :invalid}
      nil -> {:error, :not_found}
      false -> {:error, :not_found}
      {:error, _} = err -> err
    end
  end

  # A console line must be a non-blank binary; it is trimmed of a trailing newline
  # and hard-capped at @max_console_line_chars so one pathological line can't
  # bloat the row. Anything else (nil, a number, a map) is rejected → 422.
  #
  # ARITY IS LOAD-BEARING: `set_deployment_detail/2` is a THIRD consumer whose
  # `detail` is a bare string column with nowhere to carry a marker, so the
  # {:ok, binary} return shape stays exactly as it was. The chop DISCLOSURE
  # rides alongside, in `console_line_meta/1` below, and only the two callers
  # that write a console *entry map* merge it in.
  defp validate_console_line(line) when is_binary(line) do
    trimmed = String.trim_trailing(line)

    cond do
      trimmed == "" ->
        :error

      String.length(trimmed) > @max_console_line_chars ->
        {:ok, String.slice(trimmed, 0, @max_console_line_chars)}

      true ->
        {:ok, trimmed}
    end
  end

  defp validate_console_line(_), do: :error

  # The chop, disclosed. Returns the EXTRA console-entry keys that describe what
  # `validate_console_line/1` just discarded — `%{"truncated_from" => original}`
  # when the line was actually chopped, and an EMPTY map otherwise, so an
  # untouched line (including one of exactly @max_console_line_chars) carries no
  # marker at all. Both console columns are schemaless {:array, :map} jsonb and
  # both serializer folds (`scrub_entry/2`, `caption_entry/3`) Map.put back only
  # the keys they fetched, so an extra key reaches the browser with no migration
  # and no serializer change.
  defp console_line_meta(line) when is_binary(line) do
    length = line |> String.trim_trailing() |> String.length()

    if length > @max_console_line_chars, do: %{"truncated_from" => length}, else: %{}
  end

  defp console_line_meta(_), do: %{}

  @doc """
  dwb-18: THE canonical console cap — keep only the last `@max_console_lines`
  entries (oldest dropped), the append-only bound on the row size, and DISCLOSE
  the drop: the oldest SURVIVING entry carries `"dropped_before" => <cumulative
  count>`, so a reader can tell a complete narration from the tail of one. The
  count is cumulative because the entry being dropped is itself the previous
  oldest survivor and carries the running total; below the cap nothing is
  dropped and no key is written (an absent key reads as 0).

  PUBLIC because it has a caller outside this module.
  `BarkparkCloud.Sites.Deploy.record_stage/2` writes `console` directly inside
  the same fenced CAS as the stage transition — it cannot route through
  `append_deployment_console/2` without splitting that atomicity — and until
  dwb-18 it was the ONE console writer whose bound held by ARITHMETIC (six
  stages x three statuses = eighteen entries against a cap of 300) rather than
  by enforcement. Arithmetic is not a bound: nothing noticed the cap being
  lowered, and appending onto a console another path had already capped silently
  overflowed it and lost the `dropped_before` disclosure — a console that had
  dropped its head became indistinguishable from a complete one. Re-deriving the
  ring at the call site would have bought the bound with a silent `Enum.take/2`,
  committing that very defect, so the one canonical implementation is promoted
  instead of copied.
  """
  @spec cap_console([map()]) :: [map()]
  def cap_console(entries) when is_list(entries) do
    case length(entries) - @max_console_lines do
      drop when drop > 0 ->
        entries
        |> Enum.drop(drop)
        |> disclose_drop(dropped_before(entries) + drop)

      _ ->
        entries
    end
  end

  defp disclose_drop([%{} = oldest | rest], count),
    do: [Map.put(oldest, "dropped_before", count) | rest]

  defp disclose_drop(entries, _count), do: entries

  # The cumulative drop count already recorded on the oldest entry (0 on a
  # console that has never been capped, and on a non-map/absent head).
  defp dropped_before([%{"dropped_before" => count} | _]) when is_integer(count), do: count
  defp dropped_before(_), do: 0

  # dwb-18: the CONTROL PLANE'S OWN console entry for a builder transition it
  # performs — the deploy-side twin of `append_provision_step/4`'s narration,
  # written in the SAME changeset as the transition it describes.
  #
  # WHY THIS EXISTS. `console` only ever filled from the OUTSIDE: the builder
  # POSTs lines via `append_deployment_console/2`. So a container deploy that
  # was minted by a GitHub push and then claimed by a builder narrated NOTHING
  # until the builder's first line landed — the row moved `queued -> building`
  # with an empty console, and the dashboard's build console (`deployConsoleHtml`,
  # fed from `deployment_json/1`'s `console` key) rendered an empty panel beside
  # a spinning pill. The moment a build STARTS, and which worker started it, was
  # the one transition nothing recorded.
  #
  # BEST-EFFORT AND NON-RAISING BY CONSTRUCTION: a claim must never fail because
  # its narration could not be composed. An unusable line degrades to the console
  # the row already had, so the claim proceeds with exactly the pre-dwb-18 array.
  #
  # BOUNDED AND ORDERED like every other console writer: the line is chopped at
  # `@max_console_line_chars` with a `truncated_from` disclosure, the array is
  # `cap_console/1`-capped at `@max_console_lines` with a `dropped_before`
  # disclosure, and the timestamp is the SERVER clock (never a worker's).
  # `"source" => "control-plane"` marks the entry as authored HERE rather than
  # relayed from a build, which is the distinction a reader needs to tell the
  # narration of the pipeline from the output of the build.
  defp narrate_transition(%Deployment{} = deployment, line) when is_binary(line) do
    existing = deployment.console || []

    case validate_console_line(line) do
      {:ok, text} ->
        entry =
          %{
            "line" => text,
            "at" => DateTime.to_iso8601(DateTime.utc_now()),
            "source" => "control-plane"
          }
          |> Map.merge(console_line_meta(line))

        cap_console(existing ++ [entry])

      :error ->
        existing
    end
  end

  # The one place the builder-claim narration's wording is composed, so both
  # container claim paths (fleet-wide and box-scoped) cannot drift apart.
  defp builder_claim_line(worker_id), do: "BUILD — claimed by builder #{worker_id}"

  # Keep only the last @max_step_entries entries (oldest dropped) — the append-only
  # cap that bounds the step-transition array.
  defp cap_steps(entries) when is_list(entries) do
    case length(entries) - @max_step_entries do
      drop when drop > 0 -> Enum.drop(entries, drop)
      _ -> entries
    end
  end

  @doc """
  dwb-15: RELEASE a claimed provision job back to `pending` for graceful worker
  shutdown, WITHOUT consuming an attempt. The worker calls this on SIGTERM (at a
  safe boundary) so the next worker re-claims in seconds instead of waiting the
  full stale-claim reaper threshold (>12 min).

  Status-guarded + idempotent, keyed on the job's current status:

    * `"claimed"` — flip to `"pending"`, clear `claim_token` + `claimed_at`, and
      DECREMENT `attempts` by one (floored at 0) so the claim that is being undone
      does not burn an attempt: the graceful release + re-claim is attempt-neutral.
    * `"pending"` — already released (a duplicate/retried release). `{:ok, job}`
      no-op — no attempt change, so a double release can't drive attempts negative.
    * `"succeeded"` / `"failed"` — terminal. `{:error, :conflict}` (→ 409): never
      resurrect a live box or a decided failure into pending.

  Returns `{:ok, job}`, `{:error, :not_found}`, or `{:error, :conflict}`.
  """
  @spec release_job(binary(), keyword()) ::
          {:ok, ProvisionJob.t()} | {:error, :not_found | :conflict | :stale_claim}
  def release_job(id, opts \\ []) when is_binary(id) and is_list(opts) do
    claim_token = Keyword.get(opts, :claim_token)

    case uuid_or_nil(id) do
      nil ->
        {:error, :not_found}

      _uuid ->
        # claim-fence (bp-c55): FOR UPDATE read + guard + write in one transaction.
        # The idempotent "pending" short-circuit runs BEFORE the token check.
        Repo.transaction(fn ->
          case lock_provision_job(id) do
            nil ->
              Repo.rollback(:not_found)

            %ProvisionJob{status: "pending"} = job ->
              job

            %ProvisionJob{status: "claimed"} = job ->
              if stale_claim?(job, claim_token) do
                Repo.rollback(:stale_claim)
              else
                case job
                     |> ProvisionJob.changeset(%{
                       status: "pending",
                       claim_token: nil,
                       claimed_at: nil,
                       attempts: max(0, job.attempts - 1)
                     })
                     |> Repo.update() do
                  {:ok, updated} -> updated
                  {:error, cs} -> Repo.rollback(cs)
                end
              end

            %ProvisionJob{} ->
              Repo.rollback(:conflict)
          end
        end)
    end
  end

  @doc """
  oban-substrate: proactively recover provision jobs wedged in `claimed` past the
  staleness threshold, instead of waiting for the next `claim_next_job/1` to do it
  lazily. This is what `BarkparkCloud.Workers.StaleProvisionJobReaper` calls every
  minute so a crashed worker's job is recovered on a fixed cadence rather than
  only when the next claim happens to arrive.

  Outcomes are IDENTICAL to the lazy path (`claim_loop/5`), reusing the same
  `stale_after_seconds/1` per-kind threshold and `max_provision_attempts/0`
  budget so the two can never diverge — it sweeps EVERY kind, but each row is
  measured against ITS kind's threshold (`provision_support` gets the 35-minute
  support budget, task-314de6aa36248bea; everything else the generic threshold):

    * a stale `claimed` job still UNDER its attempt budget is flipped back to
      `pending` (claim_token / claimed_at cleared) so a fresh worker re-claims it.
      `attempts` is NOT bumped here — the re-claim bumps it, keeping the budget
      counted per claim exactly as the lazy path does.
    * a stale `claimed` job AT/OVER the budget is `failed`
      ("exceeded max <kind> attempts (<n>)") — terminal, so a permanently-failing
      job stops looping.

  Each row is moved with a status-guarded `update_all` (CAS on
  `id AND status == "claimed"`), so a race with the lazy path simply no-ops on the
  row the other path already moved (the guard matches zero rows). Returns
  `%{reaped: n, failed: m}`; an empty sweep returns `%{reaped: 0, failed: 0}` and
  never raises.

  `pending` HAS NO AGE-BASED TIMEOUT, BY DECISION (ccpca-bl-pending-provision-no-
  timeout, 2026-09-29). This sweep reads `claimed` rows only, so a `pending` job
  whose kind has no running worker waits for one indefinitely. That is chosen,
  not missed:

    * A pending job with no claimant means the provisioner is DOWN. That is an
      infrastructure outage, and the job keeps a live claim path: the moment a
      worker returns it is claimed and runs. A timeout would turn every job queued
      during an outage into a terminal `failed` the owner must re-create by hand,
      i.e. it converts a recoverable delay into user-visible failures in bulk.
    * The sweep covers EVERY kind. A timed-out `deprovision` would leave a billed
      server running with nothing left to tear it down, which is strictly worse
      than a teardown that runs late.
    * The claimed-state edges above already bound every job a worker actually
      touched (`max_provision_attempts/0`), so "pending forever" is reachable only
      while no worker of that kind exists at all.

  Revisit if the provisioner gains a legitimately-absent kind (a kind with no
  worker by design): that kind would need its own terminal edge, scoped to it.
  The pin: `stale_provision_job_reaper_test.exs` "a pending job days old is NOT
  failed or touched by the sweep".
  """
  @spec reap_stale_provision_jobs() :: %{reaped: non_neg_integer(), failed: non_neg_integer()}
  def reap_stale_provision_jobs do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)
    # Per-kind staleness (task-314de6aa36248bea): a healthy provision_support
    # chain runs to the Go worker's 30-minute budget — measuring it against the
    # generic ~12-minute threshold re-pended it mid-flight (double-claim, two
    # billed boxes). Same thresholds as stale_after_seconds/1.
    stale_before = DateTime.add(now, -stale_after_seconds(), :second)
    support_stale_before = DateTime.add(now, -support_stale_after_seconds(), :second)
    max_attempts = max_provision_attempts()

    stale =
      from(j in ProvisionJob,
        where:
          j.status == "claimed" and
            ((j.kind == "provision_support" and j.claimed_at < ^support_stale_before) or
               (j.kind != "provision_support" and j.claimed_at < ^stale_before))
      )
      |> Repo.all()

    Enum.reduce(stale, %{reaped: 0, failed: 0}, fn job, acc ->
      if job.attempts >= max_attempts do
        # Over budget: fail it (don't re-hand-it-out). Guard on status == "claimed"
        # so a concurrent lazy reclaim/fail makes this a no-op (rows == 0).
        {rows, _} =
          from(j in ProvisionJob, where: j.id == ^job.id and j.status == "claimed")
          |> Repo.update_all(
            set: [
              status: "failed",
              error: "exceeded max #{job.kind} attempts (#{max_attempts})",
              updated_at: now
            ]
          )

        %{acc | failed: acc.failed + min(rows, 1)}
      else
        # Under budget: re-pend so a fresh claim_next_job picks it up (and bumps
        # attempts then). Same status guard against a racing lazy reclaim.
        {rows, _} =
          from(j in ProvisionJob, where: j.id == ^job.id and j.status == "claimed")
          |> Repo.update_all(
            set: [status: "pending", claim_token: nil, claimed_at: nil, updated_at: now]
          )

        %{acc | reaped: acc.reaped + min(rows, 1)}
      end
    end)
  end

  @doc """
  Mark deprovision job `id` succeeded — the box + DNS are gone — by DELETING the
  owning Barkpark row (cascade removes its sites + provision jobs, incl. this one).
  IDEMPOTENT: {:ok, :deleted} normal; {:ok, :already_gone} if the job/barkpark are
  already gone (retried succeed); {:error, :conflict} if the job is terminally
  "failed".

  AUDITED (cch-w57). The delete stamps one `barkpark.deleted` audit event in the
  SAME transaction, so the removal of a box that actually RAN is recorded on the
  team's trail exactly like the router's non-live `DELETE /v1/barkparks/:id` arm
  records the removal of one that never did. A refused audit insert rolls the
  delete back. Only the `:deleted` outcome writes: `:already_gone` deleted
  nothing, and a `:conflict` / `:stale_claim` never reached the row.

  REVOKES FIRST (ssw8, this row). THE ARM THAT MATTERS: this is the path that
  tears down a LIVE box, and a live box is where sites exist. It calls
  `Repo.delete(bp)` DIRECTLY — it does not route through `delete_barkpark/1` —
  so a revoke installed only there would miss it entirely. Every site's
  public-read content token is revoked on the box BEFORE this function opens its
  transaction, and the per-site outcomes ride the `barkpark.deleted` audit event
  as `metadata["read_tokens"]` so a credential that could not be confirmed dead
  is NAMED on the team's durable trail, not merely logged.

  OUTSIDE THE TRANSACTION, DELIBERATELY. The revoke is an HTTP round-trip PER
  SITE and the transaction below opens with a `FOR UPDATE` lock on the provision
  job (`lock_provision_job/1`). Revoking inline would hold that row lock across
  every one of those round-trips — including against a box that is down and only
  answers on the client timeout. So the preflight re-reads the job UNLOCKED and
  applies the same three refusals the locked body applies (missing job, terminal
  `"failed"`, stale claim) before it calls a box at all: a call that is going to
  be refused revokes nothing. The residual race is stated and accepted — between
  the unlocked read and the lock, another worker could flip the job, in which
  case a credential is revoked for an instance this call then declines to delete.
  That costs a live site its public-read token (re-mintable) instead of holding a
  lock across the network, and it can only happen in the window where two workers
  are already fighting over one deprovision.
  """
  @spec succeed_deprovision_job(binary(), keyword()) ::
          {:ok, :deleted | :already_gone}
          | {:error, :conflict | :stale_claim | Ecto.Changeset.t()}
  def succeed_deprovision_job(id, opts \\ []) when is_binary(id) and is_list(opts) do
    claim_token = Keyword.get(opts, :claim_token)

    case uuid_or_nil(id) do
      nil ->
        {:ok, :already_gone}

      _uuid ->
        # ssw8: the box calls happen HERE — before the transaction, so no
        # `FOR UPDATE` lock is held across an HTTP round-trip. See the moduledoc
        # above for the ordering law and the accepted residual race.
        read_tokens = preflight_revoke_site_read_tokens(id, claim_token)

        # claim-fence (bp-c55): FOR UPDATE read + guard + delete in one transaction.
        # The terminal "failed" short-circuit runs BEFORE the token check.
        Repo.transaction(fn ->
          case lock_provision_job(id) do
            nil ->
              :already_gone

            %ProvisionJob{status: "failed"} ->
              Repo.rollback(:conflict)

            # task-3524d976820cde9f: only a DEPROVISION job may delete the row.
            # Before this fence any claimed provision / attach_domain /
            # enable_apply job id posted here deleted the barkpark and its sites,
            # leaving the real box billed with no row pointing at it.
            %ProvisionJob{kind: kind} when kind != "deprovision" ->
              Repo.rollback(:conflict)

            %ProvisionJob{barkpark_id: bp_id} = job ->
              if stale_claim?(job, claim_token) do
                Repo.rollback(:stale_claim)
              else
                case Repo.get(Barkpark, bp_id) do
                  nil ->
                    :already_gone

                  %Barkpark{} = bp ->
                    # Read the cascade's victims BEFORE the delete — after it,
                    # `sites` is gone and the trail could no longer name what
                    # the removal took with it.
                    site_slugs = cascaded_site_slugs(bp.id)

                    case Repo.delete(bp) do
                      {:ok, _} ->
                        case record_deprovision_audit(bp, site_slugs, read_tokens) do
                          {:ok, _event} -> :deleted
                          {:error, cs} -> Repo.rollback(cs)
                        end

                      {:error, cs} ->
                        Repo.rollback(cs)
                    end
                end
              end
          end
        end)
    end
  end

  # The "nothing was revoked, and nothing needed to be" report — the shape
  # `revoke_barkpark_site_read_tokens/1` returns, for the paths that never call a
  # box. An EMPTY report and an ALL-`:ok` report are different facts, and the
  # audit stamp downstream shows which one it got.
  @empty_site_read_token_report %{ok: [], noop: [], error: []}

  # ssw8 — the UNLOCKED preflight that revokes every site read token before the
  # transaction opens. It mirrors the locked body's three refusals so a call that
  # is about to be fenced out (`:conflict` / `:stale_claim`) or that has nothing
  # to delete never touches a box. Returns the same report shape
  # `revoke_barkpark_site_read_tokens/1` returns, so the audit stamp downstream
  # takes one argument either way.
  defp preflight_revoke_site_read_tokens(id, claim_token) do
    with %ProvisionJob{kind: "deprovision"} = job <- Repo.get(ProvisionJob, id),
         false <- job.status == "failed",
         false <- stale_claim?(job, claim_token),
         %Barkpark{} = bp <- Repo.get(Barkpark, job.barkpark_id) do
      revoke_barkpark_site_read_tokens(bp)
    else
      _ -> @empty_site_read_token_report
    end
  end

  defp cascaded_site_slugs(barkpark_id) do
    from(s in Site, where: s.barkpark_id == ^barkpark_id, select: s.slug, order_by: s.slug)
    |> Repo.all()
  end

  # cch-w57: the LIVE teardown's audit row. It is inserted INSIDE
  # `succeed_deprovision_job/2`'s transaction, immediately after the row delete,
  # so the fact and the act commit together or neither does — the same
  # atomic-with-mutation discipline `Accounts.audit/3` gives the router's
  # NON-live DELETE arm. Before this, the only lane a box that actually RAN
  # could take deleted the row silently, and the console's append-only audit
  # list showed the removal of every box that never ran and none that did.
  #
  # `actor_user_id` is nil ON PURPOSE, not by omission: the deletion is
  # performed by the deprovision WORKER, minutes to hours after the admin who
  # pressed Remove, and `provision_jobs` carries no actor column to relay them
  # through. A nil actor is the audit register's declared shape for a
  # system-driven fact (see `Accounts.AuditEvent`'s moduledoc). Attributing the
  # requester needs a column and a migration — a separate row.
  #
  # A rollback here is not theoretical politeness: a refused audit insert MUST
  # refuse the delete, or the register is back to recording fewer removals than
  # happened.
  defp record_deprovision_audit(%Barkpark{} = bp, site_slugs, read_tokens) do
    BarkparkCloud.Accounts.record_audit(%{
      team_id: bp.team_id,
      actor_user_id: nil,
      action: "barkpark.deleted",
      target_type: "barkpark",
      target_id: bp.id,
      metadata: %{
        "name" => bp.name,
        "host" => bp.host,
        "via" => "deprovision",
        "sites" => site_slugs,
        # ssw8: what happened to each site's public-read credential on the way
        # out. An `"error"` entry is a credential we could NOT confirm dead —
        # named here because after this transaction nothing else in this database
        # can name it. `mix barkpark_cloud.site_read_tokens` is the sweep.
        "read_tokens" => %{
          "ok" => read_tokens.ok,
          "noop" => read_tokens.noop,
          "error" => read_tokens.error
        }
      }
    })
  end

  @doc """
  Mark attach-domain job `id` succeeded — the DNS record + box wiring for the
  custom host landed. The `custom_host` was already persisted on the barkpark by
  `set_custom_host/2` at enqueue time, so success just flips the JOB row
  (stamping `result_ip` when the worker echoed the box ip it configured — nil
  keeps it unset). Same idempotency + fencing contract as `succeed_job/3`:

    * `"succeeded"` (a RETRIED/duplicate succeed) — `{:ok, job}` unchanged (→ 200).
    * `"failed"` (terminal) — `{:error, :conflict}` (→ 409), never resurrected.
    * mismatched `claim_token` — `{:error, :stale_claim}` (claim-fence, bp-c55).
  """
  @spec succeed_attach_domain_job(binary(), String.t() | nil, keyword()) ::
          {:ok, ProvisionJob.t()}
          | {:error, :not_found | :conflict | :stale_claim | Ecto.Changeset.t()}
  def succeed_attach_domain_job(id, ip \\ nil, opts \\ []) when is_binary(id) and is_list(opts),
    do: succeed_job_row_only(id, ip, opts)

  @doc """
  PDF-D94: mark push-agent-key job `id` succeeded — the key line landed on the
  box and the listener restarted. Flips the JOB ROW ONLY (`result_ip` when the
  worker echoed the box ip): a key push must NEVER run `succeed_job/3`'s
  barkpark upsert, which would clobber a LIVE support row back to
  health "unknown" / agent "offline". Same idempotency + claim-fence contract
  as `succeed_attach_domain_job/3`.
  """
  @spec succeed_agent_key_job(binary(), String.t() | nil, keyword()) ::
          {:ok, ProvisionJob.t()}
          | {:error, :not_found | :conflict | :stale_claim | Ecto.Changeset.t()}
  def succeed_agent_key_job(id, ip \\ nil, opts \\ []) when is_binary(id) and is_list(opts),
    do: succeed_job_row_only(id, ip, opts)

  @doc """
  PDF-D94: mark push-agent-key job `id` failed with `error`. The support row is
  untouched (it stays live — only the key delivery failed; re-paste is the
  recovery). Delegates to `fail_job/3`, exactly like the attach-domain fail.
  """
  @spec fail_agent_key_job(binary(), String.t(), keyword()) ::
          {:ok, ProvisionJob.t()}
          | {:error, :not_found | :conflict | :stale_claim | Ecto.Changeset.t()}
  def fail_agent_key_job(id, error, opts \\ []), do: fail_job(id, error, opts)

  @doc """
  isu-w5: mark enable-apply job `id` succeeded — the env flag landed on the box
  and the app restarted. Flips the JOB ROW ONLY (`result_ip` when the worker
  echoed the box ip): an arming push must NEVER run `succeed_job/3`'s barkpark
  upsert, which would clobber a LIVE row's health/host. The `apply_arming`
  column is deliberately NOT written here — it is a MEASUREMENT, and the
  now-armed box answers `apply_enabled: true` on the next probe/sweep, which is
  what re-enters it into the candidate set. Same idempotency + claim-fence
  contract as `succeed_agent_key_job/3`.
  """
  @spec succeed_enable_apply_job(binary(), String.t() | nil, keyword()) ::
          {:ok, ProvisionJob.t()}
          | {:error, :not_found | :conflict | :stale_claim | Ecto.Changeset.t()}
  def succeed_enable_apply_job(id, ip \\ nil, opts \\ []) when is_binary(id) and is_list(opts),
    do: succeed_job_row_only(id, ip, opts)

  @doc """
  isu-w5: mark enable-apply job `id` failed with `error`. The barkpark row is
  untouched (the box stays live and stays MEASURED-unarmed, so the next unarmed
  measurement re-enqueues — the retry loop). Delegates to `fail_job/3`, exactly
  like the agent-key fail.
  """
  @spec fail_enable_apply_job(binary(), String.t(), keyword()) ::
          {:ok, ProvisionJob.t()}
          | {:error, :not_found | :conflict | :stale_claim | Ecto.Changeset.t()}
  def fail_enable_apply_job(id, error, opts \\ []), do: fail_job(id, error, opts)

  # The shared job-row-only succeed (attach_domain + push_agent_key): flip the
  # job to succeeded WITHOUT touching the owning barkpark. Idempotent + fenced
  # exactly like succeed_job/3.
  defp succeed_job_row_only(id, ip, opts) do
    claim_token = Keyword.get(opts, :claim_token)

    case uuid_or_nil(id) do
      nil ->
        {:error, :not_found}

      _uuid ->
        # claim-fence (bp-c55): FOR UPDATE read + guard + write in one transaction.
        # The idempotent/terminal short-circuits run BEFORE the token check.
        Repo.transaction(fn ->
          case lock_provision_job(id) do
            nil ->
              Repo.rollback(:not_found)

            # IDEMPOTENT: an already-succeeded job. A dropped response + worker
            # re-POST lands here and gets a 200.
            %ProvisionJob{status: "succeeded"} = job ->
              job

            # STATUS GUARD: terminal is terminal — a straggler succeed must not
            # resurrect a failed attach.
            %ProvisionJob{status: "failed"} ->
              Repo.rollback(:conflict)

            %ProvisionJob{} = job ->
              if stale_claim?(job, claim_token) do
                Repo.rollback(:stale_claim)
              else
                attrs =
                  if is_binary(ip) and ip != "",
                    do: %{status: "succeeded", result_ip: ip},
                    else: %{status: "succeeded"}

                case job |> ProvisionJob.changeset(attrs) |> Repo.update() do
                  {:ok, updated} -> updated
                  {:error, cs} -> Repo.rollback(cs)
                end
              end
          end
        end)
    end
  end

  @doc """
  Mark attach-domain job `id` failed with `error`. The barkpark keeps its
  persisted `custom_host` (re-attach is the recovery path — the ask-gate
  already approving the host is harmless). Delegates to `fail_job/3` — the
  status machinery is kind-agnostic, exactly as the deprovision fail route uses
  it.
  """
  @spec fail_attach_domain_job(binary(), String.t(), keyword()) ::
          {:ok, ProvisionJob.t()}
          | {:error, :not_found | :conflict | :stale_claim | Ecto.Changeset.t()}
  def fail_attach_domain_job(id, error, opts \\ []), do: fail_job(id, error, opts)

  @doc """
  PDF-D94: the latest `push_agent_key` job for `barkpark`, or nil — the console's
  delivery-status read (`GET /v1/barkparks/:id/agent-key`). Status/error only;
  the job row never holds key material by construction.
  """
  @spec latest_agent_key_job(Barkpark.t() | binary()) :: ProvisionJob.t() | nil
  def latest_agent_key_job(barkpark) do
    bp_id = barkpark_id(barkpark)

    from(j in ProvisionJob,
      where: j.barkpark_id == ^bp_id and j.kind == "push_agent_key",
      order_by: [desc: j.inserted_at, desc: j.id],
      limit: 1
    )
    |> Repo.one()
  end

  @doc """
  The latest provision job for each barkpark id in `ids`, as a map
  `%{barkpark_id => %{status: status, error: error}}`. One query via Postgres
  `DISTINCT ON (barkpark_id) ... ORDER BY barkpark_id, inserted_at DESC` so the
  dashboard fleet list can surface a FAILED provision (the failure lives on the
  job row, not the barkpark — a failed job leaves the barkpark health "unknown"
  / host nil, indistinguishable from still-provisioning without this). Ids with
  no job are simply absent from the map. Empty `ids` → empty map (no query).
  """
  @spec latest_provision_status_map([binary()]) :: %{
          binary() => %{
            status: String.t(),
            error: String.t() | nil,
            steps: [map()],
            console: [map()]
          }
        }
  def latest_provision_status_map([]), do: %{}

  def latest_provision_status_map(ids) when is_list(ids) do
    from(j in ProvisionJob,
      # PDF-D85: a CP-provisioned SUPPORT box reports its create→live steps on a
      # `provision_support` job, never a `provision` one — widen the filter so its
      # steps/console/status surface on GET /v1/barkparks (a main carries only
      # `provision`, a support only `provision_support`, so DISTINCT ON never
      # cross-contaminates the two).
      where: j.barkpark_id in ^ids and j.kind in ["provision", "provision_support"],
      order_by: [asc: j.barkpark_id, desc: j.inserted_at, desc: j.id],
      distinct: j.barkpark_id,
      # dwb-14: steps ride along so the /new progress screen renders SERVER-reported
      # transitions (refresh-durable) instead of a pure client-side timer. dwb-16:
      # console rides along too so the /new live console recovers after a refresh.
      select: {j.barkpark_id, j.status, j.error, j.steps, j.console}
    )
    |> Repo.all()
    |> Map.new(fn {bp_id, status, error, steps, console} ->
      {bp_id, %{status: status, error: error, steps: steps || [], console: console || []}}
    end)
  end

  @doc """
  The latest DEPROVISION job per barkpark id, as `%{barkpark_id => %{status:,
  error:}}` — the dashboard shows "Removing…" (pending/claimed) or a failed
  removal. Filtered to `kind: "deprovision"`.
  """
  @spec latest_deprovision_status_map([binary()]) :: %{
          binary() => %{status: String.t(), error: String.t() | nil}
        }
  def latest_deprovision_status_map([]), do: %{}

  def latest_deprovision_status_map(ids) when is_list(ids) do
    from(j in ProvisionJob,
      where: j.barkpark_id in ^ids and j.kind == "deprovision",
      order_by: [asc: j.barkpark_id, desc: j.inserted_at, desc: j.id],
      distinct: j.barkpark_id,
      select: {j.barkpark_id, j.status, j.error}
    )
    |> Repo.all()
    |> Map.new(fn {bp_id, status, error} -> {bp_id, %{status: status, error: error}} end)
  end

  @doc """
  The RAW payload of the latest `"health"` agent event per barkpark id, as
  `%{barkpark_id => %{payload: map(), reported_at: DateTime.t()}}` — the fleet
  list's host-pressure prefetch (dr-w4-s4).

  ONE query, modelled structurally on `latest_provision_status_map/1`: Postgres
  `DISTINCT ON (barkpark_id) ... ORDER BY barkpark_id, inserted_at DESC, id DESC`
  over `agent_events`, backed by the existing `(barkpark_id, inserted_at)` index
  (migration 20260626193200 — no migration needed). Mapping
  `recent_events/2` over the rows instead would be an N+1 — the same N+1 already
  found and fixed once in this domain (`Usage.latest_samples_by_barkpark/1`).

  RAW, NOT NORMALIZED, on purpose: `Telemetry.normalize/1` folds the beat into a
  fixed literal envelope that drops swap/beam, so the fleet row would inherit
  that fold's blind spots. The caller reads the agent-shaped jsonb keys itself
  and renders anything absent as UNMETERED — never a fabricated 0.

  Boxes with no health event are simply ABSENT from the map (nil-honest at the
  caller). Empty `ids` → empty map (no query).
  """
  @spec latest_health_payload_map([binary()]) :: %{
          binary() => %{payload: map(), reported_at: DateTime.t()}
        }
  def latest_health_payload_map([]), do: %{}

  def latest_health_payload_map(ids) when is_list(ids) do
    from(e in AgentEvent,
      where: e.barkpark_id in ^ids and e.type == "health",
      order_by: [asc: e.barkpark_id, desc: e.inserted_at, desc: e.id],
      distinct: e.barkpark_id,
      select: {e.barkpark_id, e.payload, e.inserted_at}
    )
    |> Repo.all()
    |> Map.new(fn {bp_id, payload, at} ->
      {bp_id, %{payload: (is_map(payload) && payload) || %{}, reported_at: at}}
    end)
  end

  @doc """
  The latest deployment per site id in `ids`, as a SLIM freshness map
  `%{site_id => %{status:, trigger:, inserted_at:, updated_at:, stage:,
  failure_reason:}}`. One query via
  Postgres `DISTINCT ON (site_id) ... ORDER BY site_id, inserted_at DESC` (the
  `[:site_id, :inserted_at]` index already backs it — no migration) so the
  dashboard fleet list can render an at-a-glance freshness badge — amber while a
  content-auto rebuild is in flight, settled status/trigger/time otherwise —
  WITHOUT an N+1 per row.

  Mirrors `latest_provision_status_map/1` in shape and intent. HONESTY LAW
  (charter D24): `status`, `trigger`, and the two timestamps ride along —
  NEVER `console`, `build_log_url`, `content_rev`, or any build internal. Sites
  with no deployment are simply absent (nil-honest at the caller). Empty `ids` →
  empty map (no query).

  THE CAUSE PAIR (`stage` + the RAW `failure_reason`) rides too, and it is NOT a
  widening of the honesty law — it is the INPUT the caller needs to obey it.
  `DeployLedger.classify/1` reads `status`, `stage` AND the RAW `failure_reason`;
  a select carrying only a subset classifies EVERY row `UNCLASSIFIED` while
  looking like it works, which is the exact failure this pair exists to prevent.
  Both are INTERNAL: `failure_reason` here is the unscrubbed capture off the
  column, so the ONLY caller (`GET /v1/sites`) must fold it through
  `FailureCopy.humanize/1` — the same scrub boundary `deployment_json/1` uses on
  the per-site route — and must never hand this map to a reader verbatim.

  PRODUCTION ONLY (cch-w14-s6). Branch previews are excluded — the badge names
  the site's PRODUCTION state, which is the only thing the fleet row claims.
  Without the predicate a torn-down preview outranked a live production deploy,
  so `GET /v1/sites` said "cancelled" at the same instant
  `GET /v1/sites/:id/deployments` (already `environment: "production"`) said
  "live". The embed deliberately carries NO environment key — widening it would
  break the HONESTY-LAW keyset above. One visible consequence: a site whose
  ONLY deployments are previews is absent from the map, so the console paints
  its neutral never-deployed pill.
  """
  @spec latest_deployment_status_map([binary()]) :: %{
          binary() => %{
            status: String.t(),
            trigger: String.t() | nil,
            inserted_at: DateTime.t(),
            updated_at: DateTime.t(),
            stage: String.t() | nil,
            failure_reason: String.t() | nil
          }
        }
  def latest_deployment_status_map([]), do: %{}

  def latest_deployment_status_map(ids) when is_list(ids) do
    from(d in Deployment,
      where: d.site_id in ^ids,
      where: d.environment == "production",
      order_by: [asc: d.site_id, desc: d.inserted_at, desc: d.id],
      distinct: d.site_id,
      select:
        {d.site_id, d.status, d.trigger, d.inserted_at, d.updated_at, d.stage, d.failure_reason}
    )
    |> Repo.all()
    |> Map.new(fn {site_id, status, trigger, inserted_at, updated_at, stage, failure_reason} ->
      {site_id,
       %{
         status: status,
         trigger: trigger,
         inserted_at: inserted_at,
         updated_at: updated_at,
         stage: stage,
         failure_reason: failure_reason
       }}
    end)
  end

  @doc """
  The most recent provision job for `barkpark`, or nil. Used by the retry path
  to gate re-enqueue on a genuinely FAILED last attempt (so a retry can't open a
  second concurrent provision — and a second billed box — while one is still
  pending/claimed/succeeded).
  """
  @spec latest_provision_job(Barkpark.t() | binary()) :: ProvisionJob.t() | nil
  def latest_provision_job(barkpark) do
    bp_id = barkpark_id(barkpark)

    from(j in ProvisionJob,
      where: j.barkpark_id == ^bp_id and j.kind == "provision",
      order_by: [desc: j.inserted_at, desc: j.id],
      limit: 1
    )
    |> Repo.one()
  end

  @doc """
  The team's IN-FLIGHT managed main that an equivalent go-live would duplicate,
  or nil (dwb-launch-flow-double-submit-test). go_live answers a match with
  `409 {error: "already_provisioning", barkpark}` — the envelope the /new client
  reconciles to — instead of provisioning twice.

  EQUIVALENT = same team, same slug (the unique key a second insert would
  collide on), same template, same provider. IN FLIGHT = not live (`host`
  nil/blank) and its latest provision job is pending/claimed, OR it has none
  yet: a racing loser reads the winner's row in the gap between the winner's
  insert and its job enqueue. A FAILED provision is not in flight (Retry owns
  it), and a live box is not either — both keep go_live's plain refusal.
  """
  @spec inflight_launch_twin(Team.t() | binary(), term(), String.t() | nil, term()) ::
          Barkpark.t() | nil
  def inflight_launch_twin(team, slug, template, provider) when is_binary(slug) do
    tid = team_id(team)

    from(b in Barkpark,
      where:
        b.team_id == ^tid and b.slug == ^slug and b.mode == "managed" and
          (is_nil(b.fleet_role) or b.fleet_role == "main")
    )
    |> Repo.one()
    |> case do
      %Barkpark{host: host, template: ^template, provider: ^provider} = bp
      when host in [nil, ""] ->
        case latest_provision_job(bp) do
          nil -> bp
          %ProvisionJob{status: status} when status in ["pending", "claimed"] -> bp
          _ -> nil
        end

      _ ->
        nil
    end
  end

  def inflight_launch_twin(_team, _slug, _template, _provider), do: nil

  @doc "The warm-pool default region a provision job carries when unset."
  @spec default_region() :: String.t()
  def default_region, do: @default_region

  @doc "The warm-pool default server_type a provision job carries when unset."
  @spec default_server_type() :: String.t()
  def default_server_type, do: @default_server_type

  @doc """
  Seconds a `claimed` job may sit before claim_next_job treats it as abandoned and
  re-claimable. Defaults to the worker provision timeout + margin
  (#{@default_stale_after_seconds}s); overridable via
  `config :barkpark_cloud, :provision_stale_after_seconds`.
  """
  @spec stale_after_seconds() :: pos_integer()
  def stale_after_seconds do
    Application.get_env(
      :barkpark_cloud,
      :provision_stale_after_seconds,
      @default_stale_after_seconds
    )
  end

  @doc """
  The per-KIND staleness threshold (task-314de6aa36248bea): `provision_support`
  claims get the longer support budget (`support_stale_after_seconds/0`); every
  other kind keeps `stale_after_seconds/0` exactly. Used by both staleness paths
  (`claim_next_job/2` and `reap_stale_provision_jobs/0`) so they can never
  diverge per kind.
  """
  @spec stale_after_seconds(String.t()) :: pos_integer()
  def stale_after_seconds("provision_support"), do: support_stale_after_seconds()
  def stale_after_seconds(_kind), do: stale_after_seconds()

  @doc """
  Seconds a claimed `provision_support` job may sit before it is treated as
  abandoned. Sized as the Go worker's DefaultSupportProvisionTimeout (30m —
  roster-verify budget alone is 10m) + 5m margin for teardown + the report
  round-trip (#{@default_support_stale_after_seconds}s), so a healthy support
  chain is never re-pended mid-flight and double-claimed. Overridable via
  `config :barkpark_cloud, :support_provision_stale_after_seconds`.
  """
  @spec support_stale_after_seconds() :: pos_integer()
  def support_stale_after_seconds do
    Application.get_env(
      :barkpark_cloud,
      :support_provision_stale_after_seconds,
      @default_support_stale_after_seconds
    )
  end

  @doc """
  Max times a job may be (re)claimed before a stale claim is failed
  ("exceeded max provision attempts") instead of re-handed-out. Defaults to
  #{@default_max_provision_attempts}; overridable via
  `config :barkpark_cloud, :max_provision_attempts`.
  """
  @spec max_provision_attempts() :: pos_integer()
  def max_provision_attempts do
    Application.get_env(:barkpark_cloud, :max_provision_attempts, @default_max_provision_attempts)
  end

  @doc """
  Seconds a `building` deployment may sit before reap_stale_deployments treats its
  builder lease as abandoned (the builder crashed, or its success/failure report
  was lost in transit) and requeues/fails the row. Defaults to
  #{@default_deployment_stale_after_seconds}s; overridable via
  `config :barkpark_cloud, :deployment_stale_after_seconds`.
  """
  @spec deployment_stale_after_seconds() :: pos_integer()
  def deployment_stale_after_seconds do
    Application.get_env(
      :barkpark_cloud,
      :deployment_stale_after_seconds,
      @default_deployment_stale_after_seconds
    )
  end

  @doc """
  Seconds a `queued` container-site deployment may sit UNCLAIMED before clients
  treat it as stalled (jpf-w1-queue-age-alarm, charter D6). Deliberately ONE
  THIRD of `deployment_stale_after_seconds` (#{@default_queued_deploy_alarm_after_seconds}s
  vs #{@default_deployment_stale_after_seconds}s): the reaper above is a MUTATING
  builder-lease mechanism whose passes are all `claimed_at`-gated — a
  never-claimed queued row has `claimed_at` nil and is invisible to it by
  design — while this threshold judges exactly that orphan class, read-only.
  The control plane only SERVES the raw age (`queued_deploy_age_seconds` on
  `barkpark_json`); the Go CLI and the SPA own the comparison, so this knob is
  the documented home of the 5min/15min relationship rather than a server-side
  gate. Overridable via `config :barkpark_cloud, :queued_deploy_alarm_after_seconds`.
  """
  @spec queued_deploy_alarm_after_seconds() :: pos_integer()
  def queued_deploy_alarm_after_seconds do
    Application.get_env(
      :barkpark_cloud,
      :queued_deploy_alarm_after_seconds,
      @default_queued_deploy_alarm_after_seconds
    )
  end

  @doc """
  Max times a deployment may be (re)claimed before a stale `building` lease is
  `failed` ("exceeded max deploy claim attempts") instead of re-queued. Defaults
  to #{@default_max_deploy_claims}; overridable via
  `config :barkpark_cloud, :max_deploy_claims`.
  """
  @spec max_deploy_claims() :: pos_integer()
  def max_deploy_claims do
    Application.get_env(:barkpark_cloud, :max_deploy_claims, @default_max_deploy_claims)
  end

  @doc """
  Seconds a MINTED PREBUILT deployment may wait for its artifact upload before
  `reap_stale_deployments/0` pass (0d) terminates it with
  `"#{@prebuilt_upload_missing_reason}"`.

  This is the mint→upload gap of charter D86's mint-then-upload lane, and it is a
  CLIENT-side budget, not a fleet one: the caller has to run its whole off-box
  build with the minted `build_id` baked in and then upload the tarball. Sized at
  #{@default_prebuilt_upload_grace_seconds}s (60 minutes) — see the constant for
  why that is neither `deployment_stale_after_seconds/0` nor the
  `max_deploy_claims/0` product. Overridable via
  `config :barkpark_cloud, :prebuilt_upload_grace_seconds`.
  """
  @spec prebuilt_upload_grace_seconds() :: pos_integer()
  def prebuilt_upload_grace_seconds do
    Application.get_env(
      :barkpark_cloud,
      :prebuilt_upload_grace_seconds,
      @default_prebuilt_upload_grace_seconds
    )
  end

  ## Warm pool (dwb-10)

  @doc """
  Register a pre-baked warm box the worker just created. IDEMPOTENT on `name`
  (`on_conflict: :nothing`) so a retried register never inserts a duplicate pool
  row. Returns `{:ok, %WarmServer{}}` (the id may be nil on a conflict skip) or
  `{:error, changeset}` on a shape violation.
  """
  @spec register_warm_server(String.t(), String.t() | nil) ::
          {:ok, WarmServer.t()} | {:error, Ecto.Changeset.t()}
  def register_warm_server(name, ip) when is_binary(name) do
    %WarmServer{}
    |> WarmServer.changeset(%{name: name, ip: ip, status: "ready"})
    |> Repo.insert(on_conflict: :nothing, conflict_target: :name)
  end

  @doc """
  Atomically claim the oldest `ready` warm box for an ASSIGN (ready → claimed).
  Returns `%WarmServer{}` for the claimed box, or `nil` when the pool is empty
  (the go-live's fall-through-to-one-shot signal).

  Race-safe: the SELECT (`FOR UPDATE SKIP LOCKED LIMIT 1`) and the flip happen in
  ONE transaction, so concurrent claimers lock disjoint rows — at most one wins
  any row. Stale claimed/retiring rows are reaped first so the table self-cleans.
  """
  @spec claim_warm_server(String.t()) :: WarmServer.t() | nil
  def claim_warm_server(claim_token) when is_binary(claim_token),
    do: claim_warm(claim_token, "claimed")

  @doc """
  Atomically claim the oldest `ready` warm box for RETIREMENT (ready → retiring)
  — the pool-size reconciler's lever for deleting an EXCESS box. Separate status
  from an assign claim, so an assigned box is never simultaneously retired: both
  select `ready` under SKIP LOCKED, which hands each a DISTINCT row. Returns
  `%WarmServer{}` or `nil` when there is no ready box to retire.
  """
  @spec claim_warm_server_for_retire(String.t()) :: WarmServer.t() | nil
  def claim_warm_server_for_retire(claim_token) when is_binary(claim_token),
    do: claim_warm(claim_token, "retiring")

  defp claim_warm(claim_token, new_status) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    result =
      Repo.transaction(fn ->
        # Self-clean: recover stale rows (crashed-mid-consume) so they don't
        # accumulate. Bookkeeping only — never touches a Hetzner box.
        reap_stale_warm_claims_txn(now)

        locked =
          from(w in WarmServer,
            where: w.status == "ready",
            order_by: [asc: w.inserted_at, asc: w.id],
            limit: 1,
            lock: "FOR UPDATE SKIP LOCKED"
          )

        case Repo.one(locked) do
          nil ->
            nil

          %WarmServer{} = ws ->
            {:ok, claimed} =
              ws
              |> WarmServer.changeset(%{
                status: new_status,
                claim_token: claim_token,
                claimed_at: now
              })
              |> Repo.update()

            claimed
        end
      end)

    case result do
      {:ok, ws} -> ws
      {:error, _} -> nil
    end
  end

  @doc """
  Atomically claim the STALEST ready warm box for a background REFRESH
  (ready → refreshing) — the self-refresh loop's lever for keeping idle pool
  boxes at origin/main so a claim almost never rebuilds (snapshot-management).

  Only picks a box whose `refreshed_at` is null (never refreshed) or older than
  `min_age_seconds` (so a just-refreshed box isn't re-picked — bounds SSH churn);
  among eligible boxes the stalest (nulls first, then oldest refreshed_at) wins.
  A refreshing box is OUT of the assignable set (assign claims `ready` only), so
  a go-live never grabs a box mid-rebuild. Returns `%WarmServer{}` or `nil` when
  no ready box is due a refresh. Race-safe via FOR UPDATE SKIP LOCKED.
  """
  @spec claim_warm_server_for_refresh(String.t(), non_neg_integer()) :: WarmServer.t() | nil
  def claim_warm_server_for_refresh(claim_token, min_age_seconds)
      when is_binary(claim_token) and is_integer(min_age_seconds) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)
    due_before = DateTime.add(now, -min_age_seconds, :second)

    result =
      Repo.transaction(fn ->
        reap_stale_warm_claims_txn(now)

        locked =
          from(w in WarmServer,
            where:
              w.status == "ready" and
                (is_nil(w.refreshed_at) or w.refreshed_at < ^due_before),
            # nulls first (Postgres sorts NULL last on ASC → force it first), then
            # oldest refreshed_at: the stalest box refreshes first.
            order_by: [asc_nulls_first: w.refreshed_at, asc: w.inserted_at, asc: w.id],
            limit: 1,
            lock: "FOR UPDATE SKIP LOCKED"
          )

        case Repo.one(locked) do
          nil ->
            nil

          %WarmServer{} = ws ->
            {:ok, claimed} =
              ws
              |> WarmServer.changeset(%{
                status: "refreshing",
                claim_token: claim_token,
                claimed_at: now
              })
              |> Repo.update()

            claimed
        end
      end)

    case result do
      {:ok, ws} -> ws
      {:error, _} -> nil
    end
  end

  @doc """
  Release a refreshing box BACK to `ready` after the self-refresh loop finished
  with it (refreshing → ready). claim-fenced on `claim_token` so a stale release
  (the box was reaped back to ready and re-claimed) is a `{:ok, 0}` no-op.

  `refreshed?` records the OUTCOME: on a successful refresh (`true`) the box's
  `refreshed_at` is stamped now, so it drops to the back of the refresh queue; on
  a failed/skipped refresh (`false`) `refreshed_at` is LEFT unchanged, so the box
  is retried on the next pass rather than waiting out the full min-interval. Both
  cases return the box to the assignable pool immediately — a refresh failure
  never removes a box (it still serves working, if slightly-behind, code).
  Returns `{:ok, count}` (rows updated).
  """
  @spec release_warm_server_after_refresh(String.t(), String.t(), boolean()) ::
          {:ok, non_neg_integer()}
  def release_warm_server_after_refresh(name, claim_token, refreshed?)
      when is_binary(name) and is_binary(claim_token) and is_boolean(refreshed?) do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    sets =
      [status: "ready", claim_token: nil, claimed_at: nil] ++
        if refreshed?, do: [refreshed_at: now], else: []

    {count, _} =
      from(w in WarmServer,
        where: w.name == ^name and w.status == "refreshing" and w.claim_token == ^claim_token,
        update: [set: ^sets]
      )
      |> Repo.update_all([])

    {:ok, count}
  end

  @doc """
  Delete the warm row for `name` — called once a claimed box is consumed (assigned
  live, or torn down on a failed assign) or a retiring box is deleted. IDEMPOTENT:
  a missing row is a no-op. Returns `{:ok, rows_deleted}`.
  """
  @spec delete_warm_server(String.t(), String.t() | nil) :: {:ok, non_neg_integer()}
  def delete_warm_server(name, claim_token \\ nil) when is_binary(name) do
    # claim-fence (bp-c55): when the worker supplies the claim_token it is holding,
    # only delete the row when it still matches — a swept-and-re-registered/re-
    # claimed box under the same name is left standing for its live claimant (the
    # stale delete is a {:ok, 0} no-op). A nil/blank token keeps today's delete-by-
    # name (the Stage 1 compat window for the deployed Go fleet).
    query =
      if is_binary(claim_token) and claim_token != "" do
        from(w in WarmServer, where: w.name == ^name and w.claim_token == ^claim_token)
      else
        from(w in WarmServer, where: w.name == ^name)
      end

    {count, _} = Repo.delete_all(query)
    {:ok, count}
  end

  @doc """
  How many warm boxes are in the POOL — the reconciler's grow/shrink input. This
  counts `ready` PLUS `refreshing`: a refreshing box is transiently out of the
  assignable set but is still a pool member (it returns to ready), so counting it
  keeps the self-refresh loop from tricking the reconciler into growing a spurious
  replacement. `claimed`/`retiring` are LEAVING the pool (becoming an instance /
  being deleted), so they are excluded.
  """
  @spec count_ready_warm_servers() :: non_neg_integer()
  def count_ready_warm_servers do
    Repo.aggregate(from(w in WarmServer, where: w.status in ["ready", "refreshing"]), :count)
  end

  @doc """
  Recover warm rows stuck past the stale threshold (a worker crashed between
  claiming and consuming/releasing the row). `claimed`/`retiring` are DELETED
  (bookkeeping — the Go worker owns the box's lifecycle), while a stale
  `refreshing` box is put BACK to `ready` (it still serves working code, so it
  rejoins the pool rather than being lost). Returns the total count recovered.
  """
  @spec reap_stale_warm_claims() :: non_neg_integer()
  def reap_stale_warm_claims do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    Repo.transaction(fn -> reap_stale_warm_claims_txn(now) end)
    |> case do
      {:ok, count} -> count
      _ -> 0
    end
  end

  # The recovery, runnable INSIDE an enclosing claim transaction (so a claim
  # self-cleans atomically) or standalone. Returns the total rows recovered.
  defp reap_stale_warm_claims_txn(now) do
    stale_before = DateTime.add(now, -warm_stale_after_seconds(), :second)

    {deleted, _} =
      from(w in WarmServer,
        where: w.status in ["claimed", "retiring"] and w.claimed_at < ^stale_before
      )
      |> Repo.delete_all()

    # A crashed refresh: the box still serves working code — return it to the
    # assignable pool instead of deleting it. claim_token/claimed_at cleared;
    # refreshed_at left as-is so it is retried soon.
    {readied, _} =
      from(w in WarmServer,
        where: w.status == "refreshing" and w.claimed_at < ^stale_before,
        update: [set: [status: "ready", claim_token: nil, claimed_at: nil]]
      )
      |> Repo.update_all([])

    deleted + readied
  end

  @doc """
  Seconds a `claimed`/`retiring` warm row may sit before reap_stale_warm_claims
  drops it. Overridable via `config :barkpark_cloud, :warm_stale_after_seconds`.
  """
  @spec warm_stale_after_seconds() :: pos_integer()
  def warm_stale_after_seconds do
    Application.get_env(
      :barkpark_cloud,
      :warm_stale_after_seconds,
      @default_warm_stale_after_seconds
    )
  end

  ## Agent events

  @doc """
  Append an event of `type` with `payload` (a map) to `barkpark`'s stream.

  `type` must be in `AgentEvent.types/0` — that list is the allowlist and this
  sentence is not, so read it there rather than trusting an enumeration here.
  What it holds today: the agent-posted `health` and `space` beats, the `status`
  transition `Health.StalenessWorker` writes, the control-plane-authored
  `verify` run, and `content`, which is CONSUMER-ONLY — `Accounts.published_doc?/1`
  reads it for the onboarding checklist and no producer writes it yet. `backup`
  and `tls` were dropped from the allowlist in cch-w51-bl: they had neither a
  producer nor a consumer anywhere in `cloud/lib`.
  """
  @spec record_event(Barkpark.t() | binary(), String.t(), map()) ::
          {:ok, AgentEvent.t()} | {:error, Ecto.Changeset.t()}
  def record_event(barkpark, type, payload \\ %{}) do
    %AgentEvent{}
    |> AgentEvent.changeset(%{
      barkpark_id: barkpark_id(barkpark),
      type: type,
      payload: payload
    })
    |> Repo.insert()
  end

  @doc """
  Cache the on-demand VERIFY verdict onto the fleet row (BP-ONB-09 backend) — the
  headline `reachable` of the run plus the moment it ran, so the fleet list
  carries a queryable "last verified" fact without walking the `verify`
  agent_event stream. Best-effort by contract: the caller (`run_verify/3`) runs
  this beside `record_event/3` in the `{:ok, result}` arm, so a failed persist
  logs and NEVER fails the proof the operator just asked for. `verified_at` is
  the envelope's ISO-8601 stamp when parseable, else `now`.
  """
  @spec record_verify_result(Barkpark.t(), map()) ::
          {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def record_verify_result(%Barkpark{} = bp, %{reachable: reachable} = result) do
    verified_at =
      case result do
        %{verified_at: iso} when is_binary(iso) ->
          case DateTime.from_iso8601(iso) do
            {:ok, dt, _offset} -> dt
            _ -> DateTime.utc_now()
          end

        _ ->
          DateTime.utc_now()
      end

    bp
    |> Barkpark.verify_changeset(%{
      last_verified_at: verified_at,
      verify_reachable: reachable
    })
    |> Repo.update()
  end

  @doc "Most-recent `limit` events for `barkpark`, newest first."
  @spec recent_events(Barkpark.t() | binary(), pos_integer()) :: [AgentEvent.t()]
  def recent_events(barkpark, limit \\ 50) do
    bp_id = barkpark_id(barkpark)

    AgentEvent
    |> where([e], e.barkpark_id == ^bp_id)
    |> order_by([e], desc: e.inserted_at, desc: e.id)
    |> limit(^limit)
    |> Repo.all()
  end

  @doc """
  Most-recent `limit` events of ONE `type` for `barkpark`, newest first.

  The type-blind sibling above is the timeline read ("show me what happened");
  this one is the SERIES read ("give me N health beats"). They are different
  questions and the difference is the LIMIT: `recent_events/2` applies `limit`
  to the mixed stream, so once a box writes more than one type — `space` lands
  one row per 15 minutes beside the 60s health beat — asking for 200 rows to
  chart returns ~188 health beats and a chart silently loses its tail (D58 is
  enforced at WRITE and at FOLD; this is the FETCH). Filtering IN the query is
  what makes `limit` mean what the caller asked for.

  No migration: the existing `(barkpark_id, inserted_at)` index still backs the
  scan; `type` is an extra predicate on the same ordered rows.
  """
  @spec recent_events_of_type(Barkpark.t() | binary(), String.t(), pos_integer()) :: [
          AgentEvent.t()
        ]
  def recent_events_of_type(barkpark, type, limit \\ 50) when is_binary(type) do
    bp_id = barkpark_id(barkpark)

    AgentEvent
    |> where([e], e.barkpark_id == ^bp_id and e.type == ^type)
    |> order_by([e], desc: e.inserted_at, desc: e.id)
    |> limit(^limit)
    |> Repo.all()
  end

  @doc """
  Most-recent `limit` events for `barkpark_id`, TEAM-SCOPED and 404-safe — the
  read behind `GET /v1/barkparks/:id/events`. Returns the events newest-first
  when the barkpark exists AND belongs to `team`; returns `nil` when the id is
  absent OR owned by another team (the SAME nil for both, so a caller cannot
  distinguish "wrong team" from "no such instance" — no existence leak, matching
  the `DELETE /v1/barkparks/:id` convention).
  """
  @spec recent_events_for_team(Team.t() | binary(), binary(), pos_integer()) ::
          [AgentEvent.t()] | nil
  def recent_events_for_team(team, barkpark_id, limit \\ 50) when is_binary(barkpark_id) do
    tid = team_id(team)

    case uuid_or_nil(barkpark_id) && Repo.get(Barkpark, barkpark_id) do
      %Barkpark{team_id: ^tid} = bp -> recent_events(bp, limit)
      _ -> nil
    end
  end

  ## Providers

  @doc """
  Connect a cloud `Provider` of `kind` (`hetzner`/`azure`) for `team`, storing
  the account `credential` ENCRYPTED at rest (`Vault.encrypt/1`). The plaintext
  credential is never persisted — for `hetzner` it is the API token string, for
  `azure` the `{tenant_id, client_id, client_secret, subscription_id}` JSON
  blob. Its per-kind shape is validated by the changeset before insert. `opts`
  may carry `:label`.

  A team has AT MOST ONE provider per kind, so this is an UPSERT, not an append
  (charter GR44): reconnecting `hetzner` ROTATES the credential (and the label)
  on the existing row instead of stacking a second one behind it. The
  `unique_index(:providers, [:team_id, :kind])` from
  `20260719203000_unique_provider_per_team_kind` is the enforcement;
  `on_conflict` is how this write cooperates with it. Before both, every read
  papered over the duplicates with newest-wins ordering — correct output over a
  quietly growing table.

  `returning: true` is load-bearing: on the conflict branch the in-memory
  changeset carries the NEW credential but the row's ORIGINAL `id` /
  `inserted_at` are what Postgres kept, so without it callers would hold a
  half-invented struct.

  Returns `{:ok, %Provider{}}` or `{:error, %Ecto.Changeset{}}`.
  """
  @spec connect_provider(Team.t() | binary(), String.t(), binary(), keyword()) ::
          {:ok, Provider.t()} | {:error, Ecto.Changeset.t()}
  def connect_provider(team, kind, credential, opts \\ []) when is_binary(credential) do
    label = Keyword.get(opts, :label)

    # A reconnect that NAMES a label renames the row; a reconnect that names
    # none rotates the credential and LEAVES the existing label alone. The
    # difference is not academic: `POST /v1/providers` reads `label` straight
    # off the body and the SPA omits the key entirely when the field is blank
    # (`providerCredBody`), so an unconditional `:replace` of `:label` would
    # silently wipe a previously-named credential on every re-submit of a form
    # whose label box starts empty. Nothing in the product offers "clear the
    # label", so keeping it is the only reading that matches intent.
    replace =
      if is_nil(label),
        do: [:encrypted_token, :updated_at],
        else: [:label, :encrypted_token, :updated_at]

    %Provider{}
    |> Provider.changeset(%{
      team_id: team_id(team),
      kind: kind,
      label: label,
      # The virtual :credential drives the per-kind shape gate; :encrypted_token
      # is the single stored home (ciphertext of the same plaintext).
      credential: credential,
      encrypted_token: Vault.encrypt(credential)
    })
    |> Repo.insert(
      on_conflict: {:replace, replace},
      conflict_target: [:team_id, :kind],
      returning: true
    )
  end

  @doc "List a Team's connected providers, newest first. Scoped — never crosses teams."
  @spec list_providers(Team.t() | binary()) :: [Provider.t()]
  def list_providers(team) do
    tid = team_id(team)

    Provider
    |> where([p], p.team_id == ^tid)
    |> order_by([p], desc: p.inserted_at)
    |> Repo.all()
  end

  @doc """
  Disconnect a team's connected provider(s) of `kind` — drops the row(s), and the
  encrypted credential goes with them (the plugin law: disconnecting a provider
  degrades gracefully back to standalone). Returns `:ok` when at least one row was
  removed, `{:error, :not_found}` when the team had none of that kind (no
  existence leak on the caller side). Team-scoped — never crosses teams.
  """
  @spec disconnect_provider(Team.t() | binary(), String.t()) :: :ok | {:error, :not_found}
  def disconnect_provider(team, kind) when is_binary(kind) do
    tid = team_id(team)

    {count, _} =
      Provider
      |> where([p], p.team_id == ^tid and p.kind == ^kind)
      |> Repo.delete_all()

    if count > 0, do: :ok, else: {:error, :not_found}
  end

  @doc """
  Decrypt a stored provider token back to plaintext. Returns `{:ok, token}` or
  `:error` (tampered ciphertext fails closed). Call-site sugar over
  `Vault.decrypt/1` so consumers don't reach into the schema field directly.
  """
  @spec reveal_provider_token(Provider.t()) :: {:ok, binary()} | :error
  def reveal_provider_token(%Provider{encrypted_token: ciphertext}),
    do: Vault.decrypt(ciphertext)

  @doc """
  Decrypt a Barkpark's stored per-instance admin token back to plaintext
  (instance-admin-token). Returns `{:ok, token}` when one was reported + stored,
  `{:ok, nil}` when the row never got an admin token (the ip-only succeed path, or
  a pre-feature instance), or `:error` when the stored ciphertext is tampered
  (`Vault.decrypt/1` fails closed).

  It has many callers, not one. Every seam that talks to an instance as its
  admin decrypts through here, so a refusal or a fault here reaches all of them.
  Re-derived 2026-09-23 with `git grep -n "reveal_admin_token(" -- cloud/lib`:

    * the owner-facing `GET /v1/barkparks/:id/credentials` route (show-to-owner,
      team-admin-gated) and the router's `fleet_provision_support/1` and
      `reveal_parent_admin_token/1`;
    * `Verify.run/1` and `Usage.instance_admin_token/1`;
    * in this module, `mint_studio_link/2`, `mint_app_token/2`,
      `revoke_app_token/3`, `refresh_update_status/1`, `relay_admin/4` and
      `reveal_admin_token_or_error/1`.

  This list goes stale. Re-run the grep instead of trusting it.

  ## Admin tokens are sent only to hosts the instance owns

  Every caller above sends the bearer to `bp.url`, or hands it to a worker
  that does. So the token is decrypted only when the url host is a host this
  row OWNS, and the proof of ownership is a `hostname_claims` row for that host
  held by this barkpark:

    * kind `"url"`: the managed hostname Cloud assigned at provisioning.
      `insert_barkpark/2` writes it in the same transaction as the row, and
      the `create_hostname_claims` backfill wrote it for older rows.
    * kind `"custom_host"`: a custom host this row attached through
      `set_custom_host/2`.

  Anything else answers `:error`, the fail-closed arm every caller already
  handles:

    * the url host is claimed by a DIFFERENT barkpark or by a site
      (task-0d75da311d16a94d);
    * the url host has no claim at all. A url host nobody claims is a host
      nobody proved, and DNS for it may point at any server;
    * the row has no url, or the struct was never read from the database, so
      there is no claim to check.

  The agent token does not record a hostname, so it is not evidence here.

  A refusal logs one error line naming the row, the host and the reason, and
  emits `[:barkpark_cloud, :registry, :admin_token_withheld]` with
  `%{barkpark_id:, host:, reason:, claimed_by:}`. Healing the row stays an
  operator action: give the row a claim on its url host, or re-address it to a
  host it owns. Rotation (`Registry.AdminTokenRotation`) reads through here
  too, so it cannot run on a row that does not own its url host.
  """
  @spec reveal_admin_token(Barkpark.t()) :: {:ok, binary() | nil} | :error
  def reveal_admin_token(%Barkpark{admin_token_encrypted: nil}), do: {:ok, nil}

  def reveal_admin_token(%Barkpark{admin_token_encrypted: ciphertext} = bp) do
    case url_host_ownership(bp) do
      :owned ->
        Vault.decrypt(ciphertext)

      {reason, host, claimed_by} ->
        Logger.error(
          "[registry] admin token for barkpark #{bp.id} WITHHELD: url host " <>
            "#{host || "(none)"} is not a host this row owns " <>
            "(reason=#{reason}#{if claimed_by, do: ", claimed by #{claimed_by}", else: ""}). " <>
            "Claim the host for this row, or re-address it to a host it owns."
        )

        :telemetry.execute([:barkpark_cloud, :registry, :admin_token_withheld], %{count: 1}, %{
          barkpark_id: bp.id,
          claimed_by: claimed_by,
          host: host,
          reason: reason
        })

        :error
    end
  end

  @doc """
  Does this row own the host of its `url`? `true` only when a `hostname_claims`
  row for that host is held by this barkpark (see `reveal_admin_token/1`).
  """
  @spec owns_url_host?(Barkpark.t()) :: boolean()
  def owns_url_host?(%Barkpark{} = bp), do: url_host_ownership(bp) == :owned

  # `:owned`, or `{reason, host, claimed_by}` where reason is one of
  # `:no_url_host`, `:not_persisted`, `:claimed_elsewhere`, `:unclaimed`.
  defp url_host_ownership(%Barkpark{id: id, url: url} = bp) do
    host = hostname_claim_key(url)

    cond do
      is_nil(host) ->
        {:no_url_host, nil, nil}

      Ecto.get_meta(bp, :state) != :loaded or is_nil(id) ->
        {:not_persisted, host, nil}

      true ->
        case Repo.one(
               from(c in HostnameClaim,
                 where: c.host == ^host,
                 select: {c.barkpark_id, c.site_id}
               )
             ) do
          {^id, _} -> :owned
          nil -> {:unclaimed, host, nil}
          {other_bp, nil} -> {:claimed_elsewhere, host, other_bp}
          {_, site_id} -> {:claimed_elsewhere, host, site_id}
        end
    end
  end

  @doc """
  Mint (or rotate) the per-barkpark push-relay shared secret — the key the
  INSTANCE will sign chat_blocked webhook deliveries with and Cloud's
  `/v1/relay/chat-blocked/:barkpark_id` receiver verifies against (push-relay
  spike, mobile charter D15b). Stored Vault-encrypted on the barkpark row,
  EXACTLY the admin-token custody (`admin_token_encrypted`'s sibling).

  Returns `{:ok, plaintext, barkpark}` — the plaintext exists to travel ONCE,
  server-to-instance, when wave 2 registers the chat_blocked webhook row on the
  box (the create_site content-publish idiom). It is never logged or audited by
  value. Rotation overwrites: the previous secret stops verifying immediately
  (an overlap window is a wave-2 concern; the verifier already accepts a secret
  LIST when that lands).
  """
  @spec mint_push_relay_secret(Barkpark.t()) ::
          {:ok, String.t(), Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def mint_push_relay_secret(%Barkpark{} = bp) do
    secret = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

    bp
    |> Ecto.Changeset.change(push_relay_secret_encrypted: Vault.encrypt(secret))
    |> Repo.update()
    |> case do
      {:ok, updated} -> {:ok, secret, updated}
      {:error, _} = err -> err
    end
  end

  @doc """
  Decrypt a Barkpark's stored push-relay secret back to plaintext
  (`reveal_admin_token/1`'s sibling — push-relay spike, charter D15b). Returns
  `{:ok, secret}`, `{:ok, nil}` when no relay was ever configured for this
  instance (the receiver's silent-404 severability case), or `:error` on
  tampered ciphertext (fail-closed).
  """
  @spec reveal_push_relay_secret(Barkpark.t()) :: {:ok, binary() | nil} | :error
  def reveal_push_relay_secret(%Barkpark{push_relay_secret_encrypted: nil}), do: {:ok, nil}

  def reveal_push_relay_secret(%Barkpark{push_relay_secret_encrypted: ciphertext}),
    do: Vault.decrypt(ciphertext)

  # The public URL the INSTANCE posts a chat_blocked delivery to — the exact
  # sibling of `content_receiver_url/1`, per-barkpark instead of per-site
  # (mobile charter D15b: the ROUTE names the instance, the payload cannot).
  defp push_relay_receiver_url(%Barkpark{id: id}) do
    base =
      Application.get_env(:barkpark_cloud, :public_url, "https://api.barkpark.cloud")
      |> to_string()
      |> String.trim_trailing("/")

    base <> "/v1/relay/chat-blocked/#{id}"
  end

  @doc """
  Provision (or re-converge) the INSTANCE-side `chat_blocked` webhook row that
  drives Cloud's `/v1/relay/chat-blocked/:barkpark_id` receiver — the wave-2
  relay build's missing half. Until this runs, the receiver is a door nobody
  knocks on: Cloud holds a secret, the box has no row, and no notification can
  ever originate.

  Uses the stored admin token SERVER-SIDE (`relay_admin/4`, the
  `mint_public_read_token/5` prior art) against the box's **workspace-SCOPED**
  webhook route:

      POST /w/<workspace>/p/<project>/v1/webhooks/<dataset>
      {name, url: <cloud>/v1/relay/chat-blocked/<id>, secret, blocked_threshold_s}

  ## The scoped route is LOAD-BEARING, not stylistic

  A chat_blocked subscription is matched by `Webhooks.chat_blocked_webhooks_for/1`,
  which requires `w.workspace_id == ^workspace_id`. `Webhooks.create_webhook/2`
  stamps `workspace_id` from the SERVER-RESOLVED request scope and drops any
  client-supplied one. The FLAT `/v1/webhooks/:dataset` route carries no
  workspace in its path, so a row created there gets `workspace_id: nil` and can
  never match — the webhook would exist, look correct in Studio, and silently
  never fire. Hence the `/w/:ws/p/:proj` prefix.

  ## `blocked_threshold_s` IS the subscription

  A non-NULL `blocked_threshold_s` is simultaneously the "this is a chat_blocked
  hook" flag and the per-workspace debounce threshold (instance charter D59h).
  Omitting it produces an ordinary CONTENT webhook that fires on document
  publishes — the wrong events at the right URL.

  ## Convergence

  Idempotent by URL. If a row already points at this barkpark's receiver, it is
  RE-ENABLED (clearing any auto-disable stamped by consecutive delivery
  failures) and its secret is ROTATED box-side; the box returns the new
  plaintext and we adopt it, so Cloud and instance converge on a shared secret
  from ANY prior state — including "Cloud lost its copy". Otherwise a fresh
  secret is minted here and a new row is created.

  KNOWN LIMIT, stated rather than hidden: re-provisioning does NOT change an
  existing row's `blocked_threshold_s` (the update would need a PUT through the
  admin relay, which today accepts only :get/:post — widening a
  privilege-bearing helper is not worth one field). To change the threshold,
  delete the row in Studio and re-provision.

  Returns `{:ok, %{status: "created" | "converged", webhook_id: id, url: url,
  workspace: ws, project: proj, dataset: ds}}`, or `{:error, reason}` where
  reason is `:not_live` / `:no_admin_token` / `:decrypt_failed` /
  `:instance_error` (the relay's own vocabulary), `{:instance, status, body}`
  for a refusal the box explained, or an `Ecto.Changeset` if the secret could
  not be stored. The plaintext secret is never returned, logged or audited.

  Options: `:workspace`, `:project`, `:dataset` (default to the barkpark's
  `bootstrap_*`, then `"default"`/`"default"`/`"production"`) and
  `:blocked_threshold_s` (default 300 — five minutes of a human not answering).
  """
  @spec provision_push_relay_webhook(Barkpark.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def provision_push_relay_webhook(bp, opts \\ [])

  # cch-w58-bl — same refusal as `wire_site_url/2` above, same reason: this
  # creates/converges the box's `chat_blocked` webhook row over the admin relay,
  # a credentialed WRITE. The bodiless head above carries the `\\ []` default now
  # that the function has more than one clause. The route's result mapping ends
  # in a `{:error, _other} -> 500 provision_failed` catch-all, so it also grew an
  # explicit 409 clause for `:suspended` — otherwise a deliberate refusal would
  # surface to the operator as an internal error.
  def provision_push_relay_webhook(%Barkpark{suspended: true}, _opts), do: {:error, :suspended}

  def provision_push_relay_webhook(%Barkpark{} = bp, opts) do
    workspace = Keyword.get(opts, :workspace) || bp.bootstrap_workspace || "default"
    project = Keyword.get(opts, :project) || bp.bootstrap_project || "default"
    dataset = Keyword.get(opts, :dataset) || bp.bootstrap_dataset || "production"
    threshold = Keyword.get(opts, :blocked_threshold_s, 300)
    receiver_url = push_relay_receiver_url(bp)

    scoped =
      "/w/#{URI.encode(workspace)}/p/#{URI.encode(project)}/v1/webhooks/#{URI.encode(dataset)}"

    case find_push_relay_webhook(bp, scoped, receiver_url) do
      {:ok, nil} ->
        create_push_relay_webhook(bp, scoped, receiver_url, threshold, %{
          workspace: workspace,
          project: project,
          dataset: dataset
        })

      {:ok, existing_id} ->
        converge_push_relay_webhook(bp, scoped, existing_id, receiver_url, %{
          workspace: workspace,
          project: project,
          dataset: dataset
        })

      {:error, _} = error ->
        error
    end
  end

  # GET the scoped webhook list and return the id of the row already pointed at
  # THIS barkpark's relay receiver, if any. URL equality is the identity: the
  # receiver path embeds the barkpark id, so it cannot collide with another
  # instance's row or with a content webhook.
  defp find_push_relay_webhook(bp, scoped, receiver_url) do
    case relay_admin(bp, :get, scoped, nil) do
      {:ok, status, %{"webhooks" => hooks}} when status in 200..299 and is_list(hooks) ->
        match = Enum.find(hooks, fn hook -> is_map(hook) and hook["url"] == receiver_url end)
        {:ok, match && match["id"]}

      {:ok, status, body} ->
        {:error, {:instance, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp create_push_relay_webhook(bp, scoped, receiver_url, threshold, scope) do
    with {:ok, secret, bp} <- mint_push_relay_secret(bp) do
      body = %{
        name: "push-relay-#{bp.id}",
        url: receiver_url,
        secret: secret,
        blocked_threshold_s: threshold,
        # Explicitly EMPTY: content lifecycle events are the other channel.
        # `blocked_threshold_s` above is what makes this a chat_blocked row.
        events: []
      }

      case relay_admin(bp, :post, scoped, body) do
        {:ok, status, %{"webhook" => %{"id" => id}}} when status in 200..299 ->
          {:ok, Map.merge(scope, %{status: "created", webhook_id: id, url: receiver_url})}

        {:ok, status, decoded} ->
          {:error, {:instance, status, decoded}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  # An existing row: clear any auto-disable, then rotate box-side and ADOPT the
  # secret the box generated. Adoption (rather than pushing ours) is what makes
  # this converge from a Cloud that lost its copy — `secret` is immutable on the
  # box's update path by design, so rotate is the only way to re-agree.
  defp converge_push_relay_webhook(bp, scoped, id, receiver_url, scope) do
    _ = relay_admin(bp, :post, "#{scoped}/#{id}/reenable", %{})

    case relay_admin(bp, :post, "#{scoped}/#{id}/rotate", %{}) do
      {:ok, status, %{"secret" => secret}} when status in 200..299 and is_binary(secret) ->
        with {:ok, _bp} <-
               bp
               |> Ecto.Changeset.change(push_relay_secret_encrypted: Vault.encrypt(secret))
               |> Repo.update() do
          {:ok, Map.merge(scope, %{status: "converged", webhook_id: id, url: receiver_url})}
        end

      {:ok, status, decoded} ->
        {:error, {:instance, status, decoded}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Mint a one-click Studio login URL for a live instance (dwb-7 "Studio
  one-click entry").

  Uses the stored per-instance admin token SERVER-SIDE to call the instance's
  `POST /v1/auth/login-tickets`, which returns a single-use, 60s opaque ticket
  bound to that token. The result is `{:ok, "<instance-url>/login/ticket/<t>"}` —
  the browser opens it once, the instance sets the session, Studio loads. The
  admin token itself NEVER leaves this function (not in the URL, not in the
  response, not logged) — only the short-lived ticket does.

  Errors: `:suspended` (the billing verdict — checked FIRST, before the admin
  token is decrypted), `:not_live` (no `url` yet — still provisioning/failed),
  `:no_admin_token` (row never got one; mirrors the `/credentials` 404),
  `:decrypt_failed` (tampered ciphertext, fail-closed), `:instance_error`
  (the instance call failed or returned a non-ticket).

  Transport is the swappable `:studio_link_http_client` module (default
  `BarkparkCloud.Billing.HttpClient` — verified TLS `:httpc`; tests wire
  `BarkparkCloud.StudioLinkFakeHttpClient`).

  A `user_email` (cloud-identity-studio-handoff) asks the instance for a
  USER-shaped ticket: consuming it signs the browser in AS that account
  (JIT-provisioned, Default-workspace owner) instead of an anonymous
  admin-token session — the "your cloud account works on your instance"
  handoff. An older instance ignores the extra field and mints the legacy
  token-shaped ticket: graceful degradation, never an error.

  Owner ruling #26 (2026-10-03, "Match role, revoke"): the ticket also carries
  `role` — the caller's Cloud TEAM role (`"owner" | "admin" | "member"`) — so
  the instance seats a team member as a member, not as the Default-workspace
  owner. An instance that predates the ruling ignores the field. A role outside
  the three is sent as `"member"` (fail closed).
  """
  @spec mint_studio_link(Barkpark.t(), String.t() | nil, String.t() | nil) ::
          {:ok, String.t()}
          | {:error, :suspended | :not_live | :no_admin_token | :decrypt_failed | :instance_error}
  def mint_studio_link(bp, user_email \\ nil, role \\ nil)

  # cch-w54-s2 — a SUSPENDED box mints nothing. `billing.ex`'s own
  # cancel_subscription/1 calls suspension "data retained, access revoked"; until
  # this clause existed no access was revoked — a suspended instance still handed
  # back a redeemable ticket. Keyed on the BOOLEAN, not the reason: both
  # producers set the same column, and the console paints one state from it
  # (lifecyclePillState "stopped", Open Studio hidden), so the server is now
  # congruent with the state the client already shows. It sits ABOVE the working
  # clause deliberately: the refusal fires BEFORE reveal_admin_token/1, so the
  # stored admin credential is never decrypted and no byte leaves the control
  # plane for a suspended box.
  def mint_studio_link(%Barkpark{suspended: true}, _user_email, _role), do: {:error, :suspended}

  def mint_studio_link(%Barkpark{url: url} = bp, user_email, role)
      when is_binary(url) and url != "" do
    case reveal_admin_token(bp) do
      {:ok, nil} ->
        {:error, :no_admin_token}

      :error ->
        {:error, :decrypt_failed}

      {:ok, admin_token} ->
        base = String.trim_trailing(url, "/")

        body =
          case user_email do
            email when is_binary(email) and email != "" ->
              Jason.encode!(%{email: email, role: ticket_role(role)})

            _ ->
              "{}"
          end

        request = %{
          method: :post,
          url: base <> "/v1/auth/login-tickets",
          headers: [
            {"Authorization", "Bearer " <> admin_token},
            {"Accept", "application/json"},
            {"Content-Type", "application/json"}
          ],
          body: body
        }

        case studio_link_http_client().request(request) do
          {:ok, %{status: 201, body: body}} ->
            case Jason.decode(body) do
              {:ok, %{"ticket" => ticket}} when is_binary(ticket) and ticket != "" ->
                # Mint over the provisioning FQDN (canonical control traffic),
                # LAND the user on the attached custom host when one exists —
                # the operator chose it as THE address, and the single-use
                # ticket redeems on any host the instance serves.
                {:ok, public_base(bp) <> "/login/ticket/" <> ticket}

              _ ->
                {:error, :instance_error}
            end

          _ ->
            {:error, :instance_error}
        end
    end
  end

  def mint_studio_link(_, _, _), do: {:error, :not_live}

  ## ── "Sign in with Barkpark Cloud" for an external Studio ──────────────

  @studio_callback_max 20
  @studio_callback_max_bytes 512
  @loopback_hosts ["localhost", "127.0.0.1", "[::1]", "::1"]

  @doc """
  Check a Studio callback URL before it may join an instance's allowlist.

  An absolute `https://` URL (plain `http://` only for a loopback host, so a
  developer's local Studio can be allowed), with a host and a path, and no
  userinfo, query or fragment — the sign-in appends `?ticket=…&state=…` to it
  verbatim. Returns `{:ok, trimmed}` or `{:error, reason}`.
  """
  @spec validate_studio_callback(term()) :: {:ok, String.t()} | {:error, String.t()}
  def validate_studio_callback(url) when is_binary(url) do
    url = String.trim(url)
    uri = URI.parse(url)

    cond do
      url == "" or byte_size(url) > @studio_callback_max_bytes ->
        {:error, "must be a URL of at most #{@studio_callback_max_bytes} bytes"}

      String.match?(url, ~r/[\s\\]/) ->
        {:error, "must not contain spaces or backslashes"}

      uri.scheme not in ["https", "http"] or uri.host in [nil, ""] ->
        {:error, "must be an absolute https:// URL"}

      uri.scheme == "http" and uri.host not in @loopback_hosts ->
        {:error, "must use https:// (plain http:// is allowed only for localhost)"}

      uri.userinfo != nil or uri.query != nil or uri.fragment != nil ->
        {:error, "must not carry userinfo, a query or a fragment"}

      uri.path in [nil, "", "/"] ->
        {:error,
         "must name the Studio's callback path, e.g. https://studio.example.com/auth/cloud/callback"}

      true ->
        {:ok, url}
    end
  end

  def validate_studio_callback(_), do: {:error, "must be a URL"}

  @doc "The origin (`scheme://host[:port]`) a callback URL belongs to — the exchange ticket's audience."
  @spec studio_callback_origin(String.t()) :: String.t()
  def studio_callback_origin(url) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(url)
    default = URI.default_port(scheme)
    if port in [nil, default], do: "#{scheme}://#{host}", else: "#{scheme}://#{host}:#{port}"
  end

  @doc "Is `url` on this instance's Studio callback allowlist? Exact string match."
  @spec studio_callback_allowed?(Barkpark.t(), term()) :: boolean()
  def studio_callback_allowed?(%Barkpark{studio_callback_urls: urls}, url)
      when is_binary(url) and is_list(urls),
      do: url in urls

  def studio_callback_allowed?(_, _), do: false

  @doc "Add a Studio callback URL to an instance's allowlist (idempotent)."
  @spec add_studio_callback(Barkpark.t(), term()) ::
          {:ok, Barkpark.t()} | {:error, String.t() | :limit_reached}
  def add_studio_callback(%Barkpark{} = bp, url) do
    with {:ok, url} <- validate_studio_callback(url) do
      urls = bp.studio_callback_urls || []

      cond do
        url in urls -> {:ok, bp}
        length(urls) >= @studio_callback_max -> {:error, :limit_reached}
        true -> bp |> Ecto.Changeset.change(studio_callback_urls: urls ++ [url]) |> Repo.update()
      end
    end
  end

  @doc "Remove a Studio callback URL from an instance's allowlist (idempotent)."
  @spec remove_studio_callback(Barkpark.t(), term()) :: {:ok, Barkpark.t()}
  def remove_studio_callback(%Barkpark{} = bp, url) when is_binary(url) do
    url = String.trim(url)
    urls = bp.studio_callback_urls || []

    if url in urls,
      do: bp |> Ecto.Changeset.change(studio_callback_urls: urls -- [url]) |> Repo.update(),
      else: {:ok, bp}
  end

  def remove_studio_callback(%Barkpark{} = bp, _), do: {:ok, bp}

  @doc """
  Mint an EXCHANGE login ticket for an external Studio ("Sign in with Barkpark
  Cloud") — `mint_studio_link/3`'s server-to-server sibling.

  Same custody: the stored admin token calls the instance's
  `POST /v1/auth/login-tickets` server-side and never leaves this function. The
  ticket is email-bound (signs in AS this Cloud account, seated at `role` in
  the Default workspace only) and marked `purpose: "exchange"` with
  `audience` (the Studio origin) and the Studio's PKCE S256 `code_challenge`:
  only the Studio's own server, holding the verifier, can redeem it, and only
  at `POST /v1/auth/login-tickets/exchange` — never at `/login/ticket/:t`.

  Returns the bare ticket. An instance that predates exchange tickets ignores
  `purpose` and mints a BROWSER ticket; its answer does not echo
  `purpose: "exchange"`, so that is `{:error, :instance_outdated}` — a browser
  ticket is never handed to an external Studio.
  """
  @spec mint_studio_exchange_ticket(
          Barkpark.t(),
          String.t(),
          String.t() | nil,
          String.t(),
          String.t()
        ) ::
          {:ok, String.t()}
          | {:error,
             :suspended
             | :not_live
             | :no_admin_token
             | :decrypt_failed
             | :instance_error
             | :instance_outdated}
  def mint_studio_exchange_ticket(%Barkpark{suspended: true}, _email, _role, _aud, _challenge),
    do: {:error, :suspended}

  def mint_studio_exchange_ticket(%Barkpark{url: url} = bp, email, role, audience, challenge)
      when is_binary(url) and url != "" do
    case reveal_admin_token(bp) do
      {:ok, nil} ->
        {:error, :no_admin_token}

      :error ->
        {:error, :decrypt_failed}

      {:ok, admin_token} ->
        request = %{
          method: :post,
          url: String.trim_trailing(url, "/") <> "/v1/auth/login-tickets",
          headers: [
            {"Authorization", "Bearer " <> admin_token},
            {"Accept", "application/json"},
            {"Content-Type", "application/json"}
          ],
          body:
            Jason.encode!(%{
              email: email,
              role: ticket_role(role),
              purpose: "exchange",
              audience: audience,
              code_challenge: challenge
            })
        }

        case studio_link_http_client().request(request) do
          {:ok, %{status: 201, body: body}} ->
            case Jason.decode(body) do
              {:ok, %{"ticket" => t, "purpose" => "exchange"}} when is_binary(t) and t != "" ->
                {:ok, t}

              {:ok, %{"ticket" => t}} when is_binary(t) and t != "" ->
                {:error, :instance_outdated}

              _ ->
                {:error, :instance_error}
            end

          _ ->
            {:error, :instance_error}
        end
    end
  end

  def mint_studio_exchange_ticket(_, _, _, _, _), do: {:error, :not_live}

  # The team role a user-shaped ticket carries (ruling #26). Fail closed: no
  # role, or one outside the three built-ins, is a member.
  defp ticket_role(role) when role in ["owner", "admin", "member"], do: role
  defp ticket_role(_), do: "member"

  defp public_base(%Barkpark{custom_host: ch}) when is_binary(ch) and ch != "",
    do: "https://" <> ch

  defp public_base(%Barkpark{url: url}), do: String.trim_trailing(url, "/")

  # Transport seam — swappable in tests via
  # `config :barkpark_cloud, :studio_link_http_client, FakeClient` (same shape as
  # the notifications seam; default is the verified-TLS :httpc client).
  defp studio_link_http_client do
    Application.get_env(
      :barkpark_cloud,
      :studio_link_http_client,
      BarkparkCloud.Billing.HttpClient
    )
  end

  # The one permission set the app-token exchange mints (mobile charter D6,
  # ratified R2). Deliberately admin-free: the instance derives the membership
  # role FROM the permissions, so this list is what keeps the minted credential
  # member-shaped.
  @app_token_permissions ["read", "write", "chat"]

  @doc """
  Mint a member-reachable, workspace-bound instance app token (mobile charter
  D4) — `mint_studio_link/2`'s sibling for the Barkpark Tasks mobile app.

  Uses the stored per-instance admin token SERVER-SIDE to call the instance's
  `POST /v1/auth/app-tokens`, which JIT-provisions `user_email`'s account and
  mints a `#{inspect(@app_token_permissions)}` api token bound to the
  instance's bootstrap workspace (or its Default workspace when none). The
  admin token itself NEVER leaves this function (not in the payload, not
  logged) — but unlike studio-link the PLAINTEXT minted app token IS the
  payload: `{:ok, %{token, workspace_id, permissions, expires_at}}`. The
  caller must never log or audit the token value.

  Errors: `:suspended` (the billing verdict — checked FIRST, before the admin
  token is decrypted), `:not_live` (no `url` yet — still provisioning/failed),
  `:no_admin_token` (row never got one; mirrors `/credentials`), `:decrypt_failed`
  (tampered ciphertext, fail-closed), `:app_token_unsupported` (the box 404s the
  route, D8, or a member-only `opts[:workspace]` hits a box without
  `/app-tokens/member`: `AppTokenWorkspace`),
  `:instance_error` (the instance call failed or returned a non-token).

  Transport is the same swappable `:studio_link_http_client` seam
  `mint_studio_link/2` uses (tests wire `StudioLinkFakeHttpClient`).
  """
  @spec mint_app_token(Barkpark.t(), String.t(), keyword()) ::
          {:ok,
           %{
             token: String.t(),
             workspace_id: String.t() | nil,
             permissions: [String.t()],
             expires_at: String.t() | nil
           }}
          | {:error,
             :suspended
             | :not_live
             | :no_admin_token
             | :decrypt_failed
             | :app_token_unsupported
             | :workspace_refused
             | :instance_error}
  def mint_app_token(barkpark, user_email, opts \\ [])

  # cch-w54-s2 — the strictly-worse sibling of the studio-link hole, and the
  # reason gating studio-link alone was refused: this token is DURABLE
  # (read+write+chat, long expiry) and member-reachable, so one mint through a
  # suspended box outlives the suspension entirely. Same physics as the clause
  # above: boolean-keyed, above the working clause, so the refusal beats
  # reveal_admin_token/1 and the instance is never called.
  def mint_app_token(%Barkpark{suspended: true}, _user_email, _opts), do: {:error, :suspended}

  def mint_app_token(%Barkpark{url: url} = bp, user_email, opts)
      when is_binary(url) and url != "" and is_binary(user_email) and user_email != "" do
    member_only? = AppTokenWorkspace.member_workspace(bp, opts) != nil

    case reveal_admin_token(bp) do
      {:ok, nil} ->
        {:error, :no_admin_token}

      :error ->
        {:error, :decrypt_failed}

      {:ok, admin_token} ->
        base = String.trim_trailing(url, "/")

        body =
          Jason.encode!(AppTokenWorkspace.mint_body(bp, user_email, @app_token_permissions, opts))

        path = if member_only?, do: "/v1/auth/app-tokens/member", else: "/v1/auth/app-tokens"

        request = %{
          method: :post,
          url: base <> path,
          headers: [
            {"Authorization", "Bearer " <> admin_token},
            {"Accept", "application/json"},
            {"Content-Type", "application/json"}
          ],
          body: body
        }

        case studio_link_http_client().request(request) do
          {:ok, %{status: 201, body: body}} ->
            case Jason.decode(body) do
              {:ok, %{"token" => token} = decoded} when is_binary(token) and token != "" ->
                AppTokenWorkspace.relay(bp, decoded, member_only?, @app_token_permissions)

              _ ->
                {:error, :instance_error}
            end

          # No /v1/auth/app-tokens route (pre-exchange) or no /member one
          # (pre-#36383): Phoenix 404s. Capability absence, not an outage (D8).
          {:ok, %{status: 404}} ->
            {:error, :app_token_unsupported}

          {:ok, %{status: 422}} when member_only? ->
            {:error, :workspace_refused}

          _ ->
            {:error, :instance_error}
        end
    end
  end

  def mint_app_token(_, _, _), do: {:error, :not_live}

  @doc """
  Revoke app token(s) on a live instance using the STORED admin credential —
  `mint_app_token/2`'s lifecycle twin (mobile wave 2, mob-w2-app-token-revoke).

  `mode` is either `{:token, raw}` — the phone presents the exact token it
  wants dead (relayed ONCE to the instance, never persisted, never logged) —
  or `{:email, email}` — logout-everywhere: the instance revokes every live
  `app:<email>`-labelled token. The DELETE goes to `/v1/auth/app-tokens` with
  the decrypted admin token as bearer; the admin credential never leaves this
  process.

  Instance-side 404s are split by BODY (the charter-D8 capability-vs-absence
  lesson): the canonical `{"error":{"code":"not_found"}}` envelope is a real
  token-not-found from the live revoke route; any other 404 shape is a
  pre-revoke instance with no such route yet → `:revoke_unsupported`.

  Instance-side 422 and 429 are DELIBERATE answers, not outages, and each keeps
  its own code (`:revoke_refused` / `:instance_rate_limited`) instead of
  collapsing into `:instance_error`. Only a genuine transport failure — or a
  status this route does not model — stays `:instance_error` (502 at the edge).

  `opts` accepts `:client_ip` — the ORIGINAL caller's address, relayed as
  `X-Forwarded-For` so the instance's own per-IP revoke bucket keys per phone
  rather than on the single Cloud egress address.
  """
  @spec revoke_app_token(Barkpark.t(), {:token, String.t()} | {:email, String.t()}, keyword()) ::
          {:ok, map()}
          | {:error,
             :not_live
             | :no_admin_token
             | :decrypt_failed
             | :not_found
             | :revoke_unsupported
             | :revoke_refused
             | :instance_rate_limited
             | :instance_error}
  def revoke_app_token(barkpark, mode, opts \\ [])

  def revoke_app_token(%Barkpark{url: url} = bp, {kind, value} = mode, opts)
      when is_binary(url) and url != "" and kind in [:token, :email] and is_binary(value) and
             value != "" do
    case reveal_admin_token(bp) do
      {:ok, nil} ->
        {:error, :no_admin_token}

      :error ->
        {:error, :decrypt_failed}

      {:ok, admin_token} ->
        base = String.trim_trailing(url, "/")

        body =
          case mode do
            {:token, raw} -> Jason.encode!(%{token: raw})
            {:email, email} -> Jason.encode!(%{email: email})
          end

        request = %{
          method: :delete,
          url: base <> "/v1/auth/app-tokens",
          headers:
            [
              {"Authorization", "Bearer " <> admin_token},
              {"Accept", "application/json"},
              {"Content-Type", "application/json"}
            ] ++ forwarded_for(opts),
          body: body
        }

        case studio_link_http_client().request(request) do
          {:ok, %{status: 200, body: resp}} ->
            case Jason.decode(resp) do
              {:ok, decoded} when is_map(decoded) ->
                {:ok, Map.take(decoded, ["revoked", "revoked_count"])}

              _ ->
                {:error, :instance_error}
            end

          {:ok, %{status: 404, body: resp}} ->
            case Jason.decode(resp) do
              # The live revoke route's canonical envelope → the token really
              # does not exist (or is out of this surface's reach).
              {:ok, %{"error" => %{"code" => "not_found"}}} -> {:error, :not_found}
              # Anything else 404-shaped (Phoenix no-route body) → the instance
              # predates the revoke route: capability absence, not an outage.
              _ -> {:error, :revoke_unsupported}
            end

          # The instance REFUSED this revoke on purpose: the presented raw token
          # resolves to an `admin`-carrying token, which the app-token path never
          # kills (the stored custody credential must not die by a member-shaped
          # call or a label collision). "Instance unreachable" would be a lie
          # that sends the phone into a retry loop against a settled answer.
          #
          # INFORMATION EXPOSURE — bounded on purpose (the reasoning, recorded):
          # separating 422 from 404 tells the caller "the token you presented
          # exists AND carries admin". Reaching this arm at all requires ALREADY
          # holding that admin token's plaintext, and a holder can confirm its own
          # liveness far more directly (any admin-authed instance call). A member
          # who does not hold it cannot distinguish this arm from `:not_found`, so
          # no new admin-token-liveness oracle is opened — strictly less than the
          # mint arm already exposes, which hands out live credentials.
          {:ok, %{status: 422}} ->
            {:error, :revoke_refused}

          # The instance's own per-IP revoke bucket tripped (the D7 sibling of the
          # proxy's window). Transport is healthy and the verdict is "slow down",
          # so it stays a 429 end-to-end rather than masquerading as an outage the
          # client would retry into.
          {:ok, %{status: 429}} ->
            {:error, :instance_rate_limited}

          _ ->
            {:error, :instance_error}
        end
    end
  end

  def revoke_app_token(_, _, _), do: {:error, :not_live}

  @doc """
  Owner ruling #26 (2026-10-03): take `email` OFF the instance `bp` after its
  removal from the owning team — sessions revoked, workspace seats dropped,
  owned tokens revoked (`POST /v1/auth/cloud-users/deprovision` with the stored
  admin token, which never leaves this function).

  Answers:
    * `{:ok, %{"found" => _, "sessions_revoked" => _, …}}` — the box did it;
    * `{:ok, %{"fallback" => "app_tokens_only", …}}` — the box predates the
      route (a no-route 404), so only its `app:<email>` tokens were revoked;
    * `{:error, :operator_required}` — the box's operator allowlist is armed
      and does not name the stored token (a standing answer, not an outage);
    * `{:error, :not_live | :no_admin_token | :decrypt_failed}`;
    * `{:error, :instance_error}` — the box did not answer; retry.
  """
  @spec deprovision_instance_user(Barkpark.t(), String.t()) :: {:ok, map()} | {:error, atom()}
  def deprovision_instance_user(%Barkpark{url: url} = bp, email)
      when is_binary(url) and url != "" and is_binary(email) and email != "" do
    case reveal_admin_token(bp) do
      {:ok, nil} ->
        {:error, :no_admin_token}

      :error ->
        {:error, :decrypt_failed}

      {:ok, admin_token} ->
        request = %{
          method: :post,
          url: String.trim_trailing(url, "/") <> "/v1/auth/cloud-users/deprovision",
          headers: [
            {"Authorization", "Bearer " <> admin_token},
            {"Accept", "application/json"},
            {"Content-Type", "application/json"}
          ],
          body: Jason.encode!(%{email: email})
        }

        case studio_link_http_client().request(request) do
          {:ok, %{status: 200, body: resp}} ->
            case Jason.decode(resp) do
              {:ok, decoded} when is_map(decoded) ->
                {:ok,
                 Map.take(decoded, [
                   "found",
                   "sessions_revoked",
                   "memberships_dropped",
                   "tokens_revoked"
                 ])}

              _ ->
                {:error, :instance_error}
            end

          {:ok, %{status: 404}} ->
            case revoke_app_token(bp, {:email, email}) do
              {:ok, counts} ->
                {:ok, Map.put(counts, "fallback", "app_tokens_only")}

              {:error, :not_found} ->
                {:ok, %{"fallback" => "app_tokens_only", "revoked_count" => 0}}

              {:error, :revoke_unsupported} ->
                {:ok, %{"fallback" => "unsupported"}}

              {:error, reason} ->
                {:error, reason}
            end

          {:ok, %{status: 403}} ->
            {:error, :operator_required}

          _ ->
            {:error, :instance_error}
        end
    end
  end

  def deprovision_instance_user(_, _), do: {:error, :not_live}

  # Relay the ORIGINAL caller's address so the instance's `{:app_token_revoke,
  # ip}` bucket keys per phone. Without it every cloud-proxied revoke arrives
  # from the single Cloud egress IP and a whole TEAM shares one 10/min allowance
  # — which surfaced (before the split above) as a misleading 502.
  #
  # TRUST, RE-RECORDED — INHERITED, not introduced here (charter D43): the
  # instance reads the FIRST x-forwarded-for hop as the client ip, exactly as its
  # pre-existing pulse limiter already does. That is only sound because the
  # instance is fronted by its own proxy (which appends, so our hop stays first);
  # a caller reaching the instance directly could always pick its own bucket key,
  # and this relay neither widens nor narrows that. Redesigning the trust
  # boundary (a trusted-proxy allowlist on the limiter) is not this pass.
  defp forwarded_for(opts) do
    case Keyword.get(opts, :client_ip) do
      ip when is_binary(ip) and ip != "" -> [{"X-Forwarded-For", ip}]
      _ -> []
    end
  end

  @doc """
  Decrypt a Barkpark's stored content-bootstrap outputs (dwb-4) back to the map
  the dashboard/deploy step consumes:

      %{template:, workspace:, project:, dataset:, read_token:, env: %{…}}

  Returns `{:ok, nil}` when NO bootstrap ever ran for this instance (no
  workspace slug and no encrypted read token — the template-less launch path),
  `{:ok, map}` when stored, or `:error` when a stored ciphertext fails to
  decrypt/decode (`Vault.decrypt/1` fails closed on tampering). The owner-facing
  `/bootstrap` route is the only caller — show-to-owner, team-admin-gated.
  """
  @spec reveal_bootstrap(Barkpark.t()) :: {:ok, map() | nil} | :error
  def reveal_bootstrap(%Barkpark{bootstrap_workspace: nil, bootstrap_read_token_encrypted: nil}),
    do: {:ok, nil}

  def reveal_bootstrap(%Barkpark{} = bp) do
    with {:ok, read_token} <- decrypt_or_nil(bp.bootstrap_read_token_encrypted),
         {:ok, env} <- decrypt_env_or_empty(bp.bootstrap_env_encrypted) do
      {:ok,
       %{
         template: bp.template,
         workspace: bp.bootstrap_workspace,
         project: bp.bootstrap_project,
         dataset: bp.bootstrap_dataset,
         read_token: read_token,
         env: env
       }}
    end
  end

  defp decrypt_or_nil(nil), do: {:ok, nil}
  defp decrypt_or_nil(ciphertext), do: Vault.decrypt(ciphertext)

  defp decrypt_env_or_empty(nil), do: {:ok, %{}}

  defp decrypt_env_or_empty(ciphertext) do
    with {:ok, json} <- Vault.decrypt(ciphertext),
         {:ok, %{} = env} <- Jason.decode(json) do
      {:ok, env}
    else
      _ -> :error
    end
  end

  # The ISR-revalidation webhook the dwb-4/dwb-5 bootstrap registers on a fresh
  # instance — DISABLED, with a `.invalid` placeholder URL, under this
  # deterministic NAME. dwb-6's site-url step finds it by name and rewrites it.
  # MUST mirror `internal/bootstrap.WebhookName` / `WebhookPath` (bootstrap.go) —
  # they are the two ends of the same contract.
  @revalidation_webhook_name "bootstrap-revalidation"
  @revalidation_webhook_path "/api/barkpark/webhook"

  @doc """
  dwb-6 deferred-URL wiring: point the instance's bootstrap ISR-revalidation
  webhook at the just-deployed site and flip it ACTIVE — server-side, using the
  stored per-instance admin token (the client never sees it), mirroring
  `mint_studio_link/1`.

  The bootstrap (dwb-5) registered a DISABLED webhook named
  `#{@revalidation_webhook_name}` with a `.invalid` placeholder URL, because the
  deploy target is unknown until Vercel deploys after the handoff. Here we resolve
  its id off the instance, then `PUT` `{url: <site_url><path>, active: true}` — an
  idempotent converge (a re-PUT with the same URL is a no-op 200 on the instance).

  `site_url` is the site's ORIGIN (e.g. `https://acme.vercel.app`); the webhook
  target is `site_url <> "#{@revalidation_webhook_path}"` (where `@barkpark/nextjs`
  mounts its verifying handler).

  Returns `{:ok, %{site_url:, webhook_url:}}`, or:
    * `:invalid_url`     — `site_url` isn't an http(s) origin
    * `:suspended`       — the box is suspended; the control plane no longer
                           writes its configuration (see the clause below)
    * `:not_live`        — the instance has no `url` yet (still provisioning)
    * `:no_admin_token`  — no stored admin token (pre-feature instance)
    * `:decrypt_failed`  — a stored ciphertext failed to decrypt (fail-closed)
    * `:no_bootstrap`    — no content bootstrap ran (template-less launch)
    * `:no_webhook`      — the bootstrap registered no revalidation webhook
                           (a template with no `webhook_secret` source)
    * `:instance_error`  — the instance list/update call failed

  Transport is the same swappable seam `mint_studio_link/1` uses
  (`:studio_link_http_client`; tests wire `StudioLinkFakeHttpClient`).
  """
  @spec wire_site_url(Barkpark.t(), String.t()) ::
          {:ok, %{site_url: String.t(), webhook_url: String.t()}}
          | {:error,
             :invalid_url
             | :suspended
             | :not_live
             | :no_admin_token
             | :decrypt_failed
             | :no_bootstrap
             | :no_webhook
             | :instance_error}
  # cch-w58-bl — a SUSPENDED box is not WRITTEN. Wiring a site URL is a
  # credentialed WRITE against the instance (LIST then PUT of its revalidation
  # webhook) with the DECRYPTED stored admin token; on a suspended row that is
  # the control plane still configuring a server its own console says it has
  # stopped managing. Keyed on the BOOLEAN, not the reason — both producers set
  # the same column and the console paints one state from it — and placed as a
  # LEADING clause (D685: the guard goes where the request is BUILT), so the
  # refusal fires BEFORE `reveal_admin_token_or_error/1` touches the ciphertext:
  # no credential is decrypted and no byte leaves the control plane. Prior art:
  # `mint_studio_link/2` above. Deliberately NOT keyed on reachability
  # (`verify_reachable` / `last_verified_at`) — D684 retracted that column, and a
  # never-verified box still wires (pinned by test).
  def wire_site_url(%Barkpark{suspended: true}, _site_url), do: {:error, :suspended}

  def wire_site_url(%Barkpark{url: url} = bp, site_url)
      when is_binary(url) and url != "" and is_binary(site_url) do
    with {:ok, origin} <- normalize_site_origin(site_url),
         {:ok, admin_token} <- reveal_admin_token_or_error(bp),
         {:ok, boot} when is_map(boot) <- reveal_bootstrap_or_error(bp),
         {:ok, id} <- find_revalidation_webhook(bp.url, admin_token, boot),
         webhook_url = origin <> @revalidation_webhook_path,
         :ok <- put_webhook_live(bp.url, admin_token, boot, id, webhook_url) do
      {:ok, %{site_url: origin, webhook_url: webhook_url}}
    end
  end

  def wire_site_url(%Barkpark{url: url}, _site_url) when is_binary(url) and url != "",
    do: {:error, :invalid_url}

  def wire_site_url(_, _), do: {:error, :not_live}

  # Accept only an http(s) origin; strip any trailing slash. Anything else fails
  # closed (a bad paste never wires a garbage webhook target).
  defp normalize_site_origin(site_url) do
    trimmed = String.trim(site_url)

    case URI.parse(trimmed) do
      %URI{scheme: s, host: h} when s in ["http", "https"] and is_binary(h) and h != "" ->
        {:ok, String.trim_trailing(trimmed, "/")}

      _ ->
        {:error, :invalid_url}
    end
  end

  defp reveal_admin_token_or_error(bp) do
    case reveal_admin_token(bp) do
      {:ok, nil} -> {:error, :no_admin_token}
      {:ok, token} -> {:ok, token}
      :error -> {:error, :decrypt_failed}
    end
  end

  defp reveal_bootstrap_or_error(bp) do
    case reveal_bootstrap(bp) do
      {:ok, nil} -> {:error, :no_bootstrap}
      {:ok, boot} -> {:ok, boot}
      :error -> {:error, :decrypt_failed}
    end
  end

  # The workspace-scoped admin base the bootstrap used: `<url>/w/<ws>/p/<project>`.
  defp scoped_base(url, boot) do
    String.trim_trailing(url, "/") <>
      "/w/" <> boot.workspace <> "/p/" <> (boot.project || "default")
  end

  # GET the dataset's webhooks, return the id of the bootstrap-owned endpoint.
  defp find_revalidation_webhook(url, admin_token, boot) do
    request = %{
      method: :get,
      url: scoped_base(url, boot) <> "/v1/webhooks/" <> boot.dataset,
      headers: instance_headers(admin_token),
      body: ""
    }

    case studio_link_http_client().request(request) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        case Jason.decode(body) do
          {:ok, %{"webhooks" => hooks}} when is_list(hooks) ->
            case Enum.find(hooks, &(&1["name"] == @revalidation_webhook_name)) do
              %{"id" => id} when is_binary(id) and id != "" -> {:ok, id}
              _ -> {:error, :no_webhook}
            end

          _ ->
            {:error, :instance_error}
        end

      _ ->
        {:error, :instance_error}
    end
  end

  # PUT the real URL + active:true onto the endpoint (idempotent converge).
  defp put_webhook_live(url, admin_token, boot, id, webhook_url) do
    body = Jason.encode!(%{url: webhook_url, active: true})

    request = %{
      method: :put,
      url: scoped_base(url, boot) <> "/v1/webhooks/" <> boot.dataset <> "/" <> id,
      headers: instance_headers(admin_token),
      body: body
    }

    case studio_link_http_client().request(request) do
      {:ok, %{status: status}} when status in 200..299 -> :ok
      _ -> {:error, :instance_error}
    end
  end

  defp instance_headers(admin_token) do
    [
      {"Authorization", "Bearer " <> admin_token},
      {"Accept", "application/json"},
      {"Content-Type", "application/json"}
    ]
  end

  ## Self-update status (isu-6) — the instance is the SOURCE OF TRUTH. Every
  ## managed instance exposes GET /v1/admin/self-update (admin bearer) whose
  ## "check" block is its own update-availability verdict (it knows its own
  ## upstream/fork). The control plane merely mirrors that verdict onto the
  ## barkparks row so the fleet dashboard renders without a live fan-out, and
  ## relays POST /v1/admin/self-update to trigger a run — both server-side with
  ## the stored admin token, exactly the mint_studio_link/1 pattern.

  @doc """
  Barkparks whose self-update status is worth refreshing: LIVE (`host` set —
  a box actually exists) and not billing-suspended (we don't poll an unpaid
  fleet). The `UpdateStatusWorker`'s hourly scan set + the usage sampler's
  fleet sweep. GLOBAL — deliberately ignores team scoping (a maintenance
  sweep). The team-scoped counterpart is `checkable_barkparks/1`.
  """
  @spec update_checkable_barkparks() :: [Barkpark.t()]
  def update_checkable_barkparks do
    Barkpark
    |> checkable_scope()
    |> order_by([b], asc: b.inserted_at)
    |> Repo.all()
  end

  @doc """
  A single Team's checkable Barkparks — the SAME "live + not billing-suspended"
  predicate `update_checkable_barkparks/0` sweeps globally, scoped to one team
  (`GET /v1/usage/summary`'s fleet strip is team-private). Owning the predicate
  in ONE place (`checkable_scope/1`) means a change to what "checkable" means
  can never drift between the maintenance sweep and the team read.
  """
  @spec checkable_barkparks(Team.t() | binary()) :: [Barkpark.t()]
  def checkable_barkparks(team) do
    tid = team_id(team)

    Barkpark
    |> where([b], b.team_id == ^tid)
    |> checkable_scope()
    |> order_by([b], desc: b.inserted_at)
    |> Repo.all()
  end

  # The lone definition of "checkable": a live box (`host` set) that isn't
  # billing-suspended. Both the global sweep and the team-scoped read compose it
  # so the fleet scope can never diverge between them.
  defp checkable_scope(query) do
    query
    |> where([b], not is_nil(b.host) and b.host != "")
    |> where([b], b.suspended == false)
  end

  @doc """
  Refresh a Barkpark's cached self-update status from the instance's OWN verdict:
  `GET <instance>/v1/admin/self-update` with the stored admin token (server-side,
  the token never leaves this function), read the `"check"` block, persist it via
  the narrow `Barkpark.update_status_changeset/2`.

  NEVER raises, and ALWAYS best-effort-persists on failure: any failure mode —
  not live, no/tampered admin token, transport error, non-200 (a pre-feature
  instance 404s the endpoint), undecodable body — lands `update_state:
  "unknown"` on the row and returns `{:error, reason}`. `update_checked_at` is
  refreshed only when a check was ACTUALLY made (cch-w65): the three rungs that
  return before a request is built — not live, no admin token, tampered token —
  leave the column exactly as they found it. A 200 with a `"check"` map
  persists its state (whitelisted
  against `Barkpark.update_states/0`, anything else → `"unknown"`), the
  running/latest releases, and the check time, returning `{:ok, bp}`.

  THE REASON IS PERSISTED (cch-w58). "unknown" alone collapses five different
  worlds, and this call is the one question per hour that CAN lose, so its
  answer lands in `update_unavailable_reason`:

    * `identity_refused` (401) — the box does not hold THIS row's admin token.
      A refutation of our stored credential, not a transient.
    * `forbidden` (403) — the box knows the credential and refuses the principal.
    * `no_self_update_route` (404) — a PRE-FEATURE box: no such route, nothing
      refused. Deliberately NOT folded into `identity_refused` (charter D684).
    * `unreachable` — no response at all (transport failure).
    * `bad_shape` — a 200 whose body we could not read as a check envelope.
    * `instance_error` — any other status.

  A clean 200 CLEARS the column, so a stale refusal can never outlive a
  recovery. Nothing REFUSES on this column yet — it is evidence, not a guard.

  THE ARMING IS PERSISTED TOO, off the SIBLING of `"check"`. The same 200 also
  carries `apply_enabled` (#12995) — the box's `Runner.enabled?/0`, the exact
  input its one-click-apply POST decides its 503 from — and it lands in
  `apply_arming` as a THREE-valued fact:

    * `"armed"` — the body said `true`.
    * `"unarmed"` — the body said `false`. This box will 503 the moment the
      rollout reaches it, and that 503 is what `AutoupdateRolloutWorker` answers
      with a `pause_autoupdate/1` no code path clears. It is the retro-arm
      worklist.
    * `nil` — NOT MEASURED: the body carried no such key (a pre-#12995 box, which
      may well be armed), or no body has ever been read for this row. Reading
      this as `false` would put correctly-armed boxes on the worklist, so the
      absent key is never coerced into a word.

  Only a decoded 200 writes those columns (with their own clock,
  `apply_arming_checked_at`); every failure rung leaves them exactly as it found
  them, because a box that stops answering has not become unmeasured — and
  wiping the roster on an outage is the opposite of what an operator needs. This
  is a READ: nothing here POSTs to a box, arms anything, or clears an
  `autoupdate_paused`.

  Transport is the same swappable seam `mint_studio_link/1` uses
  (`:studio_link_http_client`; tests wire `StudioLinkFakeHttpClient`).

  `refresh: true` adds `?refresh=1`, which asks the box to start an upstream
  check now (`Workers.ReleaseWatchWorker` sends it when GitHub has a release the
  row does not show). The box answers with its cached verdict at once and the
  fresh one lands for the next read. A box that predates the parameter ignores
  it. Everything else about the read is the same.
  """
  @spec refresh_update_status(Barkpark.t(), keyword()) ::
          {:ok, Barkpark.t()}
          | {:error,
             :not_live
             | :no_admin_token
             | :decrypt_failed
             | :identity_refused
             | :forbidden
             | :no_self_update_route
             | :unreachable
             | :bad_shape
             | :instance_error}
  def refresh_update_status(bp, opts \\ [])

  def refresh_update_status(%Barkpark{url: url} = bp, opts) when is_binary(url) and url != "" do
    query = if Keyword.get(opts, :refresh, false), do: "?refresh=1", else: ""

    case reveal_admin_token(bp) do
      {:ok, nil} ->
        persist_update_unknown(bp, :no_admin_token)

      :error ->
        persist_update_unknown(bp, :decrypt_failed)

      {:ok, admin_token} ->
        request = %{
          method: :get,
          url: String.trim_trailing(url, "/") <> "/v1/admin/self-update" <> query,
          headers: instance_headers(admin_token),
          body: ""
        }

        case studio_link_http_client().request(request) do
          {:ok, %{status: 200, body: body}} ->
            case Jason.decode(body) do
              # A 200 we cannot read is not the same world as a box that
              # errored: the box answered and believes it succeeded, and the
              # shape is what failed. Same word `Usage` already uses for it,
              # and it is the only writer of this rung (cch-w58 review).
              {:ok, %{"check" => %{} = check} = body} ->
                persist_update_check(bp, check, arming_of(body), last_failure_of(body))

              _ ->
                persist_update_unknown(bp, :bad_shape)
            end

          # The box's OWN admin route answered, and its answer DISCRIMINATES —
          # each of these is a different world, and collapsing them is what made
          # "unknown" unreadable (cch-w58). 404 stays its own third outcome: a
          # pre-feature box has no such route and has refused nothing.
          {:ok, %{status: 401}} ->
            persist_update_unknown(bp, :identity_refused)

          {:ok, %{status: 403}} ->
            persist_update_unknown(bp, :forbidden)

          {:ok, %{status: 404}} ->
            persist_update_unknown(bp, :no_self_update_route)

          {:error, _} ->
            persist_update_unknown(bp, :unreachable)

          _ ->
            persist_update_unknown(bp, :instance_error)
        end
    end
  end

  def refresh_update_status(%Barkpark{} = bp, _opts), do: persist_update_unknown(bp, :not_live)

  # THE ARMING PROBE, read off the SIBLING of `"check"` (#12995). `apply_enabled`
  # reports the box's `Runner.enabled?/0` — the running BEAM's boot-frozen value,
  # which is the exact input its one-click-apply POST decides its 503
  # `feature_not_configured` from. Those bytes already arrived on every refresh;
  # the old match named only `"check"` and dropped them on the floor.
  #
  # THREE WORLDS, AND THE ABSENT KEY IS NOT `false`. A pre-#12995 box that is
  # genuinely armed sends no such key, so mapping absence to "unarmed" would make
  # it indistinguishable from a MEASURED unarmed box and put correctly-armed
  # boxes on the retro-arm worklist — the one outcome that would make this roster
  # worse than no roster. `nil` is the third state and the ONLY thing the last
  # clause can produce.
  #
  # FAIL-CLOSED ON SHAPE, like `check["state"]` above it: only the two literal
  # booleans are trusted into a word. A string "true", a 1, a null — anything a
  # weird instance might render — falls to `nil`/unmeasured rather than being
  # coerced into a verdict an operator would act on.
  defp arming_of(%{"apply_enabled" => true}), do: "armed"
  defp arming_of(%{"apply_enabled" => false}), do: "unarmed"
  defp arming_of(_body), do: nil

  # Mirror the instance's "check" verdict onto the row. A state outside the
  # whitelist is downgraded to "unknown" (fail-closed — never trust a weird
  # instance into a rendering state the SPA doesn't know).
  # THE LAST FAILED RUN, read off the sibling `failure` key (a box running the
  # failure report; `Barkpark.SelfUpdate.FailureReport`). Fail-closed on shape
  # like the arming probe: only a map with a phase is trusted, every field is
  # re-validated here, and the tail is re-scrubbed with the control plane's own
  # display scrubber and re-capped — the box already redacted it, and a second
  # pass costs nothing. `nil` = no failed run on file (a pre-feature box sends
  # no key; a box whose last run succeeded sends null).
  @last_failure_tail_lines 40
  @last_failure_line_bytes 400

  @doc false
  def last_failure_of(%{"failure" => %{"phase" => phase} = failure} = body)
      when is_binary(phase) do
    %{
      "phase" => word(phase),
      "source" => if(failure["source"] in ["deploy_status", "exit_code"], do: failure["source"]),
      "exit_code" => if(is_integer(failure["exit_code"]), do: failure["exit_code"]),
      "mode" => if(body["mode"] in ["self_update", "rollback"], do: body["mode"]),
      "finished_at" => string_field(body["finished_at"]),
      "tail" =>
        failure["tail"]
        |> List.wrap()
        |> Enum.filter(&is_binary/1)
        |> Enum.take(-@last_failure_tail_lines)
        |> Enum.map(&(&1 |> FailureCopy.raw() |> String.slice(0, @last_failure_line_bytes)))
    }
  end

  def last_failure_of(_body), do: nil

  defp word(phase) do
    if Regex.match?(~r/\A[a-z_]{1,32}\z/, phase), do: phase, else: "unknown"
  end

  defp persist_update_check(bp, check, arming, last_failure) do
    state =
      case check["state"] do
        s when is_binary(s) -> if s in Barkpark.update_states(), do: s, else: "unknown"
        _ -> "unknown"
      end

    bp
    |> Barkpark.update_status_changeset(%{
      update_state: state,
      update_running_release: string_field(check["running_release"]),
      update_latest_release: string_field(check["latest_release"]),
      update_checked_at: DateTime.utc_now(),
      # The box answered us on its own admin route: whatever it refused an hour
      # ago, it does not refuse now. A stale refusal must not survive a recovery.
      update_unavailable_reason: nil,
      # THE ARMING MEASUREMENT, and its OWN clock. `update_checked_at` above is
      # stamped on six unknown rungs that never read a body at all, so it cannot
      # say when the arming question was last actually ANSWERED. This one is
      # written on exactly one path — a decoded 200 — which is the only place an
      # answer exists (cch-w65: the clock records a check that was actually
      # made). Stamped even when `arming` is nil, because "we read a body and it
      # carried no arming" is itself a measurement (a pre-#12995 box) and is a
      # different fact from "we have never read one".
      apply_arming: arming,
      apply_arming_checked_at: DateTime.utc_now(),
      update_last_failure: last_failure
    })
    # FORCED, not cast: `cast` emits no change when the value already matches the
    # IN-MEMORY struct, and the caller may hold a struct read BEFORE the refusal
    # was persisted (the router's fire-and-forget kick, a retry on a struct
    # carried across calls). That would leave the accusation in the row while the
    # box is demonstrably answering. The clear is unconditional.
    |> Ecto.Changeset.force_change(:update_unavailable_reason, nil)
    # FORCED for the same reason, and honestly the same status: INSURANCE, not a
    # live path (charter D717 measured that all three callers hand this function
    # a freshly-read struct). The shape it covers is a struct whose in-memory
    # arming is already `nil` while the ROW still says "unarmed" — `cast` emits
    # no change there, so the UPDATE would omit the column and leave the stale
    # word standing on the roster while the box has stopped reporting arming at
    # all. Deleting this line reds exactly one test, and that test says in its
    # own body that it pins the insurance rather than a shape production
    # produces today.
    |> Ecto.Changeset.force_change(:apply_arming, arming)
    |> Repo.update()
    |> record_update_failure(bp, last_failure)
    |> auto_enqueue_on_unarmed(arming)
  end

  # A NEWLY observed failed run lands once on the box's event timeline
  # (`GET /v1/barkparks/:id/events`) as a `status` event, transition
  # `update_failed`. The hourly sweep re-reads the same failure every tick, so
  # it is recorded only when it differs from the row's previous failure (a
  # different run finishes at a different time). Best-effort: the mirror above
  # is already committed, and an event write failure never undoes it.
  defp record_update_failure({:ok, %Barkpark{} = updated} = ok, before, %{} = failure) do
    if failure != before.update_last_failure do
      _ =
        record_event(updated, "status", %{
          transition: "update_failed",
          phase: failure["phase"],
          source: failure["source"],
          exit_code: failure["exit_code"],
          mode: failure["mode"],
          finished_at: failure["finished_at"],
          tail: failure["tail"]
        })
    end

    ok
  rescue
    _ -> ok
  end

  defp record_update_failure(result, _before, _failure), do: result

  # isu-w5 (task-509f5fd02bc48f9c): a box that just MEASURED unarmed gets its
  # repair filed, not just recorded — `maybe_enqueue_enable_apply_job/1` gates on
  # consent (autoupdate_enabled, not suspended, has a host) and dedups via the
  # one-active-per-kind index, so the hourly sweep re-reporting the same box is
  # a no-op while a job is in flight. Best-effort: an enqueue failure must never
  # mask the measurement that was successfully persisted (same posture as the
  # rollout worker's 503 branch — a control-plane fault is retried next
  # measurement, not escalated). Return value passes through untouched, so every
  # `refresh_update_status/1` caller keeps its exact contract.
  defp auto_enqueue_on_unarmed({:ok, %Barkpark{} = bp} = ok, "unarmed") do
    case maybe_enqueue_enable_apply_job(bp) do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "enable-apply: #{bp.slug} measured unarmed but the auto-enqueue FAILED " <>
            "(#{inspect(reason)}) — will retry on the next unarmed measurement"
        )
    end

    ok
  end

  defp auto_enqueue_on_unarmed(result, _arming), do: result

  # Best-effort "unknown" landing for every failure mode — the row always
  # reflects that we asked and got no usable verdict, AND (cch-w58) WHICH
  # no-usable-verdict it was. The write itself is best-effort too (a
  # changeset/DB failure never masks the original reason), and every atom that
  # reaches here is in `Barkpark.update_unavailable_reasons/0`.
  #
  # THE CLOCK RECORDS A CHECK THAT WAS ACTUALLY MADE (cch-w65). Three of the
  # nine rungs return BEFORE any request is built — `:no_admin_token`,
  # `:decrypt_failed` and `:not_live` — so no bytes ever left this plane and
  # there is no check whose time could be recorded. Stamping one there is the
  # control plane inventing evidence about a box it never spoke to, and the
  # console shipped a client-side apology (`UPDATE_REFUSAL_UNCLOCKED`) to teach
  # the browser which three of nine server rungs to disbelieve.
  @unclocked_reasons [:no_admin_token, :decrypt_failed, :not_live]

  defp persist_update_unknown(bp, reason) do
    _ =
      bp
      |> Barkpark.update_status_changeset(update_unknown_attrs(reason))
      |> Repo.update()

    {:error, reason}
  end

  defp update_unknown_attrs(reason) do
    attrs = %{
      update_state: "unknown",
      update_running_release: nil,
      update_latest_release: nil,
      update_unavailable_reason: Atom.to_string(reason)
    }

    # OMITTED, never an explicit `nil` (charter D789). A box that answered
    # honestly an hour ago and has since lost its `url` still HAS a true
    # last-checked time; writing nil would erase it and trade one lie for
    # another. A never-checked row simply stays NULL, which every reader
    # already renders honestly (`digest_email.format_ts(nil) -> "never"`).
    if reason in @unclocked_reasons,
      do: attrs,
      else: Map.put(attrs, :update_checked_at, DateTime.utc_now())
  end

  defp string_field(v) when is_binary(v) and v != "", do: v
  defp string_field(_), do: nil

  @doc """
  Grade how far behind `main` the commit this box actually SERVES is, and
  persist the verdict into its own three columns (deploy-reliability W21).

  This is the control plane's OWN measurement, and it is deliberately not
  `update_state`: that column mirrors the box's release-tag self-grade, which
  reads `current` on a box 2,468 commits behind. The verdict comes from ONE
  unauthenticated GitHub compare call
  (`BarkparkCloud.GitHub.CommitDistance.verdict/2`).

  NEVER raises and ALWAYS writes: every failure mode — an empty/NULL
  `git_commit` (the agent is offline), an unknown sha (404), a rate-limit
  refusal (403), a transport error, an unconfigured client — lands
  `commit_ancestry: "unknown"` with `commit_distance: NULL`, never 0, plus a
  fresh `commit_distance_checked_at` so the row honestly says "we asked and got
  no usable answer". Returns `{:ok, bp}` on a persisted verdict of any rung, or
  `{:error, reason}` if the write itself failed.

  `update_state`, `update_checked_at` and every other column are untouched: the
  write goes through the narrow `Barkpark.commit_distance_changeset/2`.
  """
  @spec refresh_commit_distance(Barkpark.t(), keyword()) ::
          {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def refresh_commit_distance(%Barkpark{} = bp, opts \\ []) do
    %{ancestry: ancestry, distance: distance} = CommitDistance.verdict(bp.git_commit, opts)

    bp
    |> Barkpark.commit_distance_changeset(%{
      commit_ancestry: ancestry,
      commit_distance: distance,
      commit_distance_checked_at: DateTime.utc_now()
    })
    |> Repo.update()
  end

  @doc """
  Trigger a self-update RUN on a live instance: `POST <instance>/v1/admin/self-update`
  server-side with the stored admin token (never sent to the client), mirroring
  `mint_studio_link/1`.

  Returns `{:ok, http_status, decoded_body_map}` on ANY instance response — the
  instance's semantics travel intact to the router, which relays them (202
  started | 409 already_running | 503 feature_not_configured | 500
  runner_start_failed; a pre-feature instance 404s). An undecodable response
  body degrades to `%{}` (the status alone is the verdict). Errors mirror
  `mint_studio_link/1`'s atoms: `:not_live` (no `url` yet), `:no_admin_token`,
  `:decrypt_failed`, `:instance_error` (transport failure — no response at all).

  PIN HONESTY (isu-w5.2): a pinned instance (`pinned_release` set) is FROZEN on
  its version, so an unforced trigger returns `{:error, :pinned}` — the router
  relays that as 409 to the console Update button, telling the operator the box
  is pinned. `force: true` overrides (an explicit "yes, update the pinned box").
  The rollout worker never hits this — it already excludes pinned rows from its
  candidate query — but the interactive relay must not silently no-op a pin.

  PAUSE HONESTY: `bp cloud autoupdate pause` promises the instance "will not
  update until resumed", so a paused instance refuses an unforced trigger with
  `{:error, :paused}` exactly as a pin does. Before this clause the relay checked
  only the pin, and on 2026-10-27 at 16:23:33Z an unforced
  `barkpark.self_update_triggered` moved the paused `gyl` from 57e51415f to
  main's tip. `force: true` overrides the pause for that one run. The pin clause
  sits above this one, so a pinned and paused box still answers `:pinned`.

  IDENTITY REFUSAL (cch-w60-s4): a box whose last probe was refused
  (`update_unavailable_reason == "identity_refused"` — it answered our stored
  admin credential 401) returns `{:error, :identity_refused}` BEFORE the token
  is decrypted and before anything reaches the wire. A pinned AND refused box
  still returns `:pinned` on an unforced trigger (the pin clause matches
  above); `force: true` reaches the refusal. Both are terminal, and the wire is
  empty either way — only the word differs.
  """
  @spec trigger_self_update(Barkpark.t(), keyword()) ::
          {:ok, non_neg_integer(), map()}
          | {:error,
             :not_live
             | :no_admin_token
             | :decrypt_failed
             | :instance_error
             | :pinned
             | :paused
             | :identity_refused}
  def trigger_self_update(bp, opts \\ [])

  def trigger_self_update(%Barkpark{pinned_release: pin} = bp, opts)
      when is_binary(pin) and pin != "" do
    if Keyword.get(opts, :force, false) do
      do_trigger_self_update(bp)
    else
      {:error, :pinned}
    end
  end

  def trigger_self_update(%Barkpark{autoupdate_paused: true} = bp, opts) do
    if Keyword.get(opts, :force, false) do
      do_trigger_self_update(bp)
    else
      {:error, :paused}
    end
  end

  def trigger_self_update(bp, _opts), do: do_trigger_self_update(bp)

  defp do_trigger_self_update(bp),
    do: relay_admin_post(bp, "/v1/admin/self-update", self_update_body())

  @doc """
  The body of every self-update trigger (task-b4b2bb60b63e28ea): the control
  plane's own egress address(es) as `cloud_egress_ips`, so a box that
  self-updates backfills `BARKPARK_TRUSTED_PROXIES` exactly as a CD deploy does
  (deploy.yml passes `BARKPARK_CLOUD_EGRESS_IPS='<CP_HOST>'` to
  instance-deploy.sh; the self-update path had nothing to pass).

  Read from `config :barkpark_cloud, :cloud_egress_ips` (runtime env
  `BARKPARK_CLOUD_EGRESS_IPS` — the same name and value the provisioner env
  already carries). Sent ONLY when every entry is a bare IP: a CIDR, a hostname
  or a malformed entry sends nothing (`%{}`, the pre-change body), never a value
  the box's runtime.exs would refuse at boot. The box validates again.
  """
  @spec self_update_body() :: map()
  def self_update_body do
    raw = Application.get_env(:barkpark_cloud, :cloud_egress_ips)

    entries =
      if is_binary(raw),
        do: raw |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")),
        else: []

    if entries != [] and Enum.all?(entries, &bare_ip_address?/1),
      do: %{"cloud_egress_ips" => Enum.join(entries, ",")},
      else: %{}
  end

  defp bare_ip_address?(entry) do
    not String.contains?(entry, "/") and
      match?({:ok, _}, :inet.parse_strict_address(String.to_charlist(entry)))
  end

  @doc """
  Trigger a blue/green ROLLBACK run on a live instance: `POST
  <instance>/v1/admin/rollback` server-side with the stored admin token — the
  exact `trigger_self_update/2` relay seam (isu-w6).

  Returns `{:ok, http_status, decoded_body_map}` on ANY instance response —
  the instance's semantics travel intact to the router, which relays them
  (202 `{status:"started",target_sha}` | 409 no_previous_slot /
  already_running / not_supported | 503 feature_not_configured). Errors
  mirror `trigger_self_update/2`'s atoms: `:not_live`, `:no_admin_token`,
  `:decrypt_failed`, `:instance_error`.

  NO PIN PRECONDITION (isu-w6 D16) — the one deliberate difference from the
  update trigger: a pinned instance is NOT refused. Rollback RE-PINS by
  design (the router atomically writes `pinned_release = <instance-reported
  target_sha>` on 202), so the operator's explicit rollback wins over the
  stale pin. An unpinned rollback would be undone within one rollout tick —
  a lie.

  IDENTITY REFUSAL (cch-w60-s4): rollback rides the same shared POST seam, so a
  box that refuted our stored admin credential returns `{:error,
  :identity_refused}` with nothing on the wire — there is no pin clause above
  this trigger, so the refusal is the only verdict.
  """
  @spec trigger_rollback(Barkpark.t(), keyword()) ::
          {:ok, non_neg_integer(), map()}
          | {:error,
             :not_live
             | :no_admin_token
             | :decrypt_failed
             | :instance_error
             | :identity_refused}
  def trigger_rollback(bp, _opts \\ []), do: relay_admin_post(bp, "/v1/admin/rollback")

  # The shared instance-admin relay: reveal the stored admin token, POST `body`
  # (default: an empty object) to <instance_url><path>, hand back the instance's
  # verdict with its semantics intact (undecodable body degrades to %{} — the
  # status alone is the verdict). Both admin triggers ride this one seam.
  #
  # cch-w60-s4 — THE PLANE STOPS ASKING A REFUTED BOX TO EXECUTE. When the last
  # update probe was refused by the box itself (`update_unavailable_reason ==
  # "identity_refused"` — the box answered our stored admin credential 401), an
  # EXECUTE ask is spending a decrypted secret at an address that has already
  # told us the secret is wrong. Refuse here, ABOVE `relay_admin/4` — so the
  # refusal fires BEFORE `reveal_admin_token/1` and nothing reaches the wire.
  #
  # The guard sits on this shared POST seam (exactly two callers repo-wide, both
  # admin triggers, and it is `defp`) rather than on either trigger, so a third
  # admin trigger added later INHERITS the refusal instead of escaping it. It is
  # deliberately NOT on `relay_admin/4`: that seam also carries token mints, site
  # deploys and READS, and refusing a read because a WRITE credential was refuted
  # is a different doctrine call.
  #
  # ONE RUNG ONLY. The column is `:string` (`Barkpark` :224) with a nine-rung
  # whitelist, so the pattern is the literal STRING — an atom pattern would ship
  # a refusal that can never fire. `"forbidden"` (the box knows our token but
  # denies the route) is a DIFFERENT fact and is deliberately not matched here.
  defp relay_admin_post(bp, path, body \\ %{})

  defp relay_admin_post(%Barkpark{update_unavailable_reason: "identity_refused"}, _path, _body),
    do: {:error, :identity_refused}

  defp relay_admin_post(bp, path, body), do: relay_admin(bp, :post, path, body)

  @doc """
  The PUBLIC instance-admin relay (site-spawner D22/D29): reveal `bp`'s stored
  admin token and issue `method` `path` against it, carrying `body` (a map,
  JSON-encoded; `nil` sends no body).

  This is `relay_admin_post/2`'s generalization — the self-update / rollback
  triggers hard-coded `method: :post, body: "{}"`, which is precisely the shape
  that CANNOT mint a token or start a site deploy (both need argv). Same
  semantics, same transport seam (`:studio_link_http_client`, faked in test), so
  the instance's verdict travels intact: `{:ok, status, decoded_body}` on ANY
  instance response, or `{:error, :not_live | :no_admin_token | :decrypt_failed |
  :instance_error}`.

  Callers: `mint_public_read_token/5` (the scoped `/w/:ws/p/:proj/v1/tokens`
  mint) and `BarkparkCloud.Sites.BoxRelay.HTTP` (the `/v1/admin/site-deploy`
  drive + poll + rollback).
  """
  @spec relay_admin(Barkpark.t(), :get | :post | :put | :delete, String.t(), map() | nil) ::
          {:ok, non_neg_integer(), map()}
          | {:error, :not_live | :no_admin_token | :decrypt_failed | :instance_error}
  def relay_admin(bp, method, path, body \\ nil)

  # stw9 (charter D56): `:put` and `:delete` join the allowed verbs so webhook
  # HYGIENE is reachable at all — the box exposes `PUT /v1/webhooks/:dataset/:id`
  # and `DELETE /v1/webhooks/:dataset/:id` on the UNSCOPED admin block
  # (api/lib/barkpark_web/router.ex:1996-1997 — the scoped `/w/:ws/p/:proj` mirror
  # near :2373 declares the same verbs, but the CP calls the unscoped paths),
  # and without them the control plane could only ever CREATE rows: re-registration
  # duplicates (webhooks.name has no unique constraint) and a deleted site leaves an
  # ORPHAN endpoint that 404s every delivery until the box auto-disables it. The
  # transport already maps both (`BarkparkCloud.Billing.HttpClient.to_httpc/1` has
  # :put and :delete clauses), so this widens only the guard, not the seam.
  def relay_admin(%Barkpark{url: url} = bp, method, path, body)
      when is_binary(url) and url != "" and method in [:get, :post, :put, :delete] do
    case reveal_admin_token(bp) do
      {:ok, nil} ->
        {:error, :no_admin_token}

      :error ->
        {:error, :decrypt_failed}

      {:ok, admin_token} ->
        relay_with(url, method, path, body, admin_token)
    end
  end

  def relay_admin(_bp, _method, _path, _body), do: {:error, :not_live}

  @doc """
  site-spawner W8 (charter D74): relay a scoped instance READ with a
  CALLER-SUPPLIED bearer — the sibling of `relay_admin/4` for a credential the
  control plane is holding in hand rather than reading out of the row.

  Same transport, same `{:ok, status, decoded_body}` / `{:error, reason}`
  contract; the ONLY difference is whose token goes on the wire. There is no
  `:no_admin_token` / `:decrypt_failed` outcome here — the caller already has the
  plaintext — so a non-live box (or a blank bearer) is the single `:not_live`.

  WHY it cannot just be `relay_admin/4`: the site's own public-read token is
  CLAMPED (published + public-visibility, `Plugs.PublicRead` admits exactly
  `query/:ds/:type` and `doc/:ds/:type/:id`). An admin relay reports content the
  build's token cannot see, so a "verified" binding read over the admin token
  would be a NEW false green — a green preflight followed by an empty site. The
  only credential that can answer "what will the SITE see" is the site's own.

  Caller: the `POST /v1/sites` binding verification, which probes the just-minted
  read token over the SAME scoped route the build later fetches with
  (`Sites.Deploy` `scoped_api_url/2` + `BARKPARK_TOKEN`).
  """
  @spec relay_as(Barkpark.t(), :get | :post | :put | :delete, String.t(), String.t()) ::
          {:ok, non_neg_integer(), map()} | {:error, :not_live | :instance_error}
  def relay_as(bp, method, path, bearer)

  def relay_as(%Barkpark{url: url}, method, path, bearer)
      when is_binary(url) and url != "" and method in [:get, :post, :put, :delete] and
             is_binary(bearer) and bearer != "" do
    relay_with(url, method, path, nil, bearer)
  end

  def relay_as(_bp, _method, _path, _bearer), do: {:error, :not_live}

  # The shared body of `relay_admin/4` and `relay_as/4`: build the request against
  # the instance's base URL, send it over the `studio_link_http_client()` seam, and
  # keep the instance's own verdict intact. A body that is not a JSON OBJECT (or
  # not JSON at all) collapses to `%{}` — the status still travels, so a caller can
  # tell "the box answered 200 with something I cannot read" from "I never reached
  # the box".
  defp relay_with(url, method, path, body, bearer) do
    request = %{
      method: method,
      url: String.trim_trailing(url, "/") <> path,
      headers: instance_headers(bearer),
      body: encode_relay_body(body)
    }

    case studio_link_http_client().request(request) do
      {:ok, %{status: status, body: body}} when is_integer(status) ->
        case Jason.decode(body) do
          {:ok, %{} = decoded} -> {:ok, status, decoded}
          _ -> {:ok, status, %{}}
        end

      _ ->
        {:error, :instance_error}
    end
  end

  defp encode_relay_body(nil), do: ""
  defp encode_relay_body(body) when is_map(body), do: Jason.encode!(body)
  defp encode_relay_body(body) when is_binary(body), do: body

  @doc """
  site-spawner D29: mint a `public-read` content token on `bp` for the
  `workspace`/`project`/`dataset` triple a static site is bound to, over the
  instance's SCOPED token route (`POST /w/:ws/p/:proj/v1/tokens`) — the UNSCOPED
  `/v1/tokens` 404s, and scoping is what pins the token to one workspace's
  membership. The prod-proven precedent is `vercelMintReadToken`
  (internal/cli/vercel_cmd.go).

  The instance answers `{"token": "..."}`; the plaintext is returned to the
  caller, which hands it straight to `create_site/2` (Vault-encrypted at rest as
  `read_token_encrypted`, never persisted in the clear, never serialized back).
  It is a READ credential clamped to published + public-visibility content by the
  instance's `PublicRead` plug (charter D6) — the site build is the only consumer.

  `{:error, {:instance, status, body}}` on a non-2xx / token-less instance reply
  so the router can answer honestly (which box, which status) instead of minting
  a 201 ghost with no content binding.
  """
  @spec mint_public_read_token(Barkpark.t(), String.t(), String.t(), String.t(), String.t()) ::
          {:ok, String.t()}
          | {:error,
             :not_live
             | :no_admin_token
             | :decrypt_failed
             | :instance_error
             | {:instance, non_neg_integer(), map()}}
  def mint_public_read_token(%Barkpark{} = bp, workspace, project, dataset, label)
      when is_binary(workspace) and is_binary(project) and is_binary(dataset) do
    path = "/w/#{URI.encode(workspace)}/p/#{URI.encode(project)}/v1/tokens"
    body = %{label: label, permissions: ["public-read"], dataset: dataset}

    case relay_admin(bp, :post, path, body) do
      {:ok, status, %{"token" => token}}
      when status in 200..299 and is_binary(token) and token != "" ->
        {:ok, token}

      {:ok, status, decoded} ->
        {:error, {:instance, status, decoded}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  ## Fleet autoupdate (isu-w4) — the control plane's OPT-OUT auto-rollout. The
  ## isu-6 machinery above already (a) mirrors each instance's own `behind`
  ## verdict onto its row and (b) relays a self-update trigger server-side. W4
  ## adds the POLICY (who is eligible) and the CANDIDATE/IN-FLIGHT queries the
  ## AutoupdateRolloutWorker uses to walk the fleet ONE health-gated instance at
  ## a time: trigger a `behind` instance, wait until it settles `current` (or
  ## times out → contain), then advance. Autonomous by design — no human step —
  ## because a blessed release is what feeds it (release-curator, autonomous).

  @doc """
  Set an instance's autoupdate POLICY (team-facing): `autoupdate_enabled`
  (opt-out master, default true), `autoupdate_paused` (temporary hold),
  `pinned_release` (freeze on version). Narrow — can touch nothing else.
  """
  @spec set_autoupdate(Barkpark.t(), map()) :: {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def set_autoupdate(%Barkpark{} = bp, attrs) do
    bp |> Barkpark.autoupdate_changeset(attrs) |> Repo.update()
  end

  @doc """
  Set an instance's rollout CHANNEL ("prod" | "staging") — a PLATFORM-OPERATOR
  action (isu-w5.2), never team-facing: a tenant who could self-assign staging
  (then pause or sit behind) would hold `staging_gate_open?/0` closed and brake
  every prod-channel advancement fleet-wide. Narrow — can touch nothing else.
  """
  @spec set_channel(Barkpark.t(), binary()) :: {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def set_channel(%Barkpark{} = bp, channel) do
    bp |> Barkpark.channel_changeset(%{channel: channel}) |> Repo.update()
  end

  @doc """
  Contain an instance: pause its autoupdate (e.g. the rollout worker gave up on
  a wave that never settled). Idempotent; never raises on a normal row.
  """
  @spec pause_autoupdate(Barkpark.t()) :: {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def pause_autoupdate(%Barkpark{} = bp), do: set_autoupdate(bp, %{autoupdate_paused: true})

  @doc """
  The rollout's containment pause, WITH its record: pause `bp` and write a
  `barkpark.autoupdate_paused` audit row (nil actor — the rollout did it, not a
  person) in one transaction. The metadata says why: the box answered after the
  settle grace and still did not report `current`.

  Before this, the only trace was a Logger line. The team's audit trail showed
  its last `autoupdate_changed` (paused=false) beside a box that was paused, and
  nothing said who paused it or that a human must resume it.
  """
  @spec pause_autoupdate_unsettled(Barkpark.t(), pos_integer()) ::
          {:ok, Barkpark.t()} | {:error, term()}
  def pause_autoupdate_unsettled(%Barkpark{} = bp, grace_seconds) do
    BarkparkCloud.Accounts.audit(
      %{
        team_id: bp.team_id,
        actor_user_id: nil,
        action: "barkpark.autoupdate_paused",
        target_type: "barkpark",
        target_id: bp.id
      },
      fn -> pause_autoupdate(bp) end,
      fn _updated ->
        %{
          metadata: %{
            "name" => bp.name,
            "reason" => "did_not_settle",
            "update_state" => bp.update_state,
            "running_release" => bp.update_running_release,
            "latest_release" => bp.update_latest_release,
            "grace_seconds" => grace_seconds
          }
        }
      end
    )
  end

  @doc """
  Record — from the rollout's OWN 503 — that this box has not armed one-click
  apply, so `next_autoupdate_candidate/1` stops picking it.

  THIS IS THE NON-LATCHING TWIN OF `pause_autoupdate/1`, and the difference is
  the whole reason it exists. `autoupdate_paused` is a POLICY flag whose only
  `false` writer is a human PATCH; writing it from a machine-observed 503 turns
  a recoverable box condition into a permanent, human-gated one. `apply_arming`
  is a MEASUREMENT, and the hourly `UpdateStatusWorker` sweep re-measures it: the
  moment the operator sets `BARKPARK_SELF_UPDATE_APPLY=1` and restarts the box,
  its admin route answers `apply_enabled: true`, `refresh_update_status/1` writes
  `"armed"`, and the box re-enters the candidate set with nobody clearing
  anything.

  The 503 is an authoritative reading of the SAME fact the arming probe reads —
  the box's `Runner.enabled?/0`, which is what its one-click-apply handler
  decides its `feature_not_configured` 503 from — so writing `"unarmed"` here is
  a measurement, not an inference. It carries `apply_arming_checked_at` for the
  same reason the probe does: an operator needs to know WHEN the fact was last
  established, and this writer establishes it off a POST rather than the GET.

  Deliberately writes ONLY the two arming columns — it must not touch
  `update_state` (the box's `behind` verdict is unchanged by its refusal to
  apply) and it must not touch any autoupdate policy column.

  isu-w5 (task-509f5fd02bc48f9c): recording is no longer the end of the story —
  the same unarmed measurement auto-files the repair
  (`maybe_enqueue_enable_apply_job/1`, consent-gated + deduped), so a box on
  autoupdate that answers 503 gets ARMED by the provisioner instead of sitting
  on the retro-arm worklist waiting for a human. Best-effort: an enqueue failure
  never masks the successfully-persisted measurement.
  """
  @spec record_apply_unarmed(Barkpark.t()) :: {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def record_apply_unarmed(%Barkpark{} = bp) do
    bp
    |> Barkpark.update_status_changeset(%{
      apply_arming: "unarmed",
      apply_arming_checked_at: DateTime.utc_now()
    })
    |> Repo.update()
    |> auto_enqueue_on_unarmed("unarmed")
  end

  @doc """
  The RETRO-ARM WORKLIST: every box that autoupdate is supposed to reach and that
  has been MEASURED unarmed. Slug order (stable, so an operator can diff two runs).

  This is the pre-bless readiness read. Blessing a release while this list is
  non-empty means the rollout will walk straight into a 503 on each named box —
  which before `record_apply_unarmed/1` latched them off autoupdate for good, and
  which even now means the release simply cannot land there until somebody arms
  them. A caller that gates a bless on this SHOULD refuse, or at minimum name
  every row, rather than reporting a count.

  MEASURED-unarmed ONLY. A `nil` (unmeasured) box is NOT on this list — it may
  well be armed, and padding a readiness refusal with boxes nobody has asked
  would make the list unactionable, which is worse than no list.

  `autoupdate_paused` is deliberately NOT filtered out. A box already paused is
  the WORST case, not an excluded one: it is both unarmed and latched off, so it
  needs the arming AND the human resume, and an operator reading this list to
  prepare a bless must see it.
  """
  @spec unarmed_autoupdate_boxes() :: [Barkpark.t()]
  def unarmed_autoupdate_boxes do
    from(b in Barkpark,
      where: not is_nil(b.host) and b.host != "",
      where: b.suspended == false,
      where: b.autoupdate_enabled == true,
      where: is_nil(b.pinned_release),
      where: b.apply_arming == "unarmed",
      order_by: [asc: b.slug]
    )
    |> Repo.all()
  end

  @doc """
  Instances with a self-update currently IN FLIGHT — the rollout worker stamped
  `autoupdate_triggered_at` and is waiting for them to settle `current`. The
  staged rollout refuses to start a new instance while this list is non-empty
  (serial, health-gated). Oldest trigger first.
  """
  @spec autoupdate_in_flight() :: [Barkpark.t()]
  def autoupdate_in_flight do
    autoupdate_in_flight_query()
    |> order_by([b], asc: b.autoupdate_triggered_at)
    |> Repo.all()
  end

  # The IN-FLIGHT predicate, shared by the list the rollout worker walks and the
  # `in_flight` counter the operator route reports. One predicate, two consumers:
  # a counter that re-typed this `where` beside the list would be a SECOND
  # definition of in-flight-ness, free to drift from the gate it claims to
  # measure.
  defp autoupdate_in_flight_query do
    from(b in Barkpark, where: not is_nil(b.autoupdate_triggered_at))
  end

  @doc """
  The NEXT instance eligible for an autoupdate, or nil. Eligible = live (`host`
  set) · not billing-suspended · reporting `behind` · `autoupdate_enabled` · not
  paused · not pinned · not already in flight · not MEASURED-unarmed. Oldest-behind
  first (a stable, fair order), so the rollout drains the most-stale instances
  first.

  With a `channel` ("prod" | "staging") the pick is confined to that channel —
  the canary-gated rollout (isu-w5.2) advances staging boxes before prod. With
  the default `nil`, the pick spans all channels.

  THE ARMING DISQUALIFICATION, AND WHY IT IS A DISQUALIFICATION AND NOT A PAUSE.
  A box whose `apply_arming` reads `"unarmed"` will answer the rollout's trigger
  POST with a 503 — that is the same `Runner.enabled?/0` false the arming probe
  already measured. Before this clause the worker's only answer to that 503 was
  `pause_autoupdate/1`, a flag NO code path clears (its sole `false` writer is a
  human PATCH on `/v1/barkparks/:id/autoupdate`), so a fleet-wide rollout against
  unarmed boxes latched every one of them off autoupdate permanently.

  The clause cannot simply be dropped from the 503 branch, because
  `order_by: update_checked_at` would re-pick the same unarmed box every tick
  forever and nothing else would ever advance. DISQUALIFYING it here is what
  makes a non-pausing 503 branch safe: the box leaves the candidate set without
  any flag a human must later clear, and it RE-ENTERS on its own the moment the
  hourly `UpdateStatusWorker` sweep reads `apply_enabled: true` off its admin
  route and `refresh_update_status/1` writes `apply_arming: "armed"` back. Entry
  and exit are both automatic; that is the whole point.

  `nil` IS NOT `"unarmed"`. The unmeasured third state (a pre-#12995 box, or one
  no sweep has read yet) stays ELIGIBLE — those boxes may well be armed, and
  disqualifying them would wedge the rollout for exactly the fleet this feature
  was built to serve. Note the explicit `is_nil/1` arm: SQL's `!=` is NULL, not
  true, on a NULL column, so `b.apply_arming != "unarmed"` ALONE would silently
  exclude every unmeasured box — the wedge this clause exists to avoid.
  """
  @spec next_autoupdate_candidate(nil | binary()) :: Barkpark.t() | nil
  def next_autoupdate_candidate(channel \\ nil) do
    autoupdate_candidate_query()
    |> order_by([b], asc: b.update_checked_at)
    |> limit(1)
    |> maybe_filter_channel(channel)
    |> Repo.one()
  end

  # The ELIGIBILITY predicate itself, with no order and no limit — the set
  # `next_autoupdate_candidate/1` takes the head of, and the set the `eligible`
  # counter counts. The docstring above is the contract for BOTH; the counter
  # deliberately does not restate it, because a counter that re-typed these eight
  # `where` clauses would be a second definition of eligibility and would drift
  # from the rollout it claims to gauge (the operator would then read a number
  # about a policy that is not the one running).
  defp autoupdate_candidate_query do
    from(b in Barkpark,
      where: not is_nil(b.host) and b.host != "",
      where: b.suspended == false,
      where: b.update_state == "behind",
      where: b.autoupdate_enabled == true,
      where: b.autoupdate_paused == false,
      where: is_nil(b.pinned_release),
      where: is_nil(b.autoupdate_triggered_at),
      where: is_nil(b.apply_arming) or b.apply_arming != "unarmed"
    )
  end

  defp maybe_filter_channel(query, nil), do: query
  defp maybe_filter_channel(query, channel), do: where(query, [b], b.channel == ^channel)

  @doc """
  The fleet ROLLOUT GAUGE: `%{eligible:, behind:, in_flight:}` — the three
  counters `GET /v1/admin/autoupdate` (and its `/v1/operator/autoupdate` twin)
  report alongside the `halted` lever, and the three `bp cloud autoupdate status`
  prints. Until task-0f05a5f719493b5f nothing anywhere computed them: the routes
  emitted `halted` alone, the Go `RolloutState` nil-guarded the three absent
  pointers, and the gauge read blank on every control plane that has ever run.

  Each counter is defined ONCE, off the same query the rollout itself runs, and
  each means a different thing — the spread between them is the whole point:

    * `in_flight` — instances the rollout has TRIGGERED and is waiting to settle
      (`autoupdate_triggered_at` stamped). Same predicate as
      `autoupdate_in_flight/0`, which is the serial-of-1 gate: non-zero here is
      exactly why `eligible` is not advancing.
    * `eligible` — instances the policy would update RIGHT NOW: the full set
      `next_autoupdate_candidate/1` takes its head from, unordered and unlimited
      and across every channel. Note it EXCLUDES in-flight boxes (the candidate
      predicate requires `autoupdate_triggered_at` to be nil), so `eligible` is
      the queue still to be started, never the work in progress.
    * `behind` — instances whose OWN last verdict is `behind`, over the same live
      managed fleet frame (`host` set, not billing-suspended). This is drift, not
      policy: a box that is pinned, paused, opted out, measured-unarmed or
      already in flight still counts here. So `eligible <= behind` always holds
      by construction, and the GAP is the operator's real question — "the fleet
      is 9 behind but the rollout would only move 2" is the sentence a blank
      gauge could never say.

  WHAT `behind` DELIBERATELY DOES NOT COUNT: an instance on `update_state`
  `"unknown"` — a box the control plane could not read. Unmeasured is not behind,
  and folding it in would put a reachability failure into a drift number where
  nobody could tell the two apart. Such a box is invisible to this gauge by
  design; `unarmed_autoupdate_boxes/0` and the fleet roll-up are where an
  operator sees non-answering instances.
  """
  @spec autoupdate_rollout_counts() :: %{
          eligible: non_neg_integer(),
          behind: non_neg_integer(),
          in_flight: non_neg_integer()
        }
  def autoupdate_rollout_counts do
    %{
      eligible: Repo.aggregate(autoupdate_candidate_query(), :count),
      behind: Repo.aggregate(autoupdate_behind_query(), :count),
      in_flight: Repo.aggregate(autoupdate_in_flight_query(), :count)
    }
  end

  # DRIFT, over the same live managed frame as eligibility: an instance whose own
  # last verdict says it is not on the blessed release. No policy clauses — those
  # are what make `eligible` smaller, and keeping them out of here is what makes
  # the two numbers worth printing side by side.
  defp autoupdate_behind_query do
    from(b in Barkpark,
      where: not is_nil(b.host) and b.host != "",
      where: b.suspended == false,
      where: b.update_state == "behind"
    )
  end

  @doc """
  Is the canary staging gate GREEN — i.e. may prod-channel boxes advance?
  (isu-w5.2). Fails OPEN: when NO staging-channel box is registered
  (staging.barkpark.cloud does not exist yet), prod advances normally. When
  staging boxes DO exist, the gate opens only once at least one of them has
  settled `current` on the latest release (`update_state == "current"` and
  `update_running_release == update_latest_release`). A staging box that is
  behind, in-flight, or paused-after-failure leaves the gate closed — it blocks
  every prod advancement until the canary proves the release clean.
  """
  @spec staging_gate_open?() :: boolean()
  def staging_gate_open? do
    staging = from(b in Barkpark, where: b.channel == "staging") |> Repo.all()

    case staging do
      [] ->
        true

      boxes ->
        Enum.any?(boxes, fn b ->
          b.update_state == "current" and not is_nil(b.update_running_release) and
            b.update_running_release == b.update_latest_release
        end)
    end
  end

  @doc """
  Is the fleet-wide autoupdate kill switch engaged? (isu-w5.2). When `true` the
  rollout worker performs settle bookkeeping but ADVANCES no new instance until
  an operator resumes. Reads-or-defaults the single `fleet_settings` row — an
  unseeded fleet is NOT halted.
  """
  @spec autoupdate_halted?() :: boolean()
  def autoupdate_halted? do
    fleet_settings().autoupdate_halted
  end

  @doc """
  The halt and why, from one read: `halted_reason` is set when the rollout stopped
  by itself, and nil when a person halted it.
  """
  @spec autoupdate_halt(FleetSettings.t()) :: %{
          halted: boolean(),
          halted_reason: String.t() | nil
        }
  def autoupdate_halt(settings \\ fleet_settings()) do
    halted = settings.autoupdate_halted
    %{halted: halted, halted_reason: if(halted, do: settings.autoupdate_halted_reason)}
  end

  @doc """
  Mark the server `pick` returns as in flight, before anybody asks it anything.
  `{:ok, nil}` when there is none, when the rollout is halted, or when another
  server is in flight. Under the lock on the settings, so of two rounds one gets a
  server, and a halt that is being stored counts.
  """
  @spec start_autoupdate((-> Barkpark.t() | nil)) :: {:ok, Barkpark.t() | nil} | {:error, term()}
  def start_autoupdate(pick) when is_function(pick, 0) do
    Repo.transaction(fn ->
      with %{autoupdate_halted: false} <- lock_fleet_settings(),
           [] <- autoupdate_in_flight(),
           %Barkpark{} = bp <- pick.() do
        case mark_autoupdate_triggered(bp) do
          {:ok, marked} -> marked
          {:error, why} -> Repo.rollback(why)
        end
      else
        _ -> nil
      end
    end)
  end

  @doc """
  Stop the rollout because a server did not get to the new version. `reason` is
  what the person who resumes it reads. A halt that is already there stays as it
  is, with its reason: `:already_halted`. Only `set_autoupdate_halted(false)`, a
  person's act, starts the rollout again.
  """
  @spec stop_autoupdate(String.t()) :: :stopped | :already_halted
  def stop_autoupdate(reason) when is_binary(reason) do
    {:ok, result} =
      Repo.transaction(fn ->
        case lock_fleet_settings() do
          %{autoupdate_halted: true} ->
            :already_halted

          settings ->
            write_halt!(settings, true, reason)
            :stopped
        end
      end)

    result
  end

  @doc """
  `stop_autoupdate/1` at the server `bp`, which is let go: in one transaction it is
  no longer in flight and, with `pause: grace_seconds`, paused. Nothing of it is
  stored when any of it fails, or when the rollout was halted already; `bp` is then
  still in flight and holds the next one back.
  """
  @spec stop_autoupdate_at(Barkpark.t(), String.t(), keyword()) :: :stopped | :already_halted
  def stop_autoupdate_at(%Barkpark{} = bp, reason, opts \\ []) do
    {:ok, result} =
      Repo.transaction(fn ->
        with :stopped <- stop_autoupdate(reason) do
          if grace = opts[:pause], do: {:ok, _} = pause_autoupdate_unsettled(bp, grace)
          {:ok, _} = clear_autoupdate_triggered(bp)
          :stopped
        end
      end)

    result
  end

  @doc """
  Set (persist) the fleet-wide autoupdate kill switch. Returns the persisted row.
  Halting a rollout that has stopped by itself keeps its reason; every other change
  leaves none.
  """
  @spec set_autoupdate_halted(boolean()) :: {:ok, FleetSettings.t()} | {:error, term()}
  def set_autoupdate_halted(halted) when is_boolean(halted) do
    Repo.transaction(fn ->
      case lock_fleet_settings() do
        %{autoupdate_halted: true} = settings when halted -> settings
        settings -> write_halt!(settings, halted, nil)
      end
    end)
  end

  defp write_halt!(settings, halted, reason) do
    settings
    |> FleetSettings.changeset(%{autoupdate_halted: halted, autoupdate_halted_reason: reason})
    |> Repo.update!()
  end

  # The one row, locked until the transaction ends.
  defp lock_fleet_settings do
    one = from(f in FleetSettings, lock: "FOR UPDATE")

    Repo.one(one) ||
      (
        Repo.insert!(%FleetSettings{}, on_conflict: :nothing)
        Repo.one!(one)
      )
  end

  # The single fleet_settings row, or an unpersisted default (autoupdate_halted
  # false) when the fleet has never toggled it — so reads never need a seed.
  defp fleet_settings do
    Repo.one(from(f in FleetSettings, limit: 1)) || %FleetSettings{autoupdate_halted: false}
  end

  @doc "Stamp an instance as in-flight (a self-update was just triggered for it)."
  @spec mark_autoupdate_triggered(Barkpark.t()) ::
          {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def mark_autoupdate_triggered(%Barkpark{} = bp) do
    bp
    |> Barkpark.autoupdate_trigger_changeset(%{
      autoupdate_triggered_at: DateTime.utc_now(),
      # Kept only when it tells the new version from the one that runs now.
      autoupdate_asked_release:
        if(bp.update_latest_release != bp.update_running_release, do: bp.update_latest_release)
    })
    |> Repo.update()
  end

  @doc "Clear the in-flight marker (the instance settled, or the wave was reaped)."
  @spec clear_autoupdate_triggered(Barkpark.t()) ::
          {:ok, Barkpark.t()} | {:error, Ecto.Changeset.t()}
  def clear_autoupdate_triggered(%Barkpark{} = bp) do
    bp
    |> Barkpark.autoupdate_trigger_changeset(%{
      autoupdate_triggered_at: nil,
      autoupdate_asked_release: nil
    })
    |> Repo.update()
  end

  ## Agent tokens

  @doc """
  Mint a revocable agent token for `barkpark` with `scope`. Returns
  `{:ok, plaintext, %AgentToken{}}` — the PLAINTEXT is shown ONCE here and never
  stored; only its SHA-256 hash is persisted.

  Single-active-token-per-scope invariant: minting SUPERSEDES the barkpark's
  prior live tokens of the SAME `scope`, revoking them in the SAME transaction as
  the new insert. S12c re-mints a `"report"` token on EVERY provision claim /
  stale-reclaim (web/router.ex `put_agent_token`), so without this the
  `agent_tokens` table grows an unbounded trail of never-revoked rows per box and
  a superseded credential stays valid. Revoke-then-insert is atomic: a crash can
  never leave the box with zero live tokens (old revoked, new never written) nor
  two (both live).

  `opts`:
    * `:expires_at` — a `DateTime` after which the token is invalid (default: no
      expiry).

  RULING (task-940e49f7300a8d1b, recorded after an independent review of PR
  #13251): `scope` is NOT an authorization boundary today — see the ruling on
  `verify_agent_token/1` below for why, and read that doc before minting a
  scope you intend to be narrower than the box's full agent surface. It WILL
  NOT be.

  Accumulation, decided in writing: minting a NEW scope for a barkpark does
  NOT revoke that barkpark's LIVE tokens of OTHER scopes (only same-scope
  supersession is atomic here) — `router_agent_runtime_test.exs` pins this as
  deliberate ("DISTINCT scope — mint_agent_token now supersedes a box's prior
  same-scope [token only]"), so two live differently-scoped tokens coexisting
  is intended, not a bug. It is ACCEPTABLE to leave as-is because, as of this
  ruling, exactly ONE scope ("report") is ever minted by production code
  (`web/router.ex`'s `put_agent_token`/`claim_json`) — there is no live
  accumulation happening today, only a latent risk. A future caller that mints
  a genuinely distinct scope for a box that already holds a live "report"
  token is RESPONSIBLE for one of: reusing "report", explicitly revoking the
  token(s) it means to replace via `revoke_agent_token/1`, or accepting that
  the box now presents multiple live credentials and designing for it
  on purpose. `AgentRetentionWorker` already bounds every DEAD token's
  lifetime (30-day grace past `revoked_at`/`expires_at`) — the open edge is
  LIVE, never-revoked, never-expired tokens of a scope nothing mints anymore,
  which today can only arise by hand (there is no such production caller).
  """
  @spec mint_agent_token(Barkpark.t() | binary(), String.t(), keyword()) ::
          {:ok, binary(), AgentToken.t()} | {:error, Ecto.Changeset.t()}
  def mint_agent_token(barkpark, scope, opts \\ []) do
    plaintext = generate_token()
    bp_id = barkpark_id(barkpark)
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)

    attrs = %{
      barkpark_id: bp_id,
      scope: scope,
      token_hash: AgentToken.hash_token(plaintext),
      expires_at: Keyword.get(opts, :expires_at)
    }

    Repo.transaction(fn ->
      # Revoke the barkpark's prior LIVE (never-revoked) same-scope tokens before
      # the new one lands, so exactly one active token of this scope survives.
      from(t in AgentToken,
        where: t.barkpark_id == ^bp_id and t.scope == ^scope and is_nil(t.revoked_at)
      )
      |> Repo.update_all(set: [revoked_at: now, updated_at: now])

      case %AgentToken{} |> AgentToken.changeset(attrs) |> Repo.insert() do
        {:ok, token} -> token
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
    |> case do
      {:ok, token} -> {:ok, plaintext, token}
      {:error, changeset} -> {:error, changeset}
    end
  end

  @doc """
  Verify a presented `plaintext` agent token. Returns the owning `%Barkpark{}`
  when the token exists, is not revoked, and is not past `expires_at`; otherwise
  `nil`. Lookup is by hash — the plaintext is never stored to compare against.

  RULING (task-940e49f7300a8d1b, recorded after an independent review of PR
  #13251): this check is DELIBERATELY scope-blind — it filters hash, revoked,
  and expiry, and NEVER reads `scope`. Any live token for `barkpark` opens
  EVERY route behind `Auth.require_agent/2` for that box, regardless of the
  scope it was minted with. That is unchanged by this ruling; it is the
  finding this ruling accepts.

  Why NOT enforced: as of this ruling, `require_agent` gates
  `/v1/agent/*` (beat/space/commands/results), `/v1/builder/*`
  (jpf-w1-builder-identity), and `/v1/builder/sites/:id/env` — and every one
  of those routes is opened, in production, by the SAME single "report"-scope
  token the box mints at claim time and keeps on disk
  (`/etc/barkpark/agent.token`). There is no existing route→scope requirement
  matrix anywhere in this codebase to enforce; test suites mint whatever scope
  string is convenient ("runtime", "deploy", "report:health", …) because
  nothing reads it. Inventing a scoping scheme now, with no route that has
  ever needed one, would inject an untested authorization model rather than
  close a real gap — and could silently break the one production path (a
  "report" token failing a builder or agent-runtime check it has always
  passed) for zero measured benefit.

  Why ACCEPTABLE to leave scope-blind: `barkpark_id` is still the real
  boundary — every route re-derives `conn.assigns.current_barkpark` from the
  verified token and scopes its query to that barkpark alone
  (jpf-w1-builder-identity's box-scoping tests), so the worst case of this
  gap is intra-box privilege flattening (one box's own live token can reach
  every route that box's disk already has secrets for), never cross-tenant.

  The loaded-gun edge, stated plainly for the next person who reaches for
  `scope` as a control: a future mint of a WEAKER scope — intended to open
  fewer routes than the box's full agent surface — will NOT be narrowed by
  this function. If that need arrives, it must be built here (a route-level
  or plug-level allow-list checked against `scope`), not assumed to already
  exist. Until then, `scope` is descriptive metadata (which flow minted this
  token, for audit/debugging), not an authorization control — treat it as
  the former in any UI or log that surfaces it, never claim it as the latter.
  """
  @spec verify_agent_token(binary()) :: Barkpark.t() | nil
  def verify_agent_token(plaintext) when is_binary(plaintext) do
    hash = AgentToken.hash_token(plaintext)
    now = DateTime.utc_now()

    query =
      from t in AgentToken,
        where: t.token_hash == ^hash,
        where: is_nil(t.revoked_at),
        where: is_nil(t.expires_at) or t.expires_at > ^now

    case Repo.one(query) do
      %AgentToken{barkpark_id: barkpark_id} -> Repo.get(Barkpark, barkpark_id)
      nil -> nil
    end
  end

  @doc """
  Revoke an agent token (idempotent). Accepts the `%AgentToken{}` struct or its
  plaintext. Stamps `revoked_at`; a revoked token never verifies again. Returns
  `{:ok, %AgentToken{}}`, or `{:error, :not_found}` when a plaintext matches no
  live token.

  RULING (one-way-state census; template PR #13474 / #13551, the
  `autoupdate_paused` latch): REVOKING AN AGENT TOKEN IS UNRECOVERABLE WITHOUT
  RE-PROVISIONING THE BOX. Nothing in this repository clears `revoked_at` on an
  `AgentToken` — the only way a box gets a live one is `mint_agent_token/3` via
  `put_agent_token/2` inside a provision or resurrect claim, and both of those
  routes sit behind `Auth.require_worker` (the shared platform WORKER_TOKEN).
  The SUPPORT claim is deliberately NOT a minter (see
  `Web.Router.support_provision_claim_json/2`): the support worker has no field
  to receive the plaintext, so minting there only recorded a handover that never
  happened. There is no rotate route and no re-mint route at any auth level.
  The recovery cannot be automated even in principle: the only channel able to
  deliver a fresh token is the provision claim, and the box's own live channel is
  authenticated by the very token being revoked. The box keeps retrying the dead
  token forever, and after `AgentRetentionWorker`'s 30-day grace the row is
  deleted, erasing the evidence.

  So this is deliberately the ONLY agent-token revoker, and it is deliberately
  SINGULAR. A bulk sibling — `revoke_all_agent_tokens_for_user/1`, wired into
  `Accounts.update_user_password/4` and `reset_password_by_token/2` — used to
  exist and was removed: a routine password rotation by ANY member of ANY team
  (a role-blind join over `list_user_teams/1`) silently killed the agent token of
  every box those teams owned, taking down the health beat, `/v1/agent/*` and
  every `/v1/builder/*` route, with no surface saying why and no way back short
  of a re-provision. It also protected nothing — an agent-token plaintext is
  emitted to exactly one audience (a WORKER_TOKEN holder), never through a
  user-authenticated route, so an attacker holding the user's password never had
  it to lose.

  Before wiring this function to ANY automatic trigger, answer the question that
  matters for a one-way state: what clears it, and can that clearer run without a
  human? Here the answer is "a re-provision, and no." Reach for it only for a
  genuine single-box compromise, where destroying the box's credential is the
  point and the re-provision is accepted cost.
  """
  @spec revoke_agent_token(AgentToken.t() | binary()) ::
          {:ok, AgentToken.t()} | {:error, :not_found | Ecto.Changeset.t()}
  def revoke_agent_token(%AgentToken{} = token) do
    token
    |> Ecto.Changeset.change(revoked_at: DateTime.truncate(DateTime.utc_now(), :microsecond))
    |> Repo.update()
  end

  def revoke_agent_token(plaintext) when is_binary(plaintext) do
    hash = AgentToken.hash_token(plaintext)

    case Repo.get_by(AgentToken, token_hash: hash) do
      %AgentToken{} = token -> revoke_agent_token(token)
      nil -> {:error, :not_found}
    end
  end

  @doc """
  THE DISARMED-BOX CENSUS: every Barkpark holding NO live (unrevoked, unexpired)
  agent token, newest-revocation first. Read-only; it writes nothing and heals
  nothing.

  WHY THIS EXISTS (task-5cc3689cb0ab6637, the companion to the mass-revoke fix
  that removed `revoke_all_agent_tokens_for_user/1` — see the RULING on
  `revoke_agent_token/1` above). A box in this state looks HEALTHY in every
  other projection: the row is intact, `suspended` is false,
  `autoupdate_enabled` is true. It simply stops beating, and the only symptom
  is `agent_status` drifting to "offline" via `StalenessWorker` — which is
  indistinguishable from a host that is genuinely down. Nothing anywhere
  answered "is this box DISARMED or is it DOWN?", so an operator diagnosing it
  had no reason to suspect a credential rather than a machine.

  IT IS URGENT RATHER THAN NICE because `AgentRetentionWorker` prunes tokens 30
  days past `revoked_at`. Once those rows are deleted the evidence that a box
  was disarmed — as opposed to broken — is gone, and the population becomes
  unanswerable even as a question.

  LIVENESS IS THE SAME PREDICATE `verify_agent_token/1` APPLIES, and
  deliberately so: `is_nil(revoked_at) and (is_nil(expires_at) or expires_at >
  now)`. A box whose only token EXPIRED is just as dark as one whose token was
  revoked — the agent presents it, `verify_agent_token/1` returns nil, every
  `/v1/agent/*` and `/v1/builder/*` route 401s — so an expired-but-unrevoked
  token counts as NOT live here. If these two predicates ever diverge this
  census starts lying in the direction that hides boxes.

  THE `t.id` NULL-GUARD IS LOAD-BEARING. This is a LEFT JOIN, so a barkpark
  with zero tokens still produces one row whose token columns are all NULL —
  and `is_nil(revoked_at) and is_nil(expires_at)` is TRUE of that phantom row.
  Without `not is_nil(t.id)` inside the live-count filter, every never-minted
  box would count ONE live token and the census would report exactly the
  opposite of its name.

  EACH ROW CARRIES WHAT AN OPERATOR NEEDS TO ACT, not just an id:
  `agent_status` and `suspended` (is this box even supposed to be beating?),
  `token_count` and `revoked_token_count` and `last_revoked_at` — which is what
  tells DISARMED (was armed, revoked at T) from NEVER ARMED (no token ever
  minted), the distinction the 30-day prune is about to erase.

  There is NO automatic re-mint here and none is constructible: the only channel
  that can deliver a fresh agent token is the provision claim, and the box's own
  live channel is authenticated by the token it no longer has. See the RULING on
  `revoke_agent_token/1`.
  """
  @spec barkparks_without_live_agent_token() :: [map()]
  def barkparks_without_live_agent_token do
    now = DateTime.utc_now()

    from(b in Barkpark,
      left_join: t in AgentToken,
      on: t.barkpark_id == b.id,
      group_by: b.id,
      having:
        count(
          fragment(
            "CASE WHEN ? IS NOT NULL AND ? IS NULL AND (? IS NULL OR ? > ?) THEN 1 END",
            t.id,
            t.revoked_at,
            t.expires_at,
            t.expires_at,
            ^now
          )
        ) == 0,
      order_by: [desc_nulls_last: max(t.revoked_at), asc: b.slug],
      select: %{
        id: b.id,
        slug: b.slug,
        name: b.name,
        team_id: b.team_id,
        agent_status: b.agent_status,
        suspended: b.suspended,
        last_seen_at: b.last_seen_at,
        inserted_at: b.inserted_at,
        token_count: count(t.id),
        revoked_token_count: count(fragment("CASE WHEN ? IS NOT NULL THEN 1 END", t.revoked_at)),
        last_revoked_at: max(t.revoked_at)
      }
    )
    |> Repo.all()
  end

  ## Sites — hosted websites running co-located with a Barkpark.

  @doc """
  Create a Site under `barkpark`. The Site's `team_id` is taken from the
  Barkpark — sites can never belong to a different team than their box.

  site-spawner W1: a plaintext `:read_token` (the public-read-scoped content
  token a static build fetches with) is Vault-encrypted here and stored ONLY as
  `read_token_encrypted` ciphertext — the plaintext never touches the DB, exactly
  like the env blob. `kind` + the `bootstrap_*` dataset triple pass straight
  through the changeset.

  THE CREATE DOOR IS A CLAIM DOOR. `attrs.domains` goes straight into the
  changeset, so this path never calls `add_site_domain/2` and therefore ran NO
  collision test at all until `first_claimed_domain/2` was added below — not the
  site-vs-site one, and never the `custom_host` one. It now runs the same
  `hostname_claimed?/2` leaf the attach door runs; a domain already claimed
  anywhere in the hostname namespace fails the whole create with
  `{:error, :domain_taken}` (→ 409) and writes no row.

  Returns `{:ok, %Site{}}`, `{:error, :domain_taken}`, or
  `{:error, %Ecto.Changeset{}}`.
  """
  @spec create_site(Barkpark.t(), map()) ::
          {:ok, Site.t()} | {:error, :domain_taken} | {:error, Ecto.Changeset.t()}
  def create_site(%Barkpark{} = barkpark, attrs) do
    # site-spawner W5 (charter D47): mint the per-site content-publish webhook
    # secret BEFORE the insert so its ciphertext lands on the row; the plaintext is
    # carried out here to register on the box AFTER the row exists (the receiver URL
    # needs the site id). A container / unbound site mints nothing.
    {content_secret, attrs} = maybe_mint_content_secret(attrs)

    # AUTHORITATIVE tenant identity: a Site's box (`barkpark_id`) and team
    # (`team_id`) are derived from the `%Barkpark{}` argument, NEVER from caller
    # attrs. Map.put (not put_new) so a client-supplied `:barkpark_id`/`:team_id`
    # in attrs can never win — the safety lives in THIS context fn, not in the
    # router's fixed-allowlist. Mirrors put_team_id/2 (:5328) and
    # create_deployment's `Map.put(attrs, :site_id, ...)`. String-key variants are
    # dropped first so a stray `"barkpark_id"` cannot both survive and collide with
    # the atom key (a mixed-key changeset cast would raise).
    prepared =
      attrs
      |> put_site_read_token()
      |> Map.drop(["barkpark_id", "team_id"])
      |> Map.put(:barkpark_id, barkpark.id)
      |> Map.put(:team_id, barkpark.team_id)

    # THE SECOND CLAIM DOOR. `POST /v1/sites` writes `domains` straight through,
    # so fixing `add_site_domain/2` alone would be theatre — an attacker would
    # simply CREATE the site with the stolen hostname instead of attaching it
    # afterwards. Same leaf, same verdict, before any row exists.
    # ONE transaction over the claim check AND the insert, holding the per-hostname
    # advisory lock for every domain this create claims. Without it two concurrent
    # creates of the same hostname both read a free namespace and both insert.
    result =
      serialize_hostname_claim(normalized_attr_domains(prepared), fn ->
        hosts = prepared |> normalized_attr_domains() |> Enum.uniq()
        takeovers = Map.new(hosts, &{&1, url_claim_holders(&1, nil)})

        case first_claimed_domain(prepared, barkpark) do
          nil ->
            %Site{}
            |> Site.changeset(prepared)
            |> Repo.insert()
            |> claim_created_site_hosts(takeovers)

          _taken ->
            {:error, :domain_taken}
        end
      end)

    case result do
      {:ok, site} ->
        # Best-effort: register the dataset-scoped webhook on the box so a publish
        # fires the CP receiver. NEVER fails the create — the site row is the truth;
        # a box that is not yet live (or refuses) just means auto-rebuild is wired
        # on the next successful registration path. Fires only for a live static
        # site with a bootstrap_dataset (charter D42/D47). Deliberately OUTSIDE the
        # claim transaction: a network round trip must not hold a hostname lock.
        _ = maybe_register_content_webhook(barkpark, site, content_secret)
        {:ok, site}

      other ->
        other
    end
  end

  # The site half of the hostname_claims backstop at CREATE: every domain the
  # new row carries is claimed in the same transaction as the insert. The keys
  # are the row's STORED domains (normalised by `Site.changeset/2`) run through
  # `hostname_claim_key/1` — the one normaliser every claim uses; on a domain
  # that passed `Site.domain_format/0` it is the identity. A refused claim
  # deletes the row it just inserted (nothing references it yet; claims already
  # written for it cascade) and answers the pre-check's own `{:error,
  # :domain_taken}`.
  defp claim_created_site_hosts({:ok, %Site{domains: domains} = site}, takeovers) do
    hosts = domains |> Enum.map(&hostname_claim_key/1) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    case claim_site_hosts(site, hosts, takeovers) do
      :ok ->
        {:ok, site}

      :taken ->
        Repo.delete!(site)
        {:error, :domain_taken}
    end
  end

  defp claim_created_site_hosts(other, _takeovers), do: other

  # The first domain in a create's attrs already claimed elsewhere in the
  # hostname namespace, or nil. NO self-exclusions are passed: the site does not
  # exist yet (nothing to exclude on the site side), and its own box's
  # `custom_host` / provisioning FQDN is still a SECOND upstream that one
  # hostname cannot also route to — exactly the rule `add_site_domain/2` applies.
  # Accepts atom or string keys (the router sends atoms, the HTTP-mutate path
  # strings) and normalises with the ONE `normalize_domain/1` the guard and the
  # ask-gate share, so `Example.com` in a create body collides just as it does on
  # attach.
  defp first_claimed_domain(attrs, %Barkpark{team_id: team_id}) do
    attrs
    |> normalized_attr_domains()
    |> Enum.find(&hostname_claimed?(&1, team_id: team_id))
  end

  # The normalized domains a create's attrs claim. Split out of
  # `first_claimed_domain/2` so `create_site/2` can LOCK the whole set before the
  # check — `Enum.find/2` short-circuits, so locking lazily inside the walk would
  # leave every domain past the first collision unprotected for the insert.
  defp normalized_attr_domains(attrs) do
    (Map.get(attrs, :domains) || Map.get(attrs, "domains") || [])
    |> List.wrap()
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&normalize_domain/1)
  end

  # Mint + Vault-encrypt the content-publish secret when this is a content-bound
  # site. Returns `{plaintext | nil, attrs}` — the plaintext travels to the
  # box registration; only the ciphertext is folded into the insert attrs. Accepts
  # atom or string keys (the router sends atoms, the HTTP-mutate path strings).
  #
  # stw9 (charter D56): `kind` widened from `"static"` ONLY to `static | node`. A
  # node site (the Next.js search demo) fetches its content from the box exactly
  # like a static one and just serves it via SSR — the content BINDING, not the
  # serving mode, is what makes publish-to-live meaningful. While this read
  # `kind == "static"`, every node site minted NO secret, so its per-site receiver
  # 404'd every delivery (indistinguishable from an unknown site) and content-auto
  # was structurally impossible for the flagship demo. A `container` site is still
  # excluded: it has no content binding at all.
  defp maybe_mint_content_secret(attrs) do
    kind = Map.get(attrs, :kind) || Map.get(attrs, "kind")
    dataset = Map.get(attrs, :bootstrap_dataset) || Map.get(attrs, "bootstrap_dataset")

    if kind in @content_bound_kinds and is_binary(dataset) and dataset != "" do
      secret = new_content_secret()
      {secret, Map.put(attrs, :content_webhook_secret_encrypted, Vault.encrypt(secret))}
    else
      {nil, attrs}
    end
  end

  # THE ONE generator for a site's content-publish secret. Create-time
  # (`maybe_mint_content_secret/1`) and the operator repair
  # (`mint_content_publish_secret/2`) both call it, which is what makes the
  # INVARIANT stated on the repair verb true: a secret minted years apart by two
  # different doors has the same shape, so the webhook the repair registers is the
  # one the receiving route already verifies. A second literal here would be a
  # second contract nothing compares.
  defp new_content_secret, do: :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

  # Register ONE dataset-scoped webhook on the box (via the admin-token relay — the
  # `wire_site_url` prior art) pointed at THIS site's content-publish receiver, so
  # a publish on the bound dataset fires the CP auto-deploy. events =
  # {publish,unpublish,delete} (charter D43 — the three lifecycle actions that
  # touch the PUBLISHED row). Best-effort by contract; the caller ignores the
  # result. Skips a nil secret (container/unbound) and a non-live box.
  defp maybe_register_content_webhook(_barkpark, _site, nil), do: :noop

  defp maybe_register_content_webhook(%Barkpark{} = barkpark, %Site{} = site, secret)
       when is_binary(secret),
       do: do_ensure_content_webhook(barkpark, site, secret, :create)

  @doc """
  IDEMPOTENTLY ensure `site`'s content-publish webhook exists on its box, pointed
  at this site's per-site receiver, ACTIVE, and — when the row is freshly created —
  carrying this site's own secret.

  This is the backfill/repair entry point (`create_site/2` calls the same code
  path inline for a fresh site). Safe to call any number of times: it LISTS the
  box's webhooks for the bound dataset first and matches
  `site-autodeploy-<site.id>` BY NAME —

    * found    → `PUT /v1/webhooks/<dataset>/<id>` (re-point url/events and set
      `active: true` — the box folds FULL re-enable semantics into that write:
      zeroed failure streak, cleared auto-disable stamps. The box deliberately
      DROPS `secret` on update — rotation goes only through its rotate verb — so
      an existing row keeps its stored secret, which this same reconciler minted),
    * absent   → `POST /v1/webhooks/<dataset>` (create, with the secret),
    * unknown  → (the list read failed) on the BACKFILL path this is `:error`,
      never a write: "I could not look" must not authorize a possibly-duplicating
      POST (the law at `find_content_webhook/3`). Only the CREATE path — a fresh
      site whose name cannot exist on any box yet — still falls back to `POST`,
      where duplication is impossible and best-effort beats a site that never
      rebuilds on publish.

  `webhooks.name` has NO unique constraint on the box, so a blind re-POST — what
  this used to be — silently DUPLICATES the row on every backfill run, and every
  duplicate delivers the same payload again. List-then-create-by-name is what
  makes registration repeatable.

  Re-enable tradeoff, made deliberately: the PUT overrides a human who disabled
  the hook by hand. It runs on site create and EXPLICIT backfill — this entry
  point — so a repair run asserting "this site's auto-deploy hook is live" is the
  operator's intent. The HOURLY `ContentWebhookReconciler` deliberately does NOT
  reach that write: it calls `reconcile_content_webhooks/1`, whose `:reconcile`
  mode POSTs a MISSING row and no-ops on a row that exists, so the schedule can
  never silently re-enable a hook a person turned off.

  Returns `:ok` (registered/updated), `:noop` (nothing to register — no secret,
  no dataset, box not live) or `:error` (the box refused, or the backfill could
  not read the list; logged). NEVER raises and never touches the Site row — the
  row is the truth, this is reconciliation.
  """
  @spec ensure_content_webhook(Barkpark.t(), Site.t()) :: :ok | :noop | :error
  def ensure_content_webhook(%Barkpark{} = barkpark, %Site{} = site) do
    case reveal_site_content_secret(site) do
      {:ok, secret} when is_binary(secret) ->
        do_ensure_content_webhook(barkpark, site, secret, :backfill)

      _ ->
        :noop
    end
  end

  @doc """
  The population `reconcile_content_webhooks/1` sweeps: every site that SHOULD
  carry a content-publish webhook on its box.

  "Should" is read off the Site row and nothing else — the same three conditions
  `maybe_mint_content_secret/1` used when it decided to mint the secret in the
  first place, plus the secret itself:

    * `kind` in `#{inspect(@content_bound_kinds)}` — a `container` site has no
      content binding at all and must never be touched,
    * a non-blank `bootstrap_dataset` — with no dataset there is no box dataset
      to hang a webhook on,
    * a `content_webhook_secret_encrypted` — `ensure_content_webhook/2` REVEALS
      the secret and never MINTS one, so a content-bound site that carries none
      is a `:noop` no matter how often it is swept. Those sites are outside this
      sweep's reach BY CONSTRUCTION and are the reason the visibility half
      exists: `publish_trigger/1` reports them `:absent`.

  Ordered oldest-first so the sweep is stable across ticks, and `limit`-bounded so
  one tick makes a bounded number of cross-host box calls.
  """
  @spec list_content_webhook_sites(pos_integer()) :: [Site.t()]
  def list_content_webhook_sites(limit \\ @content_webhook_reconcile_limit)
      when is_integer(limit) and limit > 0 do
    Site
    |> where([s], s.kind in ^@content_bound_kinds)
    |> where([s], not is_nil(s.bootstrap_dataset) and s.bootstrap_dataset != "")
    |> where([s], not is_nil(s.content_webhook_secret_encrypted))
    |> order_by([s], asc: s.inserted_at)
    |> limit(^limit)
    |> Repo.all()
  end

  @doc """
  ONE bounded, idempotent reconcile pass over `list_content_webhook_sites/1`:
  every site that should have a content-publish webhook and does not gets one.

  THE HOLE THIS CLOSES (dr-w11-bl-eight-sites-never-autodeploy). Registration ran
  on site create and on an explicit human backfill only. A site whose create-time
  registration failed — guerrilla's `auto-proof` 422'd inside a 20-minute defect
  window on 2026-07-14 and its `updated_at` still equals its `inserted_at` to the
  microsecond — therefore stayed unregistered FOREVER, and every content publish
  on its dataset reached nothing. Nothing swept, and nothing reported the absence
  either, so the site looked healthy from every surface.

  NARROWER THAN THE BACKFILL, ON PURPOSE. `:reconcile` mode POSTs a row that is
  genuinely ABSENT and no-ops on a row that already exists — it never issues the
  re-enabling PUT, because a schedule cannot infer an operator's intent to
  override a human who disabled a hook by hand (see `ensure_content_webhook/2`).

  NEVER RAISES, AND ONE BAD BOX DOES NOT STOP THE SWEEP. Each site is reduced
  independently: an unreachable box, an unreadable webhook list, a non-2xx write
  and a site whose barkpark row is gone all land in `:error`/`:skipped` and the
  next site is still attempted. Returns a tally
  `%{swept: n, registered: n, present: n, skipped: n, errored: n}` — `swept` is
  the denominator (charter D3) and the four buckets partition it.
  """
  @spec reconcile_content_webhooks(pos_integer()) :: %{
          swept: non_neg_integer(),
          registered: non_neg_integer(),
          present: non_neg_integer(),
          skipped: non_neg_integer(),
          errored: non_neg_integer()
        }
  def reconcile_content_webhooks(limit \\ @content_webhook_reconcile_limit)
      when is_integer(limit) and limit > 0 do
    zero = %{swept: 0, registered: 0, present: 0, skipped: 0, errored: 0}

    limit
    |> list_content_webhook_sites()
    |> Enum.reduce(zero, fn site, acc ->
      acc = Map.update!(acc, :swept, &(&1 + 1))

      case reconcile_one_content_webhook(site) do
        :ok -> Map.update!(acc, :registered, &(&1 + 1))
        :noop -> Map.update!(acc, :present, &(&1 + 1))
        :skipped -> Map.update!(acc, :skipped, &(&1 + 1))
        :error -> Map.update!(acc, :errored, &(&1 + 1))
      end
    end)
  end

  # One site's pass. Every failure mode is CAUGHT here rather than allowed to
  # abort the fold — a fleet sweep that dies on the first unreachable box would
  # leave every later site unreconciled and would look, from the job row, exactly
  # like a sweep that found nothing to do.
  defp reconcile_one_content_webhook(%Site{} = site) do
    # The box's URL is checked HERE, not left to `do_ensure_content_webhook/4`'s
    # `else -> :noop`, so that `:noop` can only ever mean "the row already
    # exists". Folding a box that is not live yet into `present` would report a
    # site the sweep could not even attempt as a site with a working trigger —
    # the same false green this whole repair exists to remove.
    with %Barkpark{url: url} = barkpark when is_binary(url) and url != "" <-
           get_barkpark(site.barkpark_id),
         {:ok, secret} when is_binary(secret) <- reveal_site_content_secret(site) do
      do_ensure_content_webhook(barkpark, site, secret, :reconcile)
    else
      _ -> :skipped
    end
  rescue
    e ->
      Logger.warning(
        "content-publish webhook reconcile for site #{site.id} raised: #{Exception.message(e)}"
      )

      :error
  end

  @doc """
  Does a content publish on this site's dataset reach it at all?

  DERIVED, NEVER STORED — there is no column for it and there must not be one:
  the truth lives on the box, and a stamped column would go stale the moment
  someone deleted a webhook by hand. This reads the Site row alone (no box call —
  it is computed inside a serializer):

    * `:not_applicable` — a `container` site, or a site with no bound dataset.
      There is no content binding, so no trigger is owed and its absence is not a
      fault.
    * `:absent` — content-bound, but no content-publish secret was ever minted.
      The per-site receiver 404s every delivery it could ever get (deliberately
      indistinguishable from an unknown site), so a publish CANNOT reach this
      site, and `reconcile_content_webhooks/1` cannot repair it either:
      `ensure_content_webhook/2` reveals a secret, it never mints one.
    * `:present` — the secret exists, which is what makes registration possible
      and what the create path and the hourly reconcile both act on.

  THE HONEST BOUND, stated because a status field that overclaims is worse than
  none: `:present` says this site is CONFIGURED to receive content-publish
  triggers, not that the row is live on the box this second. Confirming the box
  row costs a cross-host call this serializer must not make; the hourly
  reconciler is what keeps `:present` true.
  """
  @spec publish_trigger(Site.t()) :: :present | :absent | :not_applicable
  def publish_trigger(%Site{} = site) do
    dataset = site.bootstrap_dataset

    cond do
      site.kind not in @content_bound_kinds -> :not_applicable
      not (is_binary(dataset) and dataset != "") -> :not_applicable
      is_nil(site.content_webhook_secret_encrypted) -> :absent
      true -> :present
    end
  end

  @doc """
  The population `mint_missing_content_secrets/1` repairs: every content-bound
  site with a bound dataset and NO content-publish secret — exactly the sites
  `publish_trigger/1` reports `:absent`.

  It is the EXACT COMPLEMENT of `list_content_webhook_sites/1` within the
  content-bound population: the same two `kind`/`bootstrap_dataset` predicates,
  the secret predicate inverted. The two lists partition the sites that owe a
  publish trigger — one is what the hourly sweep can reach, the other is what it
  structurally cannot — and no site is in both.

  Ordered oldest-first and `limit`-bounded for the same reason the sweep is: one
  operator call makes a bounded number of cross-host box calls.
  """
  @spec list_sites_missing_content_secret(pos_integer()) :: [Site.t()]
  def list_sites_missing_content_secret(limit \\ @content_webhook_reconcile_limit)
      when is_integer(limit) and limit > 0 do
    Site
    |> where([s], s.kind in ^@content_bound_kinds)
    |> where([s], not is_nil(s.bootstrap_dataset) and s.bootstrap_dataset != "")
    |> where([s], is_nil(s.content_webhook_secret_encrypted))
    |> order_by([s], asc: s.inserted_at)
    |> limit(^limit)
    |> Repo.all()
  end

  @doc """
  Mint `site`'s content-publish secret if — and ONLY if — it has none, then
  register its box webhook so the trigger is live, not merely configured.

  THE HOLE THIS CLOSES. `ensure_content_webhook/2` REVEALS a secret and never
  MINTS one, and `reconcile_content_webhooks/1` inherits that: a content-bound
  site whose secret was never minted is a `:noop` no matter how often it is
  swept, so `publish_trigger/1` could report it `:absent` forever and nothing in
  this plane could repair it. This is the missing WRITE.

  IT IS AN OPERATOR ACT, NOT A SCHEDULE (the ruling on this row). Minting a
  credential turns a site into a live publish target, including a site a human
  deliberately left un-wired; a schedule that did it would perform a write nobody
  asked for on its next tick and leave no trace of who wanted it. Behind
  `POST /v1/operator/sites/content-secrets/mint` it stays an intentional act with
  an audit row naming the operator. The hourly reconciler is unchanged and still
  never mints.

  NEVER OVERWRITES. The guard is `publish_trigger/1` itself, so the three states
  it reports are the three answers here: `:absent` mints, `:present` is `:noop`
  (rotating a live secret would silently break the box row that carries the old
  one — rotation is its own verb and is not this), `:not_applicable` is `:noop`
  (a container binds no dataset and is owed no trigger). Running this twice
  therefore mints exactly once.

  ATOMIC WITH ITS RECORD. The row write and the audit row commit together through
  `Accounts.audit/3` — a refused audit insert refuses the mint, because a minted
  credential nothing recorded is worse than one that was never minted. The BOX
  call is deliberately OUTSIDE that transaction: it is a cross-host HTTP request,
  and holding a database transaction open across one is how a slow box becomes a
  connection-pool outage.

  REGISTERS IN `:reconcile` MODE, the narrow one: it POSTs a row that is genuinely
  absent and no-ops on a row that already exists, never the re-enabling PUT. An
  operator asking for a secret asked for a MISSING trigger, not for a hook someone
  disabled by hand to come back.

  `opts`: `:actor_user_id` — the operator the audit row names (nil is the audit
  register's declared shape for a system-driven fact).

  Returns `{:ok, site, registration}` where `registration` is `:ok | :noop |
  :error` from the box write, `:noop` when nothing was owed, or
  `{:error, reason}` when the mint (or its audit row) was refused.
  """
  @spec mint_content_publish_secret(Site.t(), keyword()) ::
          {:ok, Site.t(), :ok | :noop | :error} | :noop | {:error, any()}
  def mint_content_publish_secret(%Site{} = site, opts \\ []) do
    if publish_trigger(site) == :absent do
      secret = new_content_secret()

      audited =
        BarkparkCloud.Accounts.audit(
          %{
            team_id: site.team_id,
            actor_user_id: Keyword.get(opts, :actor_user_id),
            action: "site.content_secret_minted",
            target_type: "site",
            metadata: %{
              "slug" => site.slug,
              "kind" => site.kind,
              "dataset" => site.bootstrap_dataset
            }
          },
          fn ->
            site
            |> Ecto.Changeset.change(content_webhook_secret_encrypted: Vault.encrypt(secret))
            |> Repo.update()
          end,
          fn minted -> %{target_id: minted.id} end
        )

      case audited do
        {:ok, minted} -> {:ok, minted, register_minted_content_webhook(minted, secret)}
        {:error, reason} -> {:error, reason}
      end
    else
      :noop
    end
  end

  # The box half of a fresh mint. The URL check lives HERE rather than being left
  # to `do_ensure_content_webhook/4`'s `else -> :noop` so a `:noop` can only ever
  # mean "the row already existed", never "the box was not live" — the same
  # honesty `reconcile_one_content_webhook/1` buys for the sweep. Never raises:
  # the secret is already committed, and a box that refused must not turn a
  # successful mint into an exception the operator reads as "nothing happened".
  defp register_minted_content_webhook(%Site{} = site, secret) do
    case get_barkpark(site.barkpark_id) do
      %Barkpark{url: url} = barkpark when is_binary(url) and url != "" ->
        do_ensure_content_webhook(barkpark, site, secret, :reconcile)

      _ ->
        :noop
    end
  rescue
    e ->
      Logger.warning(
        "content-publish webhook registration after mint for site #{site.id} raised: " <>
          Exception.message(e)
      )

      :error
  end

  @doc """
  ONE bounded, idempotent operator pass over `list_sites_missing_content_secret/1`:
  every content-bound site that could never receive a publish trigger gets the
  secret that makes one possible, and the webhook itself.

  Called by `POST /v1/operator/sites/content-secrets/mint` and by nothing on a
  schedule — `mint_content_publish_secret/2` states why that is the ruling and not
  an accident.

  IDEMPOTENT BY POPULATION, not by a flag: the second run's query returns the
  sites that still have no secret, which after a successful first run excludes
  every site it just minted. `swept: 0` is the honest answer to "run it twice".

  ONE BAD BOX DOES NOT STOP THE PASS: each site is reduced independently and every
  failure lands in a bucket.

  THE TALLY, and what partitions what (charter D3). `swept` is the denominator and
  `minted + skipped + errored` partitions it. `registered` is deliberately NOT one
  of those buckets — it is a SUB-COUNT OF `minted` saying how many of the fresh
  secrets also got their box row in this same call. A site can be `minted` and not
  `registered` (its box is not live yet); the hourly reconciler now reaches it,
  because it finally has a secret.
  """
  @spec mint_missing_content_secrets(keyword()) :: %{
          swept: non_neg_integer(),
          minted: non_neg_integer(),
          registered: non_neg_integer(),
          skipped: non_neg_integer(),
          errored: non_neg_integer()
        }
  def mint_missing_content_secrets(opts \\ []) do
    limit = Keyword.get(opts, :limit, @content_webhook_reconcile_limit)
    zero = %{swept: 0, minted: 0, registered: 0, skipped: 0, errored: 0}

    limit
    |> list_sites_missing_content_secret()
    |> Enum.reduce(zero, fn site, acc ->
      acc = Map.update!(acc, :swept, &(&1 + 1))

      case mint_content_publish_secret(site, opts) do
        {:ok, _site, :ok} ->
          acc |> Map.update!(:minted, &(&1 + 1)) |> Map.update!(:registered, &(&1 + 1))

        {:ok, _site, _registration} ->
          Map.update!(acc, :minted, &(&1 + 1))

        :noop ->
          Map.update!(acc, :skipped, &(&1 + 1))

        {:error, reason} ->
          Logger.warning(
            "content-publish secret mint for site #{site.id} was refused: #{inspect(reason)}"
          )

          Map.update!(acc, :errored, &(&1 + 1))
      end
    end)
  end

  defp do_ensure_content_webhook(%Barkpark{} = barkpark, %Site{} = site, secret, mode)
       when is_binary(secret) and mode in [:create, :backfill, :reconcile] do
    with box_url when is_binary(box_url) and box_url != "" <- barkpark.url,
         dataset when is_binary(dataset) and dataset != "" <- site.bootstrap_dataset,
         url when is_binary(url) <- content_receiver_url(site) do
      # The box's webhook changeset validate_required([:name, :url]) — omitting
      # `name` 422s ("name can't be blank") and the registration silently fails,
      # so the site never auto-rebuilds on publish. Name it after the site — the
      # name is ALSO this reconciler's only identity key (see the moduledoc).
      name = content_webhook_name(site)

      # `active: true` is the REPAIR half of reconciliation: guerrilla's rows were
      # all auto-disabled, and a PUT without it returns 200 while content-auto
      # stays dead — the reconciler reporting :ok on the exact state it was built
      # to fix. On POST the box defaults to active anyway; on PUT false→true it
      # zeroes the failure streak and clears the auto-disable stamps in the same
      # write. `secret` rides along for the POST branch; the box drops it on PUT.
      #
      # `types` is the DOC-TYPE FILTER the box already honours and nobody set
      # (Webhooks.active_webhooks_for/4 matches `types = '{}' OR types @> [type]`
      # — an EMPTY array means MATCH EVERYTHING). Every site-autodeploy row on
      # guerrilla carried `{}`, so all five sites rebuilt on EVERY mutation in a
      # shared dataset: of 75,922 deliveries since 2026-07-26, 68,523 (90.3%)
      # were `task` writes — this repo's own bp ledger rebuilding five demo
      # websites — against 7,109 (9.4%) papers. Sending the site's OWN doc_type
      # (the type its build actually reads, baked into BARKPARK_DOC_TYPE) cuts
      # enqueues ~80-88%, which is also the 409 fix: build p90 is 15.0s under
      # 20 deploys/hr but 144.8s over 120/hr against a 60s debounce, so the
      # collision is a self-inflicted congestion collapse fuelled by task noise.
      #
      # It lives in the SHARED body, not just the POST branch, deliberately:
      # `Webhooks.update_webhook/2` casts only the keys PRESENT in the body, so
      # a types omitted from the PUT survives untouched — which would leave a
      # site whose doc_type LATER CHANGES filtered on its old type forever.
      # Reconciliation must repair the array, not just seed it.
      #
      # The honest cost: the flagship templates also fetch /v1/graph for a
      # DECORATIVE all-types background, so `task` nodes really are part of that
      # corpus and it becomes eventually-stale (the hourly TemplateFreshnessWorker
      # covers the drift). The site's PRIMARY corpus — allDocs at env.docType and
      # the search seed — stays exactly as fresh.
      body = %{
        name: name,
        events: ["publish", "unpublish", "delete"],
        types: content_webhook_types(site),
        url: url,
        secret: secret,
        active: true
      }

      base = "/v1/webhooks/#{URI.encode(dataset)}"

      case find_content_webhook(barkpark, dataset, name) do
        # THE SCHEDULED MODE DOES NOT WRITE OVER A ROW THAT EXISTS. The PUT above
        # deliberately re-enables a hook a human disabled by hand, and that
        # tradeoff was justified in the moduledoc by "this runs only on create
        # and EXPLICIT backfill — a repair run is the operator's intent". The
        # per-hour `ContentWebhookReconciler` breaks that premise, so `:reconcile`
        # is a strictly NARROWER mode: it closes ONLY the hole this row names — a
        # site whose row was never created at all — and leaves every existing row
        # exactly as the operator left it. `bp cloud webhook reconcile` and the
        # explicit backfill still carry the re-assert.
        {:ok, _id} when mode == :reconcile ->
          :noop

        {:ok, id} ->
          relay_webhook_write(barkpark, site, :put, base <> "/" <> URI.encode(id), body)

        :absent ->
          relay_webhook_write(barkpark, site, :post, base, body)

        :unknown when mode == :create ->
          # A fresh site's name cannot exist on the box yet, so POST-on-unknown
          # cannot duplicate here — and registration is best-effort on create.
          relay_webhook_write(barkpark, site, :post, base, body)

        :unknown ->
          Logger.warning(
            "content-publish webhook backfill for site #{site.id} aborted: " <>
              "box webhook list unreadable — refusing a possibly-duplicating POST"
          )

          :error
      end
    else
      _ -> :noop
    end
  end

  defp relay_webhook_write(%Barkpark{} = barkpark, %Site{} = site, method, path, body) do
    case relay_admin(barkpark, method, path, body) do
      {:ok, status, _resp} when status in 200..299 ->
        :ok

      other ->
        Logger.warning(
          "content-publish webhook registration for site #{site.id} did not take: #{inspect(other)}"
        )

        :error
    end
  end

  # Deregister `site`'s box webhook — the counterpart of the registration above,
  # called on delete. WITHOUT this, a deleted site leaves an ORPHAN endpoint whose
  # every delivery 404s against a receiver that no longer resolves; the box counts
  # consecutive failures and AUTO-DISABLES the endpoint. Observed on guerrilla:
  # 6 of 8 `site-autodeploy-*` rows were orphans of deleted sites, and they are the
  # failure generator that made content-auto look dead fleet-wide.
  #
  # Best-effort and never blocks the delete: the CP row is the truth, and a box
  # that is down simply keeps an orphan. THE REAPER IS `orphan_content_webhooks/1`
  # + `mix barkpark_cloud.content_webhooks` — NOT the reconciler above, which this
  # comment claimed until stw10's second review measured it: that sweep enumerates
  # the LIVE `sites` table (`list_content_webhook_sites/1`) and only ever issues
  # `:put`/`:post`, so a deleted site's row is invisible to it and it could not
  # delete one anyway.
  #
  # THREE OUTCOMES, and `:absent` is `:ok` on purpose — the box answered with a
  # list and this row is not in it, which is exactly the state a deregister is for.
  # An `:unknown` list is `:error`, never `:noop`: "I could not look" is not "there
  # is nothing there", and the caller that reports the leftover
  # (`deregister_barkpark_content_webhooks/1`) must be able to tell them apart.
  defp deregister_content_webhook(%Site{} = site) do
    name = content_webhook_name(site)

    with dataset when is_binary(dataset) and dataset != "" <- site.bootstrap_dataset,
         %Barkpark{} = barkpark <- get_barkpark(site.barkpark_id) do
      case find_content_webhook(barkpark, dataset, name) do
        {:ok, id} -> delete_content_webhook(barkpark, dataset, id, name)
        :absent -> :ok
        :unknown -> :error
      end
    else
      _ -> :noop
    end
  end

  @doc """
  Delete ONE box-side content-publish webhook by its BOX id — the single write
  behind both the per-site deregister above and the orphan reap
  (`Mix.Tasks.BarkparkCloud.ContentWebhooks`).

  `:ok` only on a 2xx. Anything else — a box that is down, a non-2xx, a build
  whose webhook routes predate this one — is `:error` and is LOGGED with the row's
  name, because the caller is usually deleting the last database row that could
  name it.
  """
  @spec delete_content_webhook(Barkpark.t(), String.t(), String.t(), String.t()) :: :ok | :error
  def delete_content_webhook(%Barkpark{} = barkpark, dataset, id, name \\ "") do
    path = "/v1/webhooks/#{URI.encode(dataset)}/#{URI.encode(id)}"

    case relay_admin(barkpark, :delete, path, nil) do
      {:ok, status, _resp} when status in 200..299 ->
        :ok

      other ->
        Logger.warning(
          "content-publish webhook delete on #{barkpark.slug} did not take for " <>
            "#{name} (dataset #{dataset}, id #{id}): #{inspect(other)}"
        )

        :error
    end
  end

  # The box-side identity of a site's content-publish webhook. ONE definition —
  # registration, reconciliation and deregistration must agree byte-for-byte or
  # the "find by name" lookup silently misses and duplicates instead.
  @content_webhook_name_prefix "site-autodeploy-"

  defp content_webhook_name(%Site{id: id}), do: @content_webhook_name_prefix <> "#{id}"

  # The doc-type filter for this site's box webhook: exactly the ONE type its
  # build reads. A site with no doc_type (a row predating the column) falls back
  # to `[]` — the box's MATCH-EVERYTHING sentinel, i.e. today's behaviour — so a
  # missing binding can never silently filter a site's real content away.
  defp content_webhook_types(%Site{doc_type: type}) when is_binary(type) do
    case String.trim(type) do
      "" -> []
      t -> [t]
    end
  end

  defp content_webhook_types(%Site{}), do: []

  # Look `name` up in the box's webhook list for `dataset`.
  #
  #   {:ok, id}  — exactly this row exists
  #   :absent    — the box answered with a list and this name is not in it
  #   :unknown   — the list could not be read (box down / non-2xx / no `webhooks`
  #                key). DELIBERATELY distinct from :absent: callers must not
  #                treat "I could not look" as "it is not there" when the
  #                consequence is a destructive or duplicating write.
  @doc """
  ssw8-site-doctor: does THIS site's content-publish webhook row exist on its box?

  A NARROW public wrapper over `find_content_webhook/3`, not a promotion of it.
  The private function takes an arbitrary `dataset` + `name`, and its whole
  correctness rests on the caller passing the name `content_webhook_name/1`
  builds — "registration, reconciliation and deregistration must agree
  byte-for-byte or the find-by-name lookup silently misses and DUPLICATES
  instead". Making that function public would put the byte-exact-name obligation
  on every future caller. This wrapper derives BOTH arguments from the site row,
  so there is nothing for a caller to get wrong, and it hands the doctor exactly
  the read it needs and nothing else.

  ALL THREE VALUES SURVIVE, plus a fourth for a site that owes no webhook:

    * `{:ok, id}`      — the box listed this site's row
    * `:absent`        — the box answered with a list and this row is NOT in it
    * `:unknown`       — the list could not be read (box down / non-2xx / no
                         `webhooks` key). Callers must NOT treat this as
                         `:absent`: the repair for absent is a WRITE, and a write
                         made on the strength of a failed read is the exact
                         duplicate-webhook hazard the private function's contract
                         warns about.
    * `:not_applicable` — a `container` site, or a content-bound site with no
                         bound dataset: there is no webhook it OUGHT to have.

  A missing instance row is `:unknown`, never `:not_applicable` — an orphaned
  `barkpark_id` means nobody could look, not that nothing is owed.
  """
  @spec content_webhook_state(Site.t()) ::
          {:ok, String.t()} | :absent | :unknown | :not_applicable
  def content_webhook_state(%Site{} = site) do
    dataset = site.bootstrap_dataset

    cond do
      site.kind not in @content_bound_kinds ->
        :not_applicable

      not (is_binary(dataset) and dataset != "") ->
        :not_applicable

      true ->
        case get_barkpark(site.barkpark_id) do
          %Barkpark{} = barkpark ->
            find_content_webhook(barkpark, dataset, content_webhook_name(site))

          _ ->
            :unknown
        end
    end
  end

  defp find_content_webhook(%Barkpark{} = barkpark, dataset, name) do
    case relay_admin(barkpark, :get, "/v1/webhooks/#{URI.encode(dataset)}", nil) do
      {:ok, status, %{"webhooks" => hooks}} when status in 200..299 and is_list(hooks) ->
        case Enum.find(hooks, &(is_map(&1) and Map.get(&1, "name") == name)) do
          %{"id" => id} when is_binary(id) and id != "" -> {:ok, id}
          _ -> :absent
        end

      _ ->
        :unknown
    end
  end

  ## ── THE REAP (task-e360d05a2708fdb0) ──────────────────────────────────────
  ##
  ## Everything above is REGISTRATION-shaped: it starts from a Site row and asks
  ## the box about it. An ORPHAN has no Site row — that is what makes it an orphan
  ## — so no query in this module could see one, and the hourly reconciler (which
  ## enumerates `list_content_webhook_sites/1`, a `sites` query, and only issues
  ## `:put`/`:post`) is structurally incapable of finding or deleting it. Two
  ## docstrings promised that reconciler as the reaper for weeks; it never was.
  ##
  ## So the reap reads the OTHER WAY ROUND: enumerate what the BOX holds, and keep
  ## only the rows whose site id still exists in this database. Same shape as
  ## `orphan_site_read_tokens/1` — the credential half of the identical defect —
  ## and driven by the same kind of operator tool
  ## (`mix barkpark_cloud.content_webhooks`, modelled on
  ## `mix barkpark_cloud.site_read_tokens`).

  @doc """
  Every `site-autodeploy-*` webhook on `barkpark` whose SITE no longer exists.

  Returns `{:ok, rows}` where each row is

      %{barkpark_slug:, dataset:, id:, name:, site_id:, url:, active?:}

  or:

    * `{:error, :no_dataset}`  — this box serves no dataset we can name, so there
      is no webhook list to read. Nothing was looked at.
    * `{:error, :unreadable}`  — every dataset's list came back unreadable (box
      down / non-2xx / no `webhooks` key). NOT "no orphans": "I could not look" is
      not "there are none", exactly as `orphan_site_read_tokens/1` states it. One
      readable dataset out of several is enough to report rows — the unreadable
      ones simply contribute nothing, and the operator surface says how many.

  WHICH DATASETS ARE SCANNED. The box exposes its webhooks per-dataset
  (`GET /v1/webhooks/:dataset`), so the sweep needs names: this instance's own
  `bootstrap_dataset` plus every LIVE site's. A dataset whose sites have ALL been
  deleted is therefore out of reach by construction — stated because a sweep that
  quietly cannot see a population is the false green this row is about.

  WHAT COUNTS AS AN ORPHAN, deliberately the NARROW reading: the name parses as
  `site-autodeploy-<uuid>` AND no `sites` row anywhere in this database carries
  that id. Not "no site on THIS box": a row whose site moved is somebody's live
  trigger, and this tool must never be able to kill one. A name that is not a
  well-formed `site-autodeploy-<uuid>` is not ours and is never touched.

  READ-ONLY. It deletes nothing; `delete_content_webhook/4` is the write, and
  `mix barkpark_cloud.content_webhooks --reap` re-derives this set before issuing
  one.
  """
  @spec orphan_content_webhooks(Barkpark.t()) ::
          {:ok, [map()]} | {:error, :no_dataset | :unreadable}
  def orphan_content_webhooks(%Barkpark{} = barkpark) do
    case content_webhook_datasets(barkpark) do
      [] ->
        {:error, :no_dataset}

      datasets ->
        results = Enum.map(datasets, fn ds -> {ds, list_box_content_webhooks(barkpark, ds)} end)

        if Enum.all?(results, fn {_ds, r} -> r == :unknown end) do
          {:error, :unreadable}
        else
          rows =
            for {ds, {:ok, hooks}} <- results,
                hook <- hooks,
                row = orphan_content_webhook_row(barkpark, ds, hook),
                row != nil,
                do: row

          {:ok, rows}
        end
    end
  end

  # The dataset names this box is known to serve content under: its own bootstrap
  # dataset plus every live site's. ONE definition, so the audit and the reap can
  # never disagree about what they looked at.
  defp content_webhook_datasets(%Barkpark{} = barkpark) do
    [barkpark.bootstrap_dataset | Enum.map(list_sites(barkpark), & &1.bootstrap_dataset)]
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.uniq()
  end

  # The box's whole webhook list for one dataset. `:unknown` is the same
  # deliberately-distinct value `find_content_webhook/3` uses, and for the same
  # reason: the consequence downstream is a DELETE.
  defp list_box_content_webhooks(%Barkpark{} = barkpark, dataset) do
    case relay_admin(barkpark, :get, "/v1/webhooks/#{URI.encode(dataset)}", nil) do
      {:ok, status, %{"webhooks" => hooks}} when status in 200..299 and is_list(hooks) ->
        {:ok, hooks}

      _ ->
        :unknown
    end
  end

  # One box webhook row -> an orphan row, or nil. Every rejection below has to be
  # checked or the reap offers an operator a row it must not delete.
  defp orphan_content_webhook_row(%Barkpark{} = barkpark, dataset, hook) when is_map(hook) do
    id = Map.get(hook, "id")
    name = Map.get(hook, "name")

    with true <- is_binary(id) and id != "",
         true <- is_binary(name),
         {:ok, site_id} <- content_webhook_site_id(name),
         false <- site_exists?(site_id) do
      %{
        barkpark_slug: barkpark.slug,
        dataset: dataset,
        id: id,
        name: name,
        site_id: site_id,
        url: Map.get(hook, "url"),
        active?: Map.get(hook, "active")
      }
    else
      _ -> nil
    end
  end

  defp orphan_content_webhook_row(_barkpark, _dataset, _hook), do: nil

  # The INVERSE of `content_webhook_name/1`, and the only place the name is read
  # back. A name that does not parse as `site-autodeploy-<uuid>` is not ours: it
  # could be a hand-made hook an operator relies on, and casting it loosely (or
  # querying with an unparseable id) is how a reap kills something it does not own.
  defp content_webhook_site_id(@content_webhook_name_prefix <> rest) do
    Ecto.UUID.cast(rest)
  end

  defp content_webhook_site_id(_name), do: :error

  defp site_exists?(site_id) do
    Repo.exists?(from(s in Site, where: s.id == ^site_id))
  end

  # The public URL the box POSTs a content-publish delivery to. Per-site receiver
  # (charter D45): `<control-plane public origin>/v1/sites/webhooks/content-publish/
  # <site_id>`. The origin is config-driven (`:public_url`, PUBLIC_URL /
  # CONTROL_PLANE_URL in prod) so it is a genuine cross-host public call
  # (guerrilla → barkpark.cloud), never loopback.
  defp content_receiver_url(%Site{id: id}) do
    base =
      Application.get_env(:barkpark_cloud, :public_url, "https://api.barkpark.cloud")
      |> to_string()
      |> String.trim_trailing("/")

    base <> "/v1/sites/webhooks/content-publish/#{id}"
  end

  # site-spawner W1: fold a plaintext read token into the changeset as its
  # Vault-encrypted ciphertext (the same at-rest seam as `set_site_env/2`).
  # Accepts either atom or string key; a blank/absent token leaves attrs
  # untouched (a container site has no content read token). The plaintext key is
  # dropped so it can never be cast onto the row.
  defp put_site_read_token(attrs) do
    token = Map.get(attrs, :read_token) || Map.get(attrs, "read_token")

    case token do
      t when is_binary(t) and t != "" ->
        attrs
        |> Map.drop([:read_token, "read_token"])
        |> Map.put(:read_token_encrypted, Vault.encrypt(t))

      _ ->
        attrs
    end
  end

  @doc """
  Decrypt a Site's public-read content token. `{:ok, token}` when set,
  `{:ok, nil}` when the site carries none (every container site), or `:error`
  when the ciphertext fails to decrypt (`Vault.decrypt/1` fails closed).
  """
  @spec reveal_site_read_token(Site.t()) :: {:ok, String.t() | nil} | :error
  def reveal_site_read_token(%Site{read_token_encrypted: nil}), do: {:ok, nil}

  def reveal_site_read_token(%Site{read_token_encrypted: ciphertext}),
    do: Vault.decrypt(ciphertext)

  ## ── The site read token's LIFECYCLE half (ssw8, charter D40) ───────────────
  ##
  ## `mint_public_read_token/5` above is the birth. Until this block there was no
  ## death: `grep -n revoke registry.ex` hit only the agent-token and app-token
  ## surfaces, and `delete_site/1` was exactly
  ## `_ = deregister_content_webhook(site); Repo.delete(site)`. The measured cost
  ## on guerrilla was six live `site-read-*` credentials for sites that no longer
  ## exist — never-expiring public-read grants into a live dataset.
  ##
  ## The substrate needs no new box route. The instance already exposes, on the
  ## SAME workspace-scoped block the mint uses:
  ##
  ##   GET    /w/:ws/p/:proj/v1/tokens       -> %{"tokens" => [%{"id","label","revoked_at",…}]}
  ##   DELETE /w/:ws/p/:proj/v1/tokens/:id   -> revoke (idempotent, cross-tenant railed)
  ##
  ## and labels are DETERMINISTIC (`site-read-<slug>`), so a site's credential is
  ## findable by label with no CP-side id mapping — which matters because the CP
  ## stores only the ciphertext, never the token's box-side id.

  @doc """
  The box-side identity of a site's public-read content token: `site-read-<slug>`.

  ONE definition. The mint (`POST /v1/sites` -> `mint_site_read_token/3`), the
  revoke on delete, and the orphan sweep must agree byte-for-byte or the
  find-by-label lookup silently misses — the same law `content_webhook_name/1`
  states for webhooks, and for the same reason.
  """
  @spec site_read_token_label(Site.t() | String.t()) :: String.t()
  def site_read_token_label(%Site{slug: slug}), do: site_read_token_label(slug)
  def site_read_token_label(slug) when is_binary(slug), do: "site-read-#{slug}"

  @doc """
  Revoke `site`'s public-read content token on its box — the counterpart of the
  mint at create, called by `delete_site/1` BEFORE the row (and with it the
  pointer to what to revoke) is gone.

    * `:noop`   — no content binding, so no credential was ever minted for it
    * `:ok`     — the box confirms no LIVE token by this site's label remains
    * `:error`  — the credential could NOT be confirmed dead; treat it as live

  `:absent` from the lookup collapses to `:ok` on purpose: a label the box does
  not list, or lists only as already-revoked, is a credential that cannot
  authenticate — the outcome this function exists to produce. What must NEVER
  collapse to `:ok` is `:unknown` (the box did not answer, or answered something
  we cannot read), because "I could not look" is not "it is not there".
  """
  @spec revoke_site_read_token(Site.t()) :: :ok | :noop | :error
  def revoke_site_read_token(%Site{} = site) do
    with ws when is_binary(ws) and ws != "" <- site.bootstrap_workspace,
         proj when is_binary(proj) and proj != "" <- site.bootstrap_project,
         %Barkpark{} = barkpark <- get_barkpark(site.barkpark_id) do
      label = site_read_token_label(site)

      case find_workspace_token(barkpark, ws, proj, label) do
        {:ok, id} ->
          revoke_workspace_token(barkpark, ws, proj, id, label)

        :absent ->
          :ok

        :unknown ->
          Logger.warning(
            "site read token revoke for site #{site.id}: could not read #{barkpark.slug}'s " <>
              "token inventory for #{ws}/#{proj} — #{label} may still be live"
          )

          :error
      end
    else
      _ -> :noop
    end
  end

  @doc """
  Revoke the public-read content token of EVERY site on `barkpark` — the
  INSTANCE-level counterpart of `revoke_site_read_token/1`, and the reason it
  exists is that nothing else ever runs.

  `sites.barkpark_id` is `references(:barkparks, on_delete: :delete_all)`
  (migration `20260627150000_create_sites.exs`), so removing an instance deletes
  its sites IN THE DATABASE — `delete_site/1`, and with it the per-site revoke
  ssw8 installed there, never executes. Both Barkpark-row deletes in this module
  (`delete_barkpark/1` and `succeed_deprovision_job/2`) call this FIRST, while the
  site rows still name what to revoke.

  Best-effort per site, exactly like `revoke_site_read_token/1`: a box that is
  down never blocks the delete. It is not silent either — a non-empty `:error`
  list is logged as a warning naming the box slug and each `site-read-<slug>`
  label that may still be live, which is the pointer the deleted rows can no
  longer hold. `mix barkpark_cloud.site_read_tokens` is the sweep that finds them
  afterwards.

  Returns `%{ok: [slug], noop: [slug], error: [slug]}` — the per-site outcomes of
  `revoke_site_read_token/1`, bucketed. `succeed_deprovision_job/2` stamps this
  onto the `barkpark.deleted` audit event so the leftover is named on a durable
  trail, not only in a log line.
  """
  @spec revoke_barkpark_site_read_tokens(Barkpark.t()) :: %{
          ok: [String.t()],
          noop: [String.t()],
          error: [String.t()]
        }
  def revoke_barkpark_site_read_tokens(%Barkpark{} = barkpark) do
    report =
      barkpark
      |> list_sites()
      |> Enum.reduce(@empty_site_read_token_report, fn site, acc ->
        Map.update!(acc, revoke_site_read_token(site), &[site.slug | &1])
      end)
      |> Map.new(fn {outcome, slugs} -> {outcome, Enum.reverse(slugs)} end)

    if report.error != [] do
      labels = Enum.map_join(report.error, ", ", &site_read_token_label/1)

      Logger.warning(
        "instance delete on #{barkpark.slug}: #{length(report.error)} site read token(s) " <>
          "could not be confirmed revoked — #{labels} may still be live on the box, and the " <>
          "site rows that named them are being deleted. Sweep with " <>
          "`mix barkpark_cloud.site_read_tokens`."
      )
    end

    report
  end

  ## ── The site read token's CEILING (task-b3e3ec0f433b217d) ─────────────────
  ##
  ## The block above gave the credential a DEATH (revoke on delete). It still had
  ## no LIFETIME: a token minted at site creation and never touched again stayed
  ## valid forever. Measured on guerrilla 2026-09-01: 18 live `site-read-*` rows,
  ## `expires_at` set on ZERO of them, `revoked_at` set on ZERO of them in the
  ## whole history of the fleet. Revoke-on-delete stops the population GROWING
  ## through the delete door; it does not make any individual credential age out.
  ##
  ## WHY THE CEILING IS ENFORCED HERE AND NOT BY AN `expires_at` ON THE MINT.
  ## The obvious fix — thread `:expires_at` into `mint_public_read_token/5` — does
  ## not work today and would be WORSE than no ceiling at all. The credential is
  ## a row in the INSTANCE's `api_tokens` table, minted over
  ## `POST /w/:ws/p/:proj/v1/tokens`. That column exists
  ## (`Barkpark.Auth.ApiToken`, `field :expires_at`) and the box's verify path
  ## honours it — but `BarkparkWeb.TokenController.create/2` reads exactly three
  ## params (`label`, `permissions`, `dataset`) and `Barkpark.Auth.create_token/5`
  ## takes no expiry argument, so an `expires_at` sent in that body is SILENTLY
  ## DROPPED. The control plane would then believe in a ceiling nothing enforces:
  ## a false green of precisely the kind ssw8 exists to remove. Opening that door
  ## is an `api/` change, filed separately; until it lands, the ceiling is a
  ## control-plane POLICY over the box's own `inserted_at`, which the box already
  ## returns on `GET /w/:ws/p/:proj/v1/tokens`.
  ##
  ## WHY A ROTATION AND NOT AN EXPIRY, EVEN AFTER THAT DOOR OPENS. A hard
  ## box-side expiry on this credential makes a LIVE SITE GO DARK: the site build
  ## is the only consumer, it runs unattended, and a rejected read token surfaces
  ## downstream as `@site_read_token_rejected` — a broken build, not an alert.
  ## So the ceiling is expressed as "past this age the credential is ROTATED",
  ## and `rotate_site_read_token/1` mints the replacement BEFORE it revokes the
  ## incumbent. There is no instant at which the site holds no live credential.

  # ONE named default, and the only one. 90 days.
  #
  # Not 30 (`Accounts.UserToken.default_validity_days/0`, the HUMAN session/PAT
  # horizon): this is an unattended machine credential, and a 30-day ceiling
  # means ~12 rotations a year on a path with no human in it — every one of them
  # a chance for the rotate to half-land and leave an orphan behind.
  #
  # Not 365: a year is how long a leaked read grant into a live published dataset
  # would keep working, and the census that would catch it runs against a
  # population where nothing has ever moved.
  #
  # 90 days is 3x the human horizon, so the sweep sees a token cross the line
  # long before anything is urgent, and it is short enough that the whole live
  # population turns over four times a year — which is what actually proves the
  # rotate path still works.
  @site_read_token_max_age_days 90

  @doc """
  The ONE site-read-token lifetime ceiling, in days. Read it; never re-type the
  number — the census, the rotate decision and the operator sweep must all mean
  the same 90 days or the tool reports a line the policy does not draw.
  """
  @spec site_read_token_max_age_days() :: pos_integer()
  def site_read_token_max_age_days, do: @site_read_token_max_age_days

  @doc """
  The ceiling for one box token row, as `{expires_at, source}`.

    * `{%DateTime{}, :box}`     — the BOX carries its own `expires_at`. Always
      wins: it is the one the box's verify path actually enforces.
    * `{%DateTime{}, :derived}` — no box expiry, but a readable `inserted_at`;
      the ceiling is `inserted_at + #{@site_read_token_max_age_days} days`, the
      control-plane policy above.
    * `{nil, :unknown}`         — neither stamp is readable, so this credential
      has NO ceiling anyone can compute. Reported as `unknown`, never as
      "fine" — the same law the orphan sweep applies to an unreadable box.
  """
  @spec site_read_token_expires_at(map()) :: {DateTime.t() | nil, :box | :derived | :unknown}
  def site_read_token_expires_at(token) when is_map(token) do
    case parse_stamp(Map.get(token, "expires_at")) do
      %DateTime{} = at ->
        {at, :box}

      nil ->
        case parse_stamp(Map.get(token, "inserted_at")) do
          %DateTime{} = at ->
            {DateTime.add(at, @site_read_token_max_age_days * 24 * 3600, :second), :derived}

          nil ->
            {nil, :unknown}
        end
    end
  end

  # A box stamp is JSON: an ISO8601 string, or already a DateTime in a test
  # fixture. Anything else (nil, a number, a malformed string) is NOT a date and
  # must not silently become one.
  defp parse_stamp(%DateTime{} = at), do: at

  defp parse_stamp(stamp) when is_binary(stamp) do
    case DateTime.from_iso8601(stamp) do
      {:ok, at, _offset} -> at
      _ -> nil
    end
  end

  defp parse_stamp(_), do: nil

  @doc """
  Every LIVE `site-read-*` credential on `barkpark`, each with the ceiling above
  and whether it has crossed it — the READ half of this row, and the superset of
  `orphan_site_read_tokens/1` (an orphan is one census row with `orphan?: true`).

  Returns `{:ok, rows}` where each row is

      %{barkpark_slug:, workspace:, project:, id:, label:, site_slug:,
        inserted_at:, last_used_at:, expires_at:, expiry_source:, expired?:,
        orphan?:}

  or `{:error, :no_scope}` / `{:error, :unreadable}` on exactly the terms
  `orphan_site_read_tokens/1` states — "I could not look" is not "there are
  none". `expired?` is FALSE when `expiry_source` is `:unknown`: an unknown
  ceiling is not a crossed one, and the row carries the `:unknown` so the
  operator surface can say so instead of implying a clean bill of health.

  READ-ONLY. It rotates and revokes nothing.
  """
  @spec site_read_token_census(Barkpark.t()) ::
          {:ok, [map()]} | {:error, :no_scope | :unreadable}
  def site_read_token_census(%Barkpark{} = barkpark) do
    site_read_token_scan(barkpark, fn barkpark, ws, proj, token, live_slugs ->
      site_read_census_row(barkpark, ws, proj, token, live_slugs, DateTime.utc_now())
    end)
  end

  # One box token row -> a census row, or nil when it is not a LIVE site-read
  # credential. Three independent rejections, each of which has to be checked or
  # the census reports a row that is fine: it is already revoked; it is not a
  # site-read label at all; its id or label is not a readable string. Whether its
  # slug still names a live site is NOT a rejection here — it is the `orphan?`
  # flag, and `orphan_site_read_tokens/1` is this census filtered on it.
  defp site_read_census_row(%Barkpark{} = barkpark, ws, proj, token, live_slugs, now)
       when is_map(token) do
    id = Map.get(token, "id")
    label = Map.get(token, "label")

    with true <- is_binary(id) and id != "",
         true <- is_binary(label),
         true <- is_nil(Map.get(token, "revoked_at")),
         {:ok, slug} <- site_read_slug(label) do
      {expires_at, source} = site_read_token_expires_at(token)

      %{
        barkpark_slug: barkpark.slug,
        workspace: ws,
        project: proj,
        id: id,
        label: label,
        site_slug: slug,
        inserted_at: Map.get(token, "inserted_at"),
        last_used_at: Map.get(token, "last_used_at"),
        expires_at: expires_at,
        expiry_source: source,
        expired?: not is_nil(expires_at) and DateTime.compare(now, expires_at) != :lt,
        orphan?: not MapSet.member?(live_slugs, slug)
      }
    else
      _ -> nil
    end
  end

  defp site_read_census_row(_bp, _ws, _proj, _token, _live_slugs, _now), do: nil

  @doc """
  Rotate `site`'s public-read content token: mint a replacement, persist it, then
  revoke the incumbent — IN THAT ORDER, which is the whole point.

  THE SITE NEVER GOES DARK. The build is the only consumer of this credential and
  it runs unattended; a rejected token reaches a human as a broken build
  (`@site_read_token_rejected`), not an alert. So there is no instant in this
  function at which the site row names a credential the box will refuse:

    1. read the incumbent's box-side id (an `:unknown` inventory aborts BEFORE
       anything is minted — a rotate that cannot see what it replaces would
       simply add a second live credential and call it success);
    2. mint the replacement under the SAME `site_read_token_label/1` (both are
       live for the width of steps 3-4 — deliberate, and why step 4 revokes by
       ID, not by label);
    3. persist it onto the site row through the NARROW
       `Site.read_token_changeset/2` — if this fails the NEW token is revoked and
       the site keeps its old, still-live one;
    4. revoke the incumbent by the id from step 1.

  Returns `{:ok, site, :ok}` on a full rotation, `{:ok, site, :error}` when the
  new credential is live and persisted but the OLD one could not be confirmed
  dead (the site works; an orphan is now on the box and
  `mix barkpark_cloud.site_read_tokens` is how it is found), `{:ok, site, :none}`
  when there was no incumbent to revoke, or `{:error, reason}` with nothing
  changed.
  """
  @spec rotate_site_read_token(Site.t()) ::
          {:ok, Site.t(), :ok | :error | :none}
          | {:error, :noop | :unreadable | {:mint_failed, term()} | Ecto.Changeset.t()}
  def rotate_site_read_token(%Site{} = site) do
    with ws when is_binary(ws) and ws != "" <- site.bootstrap_workspace,
         proj when is_binary(proj) and proj != "" <- site.bootstrap_project,
         ds when is_binary(ds) and ds != "" <- site.bootstrap_dataset,
         %Barkpark{} = barkpark <- get_barkpark(site.barkpark_id) do
      label = site_read_token_label(site)

      case find_workspace_token(barkpark, ws, proj, label) do
        :unknown -> {:error, :unreadable}
        incumbent -> rotate_with_incumbent(barkpark, site, ws, proj, ds, label, incumbent)
      end
    else
      _ -> {:error, :noop}
    end
  end

  defp rotate_with_incumbent(barkpark, site, ws, proj, ds, label, incumbent) do
    case mint_public_read_token(barkpark, ws, proj, ds, label) do
      {:ok, plaintext} ->
        changeset =
          Site.read_token_changeset(site, %{read_token_encrypted: Vault.encrypt(plaintext)})

        case Repo.update(changeset) do
          {:ok, rotated} ->
            {:ok, rotated, revoke_rotated_incumbent(barkpark, ws, proj, label, incumbent)}

          {:error, changeset} ->
            # The site still names its OLD, still-live credential, so the only
            # thing that must not survive is the replacement we just minted.
            _ = revoke_freshly_minted(barkpark, ws, proj, label, incumbent)
            {:error, changeset}
        end

      {:error, reason} ->
        {:error, {:mint_failed, reason}}
    end
  end

  defp revoke_rotated_incumbent(_barkpark, _ws, _proj, _label, :absent), do: :none

  defp revoke_rotated_incumbent(barkpark, ws, proj, label, {:ok, id}),
    do: revoke_workspace_token(barkpark, ws, proj, id, label)

  # Undo a mint whose persist failed. Re-reading the inventory by label is the
  # only way to name the row we just created (the mint returns the plaintext, not
  # an id) — and the incumbent's id is EXCLUDED so a failed rollback can never
  # kill the credential the site is still using.
  defp revoke_freshly_minted(barkpark, ws, proj, label, incumbent) do
    keep = with {:ok, id} <- incumbent, do: id

    case list_workspace_tokens(barkpark, ws, proj) do
      {:ok, tokens} ->
        tokens
        |> Enum.filter(fn t ->
          is_map(t) and Map.get(t, "label") == label and is_nil(Map.get(t, "revoked_at")) and
            Map.get(t, "id") != keep
        end)
        |> Enum.each(&revoke_workspace_token(barkpark, ws, proj, Map.get(&1, "id"), label))

      :unknown ->
        Logger.warning(
          "site read token rotate on #{barkpark.slug}: the replacement for #{label} was minted " <>
            "but neither persisted nor revoked — it may be live on the box. Sweep with " <>
            "`mix barkpark_cloud.site_read_tokens`."
        )
    end
  end

  @doc """
  The box-side id of `site`'s LIVE public-read credential, looked up in the
  site's CURRENT `bootstrap_workspace`/`bootstrap_project` scope.

    * `{:ok, id}` — a live (never-revoked) token carries this site's label there
    * `:absent`   — the box listed the scope and no live token carries it (or the
                    site has no binding, so none was ever minted)
    * `:unknown`  — the inventory could not be read; "I could not look" is never
                    "it is not there"

  THIS EXISTS FOR THE REBIND, and the ORDER is the whole point. Tokens are listed
  per (workspace, project) and matched BY LABEL, and a rebind that changes only
  the DATASET keeps the same workspace/project — so the moment the replacement is
  minted, TWO live tokens carry `site-read-<slug>` in that one scope and a
  find-by-label revoke is a coin flip that can kill the credential the site just
  started using. Name the incumbent BEFORE the mint, revoke it BY ID after; that
  is exactly the discipline `rotate_site_read_token/1` documents in its step 1.
  """
  @spec site_read_token_id(Site.t()) :: {:ok, String.t()} | :absent | :unknown
  def site_read_token_id(%Site{} = site) do
    with ws when is_binary(ws) and ws != "" <- site.bootstrap_workspace,
         proj when is_binary(proj) and proj != "" <- site.bootstrap_project,
         %Barkpark{} = barkpark <- get_barkpark(site.barkpark_id) do
      find_workspace_token(barkpark, ws, proj, site_read_token_label(site))
    else
      _ -> :absent
    end
  end

  @doc """
  site-spawner `site-rebind-content`: REPOINT a static/node site at a different
  workspace/project/dataset and swap its scope-bound public-read credential.

  `attrs` carries the FULL new triple (`:bootstrap_workspace`,
  `:bootstrap_project`, `:bootstrap_dataset`), the PLAINTEXT `:read_token` the
  caller already minted against that new scope (encrypted here; the plaintext
  never lands in the DB), the observed `:content_binding_verdict` /
  `:content_binding_checked_at`, and optionally any settings the same PATCH moved
  (`:theme`, `:doc_type`, `:prebuilt_enabled`).

  `incumbent` is what `site_read_token_id/1` answered BEFORE the replacement was
  minted — see that function for why it cannot be looked up here.

  ONE `Repo.update` through the narrow `Site.content_binding_changeset/2`: the
  binding and the credential that authorizes it move together or not at all. A
  half-applied rebind (new dataset, old token) is a site that builds 403s.

  THEN the incumbent is revoked, BY ID, in the OLD scope — never before the
  persist, so there is no instant at which the row names a dead credential.

  A content-bound site that had NO content-publish secret (created without a
  dataset) gets one minted in that same write, and its box webhook registered
  best-effort after it — a rebind never leaves the site in the `:absent` mint gap
  `publish_trigger/1` reports.

  Returns `{:ok, site, :ok | :error | :none}` (the third element is the
  incumbent's fate: confirmed dead / could not confirm / there was none), or
  `{:error, changeset}` with NOTHING changed and the old credential untouched.
  """
  @spec rebind_site_content(Site.t(), map(), {:ok, String.t()} | :absent) ::
          {:ok, Site.t(), :ok | :error | :none} | {:error, Ecto.Changeset.t()}
  def rebind_site_content(%Site{} = site, attrs, incumbent) when is_map(attrs) do
    {plaintext, attrs} = Map.pop(attrs, :read_token)

    attrs =
      attrs
      |> Map.take([
        :bootstrap_workspace,
        :bootstrap_project,
        :bootstrap_dataset,
        :content_binding_verdict,
        :content_binding_checked_at,
        :theme,
        :doc_type,
        :prebuilt_enabled
      ])
      |> Map.put(:read_token_encrypted, encrypt_read_token(plaintext))

    fresh_secret = rebind_content_secret(site, attrs)

    changeset =
      case fresh_secret do
        nil ->
          Site.content_binding_changeset(site, attrs)

        secret ->
          site
          |> Site.content_binding_changeset(attrs)
          |> Ecto.Changeset.put_change(:content_webhook_secret_encrypted, Vault.encrypt(secret))
      end

    case Repo.update(changeset) do
      {:ok, rebound} ->
        revoked = revoke_rebound_incumbent(site, incumbent)
        register_rebound_content_webhook(site, rebound, fresh_secret)
        {:ok, rebound, revoked}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  # THE MINT GAP'S LAST PRODUCER (task-132be3a027100a1d). A content-bound site
  # created WITHOUT a dataset mints nothing (`maybe_mint_content_secret/1` has
  # nothing to bind), so when this rebind later binds one the site became
  # content-bound with NO content-publish secret: its receiver 404s every
  # delivery and the hourly reconciler can never repair it (it reveals, never
  # mints). The rebind is the owner's explicit request to bind content, so it
  # owes the trigger exactly as create does — minted in the SAME row write as the
  # binding, through the one generator. NEVER rotates: a site that already has a
  # secret keeps it (rotating would break the box row carrying the old one).
  defp rebind_content_secret(%Site{} = site, attrs) do
    dataset = Map.get(attrs, :bootstrap_dataset)

    if site.kind in @content_bound_kinds and is_binary(dataset) and dataset != "" and
         is_nil(site.content_webhook_secret_encrypted) do
      new_content_secret()
    end
  end

  # The box half, best-effort and never raising — the row is already committed.
  # A fresh secret registers exactly as the operator mint does. An EXISTING
  # secret whose dataset moved registers a row in the NEW dataset (webhooks are
  # dataset-scoped on the box) instead of waiting up to an hour for the
  # reconciler; both run in `:reconcile` mode, so a row that exists is left alone.
  defp register_rebound_content_webhook(_before, %Site{} = rebound, secret)
       when is_binary(secret),
       do: register_minted_content_webhook(rebound, secret)

  defp register_rebound_content_webhook(%Site{} = before, %Site{} = rebound, nil) do
    if before.bootstrap_dataset != rebound.bootstrap_dataset and
         publish_trigger(rebound) == :present do
      reconcile_one_content_webhook(rebound)
    else
      :noop
    end
  end

  defp encrypt_read_token(plaintext) when is_binary(plaintext) and plaintext != "",
    do: Vault.encrypt(plaintext)

  # nil reaches `validate_required(:read_token_encrypted)` and becomes a 422 —
  # never a silently blanked credential.
  defp encrypt_read_token(_plaintext), do: nil

  defp revoke_rebound_incumbent(_site, :absent), do: :none

  defp revoke_rebound_incumbent(%Site{} = site, {:ok, id}) do
    case get_barkpark(site.barkpark_id) do
      %Barkpark{} = barkpark ->
        revoke_workspace_token(
          barkpark,
          site.bootstrap_workspace,
          site.bootstrap_project,
          id,
          site_read_token_label(site)
        )

      _ ->
        :error
    end
  end

  # The scope walk shared by `orphan_site_read_tokens/1` and
  # `site_read_token_census/1`. ONE definition of "which (workspace, project)
  # pairs does this box serve content under" and ONE definition of unreadable, so
  # the census and the orphan sweep can never disagree about what they looked at.
  defp site_read_token_scan(%Barkpark{} = barkpark, row_fun) do
    sites = list_sites(barkpark)
    live_slugs = MapSet.new(sites, & &1.slug)

    scopes =
      [{barkpark.bootstrap_workspace, barkpark.bootstrap_project}]
      |> Enum.concat(Enum.map(sites, &{&1.bootstrap_workspace, &1.bootstrap_project}))
      |> Enum.filter(fn {ws, proj} ->
        is_binary(ws) and ws != "" and is_binary(proj) and proj != ""
      end)
      |> Enum.uniq()

    case scopes do
      [] ->
        {:error, :no_scope}

      scopes ->
        results =
          Enum.map(scopes, fn {ws, proj} ->
            {ws, proj, list_workspace_tokens(barkpark, ws, proj)}
          end)

        if Enum.all?(results, fn {_ws, _proj, r} -> r == :unknown end) do
          {:error, :unreadable}
        else
          rows =
            for {ws, proj, {:ok, tokens}} <- results,
                token <- tokens,
                row = row_fun.(barkpark, ws, proj, token, live_slugs),
                row != nil,
                do: row

          {:ok, rows}
        end
    end
  end

  @doc """
  Revoke ONE workspace token on `barkpark` by its box-side id — the operator
  action behind the orphan sweep below. `:ok` only on a 2xx from the box.

  Deliberately NOT a bulk verb, and deliberately id-addressed: the sweep hands a
  human a list, the human names the row. See
  `Mix.Tasks.BarkparkCloud.SiteReadTokens`, which re-derives the orphan set at
  revoke time and refuses any id that is not in it — so that tool can never kill
  a LIVE site's credential.
  """
  @spec revoke_workspace_token(Barkpark.t(), String.t(), String.t(), String.t(), String.t()) ::
          :ok | :error
  def revoke_workspace_token(%Barkpark{} = barkpark, workspace, project, token_id, label \\ "") do
    path =
      "/w/#{URI.encode(workspace)}/p/#{URI.encode(project)}/v1/tokens/#{URI.encode(token_id)}"

    case relay_admin(barkpark, :delete, path, nil) do
      {:ok, status, _resp} when status in 200..299 ->
        :ok

      other ->
        # A 404 is NOT read as "already gone". The box answers 404 both for a
        # token that holds no seat here AND from a box whose build predates the
        # revoke route entirely — and the second reading means the credential is
        # very much alive. Calling that `:ok` would be the exact false green this
        # row exists to remove.
        Logger.warning(
          "site read token revoke on #{barkpark.slug} did not take for #{label} " <>
            "(#{workspace}/#{project}, id #{token_id}): #{inspect(other)}"
        )

        :error
    end
  end

  @doc """
  THE CLEANUP PATH: every LIVE `site-read-*` credential on `barkpark` whose site
  no longer exists.

  A fix that only revokes on future deletes leaves today's orphans live forever —
  nothing on the box expires a `public-read` token and nothing in this repo ever
  listed them. This is the read that finds them.

  Method: collect every `(workspace, project)` pair this box is known to serve
  content under (its own bootstrap scope plus every live site's), list each
  scope's tokens, keep the ones that are LIVE (`revoked_at` null) and labelled
  `site-read-<slug>`, and report those whose `<slug>` names no site on this box.

  Returns `{:ok, orphans}` where each orphan is

      %{barkpark_slug:, workspace:, project:, id:, label:, site_slug:,
        inserted_at:, last_used_at:}

  or `{:error, :no_scope}` when the box has no workspace/project to look under,
  or `{:error, :unreadable}` when NO scope's inventory could be read — never an
  empty list, because "I could not look" must not render as "there are none".

  READ-ONLY BY CONSTRUCTION. It revokes nothing. Killing a live credential is an
  owner decision (a slug that names no CP site could still be a hand-minted token
  someone depends on), so this reports and `revoke_workspace_token/5` acts.
  """
  @spec orphan_site_read_tokens(Barkpark.t()) ::
          {:ok, [map()]} | {:error, :no_scope | :unreadable}
  def orphan_site_read_tokens(%Barkpark{} = barkpark) do
    case site_read_token_census(barkpark) do
      {:ok, rows} -> {:ok, Enum.filter(rows, & &1.orphan?)}
      {:error, _reason} = error -> error
    end
  end

  # The INVERSE of `site_read_token_label/1`. Anchored at the front and requiring
  # a non-empty remainder, so a label that merely CONTAINS the prefix is not read
  # as a site credential.
  defp site_read_slug("site-read-" <> slug) when slug != "", do: {:ok, slug}
  defp site_read_slug(_), do: :error

  # Read `barkpark`'s token inventory for one workspace scope.
  #
  #   {:ok, tokens} — the box answered with a list (possibly empty)
  #   :unknown      — the box did not answer, or answered something unreadable
  #
  # The two are DELIBERATELY distinct, for the same reason `find_content_webhook/3`
  # separates them: every consumer here is one step away from a destructive write.
  defp list_workspace_tokens(%Barkpark{} = barkpark, workspace, project) do
    path = "/w/#{URI.encode(workspace)}/p/#{URI.encode(project)}/v1/tokens"

    case relay_admin(barkpark, :get, path, nil) do
      {:ok, status, %{"tokens" => tokens}} when status in 200..299 and is_list(tokens) ->
        {:ok, tokens}

      _ ->
        :unknown
    end
  end

  # Look one LABEL up in `barkpark`'s token inventory for a workspace scope.
  #
  #   {:ok, id}  — a LIVE (never-revoked) token carries this label
  #   :absent    — the box answered with a list and no live token carries it
  #   :unknown   — the inventory could not be read
  #
  # `revoked_at` is part of the predicate: an already-revoked row is not
  # something to revoke again, and reporting it as `{:ok, id}` would turn a
  # correctly-dead credential into a spurious box call whose 404 we would then
  # (correctly) refuse to call success.
  defp find_workspace_token(%Barkpark{} = barkpark, workspace, project, label) do
    case list_workspace_tokens(barkpark, workspace, project) do
      {:ok, tokens} ->
        match =
          Enum.find(tokens, fn t ->
            is_map(t) and Map.get(t, "label") == label and is_nil(Map.get(t, "revoked_at"))
          end)

        case match do
          %{"id" => id} when is_binary(id) and id != "" -> {:ok, id}
          _ -> :absent
        end

      :unknown ->
        :unknown
    end
  end

  @doc """
  site-spawner W6 (charter D51): persist the Cloudflare-in-front edge binding on
  `site` — the seam the DNS writer (S4) and the domain-status rung (S5) bind to.

  Writes through the NARROW `Site.cf_binding_changeset/2` (containment: only the
  CF columns move; it can never rename or re-team the site), inside a transaction
  so the multi-column edge binding (domain + zone + record + serving_mode +
  tls_mode) lands atomically or not at all — a half-persisted binding (e.g. a
  serving_mode flipped to `cf_proxied` without its `cf_record_id`) would leave
  the box's TLS render and the status rung reading an inconsistent row.

  `attrs` carries any subset of the CF fields; the two mode enums are
  inclusion-validated, so a bad value is `{:error, changeset}`, never a bad row.
  With no CF account connected NOTHING calls this, so the standalone path is
  untouched and the row keeps its `direct`/`on_demand` defaults (charter D58).

  Returns `{:ok, %Site{}}` or `{:error, %Ecto.Changeset{}}`.
  """
  @spec set_cf_binding(Site.t(), map()) ::
          {:ok, Site.t()} | {:error, Ecto.Changeset.t()}
  def set_cf_binding(%Site{} = site, attrs) when is_map(attrs) do
    Repo.transaction(fn ->
      case site |> Site.cf_binding_changeset(attrs) |> Repo.update() do
        {:ok, updated} -> updated
        {:error, cs} -> Repo.rollback(cs)
      end
    end)
  end

  @doc """
  site-spawner W6 (charter D51): read `site`'s Cloudflare edge binding as a plain
  map — the reader the DNS writer and the domain-status rung resolve mode from
  (never the resolved IP, charter D56). A pure-standalone site returns its
  `direct`/`on_demand` defaults with nil CF handles.
  """
  @spec cf_binding(Site.t()) :: %{
          cf_domain: String.t() | nil,
          cf_zone_id: String.t() | nil,
          cf_record_id: String.t() | nil,
          serving_mode: String.t(),
          tls_mode: String.t(),
          cf_cert_path: String.t() | nil,
          cf_key_path: String.t() | nil
        }
  def cf_binding(%Site{} = site) do
    %{
      cf_domain: site.cf_domain,
      cf_zone_id: site.cf_zone_id,
      cf_record_id: site.cf_record_id,
      serving_mode: site.serving_mode,
      tls_mode: site.tls_mode,
      cf_cert_path: site.cf_cert_path,
      cf_key_path: site.cf_key_path
    }
  end

  @doc """
  THE TEAM-DRIFT CENSUS (task-69d84bc7f15c88d6): every site whose `team_id`
  differs from its box's `team_id`.

  `sites.team_id` is create-time-only (see `BarkparkCloud.Registry.Site`), so a
  box moved between teams out of band leaves its sites on the old team and every
  team-scoped site reader follows the stale column. No in-tree path moves a box,
  so a correct fleet reads `[]`; a non-empty answer names each drifted site with
  both team ids so an operator can re-stamp it.

  Read-only. `site_ids:` narrows to those sites (tests scope to their fixtures).
  """
  @spec site_team_drift(keyword()) :: [
          %{
            site_id: binary(),
            slug: String.t(),
            site_team_id: binary(),
            barkpark_id: binary(),
            barkpark_team_id: binary()
          }
        ]
  def site_team_drift(opts \\ []) do
    base =
      from(s in Site,
        join: b in Barkpark,
        on: b.id == s.barkpark_id,
        where: s.team_id != b.team_id,
        order_by: [asc: s.inserted_at, asc: s.id],
        select: %{
          site_id: s.id,
          slug: s.slug,
          site_team_id: s.team_id,
          barkpark_id: b.id,
          barkpark_team_id: b.team_id
        }
      )

    case Keyword.get(opts, :site_ids) do
      ids when is_list(ids) -> base |> where([s], s.id in ^ids) |> Repo.all()
      _ -> Repo.all(base)
    end
  end

  @doc "List a Team's sites across all of its barkparks, newest first."
  @spec list_sites_for_team(Team.t() | binary()) :: [Site.t()]
  def list_sites_for_team(team) do
    tid = team_id(team)

    Site
    |> where([s], s.team_id == ^tid)
    |> order_by([s], desc: s.inserted_at)
    |> Repo.all()
  end

  @doc """
  Every content-bound site that has been deployed at least once — the population
  `BarkparkCloud.Sites.TemplateFreshnessWorker` sweeps.

  "Deployed at least once" (`current_deployment_id` is set) is deliberate: a site
  that has never gone live has nothing to keep FRESH, and enqueueing its first
  build from a cron would deploy sites nobody asked for. Ordered oldest-first so
  the sweep is stable across ticks (the `:site_deploy` queue is concurrency 1).
  """
  @spec list_deployed_content_sites() :: [Site.t()]
  def list_deployed_content_sites do
    Site
    |> where([s], s.kind in ^@content_bound_kinds)
    |> where([s], not is_nil(s.current_deployment_id))
    |> where([s], not is_nil(s.bootstrap_dataset) and s.bootstrap_dataset != "")
    |> order_by([s], asc: s.inserted_at)
    |> Repo.all()
  end

  @doc "List sites running on `barkpark`, newest first."
  @spec list_sites(Barkpark.t() | binary()) :: [Site.t()]
  def list_sites(barkpark) do
    bp_id = barkpark_id(barkpark)

    Site
    |> where([s], s.barkpark_id == ^bp_id)
    |> order_by([s], desc: s.inserted_at)
    |> Repo.all()
  end

  @doc "Fetch a Site by id, or nil. A non-UUID id is nil (→ 404), never a 500."
  @spec get_site(binary()) :: Site.t() | nil
  def get_site(id) when is_binary(id) do
    case uuid_or_nil(id) do
      nil -> nil
      uuid -> Repo.get(Site, uuid)
    end
  end

  @doc """
  Fetch a Site by id OR by team-scoped slug, only if it belongs to `team` — the
  team-scoped read for the user-facing API. Returns `nil` if the site exists but
  is owned by another team (an existence leak protection: callers cannot
  distinguish "wrong team" from "no such site").

  `ref` is a UUID or a slug. A non-UUID `ref` falls back to a `(team_id, slug)`
  lookup, which the schema's unique index makes unambiguous — that pair names at
  most one row, so the slug arm can never widen the tenancy fence the uuid arm
  holds: BOTH arms filter on `team_id`, so a slug belonging to another team is
  `nil` (→ 404) exactly like a foreign uuid.

  This is what lets `POST /v1/sites/:id/rollback` (and every other
  `with_team_site` route — status, deploy, delete, settings, promote) accept the
  slug the user typed. Before it, the CLI had to resolve slug → uuid itself with
  a list-ALL `GET /v1/sites` first, a measured ~0.4 s round trip (Apple M4,
  N=10, live api.barkpark.cloud, 2026-09-16) paid by EVERY slug-addressed verb
  before its real request was even issued.
  """
  @spec get_team_site(Team.t() | binary(), binary()) :: Site.t() | nil
  def get_team_site(team, ref) when is_binary(ref) do
    tid = team_id(team)

    case uuid_or_nil(ref) do
      nil ->
        Site
        |> where([s], s.slug == ^ref and s.team_id == ^tid)
        |> Repo.one()

      uuid ->
        Site
        |> where([s], s.id == ^uuid and s.team_id == ^tid)
        |> Repo.one()
    end
  end

  @doc """
  Replace the Site's encrypted env blob with the JSON-encoded `env_map`. The
  plaintext is encrypted via `Vault.encrypt/1`; only ciphertext lands at rest.
  """
  @spec set_site_env(Site.t(), map()) ::
          {:ok, Site.t()} | {:error, Ecto.Changeset.t()}
  def set_site_env(%Site{} = site, env_map) when is_map(env_map) do
    json = Jason.encode!(env_map)

    site
    |> Site.changeset(%{env_encrypted: Vault.encrypt(json)})
    |> Repo.update()
  end

  @doc "Decrypt a Site's env blob back to a plaintext map. `{:ok, map} | :error | {:ok, %{}}` when unset."
  @spec reveal_site_env(Site.t()) :: {:ok, map()} | :error
  def reveal_site_env(%Site{env_encrypted: nil}), do: {:ok, %{}}

  def reveal_site_env(%Site{env_encrypted: ciphertext}) do
    with {:ok, json} <- Vault.decrypt(ciphertext),
         {:ok, map} <- Jason.decode(json) do
      {:ok, map}
    else
      _ -> :error
    end
  end

  @doc """
  Add `domain` to a Site's `domains` array. Domains are normalized (lower-cased,
  trimmed, trailing-dot stripped) and deduplicated.

  A hostname resolves to exactly ONE owning surface fleet-wide. Adding a domain
  already claimed anywhere in that namespace is rejected with
  `{:error, :domain_taken}` (→ 409) BEFORE it can reach the on-demand-TLS
  ask-gate. This closes the cross-team domain collision / takeover vector:
  without it two teams could both register `example.com`, the ask-gate would
  answer 200 for both, and cert issuance / DNS pointing became ambiguous (team B
  could claim a domain team A points DNS at).

  The collision test is `hostname_claimed?/2` — the SAME leaf `set_custom_host/2`
  calls, so the two claim doors cannot drift apart again. It was site-vs-site
  ONLY until then, which is precisely how the asymmetry survived:
  `custom_host_taken?/2` consulted Site domains, but nothing consulted
  `barkparks.custom_host` from this side, so a plain member could attach another
  team's live hostname to a site they controlled.

  Legit edges preserved:

    * Idempotent — a site re-adding a domain it already owns is a no-op `{:ok, site}`.
    * Apex ≠ subdomain — `example.com` and `www.example.com` are distinct names and
      do not collide (normalization only case-folds/trims, it does not collapse labels).
    * Reclaimable — a domain freed via `remove_site_domain/2` can later be claimed
      by another site.

  Returns `{:ok, site}`, `{:error, :domain_taken}`, or a validation
  `{:error, changeset}` for a malformed domain.
  """
  @spec add_site_domain(Site.t(), String.t()) ::
          {:ok, Site.t()} | {:error, :domain_taken} | {:error, Ecto.Changeset.t()}
  def add_site_domain(%Site{domains: existing} = site, domain) when is_binary(domain) do
    norm = normalize_domain(domain)

    # Idempotent: this site already owns the normalized domain. Answered BEFORE
    # the claim transaction on purpose — it claims nothing, so it must not queue
    # behind a racer holding this hostname's lock.
    if norm in existing do
      {:ok, site}
    else
      # ONE transaction for the check AND the write, so the per-hostname advisory
      # lock `hostname_claimed?/2` takes is still held when the row lands. See
      # `serialize_hostname_claim/2`.
      serialize_hostname_claim([norm], fn ->
        # Read BEFORE the pre-check, exactly as `set_custom_host/2` does: the
        # abandoned-url holders the pre-check is about to judge.
        takeover_ids = url_claim_holders(norm, nil)

        # Claimed anywhere else in the ONE hostname namespace — another site
        # (any team), a barkpark's `custom_host`, a foreign team's parent domain,
        # or a live provisioning FQDN. Reject before the ask-gate can answer 200
        # for two owners. Until this called `hostname_claimed?/2` it tested SITES
        # ONLY, so a site could take a hostname another team already served as its
        # `custom_host` — and no route existed to take it back.
        cond do
          hostname_claimed?(norm, except_site_id: site.id, team_id: site.team_id) ->
            {:error, :domain_taken}

          # THE DATABASE BACKSTOP. The advisory lock serialises only the doors
          # that take it; provisioning does not, so a url host committed after
          # the pre-check read the namespace is invisible to it. The
          # hostname_claims UNIQUE (host) index refuses it here, with the same
          # `{:error, :domain_taken}`.
          #
          # Only a well-formed domain is claimed: a malformed one is refused by
          # `Site.changeset/2` below, and keying it first would claim whatever
          # prefix the normaliser cut it down to.
          Regex.match?(Site.domain_format(), norm) and
              claim_site_hosts(site, [norm], %{norm => takeover_ids}) == :taken ->
            {:error, :domain_taken}

          true ->
            new_domains = Enum.uniq(existing ++ [norm])

            # WHAT THE DB-LEVEL UNIQUENESS TRIGGER (add_domain_cross_site_uniqueness
            # migration) ACTUALLY DOES — it is NOT the race backstop, and this
            # comment said it was. Its body is a plpgsql
            # `IF EXISTS (SELECT 1 FROM sites s WHERE s.id <> NEW.id AND d = ANY(s.domains))`
            # inside a BEFORE ROW trigger. That EXISTS runs under the SAME READ
            # COMMITTED snapshot rules as any other statement, so it CANNOT see a
            # concurrent uncommitted `sites` row. Because its snapshot is taken later
            # than the application check above, it NARROWS the window from
            # milliseconds to microseconds — it does not close it. Only a UNIQUE
            # INDEX, an EXCLUDE constraint, explicit locking, or SERIALIZABLE gives
            # mutual exclusion; what serialises this door is the per-hostname
            # `pg_advisory_xact_lock` taken in `hostname_claimed?/2` and held by the
            # transaction `serialize_hostname_claim/2` opened around this whole body.
            #
            # The trigger is still worth rescuing: it fires for writers that bypass
            # this door, raising a unique_violation we translate to the same friendly
            # {:error, :domain_taken} rather than a 500.
            try do
              site
              |> Site.changeset(%{domains: new_domains})
              |> Repo.update()
            rescue
              e in Postgrex.Error ->
                if e.postgres[:code] == :unique_violation do
                  {:error, :domain_taken}
                else
                  reraise e, __STACKTRACE__
                end
            end
        end
      end)
    end
  end

  @doc "Remove `domain` from a Site's `domains` array. No-op if absent."
  @spec remove_site_domain(Site.t(), String.t()) ::
          {:ok, Site.t()} | {:error, Ecto.Changeset.t()}
  def remove_site_domain(%Site{domains: existing} = site, domain) when is_binary(domain) do
    norm = normalize_domain(domain)
    new_domains = Enum.reject(existing, &(&1 == norm))

    # The array write and the claim release are ONE transaction: a released
    # claim with the domain still on the row (or the reverse) is never visible.
    serialize_hostname_claim([norm], fn ->
      with {:ok, updated} <- site |> Site.changeset(%{domains: new_domains}) |> Repo.update() do
        if norm in existing, do: release_site_host(site, norm)
        {:ok, updated}
      end
    end)
  end

  # ── Owner ruling #29 (2026-10-03, "DNS TXT check"): domain proof ────────────

  @doc """
  The team's verification row for `domain` (normalized), created with a fresh
  token on first ask. Its challenge (`DomainVerification.challenge/1`) is what a
  person publishes: `_barkpark-verify.<domain> TXT "barkpark-verify=<token>"`.
  """
  @spec domain_verification(Ecto.UUID.t(), String.t()) :: {:ok, DomainVerification.t()}
  def domain_verification(team_id, domain) when is_binary(team_id) and is_binary(domain) do
    norm = normalize_domain(domain)

    case Repo.get_by(DomainVerification, team_id: team_id, domain: norm) do
      %DomainVerification{} = row ->
        {:ok, row}

      nil ->
        %DomainVerification{}
        |> DomainVerification.changeset(%{
          team_id: team_id,
          domain: norm,
          token: DomainVerification.new_token()
        })
        |> Repo.insert(on_conflict: :nothing, conflict_target: [:team_id, :domain])
        |> case do
          # A racing insert won: read the winner's row back.
          {:ok, %DomainVerification{id: nil}} ->
            {:ok, Repo.get_by!(DomainVerification, team_id: team_id, domain: norm)}

          {:ok, row} ->
            {:ok, row}
        end
    end
  end

  @doc """
  Has `team_id` proven it controls `domain`? A row already `verified_at` answers
  `:ok` from the record; otherwise the TXT record is read NOW and, when it
  carries this team's token, the row is stamped. Unproven answers
  `{:error, {:unverified, challenge, observed_txt_values}}` — never a claim.
  """
  @spec prove_team_domain(Ecto.UUID.t(), String.t(), keyword()) ::
          :ok | {:error, {:unverified, map(), [String.t()]}}
  def prove_team_domain(team_id, domain, opts \\ []) do
    {:ok, row} = domain_verification(team_id, domain)

    cond do
      row.verified_at != nil ->
        :ok

      true ->
        case BarkparkCloud.DomainOwnership.txt_proven?(
               row.domain,
               DomainVerification.record_value(row.token),
               opts
             ) do
          :ok ->
            {:ok, _} =
              row
              |> DomainVerification.changeset(%{verified_at: DateTime.utc_now()})
              |> Repo.update()

            :ok

          {:error, observed} ->
            {:error, {:unverified, DomainVerification.challenge(row), observed}}
        end
    end
  end

  @doc """
  `add_site_domain/2` behind the ruling-#29 proof. A domain the site ALREADY
  holds stays idempotent (pre-ruling claims keep working untouched). Otherwise
  the site's team must have proven the domain (`prove_team_domain/3`).

  THE RECLAIM PATH: when the proven domain is held by a site of ANOTHER team,
  DNS decides. If the TXT record carries the claimant's token right now and NOT
  the holder team's, the holder's claim is released and the claimant's lands —
  the real owner takes back a name squatted before the ruling. A name held as a
  barkpark `custom_host` or a provisioning FQDN is not reclaimable here (those
  claims have their own A-record proof), and stays `:domain_taken`.
  """
  def add_site_domain_verified(%Site{domains: existing} = site, domain, opts \\ [])
      when is_binary(domain) do
    norm = normalize_domain(domain)

    cond do
      norm in existing ->
        {:ok, site}

      true ->
        with :ok <- prove_team_domain(site.team_id, norm, opts) do
          case add_site_domain(site, norm) do
            {:error, :domain_taken} -> maybe_reclaim_site_domain(site, norm, opts)
            other -> other
          end
        end
    end
  end

  defp maybe_reclaim_site_domain(site, norm, opts) do
    holder =
      Repo.one(
        from c in HostnameClaim,
          join: s in Site,
          on: s.id == c.site_id,
          where: c.host == ^norm and c.kind == "site_domain",
          select: s
      )

    with %Site{} = holder <- holder,
         true <- holder.team_id != site.team_id,
         {:ok, mine} <- domain_verification(site.team_id, norm),
         :ok <-
           BarkparkCloud.DomainOwnership.txt_proven?(
             norm,
             DomainVerification.record_value(mine.token),
             opts
           ),
         false <- holder_still_proves?(holder.team_id, norm, opts),
         {:ok, _released} <- remove_site_domain(holder, norm) do
      Logger.warning(
        "domain reclaim: #{norm} released from site #{holder.id} (team #{holder.team_id}) " <>
          "to site #{site.id} (team #{site.team_id}) on a fresh _barkpark-verify TXT proof"
      )

      add_site_domain(get_site(site.id) || site, norm)
    else
      _ -> {:error, :domain_taken}
    end
  end

  # Does the HOLDER's team's token sit in the TXT answer too? If both teams'
  # records are published, DNS has not decided between them — no reclaim.
  defp holder_still_proves?(holder_team_id, norm, opts) do
    case Repo.get_by(DomainVerification, team_id: holder_team_id, domain: norm) do
      nil ->
        false

      %DomainVerification{token: token} ->
        BarkparkCloud.DomainOwnership.txt_proven?(
          norm,
          DomainVerification.record_value(token),
          opts
        ) == :ok
    end
  end

  @doc "Does `site` already hold `domain` (normalized)? Pre-ruling claims count."
  def site_holds_domain?(%Site{domains: existing}, domain) when is_binary(domain),
    do: normalize_domain(domain) in (existing || [])

  @doc """
  Ruling #29 on the CREATE door: every domain a new site names must already be
  proven by `team_id`. Answers `:ok` or `{:error, {:unverified_domains,
  [challenge]}}` naming each unproven one.
  """
  def require_proven_domains(team_id, domains, opts \\ [])

  def require_proven_domains(team_id, domains, opts) when is_list(domains) do
    challenges =
      for d <- domains,
          is_binary(d),
          d != "",
          {:error, {:unverified, challenge, _}} <- [prove_team_domain(team_id, d, opts)],
          do: challenge

    if challenges == [], do: :ok, else: {:error, {:unverified_domains, challenges}}
  end

  def require_proven_domains(_team_id, _domains, _opts), do: :ok

  # Case-folded, trimmed, trailing-dot-stripped — the ONE normalization used for
  # BOTH the cross-site uniqueness guard and the ask-gate lookup, so `Example.com`
  # and `example.com` collide. Mirrors Site.normalize_domain/1 (the stored form).
  defp normalize_domain(d) when is_binary(d) do
    d |> String.downcase() |> String.trim() |> String.trim_trailing(".")
  end

  # ── Mutual exclusion for the hostname claim doors ──────────────────────
  #
  # The three claim doors (`add_site_domain/2`, `create_site/2`,
  # `set_custom_host/2`) are check-then-write. `BarkparkCloud.Repo` sets no
  # isolation level, so they run at stock READ COMMITTED: two concurrent claims
  # of one hostname each take their own snapshot, each sees the namespace free,
  # and BOTH commit. Being inside a `Repo.transaction` is NOT mutual exclusion —
  # it is what makes the window durable, not what closes it.
  #
  # Only four mechanisms actually serialise a check-then-write: a UNIQUE INDEX,
  # an EXCLUDE constraint, explicit locking, or SERIALIZABLE. We take the third.
  # Why not the others, priced:
  #
  #   * UNIQUE INDEX — `sites.domains` is an ARRAY column (`d = ANY(s.domains)`),
  #     so a plain unique index does not apply, and the namespace spans TWO
  #     tables (`sites.domains` and `barkparks.custom_host`) which one index
  #     cannot cover. `barkparks_custom_host_unique_idx` already covers exactly
  #     the one pair an index CAN cover.
  #   * EXCLUDE — single-table by construction, so it cannot span the two tables
  #     either; on `sites` alone it needs ACCESS EXCLUSIVE plus a validating scan
  #     and fails outright if prod already holds a duplicate.
  #   * SERIALIZABLE — a repo-wide isolation change with serialization-failure
  #     retries on every caller, for one narrow invariant.
  #
  # A per-hostname advisory transaction lock costs one round trip, needs NO
  # migration and NO new lock on a live table, and is the repo's own pattern
  # (20+ call sites in api/; `lock_team_for_quota/1` at the top of this module is
  # the same argument in `FOR UPDATE` form).
  #
  # STATED WEAKNESS: this is conventional, not structural. It serialises writers
  # that go through these doors; a writer that reaches `sites.domains` without
  # calling `hostname_claimed?/2` is not excluded. Putting the lock inside the
  # shared predicate — not at the three call sites — is what mitigates that.
  defp lock_hostname!(norm) do
    Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", ["hostname:" <> norm])
    :ok
  end

  # Run `fun` with the whole check-then-write inside ONE transaction, so the
  # advisory lock `hostname_claimed?/2` takes is still held when the row lands.
  # `pg_advisory_xact_lock` is released at COMMIT, so a lock taken OUTSIDE a
  # transaction is released at the end of its own implicit statement and
  # serialises nothing — that is the residue this wrapper removes. The doors do
  # already run inside a transaction incidentally (via `Accounts.audit/3`), but
  # incidentally is not a guarantee, and a door that lost its audit wrapper would
  # silently lose its mutual exclusion.
  #
  # `hostnames` are locked UP FRONT and SORTED. Sorted because a multi-domain
  # create that locked in caller order could deadlock against a racer claiming
  # the same set in the other order; up front because a lock taken lazily (as
  # `Enum.find/2` short-circuits) leaves the domains past the first collision
  # unprotected for the write that follows.
  #
  # Joins an enclosing transaction when there is one; `fun`'s own return value is
  # passed through unchanged, so each door keeps its own error vocabulary
  # (`{:error, :domain_taken}` here, `{:error, :taken}` there).
  defp serialize_hostname_claim(hostnames, fun) do
    take_locks = fn ->
      hostnames |> Enum.uniq() |> Enum.sort() |> Enum.each(&lock_hostname!/1)
    end

    if Repo.in_transaction?() do
      take_locks.()
      fun.()
    else
      {:ok, result} =
        Repo.transaction(fn ->
          take_locks.()
          fun.()
        end)

      result
    end
  end

  # ── ONE hostname namespace, ONE predicate ──────────────────────────────
  #
  # A hostname answers on exactly ONE surface across our boxes. TWO doors can
  # claim one: a Site's `domains` array (`add_site_domain/2` on attach,
  # `create_site/2` on create) and a barkpark's `custom_host`
  # (`set_custom_host/2`). Until this leaf existed the two doors ran DIFFERENT
  # collision tests — four surfaces on the custom_host side, other-sites-only on
  # the site side — and every hardening commit widened ONE of them (#11708 added
  # the provisioning-FQDN leg, #11785 trimmed its SQL; neither touched the site
  # side). A second copy would drift the same way, so both doors now call DOWN
  # into this one. The merge is legal because both callers live in THIS module:
  # neither predicate has to depend on the other, and nothing calls upward.
  #
  # `opts` carry the SELF-EXCLUSIONS — the only thing the two doors legitimately
  # differ on:
  #
  #   * `:except_site_id`     — the site doing the claiming; its own array is not
  #     a conflict with itself. `nil` on the custom_host door: a barkpark is
  #     never a Site, so every site row there is somebody else's surface.
  #   * `:except_barkpark_id` — the barkpark doing the claiming; re-attaching the
  #     host you already answer on is an idempotent no-op, not a conflict. `nil`
  #     on the site door — deliberately: a Site and its own box are still two
  #     upstreams and one hostname cannot route to both. That is exactly the
  #     strictness the custom_host door has always applied in the other direction
  #     (its Site leg excludes no site, not even a sibling on the same box), so
  #     making the site door strict is symmetry, not a new rule.
  #   * `:team_id`            — whose parent domains you may nest under.
  #
  # Decode shared, render per surface: what each door DOES with a collision stays
  # its own (`{:error, :domain_taken}` here, `{:error, :taken}` there). Only the
  # DECODING — which surfaces count as a claim — is one implementation.
  defp hostname_claimed?(norm, opts) do
    except_site_id = Keyword.get(opts, :except_site_id)
    except_barkpark_id = Keyword.get(opts, :except_barkpark_id)
    team_id = Keyword.fetch!(opts, :team_id)

    # THE MUTUAL EXCLUSION, taken BEFORE the first SELECT. Locking after reading
    # serialises nothing — the stale verdict is already in hand. Living in the
    # shared predicate rather than at the three call sites is deliberate: every
    # claim door inherits it, and a FOURTH door cannot forget it.
    lock_hostname!(norm)

    site_domain_claimed?(norm, except_site_id) or
      barkpark_custom_host_claimed?(norm, except_barkpark_id) or
      foreign_custom_host_suffix?(norm, team_id) or
      provisioning_fqdn_taken?(norm, except_barkpark_id)
  end

  # Is `norm` registered to a Site? `except_site_id` drops ONE row from the walk;
  # `nil` drops none. The nil case CANNOT be an unconditional `s.id != ^nil` —
  # SQL `id != NULL` is never true, which would empty the walk and answer "free"
  # for every registered name (the same trap `exclude_self_claim/2` documents).
  defp site_domain_claimed?(norm, except_site_id) do
    Site
    |> where([s], fragment("? = ANY(?)", ^norm, s.domains))
    |> exclude_site(except_site_id)
    |> select([s], 1)
    |> limit(1)
    |> Repo.one()
    |> case do
      nil -> false
      _ -> true
    end
  end

  defp exclude_site(query, nil), do: query
  defp exclude_site(query, site_id), do: where(query, [s], s.id != ^site_id)

  @doc """
  Resolve `domain` to its single owning Site, or `nil`. Case-folded lookup. With
  the cross-site uniqueness guard in `add_site_domain/2`, a registered domain
  belongs to exactly one site — this is the ask-gate's owner-resolution view of
  the normalized-uniqueness model (a 200 from `domain_registered?/1` maps to this
  one owner, never an ambiguous pair).
  """
  @spec domain_owner_site(String.t()) :: Site.t() | nil
  def domain_owner_site(domain) when is_binary(domain) do
    norm = normalize_domain(domain)

    Site
    |> where([s], fragment("? = ANY(?)", ^norm, s.domains))
    |> limit(1)
    |> Repo.one()
  end

  @doc """
  Shape-validate `domain` for `barkpark` WITHOUT persisting: `{:ok, normalized}`
  or `{:error, changeset}`. The router's attach flow runs this FIRST so the V2
  DNS-ownership pre-check (`BarkparkCloud.DomainOwnership`) sees the normalized
  host and runs only for well-formed EXTERNAL FQDNs — a malformed domain is a
  422 before any resolver call, and nothing is written on a failed ownership
  proof. `set_custom_host/2` re-runs the same changeset at persist time.
  """
  @spec validate_custom_host(Barkpark.t(), term()) ::
          {:ok, String.t()} | {:error, Ecto.Changeset.t()}
  def validate_custom_host(%Barkpark{} = barkpark, domain) do
    changeset = Barkpark.custom_host_changeset(barkpark, %{custom_host: domain})

    if changeset.valid? do
      {:ok, Ecto.Changeset.fetch_field!(changeset, :custom_host)}
    else
      {:error, %{changeset | action: :validate}}
    end
  end

  @doc """
  Attach custom domain `domain` — a platform-zone host
  (`gyldendal.barkpark.cloud`) or, since attach-domain V2, an arbitrary
  customer-owned FQDN (`barkpark.jarl.no`) — to `barkpark`: the persist half of
  the attach flow, run BEFORE `enqueue_attach_domain_job/1` so the worker's
  claim payload (and the TLS ask-gate) read the host off the row. The V2
  DNS-ownership proof for external FQDNs lives ABOVE this call (the router's
  pre-check + the worker's re-check), not here.

  Validation + normalization live in `Barkpark.custom_host_changeset/2` (one
  label under the platform zone, or a well-formed external FQDN). On top of
  that, the host must not already be claimed by ANY other surface that answers
  on our boxes — a Site domain, another barkpark's `custom_host` (exact, or as
  a PARENT domain owned by a different team: `sub.barkpark.jarl.no` is refused
  while `barkpark.jarl.no` belongs to someone else), or ANOTHER barkpark's
  provisioning FQDN (its `url` host, compared NORMALISED — a url-held FQDN and
  a custom_host are ONE namespace) — each of those would silently
  shadow or be shadowed by the attach. Taken → `{:error, :taken}`. The
  pre-check is check-then-write; the atomic backstop is the `hostname_claims`
  row this call writes in the same transaction (UNIQUE over the host, whichever
  column claimed it), so a url/custom_host race lost to a concurrent
  provisioning insert answers the same `:taken`. A site-domain race is still
  serialised only by the advisory lock.

  RE-ATTACH IS REFUSED, not overwritten
  (`cch-w54-bl-re-attaching-a-domain-orphans-the-previous-record-on-a-live-box`).
  A row that already carries a `custom_host` and is handed a DIFFERENT one gets
  `{:error, {:already_attached, existing}}` before anything is written. Driven
  2026-09-03 on pre-fix main: `POST .../domain host-a` → 202, then
  `POST .../domain host-b` → 202, row flips to `host-b`, and
  `domain_registered?("host-a")` goes `true → false` with `/v1/tls/ask` for
  host-a flipping `200 → 404`. The A record the attach worker already published
  for host-a survives that flip on a LIVE, still-billed box, and the control
  plane no longer holds the host that would let anything find it again — an
  orphan with no owner. There is NO detach verb on this surface to sequence
  instead (`grep -rn detach_domain cloud/` is empty; `DELETE
  /v1/sites/:id/domains` frees a SITE domain, a different surface), so the
  honest fix is the refusal: it cannot strand a record, and it never has to
  guess whether an unwritten teardown ran.

  Re-attaching the SAME host is still `{:ok, _}` — that is the documented
  recovery path after a failed attach job (`fail_attach_domain_job/3`), and it
  strands nothing because there is no previous record to lose. Comparison is on
  the CHANGESET-NORMALIZED host, so `" Host-A.Barkpark.Cloud. "` is recognised
  as the host already on the row.

  Returns `{:ok, %Barkpark{}}`, `{:error, {:already_attached, existing_host}}`,
  `{:error, :taken}`, or a validation `{:error, %Ecto.Changeset{}}` for a
  malformed domain.
  """
  @spec set_custom_host(Barkpark.t(), term()) ::
          {:ok, Barkpark.t()}
          | {:error, :taken | {:already_attached, String.t()} | Ecto.Changeset.t()}
  def set_custom_host(%Barkpark{} = barkpark, domain) do
    changeset = Barkpark.custom_host_changeset(barkpark, %{custom_host: domain})

    cond do
      not changeset.valid? ->
        {:error, %{changeset | action: :update}}

      # The re-attach gate. Ordered AFTER validation (a malformed domain is a
      # syntax verdict whatever the row holds) and BEFORE the taken walk and
      # the write, so no re-attach reaches `Repo.update/1`.
      reattach_of_different_host?(barkpark, changeset) ->
        {:error, {:already_attached, barkpark.custom_host}}

      true ->
        norm = Ecto.Changeset.fetch_field!(changeset, :custom_host)

        # ONE transaction over the taken-walk AND the write, holding this
        # hostname's advisory lock. `barkparks_custom_host_unique_idx` already
        # makes the custom_host<->custom_host pair atomic (which is why the
        # unique_violation rescue below is honest), but it covers ONE of the four
        # legs `custom_host_taken?/2` walks — a racing SITE claim of the same
        # hostname is not an index collision at all. The lock covers all four.
        #
        # The lock serialises only the doors that take it; provisioning does not.
        # So the pre-check stays (it gives the friendly refusal) and the
        # `hostname_claims` UNIQUE index is the atomic backstop behind it: a
        # provisioning url host committed after our pre-check read the
        # namespace makes `claim_hostname/4` answer `:taken` — the SAME refusal.
        serialize_hostname_claim([norm], fn ->
          takeover_ids = url_claim_holders(norm, barkpark.id)

          cond do
            custom_host_taken?(norm, barkpark) ->
              {:error, :taken}

            claim_hostname(norm, {:barkpark, barkpark.id}, "custom_host", takeover_ids) ==
                :taken ->
              {:error, :taken}

            true ->
              changeset |> Repo.update() |> translate_custom_host_conflict()
          end
        end)
    end
  end

  # Does this write REPLACE a custom_host the row already holds? Both sides are
  # normalized — the stored value by the changeset that wrote it, the incoming
  # one by the changeset above — so the same host in a different spelling is a
  # re-attach of ITSELF (allowed), not a replacement.
  defp reattach_of_different_host?(%Barkpark{custom_host: existing}, changeset)
       when is_binary(existing) and existing != "" do
    Ecto.Changeset.fetch_field!(changeset, :custom_host) != existing
  end

  defp reattach_of_different_host?(%Barkpark{}, _changeset), do: false

  # Is `norm` (already normalized by the changeset) claimed anywhere else on
  # our boxes? Four surfaces, fail-closed OR: a Site's domains array, ANOTHER
  # barkpark's custom_host (self is excluded — re-attaching your own host is an
  # idempotent no-op, not a conflict), a DIFFERENT team's custom_host as a
  # PARENT of `norm` (attach-domain V2: you may nest under your own attached
  # domain, never under someone else's), or ANOTHER barkpark's provisioning
  # FQDN (`url` stores `https://<fqdn>`; self is excluded there too, so a row
  # may attach the host it already answers on).
  #
  # Those four legs ARE `hostname_claimed?/2`, which the Site claim doors call
  # too — this head only names the barkpark's self-exclusions. It is a thin
  # adapter ON PURPOSE: the four-leg list must exist in exactly one place, or the
  # next hardening commit widens one door and leaves the other where it was.
  defp custom_host_taken?(norm, %Barkpark{id: self_id, team_id: team_id}) do
    hostname_claimed?(norm, except_barkpark_id: self_id, team_id: team_id)
  end

  # Does `norm` sit UNDER a custom_host owned by a different team? The stored
  # custom_host is changeset-validated ([a-z0-9.-] only), so it is safe on the
  # right side of LIKE — it can never smuggle a wildcard.
  defp foreign_custom_host_suffix?(norm, team_id) do
    Barkpark
    |> where([b], not is_nil(b.custom_host) and b.team_id != ^team_id)
    |> where([b], fragment("? LIKE '%.' || ?", ^norm, b.custom_host))
    |> select([b], 1)
    |> limit(1)
    |> Repo.one()
    |> case do
      nil -> false
      _ -> true
    end
  end

  # Does a barkpark hold `norm` as its `custom_host`? `except_barkpark_id` drops
  # ONE row (self); `nil` drops none — the same nil-trap as
  # `site_domain_claimed?/2`, so the exclusion is a conditional `where`, never
  # `b.id != ^nil`.
  #
  # NAMED `other_barkpark_custom_host?/2` until #14458 (3b34f91fc) folded the four
  # legs into `hostname_claimed?/2` and renamed this one. The old spelling now
  # survives nowhere in the tree, which is worth knowing when a filed defect asks
  # for a change to a function by that name.
  #
  # THE ASYMMETRY WITH `provisioning_fqdn_claim/2` IS DELIBERATE: this leg has NO
  # abandonment carve-out, and it must not grow one
  # (`dr-w25-bl-gyldendal-taker-is-also-a-ghost`, ruled 2026-09-10). The two
  # columns are not the same kind of name:
  #
  #   * `url` is a PLATFORM-MINTED provisioning FQDN (`<slug>-<hex>.barkpark.cloud`).
  #     Nobody chose it, nobody points DNS at it by hand, and a row that never
  #     came up leaves it squatted with no owner able to release it — the June-29
  #     squat the carve-out exists to unstick.
  #   * `custom_host` is a CUSTOMER'S DELIBERATE CLAIM on a name they control the
  #     DNS for. Quietness is not abandonment of a NAME. Releasing it from a row
  #     that has merely gone quiet is a hostname takeover: the next attach wins
  #     the name, `/v1/tls/ask` starts answering 200 for the new owner, and the
  #     original customer's cert renewal fails the next time Caddy asks — the
  #     precise outcome charter D457 forbids ("DO NOT de-register
  #     `gyldendal.barkpark.cloud` from `/v1/tls/ask` — the 200 belongs to team
  #     Gyldendal's LEGITIMATE `custom_host`") and D605 re-affirms by keeping the
  #     ask-gate name-bound.
  #
  # `last_seen_at IS NULL` cannot carry this weight in either direction. It means
  # the AGENT never phoned home; it says nothing about the APP. Driven live
  # 2026-09-10 against `gyldendal.barkpark.cloud` (see
  # `c318eed604:tooling/grip/ledger/dr-w25-gyldendal-taker-probe-2026-09-10.md`): the box at
  # 116.203.98.0 answers 302, `/status.json` reports `operational` on database,
  # migrations and plugins, and `uptime_seconds` 5_568_983 = 64.5 days unbroken —
  # while its Let's Encrypt certificate was RENEWED on 2026-09-05, i.e. the
  # platform's own ask-gate authorised issuance for that name five days ago. A row
  # the abandonment predicate would call a ghost is a continuously serving,
  # cert-renewing customer instance.
  #
  # And porting the carve-out here would not even move the row that motivated the
  # ask: `provisioning_fqdn_claim/2`'s three legs are ANDed, and
  # `:active_subscription` alone holds the claim for a team on a live plan
  # (charter D443 measured the silence-only predicate 0-for-3 on live data —
  # yo/forever, Gyldendal/supporter, Guerrilla/forever were ALL entitled). The
  # asymmetry is therefore not a gap; the symmetric version is a takeover vector
  # that buys nothing.
  defp barkpark_custom_host_claimed?(norm, except_barkpark_id) do
    Barkpark
    |> where([b], b.custom_host == ^norm)
    |> exclude_self_claim(except_barkpark_id)
    |> select([b], 1)
    |> limit(1)
    |> Repo.one()
    |> case do
      nil -> false
      _ -> true
    end
  end

  # Does ANOTHER row already answer on `norm` as its provisioning FQDN? A
  # url-held FQDN and a custom_host occupy ONE hostname namespace — the two
  # partial unique indexes (`barkparks_url_unique_idx`,
  # `barkparks_custom_host_unique_idx`) are DISJOINT and structurally cannot
  # see across them. This pre-check gives the friendly refusal; the atomic
  # backstop behind it is `hostname_claims` (one row per claimed host,
  # UNIQUE (host)), written by `set_custom_host/2` and the provisioning insert.
  #
  # Self is EXCLUDED, exactly as `barkpark_custom_host_claimed?/2` does it: a row
  # attaching the host it ALREADY serves (its own provisioning FQDN — e.g.
  # re-attaching to re-run the DNS upsert after a repair) shadows nobody, so
  # refusing it would only block a legitimate re-attach. Excluding self cannot
  # widen the walk for anyone else: `claim_leg/2` is evaluated per OTHER row, so
  # every leg that would have held the name against a stranger still holds it.
  defp provisioning_fqdn_taken?(norm, self_id) do
    case provisioning_fqdn_claim(norm, self_id) do
      :free ->
        false

      {:held, leg, why} ->
        Logger.info("custom_host refused for #{norm}: leg=#{leg} — #{why}")
        true
    end
  end

  @doc """
  Does any row's provisioning FQDN still hold the name `host`, and if so WHICH
  leg holds it? `:free` (no row, or the only rows are genuinely abandoned) or
  `{:held, leg, why}` — `leg` is the atom naming the refusing leg and `why` is
  the operator-facing sentence.

  ABANDONED rows do not hold a name claim. A row whose agent NEVER phoned home
  (last_seen_at nil — every live instance reports within a minute of
  provisioning), that is older than `@abandoned_claim_after_days`, and that has
  no active job in flight is a provisioning ghost (seen live 2026-07-08: a
  June-29 pre-registry-era attempt squatted gyldendal.barkpark.cloud forever
  with no owner able to release it). Excluding it lets a legitimate attach
  reclaim the name; the ghost row itself stays untouched (it is dead weight,
  not a conflict).

  `last_seen_at IS NULL` alone is NOT abandonment — it means the AGENT never
  phoned home, which says nothing about whether the PLATFORM is still dialling
  the box. Measured 2026-08-08 on live data, the silence-only carve-out was
  0-for-3: every row it would have released was on a live subscription, and one
  of them was still being polled every ~15 minutes with its decrypted admin
  bearer token. So three independent AND-legs guard the release, any ONE of
  which keeps the claim:

    * `:admin_credential` — the row holds `admin_token_encrypted`. A row the
      platform can still decrypt a bearer token FOR is by definition not
      abandoned; releasing its name hands the next tenant a hostname the
      platform keeps dialling with someone else's live credential. HARD BLOCK,
      independent of `last_seen_at`.
    * `:recent_usage_sample` — a `usage_samples` row inside the last 24h. The
      sampler only writes for instances it actually reaches out to; a sample is
      proof of an in-flight platform→instance transmission. HARD BLOCK,
      independent of `last_seen_at`.
    * `:active_subscription` — the owning team is ENTITLED right now:
      `Billing.entitled?/1` over its live (`active` or `past_due`)
      subscription. We do not release the name of something a customer is
      paying for; a past_due row inside its grace window is still a billed
      customer.

      The entitlement call is deliberate and the SQL flag alone is NOT enough.
      `subscriptions.status` is only `active | canceled | past_due`, and
      nothing ever moves a lapsed row off `active`: every signup grants a
      `trial` subscription (`Billing.grant_trial/1`, from BOTH signup paths),
      and `TrialExpiryWorker` expires it by enqueueing deprovision jobs while
      writing no status at all — expiry is read at CALL TIME off
      `current_period_end`. `plan: "free"` is likewise a permanent `active`
      row for a team paying nothing. So a raw `status IN ('active','past_due')`
      read is true, forever, for essentially every team that ever signed up:
      it would swallow the entire carve-out and hand back the
      unreleasable-name bug this whole carve-out exists to fix (the June-29
      gyldendal squat above). `Billing.entitled?/1` is the platform's own
      answer to "are we still serving this team" — the same predicate the
      managed-launch gate reads — so this leg asks IT rather than keeping a
      second copy of the rule here to drift.

  Widening the carve-out means deleting a leg here, and the refusal names which
  leg refused so that cost is visible before anyone does.

  The stored `url` is matched NORMALISED, never string-equal to
  `"https://" <> host`: surrounding whitespace trimmed, scheme stripped,
  everything from the first character outside the hostname alphabet cut (port,
  path, query, fragment), trailing dot dropped, case folded. Matching one exact
  spelling of the origin reads only one of the ways the column is written and
  lets every other spelling of the SAME hostname through — that is the hole this
  walk closes.

  `self_id` (the /2 head; `/1` passes `nil` and excludes nobody) drops the
  asking row from the walk, so a row may attach the host it already answers on.
  One thing this walk deliberately does NOT do, pre-existing and owned
  elsewhere: a self-attach still runs the real persist-and-enqueue path
  (`persist_and_enqueue_domain`, `web/router.ex`), so it enqueues an
  attach_domain job and a DNS upsert — reasoned idempotent, not driven by a test
  here.

  The re-attach orphan this note used to disclaim
  (`cch-w54-bl-re-attaching-a-domain-orphans-the-previous-record-on-a-live-box`)
  is CLOSED, and not here: `set_custom_host/2` refuses a write that would
  replace a `custom_host` the row already holds
  (`{:error, {:already_attached, existing}}`), so this walk never sees the
  second host at all.
  """
  @spec provisioning_fqdn_claim(String.t()) :: :free | {:held, atom(), String.t()}
  def provisioning_fqdn_claim(host) when is_binary(host), do: provisioning_fqdn_claim(host, nil)

  @spec provisioning_fqdn_claim(String.t(), Ecto.UUID.t() | nil) ::
          :free | {:held, atom(), String.t()}
  def provisioning_fqdn_claim(host, self_id) when is_binary(host) do
    norm = normalize_claim_host(host)
    cutoff = DateTime.add(DateTime.utc_now(), -@abandoned_claim_after_days, :day)
    sample_cutoff = DateTime.add(DateTime.utc_now(), -@recent_sample_window_hours, :hour)

    Barkpark
    |> where(
      [b],
      # The `btrim` is load-bearing, not cosmetic: without it this fragment and
      # its Elixir twin `normalize_claim_host/1` DISAGREED on every
      # leading-whitespace spelling. The scheme regex is anchored, so ` https://h`
      # missed it, and the next step (`[^a-z0-9.-].*$`) then ate the string from
      # its first character — the whole stored url normalised to `""`, matched
      # nothing, and `provisioning_fqdn_claim/2` answered `:free` for a hostname
      # a LIVE box serves. The character set is exactly the 25 codepoints
      # `String.trim/1` strips (Unicode `White_Space`).
      #
      # Every C0 control in that set is spelled `\uXXXX`, never `\t`/`\v`/`\f`:
      # PostgreSQL 15 has no `\v` case in its escape-string lexer, so there
      # `E'\v'` is the LETTER v ("any other character following a backslash is
      # taken literally"), while 16+ reads it as U+000B. That one-character
      # difference broke the twins BOTH ways on 15 — U+000B was not trimmed (a
      # VT-led url normalised to `""` again), and the letter `v` WAS, so a
      # stored `https://host.tv` normalised to `host.t` and the claim answered
      # `:free` for a live `.tv` box. `\uXXXX` is documented and reads the same
      # on every supported server. The set's LENGTH is 25 under either
      # spelling, so only membership testing catches this;
      # `registry_claim_host_normaliser_test.exs` drives all 25 codepoints
      # through both twins for exactly that reason.
      fragment(
        "regexp_replace(regexp_replace(regexp_replace(btrim(lower(?), E'\\u0009\\u000a\\u000b\\u000c\\u000d\\u0020\\u0085\\u00a0\\u1680\\u2000\\u2001\\u2002\\u2003\\u2004\\u2005\\u2006\\u2007\\u2008\\u2009\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000'), '^[a-z][a-z0-9+.-]*://', ''), '[^a-z0-9.-].*$', ''), '\\.+$', '') = ?",
        b.url,
        ^norm
      )
    )
    |> exclude_self_claim(self_id)
    |> select([b], %{
      id: b.id,
      team_id: b.team_id,
      last_seen_at: b.last_seen_at,
      inserted_at: b.inserted_at,
      has_admin_token: not is_nil(b.admin_token_encrypted),
      active_job: b.id in subquery(active_job_barkpark_ids()),
      recent_sample:
        fragment(
          "EXISTS (SELECT 1 FROM usage_samples us WHERE us.barkpark_id = ? AND us.measured_at >= ?)",
          b.id,
          ^sample_cutoff
        ),
      live_subscription:
        fragment(
          "EXISTS (SELECT 1 FROM subscriptions s WHERE s.team_id = ? AND s.status IN ('active','past_due'))",
          b.team_id
        )
    })
    |> Repo.all()
    |> Enum.find_value(:free, &claim_leg(&1, cutoff))
  end

  @doc """
  The claim refusal, RENDERED FOR THE CALLER — the wire half of
  `provisioning_fqdn_claim/2`, and the whole reason it exists is that the leg
  used to reach nobody.

  `provisioning_fqdn_claim/2` names WHICH leg holds a hostname and writes a
  careful operator sentence for it. Until this function, that pair reached a
  human through exactly ONE path: the `Logger.info` in
  `provisioning_fqdn_taken?/2`, a server log with no UI, no alert and no CLI
  surface. The API answered `409 {"error":"taken"}` and dropped both, so the
  operator staring at a refusal could not tell "somebody is paying for that
  name" from "a provisioning job is mid-flight, wait a minute" — two refusals
  with opposite remedies rendered as one word.

  Returns a map to MERGE onto a refusal body: `%{}` when this walk does not
  hold the name (some OTHER surface does — a Site domain, another instance's
  `custom_host` — and this function has nothing to say about those), or
  `%{claim_leg: "<leg>", detail: "<caller-safe sentence>"}`.

  ## THE DISCLOSURE DECISION — why the operator sentence does NOT go on the wire

  Every sentence `claim_leg/2` writes opens `row <uuid>`, and three of them
  characterise the holder further ("belongs to a team with a live subscription
  that is still ENTITLED", "phoned home at <timestamp>"). The 409 is answered
  to the CALLER WHO ASKED FOR THE HOSTNAME, who is routinely a DIFFERENT team
  than the holder — that is the ordinary shape of a name collision. Relaying
  those sentences verbatim would hand a stranger a foreign instance's primary
  key and its liveness timeline, which is the same class of leak the
  `/credentials` and `/bootstrap` routes fail closed on. So the full sentence
  stays where it already was, in the Logger line, and the wire gets two things
  that name no row:

    * `claim_leg` — the leg ATOM. The categories themselves say nothing about
      WHO: `active_subscription` is a fact about the hostname the caller
      already typed, not an identifier for anybody.
    * `detail` — a per-leg sentence written FOR the caller, in the second
      person where it can be, carrying the remedy and no identity.

  The mapping is TOTAL over `claim_leg/2`'s legs and falls back for an
  unrecognised one, so a leg added there can never leak by accident: a new
  atom renders the generic sentence until somebody writes it a caller-facing
  one. The atom itself still reaches the wire, because a coarse category is
  the part that was worth carrying.
  """
  @spec provisioning_fqdn_claim_disclosure(String.t(), Ecto.UUID.t() | nil) :: map()
  def provisioning_fqdn_claim_disclosure(host, self_id \\ nil) when is_binary(host) do
    case provisioning_fqdn_claim(host, self_id) do
      :free -> %{}
      {:held, leg, _why} -> %{claim_leg: Atom.to_string(leg), detail: caller_claim_detail(leg)}
    end
  end

  # The caller-facing half of each leg's sentence: the same verdict
  # `claim_leg/2` reaches, with the row id, the team and the timestamp taken
  # OUT and the remedy left IN.
  defp caller_claim_detail(:admin_credential),
    do:
      "That hostname still belongs to an instance the platform holds a live " <>
        "credential for, so the name is not free to re-attach. Decommission that " <>
        "instance first, or pick another hostname."

  defp caller_claim_detail(:recent_usage_sample),
    do:
      "That hostname was still being reached by the platform within the last " <>
        "#{@recent_sample_window_hours} hours, so the name is not free to re-attach. " <>
        "Decommission the instance answering on it first, or pick another hostname."

  defp caller_claim_detail(:active_subscription),
    do:
      "That hostname belongs to an instance on a live, still-entitled " <>
        "subscription. A billed name is never released — pick another hostname."

  defp caller_claim_detail(:agent_reporting),
    do:
      "An agent on that hostname has phoned home recently, so the instance " <>
        "answering on it is live and the name is not free to re-attach."

  defp caller_claim_detail(:active_job),
    do:
      "A provisioning job for that hostname is still in flight. Wait for it to " <>
        "finish and try again, or pick another hostname."

  defp caller_claim_detail(:within_grace),
    do:
      "That hostname belongs to an instance younger than the " <>
        "#{@abandoned_claim_after_days}-day abandonment window, so it is not yet " <>
        "releasable. Decommission it first, or pick another hostname."

  defp caller_claim_detail(_other),
    do: "That hostname is held by another instance and is not free to re-attach."

  # CONDITIONAL, and that is the whole point: an unconditional
  # `b.id != ^self_id` compiles to SQL `id != NULL` when `self_id` is nil, which
  # is never true — every row would drop out of the walk and EVERY name would
  # read `:free` through the /1 head. No id predicate is the only safe nil case.
  defp exclude_self_claim(query, nil), do: query
  defp exclude_self_claim(query, self_id), do: where(query, [b], b.id != ^self_id)

  # The url side of the comparison, in Elixir: the same shape the SQL fragment
  # above produces for `b.url` — case-folded, surrounding whitespace stripped
  # (`String.trim/1`, whose 25-codepoint Unicode `White_Space` set the
  # fragment's `btrim` mirrors character-for-character), scheme dropped,
  # everything from the first character outside the hostname alphabet cut,
  # trailing dots dropped. These two are TWINS: a step added to one and not the
  # other re-opens the `:free`-for-a-live-host hole by spelling, which is why
  # `registry_claim_host_normaliser_test.exs` drives both through one corpus
  # instead of trusting this comment. `normalize_domain/1` is NOT a drop-in — it
  # only case-folds and trims a trailing dot, so a caller passing an origin
  # (`https://host:4000/studio`) would compare a scheme-and-port-bearing string
  # against a bare hostname and match nothing.
  defp normalize_claim_host(host) when is_binary(host) do
    host
    |> String.downcase()
    |> String.trim()
    |> String.replace(~r{^[a-z][a-z0-9+.-]*://}, "")
    |> String.replace(~r/[^a-z0-9.-].*$/, "")
    |> String.trim_trailing(".")
  end

  # Which leg (if any) keeps THIS row's name claim? nil = this row is a
  # genuine ghost and releases the name. The two hard-block legs are named
  # first: they are the ones a widening operator must consciously delete.
  defp claim_leg(row, cutoff) do
    cond do
      row.has_admin_token ->
        {:held, :admin_credential,
         "row #{row.id} still holds a decryptable admin token — the platform can dial this host with a live credential, so it is not abandoned"}

      row.recent_sample ->
        {:held, :recent_usage_sample,
         "row #{row.id} was sampled by the usage worker within the last #{@recent_sample_window_hours}h — the platform is still transmitting to this host"}

      # TWO reads, and both are load-bearing. `row.live_subscription` is the SQL
      # prefilter — the NECESSARY condition, since `Billing.entitled?/1` is false
      # for any team with no live row — so the common case (no subscription at
      # all) costs no extra query. `Billing.entitled?/1` is the SUFFICIENT one,
      # and it is the only place the rule lives: a live `active` row is NOT the
      # same as a paying customer (an expired `trial` and the `free` tier are
      # both permanently `active`), so reading the flag alone would hold every
      # signed-up team's name forever. See the leg's entry in
      # `provisioning_fqdn_claim/2`'s doc for why nothing writes that status.
      row.live_subscription and Billing.entitled?(row.team_id) ->
        {:held, :active_subscription,
         "row #{row.id} belongs to a team with a live subscription that is still ENTITLED (active, or past_due inside its grace window; not an expired trial) — a billed name is never released"}

      not is_nil(row.last_seen_at) ->
        {:held, :agent_reporting, "row #{row.id} phoned home at #{row.last_seen_at}"}

      row.active_job ->
        {:held, :active_job, "row #{row.id} has a provision job in flight"}

      DateTime.compare(row.inserted_at, cutoff) != :lt ->
        {:held, :within_grace,
         "row #{row.id} is younger than the #{@abandoned_claim_after_days}-day abandonment window"}

      true ->
        nil
    end
  end

  defp active_job_barkpark_ids do
    ProvisionJob
    |> where([j], j.status in ["pending", "claimed"])
    |> select([j], j.barkpark_id)
  end

  # Map a lost race on barkparks_custom_host_unique_idx to the same :taken the
  # pre-check returns; any other outcome passes through unchanged.
  defp translate_custom_host_conflict({:error, %Ecto.Changeset{errors: errors}} = err) do
    if Enum.any?(errors, fn {field, {_msg, opts}} ->
         field == :custom_host and Keyword.get(opts, :constraint) == :unique
       end) do
      {:error, :taken}
    else
      err
    end
  end

  defp translate_custom_host_conflict(other), do: other

  @doc """
  The on-demand TLS gate: is `domain` registered to ANY Site, live branch
  preview, or instance custom host? Returns true / false.

  Caddy's `on_demand_tls.ask` calls this — a 200 means "we own this hostname,
  go ahead and issue a cert"; a 404 means "stop, this is not our hostname"
  (prevents the box from being a cert-issuance DoS target).
  """
  @spec domain_registered?(String.t()) :: boolean()
  def domain_registered?(domain) when is_binary(domain) do
    norm = normalize_domain(domain)

    site_domain_claimed?(norm, nil) or registered_preview_host?(norm) or
      registered_custom_host?(norm)
  end

  # gh-6: a branch-preview host is TLS-allowlisted for as long as a preview
  # deployment on that host is still meant to serve (queued/building/pushing/live).
  # A cancelled/failed preview — evicted, superseded, or torn down on branch
  # delete — is NOT (its cert need is gone), so a stale host stops issuing certs.
  defp registered_preview_host?(norm) do
    Deployment
    |> where(
      [d],
      d.environment == "preview" and d.preview_host == ^norm and
        d.status in ~w(queued building pushing live)
    )
    |> select([d], 1)
    |> limit(1)
    |> Repo.one()
    |> case do
      nil -> false
      _ -> true
    end
  end

  # Instance custom domains: a custom_host attached to any barkpark is
  # TLS-allowlisted so the instance box's on-demand issuance for it succeeds.
  # `custom_host` is stored normalized (custom_host_changeset), the SAME
  # normalization applied to `norm` above — an equality match, indexed by
  # barkparks_custom_host_unique_idx.
  defp registered_custom_host?(norm) do
    Barkpark
    |> where([b], b.custom_host == ^norm)
    |> select([b], 1)
    |> limit(1)
    |> Repo.one()
    |> case do
      nil -> false
      _ -> true
    end
  end

  ## Sites — GitHub webhook configuration (P7).

  @doc """
  Configure a Site's GitHub link: the `owner/repo` form, the branch to listen on
  (default "main"), and the webhook secret used to verify the HMAC on incoming
  pushes. `secret` is Vault-encrypted at rest — the plaintext is never persisted.

  Pass `secret` as `nil` to leave the existing secret in place (idempotent
  re-configure of repo/branch only). Pass a binary to replace it.

  Returns `{:ok, %Site{}}` or `{:error, %Ecto.Changeset{}}`.
  """
  @spec set_site_github(Site.t(), String.t(), String.t() | nil, binary() | nil) ::
          {:ok, Site.t()} | {:error, Ecto.Changeset.t()}
  def set_site_github(%Site{} = site, repo, branch, secret)
      when is_binary(repo) do
    branch = if is_binary(branch) and branch != "", do: branch, else: "main"

    attrs =
      %{
        github_repo: repo,
        github_branch: branch
      }
      |> maybe_put_encrypted_secret(secret)

    site
    |> Site.changeset(attrs)
    |> Repo.update()
  end

  defp maybe_put_encrypted_secret(attrs, nil), do: attrs

  defp maybe_put_encrypted_secret(attrs, secret) when is_binary(secret) do
    Map.put(attrs, :github_webhook_secret_encrypted, Vault.encrypt(secret))
  end

  @doc """
  Decrypt a Site's GitHub webhook secret back to plaintext.

  Returns `{:ok, plaintext}` when set, `{:ok, nil}` when never configured, or
  `:error` when the stored ciphertext is tampered.
  """
  @spec reveal_site_github_secret(Site.t()) :: {:ok, binary() | nil} | :error
  def reveal_site_github_secret(%Site{github_webhook_secret_encrypted: nil}), do: {:ok, nil}

  def reveal_site_github_secret(%Site{github_webhook_secret_encrypted: ciphertext}) do
    case Vault.decrypt(ciphertext) do
      {:ok, plain} -> {:ok, plain}
      :error -> :error
    end
  end

  @doc """
  site-spawner W5 (charter D46/D47): decrypt a Site's content-publish webhook
  secret back to plaintext — the secret the CP verifies inbound
  `POST /v1/sites/webhooks/content-publish/:site_id` deliveries against.

  Returns `{:ok, plaintext}` when set, `{:ok, nil}` when never configured (every
  container site + any static site that predates W5 / had no live box at create),
  or `:error` when the stored ciphertext is tampered (fail closed). Mirrors
  `reveal_site_github_secret/1` exactly.
  """
  @spec reveal_site_content_secret(Site.t()) :: {:ok, binary() | nil} | :error
  def reveal_site_content_secret(%Site{content_webhook_secret_encrypted: nil}), do: {:ok, nil}

  def reveal_site_content_secret(%Site{content_webhook_secret_encrypted: ciphertext}) do
    case Vault.decrypt(ciphertext) do
      {:ok, plain} -> {:ok, plain}
      :error -> :error
    end
  end

  @doc """
  Clear a Site's GitHub link — drops the repo, branch, and encrypted webhook
  secret so inbound pushes stop deploying (the inbound handler 404s once the
  secret is gone). The webhook still lives on GitHub's side until removed there;
  its deliveries simply stop being honored. Returns `{:ok, %Site{}}`.
  """
  @spec clear_site_github(Site.t()) :: {:ok, Site.t()} | {:error, Ecto.Changeset.t()}
  def clear_site_github(%Site{} = site) do
    site
    |> Ecto.Changeset.change(%{
      github_repo: nil,
      github_branch: nil,
      github_webhook_secret_encrypted: nil
    })
    |> Repo.update()
  end

  ## Deployments — the build-job queue.

  @doc """
  Create a Deployment for `site`, defaulting to `status: "queued"`. This is the
  enqueue half of `bp deploy`: the off-box builder polls for queued rows and
  walks them through building → pushing → live.
  """
  @spec create_deployment(Site.t(), map()) ::
          {:ok, Deployment.t()} | {:error, Ecto.Changeset.t()}
  def create_deployment(%Site{} = site, attrs \\ %{}) do
    %Deployment{}
    |> Deployment.changeset(stamp_demand_class(attrs, site))
    |> Repo.insert()
  end

  @doc """
  dr-w13-bl-demand-needs-a-label-before-a-cut (charter D206): classify a site's
  DEMAND — `"customer"`, `"platform"`, or `nil` to un-classify it.

  This is the ONLY writer of `sites.demand_class`, and it is an operator act:
  the class says what a site IS FOR, and nothing in the code infers it. There is
  no list of known demo slugs anywhere — a class derived from a hard-coded list
  could never disagree with the list, so no fixture could make it lose. Every
  deployment minted AFTER this call carries the new class; every deployment
  minted before keeps the class it was stamped with, which is why the census can
  be read as a time series at all.
  """
  @spec classify_site_demand(Site.t(), String.t() | nil) ::
          {:ok, Site.t()} | {:error, Ecto.Changeset.t()}
  def classify_site_demand(%Site{} = site, class) do
    site
    |> Site.demand_class_changeset(%{demand_class: class})
    |> Repo.update()
  end

  # charter D206: the ONE place a build's demand class is chosen. Every create
  # path funnels through it, so a new writer inherits the stamp by construction
  # rather than by remembering — and `Deployment.demand_class_for/1` writes
  # "unclassified" for a site nobody has classified rather than guessing
  # "customer", which is the misclassification this whole label exists to make
  # visible instead of invisible.
  defp stamp_demand_class(attrs, %Site{} = site) do
    attrs
    |> Map.put(:site_id, site.id)
    |> Map.put(:demand_class, Deployment.demand_class_for(site))
  end

  @doc """
  dwb-webhook fail-fast: mint a Deployment that is born TERMINAL-`failed` in ONE
  transaction — a "this push happened and there was nothing to build it from"
  tombstone.

  NOT the github-push path. Source builds SHIPPED: the router gates on
  `github_build_available?/1` (`is_binary(site.github_repo)`) and a push on a
  repo-backed site takes `create_deployment/2`, minting a QUEUED artifact-less
  row the builder claims and clones at `git_ref`. This function is the FALLBACK
  arm for the one case that has no source at all — a site with NO linked repo.

  It exists because enqueuing such a push as `queued` conjures a zombie: the
  builder never claims a source-less row, so the console shows it as "running"
  forever. Instead we record the push HONESTLY as a `failed` row carrying
  `reason` — copy that names the missing repo and the link-a-repo remedy, which
  `FailureCopy.humanize/1` renders in a calm blocked tone.

  Mechanics (charter D1):

    1. Insert via the normal `Deployment.changeset/2` — `status` is NOT castable
       there (deployment.ex:147-150 forbids it; `transition_changeset` is the sole
       status mutator), so the row lands at the schema default `queued`.
    2. In the SAME transaction, `transition_changeset` it `queued → failed` (a
       documented-legal edge, deployment.ex:40-44) stamping `failure_reason: reason`.

  Because both writes are one transaction, `claim_next_deployment`'s
  `FOR UPDATE SKIP LOCKED WHERE status = "queued"` can NEVER observe the interim
  `queued` row — there is zero claimable window. The `delivery_id` rides through on
  the insert, so redelivery dedup (`find_deployment_by_delivery_id`, a
  non-status-scoped partial unique index) keeps pointing at this failed row, while
  `find_active_deployment/2` (queued/building/pushing only) ignores it so a later
  REAL deploy at the same sha is never blocked.

  A lost race (a concurrent redelivery won the `delivery_id` / active-ref unique
  index) rolls the whole transaction back and returns `{:error, %Ecto.Changeset{}}`,
  which the router recovers into a 200 duplicate — identical to `create_deployment/2`.
  """
  @spec create_failed_deployment(Site.t(), map(), String.t()) ::
          {:ok, Deployment.t()} | {:error, Ecto.Changeset.t()}
  def create_failed_deployment(%Site{} = site, attrs, reason) when is_binary(reason) do
    result =
      Repo.transaction(fn ->
        with {:ok, queued} <-
               %Deployment{}
               |> Deployment.changeset(stamp_demand_class(attrs, site))
               |> Repo.insert(),
             {:ok, failed} <-
               queued
               # `detail` rides the SAME write, not a follow-up: a born-failed
               # row has no earlier caption to inherit, so omitting it filed a
               # terminal failure whose caption was NULL from birth.
               |> Deployment.transition_changeset(%{
                 status: "failed",
                 failure_reason: reason,
                 detail: failure_detail(reason)
               })
               |> Repo.update() do
          failed
        else
          {:error, %Ecto.Changeset{} = cs} -> Repo.rollback(cs)
        end
      end)

    # notifications (wave 28 S6): a born-failed row is exactly the person-facing
    # case — a push landed and can never build. POST-transaction, so a lost
    # redelivery race (rolled back) emails nobody. No edge guard is needed: the
    # row did not exist a moment ago, so this is always an edge.
    with {:ok, %Deployment{} = failed} <- result do
      dispatch_deployment_failed(failed)
    end

    result
  end

  @doc """
  Find the newest still-active Deployment for `site_id` at `git_ref`, or `nil`.

  Backs webhook redelivery dedup: GitHub redelivers on any non-2xx (and users
  can hand-redeliver from the UI), so before enqueueing a build the router asks
  whether a queued/building/pushing deployment already exists for this exact
  commit — if so it 200s the redelivery instead of minting a duplicate build.
  """
  @spec find_active_deployment(binary(), binary()) :: Deployment.t() | nil
  def find_active_deployment(site_id, git_ref) when is_binary(git_ref) do
    # PRODUCTION-scoped: a preview at the same sha (e.g. a branch cut from the
    # prod branch with no new commits) must NOT mask a real production deploy.
    Deployment
    |> where(
      [d],
      d.site_id == ^site_id and d.git_ref == ^git_ref and d.environment == "production" and
        d.status in ~w(queued building pushing)
    )
    |> order_by([d], desc: d.inserted_at)
    |> limit(1)
    |> Repo.one()
  end

  @doc """
  dwb-18: Fetch the Deployment minted for a given GitHub `X-GitHub-Delivery`, or
  `nil`. The idempotency lookup the webhook does BEFORE the active-build dedup: a
  redelivered push (same delivery id) points straight back at its own row. Nil or
  blank input (a push with no delivery header) is `nil`, never a query.
  """
  @spec find_deployment_by_delivery_id(binary() | nil) :: Deployment.t() | nil
  def find_deployment_by_delivery_id(delivery_id)
      when is_binary(delivery_id) and delivery_id != "" do
    Repo.get_by(Deployment, delivery_id: delivery_id)
  end

  def find_deployment_by_delivery_id(_), do: nil

  ## gh-6 — branch previews.

  @doc """
  Max concurrent branch previews per site (the cap the eviction path enforces).
  Defaults to #{@default_max_previews_per_site}; overridable via
  `config :barkpark_cloud, :max_previews_per_site`.
  """
  @spec max_previews_per_site() :: pos_integer()
  def max_previews_per_site do
    Application.get_env(:barkpark_cloud, :max_previews_per_site, @default_max_previews_per_site)
  end

  @doc """
  The DNS-safe preview subdomain label for `site_slug` + `branch` of the site
  `site_id`: `<site_slug>--<branch_slug>-<hash>`. The 16-hex-char hash is a
  deterministic digest of the site id AND the RAW branch name. The same branch
  of the same site always maps to the same label (a new push replaces the
  branch's preview in place, blue/green). Two branches that sanitize to the
  same slug (`feat/x` vs `feat-x`) stay distinct, and so do two TEAMS' sites
  that share a slug.
  Total length is clamped to 63 (the max DNS label), reserving room for the
  hash + separators.
  """
  #
  # task-f98ea12880b32251: the hash is SITE-SCOPED and 64 bits. It used to be
  # a 6-hex digest of the branch alone, while site slugs are unique only per
  # TEAM (sites_team_slug_unique_idx). So every team with a site called `blog`
  # previewing `dev` computed the SAME host, and `domain_registered?/1`
  # certified it for whichever box asked. Folding the site id in makes the
  # label team-unique, and 64 bits keeps a deliberate collision (the branch
  # name is the attacker's to choose) out of reach of an offline search.
  @spec preview_slug_for(String.t(), String.t(), binary()) :: String.t()
  def preview_slug_for(site_slug, branch, site_id)
      when is_binary(site_slug) and is_binary(branch) and is_binary(site_id) do
    hash =
      :crypto.hash(:sha256, site_id <> <<0>> <> branch)
      |> Base.encode16(case: :lower)
      |> binary_part(0, 16)

    base = String.slice(site_slug, 0, 40)

    # 63 budget − base − "--" (2) − "-" (1) − hash (16). At least 1 so a very
    # long site slug still leaves a sliver for the branch part.
    branch_room = max(63 - String.length(base) - 19, 1)

    branch_slug =
      branch
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "-")
      |> String.trim("-")
      |> String.slice(0, branch_room)
      |> String.trim("-")

    branch_part = if branch_slug == "", do: hash, else: branch_slug <> "-" <> hash

    base <> "--" <> branch_part
  end

  @doc """
  The full preview host for `site_slug` + `branch`:
  `<preview_slug>.<base_domain>` (base_domain = `barkpark.cloud`). This is the
  hostname the runtime keys its per-preview Caddy block on and the one
  `/v1/tls/ask` allowlists.
  """
  @spec preview_host_for(String.t(), String.t(), binary()) :: String.t()
  def preview_host_for(site_slug, branch, site_id) do
    preview_slug_for(site_slug, branch, site_id) <> "." <> Barkpark.base_domain()
  end

  @doc """
  Find a still-active preview Deployment for `(site_id, branch)` at `git_ref`, or
  nil — the preview twin of `find_active_deployment/2`, used to 200 a webhook
  redelivery instead of minting a duplicate preview build.
  """
  @spec find_active_preview(binary(), String.t(), binary()) :: Deployment.t() | nil
  def find_active_preview(site_id, branch, git_ref)
      when is_binary(branch) and is_binary(git_ref) do
    Deployment
    |> where(
      [d],
      d.site_id == ^site_id and d.environment == "preview" and d.branch == ^branch and
        d.git_ref == ^git_ref and d.status in ~w(queued building pushing live)
    )
    |> order_by([d], desc: d.inserted_at)
    |> limit(1)
    |> Repo.one()
  end

  @doc """
  The newest still-building (queued/building/pushing) preview for `(site_id,
  branch)` at ANY sha, or nil — the lost-race recovery lookup: when a concurrent
  push to the same branch won the partial unique (site, branch) active-preview
  index, this finds the winner so the loser can 200 it as a duplicate.
  """
  @spec find_active_preview_for_branch(binary(), String.t()) :: Deployment.t() | nil
  def find_active_preview_for_branch(site_id, branch) when is_binary(branch) do
    Deployment
    |> where(
      [d],
      d.site_id == ^site_id and d.environment == "preview" and d.branch == ^branch and
        d.status in ~w(queued building pushing)
    )
    |> order_by([d], desc: d.inserted_at)
    |> limit(1)
    |> Repo.one()
  end

  @doc """
  Enqueue a branch-PREVIEW deployment for `site` cut from `branch` at `sha`.

  Lifecycle (all in one transaction):

    1. **Replace-per-branch** — any still-active preview for THIS branch is
       superseded (cancelled, with an honest console line) so only the latest
       push to a branch has a live preview.
    2. **Cap + eviction** — if this is a NEW branch and the site is already at
       `max_previews_per_site/0` active preview branches, the OLDEST preview
       branch is evicted (its deployments cancelled + host de-registered) before
       the new one is minted.
    3. The fresh preview row is inserted (`environment: "preview"`, `branch`,
       `preview_slug`, `preview_host`, `git_ref: sha`, dwb-18 `delivery_id`) —
       status `queued`, so the off-box builder picks it up exactly like a
       production deploy.

  Idempotency (dwb-18): a lost race — a concurrent redelivery (same delivery_id)
  or a concurrent push to the same branch (the partial unique (site, branch)
  active-preview index) — rolls the WHOLE transaction back (including the
  supersede/evict cancels) and returns `{:error, changeset}`; the router recovers
  the winner and 200s it as a duplicate.

  Returns `{:ok, %Deployment{}}` or `{:error, %Ecto.Changeset{}}`.
  """
  @spec create_preview_deployment(Site.t(), String.t(), binary(), binary() | nil) ::
          {:ok, Deployment.t()} | {:error, Ecto.Changeset.t()}
  def create_preview_deployment(%Site{} = site, branch, sha, delivery_id \\ nil)
      when is_binary(branch) and is_binary(sha) do
    slug = preview_slug_for(site.slug, branch, site.id)
    host = preview_host_for(site.slug, branch, site.id)
    cap = max_previews_per_site()

    Repo.transaction(fn ->
      # 1. Replace this branch's existing preview (if any).
      superseded = supersede_active_previews(site.id, branch)

      # 2. Cap only bites when this is a genuinely NEW branch (nothing superseded).
      if superseded == 0 and active_preview_branch_count(site.id) >= cap do
        evict_oldest_preview_branch(site.id, cap)
      end

      attrs =
        stamp_demand_class(
          %{
            environment: "preview",
            branch: branch,
            preview_slug: slug,
            preview_host: host,
            git_ref: sha,
            delivery_id: delivery_id
          },
          site
        )

      case %Deployment{} |> Deployment.preview_changeset(attrs) |> Repo.insert() do
        {:ok, dep} -> dep
        {:error, cs} -> Repo.rollback(cs)
      end
    end)
  end

  @doc """
  The latest preview Deployment per branch for `site`, newest first — the
  dashboard's preview list. One row per branch (the most recent push), so a
  branch that has been pushed ten times shows its current preview, not ten rows.
  Cancelled/failed-only branches (torn down / evicted) are omitted.
  """
  @spec list_preview_deployments(Site.t() | binary()) :: [Deployment.t()]
  def list_preview_deployments(site) do
    sid = site_id(site)

    Deployment
    |> where([d], d.site_id == ^sid and d.environment == "preview")
    |> where([d], d.status in ~w(queued building pushing live))
    |> order_by([d], desc: d.inserted_at)
    |> Repo.all()
    |> Enum.uniq_by(& &1.branch)
  end

  @doc """
  Tear down every active preview for `(site, branch)` — the branch-delete
  webhook path. Each still-serving preview deployment is cancelled (host
  de-registered from `/v1/tls/ask`) with an honest console line. Returns the
  count torn down.
  """
  @spec teardown_branch_previews(Site.t() | binary(), String.t()) :: non_neg_integer()
  def teardown_branch_previews(site, branch) when is_binary(branch) do
    sid = site_id(site)
    cancel_active_previews(sid, branch, "preview: branch #{branch} deleted — preview torn down")
  end

  # Cancel this branch's active previews as SUPERSEDED (a newer push arrived).
  defp supersede_active_previews(site_id, branch) do
    cancel_active_previews(
      site_id,
      branch,
      "preview: superseded by a newer push to #{branch}"
    )
  end

  # Cancel every active (queued/building/pushing/live) preview deployment for
  # (site_id, branch), stamping `line` on each console. Direct status write (not
  # the fenced transition graph) — teardown/eviction is a system operation, so it
  # may cancel even a `live` preview, which the builder transition graph forbids.
  # Returns the number cancelled.
  defp cancel_active_previews(site_id, branch, line) do
    Deployment
    |> where(
      [d],
      d.site_id == ^site_id and d.environment == "preview" and d.branch == ^branch and
        d.status in ~w(queued building pushing live)
    )
    |> Repo.all()
    |> Enum.map(fn dep -> cancel_preview(dep, line) end)
    |> length()
  end

  # The third `cap_console/1` call site. The line here is control-plane-authored
  # (a fixed cancellation notice), never builder input, so it is never truncated
  # and carries no `truncated_from`; the ring drop still discloses itself through
  # `cap_console/1` exactly as on the two append paths.
  defp cancel_preview(%Deployment{} = dep, line) do
    entry = %{"line" => line, "at" => DateTime.to_iso8601(DateTime.utc_now())}
    console = cap_console((dep.console || []) ++ [entry])

    {:ok, updated} =
      dep
      |> Ecto.Changeset.change(status: "cancelled", console: console)
      |> Repo.update()

    updated
  end

  # THE OPERATOR CANCEL (task-4187bcf6d0424cfc). The first HUMAN writer of
  # `cancelled`: every other one is the fleet (an auto-deploy refusal, a preview
  # supersede/teardown/eviction, or a box filing its terminal). The row says
  # WHICH kind of cancel it is through `failure_reason`, so the ledger can still
  # separate a person's intervention from the fleet's: the fleet's cancels are
  # exactly the `cancelled` rows WITHOUT this reason.
  @operator_cancel_reason "operator_cancelled"

  @doc "The `failure_reason` an operator cancel stamps on the row."
  @spec operator_cancel_reason() :: String.t()
  def operator_cancel_reason, do: @operator_cancel_reason

  @doc """
  An OPERATOR cancels one of `site`'s deployments (`POST
  /v1/sites/:id/deployments/:dep_id/cancel`). `cancelled` is terminal for the
  row and frees the active slot at once (the cancel-frees contract in
  `Registry.Deployment`'s moduledoc), so the same commit rebuilds as a NEW row.

  WHAT CAN BE CANCELLED, and why not everything that is still moving:

    * `queued`: nothing has started. Always cancellable.
    * `building` on a CONTAINER site: the off-box builder holds the claim, and
      its next fenced transition is refused by the graph (`cancelled` has no
      outgoing edge), so the image is never handed to the agent. Cancellable.
    * `building` on a static/node site, or `pushing` on any site:
      `{:error, {:in_flight, status}}`. The work is running ON THE BOX
      (`site-deploy.sh`, or the agent's switch), and nothing here can stop
      it. Marking such a row cancelled could leave the box serving a release
      the ledger calls cancelled. The honest answer is "wait for it to settle,
      then redeploy".
    * already `cancelled`: `{:ok, :already_cancelled, dep}`. Idempotent: no
      write and no second terminal dispatch.
    * `live` / `failed` / `deferred`: `{:error, {:illegal_transition, status}}`.
      They are terminal, and the graph has no edge out of them.
    * not this site's row, or not a UUID: `{:error, :not_found}`, the same
      answer a wrong-team site gets (no existence leak).

  The status check and the write happen under one `FOR UPDATE` lock, so a
  builder transition racing the cancel is serialised by the row lock rather
  than interleaved.
  """
  @spec operator_cancel_deployment(Site.t(), term(), String.t()) ::
          {:ok, :cancelled | :already_cancelled, Deployment.t()}
          | {:error, :not_found | {:illegal_transition, String.t()} | {:in_flight, String.t()}}
  def operator_cancel_deployment(%Site{} = site, dep_id, actor) when is_binary(actor) do
    case uuid_or_nil(dep_id) do
      nil ->
        {:error, :not_found}

      uuid ->
        result =
          Repo.transaction(fn ->
            from(d in Deployment,
              where: d.id == ^uuid and d.site_id == ^site.id,
              lock: "FOR UPDATE"
            )
            |> Repo.one()
            |> operator_cancel_locked(site, actor)
          end)

        case result do
          {:ok, {:cancelled, prior, %Deployment{} = updated}} ->
            # POST-commit and edge-triggered, as on the fenced writers.
            dispatch_deployment_terminal(prior, updated)
            {:ok, :cancelled, updated}

          {:ok, {:already_cancelled, %Deployment{} = dep}} ->
            {:ok, :already_cancelled, dep}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp operator_cancel_locked(nil, _site, _actor), do: Repo.rollback(:not_found)

  defp operator_cancel_locked(%Deployment{status: "cancelled"} = dep, _site, _actor),
    do: {:already_cancelled, dep}

  defp operator_cancel_locked(%Deployment{status: status}, _site, _actor)
       when status in ~w(live failed deferred),
       do: Repo.rollback({:illegal_transition, status})

  defp operator_cancel_locked(%Deployment{status: status} = dep, %Site{kind: kind}, actor)
       when status == "queued" or (status == "building" and kind == "container") do
    line = "cancelled by #{actor} — the slot is free; redeploy to build again"
    entry = %{"line" => line, "at" => DateTime.to_iso8601(DateTime.utc_now())}

    dep
    |> Deployment.transition_changeset(%{
      status: "cancelled",
      failure_reason: @operator_cancel_reason,
      detail: line,
      console: cap_console((dep.console || []) ++ [entry])
    })
    |> Repo.update()
    |> case do
      {:ok, updated} -> {:cancelled, status, updated}
      {:error, cs} -> Repo.rollback(cs)
    end
  end

  defp operator_cancel_locked(%Deployment{status: status}, _site, _actor),
    do: Repo.rollback({:in_flight, status})

  # How many DISTINCT branches currently have an active preview on this site.
  defp active_preview_branch_count(site_id) do
    Deployment
    |> where(
      [d],
      d.site_id == ^site_id and d.environment == "preview" and
        d.status in ~w(queued building pushing live)
    )
    |> select([d], d.branch)
    |> distinct(true)
    |> Repo.all()
    |> length()
  end

  # Evict the OLDEST active preview branch (by its earliest active deployment) —
  # bounded-resource enforcement. Cancels all that branch's active previews with
  # an honest cap line. Returns the evicted branch name or nil (nothing to evict).
  defp evict_oldest_preview_branch(site_id, cap) do
    oldest =
      Deployment
      |> where(
        [d],
        d.site_id == ^site_id and d.environment == "preview" and
          d.status in ~w(queued building pushing live)
      )
      |> group_by([d], d.branch)
      |> select([d], {d.branch, min(d.inserted_at)})
      |> order_by([d], asc: min(d.inserted_at))
      |> limit(1)
      |> Repo.one()

    case oldest do
      {branch, _at} when is_binary(branch) ->
        cancel_active_previews(
          site_id,
          branch,
          "preview: evicted — preview cap (#{cap}) reached, oldest branch removed"
        )

        branch

      _ ->
        nil
    end
  end

  @doc """
  List a Site's deployments, newest first, capped at `limit` (default 100).
  `opts[:environment]` filters by environment ("production" | "preview"); omit
  (or `:all`) for every deployment. The dashboard's production deploy list passes
  `environment: "production"` so branch previews render in their own section.
  """
  @spec list_deployments(Site.t() | binary(), pos_integer(), keyword()) :: [Deployment.t()]
  def list_deployments(site, limit \\ 100, opts \\ []) do
    site_id = site_id(site)

    Deployment
    |> where([d], d.site_id == ^site_id)
    |> filter_environment(Keyword.get(opts, :environment, :all))
    |> order_by([d], desc: d.inserted_at)
    |> limit(^limit)
    |> Repo.all()
  end

  defp filter_environment(query, env) when env in ["production", "preview"],
    do: where(query, [d], d.environment == ^env)

  defp filter_environment(query, _), do: query

  ## Deploy-rail step estimates — MEASURED, or refused.
  ##
  ## The console's deploy rail used to pace itself off hardcoded literals
  ## (app.js `SERVER_STEP_EXPECTED_MS`), and they were wrong by an order of
  ## magnitude: the screen told a person BUILD takes 120000ms when the live
  ## control plane's 30-day cohort has a p50 of 14835ms over 8211 paired
  ## attempts. HEALTH advertised 18000ms against a measured 2098ms. This fold
  ## replaces the invented numbers with medians the rail can actually stand
  ## behind — and REFUSES to publish a number for any stage whose distribution
  ## turns out to be a sampling artifact rather than stage work.
  ##
  ## Four policy choices, each with the measurement that motivated it:
  ##
  ##   1. PER-ATTEMPT PAIRING (never min(running) → max(done) across a whole
  ##      console array). A retried stage re-opens inside one array, and the
  ##      naive fold produced a HEALTH minimum of -61637ms and a PLAN minimum of
  ##      -10282ms on real prod rows — durations that cannot exist. Each
  ##      `running` opens an attempt; the next `done` closes exactly that one; a
  ##      `failed` discards it (a died attempt is not a healthy duration); a
  ##      re-`running` supersedes an unclosed attempt. A pair that still comes
  ##      out negative (re-ordered stamps) is DROPPED, never clamped to zero.
  ##
  ##   2. OUTLIER TRIMMING. The same cohort holds a BUILD attempt of
  ##      111611410ms — 31 hours, a claim that outlived its build. The top and
  ##      bottom @estimate_trim_fraction of the sorted samples come off before
  ##      any percentile is read.
  ##
  ##   3. A MINIMUM SAMPLE COUNT of @estimate_min_samples. The stages we mean to
  ##      publish clear it by orders of magnitude (BUILD 8211, HEALTH 1468, PLAN
  ##      689 pairs); the floor exists so a quiet week never turns three
  ##      deployments into a "median".
  ##
  ##   4. A CADENCE REFUSAL. RETIRE/STAGE/SWITCH bottom out at 2035/2036/2036ms
  ##      with p50s of 2102/2099/2119 — three unrelated stages pinned to the
  ##      same ~2s value, which is the deploy driver's POLL CADENCE, not their
  ##      work. Publishing those would swap an invented number for a sampling
  ##      artifact, so a stage whose whole distribution collapses into one
  ##      sub-@estimate_cadence_ceiling_ms spike is refused and the client keeps
  ##      its constant. The rule is measured, not stage-hardcoded: a stage that
  ##      grows a real spread starts publishing, and one that collapses stops.
  ##
  ## SCOPE: the DEPLOY rail only. The provision rail keeps its constants — see
  ## the note on `deploy_stage_estimates/1` below.
  @deploy_estimate_stages ~w(PLAN BUILD STAGE HEALTH SWITCH RETIRE)
  @estimate_window_days 30
  # Newest-first cap on the cohort. 300 live deployments still yields hundreds
  # of BUILD pairs (far above the sample floor) while keeping the fold's cost a
  # bounded read instead of a 30-day table scan.
  @estimate_cohort_limit 300
  @estimate_min_samples 30
  @estimate_trim_fraction 0.05
  # Below this, a median is small enough to be a poll artifact and the spread
  # test applies. Above it (BUILD at 14835ms) the number is stage work whatever
  # its spread looks like.
  @estimate_cadence_ceiling_ms 5_000
  @estimate_cadence_spread_ratio 0.25
  # Sanity rails: an estimate the console would render as nonsense is refused
  # rather than shown.
  @estimate_floor_ms 500
  @estimate_ceiling_ms 1_800_000
  @estimate_cache_key {__MODULE__, :deploy_stage_estimates}
  @estimate_cache_ttl_ms 600_000

  @doc """
  The deploy rail's MEASURED per-stage estimates, shaped for the additive
  `step_estimates` key on `GET /v1/barkparks`:

      %{
        deploy: %{"BUILD" => 14835, "HEALTH" => 2098, "PLAN" => 2046},
        meta: %{
          window_days: 30,
          deployments: 300,
          samples: %{"BUILD" => 812, …},
          refused: %{"STAGE" => "cadence_quantized", …}
        }
      }

  `deploy` carries ONLY the stages that survived the policy above; every other
  stage is absent (and named in `meta.refused` with its reason), which the
  client reads as "keep the constant". Counts and stage names only — no site,
  team, user or deployment identity goes anywhere near this payload.

  THE PROVISION RAIL IS DELIBERATELY NOT HERE. Its steps keep their hardcoded
  constants because the evidence does not exist: the live control plane holds
  FOUR succeeded provision jobs with per-step complete pairs of 1-4 (one step at
  n=1), on a column that has only existed since migration 20260702140000. That
  is a sample, not a median, and @estimate_min_samples would refuse every one of
  them anyway.

  Memoized in `:persistent_term` for `opts[:ttl_ms]` (default 10 minutes) so a
  polling dashboard does not re-fold the cohort on every request. Pass
  `ttl_ms: 0` to force a recompute (what the tests do, so a warm entry from a
  neighbouring test can never answer for them).
  """
  @spec deploy_stage_estimates(keyword()) :: %{deploy: map(), meta: map()}
  def deploy_stage_estimates(opts \\ []) do
    ttl = Keyword.get(opts, :ttl_ms, @estimate_cache_ttl_ms)
    now = System.monotonic_time(:millisecond)

    case :persistent_term.get(@estimate_cache_key, nil) do
      {computed_at, payload} when is_integer(computed_at) and now - computed_at < ttl ->
        payload

      _ ->
        consoles = recent_live_deploy_consoles()
        payload = deploy_stage_estimates_from_consoles(consoles)
        :persistent_term.put(@estimate_cache_key, {now, payload})
        payload
    end
  end

  @doc """
  The pure fold behind `deploy_stage_estimates/1`: a list of deployment console
  arrays (`[%{"stage" =>, "status" =>, "at" =>}]`, exactly what
  `BarkparkCloud.Sites.Deploy.console_entry/1` appends) in, the published table
  out. Every policy decision documented above lives here, so the judgment is
  unit-testable without a database.
  """
  @spec deploy_stage_estimates_from_consoles([list()]) :: %{deploy: map(), meta: map()}
  def deploy_stage_estimates_from_consoles(consoles) when is_list(consoles) do
    samples =
      Enum.reduce(consoles, %{}, fn console, acc ->
        console
        |> paired_stage_durations()
        |> Enum.reduce(acc, fn {stage, ms}, inner ->
          Map.update(inner, stage, [ms], &[ms | &1])
        end)
      end)

    verdicts =
      Map.new(@deploy_estimate_stages, fn stage ->
        {stage, stage_verdict(Map.get(samples, stage, []))}
      end)

    %{
      deploy: for({stage, {:ok, ms}} <- verdicts, into: %{}, do: {stage, ms}),
      meta: %{
        window_days: @estimate_window_days,
        deployments: length(consoles),
        samples: Map.new(@deploy_estimate_stages, &{&1, length(Map.get(samples, &1, []))}),
        refused:
          for({stage, {:refused, why}} <- verdicts, into: %{}, do: {stage, Atom.to_string(why)})
      }
    }
  end

  # The cohort: the newest @estimate_cohort_limit deployments that actually
  # reached `live` inside the window. Successful runs only — a failed deploy's
  # stage durations describe how long it took to break, not how long the work
  # takes.
  defp recent_live_deploy_consoles do
    cutoff = DateTime.add(DateTime.utc_now(), -@estimate_window_days * 86_400, :second)

    from(d in Deployment,
      where: d.status == "live" and d.inserted_at >= ^cutoff,
      order_by: [desc: d.inserted_at],
      limit: @estimate_cohort_limit,
      select: d.console
    )
    |> Repo.all()
    |> Enum.map(&(&1 || []))
  end

  # Policy 1 — per-attempt pairing over ONE console array, in append order.
  # Returns `[{stage, duration_ms}]` for the attempts that opened and cleanly
  # closed; everything else is dropped rather than guessed.
  defp paired_stage_durations(console) when is_list(console) do
    {_open, pairs} =
      Enum.reduce(console, {%{}, []}, fn entry, {open, pairs} ->
        stage = console_value(entry, "stage")
        status = console_value(entry, "status")
        at = console_ms(console_value(entry, "at"))

        cond do
          stage not in @deploy_estimate_stages or is_nil(at) ->
            {open, pairs}

          status in ["running", "started"] ->
            # A re-open supersedes an unclosed attempt — that is the retry.
            {Map.put(open, stage, at), pairs}

          status == "done" ->
            case Map.pop(open, stage) do
              {nil, open} -> {open, pairs}
              {start, open} when at - start >= 0 -> {open, [{stage, at - start} | pairs]}
              {_start, open} -> {open, pairs}
            end

          status in ["failed", "skipped"] ->
            {Map.delete(open, stage), pairs}

          true ->
            {open, pairs}
        end
      end)

    pairs
  end

  defp paired_stage_durations(_), do: []

  defp console_value(entry, key) when is_map(entry) do
    case Map.fetch(entry, key) do
      {:ok, v} -> v
      :error -> Map.get(entry, safe_atom(key))
    end
  end

  defp console_value(_, _), do: nil

  defp safe_atom("stage"), do: :stage
  defp safe_atom("status"), do: :status
  defp safe_atom("at"), do: :at

  defp console_ms(%DateTime{} = dt), do: DateTime.to_unix(dt, :millisecond)

  defp console_ms(at) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} -> DateTime.to_unix(dt, :millisecond)
      _ -> nil
    end
  end

  defp console_ms(_), do: nil

  # Policies 2-4 — trim, floor the sample count, then decide whether the median
  # is a duration or an artifact.
  defp stage_verdict(durations) do
    n = length(durations)

    if n < @estimate_min_samples do
      {:refused, :insufficient_samples}
    else
      trimmed = trim_outliers(Enum.sort(durations))
      p50 = percentile(trimmed, 0.5)
      p10 = percentile(trimmed, 0.10)
      p90 = percentile(trimmed, 0.90)

      cond do
        p50 < @estimate_floor_ms ->
          {:refused, :below_floor}

        p50 > @estimate_ceiling_ms ->
          {:refused, :above_ceiling}

        p50 < @estimate_cadence_ceiling_ms and
            p90 - p10 < @estimate_cadence_spread_ratio * p50 ->
          {:refused, :cadence_quantized}

        true ->
          {:ok, p50}
      end
    end
  end

  defp trim_outliers(sorted) do
    n = length(sorted)
    cut = floor(n * @estimate_trim_fraction)

    case Enum.slice(sorted, cut, max(n - 2 * cut, 1)) do
      [] -> sorted
      kept -> kept
    end
  end

  defp percentile(sorted, p) do
    n = length(sorted)
    Enum.at(sorted, min(n - 1, max(trunc(p * n), 0)))
  end

  @doc "Fetch a Deployment by id, or nil. A non-UUID id is nil (→ 404), never a 500."
  @spec get_deployment(binary()) :: Deployment.t() | nil
  def get_deployment(id) when is_binary(id) do
    case uuid_or_nil(id) do
      nil -> nil
      uuid -> Repo.get(Deployment, uuid)
    end
  end

  @doc """
  deploy-reliability W8: RECORD ONE GRACE EVENT against a deployment — a
  transient box 5xx the poll loop swallowed (`:poll_refusal`) or a START trigger
  retried across an untyped 5xx (`:start_retry`).

  THE COUNTER THIS REPLACES DIED OF SUCCESS. `Sites.Deploy` keeps a graced-refusal
  tally on `ctx`, and `forget_graced_refusals/1` drops it on ANY poll that
  reached the box — correct for the failure caption it feeds, fatal for
  measurement: the only graces that were ever counted were the ones that did not
  work. These columns are monotonic for the life of the run, so a deployment that
  went `live` BECAUSE grace held can still say so.

  ATOMIC `UPDATE`, never a changeset — the same discipline `coalesced_attempts`
  follows, and for two reasons here: the bump happens mid-run against a row whose
  `status` has not moved (a `transition_changeset` would drag the from-status
  guard into a telemetry write), and a read-modify-write would lose bumps.
  `COALESCE` because every pre-W8 row is NULL and `NULL + 1` is NULL.

  Best-effort: the return is always `:ok`, an unknown id updates zero rows
  without raising, and the caller (`Sites.Deploy`) wraps it besides. A deploy
  must never fail because its own accounting did.
  """
  @spec record_deploy_grace(binary(), :poll_refusal | :start_retry) :: :ok
  def record_deploy_grace(id, kind)
      when is_binary(id) and kind in [:poll_refusal, :start_retry] do
    case uuid_or_nil(id) do
      nil -> :ok
      uuid -> bump_deploy_grace(uuid, kind, DateTime.utc_now())
    end
  end

  defp bump_deploy_grace(uuid, :poll_refusal, now) do
    from(d in Deployment,
      where: d.id == ^uuid,
      update: [
        set: [
          graced_poll_refusals: fragment("COALESCE(?, 0) + 1", d.graced_poll_refusals),
          last_graced_at: ^now
        ]
      ]
    )
    |> Repo.update_all([])

    :ok
  end

  defp bump_deploy_grace(uuid, :start_retry, now) do
    from(d in Deployment,
      where: d.id == ^uuid,
      update: [
        set: [
          graced_start_retries: fragment("COALESCE(?, 0) + 1", d.graced_start_retries),
          last_graced_at: ^now
        ]
      ]
    )
    |> Repo.update_all([])

    :ok
  end

  @doc """
  deploy-reliability W8: THE NAMED QUERY over the grace counters — the reachable
  surface that turns "a rename killed grace" from a rate into a number.

  Folded over a PINNED `inserted_at` window (`from`/`to`), exactly like the
  deploy ledger's census, so two readers asking the same question over the same
  window get the same answer. `:site_ids` narrows to a list of site ids (a
  team-scoped caller); omit it for the fleet.

  Returns:

    * `deployments`             — rows in the window (the denominator).
    * `graced_poll_refusals`    — transient box 5xx swallowed by the poll loop.
    * `graced_start_retries`    — START triggers retried across an untyped 5xx.
    * `deployments_graced`      — rows where either counter is above zero.
    * `saved`                   — graced rows that nonetheless reached `live`.
      THIS IS THE NUMBER THE TASK EXISTS FOR: it is the population the grace
      produced, it was previously unobservable in every outcome, and killing
      grace (charter D114 — one wire literal) drives it to zero while the
      failure rate is still climbing for reasons nobody can name.
    * `unmeasured`              — rows predating the counters (NULL, never 0).
      A census whose zero could mean "no saves" OR "nobody was counting" cannot
      be read, so the two are separated rather than summed.
  """
  @spec deploy_grace_census(DateTime.t(), DateTime.t(), keyword()) :: map()
  def deploy_grace_census(%DateTime{} = from_at, %DateTime{} = to_at, opts \\ []) do
    scoped =
      from(d in Deployment,
        where: d.inserted_at >= ^from_at and d.inserted_at < ^to_at
      )
      |> scope_grace_census_sites(Keyword.get(opts, :site_ids))

    rows =
      scoped
      |> select([d], %{
        status: d.status,
        polls: d.graced_poll_refusals,
        starts: d.graced_start_retries
      })
      |> Repo.all()

    # ONE `Repo.all`, every term folded from it — a census assembled from N
    # independent aggregates can report a `saved` that its own `deployments_graced`
    # contradicts if a row lands between them.
    Enum.reduce(
      rows,
      %{
        from: from_at,
        to: to_at,
        deployments: 0,
        graced_poll_refusals: 0,
        graced_start_retries: 0,
        deployments_graced: 0,
        saved: 0,
        unmeasured: 0
      },
      fn row, acc ->
        polls = row.polls || 0
        starts = row.starts || 0
        graced? = polls > 0 or starts > 0

        acc
        |> Map.update!(:deployments, &(&1 + 1))
        |> Map.update!(:graced_poll_refusals, &(&1 + polls))
        |> Map.update!(:graced_start_retries, &(&1 + starts))
        |> Map.update!(:deployments_graced, &if(graced?, do: &1 + 1, else: &1))
        |> Map.update!(
          :saved,
          &if(graced? and row.status == "live", do: &1 + 1, else: &1)
        )
        |> Map.update!(
          :unmeasured,
          &if(is_nil(row.polls) and is_nil(row.starts), do: &1 + 1, else: &1)
        )
      end
    )
  end

  defp scope_grace_census_sites(query, nil), do: query

  defp scope_grace_census_sites(query, site_ids) when is_list(site_ids),
    do: from(d in query, where: d.site_id in ^site_ids)

  @doc """
  gh-5: APPEND one builder-reported LIVE console line to a deployment — the
  deploy-side twin of `append_provision_console/2`. Best-effort telemetry: it
  records what the builder narrated regardless of the deployment's current
  status (a late line after a build succeeded/failed is still a truthful
  record), and NEVER raises on a normal report. The array is APPEND-ONLY and
  CAPPED at `@max_console_lines` (oldest dropped) so a chatty/looping build
  can't grow the row unbounded. Each element is `%{"line" => line, "at" =>
  iso8601}`; the timestamp is stamped HERE (server clock), never trusted from
  the builder. Reuses `validate_console_line/1` + `cap_console/1`.

  BOTH BOUNDS DISCLOSE THEMSELVES (identically to the provision twin): an
  oversized line is TRUNCATED to `@max_console_line_chars` and its entry carries
  `"truncated_from" => <original length>`; past the line cap the oldest
  SURVIVING entry carries `"dropped_before" => <cumulative count>`. A build
  console that silently drops is indistinguishable from a complete one, and the
  panel that renders it prints a bare line count as if it were the whole log.

  Returns `{:ok, deployment}` with the appended array, `{:error, :not_found}`
  for an unknown id, or `{:error, :invalid}` for a missing/blank line (the
  router 422s it rather than persisting garbage). Length is NOT a rejection
  reason — `internal/builder`'s console channel latches off after three non-2xx
  replies (and that latch is SHARED with the `detail` caption), so 422ing a long
  line would take the rest of the build's narration down with it.
  """
  @spec append_deployment_console(binary(), term()) ::
          {:ok, Deployment.t()} | {:error, :not_found | :invalid}
  def append_deployment_console(id, raw_line) when is_binary(id) do
    with {:ok, line} <- validate_console_line(raw_line),
         %Deployment{} = deployment <- uuid_or_nil(id) && Repo.get(Deployment, id) do
      entry =
        %{"line" => line, "at" => DateTime.to_iso8601(DateTime.utc_now())}
        |> Map.merge(console_line_meta(raw_line))

      console = cap_console((deployment.console || []) ++ [entry])

      deployment
      |> Deployment.transition_changeset(%{console: console})
      |> Repo.update()
    else
      :error -> {:error, :invalid}
      nil -> {:error, :not_found}
      false -> {:error, :not_found}
      {:error, _} = err -> err
    end
  end

  @doc """
  dwb-19: SET a Deployment's live sub-caption (`detail`) — the build-side twin of
  a provision step's `progress`. Latest-wins (a single string, never appended),
  overwritten by the builder at each real sub-boundary (fetch source → build →
  save image → hand off). The site-detail deploy row renders it under the status
  pill while the deploy is active. Best-effort telemetry: it NEVER affects the
  build's outcome, and a blank caption is rejected rather than persisting
  garbage.

  Shares `validate_console_line/1` with the two console appenders, so an
  oversized caption is TRUNCATED to `@max_console_line_chars`, not rejected.
  Unlike a console entry it carries NO `truncated_from` marker: `detail` is a
  bare string column with nowhere to put one. That is precisely why
  `validate_console_line/1` keeps its `{:ok, binary}` return shape and the
  disclosure rides in the separate `console_line_meta/1` — changing the /1
  return shape would break this with-chain silently.

  cch-w34-s5: the column is now `:text`
  (`priv/repo/migrations/20260806110000_deployment_detail_to_text.exs`), so the
  2 KB validator is the ONLY bound and the "never affects the build's outcome"
  promise above holds for a caption of any length. It did not before: the column
  was varchar(255) while the shared cap was 2 KB, so a caption of 256..2_000
  characters raised `Postgrex.Error 22001` inside `Repo.update/1` — reachable
  from a long `git_ref`, whose builder caption runs +23 characters over the ref.

  Returns `{:ok, deployment}`, `{:error, :not_found}` for an unknown id, or
  `{:error, :invalid}` for a missing/blank line (the router 422s it).
  """
  @spec set_deployment_detail(binary(), term()) ::
          {:ok, Deployment.t()} | {:error, :not_found | :invalid}
  def set_deployment_detail(id, detail) when is_binary(id) do
    with {:ok, detail} <- validate_console_line(detail),
         %Deployment{} = deployment <- uuid_or_nil(id) && Repo.get(Deployment, id) do
      deployment
      |> Deployment.transition_changeset(%{detail: detail})
      |> Repo.update()
    else
      :error -> {:error, :invalid}
      nil -> {:error, :not_found}
      false -> {:error, :not_found}
      {:error, _} = err -> err
    end
  end

  @doc """
  Transition a Deployment to a new status, optionally stamping `image_tag`,
  `build_log_url`, `failure_reason`, or `became_live_at`. Used by the off-box
  builder (P2) and the box agent (P3). Narrow by design — cannot move a
  deployment between sites.
  """
  @spec transition_deployment(Deployment.t(), map()) ::
          {:ok, Deployment.t()} | {:error, Ecto.Changeset.t()}
  def transition_deployment(%Deployment{} = deployment, attrs) do
    deployment
    |> Deployment.transition_changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Atomically claim the oldest queued Deployment for `worker_id`. Returns
  `{:ok, deployment}` carrying the bumped `claim_epoch`, or `{:error, :no_queued}`
  when the queue is empty.

  Concurrency: the SELECT uses `FOR UPDATE SKIP LOCKED` so two workers racing
  never collide — each picks a distinct row (or one finds no rows). The whole
  operation runs in one transaction, so the epoch bump + status flip + worker
  stamp are atomic with the row lock.

  Fencing: the `claim_epoch` increments on every successful claim; the builder
  passes the observed epoch into `transition_deployment_fenced/4`, which CASes
  on it — a stale-but-alive worker writing after its lease was swept fails the
  CAS instead of corrupting state.
  """
  @spec claim_next_deployment(String.t()) ::
          {:ok, Deployment.t()} | {:error, :no_queued}
  def claim_next_deployment(worker_id) when is_binary(worker_id) and worker_id != "" do
    Repo.transaction(fn ->
      # site-spawner D22: CONTAINER rows only. A static deploy runs ON the box
      # (site-deploy.sh, driven by the control plane over the admin relay) — the
      # off-box container builder has no way to build one, and a row it claimed
      # would be stuck `building` under a worker that will never finish it. The
      # kind guard is what keeps the two pipelines from stealing each other's work.
      #
      # A subquery, NOT a join: `FOR UPDATE` over a join locks the joined `sites`
      # row too, which would put the builder's claim in the lock path of every
      # ordinary site update. The filter only needs to READ the kind.
      container_sites = from(s in Site, where: s.kind == "container", select: s.id)

      query =
        from(d in Deployment,
          where: d.status == "queued" and d.site_id in subquery(container_sites),
          order_by: [asc: d.inserted_at],
          limit: 1,
          lock: "FOR UPDATE SKIP LOCKED"
        )

      case Repo.one(query) do
        nil ->
          Repo.rollback(:no_queued)

        %Deployment{} = d ->
          {:ok, claimed} =
            d
            |> Deployment.transition_changeset(%{
              status: "building",
              claim_worker: worker_id,
              claimed_at: DateTime.truncate(DateTime.utc_now(), :microsecond),
              claim_epoch: d.claim_epoch + 1,
              # dwb-18: narrate the transition the control plane is performing,
              # in the SAME changeset — atomic with the claim, so a console entry
              # for a claim that rolled back can never exist.
              console: narrate_transition(d, builder_claim_line(worker_id))
            })
            |> Repo.update()

          claimed
      end
    end)
  end

  @doc """
  Atomically claim the oldest queued Deployment whose Site is a CONTAINER site
  on `barkpark`, for `worker_id` — the box-scoped twin of
  `claim_next_deployment/1`, and the only claim the builder route reaches
  (jpf-w1-builder-identity).

  WHY THIS EXISTS. `claim_next_deployment/1` selects FLEET-WIDE, so the route
  in front of it could only ever be gated by a fleet-wide principal — the shared
  `WORKER_TOKEN`, one secret that also opens `/v1/internal/*`. That secret now
  lives on customer boxes running untrusted nixpacks builds. Narrowing the QUERY
  to the caller's own box is what makes the per-box, hashed, revocable agent
  token a sufficient credential for the route; without it, a box-scoped identity
  in front of a fleet-wide query would still hand box A a build for box B.

  ALSO A CORRECTNESS FIX, not only a scope one: the builder and the runtime
  share one on-box cache directory and hand the built tarball over through the
  filesystem, so a build claimed by the wrong box was already broken at two or
  more planes — it just failed later and less legibly.

  SUBQUERY, NOT A JOIN — deliberately copied from `claim_next_deployment/1` and
  deliberately NOT from `claim_pending_deployment_for_barkpark/2`, which joins.
  `FOR UPDATE` over a join locks the joined `sites` row as well, which would put
  every builder claim in the lock path of every ordinary site update. Here the
  site is read for two filters (`kind` and `barkpark_id`) and never written, so
  a subquery is both sufficient and cheaper on the lock graph. The two filters
  ride the SAME subquery for the same reason.

  Returns `{:ok, deployment}` (status `queued → building`, epoch bumped), or
  `{:error, :no_queued}` when this box has nothing waiting. A deployment queued
  for ANOTHER box is not a distinguishable outcome — it is simply absent from
  this box's queue, exactly as in `claim_pending_deployment_for_barkpark/2`, so
  no caller can probe for the existence of another tenant's build.
  """
  @spec claim_queued_deployment_for_barkpark(Barkpark.t() | binary(), String.t()) ::
          {:ok, Deployment.t()} | {:error, :no_queued}
  def claim_queued_deployment_for_barkpark(barkpark, worker_id)
      when is_binary(worker_id) and worker_id != "" do
    bp_id = barkpark_id(barkpark)

    Repo.transaction(fn ->
      # site-spawner D22's CONTAINER guard, kept: a static deploy runs ON the
      # box via site-deploy.sh and the container builder cannot build one, so a
      # row it claimed would wedge `building` under a worker that never
      # finishes. Narrowing by box does not relax that guard, it ANDs with it.
      container_sites =
        from(s in Site,
          where: s.kind == "container" and s.barkpark_id == ^bp_id,
          select: s.id
        )

      query =
        from(d in Deployment,
          where: d.status == "queued" and d.site_id in subquery(container_sites),
          order_by: [asc: d.inserted_at],
          limit: 1,
          lock: "FOR UPDATE SKIP LOCKED"
        )

      case Repo.one(query) do
        nil ->
          Repo.rollback(:no_queued)

        %Deployment{} = d ->
          {:ok, claimed} =
            d
            |> Deployment.transition_changeset(%{
              status: "building",
              claim_worker: worker_id,
              claimed_at: DateTime.truncate(DateTime.utc_now(), :microsecond),
              claim_epoch: d.claim_epoch + 1,
              # dwb-18: narrate the transition the control plane is performing,
              # in the SAME changeset — atomic with the claim, so a console entry
              # for a claim that rolled back can never exist.
              console: narrate_transition(d, builder_claim_line(worker_id))
            })
            |> Repo.update()

          claimed
      end
    end)
  end

  @doc """
  site-spawner D22: claim ONE specific Deployment for `worker_id` — the static
  driver's claim, the targeted twin of `claim_next_deployment/1`.

  A static deploy is DRIVEN (the control plane already knows which row it just
  minted); a container deploy is POLLED FOR (the off-box builder asks "what's
  next?"). Same fencing either way: the epoch bumps on every claim, `claimed_at`
  is stamped (so the stale reaper can sweep an abandoned lease), and every
  subsequent write CASes on the observed epoch via
  `transition_deployment_fenced/4`. Runs under `FOR UPDATE` so two drivers racing
  the same row (a retry crossing a reaper-resume) cannot both win.

  Returns `{:ok, deployment}` (status `queued → building`), `{:error, :not_queued}`
  when the row has already moved on, or `{:error, :not_found}`.
  """
  @spec claim_deployment(binary(), String.t()) ::
          {:ok, Deployment.t()} | {:error, :not_found | :not_queued}
  def claim_deployment(deployment_id, worker_id)
      when is_binary(deployment_id) and is_binary(worker_id) and worker_id != "" do
    case uuid_or_nil(deployment_id) do
      nil ->
        {:error, :not_found}

      uuid ->
        Repo.transaction(fn ->
          case Repo.one(from(d in Deployment, where: d.id == ^uuid, lock: "FOR UPDATE")) do
            nil ->
              Repo.rollback(:not_found)

            %Deployment{status: "queued"} = d ->
              {:ok, claimed} =
                d
                |> Deployment.transition_changeset(%{
                  status: "building",
                  stage: "PLAN",
                  claim_worker: worker_id,
                  claimed_at: DateTime.truncate(DateTime.utc_now(), :microsecond),
                  claim_epoch: d.claim_epoch + 1
                })
                |> Repo.update()

              claimed

            %Deployment{} ->
              Repo.rollback(:not_queued)
          end
        end)
    end
  end

  @doc """
  Find a Site's deployment by `build_id` — the PLAN idempotency lookup (a repeat
  build of unchanged code+content+config) and the rollback's "which row owns the
  build the box just flipped to?" resolution. Nil when nothing matches.
  """
  @spec find_deployment_by_build_id(binary(), String.t()) :: Deployment.t() | nil
  def find_deployment_by_build_id(site_id, build_id)
      when is_binary(site_id) and is_binary(build_id) do
    case uuid_or_nil(site_id) do
      nil ->
        nil

      uuid ->
        Deployment
        |> where([d], d.site_id == ^uuid and d.build_id == ^build_id)
        |> order_by([d], desc: d.inserted_at)
        |> limit(1)
        |> Repo.one()
    end
  end

  @doc """
  site-spawner D22 (+ search-template W6): the BOX-RELAY-DRIVEN deployments the
  reaper requeued — rows that were claimed at least once (`claim_epoch > 0`) and
  are back at `queued` because their driver died with the control plane (or the
  box restarted mid-build under it).

  Nothing else in the fleet claims these rows (`claim_next_deployment/1` is
  kind-scoped to container — the off-box builder), so without this the reaper's
  requeue would hand the row to nobody and it would sit `queued` forever — an
  eternal spinner wearing the reaper's own uniform. Originally static-only;
  live-caught twice in one evening that a NODE row strands identically (W7 made
  node ride the same box relay), so the sweep now covers both box-driven kinds.
  `Sites.Deploy.resume_orphaned/0` re-drives each.

  Content-bound only: an UNBOUND row is not an orphan, it is un-buildable, and
  the sweep's no-source pass terminates it with an honest reason.

  ## The NEVER-CLAIMED orphan (task-c4c9a54cd073e011)

  `claim_epoch > 0` alone described only HALF the orphan class, and the half it
  missed is the one nothing else could see. A box-driven row's FIRST driver is
  spawned by `Sites.Deploy.TaskStarter.start/1`; a supervisor that REFUSES the
  child (max_children, a dead supervisor) leaves the row exactly as minted —
  `queued`, `claim_epoch == 0`, `claimed_at` nil. Every reaper pass in
  `reap_stale_deployments/0` is either `claimed_at`-gated (i–iv) or scoped to a
  row that can never build (0a container-without-source, 0b unbound static), so a
  static site WITH a dataset, or a node site, whose first spawn was refused
  matched NOTHING and sat `queued` forever. The requeue path could not reach it
  either: nothing had ever moved it to `building`, so there was nothing to
  requeue.

  So the scope is `claim_epoch > 0` OR "never claimed and older than the lease
  horizon". The age gate is what keeps a FRESH row out: the route that minted it
  is driving it right now, and `Deploy.run/1` claims within milliseconds — a
  never-claimed row still `queued` a full `deployment_stale_after_seconds/0`
  later is one whose driver never started. Cancelled rows are excluded by
  `d.status == "queued"` (a cancel writes `"cancelled"`), so nothing resurrects a
  build the fleet already refused — an auto-deploy refusal, a superseded or torn
  down preview, a box's terminal, or (since task-4187bcf6d0424cfc) an operator's
  cancel, stamped `failure_reason: "operator_cancelled"`.

  Being FOUND here is a re-attempt, not a cure: if the spawn keeps being refused
  the row stays `claim_epoch == 0` and comes back next sweep. Pass (0c) of
  `reap_stale_deployments/0` is the bound — it terminates such a row once the
  re-attempts have burned the same budget a claimed row gets.

  ## The PREBUILT mint is NOT an orphan (ssw9-bl-stale-reaper-prebuilt-mint)

  A prebuilt row awaiting its upload wears the never-claimed shape exactly —
  `queued`, `claim_epoch == 0`, `claimed_at` nil, past the lease horizon while
  the client is still building — but it is not an orphan: it has no driver
  BY DESIGN (charter D86 starts none until the artifact route hands the bytes
  over), and re-driving it would ship a prebuilt run with NO artifact. The box
  refuses that run and the 202-echo check turns the refusal into a failed
  deployment, so re-driving it does not rescue the row, it KILLS a client's
  build mid-upload with a box refusal. Excluded here; pass (0d) of
  `reap_stale_deployments/0` is its bound instead, on its own client-sized
  window and with a reason that names the missing upload.
  """
  @spec list_orphaned_static_deployments() :: [Deployment.t()]
  def list_orphaned_static_deployments do
    never_claimed_before =
      DateTime.utc_now()
      |> DateTime.add(-deployment_stale_after_seconds(), :second)
      |> DateTime.truncate(:microsecond)

    from(d in Deployment,
      join: s in Site,
      on: s.id == d.site_id,
      where:
        d.status == "queued" and s.kind in ["static", "node"] and
          not is_nil(s.bootstrap_dataset) and
          (d.claim_epoch > 0 or d.inserted_at < ^never_claimed_before),
      order_by: [asc: d.inserted_at]
    )
    |> where(^not_awaiting_prebuilt_upload())
    |> Repo.all()
  end

  @doc """
  Update a site's OPERATOR-MUTABLE settings — the narrow set that is safe to
  change between deploys: `theme` (the deploy-pinned palette; takes effect on
  the next build) and `doc_type` (the content type the build features). Name,
  slug, kind, framework and template stay immutable here — they index
  infrastructure (routes, port pairs, materialized source trees).

  search-template W8: theme pinning on live sites previously required psql on
  the CP db — an operator gap, not perfection.
  """
  @spec update_site_settings(Site.t(), map()) :: {:ok, Site.t()} | {:error, Ecto.Changeset.t()}
  def update_site_settings(%Site{} = site, attrs) when is_map(attrs) do
    site
    |> Site.settings_changeset(attrs)
    |> Repo.update()
  end

  @doc """
  task-71082f5541c13b53 (N-08): record whether the site's form endpoint is on.
  Called by the forms route only AFTER the box accepted the endpoint write, so
  the bit never claims an endpoint the box does not hold.
  """
  def set_site_forms_enabled(%Site{} = site, enabled?) when is_boolean(enabled?) do
    site
    |> Site.forms_changeset(%{forms_enabled: enabled?})
    |> Repo.update()
  end

  @doc """
  Repoint a Site's live deployment pointer — the static ROLLBACK's flip (charter
  D5). The box has already repointed its `current` symlink; this makes the control
  plane's view agree immediately, so `bp cloud site status` never reports the
  build it just rolled AWAY from.

  Deliberately narrow (`runtime_changeset`): it cannot rename or re-team a site.
  """
  @spec set_site_current_deployment(Site.t(), binary() | nil) ::
          {:ok, Site.t()} | {:error, Ecto.Changeset.t()}
  def set_site_current_deployment(%Site{} = site, deployment_id) do
    site
    |> Site.runtime_changeset(%{current_deployment_id: deployment_id})
    |> Repo.update()
  end

  # NOTE: `set_cf_binding/2` (the D57 CF-in-front persist) is defined ONCE, above,
  # by the cf-edge-binding-schema slice — the charter D51 owner of the cf_* columns
  # and their narrow, inclusion-validated `Site.cf_binding_changeset/2`. The DNS
  # writer's earlier schema-tolerant stopgap was removed at review to avoid a
  # duplicate clause (`--warnings-as-errors` merge-gate failure); the canonical
  # validating+transactional version is call-compatible with the deploy handler.

  @doc """
  Transition a claimed Deployment, CASing on the worker's observed epoch. Returns
  `{:ok, deployment}` when the CAS holds; `{:error, :stale_epoch}` when the row's
  epoch has moved past `observed_epoch` (lease swept, re-claimed by another
  worker, or even the same worker after a re-claim); `{:error, :not_found}` when
  the deployment id doesn't exist.

  This is the fenced write the off-box builder uses for status updates — pushing,
  live, failed — without trampling a parallel re-claim.
  """
  @spec transition_deployment_fenced(binary(), String.t(), non_neg_integer(), map()) ::
          {:ok, Deployment.t()} | {:error, :stale_epoch | :not_found | Ecto.Changeset.t()}
  def transition_deployment_fenced(deployment_id, worker_id, observed_epoch, attrs)
      when is_binary(deployment_id) and is_binary(worker_id) and is_integer(observed_epoch) do
    # A non-UUID id would make the `d.id == ^deployment_id` query raise
    # Ecto.Query.CastError → HTTP 500; route it to the documented 404 branch.
    case uuid_or_nil(deployment_id) do
      nil ->
        {:error, :not_found}

      _uuid ->
        # notifications (wave 28 S6, extended to the success terminal by
        # cch-w30-bl): the dispatch is POST-transaction on purpose.
        # `do_transition_deployment_fenced/4` runs the whole write inside
        # `Repo.transaction`, so a dispatch placed inside would email BEFORE
        # commit and phantom-email whenever a later clause rolls back. It is also
        # EDGE-triggered on the PRIOR status — `Sites.Deploy.record_stage/2`
        # re-drives this same writer on every stage report and
        # `status_for_stage/2` carries "failed" forward unchanged, so failed →
        # failed rewrites are routine and must not re-alert.
        #
        # `dispatch_deployment_terminal/2` is SHARED with
        # `transition_deployment_with_site_update/5` — the other writer that can
        # land a terminal status — so neither terminal has a producer the other
        # path is missing.
        case do_transition_deployment_fenced(deployment_id, worker_id, observed_epoch, attrs) do
          {:ok, {prior_status, %Deployment{} = updated}} ->
            dispatch_deployment_terminal(prior_status, updated)
            {:ok, updated}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp do_transition_deployment_fenced(deployment_id, worker_id, observed_epoch, attrs) do
    Repo.transaction(fn ->
      query =
        from(d in Deployment,
          where: d.id == ^deployment_id,
          lock: "FOR UPDATE"
        )

      case Repo.one(query) do
        nil ->
          Repo.rollback(:not_found)

        %Deployment{claim_epoch: e, claim_worker: w}
        when e != observed_epoch or w != worker_id ->
          Repo.rollback(:stale_epoch)

        %Deployment{} = d ->
          if illegal_deployment_transition?(d, attrs) do
            Repo.rollback(:illegal_transition)
          else
            case d |> Deployment.transition_changeset(attrs) |> Repo.update() do
              # The PRIOR status rides out with the row so the public wrapper can
              # edge-trigger its alert. Unwrapped there — callers still see
              # `{:ok, %Deployment{}}`.
              {:ok, updated} -> {d.status, updated}
              {:error, cs} -> Repo.rollback(cs)
            end
          end
      end
    end)
  end

  @doc """
  Like `transition_deployment_fenced/4`, but in the SAME transaction also updates
  the Deployment's Site with the `site_attrs` runtime-changeset map (allowed
  keys: `:port`, `:current_deployment_id`). This is how the on-box agent flips
  the live-pointer atomically with the deployment going `live` — no window where
  the deployment is `live` but the site still points at the old port, or vice
  versa.

  Returns the updated deployment on success; same `:stale_epoch` / `:not_found`
  / changeset errors as the simple variant.
  """
  @spec transition_deployment_with_site_update(
          binary(),
          String.t(),
          non_neg_integer(),
          map(),
          map()
        ) ::
          {:ok, Deployment.t()} | {:error, :stale_epoch | :not_found | Ecto.Changeset.t()}
  def transition_deployment_with_site_update(
        deployment_id,
        worker_id,
        observed_epoch,
        deployment_attrs,
        site_attrs
      )
      when is_binary(deployment_id) and is_binary(worker_id) and
             is_integer(observed_epoch) and is_map(site_attrs) do
    # A non-UUID id would make the `d.id == ^deployment_id` query raise
    # Ecto.Query.CastError → HTTP 500; route it to the documented 404 branch.
    case uuid_or_nil(deployment_id) do
      nil ->
        {:error, :not_found}

      _uuid ->
        # cch-w30-bl: THE SUCCESS TERMINAL'S PRODUCER LIVES HERE, not only on the
        # fenced writer beside it. `Sites.Deploy.settle_live/2` drives every
        # static site build — the dominant path — through THIS function, and it
        # had no post-transaction dispatch at all, so a `deployment_succeeded`
        # producer bolted onto `transition_deployment_fenced/4` alone would have
        # missed every one of them. Same post-commit discipline, same edge
        # trigger, same helper.
        case do_transition_deployment_with_site_update(
               deployment_id,
               worker_id,
               observed_epoch,
               deployment_attrs,
               site_attrs
             ) do
          {:ok, {prior_status, %Deployment{} = updated}} ->
            dispatch_deployment_terminal(prior_status, updated)
            {:ok, updated}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp do_transition_deployment_with_site_update(
         deployment_id,
         worker_id,
         observed_epoch,
         deployment_attrs,
         site_attrs
       ) do
    Repo.transaction(fn ->
      query =
        from(d in Deployment,
          where: d.id == ^deployment_id,
          lock: "FOR UPDATE",
          preload: [:site]
        )

      case Repo.one(query) do
        nil ->
          Repo.rollback(:not_found)

        %Deployment{claim_epoch: e, claim_worker: w}
        when e != observed_epoch or w != worker_id ->
          Repo.rollback(:stale_epoch)

        %Deployment{} = d ->
          if illegal_deployment_transition?(d, deployment_attrs) do
            Repo.rollback(:illegal_transition)
          else
            with {:ok, updated} <-
                   d |> Deployment.transition_changeset(deployment_attrs) |> Repo.update(),
                 {:ok, _site} <-
                   d.site |> Site.runtime_changeset(site_attrs) |> Repo.update() do
              # The PRIOR status rides out with the row, exactly as the simple
              # fenced writer does it, so the public wrapper can edge-trigger.
              # Unwrapped there — callers still see `{:ok, %Deployment{}}`.
              {d.status, updated}
            else
              {:error, cs} -> Repo.rollback(cs)
            end
          end
      end
    end)
  end

  # The fenced writers enforce the from-status transition graph here, where the
  # current row is locked and in hand — the changeset only knows the target
  # status is a valid enum, not that the edge from the current status is legal
  # (e.g. failed → live, live → building). A nil target means a field-only
  # update (image_tag / build_log_url / failure_reason) → always allowed.
  defp illegal_deployment_transition?(%Deployment{status: from}, attrs) do
    target = Map.get(attrs, :status) || Map.get(attrs, "status")
    target != nil and not Deployment.legal_transition?(from, target)
  end

  ## Agent (on-box runtime) — pending pickup + atomic claim, scoped to the
  ## agent's Barkpark. The runtime executor (P3) calls these to drive
  ## Deployments from `pushing` → `live` (or → `failed` on health-check fail).

  @doc """
  List Deployments in `pushing` status that belong to a Site on `barkpark` —
  the on-box agent's pending queue. Newest first so a fresh deploy claims first.
  """
  @spec list_pending_deployments_for_barkpark(Barkpark.t() | binary()) :: [Deployment.t()]
  def list_pending_deployments_for_barkpark(barkpark) do
    bp_id = barkpark_id(barkpark)

    from(d in Deployment,
      join: s in Site,
      on: s.id == d.site_id,
      where: d.status == "pushing" and s.barkpark_id == ^bp_id,
      order_by: [desc: d.inserted_at],
      # Preload the site in the SAME query so deployment_with_site_json/1 (which
      # bundles the site's slug + domains) never falls back to a per-row
      # Registry.get_site/1 — i.e. no N+1 when listing multiple pending deploys.
      preload: [site: s]
    )
    |> Repo.all()
  end

  @doc """
  Atomically claim the oldest pushing Deployment whose Site is on `barkpark`,
  for `worker_id`. The on-box agent's analogue of `claim_next_deployment/1` —
  same `FOR UPDATE SKIP LOCKED` discipline + epoch bump, narrower filter.

  Returns `{:ok, deployment}` with the bumped epoch, or `{:error, :no_pending}`
  when the agent has nothing waiting on this box. Returns `{:error, :wrong_box}`
  is NOT a case — a deployment whose site is on another box simply isn't in
  this barkpark's queue, indistinguishable from an empty queue, and that is
  intentional (no cross-box existence leak).
  """
  @spec claim_pending_deployment_for_barkpark(Barkpark.t() | binary(), String.t()) ::
          {:ok, Deployment.t()} | {:error, :no_pending}
  def claim_pending_deployment_for_barkpark(barkpark, worker_id)
      when is_binary(worker_id) and worker_id != "" do
    bp_id = barkpark_id(barkpark)

    Repo.transaction(fn ->
      query =
        from(d in Deployment,
          join: s in Site,
          on: s.id == d.site_id,
          where:
            d.status == "pushing" and s.barkpark_id == ^bp_id and
              is_nil(d.claim_worker),
          order_by: [asc: d.inserted_at],
          limit: 1,
          lock: "FOR UPDATE SKIP LOCKED",
          select: d
        )

      case Repo.one(query) do
        nil ->
          Repo.rollback(:no_pending)

        %Deployment{} = d ->
          {:ok, claimed} =
            d
            |> Deployment.transition_changeset(%{
              claim_worker: worker_id,
              claimed_at: DateTime.truncate(DateTime.utc_now(), :microsecond),
              claim_epoch: d.claim_epoch + 1
            })
            |> Repo.update()

          claimed
      end
    end)
  end

  @doc """
  Age (seconds) of the OLDEST `queued` container-site deployment per barkpark,
  for the given barkpark ids — `%{barkpark_id => seconds}`, no entry for a
  barkpark with nothing queued (jpf-w1-queue-age-alarm, charter D6).

  READ-ONLY on purpose, and deliberately NOT a reaper pass: the reaper below is
  a MUTATING builder-lease mechanism whose passes are all `claimed_at`-gated —
  a queued row no builder ever claimed has `claimed_at` nil and is invisible to
  it by design. This aggregate surfaces exactly that orphan class. ONE GROUP BY
  query for the whole fleet list (the same no-N+1 shape as
  `latest_health_payload_map/1`), joined Deployment→Site on `barkpark_id`.
  `s.kind == "container"` mirrors the builder's own claim scope
  (`claim_next_deployment`): only container-site rows wait on the off-box
  builder, so only they can stall in this sense. MAX(age) == the oldest
  `inserted_at`, so the row that has waited longest names the number.
  """
  @spec queued_deploy_age_map([Ecto.UUID.t()]) :: %{optional(Ecto.UUID.t()) => non_neg_integer()}
  def queued_deploy_age_map([]), do: %{}

  def queued_deploy_age_map(ids) when is_list(ids) do
    now = DateTime.utc_now()

    from(d in Deployment,
      join: s in Site,
      on: d.site_id == s.id,
      where: s.barkpark_id in ^ids and d.status == "queued" and s.kind == "container",
      group_by: s.barkpark_id,
      select: {s.barkpark_id, min(d.inserted_at)}
    )
    |> Repo.all()
    |> Map.new(fn {id, oldest} -> {id, max(DateTime.diff(now, oldest, :second), 0)} end)
  end

  # THE ONE OWNER of "this row is a prebuilt mint still waiting for its bytes"
  # (ssw9). THREE queries below need it and they need it to mean the same thing:
  # pass (0a) and pass (0c) must NOT reap such a row (their reasons are lies for
  # it — see @prebuilt_upload_missing_reason), and pass (0d) reaps exactly it,
  # once its grace window is spent. Three hand-written copies of a predicate is
  # how two of them end up disagreeing after the third is edited.
  #
  # Applied as its OWN `where/2` at each call site rather than as a conjunct
  # inside a `from` — Ecto expands a dynamic only when it IS the whole filter
  # expression (`Builder.Filter.filter!/6` matches on a bare `%DynamicExpr{}`),
  # so `... and ^predicate()` compiles fine and then raises
  # `invalid dynamic expression` at RUN time, from the reaper's Oban job.
  #
  # `coalesce(d.source, "box-build")` rather than a bare `d.source != "prebuilt"`
  # on purpose: `source` was ADDED in W9, so a pre-W9 row can hold SQL NULL, and
  # `NULL != 'prebuilt'` is NULL, not true — a bare comparison would silently
  # drop every legacy row out of the passes that must still see it. The column
  # default is "box-build", which is exactly what a NULL means.
  defp awaiting_prebuilt_upload do
    dynamic([d], coalesce(d.source, "box-build") == "prebuilt" and is_nil(d.artifact_sha256))
  end

  defp not_awaiting_prebuilt_upload, do: dynamic([d], not (^awaiting_prebuilt_upload()))

  @doc """
  oban-substrate: proactively recover deployments wedged past the staleness
  threshold, the deploy-queue twin of `reap_stale_provision_jobs/0`. This is what
  `BarkparkCloud.Workers.StaleDeploymentReaper` calls every minute so a crashed
  builder or on-box agent is recovered on a fixed cadence instead of leaving the
  site's deploy queue stuck behind an eternal spinner.

  Neither claim path recovers a wedged row lazily: `claim_next_deployment/1` only
  matches `status == "queued"`, so a builder that crashes after the claim leaves
  the row "building" forever; `claim_pending_deployment_for_barkpark/2` requires
  `is_nil(claim_worker)`, so a crashed on-box agent wedges a "pushing" row
  forever. This sweep is the lease that fences both, in four status-guarded
  `update_all` passes (the first NOT staleness-gated) against
  `stale_before = now - deployment_stale_after_seconds`:

    * (0) FAIL a `queued` row with NO build source. KIND-SCOPED (site-spawner
      D28): "no build source" means something DIFFERENT for each Site kind, so
      this is two status-guarded passes summed into one `no_source_failed` count.
      A CONTAINER row is un-buildable with no `artifact_url` AND a site with no
      `github_repo`. A CONTENT-BOUND row — STATIC *or* NODE, the two kinds
      whose build reads from a Barkpark dataset — is content-bound, not
      artifact-bound: it is
      un-buildable exactly when its site has no `bootstrap_dataset` (nothing to
      read content from) — a legitimate static row (bound dataset, no artifact,
      no repo) matches the CONTAINER predicate exactly, so a single un-scoped
      pass would terminally fail every static deploy within 60s with a message
      about artifacts and GitHub repos that names neither the cause nor the cure.
      Kind-scoping the container pass ALONE is the other half of the trap: an
      UNBOUND content-bound row would then match nothing and spin `queued`
      forever — the eternal spinner this sweep exists to kill. Hence: two passes,
      each with its own honest reason, and between them they name ALL THREE
      kinds — container in (0a), static AND node in (0b) — so no kind is left
      silently uncovered. Such a row can NEVER build regardless of fleet
      (nothing to build from), so it would otherwise sit queued forever behind an
      eternal dashboard spinner. NOT staleness-gated (it is un-buildable the
      instant it exists). Repo-backed queued rows (a `github_repo` is set) are
      left untouched — they await the source-build path. Run FIRST so it only
      fails rows genuinely queued at sweep start, never a row the requeue pass
      moves building → queued in this same sweep.
    * (0c) FAIL a `queued`, NEVER-CLAIMED (`claim_epoch == 0`) box-driven row
      (static/node) whose REFUSED DRIVER SPAWN has now cost it the same budget a
      claimed row gets — `max_deploy_claims/0` × `deployment_stale_after_seconds/0`
      of age (task-c4c9a54cd073e011). The budget is expressed in TIME because a
      never-claimed row has no epoch to count: nothing ever claimed it, so
      `claim_epoch` is pinned at 0 no matter how many sweeps re-attempt the
      spawn. This is the terminal half of a PAIR —
      `list_orphaned_static_deployments/0` re-attempts such a row every sweep
      (see its docstring); without a bound that retry loop IS the eternal
      spinner, and without the retry a transient supervisor blip would kill a
      perfectly good build. Container rows are out of scope on purpose: they wait
      on the off-box builder's claim, and a long claim queue is not a fault
      (`queued_deploy_age_map/1` is that class's read-only alarm). Run after
      (0a)/(0b) so an un-buildable row still dies with the reason that names its
      own cure, never this one.
    * (0d) FAIL a `queued` PREBUILT row whose artifact was NEVER UPLOADED
      (`artifact_sha256` nil) once `prebuilt_upload_grace_seconds/0` has passed
      since the mint (ssw9-bl-stale-reaper-prebuilt-mint). Charter D86's
      mint-then-upload lane mints such a row and starts NO driver on purpose, so
      it wears the exact shape (0c) reaps — `queued`, `claim_epoch == 0`,
      `claimed_at` nil — while nothing has refused anything: the client simply
      never uploaded. (0a) and (0c) therefore EXCLUDE it (their reasons name a
      missing repo and a refused spawn; both are lies here) and this pass owns
      it, with its own client-sized window and a reason that names the missing
      upload. NOT kind-scoped — `prebuilt_enabled` is per-site with no kind
      guard on the deploy route.
    * (i) FAIL a stale `building` row whose `claim_epoch` has reached
      `max_deploy_claims/0` — terminal, so a permanently-crashing build stops
      looping. Run before the requeue pass so an exhausted row terminates
      instead of requeueing.
    * (ii) REQUEUE the remaining stale `building` rows → `queued` (claim_worker /
      claimed_at cleared). `claim_epoch` is deliberately NOT touched — the next
      `claim_next_deployment/1` bumps it, so a resurrected old builder's fenced
      write fails the existing `transition_deployment_fenced/4` CAS by design.
    * (iii) FAIL a stale `pushing` row whose `claim_epoch` has reached
      `max_deploy_claims/0` — terminal, the on-box-delivery twin of pass (i).
      `claim_pending_deployment_for_barkpark/2` bumps `claim_epoch` on every
      re-claim, so a `pushing` row a permanently-down box keeps failing to accept
      exhausts its budget; without this it would be re-released every sweep and
      never fail (an eternal spinner). Run before the release pass so an exhausted
      row terminates instead of releasing.
    * (iv) RELEASE the remaining stale on-box agent claims on `pushing` rows
      (clear claim_worker / claimed_at only — status STAYS `pushing`) so
      `claim_pending_deployment_for_barkpark/2` re-matches them for a fresh agent
      (a transient blip is still retried).
    * (v) FAIL an UNCLAIMED `pushing` row nobody has touched for a full claim
      budget (task-bbe3ecbf50c733e3) — the terminal bound pass (iv) was missing.
      (iii) and (iv) both require `not is_nil(d.claim_worker)`, and (iv) itself
      writes `claim_worker: nil` while LEAVING the status at `pushing`, so the
      row it just released matches NEITHER pass again: a box that never comes
      back can no longer burn `claim_epoch`, `claim_epoch` never reaches
      `max_deploy_claims/0`, and the row is invisible to the whole sweep
      FOREVER. The builder's handoff (`Web.Router`'s `put_handoff_claim_worker/2`
      sends `claim_worker: null` + `claim_epoch: 0`) leaves the identical shape,
      so a handed-off row no box ever claims wedges the same way. Its cost is
      not cosmetic: `deployments_active_site_env_index` is partial on
      `status IN ('queued','building','pushing') AND environment = 'production'`,
      so ONE wedged row blocks every future production deploy for that site and
      `Sites.AutoDeployWorker` defers behind it on an unbounded 60s loop. The
      budget is TIME, mirroring pass (0c) for the same reason: a row with no
      claim on it has no epoch to count, so it is given exactly what a claimed
      row is given — `max_deploy_claims/0` leases of
      `deployment_stale_after_seconds/0` — measured from `updated_at`, which
      pass (iv) stamps on release. A box that DOES come back inside that window
      re-claims (bumping `claim_epoch`), and if it dies again (iv) releases it
      with a fresh `updated_at`: the transient-blip retry is unbounded for a box
      that keeps returning, and only permanent silence terminates. Stamped with
      @instance_unreachable_reason — the SAME fault pass (iii) names, so its
      count is summed into `pushing_failed` rather than minted as a new key
      (the (0a)/(0b) → `no_source_failed` precedent: one fault, one number).

  Each pass is a status-guarded `update_all`, so a race with a concurrent claim
  simply no-ops on rows the other path already moved. Returns
  `%{failed: n, requeued: n, released: n, pushing_failed: n, no_source_failed: n,
  spawn_failed: n, upload_missing_failed: n}`; an empty sweep returns all-zeros
  and never raises.

  `spawn_failed` is deliberately its OWN key rather than another summand of
  `no_source_failed` (which pairs 0a and 0b): "the driver was never spawned" and
  "this row has nothing to build from" are different faults with different cures,
  and a count that folds them together cannot tell an operator which one their
  fleet is producing.
  """
  @spec reap_stale_deployments() :: %{
          failed: non_neg_integer(),
          requeued: non_neg_integer(),
          released: non_neg_integer(),
          pushing_failed: non_neg_integer(),
          no_source_failed: non_neg_integer(),
          spawn_failed: non_neg_integer(),
          upload_missing_failed: non_neg_integer()
        }
  def reap_stale_deployments do
    now = DateTime.truncate(DateTime.utc_now(), :microsecond)
    stale_before = DateTime.add(now, -deployment_stale_after_seconds(), :second)
    max_claims = max_deploy_claims()

    # (0) No build source — KIND-SCOPED (site-spawner D28). Two status-guarded
    # passes, summed into ONE `no_source_failed` count so the worker's asserted
    # return shape is unchanged. Both terminate a row that can NEVER build
    # (queued → failed) so the dashboard renders a real failure instead of an
    # eternal spinner. NOT staleness-gated — such a row is un-buildable the
    # instant it exists. Run FIRST so they only fail rows genuinely queued at
    # sweep start — never a row the requeue pass (ii) moves building → queued in
    # this same sweep.
    #
    # (0a) CONTAINER: no artifact_url AND a site with no connected github_repo.
    # `s.kind == "container"` is LOAD-BEARING, not cosmetic: a legitimate static
    # row (content-bound, artifact-less, repo-less) matches this predicate
    # exactly, so without the kind guard the sweep terminally fails every static
    # deploy within 60s — mislabelled with artifact/GitHub copy that names
    # neither its cause nor its cure.
    {container_failed, container_rows} =
      from(d in Deployment,
        join: s in Site,
        on: s.id == d.site_id,
        where:
          d.status == "queued" and s.kind == "container" and is_nil(d.artifact_url) and
            is_nil(s.github_repo),
        select: {d.id, d.site_id, d.stage, d.git_ref, d.content_rev, d.build_id}
      )
      |> where(^not_awaiting_prebuilt_upload())
      |> Repo.update_all(
        set: [
          status: "failed",
          failure_reason: @no_build_source_reason,
          detail: failure_detail(@no_build_source_reason),
          updated_at: now
        ]
      )

    # (0b) CONTENT-BOUND — STATIC *AND* NODE: the twin, and the half a naive
    # kind-scope forgets. A static build reads its content from a Barkpark
    # dataset, so its build source IS the content binding — a site with no
    # `bootstrap_dataset` has nothing to build from and can never succeed.
    # Without this pass an unbound content-bound row matches NOTHING (0a excludes
    # it by kind) and spins `queued` forever: the exact eternal-spinner disease
    # the reaper exists to cure. The reason names the cure the user can actually
    # run.
    #
    # BOTH content-bound kinds, not just static (task-85693fd7401812fd). A NODE
    # site is content-bound EXACTLY like a static one, and this is CITED, not
    # re-derived — the repo already states it in three places: `Web.Router`'s
    # `require_content_binding/2` ("a NODE site is content-bound EXACTLY like a
    # static one — its SSR build fetches from workspace/project/dataset and has
    # literally nothing to render without all three"), `Web.Router`'s
    # `mint_site_read_token/3` ("a node site is content-bound like a static one,
    # so it mints the SAME public-read token over the SAME scoped route"), and
    # `list_orphaned_static_deployments/0` in THIS module ("live-caught twice in
    # one evening that a NODE row strands identically (W7 made node ride the same
    # box relay), so the sweep now covers both box-driven kinds").
    #
    # Left at `== "static"`, an unbound NODE row matched NEITHER (0a) (excluded
    # by kind) NOR (0b) (excluded by kind) and inherited the exact eternal
    # spinner this pass exists to kill. LATENT, NOT LIVE:
    # `require_content_binding("node", attrs)` refuses an unbound node create at
    # the door, `create_site/2` has exactly one caller downstream of that guard,
    # no update path can NULL an existing `bootstrap_dataset`, and the guard and
    # the node kind landed in the SAME commit (afa5c5d49d) — so no unbound node
    # row can exist today. This pass is the BACKSTOP for a door-guard regression,
    # and a backstop covering 2 of 3 kinds fails SILENTLY.
    {static_failed, static_rows} =
      from(d in Deployment,
        join: s in Site,
        on: s.id == d.site_id,
        where:
          d.status == "queued" and s.kind in ["static", "node"] and
            is_nil(s.bootstrap_dataset),
        select: {d.id, d.site_id, d.stage, d.git_ref, d.content_rev, d.build_id}
      )
      |> Repo.update_all(
        set: [
          status: "failed",
          failure_reason: @no_content_binding_reason,
          detail: failure_detail(@no_content_binding_reason),
          updated_at: now
        ]
      )

    no_source_failed = container_failed + static_failed

    # (0c) THE REFUSED DRIVER SPAWN, out of budget (task-c4c9a54cd073e011). A
    # box-driven row (static/node) whose FIRST driver spawn was refused by
    # `Sites.Deploy.TaskStarter.start/1` is never claimed: `claim_epoch` stays 0
    # and `claimed_at` stays nil, so passes (i)–(iv) — all `claimed_at`-gated —
    # cannot see it, (0a) excludes it by kind and (0b) by its dataset binding.
    # It sat `queued` forever.
    #
    # `list_orphaned_static_deployments/0` now RE-ATTEMPTS such a row every
    # sweep; this pass is its BOUND. The budget is TIME, not attempts, because
    # `claim_epoch` cannot move for a row nothing ever claimed — so the row is
    # given exactly what a claimed row is given (`max_deploy_claims/0` leases of
    # `deployment_stale_after_seconds/0`) before it is told the truth.
    #
    # Container rows are out of scope: they legitimately wait on the off-box
    # builder's claim (`queued_deploy_age_map/1` is that class's read-only
    # alarm), and failing a queue for being a queue would be a new defect.
    # `d.status == "queued"` also keeps an ALREADY-CANCELLED row (status
    # "cancelled") out — nothing here resurrects or re-terminates one, whether
    # the fleet cancelled it or an operator did (`operator_cancel_deployment/3`,
    # stamped `failure_reason: "operator_cancelled"`).
    spawn_budget_before =
      DateTime.add(now, -(max_claims * deployment_stale_after_seconds()), :second)

    {spawn_failed, spawn_rows} =
      from(d in Deployment,
        join: s in Site,
        on: s.id == d.site_id,
        where:
          d.status == "queued" and d.claim_epoch == 0 and s.kind in ["static", "node"] and
            d.inserted_at < ^spawn_budget_before,
        select: {d.id, d.site_id, d.stage, d.git_ref, d.content_rev, d.build_id}
      )
      |> where(^not_awaiting_prebuilt_upload())
      |> Repo.update_all(
        set: [
          status: "failed",
          failure_reason: @spawn_refused_reason,
          detail: failure_detail(@spawn_refused_reason),
          updated_at: now
        ]
      )

    # (0d) THE MINT THAT NEVER GOT ITS BYTES (ssw9-bl-stale-reaper-prebuilt-mint).
    # A prebuilt row is minted with no driver by design and waits for the client
    # to upload its `dist/`; until then it is `queued`, `claim_epoch == 0`,
    # `artifact_sha256` nil — indistinguishable BY SHAPE from a refused driver
    # spawn, which is why (0c) above used to reap it and accuse a spawn that
    # never happened. Both (0a) and (0c) now exclude it; this pass is the bound
    # that keeps excluding it from being a zombie.
    #
    # NOT kind-scoped, unlike (0a)/(0c): `prebuilt_enabled` is a per-SITE opt-in
    # with no kind guard on the deploy route, so a container site can mint a
    # prebuilt row too, and its fault is identical.
    #
    # Its own window — `prebuilt_upload_grace_seconds/0`, not the fleet's lease
    # or claim budget — because what it waits on is the CLIENT'S build, not any
    # worker of ours. `d.status == "queued"` keeps an already-cancelled row and a
    # row whose upload DID arrive (the artifact route starts the driver, which
    # claims it out of `queued`) out by construction; `is_nil(artifact_sha256)`
    # is the second, independent proof that no bytes ever landed.
    prebuilt_grace_before =
      DateTime.add(now, -prebuilt_upload_grace_seconds(), :second)

    {upload_missing_failed, upload_missing_rows} =
      from(d in Deployment,
        where: d.status == "queued" and d.inserted_at < ^prebuilt_grace_before,
        select: {d.id, d.site_id, d.stage, d.git_ref, d.content_rev, d.build_id}
      )
      |> where(^awaiting_prebuilt_upload())
      |> Repo.update_all(
        set: [
          status: "failed",
          failure_reason: @prebuilt_upload_missing_reason,
          detail: failure_detail(@prebuilt_upload_missing_reason),
          updated_at: now
        ]
      )

    # (i) Over budget: fail it (don't requeue). Run before the requeue pass so an
    # exhausted row terminates — the requeue pass's status guard then skips it.
    {failed, failed_rows} =
      from(d in Deployment,
        where:
          d.status == "building" and d.claimed_at < ^stale_before and
            d.claim_epoch >= ^max_claims,
        select: {d.id, d.site_id, d.stage, d.git_ref, d.content_rev, d.build_id}
      )
      |> Repo.update_all(
        set: [
          status: "failed",
          failure_reason: @stale_builder_reason,
          detail: failure_detail(@stale_builder_reason),
          claim_worker: nil,
          claimed_at: nil,
          updated_at: now
        ]
      )

    # (ii) Under budget: requeue so a fresh claim_next_deployment picks it up (and
    # bumps claim_epoch then). claim_epoch is left untouched by design.
    {requeued, _} =
      from(d in Deployment,
        where: d.status == "building" and d.claimed_at < ^stale_before
      )
      |> Repo.update_all(
        set: [status: "queued", claim_worker: nil, claimed_at: nil, updated_at: now]
      )

    # (iii) Over budget: fail a stale `pushing` row whose `claim_epoch` has
    # reached `max_deploy_claims/0` — terminal, mirroring pass (i) for building.
    # `claim_pending_deployment_for_barkpark/2` bumps `claim_epoch` on every
    # re-claim, so a `pushing` row a permanently-down box keeps failing to accept
    # exhausts its budget; without this it would be re-released every sweep and
    # never fail (the eternal-spinner class this reaper exists to kill). Run
    # before the release pass so an exhausted row terminates instead of releasing.
    {claimed_pushing_failed, pushing_rows} =
      from(d in Deployment,
        where:
          d.status == "pushing" and not is_nil(d.claim_worker) and
            d.claimed_at < ^stale_before and d.claim_epoch >= ^max_claims,
        select: {d.id, d.site_id, d.stage, d.git_ref, d.content_rev, d.build_id}
      )
      |> Repo.update_all(
        set: [
          status: "failed",
          failure_reason: @instance_unreachable_reason,
          detail: failure_detail(@instance_unreachable_reason),
          claim_worker: nil,
          claimed_at: nil,
          updated_at: now
        ]
      )

    # (iv) Under budget: release a stale on-box agent claim — status stays
    # "pushing" so the agent's claim path re-matches it (a transient blip still
    # gets retried); only the claim is dropped. The status guard skips any row the
    # over-budget pass (iii) just failed.
    {released, _} =
      from(d in Deployment,
        where:
          d.status == "pushing" and not is_nil(d.claim_worker) and
            d.claimed_at < ^stale_before
      )
      |> Repo.update_all(set: [claim_worker: nil, claimed_at: nil, updated_at: now])

    # (v) THE RELEASED ROW NOBODY EVER CAME BACK FOR (task-bbe3ecbf50c733e3).
    #
    # Pass (iv) directly above is the hole. It clears `claim_worker` and LEAVES
    # the status at `pushing`, and both (iii) and (iv) are gated on
    # `not is_nil(d.claim_worker)` — so the row (iv) just released matches
    # neither of them ever again. The premise (iv) is written on is "the on-box
    # agent will re-claim it", and re-claiming is the ONLY thing that bumps
    # `claim_epoch` (`claim_pending_deployment_for_barkpark/2`), which is the
    # only thing that can ever satisfy (iii). A box that is permanently gone
    # therefore leaves the row `pushing` with a NULL claim_worker forever,
    # invisible to every pass: the eternal spinner this sweep exists to kill,
    # wearing the sweep's own uniform.
    #
    # It is NOT invisible to the database. `deployments_active_site_env_index` is
    # partial on `status IN ('queued','building','pushing') AND environment =
    # 'production'`, so one wedged row refuses every future production deploy for
    # that site; `Sites.AutoDeployWorker.drive/2` then takes the
    # `{:duplicate, _}` arm into `defer_behind_running_build/2`, which mints no
    # row and (with no `deferred` head to count) never leaves its 60s base
    # backoff. Zero deploys, zero failures, a climbing `coalesced_attempts`.
    #
    # THE SAME SHAPE ARRIVES A SECOND WAY, and this pass is deliberately keyed on
    # the shape rather than on "was released by (iv)": the builder's handoff
    # (`Web.Router`'s `put_handoff_claim_worker/2` / `put_handoff_claim_epoch/2`)
    # transitions building → pushing with `claim_worker: null` + `claim_epoch: 0`
    # on purpose, so the agent's claim query matches it. A handed-off row whose
    # box never claims it wedges identically, and a predicate that could only see
    # (iv)'s rows would leave that twin behind.
    #
    # THE BUDGET IS TIME, not attempts — pass (0c)'s reasoning exactly. A row
    # with no claim on it has no epoch to burn, so it is given what a claimed row
    # is given: `max_deploy_claims/0` leases of
    # `deployment_stale_after_seconds/0`, measured from `updated_at` (pass (iv)
    # stamps it on release; the handoff changeset stamps it too, and any progress
    # write on the row pushes it out again). This PRESERVES the retry (iv) exists
    # for: a box that comes back inside the window re-claims, and if it then dies
    # (iv) releases it again with a FRESH `updated_at` — so a box that keeps
    # returning is retried without bound, and (iii)'s epoch budget still
    # terminates a box that returns only to fail. Only unbroken silence ends here.
    #
    # Disjoint from (iv) by construction (`is_nil` vs `not is_nil` on the same
    # column), so the pass order between the two is irrelevant; and a row
    # released in THIS sweep carries `updated_at == now`, far inside the window.
    #
    # @instance_unreachable_reason, not a new one: the fault is the fault (iii)
    # already names — the box never took delivery. Its count is summed into
    # `pushing_failed` for the same reason (0a) and (0b) sum into
    # `no_source_failed`: one fault, one number, and the worker's asserted return
    # shape is unchanged.
    handoff_budget_before =
      DateTime.add(now, -(max_claims * deployment_stale_after_seconds()), :second)

    {abandoned_pushing_failed, abandoned_pushing_rows} =
      from(d in Deployment,
        where:
          d.status == "pushing" and is_nil(d.claim_worker) and
            d.updated_at < ^handoff_budget_before,
        select: {d.id, d.site_id, d.stage, d.git_ref, d.content_rev, d.build_id}
      )
      |> Repo.update_all(
        set: [
          status: "failed",
          failure_reason: @instance_unreachable_reason,
          detail: failure_detail(@instance_unreachable_reason),
          claim_worker: nil,
          claimed_at: nil,
          updated_at: now
        ]
      )

    pushing_failed = claimed_pushing_failed + abandoned_pushing_failed

    # notifications (wave 28 S6): the reaper is the OTHER half of the covering
    # set. These seven terminal passes are bare `Repo.update_all` writes — no
    # changeset, no callback — so they never touch `transition_deployment_fenced/4`, and a
    # route-side-only dispatch would silently miss every reaped deployment. The
    # rows are named via `select:` in the query, NOT the `returning:` option: on
    # this Ecto (3.14.0) / Postgrex (0.22.2) pair `Repo.update_all(q, sets,
    # returning: [:id, :site_id])` returns `{n, nil}` — measured — while a `select`
    # in the query returns the rows for both the plain and the joined shapes.
    #
    # Fired after every pass has committed, so a row is already terminal on the
    # dashboard by the time its alert leaves.
    [
      {container_rows, @no_build_source_reason},
      {static_rows, @no_content_binding_reason},
      {spawn_rows, @spawn_refused_reason},
      {upload_missing_rows, @prebuilt_upload_missing_reason},
      {failed_rows, @stale_builder_reason},
      {pushing_rows, @instance_unreachable_reason},
      {abandoned_pushing_rows, @instance_unreachable_reason}
    ]
    |> Enum.flat_map(fn {rows, reason} ->
      Enum.map(rows || [], fn {id, site_id, stage, git_ref, content_rev, build_id} ->
        {site_id, reason,
         deployment_identity(%{
           id: id,
           stage: stage,
           git_ref: git_ref,
           content_rev: content_rev,
           build_id: build_id
         })}
      end)
    end)
    |> dispatch_reaped_deployment_alerts()

    %{
      failed: failed,
      requeued: requeued,
      released: released,
      pushing_failed: pushing_failed,
      no_source_failed: no_source_failed,
      spawn_failed: spawn_failed,
      upload_missing_failed: upload_missing_failed
    }
  end

  ## Helpers

  # A FAILED DEPLOYMENT'S CAPTION IS A CAUSE (deploy-reliability,
  # task-fb4fb869490b4213 criterion 5). `deployments.detail` is the LATEST-WINS
  # string the site page renders under the status pill: the off-box builder
  # writes a progress caption into it on every beat ("Fetching your source…",
  # "Building your site…", "Handing off to release…") through
  # `set_deployment_detail/2`. Every terminal writer therefore owes it a rewrite
  # — a terminal write that touches only `failure_reason` leaves the row wearing
  # whatever the UI was saying when the build died, and files a failure whose
  # only human-readable text is a caption.
  #
  # The epic measured the consequence on the live control plane: 24 failed rows
  # carrying a progress caption where a cause belongs, and 7 carrying nothing at
  # all. `Sites.Deploy.fail/3` already did this (`detail: short_detail(reason)`);
  # the reaper's four `Repo.update_all` passes and `create_failed_deployment/3`
  # did not, and those are exactly the two writers that produce those rows.
  #
  # THE CLAMP IS THE CAPTION'S, NOT THE COLUMN'S. `detail` was widened to `:text`
  # (20260806110000), so nothing here can raise 22001 — but the column is still
  # the one-line caption under a status pill, and `failure_reason` (`:text`) is
  # where the whole story lives untruncated. 255 mirrors
  # `Sites.Deploy.short_detail/1` deliberately: the terminal paths must not
  # render the same failure at two different lengths. THAT FOLLOW-UP HAS LANDED
  # (task-9e17071084bc5466): both this and `short_detail/1` now delegate to
  # `FailureCopy.caption/1`, which is the single owner of the clamp.
  defp failure_detail(reason), do: FailureCopy.caption(reason)

  # cch-w30-bl — THE ONE POST-COMMIT DISPATCH BOTH FENCED WRITERS CALL.
  #
  # A deployment reaches a TERMINAL status through two different writers:
  # `transition_deployment_fenced/4` (the builder/agent route, and the route the
  # API picks when `make_current` is false) and
  # `transition_deployment_with_site_update/5` (the atomic live-pointer flip that
  # `Sites.Deploy.settle_live/2` drives on every static site build). Wave 28's
  # `deployment_failed` producer sat on the first one only, which was survivable
  # because a failure never flips the live pointer and therefore never rides the
  # second writer. The SUCCESS terminal is the mirror image: it rides the second
  # writer almost exclusively. One helper, both call sites, so a future terminal
  # cannot be added to one path and silently missed on the other.
  #
  # Both arms are EDGE-TRIGGERED on the PRIOR status, and that is not free:
  # `Deployment.legal_transition?/2` is `to == from or to in @transitions[from]`,
  # so a live → live rewrite is ACCEPTED. Without the guard a retried or
  # duplicated terminal report re-alerts every time it lands.
  defp dispatch_deployment_terminal(prior_status, %Deployment{} = updated) do
    maybe_dispatch_deployment_failed(prior_status, updated)
    maybe_dispatch_deployment_succeeded(prior_status, updated)
    :ok
  end

  # cch-w30-bl: fire `:deployment_succeeded` only on the EDGE into `live`.
  #
  # THE TERMINAL IS "live", NOT "succeeded". `Deployment`'s status vocabulary is
  # `queued building pushing live failed cancelled` — the event is named for what
  # a person reads on a toggle, the guard is written against what the column
  # holds, and conflating the two is how this producer stays unwritten.
  defp maybe_dispatch_deployment_succeeded("live", _updated), do: :ok

  defp maybe_dispatch_deployment_succeeded(_prior, %Deployment{status: "live"} = updated),
    do: dispatch_deployment_succeeded(updated)

  defp maybe_dispatch_deployment_succeeded(_prior, _updated), do: :ok

  # Site-keyed for the same reason the failure is: a Deployment only
  # `belongs_to :site`, and `Notifications.dispatch_site_event/3` resolves the
  # team through the site, names the site in the alert, and never raises.
  #
  # THE PAYLOAD IS IDENTITY AND NOTHING ELSE. It deliberately does NOT carry the
  # row's `detail` ("live at <url>"): only `Sites.Deploy.settle_live/2` writes
  # that sentence, so on the agent route (`PUT` with `make_current: true`) the
  # column still holds whatever the PUSHING stage left behind, and shipping it
  # would put a stale in-flight note under a success headline. No duration
  # either — `deployments` has no started_at/finished_at to subtract, the same
  # ruling `deployment_identity/1` already documents for the failure alert.
  #
  # ONE LINE, AND THE LINE IS LOAD-BEARING. `__app.test.mjs`'s census matches its
  # four producer idioms per SOURCE LINE, so a `dispatch_site_event(` wrapped
  # across lines by the formatter is INVISIBLE to it — the guard would report
  # this event as an orphaned console offer while the producer sat right here.
  # Measured, not assumed: the multi-line form reds arm (a) with
  # `['deployment_succeeded']`. The payload is bound first to keep the call
  # inside the formatter's line budget.
  defp dispatch_deployment_succeeded(%Deployment{} = deployment) do
    payload = deployment_identity(deployment)
    Notifications.dispatch_site_event(deployment.site_id, :deployment_succeeded, payload)
  end

  # notifications (wave 28 S6): fire `:deployment_failed` only on the EDGE into
  # `failed`. `Sites.Deploy.record_stage/2` re-drives the fenced writer on every
  # stage report and `status_for_stage/2` carries "failed" forward unchanged, so
  # a failed row is rewritten as `failed` routinely; without this guard one
  # broken deploy would email its owner once per stage report.
  defp maybe_dispatch_deployment_failed("failed", _updated), do: :ok

  defp maybe_dispatch_deployment_failed(_prior, %Deployment{status: "failed"} = updated),
    do: dispatch_deployment_failed(updated)

  defp maybe_dispatch_deployment_failed(_prior, _updated), do: :ok

  # wave 15 S4 (charter D248): the alert says WHICH deployment failed. Until now
  # the payload was exactly `%{detail: failure_reason}` plus the site name added
  # by `dispatch_site_event/3` — a cause with no subject, so three alerts in an
  # hour could not be told apart from three attempts at one push.
  #
  # dr-w11-bl-deployment-failed-alarm-fatigue: AND THE ALERT SAYS ONLY THE
  # FAILURES THAT COST SOMETHING. The edge guard above already collapses one
  # broken deploy's stage reports to one email; it does not ask whether that one
  # email is about anything. `DeploymentFailedPolicy.destroyed_content?/1` is
  # that question and it is asked HERE, at the one funnel both synchronous
  # producers reach — `dispatch_deployment_terminal/2`'s edge and
  # `create_failed_deployment/3`'s born-failed row — so neither can be narrowed
  # without the other. The struct is what carries `environment`, which is why the
  # gate sits on the /1 arity and not on /3.
  # dr-w13-bl-abandonment-splits-off-the-flood (charter D193): AND THE CHAIN THE
  # FLEET GAVE UP ON IS NOT THE SAME EVENT AS THE ONE THAT FAILED. Both terminals
  # come down this one funnel, so the split is a branch here and nowhere else —
  # no second producer, no second dispatch, no reaper.
  #
  # THE ABANDONMENT BRANCH SITS ABOVE THE NARROWING, and the order is the
  # ruling. `destroyed_content?/1` suppresses a failure whenever the site is
  # already serving something, which is TRUE of an abandoned chain almost every
  # time — the site keeps serving the revision before the one nobody could ship.
  # Below the gate, the most severe outcome in the fleet would be the quietest.
  # It is a DIFFERENT question anyway: that predicate asks whether this attempt
  # cost a reader anything, and this one asks whether the fleet stopped trying.
  #
  # The narrowing is otherwise untouched: a routine failure still asks
  # `destroyed_content?/1` and still dispatches `:deployment_failed`, so this
  # split reclassifies none of the ~870-a-day flood.
  #
  # task-2db350610ca0a168: AND THE GATE IS NOW `alarm?/1`, WHICH IS BOTH HALVES.
  # `destroyed_content?/1` alone answers a question about the SITE, so it says
  # the same thing to every attempt while the site is dark — 135 failures in an
  # hour passed it 135 times. `alarm?/1` is that narrowing AND the per-site
  # episode latch, and producers call it rather than either half so the two
  # cannot be picked up separately. The abandonment branch stays ABOVE it and is
  # therefore unlatched, for the reason the paragraph above gives: it is a
  # different event, and the most severe outcome in the fleet must not be the
  # one the volume ruling quiets.
  defp dispatch_deployment_failed(%Deployment{} = deployment) do
    cond do
      AbandonmentPolicy.abandonment?(deployment) ->
        dispatch_deployment_abandoned(deployment)

      DeploymentFailedPolicy.alarm?(deployment) ->
        dispatch_deployment_failed(
          deployment.site_id,
          deployment.failure_reason,
          deployment_identity(deployment)
        )

      true ->
        :ok
    end
  end

  # The abandonment payload is the failure payload PLUS the refusal count, which
  # is what the copy needs to say what was given up on and after how many tries
  # (charter D194: the CHAIN was abandoned — never "your content never reached
  # the web", which the data does not support; site `d8e9c2c7` deferred again 68
  # seconds after its chain died). `refusals/1` answers `nil` on a row that does
  # not carry the column, and both renderers degrade the clause rather than
  # invent a number.
  #
  # ONE LINE for the `dispatch_site_event(` call, deliberately: `__app.test.mjs`'s
  # producer census matches its idioms per SOURCE LINE, so a call the formatter
  # wrapped is INVISIBLE to it and this event would be reported as an orphaned
  # console offer while the producer sat right here.
  defp dispatch_deployment_abandoned(%Deployment{} = deployment) do
    payload =
      deployment.failure_reason
      |> deployment_failed_payload(deployment_identity(deployment))
      |> put_present(:refusals, AbandonmentPolicy.refusals(deployment))

    Notifications.dispatch_site_event(deployment.site_id, :deployment_abandoned, payload)
  end

  # Site-keyed, because a Deployment only `belongs_to :site` and the alert's team
  # lives one hop further out. `Notifications.dispatch_site_event/3` resolves the
  # team through the site and names the site in the alert; it never raises.
  #
  # `identity` is whatever the call site actually HOLDS, and as of
  # dr-w15-bl-reaper-alert-identity-is-id-only that is the SAME identity on every
  # path: the reaper's seven sweep `select:` clauses carry
  # `{id, site_id, stage, git_ref, content_rev, build_id}`, so the reaped alert
  # names the deployment exactly the way a fenced-writer alert does. Nothing is
  # synthesized to fill a gap — every part is still a real column.
  defp dispatch_deployment_failed(site_id, failure_reason, identity) when is_map(identity) do
    Notifications.dispatch_site_event(
      site_id,
      :deployment_failed,
      deployment_failed_payload(failure_reason, identity)
    )
  end

  # ONE payload shape for both producers. The synchronous sites hand this map
  # straight to `dispatch_site_event/3`; the reaper puts it in an Oban arg, where
  # JSON turns its keys into strings — which is why every reader of it
  # (`Notifications.Render.deployment_identity/1`, `EventEmail`'s `name/1` and
  # `detail/1`) reads each key under both an atom and a string. Building it in
  # two places is how the inbox and the queue would start disagreeing about what
  # a failed deployment is called.
  defp deployment_failed_payload(failure_reason, identity) when is_map(identity),
    do: Map.put(identity, :detail, failure_reason || "")

  # The deployment's own identity, and ONLY facts that are columns.
  #
  #   * `deployment_id` — actionable on its own: `GET
  #     /v1/sites/:id/deployments/:dep_id` is a real ability-gated read.
  #   * `stage` — nullable telemetry (PLAN/BUILD/STAGE/HEALTH/SWITCH/RETIRE);
  #     omitted when the row never reported one.
  #   * ONE code identity under its REAL column name — `git_ref` for a
  #     repo-driven build, else `content_rev` for a content-bound static one,
  #     else the `build_id` hash. There is no commit-sha column; a key named
  #     `commit` would be an invention.
  #
  # NO DURATION, deliberately. `deployments` has no started_at/finished_at,
  # `became_live_at` is NULL on every failed row, and `updated_at - inserted_at`
  # is not build time (`Sites.Deploy.record_stage/2` writes RETIRE-skipped
  # console entries onto rows that are already failed — measured median drift
  # 65s, max 2,270s). A fabricated number is worse than an absent one.
  # TWO CALL SITES, ONE FORMATTER (dr-w15-bl-reaper-alert-identity-is-id-only).
  # The struct-bearing producers hand it a `%Deployment{}`; the reaper hands it
  # the plain map its widened `select:` now yields. The struct clause DELEGATES
  # rather than duplicating, so the two paths cannot drift into naming the same
  # deployment two different ways — the same "one story, two envelopes" property
  # `Notifications.Render.deployment_identity/1` exists for, one layer down.
  defp deployment_identity(%Deployment{} = deployment) do
    deployment_identity(%{
      id: deployment.id,
      stage: deployment.stage,
      git_ref: deployment.git_ref,
      content_rev: deployment.content_rev,
      build_id: deployment.build_id
    })
  end

  defp deployment_identity(%{id: id} = row) do
    %{deployment_id: id}
    |> put_present(:stage, row.stage)
    |> put_code_identity(row)
  end

  defp put_code_identity(identity, %{git_ref: ref}) when is_binary(ref) and ref != "",
    do: Map.put(identity, :git_ref, ref)

  defp put_code_identity(identity, %{content_rev: rev})
       when is_binary(rev) and rev != "",
       do: Map.put(identity, :content_rev, rev)

  defp put_code_identity(identity, %{build_id: id}) when is_binary(id) and id != "",
    do: Map.put(identity, :build_id, id)

  defp put_code_identity(identity, _row), do: identity

  defp put_present(identity, _key, value) when value in [nil, ""], do: identity
  defp put_present(identity, key, value), do: Map.put(identity, key, value)

  # THE UNCAPPED FAN-OUT. There used to be a cap here (25 deployments per sweep,
  # the rest logged and written as `suppressed` withhold rows) for exactly one
  # reason: `Notifications.dispatch_event/3`'s email leg is SYNCHRONOUS, so a
  # cluster-wide incident became hundreds of blocking `Mailer.deliver` calls
  # inside one minute-ly cron tick.
  #
  # The send is no longer on this thread. Each reaped deployment becomes one
  # `DeploymentAlertWorker` job and `Oban.insert_all/1` writes the whole sweep's
  # jobs in ONE statement, so the tick's cost is flat in the number of failures
  # and the mail spends the `default` queue's concurrency instead. With the
  # reason for the ceiling gone the ceiling is gone with it — every owning team
  # is alerted, including the 26th.
  #
  # `Withhold` keeps its `:reap_alert_cap` reason and label: rows written under
  # the old policy are still on live delivery logs and must keep rendering.
  #
  # dr-w11-bl-deployment-failed-alarm-fatigue: THE THIRD PRODUCER, NARROWED BY
  # THE SAME PREDICATE. The reaper's rows never pass through
  # `dispatch_deployment_failed/1` — the seven terminal bulk passes are bare
  # `Repo.update_all` writes — so the gate has to be repeated here or the reaped
  # half of the covering set keeps sending. The filter is on the ENQUEUE and not
  # inside `DeploymentAlertWorker`, so a suppressed alert costs no Oban row at
  # all; the worker's own `dispatch_site_event(_, :deployment_failed, _)` is fed
  # by nothing but this list.
  #
  # The reaper's `select:` names identity columns, never `:environment`, so the
  # policy asks the site question unqualified. That is not a gap:
  # `DeployLedger.content_on_web?/1` is production-scoped either way.
  defp dispatch_reaped_deployment_alerts([]), do: :ok

  defp dispatch_reaped_deployment_alerts(alerts) do
    alerts
    |> destroyed_content_alerts()
    |> enqueue_reaped_deployment_alerts()
  rescue
    # An alert must never break the sweep that triggered it — the four bulk
    # passes have already COMMITTED by the time this runs, and a raise here would
    # fail the reaper job so Oban re-drove a sweep that can no longer find those
    # rows (they are terminal now), losing the alerts AND re-running the passes.
    # Loud, named, and counted: an operator can see exactly how many alerts the
    # enqueue lost. This is not routed through `Withhold` because a withhold row
    # is itself a `Repo.insert`, and the branch we are in is the one where
    # writing to this database just failed.
    #
    # dr-w11-bl-deployment-failed-alarm-fatigue MOVED THIS RESCUE UP ONE
    # FUNCTION, and that is the whole reason the narrowing lives in its own
    # helper. `destroyed_content_alerts/1` READS THE DATABASE (one
    # `Repo.exists?` per distinct site). A filter that raised OUTSIDE this
    # rescue would fail the sweep for the same already-committed rows the
    # rescue exists to protect — the narrowing must not be able to do what the
    # enqueue is forbidden to do. The count is the PRE-filter list: the sweep
    # cannot say how many survived a pass that raised.
    error ->
      Logger.error(
        "reap_stale_deployments: failed to enqueue up to #{length(alerts)} deployment_failed " <>
          "alerts: #{Exception.message(error)}"
      )

      :ok
  end

  # dr-w11-bl-deployment-failed-alarm-fatigue: the narrowing, at ONE READ PER
  # DISTINCT SITE. A mass reap is many rows of few sites (27 rows across 2 teams
  # in the covering test), and asking the ledger once per ROW would put an
  # N-query fan-out on the reaper tick for an answer that cannot differ between
  # two rows of the same site. The verdict map is built first, then applied — the
  # single predicate is still `DeploymentFailedPolicy.destroyed_content?/1`, so
  # the reaper and the two synchronous producers cannot drift apart.
  #
  # task-2db350610ca0a168: AND THE LATCH IS APPLIED HERE TOO, still at one read
  # per distinct site. The narrowing's verdict cannot differ between two rows of
  # one site; the LATCH deliberately can, and must — a mass reap that terminates
  # 27 rows of one dark site is precisely the shape the volume ruling exists to
  # bound, and it must collapse to ONE alert rather than to 27 or to 0.
  #
  # WHY THE EARLIEST ID AND NOT "HAS A SIBLING". The four bulk passes have
  # already committed when this runs, so all 27 rows are in the table and all 27
  # can see each other; "does another failed row exist" is true for every one of
  # them and would silence the site completely. Naming the single earliest row
  # is the same verdict whether the rows arrived one at a time or together.
  #
  # A reaped row whose id is not the episode notice is dropped BEFORE the Oban
  # insert, so a latched alert costs no job row, exactly as a narrowed one does.
  defp destroyed_content_alerts(alerts) do
    verdicts =
      alerts
      |> Enum.map(fn {site_id, _reason, _identity} -> site_id end)
      |> Enum.uniq()
      |> Map.new(
        &{&1,
         {DeploymentFailedPolicy.destroyed_content?(%{site_id: &1}),
          DeploymentFailedPolicy.episode_notice_id(&1)}}
      )

    Enum.filter(alerts, fn {site_id, _reason, identity} ->
      {destroyed?, notice_id} = Map.fetch!(verdicts, site_id)
      destroyed? and episode_notice?(notice_id, Map.get(identity, :deployment_id))
    end)
  end

  # UNKEYABLE IS NOT QUIET (charter D3), the same ruling
  # `DeploymentFailedPolicy.first_notice_of_episode?/1` makes on the synchronous
  # paths: a site the ledger names no failed row for, or an identity carrying no
  # deployment id, is alerted rather than silently dropped.
  defp episode_notice?(nil, _deployment_id), do: true
  defp episode_notice?(_notice_id, nil), do: true
  defp episode_notice?(notice_id, deployment_id), do: notice_id == deployment_id

  # The narrowing can empty a non-empty sweep, and an empty sweep must not reach
  # `Oban.insert_all/1` — the same reason the head clause above exists.
  defp enqueue_reaped_deployment_alerts([]), do: :ok

  defp enqueue_reaped_deployment_alerts(alerts) do
    alerts
    |> Enum.map(fn {site_id, reason, identity} ->
      DeploymentAlertWorker.new(%{
        site_id: site_id,
        payload: deployment_failed_payload(reason, identity)
      })
    end)
    |> Oban.insert_all()

    :ok
  end

  # Guard a :binary_id PK lookup: a non-UUID id (a malformed path param) makes
  # Repo.get raise Ecto.Query.CastError → an HTTP 500. Returning nil here for a
  # non-castable id routes it to the {:error, :not_found} branch (→ 404), which is
  # what the API documents for an absent/invalid job id. A valid UUID passes
  # through unchanged. Delegates to the shared BarkparkCloud.Repo.uuid_or_nil/1.
  defp uuid_or_nil(id), do: Repo.uuid_or_nil(id)

  defp generate_token, do: :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

  defp team_id(%Team{id: id}), do: id
  defp team_id(id) when is_binary(id), do: id

  defp barkpark_id(%Barkpark{id: id}), do: id
  defp barkpark_id(id) when is_binary(id), do: id

  defp site_id(%Site{id: id}), do: id
  defp site_id(id) when is_binary(id), do: id

  # Stamp the resolved team_id into attrs (string- or atom-keyed), so callers
  # pass the Team positionally and never have to thread :team_id themselves.
  defp put_team_id(attrs, team) when is_map(attrs) do
    tid = team_id(team)

    if Map.has_key?(attrs, "team_id") or
         (not Map.has_key?(attrs, :team_id) and string_keyed?(attrs)) do
      Map.put(attrs, "team_id", tid)
    else
      Map.put(attrs, :team_id, tid)
    end
  end

  defp string_keyed?(attrs) do
    Enum.any?(attrs, fn {k, _} -> is_binary(k) end)
  end
end
