defmodule Barkpark.Tenancy.Members do
  @moduledoc """
  The workspace MEMBER ADMINISTRATION surface: read the roster, seat a human,
  change a seat's role, remove a seat.

  ## Why this module exists

  Every primitive underneath it already existed — `Membership` (the table with
  its role vocabulary), `Auth.create_membership/4`, `Auth.workspace_admin?/2`,
  the custom-role widening — but nothing ever *exposed* them. The practical
  consequence, found by a real migration run: the OWNER of an instance could
  not seat their own user account in a workspace their token had created.
  `bp access grant` refuses (its no-escalation gate demands the grantor already
  hold the capability IN that workspace), and a claimed grant never writes a
  membership row at all, so it can never produce Studio visibility. The only
  path that worked was an undocumented side effect of the mobile/cloud
  app-token mint. This module is that missing surface, stated once.

  ## Scope of the roster

  A workspace seat is a `Membership` row, and there are two principal kinds, so
  the roster lists BOTH: human `user` seats and `api_token` seats. That is
  deliberate — "who can reach this workspace" is not answerable by looking at
  humans alone, and a token roster that lives somewhere else is a roster nobody
  reads. Token rows carry their label, permissions and revoked state; a token's
  SECRET is never touched here (only `token_hash` is persisted, and it is never
  selected).

  Airdrop grants are NOT seats and are deliberately absent: a grant is a
  time-boxed capability overlay resolved per request (`Barkpark.Access`), it
  writes no membership row, and folding it in here would blur "who is a member"
  with "who currently holds a link". `bp access ls` is its roster.

  ## The two rails that make this safe to expose

  1. **Last-owner protection.** `owner` is the only role that cannot be locked
     out of its own workspace, so removing or demoting the LAST owner is
     refused with `{:error, :last_owner}`. Without this rail an admin surface
     is also an admin-lockout surface: one `member-rm` on the wrong row and the
     workspace has nobody who can ever administer it again (there is no
     recovery path short of DB access). The check counts owners in the
     workspace, not seats — a workspace with two owners can lose either one.

  2. **Explicit principal kind.** A bare UUID says nothing about whether it
     names a user or a token, and reading it as the wrong kind is exactly the
     hazard `Tenancy.Auth` documents at length. Callers here pass a
     `%{type: kind, id: id}` resolved by `resolve_principal/2`, which turns an
     e-mail into a `:user` and requires the kind to be stated for a raw id.

  Every mutation returns `{:ok, _}` or a tagged `{:error, reason}` — no raises
  on ordinary denial, matching the fail-closed posture of `Tenancy.Auth`.
  """

  import Ecto.Query, warn: false

  alias Barkpark.Accounts
  alias Barkpark.Accounts.User
  alias Barkpark.Audit
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Repo
  alias Barkpark.Sso
  alias Barkpark.Tenancy.AccessRequests
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.Invitation
  alias Barkpark.Tenancy.Membership
  alias Barkpark.Tenancy.Workspace

  @owner_role "owner"

  @typedoc """
  A resolved principal reference: the kind is STATED, never inferred from the
  shape of the id.
  """
  @type principal_ref :: %{type: :user | :api_token, id: binary()}

  @typedoc "One roster row — a seat, with the identity that holds it."
  @type member_row :: %{
          principal_type: String.t(),
          principal_id: binary(),
          role: String.t(),
          identity: String.t() | nil,
          permissions: [String.t()] | nil,
          revoked: boolean() | nil,
          inserted_at: DateTime.t()
        }

  @doc """
  The workspace roster: every seat, both kinds, with the identity behind it.

  Users resolve to their e-mail, tokens to their label (never their secret).
  An identity that no longer exists — a deleted user, a purged token — still
  yields its row with `identity: nil` rather than being dropped: a seat whose
  holder vanished is precisely the kind of thing an owner needs to SEE in order
  to clean it up, and silently hiding it would make the roster lie about who
  can reach the workspace.

  Ordered owners first, then admins, then members, then custom roles — the
  order an administrator reads — and within a role band by `inserted_at`, then
  `id`. That ORDER IS TOTAL AND COMPUTED IN THE DATABASE, which is what makes
  `:limit`/`:offset` paging safe: a page boundary lands in the same place on
  every request, so page 2 neither repeats nor skips a row from page 1. The
  secondary key used to be the identity, downcased — an Elixir-side sort over
  values that live in two OTHER tables (users, api_tokens), so it could only
  ever be applied AFTER loading the whole roster. Keeping it would have meant
  keeping the unbounded read this function exists to bound.

  `opts`: `:limit` (a page size; no limit means every row, which is what the
  in-process callers that are not the HTTP surface still want) and `:offset`.
  Pair it with `count_members/2` for the grand total, passing the same filters.

  Filters (task-f9d583b3c3ee530c), both applied in SQL so paging and the total
  agree:

    * `:kind` — `:person` (user seats) or `:token` (api_token seats). Unset
      lists both.
    * `:revoked` — `:include` (the default here, so in-process callers keep
      every seat) or `:exclude`, which drops seats whose token row is revoked.
      A seat whose token was PURGED has no row to be revoked, so it stays,
      like a seat whose user was deleted: an owner must still see it.
  """
  @spec list_members(binary(), keyword()) :: [member_row()]
  def list_members(workspace_id, opts \\ [])

  def list_members(workspace_id, opts) when is_binary(workspace_id) and is_list(opts) do
    case Repo.uuid_or_nil(workspace_id) do
      nil ->
        []

      uuid ->
        memberships =
          uuid |> roster_query() |> roster_filters(opts) |> paged(opts) |> Repo.all()

        users = identities(memberships, "user")
        tokens = identities(memberships, "api_token")

        Enum.map(memberships, &decorate(&1, users, tokens))
    end
  end

  def list_members(_, _), do: []

  @doc """
  How many seats the workspace has — the grand total behind a `list_members/2`
  page, so a client can tell a short page from the last one. Takes the same
  `:kind` and `:revoked` filters, so the total counts the rows a page can show.
  """
  @spec count_members(binary(), keyword()) :: non_neg_integer()
  def count_members(workspace_id, opts \\ [])

  def count_members(workspace_id, opts) when is_binary(workspace_id) and is_list(opts) do
    case Repo.uuid_or_nil(workspace_id) do
      nil ->
        0

      uuid ->
        from(m in Membership, as: :membership, where: m.workspace_id == ^uuid)
        |> roster_filters(opts)
        |> Repo.aggregate(:count)
    end
  end

  def count_members(_, _), do: 0

  defp roster_filters(query, opts) do
    query
    |> kind_filter(Keyword.get(opts, :kind))
    |> revoked_filter(Keyword.get(opts, :revoked, :include))
  end

  defp kind_filter(query, :person), do: from(m in query, where: m.principal_type == "user")
  defp kind_filter(query, :token), do: from(m in query, where: m.principal_type == "api_token")
  defp kind_filter(query, nil), do: query

  # NOT EXISTS, not an inner join: a seat whose token row is gone must stay.
  defp revoked_filter(query, :exclude) do
    revoked =
      from(t in ApiToken,
        where: t.id == parent_as(:membership).principal_id and not is_nil(t.revoked_at),
        select: 1
      )

    from(m in query, where: m.principal_type != "api_token" or not exists(subquery(revoked)))
  end

  defp revoked_filter(query, :include), do: query

  # Owners, then admins, then members, then custom roles — the ranking the
  # Elixir-side `role_rank/1` used to apply, now expressed in SQL so it
  # survives a LIMIT instead of needing the whole roster — tie-broken by
  # inserted_at
  # and then the row id — which is unique, so the order is TOTAL. A partial
  # order here would make offset paging drop and duplicate rows silently.
  defp roster_query(workspace_uuid) do
    from(m in Membership,
      as: :membership,
      where: m.workspace_id == ^workspace_uuid,
      order_by: [
        asc:
          fragment(
            "CASE ? WHEN 'owner' THEN 0 WHEN 'admin' THEN 1 WHEN 'member' THEN 2 ELSE 3 END",
            m.role
          ),
        asc: m.inserted_at,
        asc: m.id
      ]
    )
  end

  @doc """
  Seat a HUMAN in the workspace by e-mail.

  The account is resolved through `Sso.find_or_create_user/1` — the same
  just-in-time path SSO, SCIM and the cloud app-token bridge already use — so
  seating somebody who has never signed in works, and seating somebody who has
  reuses their account. An existing UNCONFIRMED account is reclaimed first
  (`Accounts.Privacy.reclaim_unconfirmed/1`): whoever registered it never
  proved the email, so the seat must not go to their password
  (task-02cb6bfc7b54924d). JIT creation is a real side effect: the account is
  auto-confirmed with a random password and NO e-mail is sent, so the invitee
  must sign in through a channel that does not need that password (SSO, magic
  link, or a reset). Callers that need a notification must send it themselves.

  CONSENT (OWNER RULING 2026-10-03 #7): with an `actor:` (every HTTP door), a
  CONFIRMED existing account is not seated here — an invitation is stored and
  `{:ok, {:invited, row}}` returned; the seat appears when the user accepts
  (`accept_invitation/2`). A second request for the same pending pair is
  `{:error, :already_invited}`.

  `bind_on_sso: true` marks that invitation as a grant for an instance without
  mail (task-1881e6e768d1be22): it is accepted on the user's next SSO sign-in
  through the workspace's organization (`bind_sso_grants/2`). The user can
  still accept it by hand.

  `keep_password: true` seats an UNCONFIRMED account without the reclaim: a
  platform operator vouches for the address, so it is confirmed and keeps
  its password and sessions (`{:ok, {:kept_password, row}}`). It keeps
  whatever credentials the account holds (passkeys, tokens, second factor),
  so it is safe only when the operator knows the person seated set them. The
  caller must have checked that the actor is an operator. It changes nothing
  for a confirmed or new account.

  `consented: true` seats a confirmed account at once even with an `actor:`:
  the user asked for the seat (an approved access request,
  `Tenancy.AccessRequests.approve/4`). The role ceiling still applies.

  Refuses `{:error, :already_member}` rather than silently re-roling an
  existing seat — changing a role is `update_role/3`, and an "add" that quietly
  overwrote a role would be a privilege change disguised as a no-op.
  """
  @spec add_user_member(binary(), String.t(), String.t(), keyword()) ::
          {:ok, member_row()}
          | {:ok, {:reclaimed, member_row()}}
          | {:ok, {:kept_password, member_row()}}
          | {:ok, {:invited, invitation_row()}}
          | {:error, atom() | Ecto.Changeset.t()}
  def add_user_member(workspace_id, email, role, opts \\ [])
      when is_binary(workspace_id) and is_binary(email) and is_binary(role) do
    with :ok <- role_ceiling(opts[:actor], workspace_id, nil, role),
         {:ok, email} <- normalize_email(email),
         existing = Accounts.get_user_by_email(email),
         %User{} = user <- existing || Sso.find_or_create_user(email),
         nil <- TenancyAuth.membership(user.id, workspace_id, :user) do
      if invite?(existing, opts),
        do: invite(workspace_id, user, email, role, opts),
        else: seat_now(workspace_id, user, email, role, opts)
    else
      {:error, reason} -> {:error, reason}
      %Membership{} -> {:error, :already_member}
      _ -> {:error, :user_unavailable}
    end
  end

  # OWNER RULING 2026-10-03 #7: an HTTP door (an `actor` is present) seating a
  # CONFIRMED existing account creates an invitation the user must accept;
  # nothing is seated until they do. A brand-new email (JIT-created here) and
  # an UNCONFIRMED account (reclaimed first: nobody proved that email, so
  # there is no owner whose consent the seat could bypass) are seated
  # directly, as before. Internal callers (no actor) keep direct seating.
  # `consented: true` (an approved access request, `Tenancy.AccessRequests`):
  # the user asked for this seat, so it is seated now; the actor's role
  # ceiling still applies.
  defp invite?(%User{confirmed_at: %{}}, opts),
    do: not is_nil(opts[:actor]) and opts[:consented] != true

  defp invite?(_existing, _opts), do: false

  # `keep_password: true` on an UNCONFIRMED account: a platform operator
  # vouches for the address (`Accounts.confirm_account_by_operator/2`, the
  # act `mix barkpark.user.confirm` performs), so it is confirmed, not
  # reclaimed, and its password and sessions stay. The door checks that the
  # caller may say so; confirm and seat commit together. Answers
  # `{:kept_password, row}`.
  defp seat_now(workspace_id, %User{confirmed_at: nil} = user, email, role, opts) do
    if opts[:keep_password] == true,
      do: seat_vouched(workspace_id, user, email, role, opts[:actor]),
      else: seat_reclaimed(workspace_id, user, email, role)
  end

  defp seat_now(workspace_id, user, email, role, _opts),
    do: seat_reclaimed(workspace_id, user, email, role)

  defp seat_vouched(workspace_id, user, email, role, actor) do
    Repo.transaction(fn ->
      confirmed = Accounts.confirm_account_by_operator(user, actor)

      case TenancyAuth.create_membership(workspace_id, confirmed.id, role, "user") do
        {:ok, membership} -> {:kept_password, decorate(membership, %{user.id => email}, %{})}
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # An unconfirmed account answers `{:reclaimed, row}` so the door can tell
  # the admin that the account's password and sessions are gone. A confirmed
  # or JIT-created account answers the bare row.
  defp seat_reclaimed(workspace_id, user, email, role) do
    with {:ok, reclaimed} <- Accounts.Privacy.reclaim_unconfirmed(user),
         {:ok, membership} <-
           TenancyAuth.create_membership(workspace_id, reclaimed.id, role, "user") do
      row = decorate(membership, %{reclaimed.id => email}, %{})
      if is_nil(user.confirmed_at), do: {:ok, {:reclaimed, row}}, else: {:ok, row}
    end
  end

  defp invite(workspace_id, user, email, role, opts) do
    %Invitation{}
    |> Invitation.changeset(
      %{
        workspace_id: workspace_id,
        user_id: user.id,
        role: role,
        invited_by: actor_ref(opts[:actor]),
        bind_on_sso: opts[:bind_on_sso] == true
      },
      valid_role_names(workspace_id)
    )
    |> Repo.insert()
    |> case do
      {:ok, invitation} ->
        {:ok, {:invited, invitation_row(invitation, email)}}

      {:error, %Ecto.Changeset{} = changeset} ->
        if unique_violation?(changeset),
          do: {:error, :already_invited},
          else: {:error, changeset}
    end
  end

  defp unique_violation?(%Ecto.Changeset{errors: errors}) do
    Enum.any?(errors, fn {_field, {_msg, meta}} -> meta[:constraint] == :unique end)
  end

  defp actor_ref(%ApiToken{id: id}), do: "api_token:" <> id
  defp actor_ref(%User{id: id}), do: "user:" <> id
  defp actor_ref(_), do: nil

  @typedoc "A pending invitation as the roster API renders it."
  @type invitation_row :: %{
          id: binary(),
          workspace_id: binary(),
          email: String.t() | nil,
          role: String.t(),
          invited_by: String.t() | nil,
          bind_on_sso: boolean(),
          inserted_at: DateTime.t()
        }

  defp invitation_row(%Invitation{} = i, email) do
    %{
      id: i.id,
      workspace_id: i.workspace_id,
      email: email,
      role: i.role,
      invited_by: i.invited_by,
      bind_on_sso: i.bind_on_sso,
      inserted_at: i.inserted_at
    }
  end

  @doc "Pending invitations of a workspace (the admin's view), oldest first."
  @spec list_invitations(binary()) :: [invitation_row()]
  def list_invitations(workspace_id) when is_binary(workspace_id) do
    case Repo.uuid_or_nil(workspace_id) do
      nil ->
        []

      ws ->
        from(i in Invitation,
          join: u in User,
          on: u.id == i.user_id,
          where: i.workspace_id == ^ws,
          order_by: [asc: i.inserted_at, asc: i.id],
          select: {i, u.email}
        )
        |> Repo.all()
        |> Enum.map(fn {i, email} -> invitation_row(i, email) end)
    end
  end

  @doc "Withdraw a pending invitation of this workspace; `{:error, :not_found}` otherwise."
  @spec cancel_invitation(binary(), binary()) :: {:ok, invitation_row()} | {:error, :not_found}
  def cancel_invitation(workspace_id, invitation_id) do
    with %Invitation{} = i <- get_invitation(invitation_id),
         true <- i.workspace_id == workspace_id,
         # A row deleted meanwhile deletes nothing here.
         {1, _} <- Repo.delete_all(from x in Invitation, where: x.id == ^i.id) do
      {:ok, invitation_row(i, nil)}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "The signed-in user's own pending invitations, with each workspace's slug and name."
  @spec list_invitations_for_user(binary()) :: [map()]
  def list_invitations_for_user(user_id) when is_binary(user_id) do
    case Repo.uuid_or_nil(user_id) do
      nil ->
        []

      uid ->
        from(i in Invitation,
          join: w in assoc(i, :workspace),
          where: i.user_id == ^uid,
          order_by: [asc: i.inserted_at, asc: i.id],
          select: %{
            id: i.id,
            workspace_id: w.id,
            workspace: w.slug,
            workspace_name: w.name,
            role: i.role,
            inserted_at: i.inserted_at
          }
        )
        |> Repo.all()
    end
  end

  @doc """
  Accept an invitation addressed to `user_id`: the seat is created with the
  invited role and the invitation deleted, in one transaction. Someone else's
  invitation answers `{:error, :not_found}` (no oracle).
  """
  @spec accept_invitation(binary(), binary()) :: {:ok, member_row()} | {:error, term()}
  def accept_invitation(user_id, invitation_id) do
    Repo.transaction(fn ->
      # Match restore and hard deprovision before touching invitations or seats.
      with uid when is_binary(uid) <- Repo.uuid_or_nil(user_id),
           true <- Accounts.lock_user_for_reference(uid),
           %Invitation{user_id: ^uid} = i <- get_invitation(invitation_id),
           {:ok, membership} <- accept_seat(i),
           # Seat before invitation, as in every other path that takes both. A
           # row withdrawn meanwhile deletes nothing, and the seat rolls back.
           {1, _} <- Repo.delete_all(from x in Invitation, where: x.id == ^i.id) do
        membership
      else
        {:error, reason} -> Repo.rollback(reason)
        _ -> Repo.rollback(:not_found)
      end
    end)
    |> case do
      {:ok, membership} ->
        announce_seats_changed(membership.workspace_id)
        {:ok, decorate_one(membership)}

      error ->
        error
    end
  end

  @doc """
  Accept every grant (`bind_on_sso: true` invitation) addressed to `user_id`
  in a workspace of `org_id`. Called on a successful SSO sign-in through that
  organization's connection, before just-in-time provisioning, so the granted
  role is the one the seat gets. Grants in other organizations' workspaces
  stay pending. Returns the number of seats bound.
  """
  @spec bind_sso_grants(binary(), binary()) :: non_neg_integer()
  def bind_sso_grants(org_id, user_id) when is_binary(org_id) and is_binary(user_id) do
    from(i in Invitation,
      join: w in Barkpark.Tenancy.Workspace,
      on: w.id == i.workspace_id,
      where: i.user_id == ^user_id and i.bind_on_sso == true and w.organization_id == ^org_id,
      select: i.id
    )
    |> Repo.all()
    |> Enum.count(fn id -> match?({:ok, _}, accept_invitation(user_id, id)) end)
  end

  def bind_sso_grants(_org_id, _user_id), do: 0

  # Already seated by another path meanwhile: the existing seat stands.
  defp accept_seat(%Invitation{} = i) do
    case TenancyAuth.membership(i.user_id, i.workspace_id, :user) do
      %Membership{} = m -> {:ok, m}
      nil -> TenancyAuth.create_membership(i.workspace_id, i.user_id, i.role, "user")
    end
  end

  @doc "Decline (delete) an invitation addressed to `user_id`."
  @spec decline_invitation(binary(), binary()) :: :ok | {:error, :not_found}
  def decline_invitation(user_id, invitation_id) do
    with %Invitation{user_id: ^user_id} = i <- get_invitation(invitation_id),
         # A row deleted meanwhile deletes nothing here.
         {1, _} <- Repo.delete_all(from x in Invitation, where: x.id == ^i.id) do
      :ok
    else
      _ -> {:error, :not_found}
    end
  end

  defp get_invitation(id) when is_binary(id) do
    case Repo.uuid_or_nil(id) do
      nil -> nil
      uuid -> Repo.get(Invitation, uuid)
    end
  end

  defp get_invitation(_), do: nil

  @doc """
  Change an existing seat's role.

  Refuses to demote the last owner (`{:error, :last_owner}`) and to touch a
  seat that does not exist (`{:error, :not_found}`). The role itself is
  validated by the membership changeset, which accepts the built-ins plus this
  workspace's custom roles — so a typo is a changeset error, not a silent
  no-role seat.

  With `actor:`, only an owner moves a seat onto or off `owner`
  (`{:error, :owner_required}`). A token seat is never given admin authority
  its token's permissions lack (`{:error, :role_exceeds_token}`).

  Each transition and its audit event commit together. Trusted synchronizers
  identify their service with `audit_actor: {type, id}`. Pass
  `return_audit_id: true` to receive `{:ok, {member, audit_id}}` so a related
  event can reference the transition. Setting the current role returns a nil audit ID.
  Pass `return: :membership` for the stored seat without loading the principal's identity.
  """
  @spec update_role(binary(), principal_ref(), String.t(), keyword()) ::
          {:ok, member_row() | Membership.t() | {member_row() | Membership.t(), integer() | nil}}
          | {:error, atom() | Ecto.Changeset.t()}
  def update_role(workspace_id, %{type: type, id: principal_id}, role, opts \\ [])
      when is_binary(workspace_id) and is_binary(role) do
    with ws when is_binary(ws) <- Repo.uuid_or_nil(workspace_id),
         {:ok, result} <-
           Repo.transaction(fn ->
             # Keep the audit lock ahead of the seat lock, including when
             # approval or directory sync updates seats in a larger transaction.
             lock_workspace_table_for_seats!()
             Audit.lock_chain!(ws)
             change_role(ws, type, principal_id, role, opts)
           end),
         {:ok, updated, audit_id} <- result do
      announce_seats_changed(updated.workspace_id)
      member = if opts[:return] == :membership, do: updated, else: decorate_one(updated)
      if opts[:return_audit_id], do: {:ok, {member, audit_id}}, else: {:ok, member}
    else
      nil -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  defp change_role(ws, type, principal_id, role, opts) do
    with %Membership{} = seat <- lock_role_seat(ws, type, principal_id),
         :ok <- role_ceiling(opts[:actor], ws, seat.role, role),
         false <- demotes_last_owner?(seat, role),
         {:ok, updated} <-
           seat
           |> Membership.changeset(%{role: role}, valid_role_names(ws))
           |> Repo.update() do
      with :ok <- token_ceiling(type, updated),
           {:ok, audit_id} <- audit_role_change(seat, updated.role, opts) do
        {:ok, updated, audit_id}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    else
      nil -> {:error, :not_found}
      true -> {:error, :last_owner}
      {:error, _} = error -> error
    end
  end

  defp lock_role_seat(ws, type, principal_id) do
    with %Membership{id: id} <- TenancyAuth.membership(principal_id, ws, type) do
      Repo.one(from m in Membership, where: m.id == ^id, lock: "FOR UPDATE")
    end
  end

  @doc """
  Append a role transition inside the transaction that updates the locked seat.
  OIDC uses this entry point because its organization mappings apply their own
  owner policy.
  """
  @spec audit_role_change(Membership.t(), String.t(), keyword()) ::
          {:ok, integer() | nil} | {:error, term()}
  def audit_role_change(%Membership{role: role}, role, _opts), do: {:ok, nil}

  def audit_role_change(%Membership{} = seat, role, opts) do
    {actor_type, actor_id} = role_audit_actor(opts[:actor], opts[:audit_actor])

    metadata = %{
      "principal_type" => seat.principal_type,
      "from_role" => seat.role,
      "to_role" => role
    }

    metadata =
      if org_id = opts[:organization_id],
        do: Map.put(metadata, "organization_id", org_id),
        else: metadata

    with {:ok, event} <-
           Audit.emit(%{
             category: "membership",
             action: "role_changed",
             subject: seat.principal_id,
             actor_type: actor_type,
             actor_id: actor_id,
             workspace_id: seat.workspace_id,
             metadata: metadata
           }) do
      {:ok, event.id}
    end
  end

  defp role_audit_actor(%ApiToken{id: id}, _), do: {"token", id}
  defp role_audit_actor(%User{id: id}, _), do: {"user", id}
  defp role_audit_actor(nil, {type, id}), do: {type, id}
  defp role_audit_actor(_, _), do: {"system", nil}

  @doc """
  Remove a seat and delete that user's pending access requests and invitation
  in the workspace, in one transaction.

  Refuses to remove the last owner (`{:error, :last_owner}`). Removing a token
  seat revokes nothing — the token keeps existing and simply loses its
  membership in THIS workspace, which is the correct blast radius for a
  per-workspace roster operation. Killing the credential itself is
  `Barkpark.Auth.revoke_token/1`.
  """
  @spec remove_member(binary(), principal_ref(), keyword()) ::
          {:ok, member_row()} | {:error, atom()}
  def remove_member(workspace_id, %{type: type, id: principal_id}, opts \\ [])
      when is_binary(workspace_id) do
    with ws when is_binary(ws) <- Repo.uuid_or_nil(workspace_id),
         id when is_binary(id) <- Repo.uuid_or_nil(principal_id),
         {:ok, result} <-
           Repo.transaction(fn ->
             lock_workspace_table_for_seats!()
             Audit.lock_chain!(ws)

             if type == :user do
               memberships =
                 from m in Membership,
                   where:
                     m.workspace_id == ^ws and m.principal_type == "user" and
                       m.principal_id == ^id

               AccessRequests.lock_pending_for_removal(id, memberships)
             end

             with %Membership{} = seat <- lock_role_seat(ws, type, id),
                  :ok <- role_ceiling(opts[:actor], ws, seat.role, nil),
                  false <- demotes_last_owner?(seat, nil) do
               delete_with_pending(seat)
             else
               nil -> {:error, :not_found}
               true -> {:error, :last_owner}
               {:error, _} = error -> error
             end
           end),
         {:ok, deleted} <- result do
      announce_seats_changed(deleted.workspace_id)
      {:ok, decorate_one(deleted)}
    else
      nil -> {:error, :not_found}
      {:error, %Ecto.Changeset{}} -> {:error, :delete_failed}
      {:error, _} = error -> error
    end
  end

  @doc "Acquire the workspace relation lock before audit chains and seat relations."
  @spec lock_workspace_table_for_seats!() :: :ok
  def lock_workspace_table_for_seats! do
    Repo.query!("LOCK TABLE public.workspaces IN ROW SHARE MODE", [])
    :ok
  end

  @doc "After locking the candidate audit chains, lock the workspaces still in the organization."
  @spec lock_org_workspaces!(binary(), [binary()]) :: [binary()]
  def lock_org_workspaces!(organization_id, candidate_ids) do
    Repo.all(
      from w in Workspace,
        where: w.id in ^candidate_ids and w.organization_id == ^organization_id,
        order_by: w.id,
        select: w.id,
        lock: "FOR SHARE"
    )
  end

  @doc """
  Delete a user's seats matched by `scope`, and their pending requests and
  invitations in the workspaces they lost, in the same transaction. The caller
  supplies the removal policy through the query. Returns the count and
  workspace/role pairs.
  """
  @spec delete_user_memberships(binary(), Ecto.Queryable.t()) ::
          {:ok, {non_neg_integer(), [{binary(), String.t()}]}}
  def delete_user_memberships(user_id, scope) do
    memberships =
      from m in scope, where: m.principal_type == "user" and m.principal_id == ^user_id

    Repo.transaction(fn ->
      # Restore locks workspaces before the member tables. Callers that lock
      # audit chains already hold this.
      lock_workspace_table_for_seats!()
      AccessRequests.lock_pending_for_removal(user_id, memberships)

      {count, removed} =
        Repo.delete_all(from m in memberships, select: {m.workspace_id, m.role})

      delete_pending(user_id, Enum.map(removed, &elem(&1, 0)))

      {count, removed}
    end)
  end

  # What is still pending for a user in the workspaces they just lost. Runs
  # after the seat delete: approval, acceptance and erasure also take the seat
  # before the invitation.
  defp delete_pending(user_id, workspace_ids) do
    {:ok, _} = AccessRequests.close_pending(user_id, workspace_ids)

    Repo.delete_all(
      from i in Invitation, where: i.user_id == ^user_id and i.workspace_id in ^workspace_ids
    )
  end

  # ── The role ceiling (OWNER RULING 2026-10-03 #5) ─────────────────────────
  #
  # Only an OWNER grants, changes or removes the `owner` role: an admin who
  # could do it would promote itself and then demote or remove the real
  # owners, which the last-owner rail cannot stop (the attacker is an owner
  # by then) and which unlocks owner-only ceremonies (chat-host enrolment).
  # `actor` is the caller's principal (`%ApiToken{}` or `%User{}`); no actor
  # means an internal caller (seeds, tests, provisioning code), which this
  # ceiling does not govern — every HTTP door passes one.
  defp role_ceiling(nil, _workspace_id, _from, _to), do: :ok

  defp role_ceiling(actor, workspace_id, from, to) do
    if @owner_role in [from, to] and not TenancyAuth.workspace_owner?(actor, workspace_id),
      do: {:error, :owner_required},
      else: :ok
  end

  # Check the role itself. The holder's current access cannot hide a role
  # that the token is ineligible to hold.
  defp token_ceiling(:api_token, %Membership{
         principal_id: token_id,
         workspace_id: ws_id,
         role: role
       }) do
    if TenancyAuth.token_role_allowed?(Repo.get(ApiToken, token_id), role, ws_id),
      do: :ok,
      else: {:error, :role_exceeds_token}
  end

  defp token_ceiling(_type, _membership), do: :ok

  @doc """
  Resolve a caller-supplied principal reference.

  Accepts an e-mail (resolved to an EXISTING user — never JIT-created here;
  removing or re-roling somebody should not be able to conjure the account it
  then operates on) or a raw UUID whose kind is stated by `default_type`.
  Returns `{:error, :unknown_principal}` when an e-mail names nobody, and
  `{:error, :invalid_principal}` for a reference that is neither.
  """
  @spec resolve_principal(String.t(), :user | :api_token) ::
          {:ok, principal_ref()} | {:error, atom()}
  def resolve_principal(ref, default_type \\ :user)

  def resolve_principal(ref, default_type) when is_binary(ref) do
    cond do
      String.contains?(ref, "@") ->
        case Accounts.get_user_by_email(String.trim(ref)) do
          %User{id: id} -> {:ok, %{type: :user, id: id}}
          _ -> {:error, :unknown_principal}
        end

      is_binary(Repo.uuid_or_nil(ref)) ->
        {:ok, %{type: default_type, id: ref}}

      true ->
        {:error, :invalid_principal}
    end
  end

  def resolve_principal(_, _), do: {:error, :invalid_principal}

  @doc """
  The API tokens holding a seat in this workspace, newest first.

  This is the token INVENTORY an owner needs to answer "which credentials can
  reach my workspace, and are any of them stale?" — `Barkpark.Auth.list_tokens/1`
  answers a different question (every token bound to a DATASET string) and is
  not workspace-scoped, so it cannot serve this. Secrets are never selected;
  the row carries id, label, permissions, kind and lifecycle stamps only.
  """
  @spec list_workspace_tokens(binary()) :: [map()]
  def list_workspace_tokens(workspace_id, opts \\ [])

  def list_workspace_tokens(workspace_id, opts) when is_binary(workspace_id) and is_list(opts) do
    case Repo.uuid_or_nil(workspace_id) do
      nil ->
        []

      uuid ->
        Repo.all(
          paged(
            from(t in ApiToken,
              join: m in Membership,
              on: m.principal_id == t.id and m.principal_type == "api_token",
              where: m.workspace_id == ^uuid,
              # `desc: t.inserted_at` ALONE is a partial order — two tokens
              # minted in the same microsecond can swap places between the two
              # requests that read page 1 and page 2, which silently drops one
              # and repeats the other. `asc: t.id` makes it total.
              order_by: [desc: t.inserted_at, asc: t.id],
              select: %{
                id: t.id,
                label: t.label,
                name: t.name,
                kind: t.kind,
                permissions: t.permissions,
                dataset: t.dataset,
                # True only when the mint named a dataset; NULL (older rows) reads false.
                dataset_bound: coalesce(t.dataset_bound, false),
                role: m.role,
                revoked_at: t.revoked_at,
                expires_at: t.expires_at,
                last_used_at: t.last_used_at,
                inserted_at: t.inserted_at
              }
            ),
            opts
          )
        )
    end
  end

  def list_workspace_tokens(_, _), do: []

  @doc """
  How many tokens hold a seat here — the grand total behind a
  `list_workspace_tokens/2` page.
  """
  @spec count_workspace_tokens(binary()) :: non_neg_integer()
  def count_workspace_tokens(workspace_id) when is_binary(workspace_id) do
    case Repo.uuid_or_nil(workspace_id) do
      nil ->
        0

      uuid ->
        Repo.aggregate(
          from(t in ApiToken,
            join: m in Membership,
            on: m.principal_id == t.id and m.principal_type == "api_token",
            where: m.workspace_id == ^uuid
          ),
          :count
        )
    end
  end

  def count_workspace_tokens(_), do: 0

  # A page window applied IN THE DATABASE. `:limit` absent means "every row" —
  # the in-process callers keep the old whole-list behaviour, while the HTTP
  # surface always passes one.
  defp paged(query, opts) do
    query =
      case Keyword.get(opts, :limit) do
        limit when is_integer(limit) and limit > 0 -> from(q in query, limit: ^limit)
        _ -> query
      end

    case Keyword.get(opts, :offset) do
      offset when is_integer(offset) and offset > 0 -> from(q in query, offset: ^offset)
      _ -> query
    end
  end

  @doc """
  True when the token holds a seat in this workspace.

  The cross-tenant rail for token revocation: an admin of workspace A must not
  be able to revoke a credential that belongs only to workspace B by guessing
  its id. Revocation endpoints call this FIRST and 404 on false — an id that
  names no seat here is indistinguishable from an id that does not exist,
  which is the correct answer to give a caller with no business knowing.
  """
  @spec token_member?(binary(), binary()) :: boolean()
  def token_member?(workspace_id, token_id)
      when is_binary(workspace_id) and is_binary(token_id) do
    match?(%Membership{}, TenancyAuth.membership(token_id, workspace_id, :api_token))
  end

  def token_member?(_, _), do: false

  @doc """
  Every workspace seat `token_id` holds, as `%{workspace_id, workspace_slug,
  role}` maps ordered by slug — the answer to "where can this token go?"
  (`GET /v1/tokens/current`, `bp whoami -o json`). A token reads only its own
  seats through that route, so nothing here crosses tenants.
  """
  @spec token_memberships(binary()) :: [map()]
  def token_memberships(token_id) when is_binary(token_id) do
    case Repo.uuid_or_nil(token_id) do
      nil ->
        []

      uuid ->
        Repo.all(
          from m in Membership,
            join: w in Barkpark.Tenancy.Workspace,
            on: w.id == m.workspace_id,
            where: m.principal_type == "api_token" and m.principal_id == ^uuid,
            order_by: w.slug,
            select: %{workspace_id: m.workspace_id, workspace_slug: w.slug, role: m.role}
        )
    end
  end

  def token_memberships(_), do: []

  # ── internals ──────────────────────────────────────────────────────────────

  defp delete_with_pending(membership) do
    case Repo.delete(membership) do
      {:ok, deleted} ->
        if membership.principal_type == "user",
          do: delete_pending(membership.principal_id, [membership.workspace_id])

        {:ok, deleted}

      {:error, changeset} ->
        Repo.rollback(changeset)
    end
  end

  @doc """
  Tell every open LiveView mounted in `workspace_id` that its seat roster
  changed (r4a realtime authz sweep). A seat is checked when a socket mounts;
  without this a member removed or demoted kept an open Studio tab reading the
  workspace until the browser reconnected. `BarkparkWeb.LiveScope` subscribes
  and re-runs its read admission on this message. Call it AFTER the change is
  committed, so the re-check sees the new roster.
  """
  @spec announce_seats_changed(binary() | nil) :: :ok
  def announce_seats_changed(workspace_id) when is_binary(workspace_id) do
    Phoenix.PubSub.broadcast(
      Barkpark.PubSub,
      seats_topic(workspace_id),
      {:workspace_seats_changed, workspace_id}
    )
  end

  def announce_seats_changed(_workspace_id), do: :ok

  @doc "The PubSub topic `announce_seats_changed/1` publishes on."
  @spec seats_topic(binary()) :: String.t()
  def seats_topic(workspace_id) when is_binary(workspace_id),
    do: "workspace_seats:" <> workspace_id

  # A demotion is only dangerous when it takes the LAST owner off the owner
  # role. Re-setting an owner to `owner` is a no-op and must not be refused.
  defp demotes_last_owner?(%Membership{role: @owner_role} = membership, new_role)
       when new_role != @owner_role,
       do: last_owner?(membership)

  defp demotes_last_owner?(_membership, _new_role), do: false

  defp last_owner?(%Membership{workspace_id: workspace_id, id: id}) do
    owners =
      Repo.aggregate(
        from(m in Membership,
          where: m.workspace_id == ^workspace_id and m.role == ^@owner_role and m.id != ^id
        ),
        :count
      )

    owners == 0
  end

  defp valid_role_names(workspace_id) do
    # Mirrors `Tenancy.Auth.create_membership/4`: built-ins plus this
    # workspace's custom roles, so an update accepts exactly what a create
    # would. Kept as a query here rather than exported from Auth to avoid
    # widening that module's public surface for one caller.
    custom =
      Repo.all(
        from(r in Barkpark.Tenancy.Role,
          where: r.workspace_id == ^workspace_id or is_nil(r.workspace_id),
          select: r.name
        )
      )

    Enum.uniq(Membership.roles() ++ custom)
  end

  defp identities(memberships, "user") do
    ids = for %{principal_type: "user", principal_id: id} <- memberships, do: id

    if ids == [] do
      %{}
    else
      Repo.all(from(u in User, where: u.id in ^ids, select: {u.id, u.email})) |> Map.new()
    end
  end

  defp identities(memberships, "api_token") do
    ids = for %{principal_type: "api_token", principal_id: id} <- memberships, do: id

    if ids == [] do
      %{}
    else
      from(t in ApiToken,
        where: t.id in ^ids,
        select: {t.id, %{label: t.label, permissions: t.permissions, revoked_at: t.revoked_at}}
      )
      |> Repo.all()
      |> Map.new()
    end
  end

  defp decorate_one(%Membership{principal_type: type} = membership) do
    decorate(
      membership,
      identities([membership], "user"),
      identities([membership], "api_token")
    )
    |> Map.put(:principal_type, type)
  end

  defp decorate(%Membership{principal_type: "user"} = m, users, _tokens) do
    %{
      principal_type: "user",
      principal_id: m.principal_id,
      role: m.role,
      identity: Map.get(users, m.principal_id),
      permissions: nil,
      revoked: nil,
      inserted_at: m.inserted_at
    }
  end

  defp decorate(%Membership{principal_type: "api_token"} = m, _users, tokens) do
    token = Map.get(tokens, m.principal_id)

    %{
      principal_type: "api_token",
      principal_id: m.principal_id,
      role: m.role,
      identity: token && token.label,
      permissions: token && token.permissions,
      revoked: token && not is_nil(token.revoked_at),
      inserted_at: m.inserted_at
    }
  end

  defp normalize_email(email) do
    case String.trim(email) do
      "" ->
        {:error, :invalid_email}

      trimmed ->
        if String.contains?(trimmed, "@"), do: {:ok, trimmed}, else: {:error, :invalid_email}
    end
  end
end
