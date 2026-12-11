defmodule BarkparkWeb.Plugs.RequirePlatformOperator do
  @moduledoc """
  The INSTANCE-OPERATOR tier: a config-backed allowlist in front of the eight
  instance-global route groups that `RequireAdmin` alone cannot narrow.

  ## The ruling this implements (quoted verbatim)

  > "A: api/ grows ONE config-backed operator allowlist plug mirroring cloud's
  > PLATFORM_ADMIN_EMAILS shape: env BARKPARK_OPERATOR_EMAILS (comma list;
  > matched against the bearer's owner email — PAT owner_user_id→email, app
  > token label \\"app:<email>\\") plus BARKPARK_OPERATOR_TOKEN_IDS (explicit
  > ids). UNSET → legacy behaviour (admin bit suffices) AND a startup warning
  > naming the seven routes; SET → allowlist only, fail closed. Same plug
  > guards all seven instance-global routes; workspace-scoped admin routes
  > untouched."

  — orchestrator, under the owner's delegated authority; owner informed
  2026-09-01, refined 2026-09-02. Filed as `task-c7e2b87f1bbca815`.

  ## Why this exists

  `Auth.has_permission?(token, "admin")` is spelled as one bit and used as two.
  `BarkparkWeb.RequireAdminRouteCensusTest` classifies 70 routes gated only by
  that bit; the `:instance_global` rows are instance-wide BY CONSTRUCTION (no
  tenant row to confine them to), which means a bearer that administers exactly
  ONE workspace could read the instance's run-secrets in cleartext, rewrite the
  one instance-wide plugin-settings record, and roll the whole release forward
  or back. This plug is the CHECK side of the fix: `admin` stays necessary,
  and on a configured instance it stops being sufficient.

  ## The eight instance-global route groups this guards

    1. `POST|GET /v1/admin/self-update`, `POST /v1/admin/rollback`,
       `POST|GET /v1/admin/site-deploy` — operator primitives (RULING row 1).
    2. `GET /v1/plugins` — the installed-plugin roster (RULING row 2).
    3. `GET|PUT|DELETE /v1/plugins/settings/:plugin_name` — the one
       instance-wide settings record, where connector credentials live
       (RULING row 3).
    4. `GET /v1/secrets`, `GET /v1/secrets/:name`,
       `GET /v1/secrets/:name/audit`, `PUT /v1/secrets/:name`,
       `DELETE /v1/secrets/:name` — the GLOBAL tier of the two-tier secret
       store (RULING row 4).
    5. `POST /v1/status/incidents`, `POST /v1/status/incidents/:id/resolve` —
       the instance status page (RULING row 5).
    6. `POST /api/playground` — the provisioning primitive (RULING row 6).
    7. `POST /api/workspaces/:workspace_slug/import` — bundle restore, whose
       target comes from the manifest (RULING row 7).
    8. `GET /v1/instance/site-deploy`, `GET /v1/instance/metrics` — the
       instance's deploy-door census and its Prometheus exposition; no tenant
       selector, but other tenants' site slugs and workspace ids ride the
       payload (RULING row 1, moved behind `require_admin` by #14793). A
       Prometheus scraper's token id goes on `BARKPARK_OPERATOR_TOKEN_IDS`.

  Workspace-scoped admin routes (`DELETE /api/workspaces/:slug`,
  `GET /api/workspaces/:slug/export`, `PUT /api/workspaces/:slug/media/blob/*`,
  the `/w/:ws/p/:proj/v1/secrets` twin on `:scoped_admin`, …) are DELIBERATELY
  untouched: they already re-bind through `Tenancy.Auth.workspace_admin?/2`, and
  putting an instance allowlist in front of them would lock every tenant admin
  out of their own workspace.

  ## Pipeline position

  Runs AFTER `RequireToken` and `RequireAdmin` (router.ex,
  `pipe_through([:api, :require_admin, :require_platform_operator])`), so the
  admin bit is still NECESSARY and this is an additional, narrower gate — never
  a replacement. An anonymous caller therefore still gets `RequireToken`'s 401,
  never this plug's 403.

  ## Resolution of the bearer's identity

  The allowlist matches on ONE key, `BARKPARK_OPERATOR_TOKEN_IDS`: the token's
  own row id (`api_tokens.id`). AMENDED 2026-12-10 (#36489): the email arm
  (`BARKPARK_OPERATOR_EMAILS`, matched against the token owner's email) is
  removed, so no email ever makes a bearer an operator. The ruling's app-token
  `label` arm was retired earlier (task-60ed926e61d3d048).

  ## UNSET vs ARMED

    * UNSET — `:operator_token_ids` is empty AND `:operator_emails` (the old
      email list, now only a legacy marker) is empty → this plug is a
      PASS-THROUGH: legacy behaviour, the `admin` bit alone still suffices.
      `warn_if_unset/0` (called once from `Barkpark.Application.start/2`) logs a
      startup warning naming the eight groups, so a multi-tenant instance cannot
      run in this shape unknowingly.
    * ARMED (`armed?/0`) — `:operator_token_ids` is non-empty, OR the legacy
      `:operator_emails` is non-empty → this plug is ALLOWLIST-ONLY: a bearer
      whose token id is not listed gets `403 forbidden` with
      `required: "platform_operator"` (the same vocabulary cloud's
      `BarkparkCloudWeb.Auth.require_platform_operator/2` emits), regardless of
      its `admin` bit. The email list's CONTENTS are never read; it only keeps an
      instance that listed emails and no ids armed, so it fails closed with no
      operator instead of falling back to the UNSET shape.
      `warn_if_legacy_emails/0` logs a boot warning when it is set.

  `BARKPARK_OPERATOR_FAIL_CLOSED=1` (`:operator_fail_closed`) turns the UNSET
  shape into a refusal for every caller, for an instance that must never fall
  back to the admin bit. Off by default, so an existing install is unchanged.
  """

  import Plug.Conn

  require Logger

  alias Barkpark.Auth.OperatorTokenIds
  alias BarkparkWeb.Plugs.AdmitInstanceHealth

  @emails_env "BARKPARK_OPERATOR_EMAILS"
  @ids_env "BARKPARK_OPERATOR_TOKEN_IDS"

  def init(opts), do: opts

  def call(conn, _opts) do
    cond do
      # The box's own agent, on GET /v1/instance/site-deploy only (gh-36474):
      # its health token is minted on the box by root and reads nothing else,
      # so the allowlist, which narrows ADMIN bearers, has nothing to narrow.
      AdmitInstanceHealth.admitted?(conn) -> conn
      not armed?() -> if fail_closed?(), do: deny(conn), else: conn
      operator?(conn.assigns[:api_token]) -> conn
      true -> deny(conn)
    end
  end

  @doc """
  The plug's admission rule as a predicate, for doors that are not plugged
  routes (the Studio LiveView reveal of instance-wide plugin credentials): true
  when the allowlist is UNSET (single-tenant — the plug lets every admin through
  too), else only for an api token whose id the allowlist names. Non-token
  principals (a Studio `%User{}`) have no token id, so they are refused once the
  allowlist is armed, whatever their email.
  """
  @spec permits?(term()) :: boolean()
  def permits?(principal) do
    if armed?(),
      do: operator_principal?(principal),
      else: not fail_closed?()
  end

  @doc """
  True only for a principal the allowlist NAMES. Unlike `permits?/1`, an unset
  allowlist names nobody, so this is false for every caller then.
  """
  @spec listed?(term()) :: boolean()
  def listed?(principal) do
    armed?() and permits?(principal)
  end

  @doc """
  True when the tier is ARMED (see the moduledoc): any token id is listed, or
  the legacy `:operator_emails` marker is non-empty. Armed means allowlist-only
  and fail closed; an armed instance with no token id admits nobody.
  """
  @spec armed?() :: boolean()
  def armed? do
    OperatorTokenIds.env_ids() != [] or legacy_emails_set?()
  end

  defp operator_principal?(%Barkpark.Auth.ApiToken{} = token), do: operator?(token)
  defp operator_principal?(_principal), do: false

  @doc """
  The configured operator allowlist, read from Application env at RUNTIME (so a
  release can be reconfigured without a recompile, and so a test can arm it with
  `Application.put_env/3`). Token ids are trimmed, downcased and blank-rejected.
  An empty list does NOT by itself mean UNSET; ask `armed?/0`.

  #36511: the list also holds the ids an admin token rotation or recovery moved
  a slot to, and leaves out the revoked ids they moved it from
  (`Barkpark.Auth.OperatorTokenIds`). A row counts only while the env id its
  chain started from is still in the env list, so `armed?/0` still reads the
  env alone.
  """
  @spec allowlist() :: %{token_ids: [String.t()]}
  def allowlist do
    %{token_ids: OperatorTokenIds.token_ids()}
  end

  @doc """
  Boot-time warning when the operator allowlist is UNSET.

  Called once from `Barkpark.Application.start/2`, alongside
  `Barkpark.Mailer.warn_if_undeliverable/0` — the same mechanism, not a second
  one. WARNS rather than refusing to boot: a single-tenant self-hosted instance
  is a legitimate configuration (its only admin IS the operator), so this states
  the condition instead of breaking every existing deployment.
  """
  @spec warn_if_unset() :: :ok
  def warn_if_unset do
    if not armed?() and not fail_closed?() do
      Logger.warning("""
      [Operator] The instance-operator allowlist is UNSET (#{@ids_env} is empty), so the `admin` permission alone still opens these eight INSTANCE-GLOBAL
      route groups to ANY admin-permissioned token, including one whose only membership is an
      admin seat in a single workspace:
        1. POST|GET /v1/admin/self-update, POST /v1/admin/rollback, POST|GET /v1/admin/site-deploy
        2. GET /v1/plugins
        3. GET|PUT|DELETE /v1/plugins/settings/:plugin_name
        4. GET /v1/secrets, GET /v1/secrets/:name, GET /v1/secrets/:name/audit,
           PUT /v1/secrets/:name, DELETE /v1/secrets/:name
        5. POST /v1/status/incidents, POST /v1/status/incidents/:id/resolve
        6. POST /api/playground
        7. POST /api/workspaces/:workspace_slug/import
        8. GET /v1/instance/site-deploy, GET /v1/instance/metrics
      On a SINGLE-TENANT instance that is fine — the only admin is the operator. On a
      MULTI-TENANT one it hands your first customer-admin the instance: run-secrets in
      cleartext, the instance-wide plugin credentials record, and the release itself.
      Set #{@ids_env} (comma-separated api_token ids) to arm the allowlist; once it is
      non-empty the eight groups are allowlist-only and fail closed.
      """)
    end

    :ok
  end

  @doc """
  Boot-time warning when the retired `#{@emails_env}` is still set. Called once
  from `Barkpark.Application.start/2`. The value is ignored: it keeps the tier
  armed (see `armed?/0`) but admits nobody.
  """
  @spec warn_if_legacy_emails() :: :ok
  def warn_if_legacy_emails do
    if legacy_emails_set?(),
      do: Logger.warning("#{@emails_env} is no longer used; set #{@ids_env}")

    :ok
  end

  # ── internals ──────────────────────────────────────────────────────────

  defp fail_closed?, do: Application.get_env(:barkpark, :operator_fail_closed, false) == true

  defp normalize(value) do
    value
    |> List.wrap()
    |> Enum.map(&to_string/1)
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
  end

  defp legacy_emails_set?,
    do: normalize(Application.get_env(:barkpark, :operator_emails, [])) != []

  defp operator?(nil), do: false
  defp operator?(token), do: OperatorTokenIds.listed?(Map.get(token, :id))

  defp deny(conn) do
    env = Barkpark.Content.Errors.to_envelope({:error, :forbidden}, conn)

    body =
      env
      |> Map.delete(:status)
      # Same `code` ("forbidden") and status as RequireAdmin's 403 — the machine
      # key does not fork. `required` is the additive discriminator, spelled with
      # cloud's own vocabulary so one grep for `platform_operator` finds both
      # halves of the tier.
      |> Map.put(:required, "platform_operator")
      # The code-keyed default hint tells the caller to use a workspace member
      # token, which cannot pass this gate. Say what can: the caller's own token
      # id on BARKPARK_OPERATOR_TOKEN_IDS. The id is not a secret, and naming it
      # here means an operator never needs SQL to find it.
      |> Map.put(:message, "platform operator access required")
      |> Map.put(:hint, grant_hint(conn.assigns[:api_token]))

    conn
    |> put_status(env.status)
    |> Phoenix.Controller.json(%{error: body})
    |> halt()
  end

  @doc false
  # The 403's `hint`: how to grant platform operator access to this caller.
  @spec grant_hint(term()) :: String.t()
  def grant_hint(token) do
    who =
      case token && Map.get(token, :id) do
        id when is_binary(id) ->
          "add this token's id #{id} to #{@ids_env}"

        _ ->
          "add the token's id to #{@ids_env}"
      end

    "This route needs platform operator access. To grant it, #{who}, " <>
      "then restart the server. " <>
      Barkpark.SetupDocs.see(:operator_access)
  end
end
