defmodule Barkpark.Scim do
  @moduledoc """
  SCIM 2.0 directory-sync for USER provisioning (era-w4-scim-users).

  An IdP authenticates to `/scim/v2/*` with a per-Organization bearer token
  (`Barkpark.Scim.Token`) and provisions/deprovisions users. A provisioned user
  becomes a member of the organization's workspaces; **deprovisioning revokes
  every session AND membership immediately** — the hard enterprise requirement
  (`revoke_all_user_sessions/1`). Every change emits an audit event.

  Org isolation: a token resolves to exactly one organization, and all
  operations are scoped to that org's workspaces — a token for org A can never
  read or mutate a user in org B.
  """
  import Ecto.Query, warn: false

  alias Barkpark.{Accounts, Audit, Repo, Tenancy}
  alias Barkpark.Accounts.User
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Scim.{Group, Token}
  alias Barkpark.Tenancy.{AccessRequests, Members, Membership, Organization, Role, Workspace}

  @provision_role "member"

  defmodule GroupScope do
    @moduledoc false
    @enforce_keys [:organization, :workspace_ids]
    defstruct [:organization, :workspace_ids]

    @type t :: %__MODULE__{organization: Organization.t(), workspace_ids: [binary()]}
  end

  @type group_scope :: Organization.t() | GroupScope.t()

  # ── Tokens ───────────────────────────────────────────────────────────────

  @doc "Active SCIM tokens for an org (metadata only — never the secret)."
  @spec list_tokens(binary()) :: [Token.t()]
  def list_tokens(organization_id) when is_binary(organization_id) do
    Repo.all(
      from t in Token,
        where: t.organization_id == ^organization_id and is_nil(t.revoked_at),
        order_by: [desc: t.inserted_at]
    )
  end

  @doc "Mint a SCIM token for `organization_id`. Returns `{plaintext, token}`."
  @spec mint_token(binary(), String.t() | nil) :: {:ok, {binary(), Token.t()}} | {:error, term()}
  def mint_token(organization_id, label \\ nil) do
    plaintext = "scim_" <> (:crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false))

    %Token{}
    |> Token.changeset(%{
      organization_id: organization_id,
      token_hash: Token.hash_token(plaintext),
      label: label
    })
    |> Repo.insert()
    |> case do
      {:ok, tok} ->
        # Audit every mint (portal or API) — a token is a standing credential.
        Audit.emit(%{
          category: "token",
          action: "scim_token_minted",
          subject: tok.id,
          actor_type: "scim",
          metadata: %{"organization_id" => organization_id, "label" => label}
        })

        {:ok, {plaintext, tok}}

      err ->
        err
    end
  end

  @doc "Resolve a raw SCIM bearer token to its Organization, or nil (revoked/unknown deny)."
  @spec resolve_org(binary()) :: Organization.t() | nil
  def resolve_org(raw) when is_binary(raw) do
    hash = Token.hash_token(raw)

    Repo.one(
      from t in Token,
        join: o in Organization,
        on: o.id == t.organization_id,
        where: t.token_hash == ^hash and is_nil(t.revoked_at),
        select: o
    )
  end

  def resolve_org(_), do: nil

  @doc """
  Resolve a raw SCIM bearer to its `Barkpark.Scim.Token` id, or nil.

  The IDENTITY of the credential, where `resolve_org/1` gives its TENANT. Used
  by `BarkparkWeb.Plugs.RateLimit` to key a SCIM caller's bucket on a verified
  token id rather than on the raw header (a bucket the caller can choose is not
  a limit). Deliberately NOT the org id: two tokens minted for one org are two
  integrations and get two budgets, exactly as two api_tokens do.

  Same `token_hash` + not-revoked WHERE as `resolve_org/1`, minus its
  Organization join — a token row whose org has been deleted is still a
  credential this server minted, and bucketing it on its own id is right even
  though it can no longer authenticate.
  """
  @spec resolve_token_id(binary()) :: binary() | nil
  def resolve_token_id(raw) when is_binary(raw) do
    hash = Token.hash_token(raw)

    Repo.one(
      from t in Token,
        where: t.token_hash == ^hash and is_nil(t.revoked_at),
        select: t.id
    )
  end

  def resolve_token_id(_), do: nil

  # ── Provision / deprovision ────────────────────────────────────────────────

  @doc """
  Provision a user into `org` from SCIM attrs (`userName` = email). Creates a
  confirmed User (unusable password — they sign in via SSO / magic-link) and a
  membership in every workspace of the org. Emits a `user_provisioned` audit
  event.

  An EXISTING account is adopted only under the enterprise-SSO rule
  (`Sso.org_adopt/3`, #21297; OWNER RULING 2026-10-03 #1): the user already
  holds a seat in one of the org's workspaces (re-provision stays idempotent),
  or the email's domain is a VERIFIED domain of the org (an unconfirmed
  account is reclaimed first). Any other existing account is refused with
  `{:error, :email_not_owned_by_org}`; the org seats it by invitation instead.
  Without this an org's SCIM token could seat any account, then sign in as it
  through the org's SSO or hard-delete it.
  """
  @spec provision_user(Organization.t(), map()) :: {:ok, User.t()} | {:error, term()}
  def provision_user(%Organization{} = org, attrs) do
    email = attrs["userName"]

    with true <- is_binary(email) and email != "",
         {:ok, user} <- upsert_user(org, email) do
      attach_to_org(user, org)
      # The user by id, never the email (owner ruling #32 item 2): the audit
      # log is append-only and hash-chained, so an email here outlives erasure.
      audit(org, user, "user_provisioned", %{"user_id" => user.id})
      {:ok, user}
    else
      false -> {:error, :missing_username}
      err -> err
    end
  end

  @doc """
  Deprovision `user` from `org`: revoke ALL sessions, revoke every owner-bound
  Personal Access Token, drop every membership in the org's workspaces, and
  (when `hard: true`, the SCIM DELETE) remove the user row. Emits a
  `user_deprovisioned` audit event. Returns a summary.

  ## Why the PAT revoke lives INSIDE this transaction, BEFORE the hard-delete

  A killed session is not enough: a deprovisioned user who minted a PAT
  (`owner_user_id == user.id`) would otherwise keep a LIVE bearer even after
  their session dies — `Auth.verify_token/1` never reads `owner_user_id`, so a
  soft deprovision leaves the token resolving. We therefore stamp `revoked_at`
  on every live owner-bound token here.

  Sequencing is load-bearing: the `owner_user_id` FK is `on_delete: :nilify_all`,
  so once `Repo.delete!(user)` runs the column is nilified and NO key remains to
  find the tokens. The revoke MUST precede the hard-delete. Share-edit tokens
  are scope-keyed (`share_scope`, `owner_user_id` NULL) and are deliberately
  untouched — they are revoked with their share, not their minter.

  ## The cross-org blast radius, RULED (pds-bl-deprovision-blast-radius-crosses-orgs)

  A user can be provisioned into MORE THAN ONE organization. Reachability is
  org-scoped (the bearer's `:scim_org` fence holds), but this function's
  EFFECTS used to be org-blind in two places. The ruling splits them:

    * **Sessions: the global kill is INTENDED and stays.** A `UserSession` is
      an IDENTITY bearer — it reaches every org the user belongs to and cannot
      be partially revoked, so any narrower kill would leave a live bearer
      still reaching the deprovisioning org. Fail-closed wins. The receipt's
      `sessions_revoked` therefore counts sessions BEYOND the calling org, and
      says so here rather than implying an org-scoped number.
    * **Owner-bound PATs: the org-blind kill on SOFT deprovision was a
      cross-tenant DEFECT and is scoped.** A PAT is workspace-bound, so org
      A's IdP deprovisioning a shared user must not revoke the PATs that user
      holds against org B's workspaces. Soft deprovision now revokes only the
      owner's live PATs whose `workspace_id` is in the calling org's
      workspaces — plus any with a NULL `workspace_id` (a credential bound to
      no workspace reaches the calling org too; fail-closed). HARD deprovision
      keeps the global kill: the identity row is destroyed and the FK nilifies
      `owner_user_id`, so any surviving token would become an orphaned live
      credential nobody could ever find again.
    * **HARD degrades to SOFT when the user has a seat outside the org**
      (OWNER RULING 2026-10-03 #1) or a pending access request there. Deleting
      the account would cascade to those requests through the user foreign
      key. The audit records `hard_requested: true, hard: false`.
  """
  @spec deprovision_user(Organization.t(), User.t(), keyword()) :: {:ok, map()}
  def deprovision_user(%Organization{} = org, %User{} = user, opts \\ []) do
    hard_requested = Keyword.get(opts, :hard, false)

    # The session teardown goes out after the revoke commits, so a client that
    # reconnects on it meets a revoked row (owner ruling #35, item 8).
    Accounts.with_session_teardown_after_commit(fn ->
      deprovision_in_transaction(org, user, hard_requested)
    end)
  end

  defp deprovision_in_transaction(org, user, hard_requested) do
    Repo.transaction(fn ->
      # Restore takes its users table lock before touching workspace tables.
      # Take the lock needed by DELETE before reading workspaces or resolving
      # the global audit chain, which reads the default workspace.
      if hard_requested, do: Repo.query!("LOCK TABLE public.users IN ROW EXCLUSIVE MODE", [])

      Members.lock_workspace_table_for_seats!()
      candidates = workspace_ids(org)

      # Group sync and access-request decisions lock audit chains before seats
      # or requests. Take the same locks before deprovision can delete either.
      Audit.lock_chains!([nil | candidates])

      # Seat and request creation take a key-share lock on the user. Wait for
      # them before touching their rows, then recheck for outside references.
      user_locked =
        hard_requested and
          Repo.exists?(from u in User, where: u.id == ^user.id, lock: "FOR UPDATE")

      # Transfers can commit while the audit locks are pending.
      ws_ids = Members.lock_org_workspaces!(org.id, candidates)
      {:ok, sessions_revoked} = Accounts.revoke_all_user_sessions(user)

      {:ok, {dropped, _}} =
        Members.delete_user_memberships(
          user.id,
          from(m in Membership, where: m.workspace_id in ^ws_ids)
        )

      hard = user_locked and hard_delete_allowed?(user, ws_ids)

      # BEFORE the hard-delete nilifies owner_user_id (FK on_delete: :nilify_all).
      # Soft: org-scoped (+ NULL-workspace fail-closed). Hard: global — see
      # the blast-radius ruling in the @doc above.
      tokens_revoked = revoke_owner_tokens(user, if(hard, do: :all, else: {:org, ws_ids}))

      audit(org, user, "user_deprovisioned", %{
        "hard" => hard,
        "hard_requested" => hard_requested,
        "sessions_revoked" => sessions_revoked,
        "memberships_dropped" => dropped,
        "tokens_revoked" => tokens_revoked
      })

      if hard, do: Repo.delete!(user)

      %{
        sessions_revoked: sessions_revoked,
        memberships_dropped: dropped,
        tokens_revoked: tokens_revoked,
        hard: hard,
        hard_requested: hard_requested
      }
    end)
  end

  defp hard_delete_allowed?(%User{id: user_id} = user, ws_ids) do
    not seated_outside?(user, ws_ids) and
      not AccessRequests.pending_outside_workspaces?(user_id, ws_ids)
  end

  # Read remaining seats after the deletion, including seats in workspaces
  # that transferred away while the deprovision waited for audit locks.
  defp seated_outside?(%User{id: user_id}, ws_ids) do
    Repo.exists?(
      from m in Membership,
        where:
          m.principal_type == "user" and m.principal_id == ^user_id and
            m.workspace_id not in ^ws_ids
    )
  end

  @doc """
  Is `user` still ACTIVE in `org`, READ BACK FROM STORAGE?

  SCIM's `active` has no column of its own: a user is active in an org exactly
  while their row exists AND they hold a membership in one of the org's
  workspaces — the same pair `get_org_user/2` and `list_org_users/2` resolve.
  Deprovision drops those memberships, so this read is the STORED answer to
  "did the deprovision take", not a literal the caller chose (PDS-D503).
  """
  @spec org_user_active?(Organization.t(), User.t() | binary()) :: boolean()
  def org_user_active?(%Organization{} = org, %User{id: id}), do: org_user_active?(org, id)

  def org_user_active?(%Organization{} = org, user_id) when is_binary(user_id) do
    case Repo.uuid_or_nil(user_id) do
      nil -> false
      uuid -> Repo.exists?(from(u in User, where: u.id == ^uuid)) and member_of_org?(org, uuid)
    end
  end

  def org_user_active?(_org, _), do: false

  # Stamp `revoked_at` on LIVE api_tokens owned by this user, so
  # `Auth.verify_token/1` rejects them immediately. Owner-bound PATs ONLY: share
  # tokens (`share_scope` set, `owner_user_id` NULL) never match this WHERE and
  # are left alone. Emits a `token/user_tokens_revoked` audit event when any
  # token was killed (a standing credential lifecycle event).
  #
  # `scope` is `:all` (hard deprovision — the identity is being destroyed) or
  # `{:org, ws_ids}` (soft — only the calling org's workspaces, plus
  # NULL-workspace tokens, fail-closed). See the blast-radius ruling on
  # `deprovision_user/3`.
  defp revoke_owner_tokens(%User{id: user_id} = user, scope) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    base =
      from(t in ApiToken,
        where: t.owner_user_id == ^user_id and is_nil(t.revoked_at)
      )

    query =
      case scope do
        :all ->
          base

        {:org, ws_ids} ->
          from(t in base, where: t.workspace_id in ^ws_ids or is_nil(t.workspace_id))
      end

    {n, revoked} = Repo.update_all(select(query, [t], t), set: [revoked_at: now])

    # The bulk update skips `Auth.revoke_token/1`, so send its socket teardown
    # here: an open search socket holding one of these tokens must close now,
    # not at its next frame (r4a realtime authz sweep).
    Enum.each(revoked, &Barkpark.Auth.broadcast_socket_teardown/1)

    if n > 0 do
      Audit.emit(%{
        category: "token",
        action: "user_tokens_revoked",
        subject: user.id,
        actor_type: "scim",
        metadata: %{"tokens_revoked" => n}
      })
    end

    n
  end

  # ── Org-scoped reads ───────────────────────────────────────────────────────

  @doc "A user, only if they are a member of one of `org`'s workspaces; else nil."
  @spec get_org_user(Organization.t(), binary()) :: User.t() | nil
  def get_org_user(%Organization{} = org, user_id) when is_binary(user_id) do
    # #672 class: `user_id` binds to `:binary_id` columns (Membership.principal_id,
    # User.id). A non-UUID path param would raise Ecto.Query.CastError → 400; guard the
    # cast so a malformed id folds into the existing not_found (`nil`) branch → 404.
    case Repo.uuid_or_nil(user_id) do
      nil -> nil
      uuid -> if member_of_org?(org, uuid), do: Accounts.get_user(uuid), else: nil
    end
  end

  def get_org_user(_org, _), do: nil

  @doc """
  Users provisioned into `org` (members of its workspaces), paged for SCIM.

  Opts: `:filter` (exact `userName`/email eq), `:start_index` (1-based),
  `:count` (page size). Returns `{total, page}` — `total` is the FULL match count
  (independent of the returned page) so the caller can emit a correct
  `totalResults`; `page` is the sliced, email-ordered list.
  """
  @spec list_org_users(Organization.t(), keyword()) :: {non_neg_integer(), [User.t()]}
  def list_org_users(%Organization{} = org, opts \\ []) do
    ws_ids = workspace_ids(org)
    filter = Keyword.get(opts, :filter)

    base =
      from u in User,
        join: m in Membership,
        on: m.principal_id == u.id and m.principal_type == "user",
        where: m.workspace_id in ^ws_ids

    base = if filter, do: from(u in base, where: u.email == ^filter), else: base

    # count DISTINCT users (the join can fan out across a user's workspaces)
    total =
      base
      |> select([u], u.id)
      |> distinct(true)
      |> subquery()
      |> then(&Repo.aggregate(&1, :count))

    page =
      base
      |> distinct(true)
      |> order_by([u], asc: u.email)
      |> paginate(opts)
      |> Repo.all()

    {total, page}
  end

  # SCIM ListResponse paging: 1-based `start_index` → OFFSET, `count` → LIMIT.
  defp paginate(query, opts) do
    query
    |> maybe_offset(Keyword.get(opts, :start_index))
    |> maybe_limit(Keyword.get(opts, :count))
  end

  defp maybe_offset(query, si) when is_integer(si) and si > 1,
    do: from(x in query, offset: ^(si - 1))

  defp maybe_offset(query, _), do: query

  defp maybe_limit(query, count) when is_integer(count) and count >= 0,
    do: from(x in query, limit: ^count)

  defp maybe_limit(query, _), do: query

  # ── internals ──────────────────────────────────────────────────────────────

  defp upsert_user(%Organization{id: org_id}, email) do
    case Accounts.get_user_by_email(email) do
      %User{} = user ->
        Barkpark.Sso.org_adopt(org_id, user, email)

      _ ->
        # Unusable password — SCIM users authenticate via SSO / magic-link.
        random = Base.encode16(:crypto.strong_rand_bytes(32))

        case Accounts.register_user(%{email: email, password: random}) do
          {:ok, user} -> {:ok, Accounts.confirm_provisioned_user(user)}
          err -> err
        end
    end
  end

  defp attach_to_org(user, org) do
    for ws_id <- workspace_ids(org) do
      # Idempotent: a duplicate membership hits the unique constraint → ignored.
      Tenancy.Auth.create_membership(ws_id, user.id, @provision_role, "user")
    end
  end

  defp workspace_ids(%Organization{id: id}) do
    Repo.all(from w in Workspace, where: w.organization_id == ^id, select: w.id)
  end

  defp member_of_org?(org, user_id) do
    ws_ids = workspace_ids(org)

    Repo.exists?(
      from m in Membership,
        where:
          m.principal_type == "user" and m.principal_id == ^user_id and
            m.workspace_id in ^ws_ids
    )
  end

  defp audit(org, user, action, metadata) do
    Audit.emit(%{
      category: "membership",
      action: action,
      subject: user.id,
      actor_type: "scim",
      metadata: Map.merge(%{"organization_id" => org.id}, metadata)
    })
  end

  # ── Groups (era-w4-scim-groups) ────────────────────────────────────────────

  @doc """
  Create a SCIM Group in `org` that maps to a Barkpark role. `role_name` must be
  a known role — a built-in (owner/admin/member) or a custom role defined for
  the org (or globally). Returns `{:error, :unknown_role}` otherwise.
  """
  @spec create_group(group_scope(), map()) ::
          {:ok, Group.t()} | {:error, term()}
  def create_group(%Organization{} = org, attrs) do
    create_group(group_scope(org), attrs)
  end

  def create_group(%GroupScope{organization: org, workspace_ids: ws_ids}, attrs) do
    role_name = attrs["role"] || attrs["displayName"]

    cond do
      not (is_binary(attrs["displayName"]) and attrs["displayName"] != "") ->
        {:error, :missing_display_name}

      not known_role?(ws_ids, role_name) ->
        {:error, :unknown_role}

      true ->
        %Group{}
        |> Group.changeset(%{
          organization_id: org.id,
          display_name: attrs["displayName"],
          role_name: role_name,
          external_id: attrs["externalId"]
        })
        |> Repo.insert()
        |> case do
          {:ok, group} = ok ->
            audit_group_lifecycle(org, group, "scim_group_created")
            ok

          err ->
            err
        end
    end
  end

  @doc "A group in `org` by id, or nil."
  @spec get_org_group(Organization.t(), binary()) :: Group.t() | nil
  def get_org_group(%Organization{id: oid}, id) when is_binary(id) do
    # #672 class: `id` binds to Group's `:binary_id` PK. A non-UUID path param
    # would raise Ecto.Query.CastError → 400; guard the cast so a malformed id folds
    # into the existing `nil` branch → SCIM 404.
    case Repo.uuid_or_nil(id) do
      nil -> nil
      uuid -> Repo.one(from g in Group, where: g.id == ^uuid and g.organization_id == ^oid)
    end
  end

  def get_org_group(_org, _), do: nil

  @doc """
  Groups in `org`, paged for SCIM. Opts: `:filter` (exact `displayName` eq),
  `:start_index`, `:count`. Returns `{total, page}` — `total` is the full match
  count, `page` the display-name-ordered slice.
  """
  @spec list_org_groups(Organization.t(), keyword()) :: {non_neg_integer(), [Group.t()]}
  def list_org_groups(%Organization{id: oid}, opts \\ []) do
    filter = Keyword.get(opts, :filter)
    base = from g in Group, where: g.organization_id == ^oid
    base = if filter, do: from(g in base, where: g.display_name == ^filter), else: base

    total = Repo.aggregate(base, :count)
    page = base |> order_by([g], asc: g.display_name) |> paginate(opts) |> Repo.all()

    {total, page}
  end

  @doc """
  Full-replace a group's mutable attributes (SCIM `PUT`). Only `displayName` and
  `externalId` are writable — `role_name` is the group's immutable identity. A
  rename that collides with another group in the org returns the changeset error
  (`:display_name` uniqueness) so the controller can answer 409 `uniqueness`.
  """
  @spec update_group(Organization.t(), Group.t(), map()) ::
          {:ok, Group.t()} | {:error, Ecto.Changeset.t()}
  def update_group(%Organization{}, %Group{} = group, attrs) do
    group
    |> Group.changeset(%{
      organization_id: group.organization_id,
      role_name: group.role_name,
      display_name: attrs["displayName"] || group.display_name,
      external_id: Map.get(attrs, "externalId", group.external_id)
    })
    |> Repo.update()
  end

  @doc "Run a group mutation against one snapshot of the organization's workspace IDs."
  @spec group_transaction(Organization.t(), (GroupScope.t() -> {:ok, term()} | {:error, term()})) ::
          {:ok, term()} | {:error, term()}
  def group_transaction(%Organization{} = org, fun) do
    Repo.transact(fn ->
      Members.lock_workspace_table_for_seats!()
      candidate_ids = workspace_ids(org)
      Audit.lock_chains!([nil | candidate_ids])

      # A transfer may commit while the audit locks are pending. FOR SHARE
      # rechecks ownership and prevents a transfer until these writes commit.
      ids = Members.lock_org_workspaces!(org.id, candidate_ids)

      fun.(%GroupScope{organization: org, workspace_ids: ids})
    end)
  end

  defp group_scope(org), do: %GroupScope{organization: org, workspace_ids: workspace_ids(org)}

  @doc """
  Reconcile a group's membership to EXACTLY `user_ids` (SCIM `PUT` members
  full-replace). Users newly present gain the mapped role; users dropped from the
  set revert to the default `member` role. Every add/remove is audited via
  `add_group_member`/`remove_group_member`.

  Returns `{:ok, %{added, removed, unmatched}}`, where `added`/`removed` count
  the users whose stored membership the write ACTUALLY moved and `unmatched`
  lists the supplied ids that named nobody this org can see — a malformed
  (non-UUID) id, a user never provisioned into the org, or a user belonging to
  ANOTHER organization. The previous shape counted set arithmetic (`MapSet.size`
  of the intended diff) rather than writes, so "granted three" and "granted
  nobody" reached the caller as the same number: a caller could not answer
  honestly over it, however carefully it matched (PDS-D551).

  Returns `{:error, :invalid_role}` — with NO writes applied — when the
  roster refuses a role change in any workspace.
  """
  @spec replace_group_members(group_scope(), Group.t(), [binary()]) ::
          {:ok, %{added: non_neg_integer(), removed: non_neg_integer(), unmatched: [binary()]}}
          | {:error, :invalid_role}
  def replace_group_members(%Organization{} = org, %Group{} = group, user_ids)
      when is_list(user_ids) do
    group_transaction(org, &replace_group_members(&1, group, user_ids))
  end

  def replace_group_members(%GroupScope{} = scope, %Group{} = group, user_ids)
      when is_list(user_ids) do
    {valid, malformed} = Enum.split_with(user_ids, &(Repo.uuid_or_nil(&1) != nil))
    desired = valid |> Enum.map(&Repo.uuid_or_nil/1) |> MapSet.new()
    current = group_member_ids(scope, group)

    {added, unmatched} =
      Enum.reduce(MapSet.difference(desired, current), {0, malformed}, fn uid, {n, miss} ->
        case add_group_member(scope, group, uid) do
          {:ok, _} -> {n + 1, miss}
          {:error, :no_membership} -> {n, miss ++ [uid]}
          {:error, :invalid_role} -> Repo.rollback(:invalid_role)
        end
      end)

    removed =
      Enum.reduce(MapSet.difference(current, desired), 0, fn uid, n ->
        case remove_group_member(scope, group, uid) do
          {:ok, _} -> n + 1
          {:error, :no_membership} -> n
          {:error, :invalid_role} -> Repo.rollback(:invalid_role)
        end
      end)

    {:ok, %{added: added, removed: removed, unmatched: unmatched}}
  end

  @doc """
  The org's user ids currently holding `group`'s mapped role — the group's
  membership as STORED, not as requested. A write receipt that claims members
  must be computed from this, never from the request body or from a group
  struct read before the write.
  """
  @spec group_member_ids(group_scope(), Group.t()) :: MapSet.t(binary())
  def group_member_ids(%Organization{} = org, %Group{} = group) do
    group_member_ids(group_scope(org), group)
  end

  def group_member_ids(%GroupScope{workspace_ids: ws_ids}, %Group{role_name: role_name}) do
    from(m in Membership,
      where: m.principal_type == "user" and m.workspace_id in ^ws_ids and m.role == ^role_name,
      select: m.principal_id,
      distinct: true
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc """
  The same STORED-row authority as `group_member_ids/2`, for MANY roles in ONE
  query: `%{role_name => MapSet.t(user_id)}`.

  A list response renders every group on the page, and every group's `members`
  must come from stored rows — asking per group is a query per group on a path
  whose page size is unbounded (`ScimResponse.paging/1` returns `count: nil`
  when the client sends none, and `Scim.paginate/2` applies no limit for nil,
  so an unpaged list answers for every group in the org). Batching keeps the
  cost of a page at one membership query regardless of how many groups it
  carries.

  Roles with no holders are ABSENT from the map rather than mapped to an empty
  set — callers pass their own default — and two groups may legitimately map to
  the SAME role, so each role's set fans out to every group carrying it.
  """
  @spec group_member_ids_by_role(Organization.t(), [binary()]) :: %{
          binary() => MapSet.t(binary())
        }
  def group_member_ids_by_role(%Organization{}, []), do: %{}

  def group_member_ids_by_role(%Organization{} = org, role_names) when is_list(role_names) do
    ws_ids = workspace_ids(org)

    from(m in Membership,
      where: m.principal_type == "user" and m.workspace_id in ^ws_ids and m.role in ^role_names,
      select: {m.role, m.principal_id},
      distinct: true
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {role, ids} -> {role, MapSet.new(ids)} end)
  end

  @doc """
  Delete `group` from `org`. Tenancy-scoped: the delete is filtered by
  `organization_id`, so a token for org A can never remove a group in org B.

  Returns `{:ok, deleted_count}` only when the write actually removed this org's
  own row, and `{:error, :not_found}` when it matched nothing — a cross-org id,
  or a row that vanished between a caller's read and this write.

  The previous unconditional `{:ok, n}` could not be matched honestly by any
  caller: `{:ok, 0}` satisfies a bare `{:ok, _} =`, so "removed the group" and
  "removed nothing" reached the receipt as the same value (PDS-D523). The
  outcome now lives in the tag, so a caller cannot answer success over a count
  it never read.
  """
  @spec delete_group(Organization.t(), Group.t()) :: {:ok, pos_integer()} | {:error, :not_found}
  def delete_group(%Organization{id: oid} = org, %Group{} = group) do
    {n, _} =
      Repo.delete_all(from g in Group, where: g.id == ^group.id and g.organization_id == ^oid)

    if n > 0 do
      # Only audit a delete that actually removed the org's own group — a
      # cross-org delete attempt matches nothing and is a no-op, not a
      # lifecycle event.
      audit_group_lifecycle(org, group, "scim_group_deleted")
      {:ok, n}
    else
      {:error, :not_found}
    end
  end

  @doc """
  Add `user_id` to `group`: set that user's membership role (in the org's
  workspaces) to the group's mapped role. Audited.

  `{:ok, n}` counts the matching workspace seats, including seats that already
  hold the role. A roster refusal in any workspace returns
  `{:error, :invalid_role}` and rolls back the grant. An invalid user ID or an
  ID with no matching seat in the organization returns `{:error, :no_membership}`.
  """
  @spec add_group_member(group_scope(), Group.t(), binary()) ::
          {:ok, pos_integer()} | {:error, :no_membership | :invalid_role}
  def add_group_member(%Organization{} = org, %Group{} = group, user_id) do
    group_transaction(org, &add_group_member(&1, group, user_id))
  end

  def add_group_member(%GroupScope{organization: org} = scope, %Group{} = group, user_id) do
    with user_id when not is_nil(user_id) <- Repo.uuid_or_nil(user_id),
         {:ok, n} when n > 0 <- set_member_role(scope, user_id, group.role_name) do
      audit_group(org, user_id, group, "group_member_added", group.role_name)
      {:ok, n}
    else
      {:error, :invalid_role} = error -> error
      _ -> {:error, :no_membership}
    end
  end

  @doc """
  Remove `user_id` from `group`: revert that user's membership role (in the
  org's workspaces) to the default `member`, revoking the mapped grant. Audited.

  Returns the same outcomes as `add_group_member/3`. Revoking a grant can
  be refused when the change would demote a workspace's last owner.
  """
  @spec remove_group_member(group_scope(), Group.t(), binary()) ::
          {:ok, pos_integer()} | {:error, :no_membership | :invalid_role}
  def remove_group_member(%Organization{} = org, %Group{} = group, user_id) do
    group_transaction(org, &remove_group_member(&1, group, user_id))
  end

  def remove_group_member(%GroupScope{organization: org} = scope, %Group{} = group, user_id) do
    with user_id when not is_nil(user_id) <- Repo.uuid_or_nil(user_id),
         {:ok, n} when n > 0 <- set_member_role(scope, user_id, @provision_role) do
      audit_group(org, user_id, group, "group_member_removed", @provision_role)
      {:ok, n}
    else
      {:error, :invalid_role} = error -> error
      _ -> {:error, :no_membership}
    end
  end

  # Use only the IDs covered by the transaction's audit locks. A newly
  # attached workspace may sort ahead of a chain we already hold.
  defp set_member_role(%GroupScope{organization: org, workspace_ids: ws_ids}, user_id, role_name) do
    seated_workspaces =
      Repo.all(
        from m in Membership,
          where:
            m.principal_type == "user" and m.principal_id == ^user_id and
              m.workspace_id in ^ws_ids,
          order_by: m.workspace_id,
          select: m.workspace_id
      )

    principal = %{type: :user, id: user_id}

    Enum.reduce_while(seated_workspaces, {:ok, 0}, fn ws_id, {:ok, n} ->
      # Group sync needs the write result without reading users after writing the seat.
      case Members.update_role(ws_id, principal, role_name,
             audit_actor: {"scim", org.id},
             organization_id: org.id,
             return: :membership
           ) do
        {:ok, _} -> {:cont, {:ok, n + 1}}
        {:error, :not_found} -> {:cont, {:ok, n}}
        {:error, _} -> {:halt, {:error, :invalid_role}}
      end
    end)
  end

  # A role name is known if it's a built-in or a Role row that's global or
  # scoped to one of the org's workspaces (roles are workspace-scoped).
  defp known_role?(ws_ids, role_name) when is_binary(role_name) do
    role_name in Membership.roles() or
      Repo.exists?(
        from r in Role,
          where: r.name == ^role_name and (is_nil(r.workspace_id) or r.workspace_id in ^ws_ids)
      )
  end

  defp known_role?(_org, _), do: false

  # Group create/delete lifecycle audit (membership category — a SCIM group maps
  # to a Barkpark role grant). Subject is the group id; metadata names the org,
  # display name and mapped role for the audit reader.
  defp audit_group_lifecycle(org, %Group{} = group, action) do
    Audit.emit(%{
      category: "membership",
      action: action,
      subject: group.id,
      actor_type: "scim",
      metadata: %{
        "organization_id" => org.id,
        "group" => group.display_name,
        "role" => group.role_name
      }
    })
  end

  defp audit_group(org, user_id, group, action, role_name) do
    Audit.emit(%{
      category: "membership",
      action: action,
      subject: user_id,
      actor_type: "scim",
      metadata: %{
        "organization_id" => org.id,
        "group" => group.display_name,
        "role" => role_name
      }
    })
  end
end
