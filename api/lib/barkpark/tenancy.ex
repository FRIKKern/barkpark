defmodule Barkpark.Tenancy do
  @moduledoc """
  Context for the Workspace -> Project -> (Dataset) tenancy hierarchy.

  Wave 1 foundation: workspace/project lookup + creation and the Default
  Workspace / Default Project the migration backfills. Query scoping,
  token-binding, and auth enforcement are sibling tasks and live elsewhere.
  """
  import Ecto.Query, warn: false

  require Logger

  alias Barkpark.Repo
  alias Barkpark.Accounts.User
  alias Barkpark.Audit.ExportSink
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias Barkpark.Content.Document
  alias Barkpark.Media
  alias Barkpark.Media.Storage.MediaFile
  alias Barkpark.OwnedTables
  alias Barkpark.Tenancy.{Workspace, Project, Dataset, Membership, Organization}
  alias Barkpark.Tenancy.{DefaultScopeCache, SlugText}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.WorkspaceBundle
  alias Barkpark.Tenancy.WorkspaceBundle.Catalog

  @default_slug "default"
  @default_org_slug "default"

  # ── Organizations (thin tier above Workspace, era-w1-org) ────────────────

  @doc "List all organizations."
  @spec list_organizations() :: [Organization.t()]
  def list_organizations, do: Repo.all(from o in Organization, order_by: [asc: o.name])

  @doc "Fetch an Organization by slug, or nil."
  @spec get_organization_by_slug(String.t()) :: Organization.t() | nil
  def get_organization_by_slug(slug) when is_binary(slug),
    do: Repo.get_by(Organization, slug: slug)

  @doc "The seeded default Organization (the migration backfills it), or nil."
  @spec get_default_organization() :: Organization.t() | nil
  def get_default_organization, do: get_organization_by_slug(@default_org_slug)

  @doc "Create an Organization from `%{slug, name}`."
  @spec create_organization(map()) :: {:ok, Organization.t()} | {:error, Ecto.Changeset.t()}
  def create_organization(attrs) do
    %Organization{}
    |> Organization.changeset(attrs)
    |> Repo.insert()
  end

  @doc "The Workspaces that belong to `organization_id`."
  @spec workspaces_for_organization(binary()) :: [Workspace.t()]
  def workspaces_for_organization(organization_id) when is_binary(organization_id) do
    Repo.all(
      from w in Workspace,
        where: w.organization_id == ^organization_id,
        order_by: [asc: w.name]
    )
  end

  @doc "Attach a Workspace to an Organization (or detach with `nil`)."
  @spec assign_workspace_to_organization(Workspace.t(), binary() | nil) ::
          {:ok, Workspace.t()} | {:error, Ecto.Changeset.t()}
  def assign_workspace_to_organization(%Workspace{} = workspace, organization_id) do
    workspace
    |> Workspace.changeset(%{
      slug: workspace.slug,
      name: workspace.name,
      organization_id: organization_id
    })
    |> Repo.update()
    |> bust_default_scope()
  end

  @doc """
  Set (or clear) an organization's org-wide MFA requirement
  (era-w2-org-require-mfa). Opt-in: with the flag false everywhere the auth
  surface is byte-identical to before the feature existed.

  The change lands on the tamper-evident audit trail (`auth` category,
  `require_mfa_changed`) — era-w8 added this; the setter was previously silent.
  `opts` may carry `:actor_id` / `:actor_type` (defaults `"admin"`).
  """
  @spec set_organization_require_mfa(binary(), boolean(), keyword()) ::
          {:ok, Organization.t()} | {:error, Ecto.Changeset.t() | :not_found}
  def set_organization_require_mfa(organization_id, require?, opts \\ [])
      when is_binary(organization_id) and is_boolean(require?) do
    with {:ok, _} <- Ecto.UUID.cast(organization_id),
         %Organization{} = org <- Repo.get(Organization, organization_id) do
      result =
        org
        |> Ecto.Changeset.change(require_mfa: require?)
        |> Repo.update()

      with {:ok, _updated} <- result do
        audit_org_auth_change(org, "require_mfa_changed", %{"require_mfa" => require?}, opts)
      end

      result
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Set (or clear) an organization's org-wide SESSION POLICY
  (era-w8-org-session-policy). Mirrors `set_organization_require_mfa/3`:
  UUID-guarded, `:not_found` on an unknown/malformed id, and the change is
  audited on the tamper-evident trail (`auth` / `session_policy_changed`).

  `policy` is a map carrying either/both of `:idle_timeout_seconds` and
  `:absolute_lifetime_seconds` (atom OR string keys). A value must be a
  positive integer (a bound, in seconds) or `nil` (clear the bound → no
  limit). An absent key leaves that axis untouched; a non-positive / non-integer
  value returns `{:error, :invalid_policy}` without touching the DB. With both
  axes NULL the session-auth surface is byte-identical to the hardcoded default.

  `opts` may carry `:actor_id` / `:actor_type` (defaults `"admin"`).
  """
  @spec set_organization_session_policy(binary(), map(), keyword()) ::
          {:ok, Organization.t()} | {:error, Ecto.Changeset.t() | :not_found | :invalid_policy}
  def set_organization_session_policy(organization_id, policy, opts \\ [])
      when is_binary(organization_id) and is_map(policy) do
    with {:ok, _} <- Ecto.UUID.cast(organization_id),
         {:ok, changes} <- session_policy_changes(policy),
         %Organization{} = org <- Repo.get(Organization, organization_id) do
      result =
        org
        |> Ecto.Changeset.change(changes)
        |> Repo.update()

      with {:ok, _updated} <- result do
        metadata = Map.new(changes, fn {k, v} -> {Atom.to_string(k), v} end)
        audit_org_auth_change(org, "session_policy_changed", metadata, opts)
      end

      result
    else
      :error -> {:error, :not_found}
      nil -> {:error, :not_found}
      {:error, :invalid_policy} = err -> err
    end
  end

  # Fold a caller-supplied policy map into a validated column-change map. Only
  # present keys land; each value is nil (clear) or a positive integer. Any other
  # value short-circuits to {:error, :invalid_policy} (the DB is never touched).
  defp session_policy_changes(policy) do
    axes = [
      {:session_idle_timeout_seconds, [:idle_timeout_seconds, "idle_timeout_seconds"]},
      {:session_absolute_lifetime_seconds,
       [:absolute_lifetime_seconds, "absolute_lifetime_seconds"]}
    ]

    Enum.reduce_while(axes, {:ok, %{}}, fn {col, aliases}, {:ok, acc} ->
      case fetch_policy_value(policy, aliases) do
        :absent -> {:cont, {:ok, acc}}
        {:ok, value} -> {:cont, {:ok, Map.put(acc, col, value)}}
        :invalid -> {:halt, {:error, :invalid_policy}}
      end
    end)
  end

  defp fetch_policy_value(policy, aliases) do
    case Enum.find(aliases, &Map.has_key?(policy, &1)) do
      nil ->
        :absent

      key ->
        case Map.get(policy, key) do
          nil -> {:ok, nil}
          value when is_integer(value) and value > 0 -> {:ok, value}
          _ -> :invalid
        end
    end
  end

  # era-w8: org auth-policy changes land on the tamper-evident audit trail
  # (`auth` category). Best-effort AFTER the write commits — an audit hiccup must
  # never fail a policy write that already succeeded; `Audit.emit/1` runs in its
  # own savepointed transaction so it rolls back only itself.
  defp audit_org_auth_change(%Organization{} = org, action, metadata, opts) do
    Barkpark.Audit.emit(%{
      category: "auth",
      action: action,
      subject: org.id,
      actor_type: Keyword.get(opts, :actor_type, "admin"),
      actor_id: Keyword.get(opts, :actor_id),
      metadata: Map.merge(%{"organization_id" => org.id, "org_slug" => org.slug}, metadata)
    })

    :ok
  end

  @doc """
  Resolve the STRICTEST session policy GOVERNING this user across every
  organization reachable through their `principal_type: "user"` workspace
  memberships (era-w8-org-session-policy).

  Mirrors `org_requires_mfa_for_user?/1`'s governing model: any governing org
  can tighten the bound, and a laxer org grants no escape. Strictest-wins per
  axis independently — the SMALLEST positive bound across the governing orgs
  (a `nil`/absent bound imposes no limit and is ignored). Returns
  `%{idle_timeout_seconds: pos_integer | nil, absolute_lifetime_seconds:
  pos_integer | nil}`; both `nil` (the default: no governing org sets a bound)
  means no limit — the byte-identical zero-tax path.
  """
  @spec org_session_policy_for_user(binary()) :: %{
          idle_timeout_seconds: pos_integer() | nil,
          absolute_lifetime_seconds: pos_integer() | nil
        }
  def org_session_policy_for_user(user_id) when is_binary(user_id) do
    rows =
      Repo.all(
        from m in Membership,
          join: w in Workspace,
          on: w.id == m.workspace_id,
          join: o in Organization,
          on: o.id == w.organization_id,
          where: m.principal_type == "user" and m.principal_id == ^user_id,
          select: {o.session_idle_timeout_seconds, o.session_absolute_lifetime_seconds}
      )

    %{
      idle_timeout_seconds: strictest_bound(Enum.map(rows, &elem(&1, 0))),
      absolute_lifetime_seconds: strictest_bound(Enum.map(rows, &elem(&1, 1)))
    }
  end

  def org_session_policy_for_user(_),
    do: %{idle_timeout_seconds: nil, absolute_lifetime_seconds: nil}

  # Strictest bound = smallest POSITIVE value; nil/non-positive bounds impose no
  # limit and drop out. All-nil (or empty) → nil = no limit.
  defp strictest_bound(values) do
    values
    |> Enum.filter(&(is_integer(&1) and &1 > 0))
    |> case do
      [] -> nil
      positives -> Enum.min(positives)
    end
  end

  @doc """
  Set (or clear) an organization's ALLOWED AUTHENTICATION METHODS
  (era-bl-allowed-auth-methods). Mirrors `set_organization_require_mfa/3` and
  `set_organization_session_policy/3`: UUID-guarded, `:not_found` on an
  unknown/malformed id, and the change is audited on the tamper-evident trail
  (`auth` / `allowed_auth_methods_changed`).

  `methods` is either `nil` (CLEAR the policy — every door open again, the
  zero-tax default) or a non-empty list of method names drawn from
  `Organization.auth_methods/0` (`"password"`, `"magic_link"`, `"passkey"`,
  `"sso"`; atoms are accepted and normalised). SSO-only is `["sso"]`. Anything
  else returns `{:error, :invalid_policy}` WITHOUT touching the DB — a typo
  must never silently disable a login door.

  `opts` may carry `:actor_id` / `:actor_type` (defaults `"admin"`).
  """
  @spec set_organization_allowed_auth_methods(binary(), [String.t() | atom()] | nil, keyword()) ::
          {:ok, Organization.t()} | {:error, Ecto.Changeset.t() | :not_found | :invalid_policy}
  def set_organization_allowed_auth_methods(organization_id, methods, opts \\ [])
      when is_binary(organization_id) do
    with {:ok, _} <- Ecto.UUID.cast(organization_id),
         {:ok, normalised} <- normalise_auth_methods(methods),
         %Organization{} = org <- Repo.get(Organization, organization_id) do
      result =
        org
        |> Organization.changeset(%{
          slug: org.slug,
          name: org.name,
          allowed_auth_methods: normalised
        })
        |> Repo.update()

      with {:ok, _updated} <- result do
        audit_org_auth_change(
          org,
          "allowed_auth_methods_changed",
          %{"allowed_auth_methods" => normalised},
          opts
        )
      end

      result
    else
      :error -> {:error, :not_found}
      nil -> {:error, :not_found}
      {:error, :invalid_policy} = err -> err
    end
  end

  # nil clears. A list is deduped + sorted so the stored policy has ONE
  # canonical byte shape (["sso","password"] and ["password","sso"] are the
  # same policy and must not read as a change). Membership in the closed
  # vocabulary is re-checked by the changeset; rejecting here keeps the DB
  # untouched on a bad call, matching `session_policy_changes/1`.
  defp normalise_auth_methods(nil), do: {:ok, nil}

  defp normalise_auth_methods(methods) when is_list(methods) and methods != [] do
    normalised =
      methods
      |> Enum.map(fn
        m when is_atom(m) -> Atom.to_string(m)
        m when is_binary(m) -> m
        _ -> :invalid
      end)

    vocabulary = Organization.auth_methods()

    if Enum.all?(normalised, &(is_binary(&1) and &1 in vocabulary)) do
      {:ok, normalised |> Enum.uniq() |> Enum.sort()}
    else
      {:error, :invalid_policy}
    end
  end

  defp normalise_auth_methods(_), do: {:error, :invalid_policy}

  @doc """
  Resolve the STRICTEST allowed-auth-methods policy GOVERNING this user across
  every organization reachable through their `principal_type: "user"` workspace
  memberships (era-bl-allowed-auth-methods).

  Mirrors `org_requires_mfa_for_user?/1`'s governing model: any governing org
  can tighten, and a laxer org grants no escape. Returns `nil` when NO
  governing org sets a policy — the zero-tax default meaning "every method
  allowed". Otherwise returns the INTERSECTION of the non-NULL policies: a
  method must be permitted by EVERY governing org that expressed an opinion.
  Orgs with a NULL policy express none and are ignored.

  The intersection CAN be empty — two governing orgs allowing disjoint sets
  leave the user no door. That is the honest strictest-wins reading, not a
  bug: the alternative (union) would let a second org re-open a door the
  first one closed, which is exactly the bypass this policy exists to stop.
  """
  @spec org_allowed_auth_methods_for_user(binary()) :: [String.t()] | nil
  def org_allowed_auth_methods_for_user(user_id) when is_binary(user_id) do
    Repo.all(
      from m in Membership,
        join: w in Workspace,
        on: w.id == m.workspace_id,
        join: o in Organization,
        on: o.id == w.organization_id,
        where:
          m.principal_type == "user" and m.principal_id == ^user_id and
            not is_nil(o.allowed_auth_methods),
        select: o.allowed_auth_methods
    )
    |> case do
      [] ->
        nil

      lists ->
        lists
        |> Enum.map(&MapSet.new/1)
        |> Enum.reduce(&MapSet.intersection/2)
        |> Enum.sort()
    end
  end

  def org_allowed_auth_methods_for_user(_), do: nil

  @doc """
  May this user authenticate with `method` (era-bl-allowed-auth-methods)?

  `true` whenever no governing org expressed a policy — the zero-tax path an
  ordinary org never leaves. `false` only when at least one governing org set
  an allow-list and the strictest resolution
  (`org_allowed_auth_methods_for_user/1`) does not contain `method`.
  """
  @spec auth_method_allowed_for_user?(binary(), String.t()) :: boolean()
  def auth_method_allowed_for_user?(user_id, method)
      when is_binary(user_id) and is_binary(method) do
    case org_allowed_auth_methods_for_user(user_id) do
      nil -> true
      allowed -> method in allowed
    end
  end

  def auth_method_allowed_for_user?(_, _), do: true

  @doc """
  Does any organization GOVERNING this user require MFA enrolment?

  The governing rule (owner-ratified 2026-07-05): **ANY-org-requires →
  enforce, strictest-wins.** A user is governed by every organization
  reachable through their workspace memberships (`principal_type: "user"`);
  if at least one of those orgs sets `require_mfa`, the user must have a
  factor enrolled before the session-auth surface serves them. A user cannot
  escape the requirement by also belonging to a laxer org, and no per-request
  org threading is needed. Workspaces without an organization never govern.
  """
  @spec org_requires_mfa_for_user?(binary()) :: boolean()
  def org_requires_mfa_for_user?(user_id) when is_binary(user_id) do
    Repo.exists?(
      from m in Membership,
        join: w in Workspace,
        on: w.id == m.workspace_id,
        join: o in Organization,
        on: o.id == w.organization_id,
        where:
          m.principal_type == "user" and m.principal_id == ^user_id and
            o.require_mfa == true
    )
  end

  @default_project_slug "default"
  @default_project_name "Default Project"
  @production_dataset_slug "production"

  @doc """
  Returns the instance-default Workspace, or nil if the seat is VACANT.

  ## The seat is a boolean, not a string — DECIDED 2026-09-09 (task-566dc5be4871353b)

  This used to be `Repo.get_by(Workspace, slug: @default_slug)`, which made a
  security-relevant SINGLETON identifiable by a MUTABLE, USER-CLAIMABLE string:
  whoever held the slug WAS the instance default, because `AssignDefaultScope`
  binds every flat route to this row and `Content.WriteScope.resolve_write_scope/1`
  stamps an UNSCOPED WRITE with it. PR #12879 made the seat untakeable by a
  principal at `do_create_workspace_with_owner/3`; it deliberately did not change
  what IDENTIFIES the seat, and every remaining variant followed from that — a
  RENAME frees it identically to a delete, since `Workspace.changeset/2` casts
  `:slug`.

  CHOSEN: `workspaces.is_default`, a boolean with a PARTIAL UNIQUE INDEX
  (`workspaces_single_default_index`, `WHERE is_default`) so at most one row can
  hold the seat, and `Workspace.changeset/2` does NOT cast the field — so no
  attrs map any caller can build reaches it. The seat is therefore not
  addressable by any user-supplied string at all, and the rename path is CLOSED
  rather than left unreachable-for-now.

  THE DECIDING CONSTRAINT was the bundle import's PDS-D9 adopt branch
  (`WorkspaceBundle.adopt_or_refuse_root_slug!/1`), which DELETES an empty
  `default` shell in-transaction and lets the imported workspace take the slug.
  A boolean survives that as two SQL statements after the members land, against a
  table the import already writes — it does not widen that transaction's failure
  surface, which is exactly why this work was deferred out of the p0.

  REJECTED — a settings/singleton pointer row: same security properties, but it
  drags a SECOND table into the import transaction and adds an indirection to a
  function called on every flat `/v1/*` request. REJECTED — a stable well-known
  UUID: the identity would then be a value the bundle's `workspaces` COPY member
  carries verbatim, so a crafted bundle claims the seat by shipping that id — the
  same "identity transferable through user input" defect, relocated not closed.

  DEGRADES TO VACANCY, NEVER TO CAPTURE. A vacant seat returns `nil` here and an
  unscoped write lands with `workspace_id` NULL — a bounded problem — instead of
  being attributed to a workspace somebody claimed, which is an unbounded
  privilege transfer. Vacancy is a NORMAL state, not only a corrupt one:
  `SupportResetDefaultWorkspaceStep` deletes the row and the following
  `SupportAdminTokenStep` re-mints it, and the seat is vacant between the two.

  Read through `DefaultScopeCache` — `Plugs.AssignDefaultScope` calls this on
  every flat `/v1/*` request, including requests that touch no data at all. A
  `nil` is never cached, and every write path that can change the row busts the
  cache; see that module's moduledoc for the full list and the reasoning.
  """
  @spec get_default_workspace() :: Workspace.t() | nil
  def get_default_workspace do
    DefaultScopeCache.fetch(:default_workspace, fn ->
      Repo.get_by(Workspace, is_default: true)
    end)
  end

  @doc """
  Get-or-create the instance-default Workspace and ESTABLISH it in the seat.

  The ONE writer that puts a workspace into the seat from application code (the
  bundle import's adopt branch is the other, and it transfers rather than
  establishes). Called by `Seeds.Shared.ensure_default_scope/0`, and through it
  by `mix frt.seed` and the support box's `SupportAdminTokenStep` re-mint.

  Idempotent and vacancy-tolerant in BOTH directions, because the support bracket
  produces each state on purpose:

    * seat held      → returns the holder untouched.
    * seat vacant, no `default`-slugged row → mints one and takes the seat.
    * seat vacant, a `default`-slugged row STILL PRESENT → adopts THAT row rather
      than trying to insert a second one, which would collide on
      `workspaces_slug_index`. This is the state a migration leaves behind if the
      backfill ran while the flag had been cleared, and the state an operator
      leaves by clearing the flag by hand.

  The seat is taken by a bare `Repo.update_all` on purpose: `is_default` is NOT
  cast by `Workspace.changeset/2` (see that field's comment), so there is no
  changeset path to it — which is the property that makes the seat unclaimable.
  """
  @spec establish_default_workspace!() :: Workspace.t()
  def establish_default_workspace! do
    case get_default_workspace() do
      %Workspace{} = ws ->
        ws

      nil ->
        ws =
          case Repo.get_by(Workspace, slug: @default_slug) do
            %Workspace{} = existing ->
              existing

            nil ->
              {:ok, minted} =
                create_workspace(%{slug: @default_slug, name: "Default Workspace"})

              minted
          end

        {1, _} =
          Repo.update_all(
            from(w in Workspace, where: w.id == ^ws.id),
            set: [is_default: true]
          )

        DefaultScopeCache.invalidate()
        %{ws | is_default: true}
    end
  end

  @doc """
  Returns the Default Project under the Default Workspace, or nil.

  ONE round-trip. This used to call `get_default_workspace/0` first and then
  `Repo.get_by(Project, workspace_id: ws_id, ...)`, which cost two queries for
  a single answer — and `Plugs.AssignDefaultScope` calls BOTH functions on
  every flat `/v1/*` request, so the workspace lookup was issued twice per
  request (three queries total for two rows). The join asks the same question
  in one statement: the project slugged `default` whose workspace is slugged
  `default`. Identical result for every input, including the pre-backfill DB
  where either row is absent and the answer stays `nil`.
  """
  @spec get_default_project() :: Project.t() | nil
  def get_default_project do
    DefaultScopeCache.fetch(:default_project, fn ->
      Repo.one(
        from(p in Project,
          join: w in Workspace,
          on: w.id == p.workspace_id,
          where: w.is_default and p.slug == ^@default_slug,
          select: p
        )
      )
    end)
  end

  @doc """
  The project a scope should resolve a dataset slug within, or `nil`.

  An EXPLICIT `:project_id` always wins. The seeded Default Project is the right
  answer ONLY when no workspace resolved — the legacy flat/Default path, whose
  behaviour is unchanged.

  A resolved workspace with NO project resolves THAT WORKSPACE'S OWN default
  project — the `"default"`-slugged project `create_workspace_with_owner/2`
  bootstraps into every workspace it mints — and `nil` when the workspace has
  none (task-362eccb409365b11).

  ## Why it is the workspace's OWN project, and never the seeded one

  `Plugs.AssignDefaultScope` DELIBERATELY declines to stamp the SEEDED Default
  Project for a non-Default workspace — its moduledoc: pairing workspace A with
  a Default-OWNED project means "every scoped read matches zero rows, and every
  scoped write stamps a `project_id` belonging to another tenant".
  `ScopeHelpers.put_scope/3` drops a nil scope entirely
  (`put_scope(opts, _key, nil), do: opts`), so `:project_id` arrives ABSENT
  rather than nil — which is why a `Keyword.get(opts, :project_id) ||
  default_project_id()` fallback silently re-created exactly that cross-tenant
  pairing. That hazard is a property of WHOSE project answers, not of answering
  at all: the lookup below is `workspace_id: workspace, slug: "default"`, so the
  project it returns is BY CONSTRUCTION inside the asking workspace and cannot
  be another tenant's.

  ## What returning `nil` here was costing

  The three consumers (`Media.put_scope_attrs/2`,
  `Media.Delivery.Search.resolve_dataset_id/2`,
  `Plugins.Media.Assets.resolve_dataset_id/2`) all feed `get_dataset/2`, which
  is a PER-PROJECT lookup. A `nil` project therefore made the dataset
  UNRESOLVABLE — unconditionally, for every token-bound non-Default workspace on
  every flat `/v1/media/*` route, since a token carries no project binding
  (`Auth.create_token/5` has no project argument) and
  `Plugs.DeriveWorkspaceFromToken` assigns only `:current_workspace`. Those
  callers then fell back to a caller-supplied `dataset` STRING, which is
  workspace-scoped but NOT project-scoped: two projects in one workspace each
  holding a dataset slugged `production` returned each other's media. The
  project rung of the scope ladder (`docs/contracts/tenancy.md`) collapsed.

  This is a NARROWING for reads and a STAMPING for writes, both inside one
  tenant. It is not a widening: nothing here can name a project outside the
  workspace the caller already resolved.

  ## The surviving `nil`

  A workspace with no `"default"`-slugged project (renamed, deleted, or created
  by `create_project/2` under some other slug) still answers `nil`, and the
  media callers keep their string fallback — which
  `Search.scope_media_to_dataset/3` now pins to `dataset_id IS NULL` so it can
  no longer swallow a sibling project's stamped rows. `nil` remains a legitimate
  answer, not an error; `Media.put_scope_attrs/2`'s first legit-nil arm
  (felix-w27-bl-media-dataset-swallow-mirror) is preserved by it.

  `:workspace_id` may be the `:shared_only` sentinel `ScopeHelpers` assigns when
  an HTTP request resolved no workspace; that is an unresolved workspace, so it
  takes the Default arm.
  """
  # @canonical capability:scope-project-resolution aka:default_project_id,project_id,dataset_id,scope_opts
  @spec scope_project_id(keyword()) :: binary() | nil
  def scope_project_id(opts) when is_list(opts) do
    case {Keyword.get(opts, :project_id), Keyword.get(opts, :workspace_id)} do
      {project_id, _workspace} when is_binary(project_id) -> project_id
      {_absent, workspace} when is_binary(workspace) -> workspace_default_project_id(workspace)
      {_absent, _unresolved} -> scope_default_project_id()
    end
  end

  # Every write that can change the Default Workspace / Default Project row —
  # or create a row that BECOMES one — funnels through here. Unconditional on
  # the result: busting after a failed write costs one cold read and cannot be
  # wrong, whereas deciding not to bust can.
  defp bust_default_scope(result) do
    DefaultScopeCache.invalidate()
    # …and the writing process's own request memo (dataset / project / schema
    # resolutions), so the rest of this request or Studio callback reads fresh.
    Barkpark.Content.WriteScope.reset_request_memo()
    # Every workspace write funnels here; a Studio socket memoizing this
    # workspace's plugin enablement forgets it (task-c8a87043cb286a2f).
    Barkpark.Plugins.Enablement.workspace_changed(result)
  end

  defp scope_default_project_id do
    case get_default_project() do
      %Project{id: id} -> id
      _ -> nil
    end
  end

  # The `"default"`-slugged project INSIDE `workspace_id`, or nil.
  #
  # Guarded on the `:binary_id` cast the same way `get_workspace_by_id/1` is: an
  # internal caller threading a non-UUID `:workspace_id` would otherwise raise
  # `Ecto.Query.CastError` → an opaque 400 on a read path (NOT `Ecto.CastError`,
  # which never fires on a binary_id bind). A malformed id matches no row → nil,
  # which is the pre-existing answer for that input.
  #
  # Uncached, deliberately. `DefaultScopeCache` memoises the ONE instance
  # singleton; a per-workspace cache would be a second invalidation surface
  # (every `create_project/2`, every workspace delete) for a `Repo.get_by` on
  # the `projects_workspace_id_slug_index` UNIQUE index — one index probe.
  # `Search.search/2` already resolves the dataset id ONCE per request and
  # threads it through `opts[:dataset_id]`, so a media search pays this once,
  # not once per facet.
  defp workspace_default_project_id(workspace_id) when is_binary(workspace_id) do
    case Repo.uuid_or_nil(workspace_id) do
      nil ->
        nil

      uuid ->
        case Repo.get_by(Project, workspace_id: uuid, slug: @default_project_slug) do
          %Project{id: id} -> id
          _ -> nil
        end
    end
  end

  @doc "Fetch a Workspace by its slug, or nil. A slug that is not text (`SlugText`) is nil, unread."
  @spec get_workspace_by_slug(String.t()) :: Workspace.t() | nil
  def get_workspace_by_slug(slug) when is_binary(slug) do
    if SlugText.text?(slug), do: Repo.get_by(Workspace, slug: slug)
  end

  @doc "Fetch a Workspace by its id, or nil. `nil` or malformed id returns nil."
  @spec get_workspace_by_id(binary() | nil) :: Workspace.t() | nil
  def get_workspace_by_id(nil), do: nil

  def get_workspace_by_id(id) when is_binary(id) do
    # Guard the :binary_id cast: a non-UUID id would raise Ecto.Query.CastError → 400
    # the moment a caller wires a raw :id path param in. A malformed id matches
    # no row → nil, matching the guarded siblings (auth, media, webhooks, …).
    case Repo.uuid_or_nil(id) do
      nil -> nil
      uuid -> Repo.get(Workspace, uuid)
    end
  end

  # ── Workspace theme (ts-w4e) ──────────────────────────────────────────────
  #
  # A workspace's THEME IDENTITY is one orthogonal switch of the theme system
  # (the other is light/dark mode, owned entirely client-side). It persists in
  # the `settings` jsonb bag under `"theme"` and is resolved server-side so the
  # reader / Studio / email stamp it with no flash and no client round-trip.
  #
  # The theme allowlist is the GENERATED theme list — `TokensGen.themes/0`, which
  # design/emit.mjs derives by looping `design/themes/*.json` (charter D33: adding
  # theme N+1 = one new file, and every generated surface — including this one —
  # grows by exactly one id). It is a COMPILE-TIME generated module, not a runtime
  # read of the asset files, so validation still never depends on shipped assets
  # being present; a workspace pinned to a since-removed theme degrades to the
  # default (workspace_theme/1), not a 500.
  #
  # The DEFAULT is neutral, ink on paper: what a workspace with no pick (and a
  # page outside any workspace) draws. The BASE is evergreen: the palette every
  # surface's bare `:root` declarations carry, so a page with no data-bp-theme
  # attribute draws it. The two differ, so the default is always stamped and
  # only the base is left to the bare declarations (BarkparkWeb.Layouts).
  @default_theme "neutral"
  @base_theme "evergreen"

  @doc "The theme ids the compiler knows (the picker's option list); one per generated theme."
  @spec known_themes() :: [String.t()]
  def known_themes,
    do: Enum.map(Barkpark.PortableDoc.Render.TokensGen.themes(), &Atom.to_string/1)

  @doc "The default theme id: what a workspace with no theme of its own draws (neutral)."
  @spec default_theme() :: String.t()
  def default_theme, do: @default_theme

  @doc "The base theme id: the bare `:root` palette every surface ships (evergreen)."
  @spec base_theme() :: String.t()
  def base_theme, do: @base_theme

  @doc """
  Resolve a workspace's theme id from its `settings` bag.

  Returns the stored `settings["theme"]` when it is a KNOWN theme id, else the
  default (`"neutral"`). Guards a `nil` workspace and a workspace whose
  `settings` is nil/not-a-map (a legacy row read before the column backfilled)
  → the default. A workspace that picked a theme keeps it; only a workspace
  with no pick moves to the default.
  """
  @spec workspace_theme(Workspace.t() | nil) :: String.t()
  def workspace_theme(%Workspace{settings: settings}) when is_map(settings) do
    # `known_themes/0` is a function call (a generated list), so the membership
    # test is a function-body check, not a module-attribute guard.
    case settings["theme"] do
      theme when is_binary(theme) -> if theme in known_themes(), do: theme, else: @default_theme
      _ -> @default_theme
    end
  end

  def workspace_theme(_), do: @default_theme

  @doc """
  Persist a workspace's theme id into its `settings` bag.

  Accepts a `%Workspace{}` struct or a workspace id binary. Rejects an unknown
  theme id with `{:error, :unknown_theme}` (the picker only offers known ids;
  this is the server-side gate against a forged value). Merges into the existing
  `settings` map so unrelated preferences are preserved. A missing/malformed id
  returns `{:error, :not_found}` without touching the DB.
  """
  @spec set_workspace_theme(Workspace.t() | binary(), String.t()) ::
          {:ok, Workspace.t()} | {:error, :unknown_theme | :not_found | Ecto.Changeset.t()}
  def set_workspace_theme(workspace_or_id, theme) when is_binary(theme) do
    # Theme membership is a generated-list check (known_themes/0), so it can no
    # longer live in a guard — validate first, then dispatch on the target shape.
    # Validating before the DB lookup preserves the old guard-first semantics:
    # an unknown theme is rejected without ever touching the row.
    if theme in known_themes() do
      do_set_workspace_theme(workspace_or_id, theme)
    else
      {:error, :unknown_theme}
    end
  end

  def set_workspace_theme(_workspace_or_id, _theme), do: {:error, :unknown_theme}

  defp do_set_workspace_theme(%Workspace{} = workspace, theme) do
    settings = Map.put(workspace.settings || %{}, "theme", theme)

    workspace
    |> Workspace.changeset(%{
      slug: workspace.slug,
      name: workspace.name,
      settings: settings
    })
    |> Repo.update()
    |> bust_default_scope()
  end

  defp do_set_workspace_theme(id, theme) when is_binary(id) do
    case get_workspace_by_id(id) do
      nil -> {:error, :not_found}
      %Workspace{} = workspace -> do_set_workspace_theme(workspace, theme)
    end
  end

  defp do_set_workspace_theme(_workspace_or_id, _theme), do: {:error, :not_found}

  # ── Workspace locale (Gyldendal parity E7) ─────────────────────────────────
  #
  # The language the Studio CHROME speaks for this workspace — Publish/History/
  # Generate/the error card/the desk row fallbacks — stored in the same
  # `settings` jsonb bag as `theme`, under `"locale"`. Schema-provided titles
  # and descriptions are never touched by this (they are the content owner's
  # words already). Values are BCP-47 the way Sanity's locale packages spell
  # them (`nb-NO`); the gettext directory spelling (`nb_NO`) is derived at the
  # seam (`BarkparkWeb.StudioLocale`). A workspace with no locale set renders
  # exactly as before: English.
  @default_locale "en"
  @known_locales ["en", "nb-NO"]

  @doc "The locales the Studio chrome ships translations for."
  @spec known_locales() :: [String.t()]
  def known_locales, do: @known_locales

  @doc "The baked-in default locale — the English chrome every surface shipped with."
  @spec default_locale() :: String.t()
  def default_locale, do: @default_locale

  @doc """
  Resolve a workspace's Studio locale from its `settings` bag.

  Returns `settings["locale"]` when it is a KNOWN locale, else the default
  (`"en"`). Guards a `nil` workspace and a nil/non-map `settings`.
  """
  @spec workspace_locale(Workspace.t() | nil) :: String.t()
  def workspace_locale(%Workspace{settings: settings}) when is_map(settings) do
    case settings["locale"] do
      locale when is_binary(locale) and locale in @known_locales -> locale
      _ -> @default_locale
    end
  end

  def workspace_locale(_), do: @default_locale

  @doc """
  Persist a workspace's Studio locale into its `settings` bag.

  Accepts a `%Workspace{}` or a workspace id. Rejects an unknown locale with
  `{:error, :unknown_locale}`; merges into `settings` so theme and plugin
  overrides survive. A missing/malformed id returns `{:error, :not_found}`.
  """
  @spec set_workspace_locale(Workspace.t() | binary(), String.t()) ::
          {:ok, Workspace.t()} | {:error, :unknown_locale | :not_found | Ecto.Changeset.t()}
  def set_workspace_locale(workspace_or_id, locale) when is_binary(locale) do
    if locale in @known_locales do
      do_set_workspace_locale(workspace_or_id, locale)
    else
      {:error, :unknown_locale}
    end
  end

  def set_workspace_locale(_workspace_or_id, _locale), do: {:error, :unknown_locale}

  defp do_set_workspace_locale(%Workspace{} = workspace, locale) do
    settings = Map.put(workspace.settings || %{}, "locale", locale)

    workspace
    |> Workspace.changeset(%{slug: workspace.slug, name: workspace.name, settings: settings})
    |> Repo.update()
    |> bust_default_scope()
  end

  defp do_set_workspace_locale(id, locale) when is_binary(id) do
    case get_workspace_by_id(id) do
      nil -> {:error, :not_found}
      %Workspace{} = workspace -> do_set_workspace_locale(workspace, locale)
    end
  end

  defp do_set_workspace_locale(_workspace_or_id, _locale), do: {:error, :not_found}

  # ── Workspace time zone (task-ecaaa898e346dc73) ────────────────────────────
  #
  # The IANA zone a workspace's editors read dates in (`"Europe/Oslo"`), under
  # `settings["time_zone"]`. A list preview's `|date` shows a date-time as the
  # day it is in this zone, as Sanity does for an editor in that zone. Unset,
  # each browser uses its own zone. The server checks the name's shape only;
  # `"$today"` reads the zone with the `tz` database (`Content.Today`).

  @time_zone_shape ~r/\A(?:UTC|[A-Z][A-Za-z_-]*(?:\/[A-Za-z0-9_+-]+){1,2})\z/

  @doc "True for a string shaped like an IANA zone name (`UTC`, `Europe/Oslo`)."
  @spec time_zone_name?(term()) :: boolean()
  def time_zone_name?(zone) when is_binary(zone), do: Regex.match?(@time_zone_shape, zone)
  def time_zone_name?(_), do: false

  @doc "A workspace's time zone from its `settings` bag, or nil when none is set."
  @spec workspace_time_zone(Workspace.t() | nil) :: String.t() | nil
  def workspace_time_zone(%Workspace{settings: %{"time_zone" => zone}}) do
    if time_zone_name?(zone), do: zone
  end

  def workspace_time_zone(_), do: nil

  @doc """
  Persist a workspace's time zone into its `settings` bag; nil clears it.
  Rejects a name not shaped like an IANA zone with `{:error, :invalid_time_zone}`.
  """
  @spec set_workspace_time_zone(Workspace.t() | binary(), String.t() | nil) ::
          {:ok, Workspace.t()}
          | {:error, :invalid_time_zone | :not_found | Ecto.Changeset.t()}
  def set_workspace_time_zone(workspace_or_id, zone) when is_nil(zone) or is_binary(zone) do
    if is_nil(zone) or time_zone_name?(zone),
      do: do_set_workspace_time_zone(workspace_or_id, zone),
      else: {:error, :invalid_time_zone}
  end

  def set_workspace_time_zone(_workspace_or_id, _zone), do: {:error, :invalid_time_zone}

  defp do_set_workspace_time_zone(%Workspace{} = workspace, zone) do
    settings =
      if zone,
        do: Map.put(workspace.settings || %{}, "time_zone", zone),
        else: Map.delete(workspace.settings || %{}, "time_zone")

    workspace
    |> Workspace.changeset(%{slug: workspace.slug, name: workspace.name, settings: settings})
    |> Repo.update()
    |> bust_default_scope()
  end

  defp do_set_workspace_time_zone(id, zone) when is_binary(id) do
    case get_workspace_by_id(id) do
      nil -> {:error, :not_found}
      %Workspace{} = workspace -> do_set_workspace_time_zone(workspace, zone)
    end
  end

  defp do_set_workspace_time_zone(_workspace_or_id, _zone), do: {:error, :not_found}

  # ── Workspace plugin enablement (ssp-w1-plugin-enablement) ────────────────
  #
  # The per-workspace SURFACING overrides for plugins live in the same
  # `settings` jsonb bag as `theme`, under the `"plugins"` key. These two
  # accessors mirror `workspace_theme/1` / `set_workspace_theme/2` exactly:
  # read guards a nil/legacy row to the empty map; write merges into `settings`
  # so the theme (and any other preference) is preserved. The resolution logic
  # — merging these overrides with each plugin's declaration defaults — lives in
  # `Barkpark.Plugins.Enablement.effective/1`, NOT here; this module only
  # persists and reads back the raw override map.

  @doc """
  Read a workspace's raw plugin-override map from its `settings` bag.

  Returns `settings["plugins"]` when it is a map, else `%{}`. Guards a `nil`
  workspace and a workspace whose `settings` is nil/not-a-map (a legacy row) →
  `%{}`. The map shape is
  `%{"<plugin>" => %{"enabled" => bool, "placement" => "main"|"plugins"|"top_menu"}}`;
  interpreting it against the plugin declarations is `Enablement.effective/1`'s job.
  """
  @spec workspace_plugin_settings(Workspace.t() | nil) :: map()
  def workspace_plugin_settings(%Workspace{settings: settings}) when is_map(settings) do
    case settings["plugins"] do
      plugins when is_map(plugins) -> plugins
      _ -> %{}
    end
  end

  def workspace_plugin_settings(_), do: %{}

  @doc """
  Persist a workspace's plugin-override map into its `settings` bag.

  Accepts a `%Workspace{}` struct or a workspace id binary. Merges into the
  existing `settings` map under the `"plugins"` key so the theme and unrelated
  preferences are preserved. A non-map `plugins` value returns
  `{:error, :invalid_plugins}` without touching the DB; a missing workspace
  returns `{:error, :not_found}`.
  """
  @spec set_workspace_plugin_settings(Workspace.t() | binary(), map()) ::
          {:ok, Workspace.t()} | {:error, :invalid_plugins | :not_found | Ecto.Changeset.t()}
  def set_workspace_plugin_settings(workspace_or_id, plugins) when is_map(plugins) do
    do_set_workspace_plugin_settings(workspace_or_id, plugins)
  end

  def set_workspace_plugin_settings(_workspace_or_id, _plugins), do: {:error, :invalid_plugins}

  defp do_set_workspace_plugin_settings(%Workspace{} = workspace, plugins) do
    settings = Map.put(workspace.settings || %{}, "plugins", plugins)

    workspace
    |> Workspace.changeset(%{
      slug: workspace.slug,
      name: workspace.name,
      settings: settings
    })
    |> Repo.update()
    |> bust_default_scope()
  end

  defp do_set_workspace_plugin_settings(id, plugins) when is_binary(id) do
    case get_workspace_by_id(id) do
      nil -> {:error, :not_found}
      %Workspace{} = workspace -> do_set_workspace_plugin_settings(workspace, plugins)
    end
  end

  defp do_set_workspace_plugin_settings(_workspace_or_id, _plugins), do: {:error, :not_found}

  # ── Workspace chat settings (connectors D205 — per-workspace execution profile) ──
  #
  # The per-workspace CHAT preferences live in the same `settings` jsonb bag as
  # `theme` and `plugins`, under the `"chat"` key. These two accessors mirror
  # `workspace_plugin_settings/1` / `set_workspace_plugin_settings/2` exactly:
  # read guards a nil/legacy row to the empty map; write merges into `settings`
  # so the theme, plugin overrides, and any other preference are preserved.
  # Interpreting `"execution_profile"` (`"cloud" | "self_hosted"`; anything else
  # counts as unset → the global config → :self_hosted, fail-safe) is
  # `BarkparkWeb.Studio.ClaudeChat`'s job — this module only persists and reads
  # back the raw map.

  @doc """
  Read a workspace's raw chat-settings map from its `settings` bag.

  Returns `settings["chat"]` when it is a map, else `%{}`. Guards a `nil`
  workspace and a workspace whose `settings` is nil/not-a-map (a legacy row) →
  `%{}`. The map shape is `%{"execution_profile" => "cloud" | "self_hosted"}`;
  interpreting it against the global execution-profile config is
  `BarkparkWeb.Studio.ClaudeChat`'s job.
  """
  @spec workspace_chat_settings(Workspace.t() | nil) :: map()
  def workspace_chat_settings(%Workspace{settings: settings}) when is_map(settings) do
    case settings["chat"] do
      chat when is_map(chat) -> chat
      _ -> %{}
    end
  end

  def workspace_chat_settings(_), do: %{}

  @doc """
  Persist a workspace's chat-settings map into its `settings` bag.

  Accepts a `%Workspace{}` struct or a workspace id binary. Merges into the
  existing `settings` map under the `"chat"` key so the theme and unrelated
  preferences are preserved. A non-map `chat` value returns
  `{:error, :invalid_chat_settings}` without touching the DB; a missing
  workspace returns `{:error, :not_found}`.
  """
  @spec set_workspace_chat_settings(Workspace.t() | binary(), map()) ::
          {:ok, Workspace.t()}
          | {:error, :invalid_chat_settings | :not_found | Ecto.Changeset.t()}
  def set_workspace_chat_settings(workspace_or_id, chat) when is_map(chat) do
    do_set_workspace_chat_settings(workspace_or_id, chat)
  end

  def set_workspace_chat_settings(_workspace_or_id, _chat), do: {:error, :invalid_chat_settings}

  defp do_set_workspace_chat_settings(%Workspace{} = workspace, chat) do
    settings = Map.put(workspace.settings || %{}, "chat", chat)

    workspace
    |> Workspace.changeset(%{
      slug: workspace.slug,
      name: workspace.name,
      settings: settings
    })
    |> Repo.update()
    |> bust_default_scope()
  end

  defp do_set_workspace_chat_settings(id, chat) when is_binary(id) do
    case get_workspace_by_id(id) do
      nil -> {:error, :not_found}
      %Workspace{} = workspace -> do_set_workspace_chat_settings(workspace, chat)
    end
  end

  defp do_set_workspace_chat_settings(_workspace_or_id, _chat), do: {:error, :not_found}

  # ── Pull provenance (PDS-D15/PDS-D16 — where pulled data came from) ────────────
  #
  # A dataset pulled from another server (`bp dev pull`) records WHERE it came
  # from, in the same `settings` jsonb bag as `theme` / `plugins` / `chat`,
  # under the `"pull_provenance"` key. Zero migration.
  #
  # Unlike those three this bag is TWO levels deep — keyed by DATASET SLUG —
  # because one workspace holds sibling datasets that are pulled independently
  # and must never clobber each other's stamp:
  #
  #     settings["pull_provenance"]["production"] =>
  #       %{"source_server" => …, "source_workspace" => …, "source_dataset" => …,
  #         "exported_at" => …, "profile" => …, "pulled_at" => …}
  #
  # The stamp is also the KEY the boot-time plugin bootstrap guard reads
  # (`Barkpark.Plugins.Bootstrap`): a schema row living in a stamped
  # (workspace, dataset) slot is pulled data, so bootstrap logs drift instead of
  # overwriting it.

  @doc """
  Read the pull-provenance stamp for one dataset slug of a workspace.

  Returns the stored map when this workspace carries a stamp for `dataset_slug`,
  else `%{}`. Guards a `nil` workspace, a workspace whose `settings` is
  nil/not-a-map (a legacy row read before the column backfilled), a
  non-map `"pull_provenance"` bag and a non-binary slug — every one degrades to
  `%{}` rather than raising, because this read sits on the boot path.
  """
  @spec pull_provenance(Workspace.t() | nil, binary() | nil) :: map()
  def pull_provenance(%Workspace{settings: settings}, dataset_slug)
      when is_map(settings) and is_binary(dataset_slug) do
    with bag when is_map(bag) <- settings["pull_provenance"],
         stamp when is_map(stamp) <- bag[dataset_slug] do
      stamp
    else
      _ -> %{}
    end
  end

  def pull_provenance(_workspace, _dataset_slug), do: %{}

  @doc """
  Read the whole pull-provenance bag of a workspace (`%{slug => stamp}`).

  Same guards as `pull_provenance/2` → `%{}` on anything unexpected.
  """
  @spec pull_provenance(Workspace.t() | nil) :: map()
  def pull_provenance(%Workspace{settings: settings}) when is_map(settings) do
    case settings["pull_provenance"] do
      bag when is_map(bag) -> bag
      _ -> %{}
    end
  end

  def pull_provenance(_workspace), do: %{}

  # ─── The pull-provenance guard predicate (PDS-D21/PDS-D22, PDS-D125/PDS-D126) ──────
  #
  # ONE home, TWO boot-time writers. `Plugins.Bootstrap.upsert_one/3` walks the
  # plugin registry; `Content.TagRegistry.register_attrs!/2` writes the core
  # `tag` schema straight through, outside that walk and outside
  # `SchemaBootstrap`'s rescue. Both land on `Content.upsert_schema/2`, which
  # reads first and UPDATES in place, so both can clobber a pulled row — and
  # they clobber DIFFERENT column sets, because `Ecto.Changeset.cast/3` only
  # touches keys PRESENT in the attrs map (Bootstrap builds attrs from
  # `Map.from_struct` and reverts eight; TagRegistry declares five keys and
  # reverts four). The write-shape differs; the question "is the row this
  # upsert would match pulled data?" does not. It is answered exactly once,
  # here, and a second copy of it would be the fork the canonical-impl doctrine
  # exists to prevent.
  #
  # WHAT THE READ ACTUALLY MATCHES. `Content.get_schema/3` on empty opts narrows
  # to the DEFAULT project's dataset_id (`resolve_read_dataset_id` →
  # `read_default_project_id([])`), so this is DEFAULT-DATASET-SLOT matching:
  # a properly-backfilled FOREIGN row is never matched, a row sitting in the
  # Default slot is. Post-PDS-D9 the Default slot IS the pulled workspace.
  #
  # WHAT CALLERS DO WITH IT IS THEIR OWN CONTRACT. This predicate answers a
  # question; it does not decide the skip. Bootstrap skips the whole upsert
  # (insert included — its rows are plugin-declared and a missing one is
  # log-and-continue). TagRegistry skips the UPDATE only and still inserts when
  # absent, because PDS-D12 puts it outside the boot rescue precisely so a
  # missing core `tag` schema fails the boot closed rather than booting a system
  # whose publish wall can resolve nothing (PDS-D126).

  @doc """
  The schema row a boot-time upsert of `name`/`dataset` would MATCH, when that
  row is pull-provenance-stamped data — else `nil`.

  Returns the `%Barkpark.Content.SchemaDefinition{}` itself (not a boolean) so a
  caller that wants to return the surviving row can do so without a second read;
  `pulled_schema_row?/2` is the boolean face of the same answer.

  A row counts as pulled when it exists, carries a `workspace_id`, and that
  workspace carries a non-empty `pull_provenance` stamp for the row's own
  dataset SLUG (a stamp on a sibling dataset does NOT cover this one).

  Fail-OPEN by design: any raise from the read degrades to `nil` (= "not
  pulled", proceed unguarded). This sits on the boot path, so the guard's own
  read must never be what breaks a boot — losing the guard is recoverable, a
  boot loop is not.
  """
  @spec pulled_schema_row(term(), term()) :: Content.SchemaDefinition.t() | nil
  # @canonical capability:pull-provenance-schema-guard aka:pulled_row,provenance_covered,clobber guard,schema bootstrap guard
  def pulled_schema_row(name, dataset) when is_binary(name) and is_binary(dataset) do
    case Content.get_schema(name, dataset) do
      {:ok, %Content.SchemaDefinition{} = existing} ->
        if provenance_covered?(existing, dataset), do: existing, else: nil

      _ ->
        nil
    end
  rescue
    e ->
      Logger.warning(
        "Tenancy.pulled_schema_row: pull-provenance guard read failed for " <>
          "#{inspect(name)}/#{inspect(dataset)} — proceeding unguarded: #{Exception.message(e)}"
      )

      nil
  end

  def pulled_schema_row(_name, _dataset), do: nil

  @doc """
  Boolean face of `pulled_schema_row/2`: does a boot-time upsert of
  `name`/`dataset` match a pull-provenance-stamped row?

  TWO first-argument shapes, ONE answer. Handed a NAME it resolves the row the
  boot-time upsert would match — the DEFAULT-dataset-slot read documented above.
  Handed a `%Content.SchemaDefinition{}` it answers about THAT row, which is how
  a SCOPED caller asks the same question: `mix barkpark.workspace.provision_schemas`
  already holds the target-scope row it is about to overwrite, and re-resolving
  it by name here would silently answer about the Default slot instead of the
  target workspace. Both shapes share `provenance_covered?/2`; there is no
  second copy of the predicate.
  """
  @spec pulled_schema_row?(term(), term()) :: boolean()
  def pulled_schema_row?(%Content.SchemaDefinition{} = row, dataset) when is_binary(dataset) do
    provenance_covered?(row, dataset)
  rescue
    e ->
      Logger.warning(
        "Tenancy.pulled_schema_row?: pull-provenance read failed for row " <>
          "#{inspect(row.name)}/#{inspect(dataset)} — proceeding unguarded: #{Exception.message(e)}"
      )

      false
  end

  def pulled_schema_row?(name, dataset), do: not is_nil(pulled_schema_row(name, dataset))

  defp provenance_covered?(%Content.SchemaDefinition{workspace_id: nil}, _dataset), do: false

  defp provenance_covered?(%Content.SchemaDefinition{} = existing, dataset) do
    # The row's own `dataset` STRING is the dataset SLUG the stamp is keyed by.
    slug = existing.dataset || dataset

    existing.workspace_id
    |> get_workspace_by_id()
    |> pull_provenance(slug)
    |> map_size()
    |> Kernel.>(0)
  end

  @doc """
  Persist the pull-provenance stamp for ONE dataset slug of a workspace.

  Accepts a `%Workspace{}` struct or a workspace id binary. Merges into the
  existing `settings` map under `"pull_provenance"` and, INSIDE that, under
  `dataset_slug` — so the theme, plugin overrides, chat prefs AND every sibling
  dataset's stamp survive. A non-map `provenance` or a non-binary slug returns
  `{:error, :invalid_provenance}` without touching the DB; a missing workspace
  returns `{:error, :not_found}`.

  CLEARING a stamp is writing an EMPTY map: `set_pull_provenance(ws, slug, %{})`.
  That is the supported escape hatch out of the `Plugins.Bootstrap` guard — a
  stamped slot never takes a plugin schema update again, so the operator needs a
  way back. It is pinned by `bootstrap_guard_test.exs` ("CLEARING the stamp is a
  real escape hatch"). There is no CLI/HTTP surface for it yet
  (`pds-bl-clear-pull-provenance`); a remote console is the only front door.

  BOTH DIRECTIONS ARE AUDIT-VISIBLE (`pds-bl-clear-pull-provenance` c2). Every
  successful write appends one `plugin_settings` row to the tamper-evident
  `audit_events` chain — `pull_provenance_set` when the map carries keys,
  `pull_provenance_cleared` when it is empty — carrying the workspace id, the
  dataset slug, and the provenance key names (never values). A matching
  `Logger.info` names the same three facts for an operator watching the log.
  A CLEAR is the mutation that hands local plugin authority back, so it must
  never be a silent state change.

  Best-effort, same contract as `Webhooks`' audit hook: the emit result is
  discarded and an infra raise/throw is swallowed, so an audit hiccup can never
  fail a settings write that already committed. It is emitted AFTER the update,
  outside any transaction this function opens — callers must not wrap it in one
  (see `Barkpark.Audit.emit/1`: a failed emit dooms an ENCLOSING transaction).
  """
  @spec set_pull_provenance(Workspace.t() | binary(), binary(), map()) ::
          {:ok, Workspace.t()}
          | {:error, :invalid_provenance | :not_found | Ecto.Changeset.t()}
  def set_pull_provenance(workspace_or_id, dataset_slug, provenance)
      when is_binary(dataset_slug) and is_map(provenance) do
    do_set_pull_provenance(workspace_or_id, dataset_slug, provenance)
  end

  def set_pull_provenance(_workspace_or_id, _dataset_slug, _provenance),
    do: {:error, :invalid_provenance}

  defp do_set_pull_provenance(%Workspace{} = workspace, dataset_slug, provenance) do
    bag = pull_provenance(workspace)

    settings =
      Map.put(
        workspace.settings || %{},
        "pull_provenance",
        Map.put(bag, dataset_slug, provenance)
      )

    workspace
    |> Workspace.changeset(%{
      slug: workspace.slug,
      name: workspace.name,
      settings: settings
    })
    |> Repo.update()
    |> bust_default_scope()
    |> audit_pull_provenance(workspace, dataset_slug, provenance)
  end

  defp do_set_pull_provenance(id, dataset_slug, provenance) when is_binary(id) do
    case get_workspace_by_id(id) do
      nil -> {:error, :not_found}
      %Workspace{} = workspace -> do_set_pull_provenance(workspace, dataset_slug, provenance)
    end
  end

  defp do_set_pull_provenance(_workspace_or_id, _dataset_slug, _provenance),
    do: {:error, :not_found}

  # One audit row + one log line per SUCCESSFUL provenance write. A failed
  # update audits nothing — there is no state change to record.
  defp audit_pull_provenance({:ok, %Workspace{} = updated} = result, workspace, slug, provenance) do
    cleared? = map_size(provenance) == 0
    action = if cleared?, do: "pull_provenance_cleared", else: "pull_provenance_set"
    keys = provenance |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort()

    Logger.info(
      "Tenancy.set_pull_provenance: #{action} for workspace #{inspect(workspace.slug)} " <>
        "(#{updated.id}) dataset #{inspect(slug)}; provenance keys: #{inspect(keys)}"
    )

    Barkpark.Audit.emit(%{
      category: "plugin_settings",
      action: action,
      subject: updated.id,
      workspace_id: updated.id,
      metadata: %{
        "workspace_slug" => workspace.slug,
        "dataset" => slug,
        "cleared" => cleared?,
        "provenance_keys" => keys
      }
    })

    result
  rescue
    _ -> result
  catch
    _, _ -> result
  end

  defp audit_pull_provenance(result, _workspace, _slug, _provenance), do: result

  @doc "Fetch a Project by its id, or nil. `nil` or malformed id returns nil."
  @spec get_project_by_id(binary() | nil) :: Project.t() | nil
  def get_project_by_id(nil), do: nil

  def get_project_by_id(id) when is_binary(id) do
    case Repo.uuid_or_nil(id) do
      nil -> nil
      uuid -> Repo.get(Project, uuid)
    end
  end

  @doc """
  Resolve the `{workspace_slug, project_slug}` pair for a record carrying
  `workspace_id` / `project_id` columns (a Document, Webhook, …). Falls back
  to the default slug (`"default"`) when an id is `nil` (pre-tenancy /
  unscoped) or when the row no longer exists — keeping the emitted sync-tag
  namespace well-formed in every path.
  """
  @spec resolve_scope_slugs(binary() | nil, binary() | nil) :: {String.t(), String.t()}
  def resolve_scope_slugs(workspace_id, project_id) do
    ws_slug =
      case get_workspace_by_id(workspace_id) do
        %Workspace{slug: slug} -> slug
        nil -> @default_slug
      end

    project_slug =
      case get_project_by_id(project_id) do
        %Project{slug: slug} -> slug
        nil -> @default_slug
      end

    {ws_slug, project_slug}
  end

  @doc """
  Fetch a Project by its Workspace slug + Project slug. Returns nil when
  either the Workspace or the Project is absent, or a slug is not text.
  """
  @spec get_project(String.t(), String.t()) :: Project.t() | nil
  def get_project(ws_slug, project_slug)
      when is_binary(ws_slug) and is_binary(project_slug) do
    query =
      from p in Project,
        join: w in Workspace,
        on: p.workspace_id == w.id,
        where: w.slug == ^ws_slug and p.slug == ^project_slug

    if SlugText.text?(ws_slug) and SlugText.text?(project_slug), do: Repo.one(query)
  end

  @doc "List all Workspaces, ordered by slug."
  @spec list_workspaces() :: [Workspace.t()]
  def list_workspaces do
    Repo.all(from w in Workspace, order_by: w.slug)
  end

  @doc """
  True when MORE THAN ONE workspace exists — i.e. the install is multi-tenant.

  The content-edge projection write path uses this to decide whether a doc with
  an UNRESOLVABLE workspace may have its edges materialised globally. In a
  single-tenant install (zero/one workspace) a nil workspace is the documented
  legacy back-compat row, so a global edge is correct. In a MULTI-tenant install
  a nil workspace must FAIL CLOSED (mirror `Scope.scope_to_workspace/3`): a
  globally-resolved slug can collide with another tenant's same-slug doc and
  durably store a cross-tenant `content_edges` row. Cheap: a single bounded
  COUNT (`LIMIT 2`) — never returns true on a fresh single-workspace seed.
  """
  @spec multi_tenant?() :: boolean()
  def multi_tenant? do
    Repo.aggregate(from(w in Workspace, limit: 2), :count, :id) > 1
  rescue
    # A read failure (no DB, mid-migration) must never crash a projection
    # lifecycle hook. Degrade to the SAFE multi-tenant posture: fail closed.
    _ -> true
  end

  @doc """
  List the Workspaces a principal is a MEMBER of, ordered by slug.

  RELOCATED (`task-e7571b83f9a101fd`): the query itself now lives in
  `Barkpark.Tenancy.Auth.list_workspaces_for/1`, the chokepoint that owns the
  `(principal_id, workspace_id, principal_type)` membership keying. This is a
  pure delegation kept for the existing `barkpark_web` call sites — it adds no
  normalisation, no filtering and no clause of its own, so totality and the
  fail-closed posture are exactly `Tenancy.Auth`'s. Read the contract, the
  totality rules and the fail-open shape this must NOT become there.
  """
  @spec list_workspaces_for(User.t() | ApiToken.t() | binary() | nil) :: [Workspace.t()]
  defdelegate list_workspaces_for(principal), to: TenancyAuth

  @doc "List all Projects under a Workspace (accepts a struct or a workspace id)."
  @spec list_projects(Workspace.t() | binary()) :: [Project.t()]
  def list_projects(%Workspace{id: ws_id}), do: list_projects(ws_id)

  def list_projects(ws_id) when is_binary(ws_id) do
    # Order the canonical `default`-slug project FIRST, then the rest
    # alphabetically. This makes every consumer that takes the first project
    # (web's `projects[0]` from `listProjects`, the switcher, studio mount via
    # `initial_project/1`) resolve the same canonical default. The boolean
    # `slug = 'default'` sorts DESC (true before false), then `slug` ASC.
    Repo.all(
      from p in Project,
        where: p.workspace_id == ^ws_id,
        order_by: [desc: fragment("? = 'default'", p.slug), asc: p.slug]
    )
  end

  @doc "Create a Workspace from attrs."
  @spec create_workspace(map()) :: {:ok, Workspace.t()} | {:error, Ecto.Changeset.t()}
  def create_workspace(attrs) do
    %Workspace{}
    |> Workspace.changeset(attrs)
    |> Repo.insert()
    |> bust_default_scope()
  end

  @doc """
  Create a Project under the given Workspace (struct or id). The workspace_id
  in `attrs` is overridden by the resolved workspace.
  """
  @spec create_project(Workspace.t() | binary(), map()) ::
          {:ok, Project.t()} | {:error, Ecto.Changeset.t()}
  def create_project(%Workspace{id: ws_id}, attrs), do: create_project(ws_id, attrs)

  def create_project(ws_id, attrs) when is_binary(ws_id) do
    %Project{}
    |> Project.changeset(Map.put(attrs, :workspace_id, ws_id))
    |> Repo.insert()
    |> bust_default_scope()
  end

  @doc """
  Bootstrap a brand-new, immediately-usable Workspace for the creating token,
  atomically (single `Repo.transaction`):

    1. the Workspace itself,
    2. a Membership binding the api_token as `"owner"`,
    3. a Default Project, and
    4. a "production" Dataset under that project.

  `attrs` carries `:name` (required) and an optional `:slug` — when the slug is
  absent it is derived from the name (`slugify/1`). `owner_token` is the
  authenticated `%ApiToken{}` (or its id) calling POST /api/workspaces.

  Returns `{:ok, workspace}` with the freshly-created Default Project
  preloaded under `workspace.projects` (and the Dataset under that project's
  `:datasets`) so the controller can render them without a reload, or
  `{:error, changeset}`. A duplicate workspace slug surfaces as a clean
  changeset error on the unique constraint.
  """
  @spec create_workspace_with_owner(map(), User.t() | ApiToken.t() | binary()) ::
          {:ok, Workspace.t()} | {:error, Ecto.Changeset.t()}
  def create_workspace_with_owner(attrs, %ApiToken{id: principal_id} = token),
    do:
      do_create_workspace_with_owner(
        attrs,
        principal_id,
        "api_token",
        resolvable_owner_user_id(token)
      )

  # A User creator gets a `principal_type: "user"` owner-membership row, so
  # `authorize(%User{}, workspace, …)` can see the grant — otherwise the creator
  # would be locked out of the workspace they just made. Kept SEPARATE from the
  # raw-binary head (pinned to "api_token"); a bare id carries no kind.
  def create_workspace_with_owner(attrs, %User{id: principal_id}) when is_binary(principal_id),
    do: do_create_workspace_with_owner(attrs, principal_id, "user", nil)

  def create_workspace_with_owner(attrs, principal_id) when is_binary(principal_id),
    do: do_create_workspace_with_owner(attrs, principal_id, "api_token", nil)

  # `co_owner_user_id` is the HUMAN behind an owning api_token, when there is
  # one — see `resolvable_owner_user_id/1`. It gets a SECOND owner-membership
  # row typed "user" in the same transaction, so the person who created the
  # workspace over HTTP is a member of it. nil (a CI/bootstrap token with no
  # human, or a user/bare-id creator) writes exactly one row, as before.
  defp do_create_workspace_with_owner(attrs, principal_id, principal_type, co_owner_user_id)
       when is_binary(principal_id) and is_binary(principal_type) do
    ws_attrs = put_derived_slug(attrs)

    if default_singleton_slug?(slug_value(ws_attrs)) do
      {:error, singleton_slug_error(ws_attrs)}
    else
      do_create_owned_workspace(ws_attrs, principal_id, principal_type, co_owner_user_id)
    end
  end

  @doc """
  True when `slug` is THE instance-default singleton slug — the one
  `get_default_workspace/0` resolves, and the one `singleton_slug_error/1`
  refuses a principal from claiming.

  EXPORTED so a SECOND write path can consult the rule instead of restating it
  (task-545166efceb1bc91). `WorkspaceBundle`'s import restores the root
  `workspaces` row by raw `COPY`, which reaches neither this module's guard nor
  `Workspace.changeset/2` — it asks HERE rather than comparing against its own
  copy of the string, so a change to the singleton's identity moves both
  chokepoints at once.
  """
  @spec default_singleton_slug?(term()) :: boolean()
  def default_singleton_slug?(slug), do: slug == @default_slug

  @doc """
  Every workspace slug a PRINCIPAL may never end up holding: the
  instance-default singleton (`default_singleton_slug?/1`) plus
  `Workspace.reserved_slugs/0` — the routing-prefix list
  `Workspace.changeset/2` enforces with `validate_exclusion`.

  ONE list, two enforcement points. The changeset owns the ordinary create/
  update path; `WorkspaceBundle`'s raw-`COPY` import consults this to close the
  same door on the path a changeset never sees. Composed, never copied.
  """
  @spec reserved_workspace_slugs() :: [String.t()]
  def reserved_workspace_slugs, do: [@default_slug | Workspace.reserved_slugs()]

  @doc "True when `slug` is in `reserved_workspace_slugs/0`."
  @spec reserved_workspace_slug?(term()) :: boolean()
  def reserved_workspace_slug?(slug) when is_binary(slug),
    do: slug in reserved_workspace_slugs()

  def reserved_workspace_slug?(_other), do: false

  # ── Instance-singleton seat guard (task-94a6ed8ced1fc547) ───────────────────
  #
  # HISTORICAL FRAMING, kept because it explains the guard's PLACEMENT. When this
  # guard was written, `get_default_workspace/0` identified a security-relevant
  # SINGLETON by a mutable string — `Repo.get_by(Workspace, slug: @default_slug)`.
  # It no longer does (task-566dc5be4871353b, 2026-09-09: the seat is
  # `workspaces.is_default`, uncast and partial-unique), so holding the slug no
  # longer takes the seat and this guard is now DEFENCE IN DEPTH rather than the
  # wall. It stays: the `default` slug remains reserved, `get_default_project/0`
  # still keys the PROJECT on it, and a principal minting a workspace under the
  # instance's own reserved name is a confusion worth refusing on its own terms.
  # Read the rest of this block as the reason the chokepoint is here rather than
  # in a controller. Back then: whoever held
  # that slug IS the instance default: `AssignDefaultScope` binds every flat
  # route to it, and `Content.WriteScope.resolve_write_scope/1` stamps an
  # UNSCOPED WRITE with it. So while the seat is vacant, taking the slug takes
  # the seat, and an unscoped write lands in the claimant's workspace.
  #
  # The seat goes vacant in NORMAL operation, not only via a destructive admin
  # action: `SupportResetDefaultWorkspaceStep` deletes it and the following
  # `SupportAdminTokenStep` re-mints it — the seat is vacant BETWEEN the two, and
  # the bracket tolerates an absent workspace so re-runs converge.
  #
  # GUARDED HERE — after `put_derived_slug/1`, on the ONE chokepoint every
  # ownership-claiming path funnels through — because the slug is DERIVED as
  # often as it is typed. `slugify("Default") == "default"`, so three of the four
  # claim paths never send a `slug` field at all:
  #
  #   * POST /api/workspaces {"slug":"default"}              explicit
  #   * POST /api/workspaces {"name":"Default"}              derived
  #   * Studio create-workspace (live/studio/.../scope.ex)   derived
  #   * studio_chrome.ex                                     derived
  #
  # A controller-level check on `params["slug"]` sees only the first.
  #
  # `create_workspace/1` is deliberately NOT guarded: it is the INTERNAL creator
  # that legitimately mints the singleton (`Seeds.Shared.ensure_default_scope/0`,
  # `mix frt.seed`), and it is how the support bracket recovers. The line this
  # guard draws is exactly "a PRINCIPAL is claiming ownership of a new
  # workspace" — which must never yield the singleton — versus "the SYSTEM is
  # establishing its own default".
  #
  # The refusal is a CHANGESET error, so it surfaces as the same 422 a duplicate
  # slug already produces: the Studio handlers' existing `{:error, changeset}`
  # branches and the support box's `case "$code" in 2*|409|422)` tolerance both
  # keep working untouched.
  #
  # THE RESIDUE IS DISCHARGED (task-566dc5be4871353b). It used to read: renaming a
  # workspace INTO the slug bypasses this, since `Workspace.changeset/2` casts
  # `:slug` — unreachable today (no `update_workspace/2`, no HTTP update route)
  # but permitted by the changeset, so any fix framed as "you cannot delete the
  # Default" was incomplete by construction. That end state has now landed: the
  # singleton is no longer identified by a claimable string at all. A rename into
  # or out of `default` moves NOTHING, because the seat is `is_default`, which no
  # changeset casts — so the door stays shut for the `update_workspace/2` nobody
  # has written yet.
  defp singleton_slug_error(attrs) do
    %Workspace{}
    |> Workspace.changeset(attrs)
    |> Ecto.Changeset.add_error(
      :slug,
      "is reserved for the instance default workspace and cannot be claimed"
    )
    |> Map.put(:action, :insert)
  end

  defp do_create_owned_workspace(ws_attrs, principal_id, principal_type, co_owner_user_id) do
    DefaultScopeCache.transaction(fn ->
      with {:ok, workspace} <- create_workspace(ws_attrs),
           {:ok, _membership} <-
             TenancyAuth.create_membership(workspace.id, principal_id, "owner", principal_type),
           {:ok, _user_membership} <-
             maybe_create_user_owner_membership(workspace.id, co_owner_user_id),
           {:ok, project} <-
             create_project(workspace, %{
               slug: @default_project_slug,
               name: @default_project_name
             }),
           {:ok, dataset} <-
             create_dataset(project, %{
               slug: @production_dataset_slug,
               name: @production_dataset_slug
             }) do
        _ = dataset
        %{workspace | projects: [project]}
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  # The user principal an owning api_token stands for, or nil.
  #
  # Mirrors `BarkparkWeb.Plugs.ResolveTokenOwner`: a token with a non-nil
  # `owner_user_id` naming a LOADABLE user resolves to that user; a NULL
  # `owner_user_id` or a dangling FK resolves to nil. CONDITIONAL by
  # construction — a CI/bootstrap token legitimately has no human, and a
  # NULL/placeholder membership row is never written.
  #
  # The plug's precedence rule (a live account session always outranks a
  # token's owner) does not apply here: `POST /api/workspaces` rides
  # `[:api, :require_token]`, which resolves no session and assigns no
  # `:current_user`, so the token's owner is the only human on the request.
  defp resolvable_owner_user_id(%ApiToken{owner_user_id: owner_id}) when is_binary(owner_id) do
    case Repo.get(User, owner_id) do
      %User{id: id} -> id
      _ -> nil
    end
  end

  defp resolvable_owner_user_id(%ApiToken{}), do: nil

  defp maybe_create_user_owner_membership(_workspace_id, nil), do: {:ok, nil}

  defp maybe_create_user_owner_membership(workspace_id, user_id) when is_binary(user_id),
    do: TenancyAuth.create_membership(workspace_id, user_id, "owner", "user")

  @doc """
  Grant the HUMAN owner of an owning api_token a matching `"user"`-typed owner
  membership on every workspace that has an api_token owner-membership and no
  user-typed membership for that same human yet — the backfill for every
  workspace created before `create_workspace_with_owner/2` bound the creator.

  Those workspaces are unreachable for their creator as a `%User{}`
  (`member?/2` false, `list_workspaces_for/1` empty) and there is no membership
  verb anywhere in the product, so the state cannot be repaired by using
  Barkpark — only by this.

  IDEMPOTENT: the unique index on
  `(workspace_id, principal_type, principal_id)` makes a re-run a no-op, and
  rows that already exist are skipped before insert, so a second run reports
  `granted: 0`.

  HONEST ABOUT WHAT IT COULD NOT DO: returns
  `%{granted: [...], unresolved: [...]}` where `granted` carries
  `{workspace_id, user_id}` for every row written and `unresolved` carries
  `{workspace_id, reason}` for every api_token-owned workspace left without a
  human — `:no_owner_user` (the owning token has a NULL `owner_user_id`),
  `:dangling_owner_user`, or `:insert_failed`. An unresolved workspace is NOT a
  failure: a CI/bootstrap token has no human by design.

  `:dangling_owner_user` is a fail-closed arm, not an expected outcome — the FK
  is `on_delete: :nilify_all` (migration 20260708130000), so deleting a user
  NULLs the column rather than orphaning it. It mirrors `ResolveTokenOwner`,
  which likewise refuses to invent a user it cannot load.
  """
  @spec backfill_user_owner_memberships() :: %{
          granted: [{binary(), binary()}],
          unresolved: [{binary(), atom()}]
        }
  def backfill_user_owner_memberships do
    token_owned =
      Repo.all(
        from m in Membership,
          join: t in ApiToken,
          on: t.id == m.principal_id,
          where: m.principal_type == "api_token" and m.role == "owner",
          select: {m.workspace_id, t.owner_user_id}
      )

    token_owned
    |> Enum.reduce(%{granted: [], unresolved: []}, fn {ws_id, owner_user_id}, acc ->
      # Prepend + reverse at the end: `acc.list ++ [x]` walks the whole
      # accumulator on every workspace, and this runs over EVERY owner
      # membership row on the box.
      case backfill_one(ws_id, owner_user_id) do
        {:granted, user_id} -> %{acc | granted: [{ws_id, user_id} | acc.granted]}
        :already -> acc
        {:unresolved, reason} -> %{acc | unresolved: [{ws_id, reason} | acc.unresolved]}
      end
    end)
    |> then(&%{granted: Enum.reverse(&1.granted), unresolved: Enum.reverse(&1.unresolved)})
  end

  defp backfill_one(_ws_id, nil), do: {:unresolved, :no_owner_user}

  defp backfill_one(ws_id, owner_user_id) do
    cond do
      is_nil(Repo.get(User, owner_user_id)) ->
        {:unresolved, :dangling_owner_user}

      Repo.exists?(
        from m in Membership,
          where:
            m.workspace_id == ^ws_id and m.principal_type == "user" and
                m.principal_id == ^owner_user_id
      ) ->
        :already

      true ->
        case TenancyAuth.create_membership(ws_id, owner_user_id, "owner", "user") do
          {:ok, _} -> {:granted, owner_user_id}
          {:error, _changeset} -> {:unresolved, :insert_failed}
        end
    end
  end

  @doc """
  Create a Project under `workspace` PLUS its "production" Dataset, atomically.
  `attrs` carries `:name` (required) and an optional `:slug` (derived from the
  name when absent). Returns `{:ok, project}`, or `{:error, changeset}`
  (project slug collides within the workspace → clean unique-constraint error).
  The "production" Dataset is created in the same transaction.
  """
  @spec create_project_with_dataset(Workspace.t() | binary(), map()) ::
          {:ok, Project.t()} | {:error, Ecto.Changeset.t()}
  def create_project_with_dataset(%Workspace{id: ws_id}, attrs),
    do: create_project_with_dataset(ws_id, attrs)

  def create_project_with_dataset(ws_id, attrs) when is_binary(ws_id) do
    project_attrs = put_derived_slug(attrs)

    DefaultScopeCache.transaction(fn ->
      with {:ok, project} <- create_project(ws_id, project_attrs),
           {:ok, _dataset} <-
             create_dataset(project, %{
               slug: @production_dataset_slug,
               name: @production_dataset_slug
             }) do
        project
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  # Ensure `attrs` carries a :slug, deriving it from :name when absent/blank.
  # Leaves an explicit slug untouched (the changeset validates its format).
  defp put_derived_slug(attrs) do
    case slug_value(attrs) do
      slug when is_binary(slug) and slug != "" ->
        attrs

      _ ->
        Map.put(attrs, slug_key(attrs), slugify(name_value(attrs)))
    end
  end

  defp slug_value(attrs), do: Map.get(attrs, :slug) || Map.get(attrs, "slug")
  defp name_value(attrs), do: Map.get(attrs, :name) || Map.get(attrs, "name") || ""
  defp slug_key(attrs), do: if(Map.has_key?(attrs, "name"), do: "slug", else: :slug)

  @doc """
  Slugify a name into a workspace/project slug: downcase, TRANSLITERATE
  accented and ligature Latin letters, collapse any run of non-alphanumerics to
  a single hyphen, trim leading/trailing hyphens. Returns `""` for an
  all-symbol/blank input — the changeset's `validate_required` +
  `validate_format` then surface a clean error.

  Transliteration (task-f5a0b3e391c5fb29): accented letters fold to their base
  (NFD, combining marks dropped: å→a, é→e, ü→u); letters NFD cannot split get
  their conventional spelling (æ→ae, ø→o, ß→ss, œ→oe, þ→th, ð→d, đ→d, ł→l),
  the same rule Studio's document-slug Generate uses (#20729). Before it,
  "Nytt prosjekt Æøå" derived `nytt-prosjekt` and "Blåbær" `bl-b-r`. ASCII names
  derive byte-identically, and a slug is DERIVED only when a row is created
  without one, so stored slugs never change.
  """
  @spec slugify(String.t()) :: String.t()
  def slugify(name) when is_binary(name) do
    name
    |> String.downcase()
    |> String.replace(["æ", "ø", "ß", "œ", "þ", "ð", "đ", "ł"], fn
      "æ" -> "ae"
      "ø" -> "o"
      "ß" -> "ss"
      "œ" -> "oe"
      "þ" -> "th"
      "ð" -> "d"
      "đ" -> "d"
      "ł" -> "l"
    end)
    |> :unicode.characters_to_nfd_binary()
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
  end

  def slugify(_), do: ""

  # --- Datasets (Wave 2) ----------------------------------------------------
  #
  # A Dataset lives under a Project; it promotes the plain `dataset` string to
  # a row. Additive seam only — the string stays authoritative for now.

  @doc "Fetch a Dataset by its id, or nil. `nil` or malformed id returns nil."
  @spec get_dataset_by_id(binary() | nil) :: Dataset.t() | nil
  def get_dataset_by_id(nil), do: nil

  def get_dataset_by_id(id) when is_binary(id) do
    case Repo.uuid_or_nil(id) do
      nil -> nil
      uuid -> Repo.get(Dataset, uuid)
    end
  end

  @doc """
  Fetch a Dataset by its Project (struct or id) + slug. Returns nil when the
  Project has no Dataset with that slug.
  """
  @spec get_dataset(Project.t() | binary(), String.t()) :: Dataset.t() | nil
  def get_dataset(%Project{id: project_id}, slug), do: get_dataset(project_id, slug)

  def get_dataset(project_id, slug) when is_binary(project_id) and is_binary(slug) do
    Repo.get_by(Dataset, project_id: project_id, slug: slug)
  end

  @doc """
  Permanently delete a Dataset with its documents, media, schemas, history and
  prefs, and audit it. Refuses `production` (`{:error, :production_dataset}`).
  `opts[:actor]` is the `%ApiToken{}` named on the audit rows. Authorisation lives
  in the HTTP action. What goes and what stays: `Tenancy.DatasetDelete`.
  """
  defdelegate delete_dataset(dataset, opts \\ []), to: Barkpark.Tenancy.DatasetDelete, as: :delete

  @doc "List all Datasets under a Project (accepts a struct or a project id), the canonical `production` dataset first, then the rest alphabetically."
  @spec list_datasets(Project.t() | binary()) :: [Dataset.t()]
  def list_datasets(%Project{id: project_id}), do: list_datasets(project_id)

  def list_datasets(project_id) when is_binary(project_id) do
    # Order the canonical `production`-slug dataset FIRST, then the rest
    # alphabetically — the same idiom as `list_projects/1`'s `default` ordering.
    # Every consumer that takes the first dataset (the mobile cascade's
    # single-option auto-select, the switcher) resolves the same canonical
    # default. The boolean `slug = 'production'` sorts DESC (true before false),
    # then `slug` ASC.
    Repo.all(
      from d in Dataset,
        where: d.project_id == ^project_id,
        order_by: [desc: fragment("? = ?", d.slug, ^@production_dataset_slug), asc: d.slug]
    )
  end

  @doc """
  Create a Dataset under the given Project (struct or id). The project_id in
  `attrs` is overridden by the resolved project.
  """
  @spec create_dataset(Project.t() | binary(), map()) ::
          {:ok, Dataset.t()} | {:error, Ecto.Changeset.t()}
  def create_dataset(%Project{id: project_id}, attrs), do: create_dataset(project_id, attrs)

  def create_dataset(project_id, attrs) when is_binary(project_id) do
    # ONE LOCK ORDER: audit chain BEFORE the dataset row (Run-4 Lane B deadlock
    # hunt — 261 of 327 logged 40P01s). A write into a new dataset inserts this
    # row inside its transaction and emits audit afterwards (row → audit), while
    # a publish (`DedupWall.lock_publish_scope!/3`) or an unscoped mutate batch
    # takes the workspace's audit-chain lock FIRST and may then create the same
    # dataset (audit → row): the uncommitted unique row and the advisory lock
    # closed a cycle. Taking the chain lock before the insert puts both on
    # audit → row. `Audit.lock_chain!/1` is re-entrant, so the emit later in the
    # same transaction does not wait on itself; outside a transaction the
    # xact-scoped lock is released at once (one round-trip, and only when a
    # dataset is actually created). Taken UNCONDITIONALLY — not gated on
    # `Repo.in_transaction?/0` — because under the Ecto sandbox that answers
    # false while the row IS held uncommitted for the whole test: gated, the
    # broad parallel suite still logged 34 of these 40P01s; ungated, zero.
    lock_project_audit_chain(project_id)

    %Dataset{}
    |> Dataset.changeset(Map.put(attrs, :project_id, project_id))
    # `on_conflict: :nothing` keeps a concurrent duplicate insert from ABORTING
    # the surrounding Postgres transaction (apply_mutations wraps this call). On
    # a hit the DB skips the row and Ecto STILL returns {:ok, struct} — but that
    # struct carries the changeset's autogenerated binary_id, NOT the existing
    # row's id, so it can't be trusted as "the persisted row". Callers that need
    # the real row (get_or_create_dataset) reload via get_dataset after :ok.
    # `conflict_target` matches the `datasets_project_id_slug_index` unique index
    # (project_id, slug).
    |> Repo.insert(on_conflict: :nothing, conflict_target: [:project_id, :slug])
    # this process's request memo may hold "no such dataset" for this slug
    |> tap(fn _ -> Barkpark.Content.WriteScope.reset_request_memo() end)
  end

  defp lock_project_audit_chain(project_id) do
    case Repo.uuid_or_nil(project_id) do
      nil ->
        :ok

      uuid ->
        case Repo.one(from(p in Project, where: p.id == ^uuid, select: p.workspace_id)) do
          ws when is_binary(ws) -> Barkpark.Audit.lock_chain!(ws)
          _ -> :ok
        end
    end
  end

  @doc """
  Fetch the Dataset with `slug` under `project` (struct or id), creating it
  (slug = name = slug) when absent. Returns `{:ok, dataset}` or
  `{:error, changeset}`. Tolerates a concurrent insert via `on_conflict:
  :nothing` (see `create_dataset/2`) — a duplicate insert is a no-op that does
  NOT abort the surrounding transaction, and we re-fetch the existing row. This
  matters because the call runs inside `apply_mutations`' `Repo.transaction`;
  letting the unique constraint raise would poison the whole transaction.
  """
  @spec get_or_create_dataset(Project.t() | binary(), String.t()) ::
          {:ok, Dataset.t()} | {:error, Ecto.Changeset.t() | :dataset_not_found}
  def get_or_create_dataset(%Project{id: project_id}, slug),
    do: get_or_create_dataset(project_id, slug)

  def get_or_create_dataset(project_id, slug)
      when is_binary(project_id) and is_binary(slug) do
    case get_dataset(project_id, slug) do
      %Dataset{} = dataset ->
        {:ok, dataset}

      nil ->
        case create_dataset(project_id, %{slug: slug, name: slug}) do
          # Insert returned :ok — but with `on_conflict: :nothing` a duplicate is
          # a SILENT no-op: Ecto hands back the changeset's struct carrying the
          # autogenerated (unpersisted) binary_id, NOT the existing row's id. We
          # can't distinguish "I inserted" from "conflict swallowed" by the id
          # alone, so always reload via get_dataset to return the row that's
          # actually in the DB. The conflict no longer aborts the surrounding
          # transaction, so this re-fetch is safe.
          {:ok, %Dataset{}} ->
            case get_dataset(project_id, slug) do
              %Dataset{} = dataset -> {:ok, dataset}
              nil -> {:error, :dataset_not_found}
            end

          # Changeset validation failed before reaching the DB (e.g. invalid
          # slug) — surface it; the transaction was never touched.
          {:error, changeset} ->
            {:error, changeset}
        end
    end
  end

  @doc """
  Resolve a bare dataset/scope STRING → its `dataset_id` under the seeded
  Default project, get-or-creating the dataset row. Returns the id, or nil when
  the Default project isn't seeded yet (fresh sandbox). Used by single-project
  surfaces (search-intel synonyms / crystals / merge-patterns) whose only scope
  key is the legacy STRING — the W2 dual-write threads the resolved id alongside
  it so the flipped `(surface, dataset_id, …)` uniques stay meaningful.
  """
  @spec default_project_dataset_id(String.t()) :: binary() | nil
  def default_project_dataset_id(slug) when is_binary(slug) do
    case get_default_project() do
      %Project{id: project_id} ->
        case get_or_create_dataset(project_id, slug) do
          {:ok, %Dataset{id: id}} -> id
          _ -> nil
        end

      _ ->
        nil
    end
  end

  def default_project_dataset_id(_), do: nil

  # --- Workspace delete (obhg P0 + 0f7g P1) --------------------------------
  #
  # Deleting a workspace touches THREE classes of state:
  #
  #   1. Rows with side-effect cleanup (media_files → disk blob + CDN edge
  #      cache + Renditions + after_media_delete plugin hooks; documents →
  #      :after_delete plugin hooks). These MUST be deleted through the
  #      context functions so the hooks fire — a raw `Repo.delete(workspace)`
  #      that lets SQL CASCADE remove the row would leak blobs on disk/S3
  #      and miss plugin notifications.
  #
  #   2. Rows that are just rows (revisions, schema_definitions, webhooks,
  #      mutation_events, search_intel_events, search_intel_crystals,
  #      search_intel_merge_patterns, search_synonyms, paper_events). These
  #      can ride SQL CASCADE — there is nothing to clean up.
  #
  #   3. The workspace's own children (projects, datasets, memberships,
  #      api_tokens.workspace_id). Existing FKs already cascade or nilify
  #      these correctly.
  #
  # delete_workspace/1 walks class (1) explicitly, then `Repo.delete(workspace)`
  # cascades classes (2) and (3) in a single transaction.

  @doc """
  Delete a workspace AND every piece of state it owns, atomically.

  Ordered cleanup in a single `Repo.transaction`:

    0. Sweep the 4 E3/allowlist string-keyed tables the keystone exporter
       copies (charter D4/D5) — the FK-less `(doc_id, dataset)`-keyed tables
       (`authoring_exemptions`, `github_sync_conflicts`) and bare-dataset-keyed
       tables (`preview_token_jti`, `shares`) the SQL cascade never reaches. The
       `scope`-column allowlist is EMPTY: both `data_keys` /
       `search_surface_config` AND the five `sync_*` tables are E1 after their
       per-workspace attribution (charter D45/D49, D51-D54, D55) — the step-3 FK
       cascade sweeps them, touching ONLY this workspace's own rows (its DEKs,
       cursors, dead-letters and push-ledger). Runs FIRST because its
       `(doc_id, dataset)`
       semi-join needs the workspace's own `documents` still present and its
       slug derivation needs its projects/datasets still present. A
       `(doc_id, dataset)` row ALSO owned by a sibling workspace is guarded and
       SURVIVES. Reuses the keystone enumeration + slug derivation, so export
       and teardown share ONE source of truth for a workspace's tables.
    1. For every media_file scoped to the workspace, call
       `Barkpark.Media.delete_file/2` so the disk blob is removed
       (`File.rm`), CDN edge cache is invalidated (`Cdn.invalidate`),
       renditions are deleted (`Renditions.delete_for_file`), and the
       `after_media_delete` plugin hook fires.
    2. For every document scoped to the workspace, call
       `Barkpark.Content.delete_document/4` so the `:after_delete`
       lifecycle hook fires for every doc.
    3. `Repo.delete(workspace)` — the workspace row leaves. The SQL
       cascade chain (workspace → projects → datasets, and the scope-FK
       cascades on documents/revisions/media_files/schema_definitions/
       webhooks/mutation_events/search_intel_events/
       search_intel_crystals/search_intel_merge_patterns/search_synonyms/
       paper_events) sweeps any rows that survived the app-level pass
       (idempotent) and removes the supporting rows that have no
       side-effect cleanup.
    4. The workspace's Studio chats (`chat_sessions.owner_workspace_id`, no
       FK, so no cascade reaches them) and their `chat_messages` are deleted
       (owner ruling #32). NULL-owned chats are no workspace's and stay. A
       session another workspace's append-only ledger still pins keeps its
       bare row; its messages still go. See `delete_workspace_chats/1`.

  ## The two FK-less audit tables (charter D4/D5, `bl-audit-fk-orphans`)

  `audit_events` and `audit_export_sinks` carry `workspace_id` as a plain
  `binary_id` with ZERO foreign key (migrations `20260705120000` /
  `20260705140000`), so the SQL cascade in step 3 never reaches them. They get
  DIFFERENT, deliberate treatment — one swept, one retained:

    * `audit_export_sinks` (step 2b) — SWEPT. A plain mutable config table
      (no trigger, no FK) holding SIEM/webhook endpoint URLs + secrets. It has
      no forensic value and its secrets must not outlive the workspace, so an
      explicit workspace-scoped `Repo.delete_all` removes it.
    * `audit_events` — RETAINED BY DESIGN, never touched here. It is the
      tamper-evident, append-only, per-workspace sha256 hash chain, protected
      by a DB-level `BEFORE UPDATE OR DELETE` trigger
      (`audit_events_no_update_delete`) that RAISES on any delete. Carving a
      teardown exception into that trigger would defeat the exact guarantee the
      chain exists to provide (a compromised delete path could then erase
      history). Retaining a deleted workspace's audit trail is the correct
      compliance/forensics posture, so we intentionally leave those rows in
      place — orphaned of their workspace row, but by decision, not by neglect.

  The whole sequence runs inside a single `Repo.transaction`. If ANY step
  fails — a hook returns an error, a Repo write blows up, the workspace
  delete races — the transaction rolls back and nothing partial-deletes.

  Media-delete side effects are ATOMIC with the transaction: while inside it,
  `Media.delete_file/2` DEFERS its four irreversible non-DB effects (on-disk
  `File.rm`, CDN purge, the `media.deleted` webhook, rendition removal) into a
  process-dict queue instead of firing them eagerly. This function FLUSHES that
  queue only on `{:ok, _}` (commit) and DROPS it on rollback/rescue — so an
  aborted teardown leaves each surviving `media_file` row's blob, CDN entry, and
  renditions intact (no phantom media). The single in-transaction DB write those
  deletes still make — the `:after_media_delete` plugin hook — rolls back with
  the rest (its contract is DB-writes-only; see `Media.delete_file/2`).

  Accepts a `%Workspace{}` struct or a workspace id binary. Returns
  `{:ok, workspace}` on success or `{:error, term}` on rollback.
  Looking up an unknown id returns `{:error, :not_found}` without opening
  a transaction.
  """
  @spec delete_workspace(Workspace.t() | binary()) ::
          {:ok, Workspace.t()} | {:error, :not_found | term()}
  def delete_workspace(%Workspace{} = workspace) do
    # Media-delete effects (File.rm / CDN purge / media.deleted webhook /
    # rendition removal) fired by `Media.delete_file/2` inside the transaction
    # below are DEFERRED (it detects `Repo.in_transaction?/0`) so a mid-delete
    # rollback — e.g. a halted document delete — cannot strand a surviving
    # media_file row's blob. Clear any stale queue, then FLUSH on commit /
    # DROP on rollback. Mirrors Content.Mutations.apply_mutations' broadcast
    # triad.
    Media.clear_deferred_media_effects()

    # The SAME triad for the CONTENT broadcast/webhook queue, which this
    # function used to inherit without owning. `delete_workspace_documents/1`
    # calls `Content.delete_document/4` for every document in the workspace, and
    # that reaches `Broadcast.tap_broadcast/7` with a transaction already open —
    # so each delete's `mutation_events` row committed while its webhook sat in
    # an unowned process-dict queue and died there, with no dispatch and no log
    # line. `with_deferred_queue/1` claims the queue, flushes on `{:ok, _}` and
    # clears on rollback; it is a no-op when an enclosing owner already exists.
    result =
      Broadcast.with_deferred_queue(fn ->
        DefaultScopeCache.transaction(fn ->
          case do_delete_workspace(workspace) do
            {:ok, ws} -> ws
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
      end)

    case result do
      {:ok, _} -> Media.flush_deferred_media_effects()
      _ -> Media.clear_deferred_media_effects()
    end

    # AFTER the transaction, never inside it: a mid-transaction clear lets a
    # concurrent reader repopulate from the row this delete has not committed
    # away yet.
    bust_default_scope(result)
  rescue
    e ->
      Media.clear_deferred_media_effects()
      reraise(e, __STACKTRACE__)
  end

  def delete_workspace(id) when is_binary(id) do
    case get_workspace_by_id(id) do
      nil -> {:error, :not_found}
      %Workspace{} = workspace -> delete_workspace(workspace)
    end
  end

  @doc """
  ARCHIVE a workspace — the reversible, non-destructive sibling of
  `delete_workspace/1` (task-55474a106554e65a).

  Sets `archived_at` and NOTHING ELSE: no document, media file, membership,
  token, project or dataset row is read or written, and the workspace row's
  other columns (`updated_at` included) are left byte-for-byte as they were,
  so `restore_workspace/1` reproduces the exact pre-archive state. The
  single `UPDATE … WHERE archived_at IS NULL AND is_default = false` is the
  whole write.

  While archived, the tenant resolvers refuse scoped traffic with
  `workspace_archived` (see `Barkpark.Tenancy.Workspace`'s `archived_at`).

    * `{:ok, workspace}` — archived now, or ALREADY archived (idempotent: a
      second archive neither errors nor moves the original `archived_at`).
    * `{:error, :default_workspace_not_archivable}` — the instance-Default
      workspace. Every unscoped flat route resolves to it
      (`Plugs.AssignDefaultScope`), so archiving it would make the whole flat
      surface answer `workspace_archived` for callers who never named it.
      Refused, not silently ignored.
    * `{:error, :not_found}` — the row is gone.

  AUTHORISATION IS NOT HERE. This is the context primitive; the HTTP action
  (`WorkspaceController.archive/2`) carries the admin + tenancy gate.
  """
  @spec archive_workspace(Workspace.t()) ::
          {:ok, Workspace.t()} | {:error, :default_workspace_not_archivable | :not_found}
  def archive_workspace(%Workspace{is_default: true}),
    do: {:error, :default_workspace_not_archivable}

  def archive_workspace(%Workspace{id: id}) do
    now = DateTime.utc_now()

    {_count, _} =
      Repo.update_all(
        from(w in Workspace,
          where: w.id == ^id and is_nil(w.archived_at) and w.is_default == false
        ),
        set: [archived_at: now]
      )

    # Re-read rather than trust the update count: 0 rows is EITHER "already
    # archived" (idempotent success) OR "became the Default seat under us" OR
    # "gone" — the row tells them apart.
    case Repo.get(Workspace, id) do
      nil ->
        {:error, :not_found}

      %Workspace{archived_at: nil, is_default: true} ->
        {:error, :default_workspace_not_archivable}

      %Workspace{archived_at: nil} ->
        {:error, :not_found}

      %Workspace{} = archived ->
        # Open Studio sockets re-run their admission on this topic, and
        # LiveScope refuses an archived workspace, so an open tab stops
        # writing into it (task-cce7b1940bca8241).
        Barkpark.Tenancy.Members.announce_seats_changed(archived.id)
        {:ok, archived}
    end
  end

  @doc """
  RESTORE an archived workspace — clears `archived_at` and nothing else, so
  the workspace and everything scoped to it answer exactly as they did before
  `archive_workspace/1`. Idempotent: restoring a live workspace is `{:ok, ws}`.
  `{:error, :not_found}` when the row is gone. Authorisation lives in the
  HTTP action, as for `archive_workspace/1`.
  """
  @spec restore_workspace(Workspace.t()) :: {:ok, Workspace.t()} | {:error, :not_found}
  def restore_workspace(%Workspace{id: id}) do
    {_count, _} =
      Repo.update_all(
        from(w in Workspace, where: w.id == ^id and not is_nil(w.archived_at)),
        set: [archived_at: nil]
      )

    case Repo.get(Workspace, id) do
      nil -> {:error, :not_found}
      %Workspace{} = restored -> {:ok, restored}
    end
  end

  # Ordered cleanup inside the transaction. Each step short-circuits on
  # error so the transaction rolls back via Repo.rollback in the wrapper.
  defp do_delete_workspace(%Workspace{id: ws_id} = workspace) do
    with :ok <- delete_workspace_string_keyed(workspace),
         :ok <- delete_workspace_media(ws_id),
         :ok <- prepare_workspace_cycle_teardown(ws_id),
         :ok <- delete_workspace_documents(ws_id),
         :ok <- delete_workspace_audit_sinks(ws_id),
         {:ok, _} <- Repo.delete(workspace),
         {:ok, _chats_deleted} <- delete_workspace_chats(ws_id) do
      {:ok, workspace}
    else
      {:error, _} = err -> err
    end
  end

  # The function is installed by the cycle_fleet migrations. With cycle_fleet
  # ON it is called unconditionally, so a missing function stays a loud error.
  # With cycle_fleet OFF it is called only if it still exists: turning the
  # capability off keeps its tables and rows, and those rows must still be
  # removed before the documents they reference (task-d3ecc509d4ea227d).
  @cycle_teardown_fn "barkpark_prepare_workspace_cycle_teardown(uuid)"

  defp prepare_workspace_cycle_teardown(ws_id) do
    if Barkpark.Capability.enabled?(:cycle_fleet) or
         OwnedTables.function_exists?(@cycle_teardown_fn) do
      Repo.query!("SELECT barkpark_prepare_workspace_cycle_teardown($1)", [
        Ecto.UUID.dump!(ws_id)
      ])
    end

    :ok
  end

  # Sweep the 4 E3 string-keyed tables the keystone exporter copies
  # (charter D4/D5): the 2 E3 doc-keyed (Catalog.e3_doc_keyed/0) and the 2 E3
  # dataset-keyed (Catalog.e3_dataset_keyed/0). The scope-column allowlist
  # (Catalog.allowlist/0) is now EMPTY, so its sweep loop below is a no-op over
  # zero tables. NONE of the swept tables carries `workspace_id` — their tenant
  # key is a `(doc_id, dataset)` leaf or a `scope` string — so the SQL CASCADE on
  # `Repo.delete(workspace)` NEVER reaches them; without this explicit step a
  # torn-down workspace silently orphans (e.g.) its authoring_exemptions ledger.
  # Both former allowlist members left this sweep once they gained a
  # `workspace_id` FK and moved to E1, cascade-deleting with the workspace in
  # step 3 (which touches ONLY this workspace's own rows):
  #   * `search_surface_config` — Wave 5 Slice A (charter D45/D49).
  #   * `data_keys` — the per-dataset DEK store; a sibling's shared-slug DEK now
  #     survives via the FK cascade instead of a bare-scope delete
  #     (bpb-datakeys-write-path-workspace-attribution, charter D51-D54).
  #
  # The five `sync_*` tables are NOT here: per-workspace attribution (charter
  # D55) gave them a `workspace_id` FK, so they are E1 now and the SQL CASCADE on
  # `Repo.delete(workspace)` sweeps them like any other E1 table.
  #
  # POSITION IS LOAD-BEARING — this runs FIRST, before media/documents/audit and
  # before the final cascade: the E3 doc-keyed semi-join needs the workspace's
  # OWN `documents` rows still present, and the dataset-slug derivation
  # (`WorkspaceBundle.dataset_slugs_for/1`) needs its projects+datasets still
  # present — both leave only at `Repo.delete(workspace)`.
  #
  # The predicate shapes ARE the keystone extraction shapes — not a copy of them:
  # every sweep below calls `WorkspaceBundle.tenant_scope_where/4`, the same
  # function the exporter's `copy_where/3` delegates to, so export and teardown
  # cannot disagree on membership by construction. They USED to be two
  # independent constructions with a comment asserting agreement; a prototype
  # desynchronized `shares` and 98 tests stayed green while a row the bundle
  # carried survived its own workspace's teardown
  # (`pds-bl-export-teardown-lockstep-untested`). What each shape means:
  #   * E3 doc-keyed — a `(doc_id, dataset)` semi-join (EXISTS, never a JOIN,
  #     which would fan out on the 2-document case — charter D6), PLUS a
  #     sibling-guard `NOT EXISTS` so a `(doc_id, dataset)` row ALSO owned by a
  #     DIFFERENT workspace (charter D7 — the key is not workspace-unique)
  #     SURVIVES this workspace's teardown.
  #   * E3 dataset-keyed — SPLIT PER TABLE, exactly as the exporter splits it
  #     (PDS-D74), off the one shared map
  #     `Catalog.e3_dataset_workspace_slug_column/0`:
  #       - a table with its OWN workspace slug column is swept by THAT column
  #         (`workspaces.slug` is uniquely indexed, so it names one tenant), which
  #         is the only shape that reaches its rows under a SHARED dataset slug —
  #         the same rows the export now carries;
  #       - a table without one keeps `t.dataset = ANY(slugs)` over the
  #         PROJECT-QUALIFIED (workspace-EXCLUSIVE) set from
  #         `WorkspaceBundle.dataset_slugs_for/1`: a slug shared with another
  #         workspace is dropped, so this bare-slug sweep can never cross-tenant
  #         delete a co-tenant's rows under the same slug (charter D21). Its
  #         shared-slug rows are LEFT, and the export declares them as loss.
  #   * allowlist — `t.scope = ANY(prefix <> slug)` with the per-table prefix.
  #     The allowlist is EMPTY as of Wave 5 (both `search_surface_config` and
  #     `data_keys` gained a `workspace_id` FK and moved to E1), so this loop
  #     currently matches no table; the shape is retained for any future
  #     bare-`scope` tenant table.
  defp delete_workspace_string_keyed(%Workspace{id: ws_id, slug: ws_slug}) do
    # The one tenant-literal bundle both halves of the lockstep read. Its keys
    # are exactly `WorkspaceBundle.tenant_scope` — the export ctx is a superset
    # of the same shape, which is how one predicate builder serves both.
    scope = %{
      ws_lit: Catalog.uuid_literal!(ws_id),
      ws_slug_lit: Catalog.text_literal(ws_slug),
      slugs: WorkspaceBundle.dataset_slugs_for(ws_id)
    }

    Enum.each(Catalog.e3_doc_keyed(), &delete_e3_doc_keyed(&1, scope))
    Enum.each(Catalog.e3_dataset_keyed(), &delete_e3_dataset_keyed(&1, scope))
    Enum.each(Map.keys(Catalog.allowlist()), &delete_allowlist_scoped(&1, scope))

    :ok
  end

  # E3 doc-keyed sweep: the extraction predicate ITSELF
  # (`WorkspaceBundle.tenant_scope_where(_, :e3_doc, …)` — the `(doc_id,
  # dataset)` EXISTS semi-join, with the empty anchor-narrowing the whole-
  # workspace path uses) EXTENDED by the sibling-guard. The extension is
  # deliberate and one-directional (charter D7): a `(doc_id, dataset)` row a
  # DIFFERENT workspace also owns travels in this workspace's bundle but must
  # SURVIVE its teardown, because an orphan beats a cross-tenant delete.
  # Reachability: both interpolands are closed — `table` comes from
  # `Catalog.e3_doc_keyed/0` (a pinned literal map) via `qi/1`, `scope.ws_lit`
  # from `Catalog.uuid_literal!/1`, which raises on anything that is not a UUID.
  # sobelow_skip ["SQL.Query"]
  defp delete_e3_doc_keyed(table, scope) do
    Repo.query!(
      "DELETE FROM #{qi(table)} t " <>
        WorkspaceBundle.tenant_scope_where(table, :e3_doc, scope) <>
        " AND NOT EXISTS (SELECT 1 FROM documents d2 " <>
        "WHERE d2.doc_id = t.doc_id AND d2.dataset = t.dataset AND d2.workspace_id <> #{scope.ws_lit})",
      []
    )
  end

  # E3 dataset-keyed sweep: mirrors `WorkspaceBundle.copy_where(_, :e3_dataset, …)`
  # — INCLUDING its split (PDS-D74), which is the whole reason both sides read the
  # same `Catalog.e3_dataset_workspace_slug_column/0` map. Splitting the export
  # without splitting this sweep is not a cosmetic mismatch: the exporter would
  # claim a shared-slug `shares` row as this workspace's while the teardown left
  # it behind, so a workspace that was backed up and then deleted would strand
  # rows its own bundle said it owned. That desync passed 98 tests, which is why
  # the binding assertion lives in workspace_bundle_test.exs and not in a comment.
  #
  # The two arms live in `tenant_scope_where/4` and are described there:
  #   * a table with its OWN workspace slug column is swept by THAT column
  #     (`workspaces.slug` is uniquely indexed, so it names ONE tenant), which
  #     reaches the shared-slug rows the bare predicate cannot — exactly the
  #     rows the export carries;
  #   * a table without one keeps the bare, workspace-EXCLUSIVE slug set. An
  #     empty set yields `ANY(ARRAY[]::text[])`, which matches nothing —
  #     fail-closed: a row under a shared slug is LEFT (an orphan is
  #     recoverable; a cross-tenant delete is not), and the export declares that
  #     same population as loss.
  # Reachability: `table` and `col` are pinned `Catalog` literals via `qi/1`;
  # the slug literals are rendered by `Catalog.text_literal/1` /
  # `text_array_literal/1`, which single-quote and double every embedded quote.
  # sobelow_skip ["SQL.Query"]
  defp delete_e3_dataset_keyed(table, scope) do
    Repo.query!(
      "DELETE FROM #{qi(table)} t " <>
        WorkspaceBundle.tenant_scope_where(table, :e3_dataset, scope),
      []
    )
  end

  # allowlist sweep: the extraction predicate itself
  # (`WorkspaceBundle.tenant_scope_where(_, :allowlist, …)`) — the
  # `scope`-column tables prefixed per `Catalog.allowlist/0`.
  # Reachability: DEAD as of Wave 5 — `Catalog.allowlist/0` is `%{}`, so the
  # only call site iterates zero tables; if it is ever revived, the interpolands
  # are a pinned table name and a `text_array_literal/1` array.
  # sobelow_skip ["SQL.Query"]
  defp delete_allowlist_scoped(table, scope) do
    Repo.query!(
      "DELETE FROM #{qi(table)} t " <>
        WorkspaceBundle.tenant_scope_where(table, :allowlist, scope),
      []
    )
  end

  # Double-quote a catalog-derived table name (every value originates from
  # `Catalog`'s pinned constants, never user input; the quote-doubling is
  # belt-and-suspenders, matching `WorkspaceBundle.qi/1`).
  defp qi(ident), do: ~s("#{String.replace(ident, "\"", "\"\"")}")

  # Sweep the workspace's audit_export_sinks. This table carries workspace_id as
  # a plain binary_id with NO foreign key (migration 20260705140000), so the SQL
  # CASCADE on `Repo.delete(workspace)` never reaches it — without this explicit
  # step a torn-down workspace would silently orphan its SIEM sink config
  # (endpoint URLs + secrets). It is a plain mutable table (no immutability
  # trigger), so a scoped `delete_all` is safe. Its sibling `audit_events` is
  # intentionally RETAINED (append-only forensic chain; see delete_workspace/1
  # moduledoc for why we do NOT delete audit history on teardown).
  defp delete_workspace_audit_sinks(ws_id) do
    ExportSink
    |> where([s], s.workspace_id == ^ws_id)
    |> Repo.delete_all()

    :ok
  end

  # Studio chats die with their workspace (owner ruling #32 item 6, 2026-10-03).
  # `chat_sessions.owner_workspace_id` carries NO FK (20260713140000), so the
  # cascade never reaches it; this explicit step does. NULL-owned (global/admin)
  # chats belong to no workspace and are never matched by the equality.
  #
  # POSITION IS LOAD-BEARING — this runs AFTER `Repo.delete(workspace)`: that
  # delete's BEFORE DELETE trigger (`barkpark_teardown_cycle_ledger`) removes the
  # workspace's `epic_assignment_runtime_attempts`, whose `ON DELETE RESTRICT`
  # FK would otherwise pin the attempt's session.
  #
  # Two steps, so a pinned session never aborts the teardown:
  #   1. Every owned session's `chat_messages` go (the transcript text).
  #   2. Every owned session NOT pinned by an append-only ledger row
  #      (`epic_assignment_runtime_attempts` / `chat_runtime_usage_receipts`,
  #      both `ON DELETE RESTRICT` + a no-delete trigger) goes; its
  #      `on_delete: :delete_all` children (telemetry, leases) go with it. A
  #      session another workspace's ledger still pins keeps its bare row, which
  #      no scope can list (its owner no longer exists).
  # The tables are capability-owned (`studio_chat`, `epic_fleet`), so each is
  # touched only when `OwnedTables.present?/1` says it exists.
  # Returns the write's own counts (`{:ok, %{messages:, sessions:}}`), never a
  # bare `:ok`: the receipt lens (SentinelOkReturnerLensTest) refuses a write
  # helper that answers with a literal it did not measure.
  defp delete_workspace_chats(ws_id) do
    if OwnedTables.present?("chat_sessions") do
      owned =
        from(s in "chat_sessions",
          where: s.owner_workspace_id == type(^ws_id, Ecto.UUID),
          select: s.id
        )

      {messages, _} =
        Repo.delete_all(from(m in "chat_messages", where: m.session_id in subquery(owned)))

      {sessions, _} =
        Repo.delete_all(from(s in exclude(owned, :select), where: ^unpinned_chat_session()))

      {:ok, %{messages: messages, sessions: sessions}}
    else
      {:ok, %{messages: 0, sessions: 0}}
    end
  end

  defp unpinned_chat_session do
    ~w(epic_assignment_runtime_attempts chat_runtime_usage_receipts)
    |> OwnedTables.present()
    |> Enum.reduce(dynamic(true), fn
      "epic_assignment_runtime_attempts", acc ->
        dynamic(
          [s],
          ^acc and
            fragment(
              "NOT EXISTS (SELECT 1 FROM epic_assignment_runtime_attempts a WHERE a.session_id = ?)",
              s.id
            )
        )

      "chat_runtime_usage_receipts", acc ->
        dynamic(
          [s],
          ^acc and
            fragment(
              "NOT EXISTS (SELECT 1 FROM chat_runtime_usage_receipts r WHERE r.session_id = ?)",
              s.id
            )
        )
    end)
  end

  # Walk every media_file scoped to the workspace and route it through
  # `Media.delete_file/2` so File.rm + Cdn.invalidate + Renditions.delete_for_file
  # + Plugins.Registry.run_after_media_delete + Events.dispatch all fire. Without
  # this the SQL CASCADE on media_files (migration 20260527160000) would silently
  # remove the row and leak the blob on disk and at the CDN edge.
  defp delete_workspace_media(ws_id) do
    MediaFile
    |> where([m], m.workspace_id == ^ws_id)
    |> Repo.all()
    |> Enum.reduce_while(:ok, fn %MediaFile{} = file, :ok ->
      # CASCADE: the workspace that owns both the blob and every document that
      # could reference it is being torn down. See `Media.delete_file/2`.
      case Media.delete_file(file.id, workspace_id: ws_id, where_used: :cascade) do
        {:ok, _} -> {:cont, :ok}
        {:error, :not_found} -> {:cont, :ok}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  # Walk every document scoped to the workspace (BOTH drafts and published
  # rows — list_documents would skip drafts on its default perspective, so
  # we drive a raw query that picks every row up). Each unique `doc_id` is
  # routed through `Content.delete_document/4`, which deletes BOTH variants
  # and fires `:before_delete` / `:after_delete` plugin hooks.
  defp delete_workspace_documents(ws_id) do
    docs =
      Document
      |> where([d], d.workspace_id == ^ws_id)
      |> select([d], {d.doc_id, d.type, d.dataset})
      |> Repo.all()
      |> Enum.map(fn {doc_id, type, dataset} ->
        # `delete_document/4` strips the drafts prefix internally; normalising
        # here lets us dedupe a doc that exists as BOTH a draft and published row.
        {Content.published_id(doc_id), type, dataset}
      end)
      |> Enum.uniq()

    opts = [workspace_id: ws_id, fixed_documents: :skip]

    Enum.reduce_while(docs, :ok, fn {base_id, type, dataset}, :ok ->
      case Content.delete_document(base_id, type, dataset, opts) do
        {:ok, _} -> {:cont, :ok}
        # Fixed documents go too. :not_found: both rows gone (a race, an earlier pass).
        {:error, :not_found} -> {:cont, :ok}
        # Halted plugin hook bubbles up so the surrounding transaction
        # rolls back rather than partial-deleting.
        {:error, _} = err -> {:halt, err}
      end
    end)
  end
end
