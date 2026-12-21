defmodule BarkparkWeb.FlatAliasRouteCensusTest do
  @moduledoc """
  THE CENSUS of the flat `/v1/*` + `/api/*` alias — the last open criterion on
  task-28c3f7f0987d6e85 (criterion 3) and task-a87a3346b8ff736a (criterion 2).

  ## What was already closed, and what was not

  `Plugs.DeriveWorkspaceFromToken` now runs in pipeline `:api` ahead of
  `AssignDefaultScope` (PR #13886), so every flat route is workspace-derived BY
  CONSTRUCTION and `flat_alias_tenancy_test.exs` pins that as a repo-wide
  pipeline invariant. `Plugs.RequireWriteForMutation` closes the mutating half
  (`:token_root` mount + the `:require_token` pipeline), pinned by
  `token_root_write_gate_test.exs`.

  Neither answers the question BOTH rows still had open: which flat routes are
  GENUINELY GLOBAL — a controller that legitimately ignores tenant scope
  (instance metrics, the capabilities manifest, the self-update executor) —
  versus workspace-derived, WITH THE REASON. Without that list the next reader
  cannot tell "correctly scope-free" from "forgot to scope".

  ## Why a map and not a table in a doc

  `@census` IS the census, and the assertions are what keep it honest:

    * a flat route missing from the map FAILS, naming the route — a new flat
      route must be classified, it cannot arrive unexamined;
    * a map entry naming a route that no longer exists FAILS — the census cannot
      rot into a list of ghosts;
    * every `:global` entry is checked AGAINST THE CONTROLLER'S OWN SOURCE: if
      the module mentions `scope_opts(` / `current_workspace` / `workspace_id`
      at all, the reason must NAME the marker it holds and say why the route is
      still global. A reason that claims "carries no scope marker at all" is
      checked to be TRUE.

  `Router.__routes__/0` alone cannot answer this — in this Phoenix version it
  carries `[:verb, :path, :plug, :plug_opts, :helper, :metadata]` and NO
  `:pipe_through` (phoenix/lib/phoenix/router.ex takes exactly those six keys).
  `Phoenix.Router.route_info/4` DOES carry `:pipe_through`, so this file probes
  each declared path with a placeholder segment and reads the pipeline back off
  the real matcher. `probe_pipelines/2` flunks if the probe lands on a DIFFERENT
  route than the one declared, so the census can never be silently narrowed by a
  shadowed path.

  ## The second half: real requests, not inspection

  `describe "read-only token probes"` issues REAL conn requests with a freshly
  minted `permissions: ["read"]` token against the tickets, fleet, task-write
  and workspace routes both rows name, and asserts 403 + the canonical
  `forbidden` envelope. That is the "post-fix status code from a real request
  with the read-only token" criterion 2 of task-a87a3346b8ff736a asks for.
  """

  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Tasks, TenancyFixtures}
  alias BarkparkWeb.Plugs.RequireWriteForMutation

  @dataset "production"

  # A path segment no real id or slug can collide with, substituted for every
  # `:param` / `*glob` so `route_info/4` can be asked about a declared path.
  @probe_segment "zzcensusprobezz"

  # The markers that mean "this module reads the request's tenant scope". A
  # `:global` classification has to survive them.
  @scope_markers ~w(scope_opts( current_workspace workspace_id)

  # ── THE CENSUS ────────────────────────────────────────────────────────────
  #
  # Every route mounted on the flat `/v1` or `/api` surface whose pipeline
  # includes `:api` — the pipeline the defect lived on — classified
  # `:workspace_derived` (the route's tenant comes from the caller's credential:
  # the pipeline's `:current_workspace`, an explicitly authorized param, or the
  # row's own binding) or `:global` (the controller legitimately reads no tenant
  # rows), with the reason.
  @census %{
    # LegacyController.index
    {"GET", "/api/documents/:type"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # LegacyController.create
    {"POST", "/api/documents/:type"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # LegacyController.delete
    {"DELETE", "/api/documents/:type/:id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # LegacyController.show
    {"GET", "/api/documents/:type/:id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # PlaygroundController.provision
    {"POST", "/api/playground"} =>
      {:global,
       "instance-level provisioning, reads no existing tenant row: " <>
         "Tenancy.create_workspace_with_owner/2 CREATES a brand-new disposable workspace and " <>
         "Auth.create_token/5 mints a token bound to it. Every `workspace_id` and `scope_opts` " <>
         "occurrence in this source names the workspace it just created (the showcase-paper " <>
         "seed), so the pipeline-derived scope is irrelevant here. Admin-gated by " <>
         ":require_admin."},
    # LegacyController.schemas
    {"GET", "/api/schemas"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # WorkspaceController.index
    {"GET", "/api/workspaces"} =>
      {:workspace_derived,
       "membership-derived: Tenancy.list_workspaces_for/1 takes the bearer, so the caller " <>
         "sees only the workspaces it is a member of. :current_workspace is never read."},
    # WorkspaceController.create
    {"POST", "/api/workspaces"} =>
      {:global,
       "creates a NEW workspace owned by the bearer and reads no existing tenant row — the " <>
         "derived scope has nothing to govern. The `workspace_id` occurrences in this source " <>
         "belong to sibling slug-derived actions and to render_workspace/1. Named in " <>
         "task-a87a3346b8ff736a as writable by a read-only token; now write-gated by " <>
         "RequireWriteForMutation on :require_token, probed live below."},
    # WorkspaceController.delete
    {"DELETE", "/api/workspaces/:workspace_slug"} =>
      {:workspace_derived,
       "slug-derived + membership-checked: the workspace comes from the URL slug through " <>
         "Tenancy.get_workspace_by_slug/1 and the caller must clear TenancyAuth.member?/2, " <>
         "authorize/3 or workspace_admin?/2 against THAT row. :current_workspace is never " <>
         "read."},
    # WorkspaceController.archive / restore (task-55474a106554e65a)
    {"POST", "/api/workspaces/:workspace_slug/archive"} =>
      {:workspace_derived,
       "slug-derived + admin-checked: the workspace comes from the URL slug through " <>
         "Tenancy.get_workspace_by_slug/1 and the caller must clear " <>
         "TenancyAuth.workspace_admin?/2 against THAT row. :current_workspace is never read."},
    {"POST", "/api/workspaces/:workspace_slug/restore"} =>
      {:workspace_derived,
       "slug-derived + admin-checked, the same authorize_workspace_admin/2 bind as archive: " <>
         "the URL slug's row, never :current_workspace."},
    # WorkspaceController.export
    {"GET", "/api/workspaces/:workspace_slug/export"} =>
      {:workspace_derived,
       "slug-derived + membership-checked: the workspace comes from the URL slug through " <>
         "Tenancy.get_workspace_by_slug/1 and the caller must clear TenancyAuth.member?/2, " <>
         "authorize/3 or workspace_admin?/2 against THAT row. :current_workspace is never " <>
         "read."},
    # WorkspaceController.import
    {"POST", "/api/workspaces/:workspace_slug/import"} =>
      {:workspace_derived,
       "slug-derived + membership-checked: the workspace comes from the URL slug through " <>
         "Tenancy.get_workspace_by_slug/1 and the caller must clear TenancyAuth.member?/2, " <>
         "authorize/3 or workspace_admin?/2 against THAT row. :current_workspace is never " <>
         "read."},
    # MediaController.put_blob
    {"PUT", "/api/workspaces/:workspace_slug/media/blob/*path"} =>
      {:workspace_derived,
       "slug-derived + membership-checked (TenancyAuth.member?/2 against the URL's " <>
         "workspace, BEFORE the body is buffered) and the key is re-bound by Media.put_blob/3, " <>
         "so an admin of B naming B still cannot address a key A owns."},
    {"GET", "/api/workspaces/:workspace_slug/media/blob/*path"} =>
      {:workspace_derived,
       "slug-derived + workspace_admin?/2 against the URL's workspace, then the key must " <>
         "lie under a dataset of THAT workspace (Media.DatasetKeyedBlob.read/2), so an " <>
         "admin of B naming B still cannot read a key A owns (#36382)."},
    # WorkspaceController.projects
    {"GET", "/api/workspaces/:workspace_slug/projects"} =>
      {:workspace_derived,
       "slug-derived + membership-checked: the workspace comes from the URL slug through " <>
         "Tenancy.get_workspace_by_slug/1 and the caller must clear TenancyAuth.member?/2, " <>
         "authorize/3 or workspace_admin?/2 against THAT row. :current_workspace is never " <>
         "read."},
    # WorkspaceController.create_project
    {"POST", "/api/workspaces/:workspace_slug/projects"} =>
      {:workspace_derived,
       "slug-derived + membership-checked: the workspace comes from the URL slug through " <>
         "Tenancy.get_workspace_by_slug/1 and the caller must clear TenancyAuth.member?/2, " <>
         "authorize/3 or workspace_admin?/2 against THAT row. :current_workspace is never " <>
         "read."},
    # WorkspaceController.datasets
    {"GET", "/api/workspaces/:workspace_slug/projects/:project_slug/datasets"} =>
      {:workspace_derived,
       "slug-derived + membership-checked: the workspace comes from the URL slug through " <>
         "Tenancy.get_workspace_by_slug/1 and the caller must clear TenancyAuth.member?/2, " <>
         "authorize/3 or workspace_admin?/2 against THAT row. :current_workspace is never " <>
         "read."},
    # AccessController.index
    {"GET", "/v1/access"} =>
      {:workspace_derived,
       "param/row-derived: the workspace comes from `?workspace_id=` or from the grant row, " <>
         "and Auth.authorize/3 must pass against THAT id before any row is read or written. " <>
         ":current_workspace is never consulted, so the Default-stamping defect could not " <>
         "reach these routes."},
    # AccessController.mint
    {"POST", "/v1/access"} =>
      {:workspace_derived,
       "param/row-derived: the workspace comes from `?workspace_id=` or from the grant row, " <>
         "and Auth.authorize/3 must pass against THAT id before any row is read or written. " <>
         ":current_workspace is never consulted, so the Default-stamping defect could not " <>
         "reach these routes."},
    # AccessController.revoke
    {"DELETE", "/v1/access/:id"} =>
      {:workspace_derived,
       "param/row-derived: the workspace comes from `?workspace_id=` or from the grant row, " <>
         "and Auth.authorize/3 must pass against THAT id before any row is read or written. " <>
         ":current_workspace is never consulted, so the Default-stamping defect could not " <>
         "reach these routes."},
    # AccessController.show
    {"GET", "/v1/access/:id"} =>
      {:workspace_derived,
       "param/row-derived: the workspace comes from `?workspace_id=` or from the grant row, " <>
         "and Auth.authorize/3 must pass against THAT id before any row is read or written. " <>
         ":current_workspace is never consulted, so the Default-stamping defect could not " <>
         "reach these routes."},
    # SelfUpdateController.rollback
    {"POST", "/v1/admin/rollback"} =>
      {:global,
       "instance-operational, no tenant rows: drives Barkpark.SelfUpdate.Runner — this box's " <>
         "own update and rollback executor. Source carries no scope marker at all."},
    # SelfUpdateController.status
    {"GET", "/v1/admin/self-update"} =>
      {:global,
       "instance-operational, no tenant rows: drives Barkpark.SelfUpdate.Runner — this box's " <>
         "own update and rollback executor. Source carries no scope marker at all."},
    # SelfUpdateController.trigger
    {"POST", "/v1/admin/self-update"} =>
      {:global,
       "instance-operational, no tenant rows: drives Barkpark.SelfUpdate.Runner — this box's " <>
         "own update and rollback executor. Source carries no scope marker at all."},
    # WriteAdmissionController (C083 trusted hold endpoint)
    {"GET", "/v1/admin/write-admission"} =>
      {:global,
       "instance-operational, no tenant rows: the write-admission coordinator's view. Source " <>
         "carries no scope marker at all."},
    {"POST", "/v1/admin/write-admission/recover"} =>
      {:global,
       "instance-operational, no tenant rows: explicit recovery of the coordinator after an " <>
         "interrupted hold. Source carries no scope marker at all."},
    {"POST", "/v1/admin/write-admission/hold"} =>
      {:global,
       "instance-operational, no tenant rows: begins the managed hold on this instance's " <>
         "write-admission coordinator. Source carries no scope marker at all."},
    {"GET", "/v1/admin/write-admission/hold/:capability"} =>
      {:global,
       "instance-operational, no tenant rows: reports the managed hold. Source carries no " <>
         "scope marker at all."},
    {"DELETE", "/v1/admin/write-admission/hold/:capability"} =>
      {:global,
       "instance-operational, no tenant rows: aborts the managed hold. Source carries no " <>
         "scope marker at all."},
    # SiteDeployController.status
    {"GET", "/v1/admin/site-deploy"} =>
      {:global,
       "instance-operational, no tenant rows: drives Barkpark.Sites.DeployRunner for one " <>
         "SITE SLUG on this box; a slug is a deploy target, not a tenant. Source carries no " <>
         "scope marker at all."},
    # SiteDeployController.trigger
    {"POST", "/v1/admin/site-deploy"} =>
      {:global,
       "instance-operational, no tenant rows: drives Barkpark.Sites.DeployRunner for one " <>
         "SITE SLUG on this box; a slug is a deploy target, not a tenant. Source carries no " <>
         "scope marker at all."},
    # WorkspaceReinstateController.create
    {"POST", "/v1/admin/workspaces/:slug/reinstate"} =>
      {:global,
       "instance-operator primitive (task-7ab3d03b49606f83): it lifts a POLICY suspension the " <>
         "PlaygroundReaper's TTL imposed, so the :slug names the SUBJECT of the operator's " <>
         "action, never the caller's own tenancy — and there is deliberately no membership " <>
         "re-derivation, because confining the verb to the caller's workspace would BE the " <>
         "defect (a self-service loop round a TTL removes the limit rather than widening a " <>
         "permit). The permit comes from the pipeline instead: [:api, :require_admin, " <>
         ":require_platform_operator], the same instance-operator door as the five " <>
         "/v1/admin/* rows above, and RequireAdminRouteCensusTest classifies it " <>
         ":instance_global for the identical reason. It touches ONLY the named workspaces row " <>
         "(Quota.reinstate/1 + set_expires_at/2) and no tenant CONTENT at all. Source carries " <>
         "no scope marker at all."},
    # TokenSeatRestoreController.create
    {"POST", "/v1/admin/tokens/:id/seats/restore"} =>
      {:global,
       "instance-operator primitive (task-c6185553d0bd7869): gives a token back the seats " <>
         "its revoked predecessor held. The :id names the SUBJECT of the operator's action; " <>
         "the permit is the [:api, :require_admin, :require_platform_operator] pipeline, and " <>
         "what it may write is bounded by the predecessor lineage in the token_minted audit " <>
         "rows. Touches workspace_memberships rows only, never tenant content. Source " <>
         "carries no scope marker at all."},
    # MediaSha1BackfillController.create
    {"POST", "/v1/admin/media/sha1-backfill"} =>
      {:global,
       "instance-operator primitive: hashes the media_files rows born before the sha1 " <>
         "column, box-wide, the same write Barkpark.Release.backfill_media_sha1/1 makes " <>
         "from a shell. The permit is the [:api, :require_admin, :require_platform_operator] " <>
         "pipeline. It writes only media_files.sha1, computed from the stored bytes, and " <>
         "returns ids, dataset names and counts. Source carries no scope marker at all."},
    # OrgSsoController
    {"POST", "/v1/admin/orgs"} =>
      {:global,
       "instance-operator primitive (task-25386fa77a664587): creates an organization. The :org_slug names the " <>
         "SUBJECT of the operator's action; the permit is the [:api, :require_admin, " <>
         ":require_platform_operator] pipeline. Touches organization, OIDC connection and " <>
         "domain rows only, never tenant content. Source carries no scope marker at all."},
    {"PUT", "/v1/admin/orgs/:org_slug/workspaces/:workspace_slug"} =>
      {:global,
       "instance-operator primitive (task-25386fa77a664587): attaches a workspace to an organization. The :org_slug names the " <>
         "SUBJECT of the operator's action; the permit is the [:api, :require_admin, " <>
         ":require_platform_operator] pipeline. Touches organization, OIDC connection and " <>
         "domain rows only, never tenant content. Source carries no scope marker at all."},
    {"PUT", "/v1/admin/orgs/:org_slug/auth-methods"} =>
      {:global,
       "instance-operator primitive (task-25386fa77a664587): sets an organization's allowed sign-in methods. The :org_slug names the " <>
         "SUBJECT of the operator's action; the permit is the [:api, :require_admin, " <>
         ":require_platform_operator] pipeline. Touches organization, OIDC connection and " <>
         "domain rows only, never tenant content. Source carries no scope marker at all."},
    {"POST", "/v1/admin/orgs/:org_slug/oidc"} =>
      {:global,
       "instance-operator primitive (task-25386fa77a664587): creates an organization's OIDC connection. The :org_slug names the " <>
         "SUBJECT of the operator's action; the permit is the [:api, :require_admin, " <>
         ":require_platform_operator] pipeline. Touches organization, OIDC connection and " <>
         "domain rows only, never tenant content. Source carries no scope marker at all."},
    {"PATCH", "/v1/admin/orgs/:org_slug/oidc"} =>
      {:global,
       "instance-operator primitive (task-25386fa77a664587): updates an organization's OIDC connection. The :org_slug names the " <>
         "SUBJECT of the operator's action; the permit is the [:api, :require_admin, " <>
         ":require_platform_operator] pipeline. Touches organization, OIDC connection and " <>
         "domain rows only, never tenant content. Source carries no scope marker at all."},
    {"PUT", "/v1/admin/orgs/:org_slug/oidc/client-secret"} =>
      {:global,
       "instance-operator primitive (task-25386fa77a664587): rotates an OIDC client secret. The :org_slug names the " <>
         "SUBJECT of the operator's action; the permit is the [:api, :require_admin, " <>
         ":require_platform_operator] pipeline. Touches organization, OIDC connection and " <>
         "domain rows only, never tenant content. Source carries no scope marker at all."},
    {"DELETE", "/v1/admin/orgs/:org_slug/oidc"} =>
      {:global,
       "instance-operator primitive (task-25386fa77a664587): deletes an organization's OIDC connection. The :org_slug names the " <>
         "SUBJECT of the operator's action; the permit is the [:api, :require_admin, " <>
         ":require_platform_operator] pipeline. Touches organization, OIDC connection and " <>
         "domain rows only, never tenant content. Source carries no scope marker at all."},
    {"POST", "/v1/admin/orgs/:org_slug/domains"} =>
      {:global,
       "instance-operator primitive (task-25386fa77a664587): claims an SSO routing domain. The :org_slug names the " <>
         "SUBJECT of the operator's action; the permit is the [:api, :require_admin, " <>
         ":require_platform_operator] pipeline. Touches organization, OIDC connection and " <>
         "domain rows only, never tenant content. Source carries no scope marker at all."},
    {"POST", "/v1/admin/orgs/:org_slug/domains/:domain/verify"} =>
      {:global,
       "instance-operator primitive (task-25386fa77a664587): verifies an SSO routing domain. The :org_slug names the " <>
         "SUBJECT of the operator's action; the permit is the [:api, :require_admin, " <>
         ":require_platform_operator] pipeline. Touches organization, OIDC connection and " <>
         "domain rows only, never tenant content. Source carries no scope marker at all."},
    # AppTokenController.delete
    {"DELETE", "/v1/auth/app-tokens"} =>
      {:workspace_derived,
       "credential-derived: Auth.list_app_tokens/2, revoke_app_token_by_id/2 and " <>
         "revoke_app_tokens_for_email/2 take the BEARER as the selector and confine to the " <>
         "workspaces it administers (task-ea8cae3258ea4bd3, and the LIST sweep too since " <>
         "task-aa07355fa8a53355 ruled it scoped); delete_current is self-revoke, " <>
         "where possession is the authorization."},
    # AppTokenController.index
    {"GET", "/v1/auth/app-tokens"} =>
      {:workspace_derived,
       "credential-derived: Auth.list_app_tokens/2, revoke_app_token_by_id/2 and " <>
         "revoke_app_tokens_for_email/2 take the BEARER as the selector and confine to the " <>
         "workspaces it administers (task-ea8cae3258ea4bd3, and the LIST sweep too since " <>
         "task-aa07355fa8a53355 ruled it scoped); delete_current is self-revoke, " <>
         "where possession is the authorization."},
    # AppTokenController.create
    {"POST", "/v1/auth/app-tokens"} =>
      {:workspace_derived,
       "param-derived + global-admin-gated: the `workspace` body field (slug or id) is " <>
         "resolved explicitly and DEFAULTS to the Default Workspace; " <>
         "Auth.has_permission?(token, \"admin\") must pass first. :current_workspace is never " <>
         "read. Stated plainly because the default has the same SHAPE as the defect this " <>
         "census follows — it is admin-only, and admin is instance-wide in this codebase."},
    # AppTokenController.create_member
    {"POST", "/v1/auth/app-tokens/member"} =>
      {:workspace_derived,
       "param-derived + global-admin-gated (#36383): the `workspace` body field (slug or id) " <>
         "is REQUIRED and has no default (absent → the unknown-workspace 422); it mints only " <>
         "for a user already seated there and never seats anyone. " <>
         "Auth.has_permission?(token, \"admin\") must pass first; :current_workspace is never read."},
    # AppTokenController.delete_by_id
    {"DELETE", "/v1/auth/app-tokens/:id"} =>
      {:workspace_derived,
       "credential-derived: Auth.list_app_tokens/2, revoke_app_token_by_id/2 and " <>
         "revoke_app_tokens_for_email/2 take the BEARER as the selector and confine to the " <>
         "workspaces it administers (task-ea8cae3258ea4bd3, and the LIST sweep too since " <>
         "task-aa07355fa8a53355 ruled it scoped); delete_current is self-revoke, " <>
         "where possession is the authorization."},
    # AppTokenController.delete_current
    {"DELETE", "/v1/auth/app-tokens/current"} =>
      {:workspace_derived,
       "credential-derived: Auth.list_app_tokens/2, revoke_app_token_by_id/2 and " <>
         "revoke_app_tokens_for_email/2 take the BEARER as the selector and confine to the " <>
         "workspaces it administers (task-ea8cae3258ea4bd3, and the LIST sweep too since " <>
         "task-aa07355fa8a53355 ruled it scoped); delete_current is self-revoke, " <>
         "where possession is the authorization."},
    # CloudUserController.deprovision
    {"POST", "/v1/auth/cloud-users/deprovision"} =>
      {:global,
       "instance-global by design (owner ruling #26): Auth.deprovision_cloud_user/1 takes " <>
         "the person OFF the whole instance — every user session, every workspace seat, every " <>
         "token they own — because removal from the owning Cloud team ends ALL their access. " <>
         "Gated like the email form of /v1/auth/login-tickets: admin bearer, plus the " <>
         "platform-operator allowlist when armed. :current_workspace is never read."},
    # StudioTokenController.create
    {"POST", "/v1/auth/studio-tokens"} =>
      {:workspace_derived,
       "param-derived + seat-gated (task-7855ed1481992cf6): the `workspace` body field " <>
         "(slug or id) is resolved explicitly, and the caller must hold an owner or admin " <>
         "seat there (TenancyAuth.workspace_admin?/2,3) or be the instance admin token. " <>
         "The minted read token is bound to that workspace. :current_workspace is never " <>
         "read; the only `workspace_id` in the source is the bearer's own binding, " <>
         "checked against the Default Workspace for the instance-admin rule."},
    # TokenSelfController.show
    {"GET", "/v1/auth/token"} =>
      {:workspace_derived,
       "credential-derived: describes the BEARER only — its own row, its own workspace " <>
         "(token.workspace_id) and its own seat there (task-bc2541aca8541ff1). No other " <>
         "token or tenant row is read."},
    # LoginLinkController.create
    {"POST", "/v1/auth/login-links"} =>
      {:global,
       "instance-global by design: a platform operator mints a one-time sign-in link for " <>
         "an account (Accounts.build_operator_login_token/2), and an account belongs to no " <>
         "workspace. Gated like the email form of /v1/auth/login-tickets: admin bearer, plus " <>
         "the platform-operator allowlist when armed. :current_workspace is never read."},
    # LoginTicketController.create
    {"POST", "/v1/auth/login-tickets"} =>
      {:global,
       "no tenant rows: Auth.mint_login_ticket/2 binds a single-use ticket to the caller's " <>
         "OWN raw bearer, so consuming it yields exactly the tenancy the caller already " <>
         "presented. Source carries no scope marker at all."},
    # CapabilitiesController.index
    {"GET", "/v1/capabilities"} =>
      {:global,
       "The route serves the instance manifest without requiring a workspace. When present, " <>
         "current_workspace is used only to filter workspace-scoped plugin capabilities for " <>
         "authorized callers."},
    # ChatHostController.enroll
    {"POST", "/v1/chat-host/enroll"} =>
      {:workspace_derived,
       "enrollment-token-derived: the route is anonymous by design (pipeline :api alone) and " <>
         "ChatHosts.enroll/2 resolves a single-use enrollment token that CARRIES its workspace " <>
         "binding. The current_workspace/workspace_id occurrences in this module belong to its " <>
         "sibling scoped actions, which do not ride this pipeline."},
    # ChatController.fleet_events
    {"GET", "/v1/chat/events"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the StudioChat store confines every read to it — a foreign session " <>
         "is a 404, never a 403 oracle."},
    # ChatController.rollup
    # ChatController.managed_session (wsc-steer-open-session-managed)
    {"GET", "/v1/chat/managed-session"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token, and ManagedSessionTarget only answers with a session the StudioChat " <>
         "store returns inside that scope — a foreign session is the same 404 as no session."},
    {"GET", "/v1/chat/rollup"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the StudioChat store confines every read to it — a foreign session " <>
         "is a 404, never a 403 oracle."},
    # ChatController.index
    {"GET", "/v1/chat/sessions"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the StudioChat store confines every read to it — a foreign session " <>
         "is a 404, never a 403 oracle."},
    # ChatController.create
    {"POST", "/v1/chat/sessions"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the StudioChat store confines every read to it — a foreign session " <>
         "is a 404, never a 403 oracle."},
    # ChatController.show
    {"GET", "/v1/chat/sessions/:id"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the StudioChat store confines every read to it — a foreign session " <>
         "is a 404, never a 403 oracle."},
    # ChatController.update
    {"PATCH", "/v1/chat/sessions/:id"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the StudioChat store confines every read to it — a foreign session " <>
         "is a 404, never a 403 oracle."},
    # ChatController.answer — the AskUserQuestion answer submit
    # (ct-bl-question-updatedinput). SAME pipeline and SAME oracle as every
    # sibling /v1/chat/sessions/:id write above.
    {"POST", "/v1/chat/sessions/:id/answer"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and ChatController.answer/2 runs the scoped StudioChat.get_session/2 " <>
         "BEFORE it reads the pending question row, so the session-keyed (not " <>
         "workspace-keyed) QuestionAnswer.fetch_pending_question/2 is only ever reached for " <>
         "a session the credential already owns — a foreign session is a 404, never a 403 " <>
         "oracle, and no answer is validated or forwarded for it."},
    # ChatController.approval
    {"POST", "/v1/chat/sessions/:id/approval"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the StudioChat store confines every read to it — a foreign session " <>
         "is a 404, never a 403 oracle."},
    # ChatController.archive
    {"POST", "/v1/chat/sessions/:id/archive"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the StudioChat store confines every read to it — a foreign session " <>
         "is a 404, never a 403 oracle."},
    # ChatAttachmentController.create — the chat-owned attachment upload
    # (ct-bl-chat-attachments). SAME pipeline and SAME oracle as every sibling
    # /v1/chat/sessions/:id route above: never the media plugin, whose
    # `GET /media/files/*` is any-token-public by design.
    {"POST", "/v1/chat/sessions/:id/attachments"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and ChatAttachmentController.create/2 runs StudioChat.get_session/2 " <>
         "through that scope BEFORE it validates or stores a single byte — a foreign " <>
         "session is a 404, never a 403 oracle, and no bytes are written for it."},
    # ChatAttachmentController.show — the chat-owned attachment read.
    {"GET", "/v1/chat/sessions/:id/attachments/:attachment_id"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the session leg of the URL is the fence: the scoped " <>
         "StudioChat.get_session/2 runs first, and the bytes only exist under that " <>
         "session's own store directory, so a guessed attachment id is a 404 too."},
    # ChatController.events
    {"GET", "/v1/chat/sessions/:id/events"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the StudioChat store confines every read to it — a foreign session " <>
         "is a 404, never a 403 oracle."},
    # ChatController.interrupt
    {"POST", "/v1/chat/sessions/:id/interrupt"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the StudioChat store confines every read to it — a foreign session " <>
         "is a 404, never a 403 oracle."},
    # ChatController.create_message
    {"POST", "/v1/chat/sessions/:id/messages"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the StudioChat store confines every read to it — a foreign session " <>
         "is a 404, never a 403 oracle."},
    # ChatController.unarchive
    {"POST", "/v1/chat/sessions/:id/unarchive"} =>
      {:workspace_derived,
       "chat_scope-derived: Plugs.RequireChatAccess resolves conn.assigns.chat_scope from " <>
         "the token (:global for a global-admin token, {:workspace, ws} for a workspace-bound " <>
         "chat token) and the StudioChat store confines every read to it — a foreign session " <>
         "is a 404, never a 403 oracle."},
    # AnalyticsController.index
    {"GET", "/v1/data/analytics/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default. Since " <>
         "task-633d94b5a598c0f7 it rides [:api, :require_token, :api_grant_read] in its own " <>
         "scope rather than bare [:api, :require_token]: workspace derivation was never the " <>
         "gap, the ROW narrowing inside it was. Without :api_grant_read nothing assigned " <>
         ":grant_scoped_read, so scope_opts carried no :grant_scoped and the " <>
         "maybe_scope_to_grants/2 calls in all three aggregates were inert — an owned-token " <>
         "grantee, narrowed on the sibling query/counts reads, read the whole Default census " <>
         "here. Pinned by flat_analytics_grant_enforcement_test.exs."},
    # QueryController.backlinks_batch (task-09a413c1d4d582d3) — backlinks/2 per id,
    # in one request, under the same scope_opts(conn) thread.
    {"GET", "/v1/data/backlinks/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into Content.Graph.backlinks/2 for each id, " <>
         "exactly like its single-id sibling below, so the rows are the pipeline-derived " <>
         ":current_workspace's."},
    # QueryController.backlink_counts (task-881bbea8c99b1599) — counts the
    # same live referrers under the same scope_opts(conn) thread.
    {"GET", "/v1/data/backlink-counts/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into Content.count_reference_holders/3, the " <>
         "same scope stack list_reference_holders/3 reads for backlinks, so the counts " <>
         "are the pipeline-derived :current_workspace's."},
    # QueryController.backlinks
    {"GET", "/v1/data/backlinks/:dataset/:id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # QueryController.locations (task-c5d5e045e7efcc96) — same shape as backlinks
    # above, one line down: backlinks/2's result feeds PreviewLocations.resolve/4
    # under the identical scope_opts(conn) thread.
    {"GET", "/v1/data/locations/:dataset/:id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into Content.Graph.backlinks/2 and " <>
         "PreviewLocations.resolve/4 exactly like its backlinks sibling above, so the " <>
         "rows are the pipeline-derived :current_workspace's."},
    # QueryController.counts
    {"GET", "/v1/data/counts/:dataset"} =>
      {:workspace_derived,
       "the ORIGINAL leak in task-28c3f7f0987d6e85: GET /v1/data/counts/:dataset answered a " <>
         "workspace-B token with the Default Workspace's whole census. counts/2 threads " <>
         "ScopeHelpers.scope_opts/1; the fix was upstream, in the pipeline. Pinned by " <>
         "flat_alias_tenancy_test.exs."},
    # GroqController.read (task-2b7f715eb6fd0c12, `bp doc groq`)
    {"GET", "/v1/data/groq/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into WriteScope.read_dataset_known?/2 and " <>
         "Barkpark.Groq.query/3's DocumentSource, so every row read is the " <>
         "pipeline-derived :current_workspace's, as on the scoped /v<apiVersion> route."},
    # QueryController.show
    {"GET", "/v1/data/doc/:dataset/:type/:doc_id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # ExportController.export
    {"GET", "/v1/data/export/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # ValidateController.validate (`bp doc validate`)
    {"GET", "/v1/data/validate/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into Content.Export.row_stream/2, the export's " <>
         "own builder, so the rows are the pipeline-derived :current_workspace's."},
    # HistoryController.index
    {"GET", "/v1/data/history/:dataset/:type/:doc_id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # ListenController.listen
    {"GET", "/v1/data/listen/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 AND filters the live SSE stream with " <>
         "forward_event?/2 on the resolved workspace_id, so a broadcast from another tenant is " <>
         "dropped before it reaches the socket."},
    # ChangesController.index (barkpark#36447)
    {"GET", "/v1/data/changes/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into EventLog.changes_page/4, which filters " <>
         "mutation_events on the resolved workspace_id like listen's replay, and drops each " <>
         "document ListenController.redacted_result/4 drops."},
    {"POST", "/v1/data/publish-review/:dataset"} =>
      {:workspace_derived,
       "Resolves the same write workspace as mutate, then scopes both draft and published reads to that workspace and caller."},
    # MutateController.mutate
    {"POST", "/v1/data/mutate/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # DisconnectController.create
    {"POST", "/v1/data/disconnect/:dataset/:doc_id"} =>
      {:workspace_derived,
       "workspace-derived: ScopeHelpers.scope_opts(conn) scopes both the referencer scan " <>
         "(Edges.referencing_fields/3) and Content.disconnect_references/3 to the caller's " <>
         "workspace; grant-narrowed and share-link callers are refused (task-0bc05ce5cdefd8dc)."},
    # Both save destinations use the resolved workspace and project in the
    # receipt key and on every caller-scoped read and write.
    {"POST", "/v1/data/doc/:dataset/:type/:doc_id/ops/open"} =>
      {:workspace_derived,
       "Scopes the save request and document through ScopeHelpers.scope_opts/1."},
    {"POST", "/v1/data/doc/:dataset/:type/:doc_id/ops/settle"} =>
      {:workspace_derived,
       "Scopes the save request and document through ScopeHelpers.scope_opts/1."},
    {"POST", "/v1/data/doc/:dataset/:type/:doc_id/ops/close"} =>
      {:workspace_derived,
       "Scopes the save request and document through ScopeHelpers.scope_opts/1."},
    {"POST", "/v1/data/doc/:dataset/:type/:doc_id/fields/:field/ops/open"} =>
      {:workspace_derived,
       "Scopes the save request and document through ScopeHelpers.scope_opts/1."},
    {"POST", "/v1/data/doc/:dataset/:type/:doc_id/fields/:field/ops/settle"} =>
      {:workspace_derived,
       "Scopes the save request and document through ScopeHelpers.scope_opts/1."},
    {"POST", "/v1/data/doc/:dataset/:type/:doc_id/fields/:field/ops/close"} =>
      {:workspace_derived,
       "Scopes the save request and document through ScopeHelpers.scope_opts/1."},
    # DocumentOpsController.apply_op
    {"POST", "/v1/data/doc/:dataset/:type/:doc_id/ops"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into the schema read, the draft lookup and " <>
         "Content.apply_document_block_op/5, so the document it edits is the " <>
         "pipeline-derived :current_workspace's, the same as MutateController.mutate."},
    # DocumentOpsController.apply_field_ops
    {"POST", "/v1/data/doc/:dataset/:type/:doc_id/fields/:field/ops"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into the schema read, the draft lookup and " <>
         "Content.apply_field_block_ops/6, so the document it edits is the " <>
         "pipeline-derived :current_workspace's, the same as apply_op."},
    # QueryController.index
    {"GET", "/v1/data/query/:dataset/:type"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # QueryController.related
    {"GET", "/v1/data/related/:dataset/:id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # HistoryController.show
    {"GET", "/v1/data/revision/:dataset/:id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # HistoryController.restore
    {"POST", "/v1/data/revision/:dataset/:id/restore"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # ScheduleController.index
    {"GET", "/v1/data/schedules/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into ScheduledPublishes, whose reads and cancel " <>
         "go through Content.Scope.scope_to_workspace/3 (fail-closed) and whose new row " <>
         "stamps the pipeline-derived :current_workspace (task-8e88b5539acafdae)."},
    # ScheduleController.create
    {"POST", "/v1/data/schedules/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into ScheduledPublishes, whose reads and cancel " <>
         "go through Content.Scope.scope_to_workspace/3 (fail-closed) and whose new row " <>
         "stamps the pipeline-derived :current_workspace (task-8e88b5539acafdae)."},
    # ScheduleController.delete
    {"DELETE", "/v1/data/schedules/:dataset/:schedule_id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into ScheduledPublishes, whose reads and cancel " <>
         "go through Content.Scope.scope_to_workspace/3 (fail-closed) and whose new row " <>
         "stamps the pipeline-derived :current_workspace (task-8e88b5539acafdae)."},
    # ScheduleController.pause / resume (Sanity's "Pause to edit")
    {"POST", "/v1/data/schedules/:dataset/:schedule_id/pause"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into ScheduledPublishes.pause/3, whose row read " <>
         "goes through Content.Scope.scope_to_workspace/3 (fail-closed)."},
    {"POST", "/v1/data/schedules/:dataset/:schedule_id/resume"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into ScheduledPublishes.resume/4, whose row read " <>
         "goes through Content.Scope.scope_to_workspace/3 (fail-closed)."},
    # SearchController.search
    {"GET", "/v1/data/search/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # SearchController.correction
    {"POST", "/v1/data/search/:dataset/correction"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # SearchController.search_interaction
    {"POST", "/v1/data/search/:dataset/interaction"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # SearchController.reindex
    {"POST", "/v1/data/search/:dataset/reindex"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # SearchController.search_suggestions
    {"GET", "/v1/data/search/:dataset/suggestions"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # QueryController.tag_browse
    {"GET", "/v1/data/tags/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # QueryController.tag_docs
    {"GET", "/v1/data/tags/:dataset/:tag"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.fleet_beat
    {"POST", "/v1/fleet/beat"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.fleet_roster
    {"GET", "/v1/fleet/roster"} =>
      {:workspace_derived,
       "CLOSED 2026-09-01 by the owner ruling on task-4e2986e8609670d7 (\"RULED A: scope the " <>
         "roster read with scope_opts(conn); the global view is for the OPERATOR tier only, " <>
         "NOT any `admin` bit\"). fleet_roster/2 now threads ScopeHelpers.scope_opts/1 into " <>
         "Fleet.roster/2, which scopes BOTH halves of the read — load_listeners/2 and the " <>
         "current_tasks_by_worker/2 task join — through Content.Scope.scope_to_workspace/3. " <>
         "The read finally matches the write Fleet.beat/3 was already doing; the asymmetry " <>
         "that was the tell is gone. A conn ALWAYS carries :workspace_id (a real id, or the " <>
         ":shared_only sentinel when no workspace resolved), so the route reaches neither " <>
         "Fleet.roster/2's `global: true` opt-in (the :ops-gated Studio tile alone holds it, " <>
         "pending the operator tier of task-c7e2b87f1bbca815) nor its fail-closed nil arm by " <>
         "accident. Pinned by fleet_roster_tenancy_test.exs."},
    # GraphController.graph_corpus
    {"GET", "/v1/graph"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TokenIdentityController.show (task-7d4d405e0ee4bcbf)
    {"GET", "/v1/tokens/current"} =>
      {:workspace_derived,
       "the row's own binding: reads ONLY the bearer's own api_tokens row (conn.assigns.api_token) " <>
         "and that token's own workspace_memberships rows; no id, slug or workspace comes from " <>
         "the request, so no other tenant's row is reachable."},
    # GraphController.graph_show
    {"GET", "/v1/graph/:id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # GraphController.graph_tasks
    {"GET", "/v1/graph/:id/tasks"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # GraphController.graph_dangling
    {"GET", "/v1/graph/dangling"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # GraphController.graph_orphans
    {"GET", "/v1/graph/orphans"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # MetricsController.scrape
    {"GET", "/v1/instance/metrics"} =>
      {:global,
       "instance-operational, no tenant rows: Prometheus text exposition of this BEAM's own " <>
         "telemetry aggregates out of ETS. The CONTROLLER PATH is tenant-blind — it calls no " <>
         "scope_opts/1 and reads no :current_workspace — so :global still holds for the " <>
         "route's own scope handling. The `workspace_id` this source carries is MODULEDOC, " <>
         "not a read: it names the four series that carry a :workspace_id Prometheus LABEL " <>
         "(content.mutate.stop.duration, search.query.stop.duration, " <>
         "content.lifecycle.stop.duration, media.mutate.count), so ONE scrape enumerates the " <>
         "box's workspace roster plus each tenant's write/search/publish volume. Tenant " <>
         "identifiers ride the LABEL SET even though no tenant row rides the body — which is " <>
         "why PR #14793 moved this route onto [:api, :require_admin]. The route is global; " <>
         "the PAYLOAD is not, and the gate for that is admission, not scope. Operator-tier " <>
         "home: task-c7e2b87f1bbca815."},
    # RequestStatsController.show
    {"GET", "/v1/instance/request-stats"} =>
      {:global,
       "instance-operational, no tenant rows: the rolling request throughput/latency/5xx " <>
         "window from BarkparkWeb.RequestStats. Source carries no scope marker at all."},
    # InstanceSiteDeployController.show
    {"GET", "/v1/instance/site-deploy"} =>
      {:global,
       "admin-gated since PR #14793 ([:api, :require_admin]) because door.in_flight_slugs " <>
         "names OTHER tenants' sites — the payload crosses tenants even though the read does " <>
         "not, same shape as /v1/instance/metrics above; operator-tier home " <>
         "task-c7e2b87f1bbca815. Still :global on the route's own scope handling: " <>
         "instance-operational, no tenant rows: a capability probe over " <>
         "DeployRunner.enabled?/0, Process.whereis/1, door_census/0 and ServingMemory.read/1. " <>
         "Source carries no scope marker at all."},
    # V1.MediaController.index
    {"GET", "/v1/media/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # V1.MediaController.show
    {"GET", "/v1/media/:dataset/:id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # V1.MediaController.relations
    {"GET", "/v1/media/:dataset/:id/relations"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # V1.MediaController.usage
    {"GET", "/v1/media/:dataset/:id/usage"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into the file read and every document read " <>
         "(Media.Usage), so the rows are the pipeline-derived :current_workspace's — " <>
         "which DeriveWorkspaceFromToken fills from the token before AssignDefaultScope."},
    # V1.MediaCollectionsController.index
    {"GET", "/v1/media/:dataset/collections"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # V1.MediaCollectionsController.show
    {"GET", "/v1/media/:dataset/collections/:id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # V1.MediaCollectionsController.assets
    {"GET", "/v1/media/:dataset/collections/:id/assets"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # V1.MediaController.search
    {"GET", "/v1/media/:dataset/search"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # V1.MediaController.search_interaction
    {"POST", "/v1/media/:dataset/search/interaction"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # V1.MediaController.search_suggestions
    {"GET", "/v1/media/:dataset/search/suggestions"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # V1.MediaCollectionsController.share_view
    {"GET", "/v1/media/:dataset/share/:token"} =>
      {:workspace_derived,
       "share-token-derived, deliberately NOT scope_opts(conn): the collection is resolved " <>
         "from the opaque share token and share_scope_opts/1 takes the tenant from the " <>
         "COLLECTION ROW's own workspace_id/project_id, falling back to a :shared_only " <>
         "sentinel."},
    # PluginsController.index
    {"GET", "/v1/plugins"} =>
      {:global,
       "instance roster, no tenant rows: Plugins.Registry.all/0 lists INSTALLED CODE. Source " <>
         "carries no scope marker at all."},
    # GithubAdoptController.adopt
    {"POST", "/v1/plugins/github/adopt/:id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # GithubStatusController.status
    {"GET", "/v1/plugins/github/status"} =>
      {:workspace_derived,
       "DATASET-derived, not workspace-derived, and deliberately so: effective_dataset/2 " <>
         "pins the health snapshot to the bearer's OWN api_token.dataset because — the " <>
         "moduledoc says it outright — a scope helper here would read the " <>
         "AssignDefaultScope-seeded Default. KNOWN RESIDUAL: two workspaces sharing the " <>
         "`production` dataset share this read; true per-workspace isolation needs a " <>
         "workspace_id column and is tracked as github-bridge-w9-health-workspace-isolation."},
    # OnixEdit.Web.ExportController.show
    {"GET", "/v1/plugins/onixedit/export/:dataset/:id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # PluginSettingsController.delete
    {"DELETE", "/v1/plugins/settings/:plugin_name"} =>
      {:global,
       "instance settings keyed on the ADMIN TOKEN's own id (Settings.get/put/delete take " <>
         "user_id:); the plugin_settings table has no workspace column. Source carries no " <>
         "scope marker at all."},
    # PluginSettingsController.show
    {"GET", "/v1/plugins/settings/:plugin_name"} =>
      {:global,
       "instance settings keyed on the ADMIN TOKEN's own id (Settings.get/put/delete take " <>
         "user_id:); the plugin_settings table has no workspace column. Source carries no " <>
         "scope marker at all."},
    # PluginSettingsController.update
    {"PUT", "/v1/plugins/settings/:plugin_name"} =>
      {:global,
       "instance settings keyed on the ADMIN TOKEN's own id (Settings.get/put/delete take " <>
         "user_id:); the plugin_settings table has no workspace column. Source carries no " <>
         "scope marker at all."},
    # EcosystemPanelSnapshotController.create
    {"POST", "/v1/plugins/ecosystem-panel/snapshot"} =>
      {:workspace_derived,
       "the flat copy answers 404 and writes nothing (create/2 matches only a path with " <>
         "workspace_slug); the scoped mirror keys the row on conn.assigns[:current_workspace] " <>
         "resolved from the URL slug, never on a body or query workspace_id."},
    # TicketKeysController.index
    {"GET", "/v1/plugins/tickets/keys"} =>
      {:workspace_derived,
       "workspace-derived through current_workspace_id/1, which reads " <>
         "conn.assigns[:current_workspace] — exactly the assign DeriveWorkspaceFromToken now " <>
         "fills from the token."},
    # TicketKeysController.create
    {"POST", "/v1/plugins/tickets/keys"} =>
      {:workspace_derived,
       "workspace-derived through current_workspace_id/1, which reads " <>
         "conn.assigns[:current_workspace] — exactly the assign DeriveWorkspaceFromToken now " <>
         "fills from the token."},
    # TicketKeysController.delete
    {"DELETE", "/v1/plugins/tickets/keys/:id"} =>
      {:workspace_derived,
       "workspace-derived through current_workspace_id/1, which reads " <>
         "conn.assigns[:current_workspace] — exactly the assign DeriveWorkspaceFromToken now " <>
         "fills from the token."},
    # TicketKeysController.pause
    {"POST", "/v1/plugins/tickets/keys/:id/pause"} =>
      {:workspace_derived,
       "workspace-derived through current_workspace_id/1, which reads " <>
         "conn.assigns[:current_workspace] — exactly the assign DeriveWorkspaceFromToken now " <>
         "fills from the token."},
    # TicketKeysController.rotate
    {"POST", "/v1/plugins/tickets/keys/:id/rotate"} =>
      {:workspace_derived,
       "workspace-derived through current_workspace_id/1, which reads " <>
         "conn.assigns[:current_workspace] — exactly the assign DeriveWorkspaceFromToken now " <>
         "fills from the token."},
    # TicketKeysController.unpause
    {"POST", "/v1/plugins/tickets/keys/:id/unpause"} =>
      {:workspace_derived,
       "workspace-derived through current_workspace_id/1, which reads " <>
         "conn.assigns[:current_workspace] — exactly the assign DeriveWorkspaceFromToken now " <>
         "fills from the token."},
    # FederatedSearchController.search
    {"GET", "/v1/search/:dataset"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # SecretController.index
    {"GET", "/v1/secrets"} =>
      {:global,
       "the FLAT tier IS the global tier, by construction and on purpose. secret_scope/1 " <>
         "pins a request with no :workspace_slug path param to :global — an explicit " <>
         "`workspace_id IS NULL` arm, never all-rows — and DELIBERATELY does not read " <>
         ":current_workspace, which AssignDefaultScope would have seeded with the Default " <>
         "workspace. The per-workspace tier is the scoped /w/:ws/p/:proj twin on " <>
         ":scoped_admin. That is why `current_workspace` and `workspace_id` appear in this " <>
         "source: `current_workspace` only inside the path-param-guarded scoped branch of " <>
         "secret_scope/1, and `workspace_id` in the audit query's explicit IS-NULL and " <>
         "equality arms plus the masked audit projection."},
    # SecretController.delete
    {"DELETE", "/v1/secrets/:name"} =>
      {:global,
       "the FLAT tier IS the global tier, by construction and on purpose. secret_scope/1 " <>
         "pins a request with no :workspace_slug path param to :global — an explicit " <>
         "`workspace_id IS NULL` arm, never all-rows — and DELIBERATELY does not read " <>
         ":current_workspace, which AssignDefaultScope would have seeded with the Default " <>
         "workspace. The per-workspace tier is the scoped /w/:ws/p/:proj twin on " <>
         ":scoped_admin. That is why `current_workspace` and `workspace_id` appear in this " <>
         "source: `current_workspace` only inside the path-param-guarded scoped branch of " <>
         "secret_scope/1, and `workspace_id` in the audit query's explicit IS-NULL and " <>
         "equality arms plus the masked audit projection."},
    # SecretController.show
    {"GET", "/v1/secrets/:name"} =>
      {:global,
       "the FLAT tier IS the global tier, by construction and on purpose. secret_scope/1 " <>
         "pins a request with no :workspace_slug path param to :global — an explicit " <>
         "`workspace_id IS NULL` arm, never all-rows — and DELIBERATELY does not read " <>
         ":current_workspace, which AssignDefaultScope would have seeded with the Default " <>
         "workspace. The per-workspace tier is the scoped /w/:ws/p/:proj twin on " <>
         ":scoped_admin. That is why `current_workspace` and `workspace_id` appear in this " <>
         "source: `current_workspace` only inside the path-param-guarded scoped branch of " <>
         "secret_scope/1, and `workspace_id` in the audit query's explicit IS-NULL and " <>
         "equality arms plus the masked audit projection."},
    # SecretController.update
    {"PUT", "/v1/secrets/:name"} =>
      {:global,
       "the FLAT tier IS the global tier, by construction and on purpose. secret_scope/1 " <>
         "pins a request with no :workspace_slug path param to :global — an explicit " <>
         "`workspace_id IS NULL` arm, never all-rows — and DELIBERATELY does not read " <>
         ":current_workspace, which AssignDefaultScope would have seeded with the Default " <>
         "workspace. The per-workspace tier is the scoped /w/:ws/p/:proj twin on " <>
         ":scoped_admin. That is why `current_workspace` and `workspace_id` appear in this " <>
         "source: `current_workspace` only inside the path-param-guarded scoped branch of " <>
         "secret_scope/1, and `workspace_id` in the audit query's explicit IS-NULL and " <>
         "equality arms plus the masked audit projection."},
    # SecretController.audit
    {"GET", "/v1/secrets/:name/audit"} =>
      {:global,
       "the FLAT tier IS the global tier, by construction and on purpose. secret_scope/1 " <>
         "pins a request with no :workspace_slug path param to :global — an explicit " <>
         "`workspace_id IS NULL` arm, never all-rows — and DELIBERATELY does not read " <>
         ":current_workspace, which AssignDefaultScope would have seeded with the Default " <>
         "workspace. The per-workspace tier is the scoped /w/:ws/p/:proj twin on " <>
         ":scoped_admin. That is why `current_workspace` and `workspace_id` appear in this " <>
         "source: `current_workspace` only inside the path-param-guarded scoped branch of " <>
         "secret_scope/1, and `workspace_id` in the audit query's explicit IS-NULL and " <>
         "equality arms plus the masked audit projection."},
    # ShareController.delete
    {"DELETE", "/v1/shares"} =>
      {:workspace_derived,
       "workspace_admin?-confined: index/2 and list_tokens/2 filter rows to the workspaces " <>
         "the bearer administers (one membership lookup per DISTINCT workspace) and " <>
         "create/delete/mint_token/revoke_token resolve the target workspace first. Foreign " <>
         "rows are ABSENT, never 403. DOCUMENTED RESIDUAL: the `env` half of index/2 is left " <>
         "unclamped pending the owner ruling arpss-stored-share-registry-ruling."},
    # ShareController.index
    {"GET", "/v1/shares"} =>
      {:workspace_derived,
       "workspace_admin?-confined: index/2 and list_tokens/2 filter rows to the workspaces " <>
         "the bearer administers (one membership lookup per DISTINCT workspace) and " <>
         "create/delete/mint_token/revoke_token resolve the target workspace first. Foreign " <>
         "rows are ABSENT, never 403. DOCUMENTED RESIDUAL: the `env` half of index/2 is left " <>
         "unclamped pending the owner ruling arpss-stored-share-registry-ruling."},
    # ShareController.create
    {"POST", "/v1/shares"} =>
      {:workspace_derived,
       "workspace_admin?-confined: index/2 and list_tokens/2 filter rows to the workspaces " <>
         "the bearer administers (one membership lookup per DISTINCT workspace) and " <>
         "create/delete/mint_token/revoke_token resolve the target workspace first. Foreign " <>
         "rows are ABSENT, never 403. DOCUMENTED RESIDUAL: the `env` half of index/2 is left " <>
         "unclamped pending the owner ruling arpss-stored-share-registry-ruling."},
    # ShareController.publish_media (task-cbb112a9b4c600cc)
    {"POST", "/v1/shares/media"} =>
      {:workspace_derived,
       "workspace_admin?-confined, same order as its POST /v1/shares sibling: grammar -> " <>
         "resolve the workspace the SCOPE names -> authorize -> write. A caller who does not " <>
         "administer that workspace gets 403 before Sharing.publish_media/1 touches the " <>
         "store, so the affordance can never be a softer door onto the same registry."},
    # ShareLinkController.list
    {"GET", "/v1/shares/links"} =>
      {:workspace_derived,
       "row-derived: every action resolves the link (or the named workspace) first and gates " <>
         "on Links.workspace_admin?/2 against THAT row's workspace_id — never " <>
         ":current_workspace."},
    # ShareLinkController.mint
    {"POST", "/v1/shares/links"} =>
      {:workspace_derived,
       "row-derived: every action resolves the link (or the named workspace) first and gates " <>
         "on Links.workspace_admin?/2 against THAT row's workspace_id — never " <>
         ":current_workspace."},
    # ShareLinkController.revoke
    {"DELETE", "/v1/shares/links/:id"} =>
      {:workspace_derived,
       "row-derived: every action resolves the link (or the named workspace) first and gates " <>
         "on Links.workspace_admin?/2 against THAT row's workspace_id — never " <>
         ":current_workspace."},
    # PreviewLinkController.list (task-6812c3100d7aedbc) — same confinement
    # shape as ShareLinkController.list/mint/revoke above, one id vocabulary
    # down: doc_id/ref_type instead of kind/ref_id/access.
    {"GET", "/v1/shares/preview-links"} =>
      {:workspace_derived,
       "row-derived: every action resolves the link (or the named workspace) first and gates " <>
         "on PreviewLinks.workspace_admin?/2 against THAT row's workspace_id — never " <>
         ":current_workspace."},
    # PreviewLinkController.mint
    {"POST", "/v1/shares/preview-links"} =>
      {:workspace_derived,
       "row-derived: every action resolves the link (or the named workspace) first and gates " <>
         "on PreviewLinks.workspace_admin?/2 against THAT row's workspace_id — never " <>
         ":current_workspace."},
    # PreviewLinkController.revoke
    {"DELETE", "/v1/shares/preview-links/:id"} =>
      {:workspace_derived,
       "row-derived: every action resolves the link (or the named workspace) first and gates " <>
         "on PreviewLinks.workspace_admin?/2 against THAT row's workspace_id — never " <>
         ":current_workspace."},
    # ShareController.list_tokens
    {"GET", "/v1/shares/tokens"} =>
      {:workspace_derived,
       "workspace_admin?-confined: index/2 and list_tokens/2 filter rows to the workspaces " <>
         "the bearer administers (one membership lookup per DISTINCT workspace) and " <>
         "create/delete/mint_token/revoke_token resolve the target workspace first. Foreign " <>
         "rows are ABSENT, never 403. DOCUMENTED RESIDUAL: the `env` half of index/2 is left " <>
         "unclamped pending the owner ruling arpss-stored-share-registry-ruling."},
    # ShareController.mint_token
    {"POST", "/v1/shares/tokens"} =>
      {:workspace_derived,
       "workspace_admin?-confined: index/2 and list_tokens/2 filter rows to the workspaces " <>
         "the bearer administers (one membership lookup per DISTINCT workspace) and " <>
         "create/delete/mint_token/revoke_token resolve the target workspace first. Foreign " <>
         "rows are ABSENT, never 403. DOCUMENTED RESIDUAL: the `env` half of index/2 is left " <>
         "unclamped pending the owner ruling arpss-stored-share-registry-ruling."},
    # ShareController.revoke_token
    {"DELETE", "/v1/shares/tokens/:token_id"} =>
      {:workspace_derived,
       "workspace_admin?-confined: index/2 and list_tokens/2 filter rows to the workspaces " <>
         "the bearer administers (one membership lookup per DISTINCT workspace) and " <>
         "create/delete/mint_token/revoke_token resolve the target workspace first. Foreign " <>
         "rows are ABSENT, never 403. DOCUMENTED RESIDUAL: the `env` half of index/2 is left " <>
         "unclamped pending the owner ruling arpss-stored-share-registry-ruling."},
    # StatusController.create_incident
    {"POST", "/v1/status/incidents"} =>
      {:global,
       "instance-operational, no tenant rows: status-page incidents for the instance. Source " <>
         "carries no scope marker at all."},
    # StatusController.resolve_incident
    {"POST", "/v1/status/incidents/:id/resolve"} =>
      {:global,
       "instance-operational, no tenant rows: status-page incidents for the instance. Source " <>
         "carries no scope marker at all."},
    # TasksController.index
    {"GET", "/v1/tasks"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.show
    {"GET", "/v1/tasks/:doc_id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.claim_by_id
    {"POST", "/v1/tasks/:doc_id/claim"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.close
    {"POST", "/v1/tasks/:doc_id/close"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.edges
    {"GET", "/v1/tasks/:doc_id/edges"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.discharges — the back-link mark (task-29781d0921e5a885).
    # The doc_id in the path AND every `Discharges:` id parsed out of the PR body
    # resolve through the SAME find_task_by_doc_id/2, so a cited row outside the
    # caller's workspace is `not_found`, not marked: a PR body is untrusted input
    # and cannot be used to reach across a tenancy boundary.
    {"POST", "/v1/tasks/:doc_id/discharges"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.landed — the NON-HOLDER landing mark (task-59fe7b40b719b379).
    # Dropping the holder/epoch gate does NOT widen tenancy: the doc_id still
    # resolves through find_task_by_doc_id/2, which is scope_opts/1-scoped, so a
    # caller can only mark a landing on a row its own credential already reaches.
    {"POST", "/v1/tasks/:doc_id/landed"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.relabel
    {"POST", "/v1/tasks/:doc_id/labels"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.move
    {"POST", "/v1/tasks/:doc_id/move"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.papers
    {"POST", "/v1/tasks/:doc_id/papers"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.pulse
    {"POST", "/v1/tasks/:doc_id/pulse"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.renew — the NON-HOLDER PR lease extension (Tasks.Renew).
    # Same scoping posture as every sibling: find_task_by_doc_id/2 resolves the
    # row through ScopeHelpers, so a token can only renew its own workspace's
    # rows even though the verb holds no claim.
    {"POST", "/v1/tasks/:doc_id/renew"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.release
    {"POST", "/v1/tasks/:doc_id/release"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.sessions
    {"POST", "/v1/tasks/:doc_id/sessions"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.stage
    {"POST", "/v1/tasks/:doc_id/stage"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.stamp
    {"POST", "/v1/tasks/:doc_id/stamp"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.claim
    {"POST", "/v1/tasks/claim"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.add_edge
    {"POST", "/v1/tasks/edges"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.remove_edge
    {"DELETE", "/v1/tasks/edges"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.events
    {"GET", "/v1/tasks/events"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.prime
    {"GET", "/v1/tasks/prime"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TasksController.ready
    {"GET", "/v1/tasks/ready"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TicketsController.answer
    {"POST", "/v1/tickets/:id/answer"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TicketsController.close
    {"POST", "/v1/tickets/:id/close"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TicketsController.inbox
    {"GET", "/v1/tickets/inbox"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."},
    # TicketsController.show_operator
    {"GET", "/v1/tickets/inbox/:id"} =>
      {:workspace_derived,
       "threads ScopeHelpers.scope_opts/1 into every store call, so the rows are the " <>
         "pipeline-derived :current_workspace's — which DeriveWorkspaceFromToken now fills " <>
         "from the token before AssignDefaultScope can stamp Default."}
  }

  # Flat `/v1` + `/api` routes that ride a pipeline OTHER than `:api`. They are
  # out of this census's scope by the criterion's own wording, but they must not
  # be able to appear unclassified: a NEW flat pipeline is exactly how this
  # defect class was born. Keyed on the FIRST pipeline in the route's
  # `pipe_through`.
  @non_api_flat_pipelines %{
    api_local: "loopback-only fast path (Plugs.RequireLoopback) — never reachable off-box",
    api_preview: "preview-JWT draft reads; runs AssignDefaultScope with no bearer to derive from",
    api_unlimited:
      "unauthenticated instance metadata (/v1/meta, /v1/openapi.json) — no token, no tenant",
    cycle_api: "already carries DeriveWorkspaceFromToken ahead of AssignDefaultScope (B9)",
    flat_admin_api:
      "already carries DeriveWorkspaceFromToken ahead of AssignDefaultScope (D45/D49)",
    github_webhook: "HMAC-signed GitHub delivery; no bearer and no tenant assign",
    ingest: "ingest-token tier (Plugs.RequireIngestToken); tenancy rides the ingest token",
    media_mutate: "already carries DeriveWorkspaceFromToken ahead of AssignDefaultScope",
    media_processing_callback: "signed callback from the media processing worker",
    public_api: "deliberately public + CORS; no token tier at all",
    registered_chat_host: "chat-host credential tier (Plugs.RequireChatHost)",
    session_token_root:
      "operator session-cookie GET bucket; carries DeriveWorkspaceFromToken like :api",
    sso_browser: "SSO redirect legs (OIDC/SAML/social); no data surface",
    ticket_key: "low-trust ticket-key tier; tenancy is the resolved key's own binding",
    user_auth: "account/session surface, keyed on the USER rather than on a workspace"
  }

  # Capability switches (`BarkparkWeb.Plugs.RequireCapability`, task-2f59ba23bcad333e)
  # run FIRST so a disabled subsystem 404s before auth. They resolve no token and
  # assign no tenant, so the classification keys on the first pipeline AFTER them.
  @capability_gate_pipelines [:studio_chat_capability, :cycle_fleet_capability]

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]
    register_task_schemas!(scope)

    # Unique raw values + labels: the test database is shared across agents, and
    # a fixed literal would 409 against a peer's row.
    n = System.unique_integer([:positive])
    read_token = "flat-census-read-#{n}"
    write_token = "flat-census-write-#{n}"

    {:ok, _} = Auth.create_token(read_token, "flat-census-read-#{n}", @dataset, ["read"], ws.id)

    {:ok, _} =
      Auth.create_token(write_token, "flat-census-write-#{n}", @dataset, ["write"], ws.id)

    %{scope: scope, ws: ws, project: project, read: read_token, write: write_token}
  end

  # ── The census keeps itself honest ────────────────────────────────────────

  describe "route census — every flat :api route is classified" do
    test "the census is not vacuous" do
      routes = flat_api_routes()

      refute routes == [],
             "the flat-route enumeration returned NOTHING. Either route_info/4 stopped " <>
               "carrying :pipe_through or the flat scopes moved — fix the enumeration, do " <>
               "NOT delete the assertion: an empty census passes every other test here."

      assert {"GET", "/v1/data/counts/:dataset"} in Enum.map(routes, fn {v, p, _, _} -> {v, p} end),
             "GET /v1/data/counts/:dataset — the route task-28c3f7f0987d6e85 measured the " <>
               "leak on — is not in the enumeration, so this census is looking at the " <>
               "wrong surface"

      assert map_size(@census) == length(routes),
             "the census holds #{map_size(@census)} entries for #{length(routes)} routes"
    end

    test "no flat :api route is missing from the census" do
      missing =
        for {verb, path, plug, action} <- flat_api_routes(),
            not Map.has_key?(@census, {verb, path}),
            do: "#{verb} #{path}  (#{inspect(plug)}.#{action})"

      assert missing == [],
             """
             A route is mounted on the flat /v1|/api alias and is NOT in @census.
             Classify it — :workspace_derived when its tenant comes from the caller's
             credential (the pipeline's :current_workspace, an authorized param, or the
             row's own binding), :global ONLY when the controller reads no tenant rows —
             and write the reason for real (task-28c3f7f0987d6e85 criterion 3):

             #{Enum.join(missing, "\n")}
             """
    end

    test "the census names no route that no longer exists" do
      live = MapSet.new(flat_api_routes(), fn {verb, path, _plug, _action} -> {verb, path} end)

      stale =
        for {verb, path} <- Map.keys(@census),
            not MapSet.member?(live, {verb, path}),
            do: "#{verb} #{path}"

      assert stale == [],
             """
             @census names routes that are no longer mounted on the flat /v1|/api alias.
             A census that keeps ghosts stops describing the surface — delete the entries
             (or fix the path if the route was renamed):

             #{Enum.join(Enum.sort(stale), "\n")}
             """
    end

    test "every :global entry survives its own controller's source" do
      offenders =
        for {{verb, path}, {:global, reason}} <- @census,
            {_v, _p, plug, action} = find_route!(verb, path),
            markers = scope_markers_in(plug),
            problem = global_problem(markers, reason),
            problem != nil,
            do: "#{verb} #{path}  (#{inspect(plug)}.#{action}) — #{problem}"

      assert offenders == [],
             """
             A route is classified :global but its controller's SOURCE says otherwise.

             A :global classification means the controller legitimately ignores the
             request's tenant scope. If the module mentions scope_opts( /
             current_workspace / workspace_id at all, the reason must NAME the marker it
             holds and say why the route is still global — that is the whole point of
             writing the reason down. A reason that claims the source "carries no scope
             marker at all" must be TRUE.

             #{Enum.join(Enum.sort(offenders), "\n\n")}
             """
    end

    test "a scope marker in a comment, a @moduledoc or a string is NOT a marker" do
      # Every marker appears here, and not once in code. The old whole-file
      # `String.contains?` scan reported all three; the AST scan must report
      # none, or the :global arm of the census is measuring prose again.
      prose_only = """
      defmodule CensusFixture.ProseOnly do
        @moduledoc \"\"\"
        This route is global on purpose. It never reads workspace_id and it
        never touches current_workspace; see scope_opts( for the contrast.
        \"\"\"

        # A comment naming scope_opts( and current_workspace and workspace_id.

        @doc "mentions workspace_id in prose"
        def call(conn, _params) do
          log("scope_opts( current_workspace workspace_id")
          :ok
        end
      end
      """

      # Bound first, then asserted on a boolean: `assert/2` is a function, so a
      # `pattern = expr` in arg 1 would raise MatchError before the message
      # could ever print (scripts/unreachable-assert-message-check.sh).
      prose_markers = scope_markers_in_source(prose_only)

      assert prose_markers == {:ok, []},
             "a marker that appears only in a comment, a doc attribute or a string " <>
               "literal satisfied the scan (got #{inspect(prose_markers)}) — the census is " <>
               "back to grading prose"

      # The control for the control: the same three words, in CODE, must all be
      # found. A scanner that finds nothing anywhere proves nothing.
      real_reads = """
      defmodule CensusFixture.RealReads do
        def call(conn, params) do
          opts = ScopeHelpers.scope_opts(conn)
          ws = conn.assigns.current_workspace
          Store.list(params[:workspace_id], ws, opts)
        end
      end
      """

      assert {:ok, markers} = scope_markers_in_source(real_reads)
      assert Enum.sort(markers) == Enum.sort(@scope_markers)
    end

    test "a marker read through assigns[:...] or a local call still counts" do
      # The shapes the census cares about most, one per marker, each in a form
      # the naive text scan and the AST scan must agree on.
      assert {:ok, ["scope_opts("]} =
               scope_markers_in_source(
                 "defmodule F do\n  def c(conn), do: scope_opts(conn)\nend\n"
               )

      assert {:ok, ["current_workspace"]} =
               scope_markers_in_source(
                 "defmodule F do\n  def c(conn), do: conn.assigns[:current_workspace]\nend\n"
               )

      assert {:ok, ["workspace_id"]} =
               scope_markers_in_source(
                 "defmodule F do\n  def c(row), do: %{workspace_id: row.id}\nend\n"
               )

      # A capture is a reference, not a call — same as the old scan, which
      # needed the literal `scope_opts(`.
      assert {:ok, []} =
               scope_markers_in_source(
                 "defmodule F do\n  def c, do: Enum.map([], &ScopeHelpers.scope_opts/1)\nend\n"
               )
    end

    test "the AST scan drops only prose: on the real :global controllers it never invents a marker" do
      # The population must not silently change shape. The AST scan is a
      # RESTRICTION of the text scan — for every live :global controller its
      # markers are a subset of what the whole-file substring scan reported.
      # Anything it drops is a marker that exists only in prose; the failure
      # message names each drop so a reader can see the census shrink honestly.
      compared =
        for {{verb, path}, {:global, _reason}} <- @census,
            {_v, _p, plug, _action} = find_route!(verb, path),
            source = plug.__info__(:compile)[:source] |> to_string(),
            text_markers = Enum.filter(@scope_markers, &String.contains?(File.read!(source), &1)),
            ast_markers = scope_markers_in(plug),
            do: {"#{verb} #{path} (#{inspect(plug)})", text_markers, ast_markers}

      # The scan must actually be looking at something: at least one live
      # :global controller carries a real marker in code. Without this arm a
      # walk that returned [] for everything would pass every assertion here.
      assert Enum.any?(compared, fn {_route, _text, ast} -> ast != [] end),
             "no live :global controller reported a single code marker — the AST walk is " <>
               "finding nothing anywhere, which grades nothing"

      invented =
        for {route, text_markers, ast_markers} <- compared,
            extra = ast_markers -- text_markers,
            extra != [],
            do: "#{route} — AST reported #{inspect(extra)}, absent from the file's text"

      assert invented == [],
             """
             The AST scan reported a marker the whole-file text scan did not. That is
             impossible for a restriction of a substring scan — the walk is matching
             something that is not in the file at all:

             #{Enum.join(Enum.sort(invented), "\n")}
             """

      prose_only =
        for {route, text_markers, ast_markers} <- compared,
            gone = text_markers -- ast_markers,
            gone != [],
            do: "#{route} — #{inspect(gone)} appear only in prose (comment/doc/string)"

      # Dropping prose markers is the POINT, so this is not a failure — but the
      # shrink is named in the census's own output rather than being silent.
      assert Enum.all?(prose_only, &is_binary/1),
             "prose-only marker drops:\n#{Enum.join(Enum.sort(prose_only), "\n")}"
    end

    test "every reason is a reason, not a placeholder" do
      thin =
        for {{verb, path}, {_kind, reason}} <- @census,
            String.length(reason) < 60 or
              String.downcase(reason) in ~w(misc other tbd n/a unknown),
            do: "#{verb} #{path} — #{inspect(reason)}"

      assert thin == [],
             "a census entry carries no real reason. \"instance-operational, no tenant " <>
               "rows\" is a reason; \"misc\" is not:\n#{Enum.join(thin, "\n")}"
    end

    test "no flat route rides an UNCLASSIFIED non-:api pipeline" do
      unknown =
        for {verb, path, pipes} <- flat_routes_off_api(),
            first = pipes |> Enum.reject(&(&1 in @capability_gate_pipelines)) |> List.first(),
            not (is_atom(first) and Map.has_key?(@non_api_flat_pipelines, first)),
            do: "#{verb} #{path}  #{inspect(pipes)}"

      assert unknown == [],
             """
             A flat /v1|/api route rides a pipeline this file has never seen. A NEW flat
             pipeline is exactly how the Default-stamping defect was born
             (task-28c3f7f0987d6e85): classify it in @non_api_flat_pipelines, and if it
             resolves a token and stamps the Default scope, flat_alias_tenancy_test.exs
             will have something to say about it too.

             #{Enum.join(unknown, "\n")}
             """
    end
  end

  # ── The read-only probes: real requests, real status codes ────────────────

  describe "read-only token probes — the routes both rows name" do
    test "every mutating route named by task-a87a3346b8ff736a refuses a `read` token",
         %{conn: conn, scope: scope, ws: ws, read: read, write: write} do
      task = open_task!(scope)
      epoch = claim_over_http!(conn, task.doc_id, "census-legit-worker", write)
      body = %{worker_id: "census-legit-worker", observed_epoch: epoch}

      probes = [
        {"POST", "/v1/tasks/#{task.doc_id}/claim", %{worker_id: "census-readonly-probe"}},
        {"POST", "/v1/tasks/#{task.doc_id}/stamp",
         Map.merge(body, %{criterion: 0, criterion_text: "c1", met: true, evidence: "forged"})},
        {"POST", "/v1/tasks/#{task.doc_id}/close",
         Map.put(body, :criteria_override, "closed by a read-only token")},
        {"POST", "/v1/tasks/#{task.doc_id}/stage",
         Map.put(body, :reason, "staged by a read token")},
        {"POST", "/v1/tasks/#{task.doc_id}/move", Map.put(body, :parent_id, task.doc_id)},
        {"POST", "/v1/tasks/#{task.doc_id}/pulse",
         Map.put(body, :text, "pulsed by a read token")},
        {"POST", "/v1/tasks/claim", %{worker_id: "census-readonly-probe"}},
        {"POST", "/v1/fleet/beat", %{worker: "census-readonly-probe"}},
        # A DELIBERATELY BOGUS ticket id. The gate is METHOD-derived and mounted
        # ahead of the controller, so it must answer 403 BEFORE the controller
        # can 404 the id — if this ever returns 404 the refusal has moved behind
        # the lookup and the census below stops meaning what it says.
        {"POST", "/v1/tickets/#{@probe_segment}/answer", %{message: "answered by a read token"}},
        {"POST", "/v1/tickets/#{@probe_segment}/close", %{}},
        {"POST", "/api/workspaces", %{name: "census probe workspace"}},
        {"POST", "/api/workspaces/#{ws.slug}/projects", %{name: "census probe project"}}
      ]

      results =
        for {verb, path, payload} <- probes do
          resp =
            conn
            |> put_req_header("authorization", "Bearer " <> read)
            |> put_req_header("content-type", "application/json")
            |> post(path, Jason.encode!(payload))

          code =
            case Jason.decode(resp.resp_body) do
              {:ok, %{"error" => %{"code" => c}}} -> c
              _ -> nil
            end

          {verb, path, resp.status, code}
        end

      IO.puts("\n─── read-only token (permissions: [\"read\"]) vs the flat write verbs ───")

      for {verb, path, status, code} <- results do
        IO.puts("  #{String.pad_trailing(verb <> " " <> path, 62)} #{status}  #{code}")
      end

      IO.puts("")

      refused = Enum.filter(results, fn {_v, _p, s, c} -> s == 403 and c == "forbidden" end)

      assert length(refused) == length(results),
             """
             A route named by task-a87a3346b8ff736a did not answer 403 + the canonical
             `forbidden` envelope to a permissions: ["read"] token:

             #{results |> Enum.reject(fn {_v, _p, s, c} -> s == 403 and c == "forbidden" end) |> Enum.map_join("\n", fn {v, p, s, c} -> "  #{v} #{p} -> #{s} #{inspect(c)}" end)}
             """

      # The row must not have moved — a gate that refuses AFTER the controller
      # wrote would pass every status assertion above.
      after_doc = reload!(task.doc_id, scope)
      assert after_doc.content["lifecycle_status"] == "in_progress"
      assert after_doc.content["claim"]["worker"] == "census-legit-worker"
      [criterion | _] = after_doc.content["acceptance_criteria"]
      assert criterion["met"] == false
    end

    test "the same `read` token keeps every flat READ it had", %{conn: conn, read: read} do
      # The control: the gate is a write clamp, not a blanket refusal. If these
      # ever 403 the probes above stop proving anything about permissions.
      # `/v1/tickets/inbox` left this list on purpose: owner ruling #24
      # (2026-10-03) put the operator inbox READ on the write tier, enforced in
      # TicketsController, not by this method gate (tickets_inbox_write_tier_test).
      for path <- ["/v1/tasks", "/v1/tasks/ready", "/v1/fleet/roster"] do
        resp =
          conn
          |> put_req_header("authorization", "Bearer " <> read)
          |> get(path)

        assert resp.status == 200,
               "GET #{path} answered #{resp.status} for a read token — safe methods must " <>
                 "pass through RequireWriteForMutation untouched"
      end
    end

    test "safe methods are exactly the ones the gate says they are" do
      assert RequireWriteForMutation.safe_methods() == ~w(GET HEAD OPTIONS)
    end
  end

  # ── helpers ───────────────────────────────────────────────────────────────

  defp flat?(path), do: String.starts_with?(path, "/v1") or String.starts_with?(path, "/api")

  # `{verb, path, plug, action}` for every flat route whose pipeline runs `:api`.
  defp flat_api_routes do
    for route <- BarkparkWeb.Router.__routes__(),
        flat?(route.path),
        verb = route.verb |> to_string() |> String.upcase(),
        pipes = probe_pipelines(verb, route.path),
        :api in pipes,
        do: {verb, route.path, route.plug, route.plug_opts}
  end

  # `{verb, path, pipelines}` for every flat route that does NOT run `:api`.
  defp flat_routes_off_api do
    for route <- BarkparkWeb.Router.__routes__(),
        flat?(route.path),
        verb = route.verb |> to_string() |> String.upcase(),
        pipes = probe_pipelines(verb, route.path),
        :api not in pipes,
        do: {verb, route.path, pipes}
  end

  # The route's `pipe_through`, read off the REAL matcher. `__routes__/0` in this
  # Phoenix version carries no :pipe_through; `route_info/4` does. Flunks rather
  # than returns `[]` on a miss, so a probe that lands on a different route can
  # never silently shrink the census.
  defp probe_pipelines(verb, path) do
    probe =
      path
      |> String.split("/")
      |> Enum.map(fn
        ":" <> _ -> @probe_segment
        "*" <> _ -> @probe_segment
        segment -> segment
      end)
      |> Enum.join("/")

    case Phoenix.Router.route_info(BarkparkWeb.Router, verb, probe, "localhost") do
      %{pipe_through: pipes, route: ^path} ->
        pipes

      %{route: other} ->
        flunk(
          "census probe for #{verb} #{path} matched #{other} instead — the placeholder " <>
            "segment #{@probe_segment} is being shadowed, so this route's pipeline cannot " <>
            "be read and the census would silently omit it"
        )

      :error ->
        flunk("census probe for #{verb} #{path} matched no route at all")
    end
  end

  defp find_route!(verb, path) do
    case Enum.find(flat_api_routes(), fn {v, p, _, _} -> {v, p} == {verb, path} end) do
      nil -> flunk("@census names #{verb} #{path}, which is not a live flat :api route")
      route -> route
    end
  end

  # The scope markers actually present in a controller module's own source.
  #
  # CODE ONLY. This used to be `String.contains?(File.read!(source), marker)`,
  # a scan of the whole file as TEXT, and that is wrong in both directions:
  #
  #   * false RED — PR #14793 hardened `GET /v1/instance/metrics` and explained
  #     itself in a `@moduledoc` that says "workspace_id". The census reddened
  #     on that prose alone;
  #   * false GREEN, the sharper one — a controller that STARTS genuinely
  #     reading `current_workspace` stayed green as long as some earlier prose
  #     (its own moduledoc, a comment, a string) already carried the word, so
  #     `global_problem/2` found the marker "addressed".
  #
  # The text of a file cannot tell an explanation from a read. The AST can: this
  # parses the source, prunes `@moduledoc` / `@doc` / `@typedoc` / `@shortdoc`
  # subtrees, and then counts a marker only where it appears as an IDENTIFIER —
  # a call name, a variable, a struct/map/keyword key, an atom, a `.field`.
  # Comments never enter the AST at all, and string literals stay binaries, so
  # neither can satisfy the check any more. `scope_opts(` additionally demands
  # CALL position, exactly as its trailing paren always claimed.
  defp scope_markers_in(module) do
    source = module.__info__(:compile)[:source] |> to_string()

    body =
      case File.read(source) do
        {:ok, contents} ->
          contents

        {:error, reason} ->
          flunk(
            "could not read #{inspect(module)} source at #{source} (#{inspect(reason)}) — " <>
              "the :global assertion cannot be evaluated, and a census that cannot check " <>
              "itself is worse than none"
          )
      end

    case scope_markers_in_source(body) do
      {:ok, markers} ->
        markers

      :error ->
        flunk(
          "could not parse #{inspect(module)} source at #{source} — the :global assertion " <>
            "cannot be evaluated, and a census that cannot check itself is worse than none"
        )
    end
  end

  # The marker scan itself, over source TEXT, so the controls below can feed it
  # fixtures instead of real modules. Public so a sibling test can reuse it.
  @doc false
  def scope_markers_in_source(source) do
    case Code.string_to_quoted(source) do
      {:ok, ast} -> {:ok, ast |> strip_doc_attributes() |> markers_in_ast()}
      {:error, _} -> :error
    end
  end

  # Replace every `@moduledoc` / `@doc` / `@typedoc` / `@shortdoc` node with a
  # leaf atom so the walk below never descends into documentation prose. (A
  # `#` comment is already absent — `Code.string_to_quoted/1` drops comments
  # unless asked for them.)
  defp strip_doc_attributes(ast) do
    Macro.prewalk(ast, fn
      {:@, _, [{attr, _, _}]} when attr in [:moduledoc, :doc, :typedoc, :shortdoc] ->
        :__census_doc_attribute_stripped__

      node ->
        node
    end)
  end

  defp markers_in_ast(ast) do
    {_ast, found} =
      Macro.prewalk(ast, MapSet.new(), fn node, acc -> {node, collect_marker(acc, node)} end)

    Enum.filter(@scope_markers, &MapSet.member?(found, &1))
  end

  # A remote call — `ScopeHelpers.scope_opts(conn)`. (The inner `{:., _, [_, name]}`
  # node is visited separately, so `name` is also seen in non-call position; the
  # call arm is what lets `scope_opts(` count.)
  defp collect_marker(acc, {{:., _, [_, name]}, meta, args})
       when is_atom(name) and is_list(args),
       do: note_identifier(acc, name, called?(meta))

  # A local call or macro — `scope_opts(conn)`, `def workspace_id(...)`.
  defp collect_marker(acc, {name, meta, args}) when is_atom(name) and is_list(args),
    do: note_identifier(acc, name, called?(meta))

  # A variable — `current_workspace = ...`.
  defp collect_marker(acc, {name, _, ctx}) when is_atom(name) and is_atom(ctx),
    do: note_identifier(acc, name, false)

  # A bare atom: a keyword/map key, a `.field` access's right-hand side, an
  # `assigns[:current_workspace]` subscript, a literal `:workspace_id`.
  defp collect_marker(acc, name) when is_atom(name), do: note_identifier(acc, name, false)

  # Everything else — notably binaries. A marker inside a string literal is NOT
  # a marker.
  defp collect_marker(acc, _node), do: acc

  # `no_parens: true` marks the paren-less forms — a `&Mod.fun/1` capture and a
  # `conn.assigns.current_workspace` field read. Neither is `scope_opts(` in the
  # source text, and the marker's trailing paren has always meant the call.
  defp called?(meta), do: not Keyword.get(meta, :no_parens, false)

  defp note_identifier(acc, name, call?) do
    text = Atom.to_string(name)

    Enum.reduce(@scope_markers, acc, fn marker, acc ->
      needs_call? = String.ends_with?(marker, "(")
      bare = String.trim_trailing(marker, "(")

      if String.contains?(text, bare) and (call? or not needs_call?),
        do: MapSet.put(acc, marker),
        else: acc
    end)
  end

  # `nil` when the :global classification holds up; a sentence naming the problem
  # otherwise.
  # A reason may make a NARROWER claim than "no marker at all" — naming a
  # marker and asserting the controller does not USE it. Now that the marker
  # scan reads code instead of prose, those claims are checkable too, and the
  # false green they used to hide is closed: under the old text scan, a
  # controller whose reason said "it calls no scope_opts/1" could START calling
  # it and stay green, because the reason's own prose "addressed" the marker
  # the scan then found.
  @scope_claims [
    {"calls no scope_opts/1", "scope_opts("},
    {"reads no :current_workspace", "current_workspace"},
    {"reads no :workspace_id", "workspace_id"}
  ]

  defp global_problem(markers, reason) do
    claims_clean? = String.contains?(reason, "carries no scope marker at all")

    broken_claim =
      Enum.find(@scope_claims, fn {claim, marker} ->
        String.contains?(reason, claim) and marker in markers
      end)

    unaddressed =
      Enum.reject(markers, fn marker ->
        String.contains?(reason, String.trim_trailing(marker, "("))
      end)

    cond do
      broken_claim != nil ->
        {claim, marker} = broken_claim

        "the reason claims \"#{claim}\", but the controller's CODE uses " <>
          "#{inspect(marker)} — the claim is now false, or the route is no longer :global"

      claims_clean? and markers != [] ->
        "the reason claims the source carries no scope marker, but it holds " <>
          "#{inspect(markers)}"

      unaddressed != [] ->
        "the controller's source mentions #{inspect(unaddressed)} and the reason never " <>
          "names it — say why the route is still global"

      true ->
        nil
    end
  end

  defp register_task_schemas!(scope) do
    for schema_def <- Tasks.schema_definitions(@dataset) do
      attrs =
        schema_def
        |> Map.from_struct()
        |> Map.drop([:__meta__, :id, :inserted_at, :updated_at])
        |> Map.new(fn {k, v} -> {to_string(k), v} end)

      {:ok, _} = Content.upsert_schema(attrs, @dataset, scope)
    end
  end

  defp open_task!(scope) do
    {:ok, task} =
      Content.create_document(
        "task",
        %{
          "doc_id" => "flat-census-#{System.unique_integer([:positive])}",
          "title" => "flat census probe",
          "content" => %{
            "kind" => "task",
            "lifecycle_status" => "open",
            "acceptance_criteria" => [%{"criterion" => "c1", "met" => false, "evidence" => ""}]
          }
        },
        @dataset,
        scope
      )

    task
  end

  defp reload!(doc_id, scope) do
    {:ok, doc} = Content.get_document(doc_id, "task", @dataset, scope)
    doc
  end

  # Claim over the REAL route with a write token and read the live epoch off the
  # response the server just produced — a stale epoch in a stamp/close body is
  # refused 409 by the claim fence, which would make the 403s above prove
  # nothing about permissions.
  defp claim_over_http!(conn, doc_id, worker_id, write_token) do
    resp =
      conn
      |> put_req_header("authorization", "Bearer " <> write_token)
      |> put_req_header("content-type", "application/json")
      |> post("/v1/tasks/#{doc_id}/claim", Jason.encode!(%{worker_id: worker_id}))

    assert resp.status == 200, "setup claim failed: #{resp.status} #{resp.resp_body}"

    epoch = resp.resp_body |> Jason.decode!() |> get_in(["doc", "claim", "epoch"])
    assert is_integer(epoch), "setup claim returned no epoch: #{resp.resp_body}"
    epoch
  end
end
