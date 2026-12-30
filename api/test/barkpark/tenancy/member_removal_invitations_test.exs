defmodule Barkpark.Tenancy.MemberRemovalInvitationsTest do
  @moduledoc """
  Removing a user's seat also deletes that user's pending invitation to the
  same workspace, in the same transaction. Other people's invitations,
  invitations to other workspaces and invitations made after the removal stay.

  `async: false`: two tests create a trigger on `workspace_invitations`, which
  locks the table against other writers until the sandbox rolls it back. The
  lock order is covered in `workspace_restore_roster_race_test.exs`.
  """
  use Barkpark.DataCase, async: false

  import Barkpark.AccountsFixtures
  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Scim, Sso, Tenancy}
  alias Barkpark.Tenancy.{AccessRequests, Invitation, Members, Membership}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth

  setup do
    n = System.unique_integer([:positive])

    {:ok, org} = Tenancy.create_organization(%{slug: "removal-#{n}", name: "Removal"})
    {:ok, ws} = Tenancy.assign_workspace_to_organization(create_workspace!(), org.id)

    %{
      org: org,
      ws: ws,
      elsewhere: create_workspace!(),
      admin: register_user("removal-admin-#{n}@example.com"),
      user: register_user("removal-user-#{n}@example.com"),
      other: register_user("removal-other-#{n}@example.com")
    }
  end

  # An invitation can only be made before the seat, so the order is always
  # invite, then seat (here directly, as a sign-in would).
  defp invite!(ctx, ws, user) do
    {:ok, {:invited, row}} =
      Members.add_user_member(ws.id, user.email, "member", actor: ctx.admin)

    row
  end

  defp seat!(ws, user) do
    {:ok, seat} = TenancyAuth.create_membership(ws.id, user.id, "member", "user")
    seat
  end

  defp seated?(ws, user), do: not is_nil(TenancyAuth.membership(user.id, ws.id, :user))

  defp pending?(%{id: id}), do: not is_nil(Repo.get(Invitation, id))

  defp remove(:remove_member, ctx) do
    assert {:ok, %{identity: identity}} =
             Members.remove_member(ctx.ws.id, %{type: :user, id: ctx.user.id})

    assert identity == ctx.user.email
  end

  defp remove(:delete_user_memberships, ctx) do
    scope = from m in Membership, where: m.workspace_id == ^ctx.ws.id
    ws_id = ctx.ws.id

    assert {:ok, {1, [{^ws_id, "member"}]}} = Members.delete_user_memberships(ctx.user.id, scope)
  end

  defp remove(:scim_deprovision, ctx),
    do: assert({:ok, %{memberships_dropped: 1}} = Scim.deprovision_user(ctx.org, ctx.user))

  defp remove(:sso_unmapped, ctx) do
    connection = %{
      id: Ecto.UUID.generate(),
      organization_id: ctx.org.id,
      group_role_mappings: %{}
    }

    assert Sso.remove_unmapped_user(connection, ctx.user) == 1
  end

  defp remove(:cloud_deprovision, ctx),
    do: assert({:ok, %{memberships_dropped: 1}} = Auth.deprovision_cloud_user(ctx.user.email))

  for path <- [
        :remove_member,
        :delete_user_memberships,
        :scim_deprovision,
        :sso_unmapped,
        :cloud_deprovision
      ] do
    @path path

    test "#{path} deletes the user's pending invitation to that workspace and no other", ctx do
      own = invite!(ctx, ctx.ws, ctx.user)
      others = invite!(ctx, ctx.ws, ctx.other)
      elsewhere = invite!(ctx, ctx.elsewhere, ctx.user)
      seat!(ctx.ws, ctx.user)

      remove(@path, ctx)

      refute seated?(ctx.ws, ctx.user)
      refute pending?(own)
      assert pending?(others)
      assert pending?(elsewhere)

      assert Members.accept_invitation(ctx.user.id, own.id) == {:error, :not_found}
      refute seated?(ctx.ws, ctx.user)
    end
  end

  for path <- [:remove_member, :delete_user_memberships] do
    @path path

    test "after #{path} the user can be invited again and accept", ctx do
      invite!(ctx, ctx.ws, ctx.user)
      seat!(ctx.ws, ctx.user)
      remove(@path, ctx)

      again = invite!(ctx, ctx.ws, ctx.user)
      assert pending?(again)
      assert {:ok, %{role: "member"}} = Members.accept_invitation(ctx.user.id, again.id)
      assert seated?(ctx.ws, ctx.user)
    end

    test "#{path} keeps the seat, request and invitation when the invitation cannot be deleted",
         ctx do
      invitation = invite!(ctx, ctx.ws, ctx.user)
      seat!(ctx.ws, ctx.user)
      assert {:ok, _} = AccessRequests.request(ctx.user, ctx.ws.slug, nil, "admin")
      refuse_invitation_deletes!()

      assert_raise Postgrex.Error, ~r/bp_test_refuse_invitation_delete/, fn ->
        remove(@path, ctx)
      end

      assert seated?(ctx.ws, ctx.user)
      assert pending?(invitation)
      assert [%{status: "pending"}] = AccessRequests.list_for_user(ctx.user.id)
    end
  end

  test "the invitation follows the account, however the email was typed", ctx do
    assert {:ok, {:invited, own}} =
             Members.add_user_member(ctx.ws.id, String.upcase(ctx.user.email), "member",
               actor: ctx.admin
             )

    seat!(ctx.ws, ctx.user)

    assert {:ok, principal} = Members.resolve_principal(String.capitalize(ctx.user.email))
    assert {:ok, _} = Members.remove_member(ctx.ws.id, principal)
    refute pending?(own)
  end

  test "a refused removal leaves the invitation", ctx do
    own = invite!(ctx, ctx.ws, ctx.user)
    {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, ctx.user.id, "owner", "user")

    assert Members.remove_member(ctx.ws.id, %{type: :user, id: ctx.user.id}) ==
             {:error, :last_owner}

    assert seated?(ctx.ws, ctx.user)
    assert pending?(own)
  end

  test "removing a token seat leaves invitations alone", ctx do
    raw = "removal-token-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "removal token", "production", ["read"])
    {:ok, _} = TenancyAuth.create_membership(ctx.ws.id, token.id, "member", "api_token")
    others = invite!(ctx, ctx.ws, ctx.other)

    assert {:ok, %{principal_type: "api_token", identity: "removal token"}} =
             Members.remove_member(ctx.ws.id, %{type: :api_token, id: token.id})

    refute Members.token_member?(ctx.ws.id, token.id)
    assert pending?(others)
  end

  # Rolled back with the sandbox.
  defp refuse_invitation_deletes! do
    Repo.query!("""
    CREATE FUNCTION bp_test_refuse_invitation_delete() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      RAISE EXCEPTION 'bp_test_refuse_invitation_delete';
    END
    $$
    """)

    Repo.query!("""
    CREATE TRIGGER bp_test_refuse_invitation_delete_trg BEFORE DELETE ON workspace_invitations
    FOR EACH ROW EXECUTE FUNCTION bp_test_refuse_invitation_delete()
    """)
  end
end
