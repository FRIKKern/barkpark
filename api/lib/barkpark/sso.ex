defmodule Barkpark.Sso do
  @moduledoc """
  Shared SSO helpers. `jit_provision/3` is just-in-time provisioning: on first
  SSO login, give the authenticated User a membership in the organization's
  workspaces (idempotent), so an SSO user gains access without a separate SCIM
  push. The role defaults to `member`; SCIM group→role sync (era-w4) refines it.
  """
  import Ecto.Query, warn: false
  require Logger

  alias Barkpark.{Accounts, Audit, Repo}
  alias Barkpark.Accounts.User
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Workspace

  @default_role "member"

  @doc """
  Record an SSO/social login on the audit trail. Emits an `auth`/`sso_login`
  event with the provider and (optional) organization. Called from every SSO
  callback so "who signed in via which IdP, when" is on the tamper-evident log.
  """
  @spec record_login(User.t(), String.t(), binary() | nil, map()) :: :ok
  def record_login(%User{id: uid}, provider, org_id \\ nil, metadata \\ %{}) do
    Barkpark.Audit.emit(%{
      category: "auth",
      action: "sso_login",
      subject: uid,
      actor_type: "user",
      actor_id: uid,
      metadata: Map.merge(metadata, %{"provider" => provider, "organization_id" => org_id})
    })

    :ok
  end

  @doc """
  Record a FAILED SSO callback on the audit trail (era-w8-sso-mfa-binding).
  Emits an `auth`/`sso_login_failed` event with the provider, the targeted org
  slug (nil for app-level social login), and the failure reason. Before this,
  only the success path audited — a forged assertion, replayed state, or failed
  token exchange left no trail.
  """
  @spec record_login_failure(String.t(), String.t() | nil, term()) :: :ok
  def record_login_failure(provider, org_slug, reason) do
    Barkpark.Audit.emit(%{
      category: "auth",
      action: "sso_login_failed",
      subject: org_slug,
      actor_type: "anonymous",
      metadata: %{
        "provider" => provider,
        "org_slug" => org_slug,
        "reason" => reason_string(reason)
      }
    })

    :ok
  end

  defp reason_string(reason) when is_binary(reason), do: reason
  defp reason_string(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp reason_string(reason), do: inspect(reason)

  @doc """
  Find-or-create the SSO-authenticated User by `email`. New accounts get an
  unusable local password (they sign in via the IdP) and are confirmed (the IdP
  vouched for the identity). Shared by the OIDC / SAML flows and the app-token
  exchange (mobile charter D5).

  Race-safe (charter D5): the get-then-insert window means two concurrent
  same-email JIT calls can BOTH see "no user" — the loser's insert then hits
  the `users_email_index` unique constraint. `jit_create_user/1` absorbs that
  leg conflict-safely and re-fetches the winner's row, so both callers get the
  same User instead of the loser crashing with a MatchError.
  """
  @spec find_or_create_user(String.t()) :: User.t()
  def find_or_create_user(email) when is_binary(email) do
    case Accounts.get_user_by_email(email) do
      %User{} = user -> user
      _ -> jit_create_user(email)
    end
  end

  @doc """
  The user an ENTERPRISE (org-bound SAML/OIDC) login signs in as.

  An org's IdP is tenant-controlled, so the email it asserts is a claim, not a
  proof. A brand-new email is created (JIT) exactly as before. An email that
  already has an account is adopted only when the org can vouch for it: the
  user already holds a seat in one of the org's workspaces, or the email's
  domain is a VERIFIED domain of this org. Otherwise
  `{:error, :email_not_owned_by_org}`: without this check any org's IdP could
  assert another org's (or an operator's) email and receive their session.
  """
  @spec org_login_user(binary(), String.t()) ::
          {:ok, User.t()} | {:error, :email_not_owned_by_org}
  def org_login_user(org_id, email) when is_binary(org_id) and is_binary(email) do
    case Accounts.get_user_by_email(email) do
      %User{} = user -> org_adopt(org_id, user, email)
      _ -> {:ok, jit_create_user(email)}
    end
  end

  @doc """
  Adopt the EXISTING `user` for an org SSO login, or refuse.

    * Seated in one of the org's workspaces: the org already vouched for THIS
      account, so it is adopted as it is.
    * Not seated, but the email's domain is a verified domain of the org: the
      IdP proved the email, not the account. An UNCONFIRMED account is
      reclaimed first (`Privacy.reclaim_unconfirmed/1`), because whoever
      registered it never proved the email (task-0abbf88fd420360d).
    * Otherwise `{:error, :email_not_owned_by_org}`.
  """
  @spec org_adopt(binary(), User.t(), String.t()) ::
          {:ok, User.t()} | {:error, term()}
  def org_adopt(org_id, %User{id: uid} = user, email) when is_binary(org_id) do
    cond do
      org_member?(org_id, uid) -> {:ok, user}
      org_owns_email_domain?(org_id, email) -> Barkpark.Accounts.Privacy.reclaim_unconfirmed(user)
      true -> {:error, :email_not_owned_by_org}
    end
  end

  @doc """
  True when org `org_id` may sign in as the EXISTING `user` asserted by its
  IdP: the user is already seated in one of the org's workspaces, or `email`'s
  domain is a verified domain of this org. See `org_login_user/2`.
  """
  @spec org_may_adopt?(binary(), User.t(), String.t()) :: boolean()
  def org_may_adopt?(org_id, %User{id: uid}, email) when is_binary(org_id) do
    org_member?(org_id, uid) or org_owns_email_domain?(org_id, email)
  end

  defp org_member?(org_id, uid) do
    Repo.exists?(
      from m in Tenancy.Membership,
        join: w in Workspace,
        on: w.id == m.workspace_id,
        where:
          w.organization_id == ^org_id and m.principal_type == "user" and
            m.principal_id == ^uid
    )
  end

  defp org_owns_email_domain?(org_id, email) do
    case Barkpark.Sso.Domains.verified_for_email(email) do
      %{organization_id: ^org_id} -> true
      _ -> false
    end
  end

  # Public @doc false seam so the D5 race test can drive the "checked nil, then
  # somebody else inserted" leg DETERMINISTICALLY (the controller-seam testing
  # convention). Not part of the SSO API — callers go through
  # `find_or_create_user/1`.
  @doc false
  @spec jit_create_user(String.t()) :: User.t()
  def jit_create_user(email) when is_binary(email) do
    random = Base.encode16(:crypto.strong_rand_bytes(32))

    case Accounts.register_user(%{email: email, password: random}) do
      {:ok, user} ->
        Accounts.confirm_provisioned_user(user)

      {:error, %Ecto.Changeset{}} ->
        # Conflict-safe insert leg: the registration changeset declares
        # `unique_constraint(:email)`, so a concurrent same-email insert lands
        # here as a changeset error (never an Ecto.ConstraintError raise). The
        # row exists NOW — re-fetch and return the winner's user. Anything else
        # (a genuinely invalid email) still fails loudly below.
        case Accounts.get_user_by_email(email) do
          %User{} = user ->
            user

          _ ->
            raise "SSO JIT provisioning failed for #{email}: " <>
                    "insert rejected and no existing user found"
        end
    end
  end

  @doc """
  Provision `user` into every workspace of `org_id` as `role`. Idempotent — an
  existing membership hits the unique constraint and is left as-is. Returns the
  number of workspaces targeted.
  """
  @spec jit_provision(binary(), User.t(), String.t()) :: non_neg_integer()
  def jit_provision(org_id, %User{id: uid}, role \\ @default_role) when is_binary(org_id) do
    ws_ids = Repo.all(from w in Workspace, where: w.organization_id == ^org_id, select: w.id)

    for ws_id <- ws_ids do
      Tenancy.Auth.create_membership(ws_id, uid, role, "user")
    end

    length(ws_ids)
  end

  # Built-in rank for picking ONE role when several mapped groups match.
  # Custom roles rank below the built-ins and tie-break alphabetically, so the
  # outcome is deterministic whatever order the IdP lists groups in.
  @builtin_rank %{"owner" => 3, "admin" => 2, "member" => 1}

  @doc """
  Resolve the role an OIDC connection's group→role mappings grant for `claims`
  (era-w7). Reads the connection's `groups_claim` (string or list), intersects
  with the ADMIN-CONFIGURED `group_role_mappings`, and returns the
  highest-ranked mapped role — or nil when the claim is absent, empty, or
  matches no mapping. Claims can only SELECT among configured mappings: an
  unmapped group name grants nothing, so there is no escalation path from
  tenant-supplied tokens.
  """
  @spec resolve_group_role(struct(), map()) :: String.t() | nil
  def resolve_group_role(%{groups_claim: claim, group_role_mappings: mappings}, claims)
      when is_map(mappings) and map_size(mappings) > 0 do
    groups =
      case Map.get(claims || %{}, claim || "groups") do
        list when is_list(list) -> Enum.filter(list, &is_binary/1)
        one when is_binary(one) -> [one]
        _ -> []
      end

    groups
    |> Enum.flat_map(fn g ->
      case Map.get(mappings, g) do
        role when is_binary(role) -> [role]
        _ -> []
      end
    end)
    |> case do
      [] -> nil
      roles -> Enum.max_by(roles, fn r -> {Map.get(@builtin_rank, r, 0), inverse_alpha(r)} end)
    end
  end

  def resolve_group_role(_connection, _claims), do: nil

  # max_by prefers the LARGER tuple; for equal ranks we want the alphabetically
  # FIRST custom role, so compare on the negated codepoints.
  defp inverse_alpha(s), do: s |> String.to_charlist() |> Enum.map(&(-&1))

  @doc """
  Authoritative role sync for group-mapped logins: set `role` on the user's
  EXISTING memberships across the org's workspaces (mirrors SCIM group-sync
  semantics — the IdP's current groups win, including downgrades). Returns the
  number of memberships updated. Only called when a mapping actually resolved;
  an absent groups claim never touches existing roles.

  With `BARKPARK_OIDC_KEEP_OWNER` on, a sync never removes a workspace's last
  owner. Where the user is the only owner, the membership keeps `owner` and a
  warning is logged.
  """
  @spec set_org_member_role(binary(), binary(), String.t()) :: non_neg_integer()
  def set_org_member_role(org_id, user_id, role)
      when is_binary(org_id) and is_binary(user_id) and is_binary(role) do
    {:ok, count} =
      Repo.transaction(fn ->
        ws_ids = lock_org_seats!(org_id)

        kept =
          if role == "owner" or not keep_owner?(),
            do: [],
            else: sole_owner_workspaces(ws_ids, user_id)

        if kept != [] do
          Logger.warning(
            "[Sso] kept user #{user_id} as owner of #{length(kept)} workspace(s) in org " <>
              "#{org_id}: the group mapping gave #{role}, which would leave no owner"
          )
        end

        sync_org_seats(ws_ids -- kept, org_id, user_id, role)
      end)

    count
  end

  defp lock_org_seats!(org_id) do
    Tenancy.Members.lock_workspace_table_for_seats!()
    candidates = Repo.all(from w in Workspace, where: w.organization_id == ^org_id, select: w.id)
    Audit.lock_chains!(candidates)
    Tenancy.Members.lock_org_workspaces!(org_id, candidates)
  end

  # OIDC's configured mappings are authoritative across the organization.
  # Capture the previous roles under lock and use the roster's audit event.
  defp sync_org_seats(ws_ids, org_id, user_id, role) do
    seats =
      Repo.all(
        from m in Tenancy.Membership,
          where:
            m.principal_type == "user" and m.principal_id == ^user_id and
              m.workspace_id in ^ws_ids and m.role != ^role,
          lock: "FOR UPDATE"
      )

    ids = Enum.map(seats, & &1.id)

    {count, _} =
      Repo.update_all(
        from(m in Tenancy.Membership, where: m.id in ^ids),
        set: [role: role, updated_at: DateTime.utc_now()]
      )

    Enum.each(seats, fn seat ->
      case Tenancy.Members.audit_role_change(seat, role,
             audit_actor: {"oidc", org_id},
             organization_id: org_id
           ) do
        {:ok, _} -> :ok
        {:error, reason} -> Repo.rollback(reason)
      end
    end)

    count
  end

  @doc """
  Take away what an OIDC connection gave `user` after a sign-in whose groups
  match no mapping, on a connection with `require_group_match` on. Removes the
  user's seats, pending requests and invitations in the org's workspaces where
  they hold a mapped role or the default `member` role. Other seats stay, and so does a
  workspace's last owner, as in `Tenancy.Members.remove_member/3`. When a seat
  was removed, the user's live sessions are revoked. Each removed seat gets a
  `membership`/`sso_seat_removed` audit row in its workspace. Returns the
  number of seats removed.
  """
  @spec remove_unmapped_user(struct(), User.t()) :: non_neg_integer()
  def remove_unmapped_user(%{organization_id: org_id} = c, %User{id: uid} = user)
      when is_binary(org_id) do
    roles = Enum.uniq([@default_role | Map.values(c.group_role_mappings || %{})])

    {:ok, {n, removed}} =
      Repo.transact(fn ->
        ws_ids = lock_org_seats!(org_id)
        removable = ws_ids -- sole_owner_workspaces(ws_ids, uid)

        scope =
          from m in Tenancy.Membership, where: m.workspace_id in ^removable and m.role in ^roles

        Tenancy.Members.delete_user_memberships(uid, scope)
      end)

    Enum.each(removed, fn {ws_id, role} ->
      Tenancy.Members.announce_seats_changed(ws_id)

      Barkpark.Audit.emit(%{
        category: "membership",
        action: "sso_seat_removed",
        subject: uid,
        actor_type: "system",
        workspace_id: ws_id,
        metadata: %{
          "organization_id" => org_id,
          "connection_id" => c.id,
          "role" => role,
          "reason" => "no_mapped_group"
        }
      })
    end)

    if n > 0 do
      {:ok, revoked} = Accounts.revoke_all_user_sessions(user)

      Logger.info(
        "[Sso] removed #{n} seat(s) in org #{org_id} from user #{uid}: no mapped group; " <>
          "revoked #{revoked} session(s)"
      )
    end

    n
  end

  @doc "Is `BARKPARK_OIDC_KEEP_OWNER` on? Off by default."
  @spec keep_owner?() :: boolean()
  def keep_owner?, do: Application.get_env(:barkpark, :oidc_keep_owner, false) == true

  @doc "Does any workspace of `org_id` have a user owner?"
  @spec org_has_owner?(binary() | nil) :: boolean()
  def org_has_owner?(org_id) when is_binary(org_id) do
    Repo.exists?(
      from m in Tenancy.Membership,
        join: w in Workspace,
        on: w.id == m.workspace_id,
        where: w.organization_id == ^org_id and m.principal_type == "user" and m.role == "owner"
    )
  end

  def org_has_owner?(_), do: false

  # Workspaces among `ws_ids` where `user_id` is the only user owner.
  defp sole_owner_workspaces([], _user_id), do: []

  defp sole_owner_workspaces(ws_ids, user_id) do
    Repo.all(
      from m in Tenancy.Membership,
        as: :m,
        where:
          m.workspace_id in ^ws_ids and m.principal_type == "user" and
            m.principal_id == ^user_id and m.role == "owner",
        where:
          not exists(
            from o in Tenancy.Membership,
              where:
                o.workspace_id == parent_as(:m).workspace_id and o.principal_type == "user" and
                  o.role == "owner" and o.principal_id != ^user_id
          ),
        select: m.workspace_id
    )
  end
end
