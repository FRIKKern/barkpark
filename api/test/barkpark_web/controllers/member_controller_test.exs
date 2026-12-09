defmodule BarkparkWeb.MemberControllerTest do
  @moduledoc """
  The workspace roster surface: `/w/:ws/p/:proj/v1/members` (+ the token
  inventory beside it).

  What these tests are FOR. The endpoints exist because an instance owner could
  not seat their own user account in a workspace their token had created — so
  the suite pins the seating path itself, and then the two rails that make an
  admin surface safe to hand somebody:

    * **Last-owner protection.** Demoting or removing the workspace's last
      owner is refused. Without this, one wrong call leaves a workspace nobody
      can ever administer again (no recovery short of DB access). Both the
      demote and the remove leg are pinned, AND the pass-through case (a second
      owner exists) is pinned too — a rail that refuses everything would pass a
      one-sided test while being useless.
    * **Cross-tenant isolation.** An admin of A must not read, re-role, remove
      or REVOKE anything in B. The oracle is that B's seat is indistinguishable
      from a seat that does not exist (404), and — the part a status assertion
      alone would miss — that B's rows are still intact afterwards.
  """
  use BarkparkWeb.ConnCase, async: true

  import Barkpark.TenancyFixtures
  import Ecto.Query

  alias Barkpark.Audit.Event
  alias Barkpark.Auth
  alias Barkpark.Repo
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.Members
  alias Barkpark.Tenancy.Membership

  @dataset "production"

  # A denial of the CREDENTIAL, either shape. The scoped read pipeline resolves
  # bearers softly, so a rejected token continues as anonymous and is refused on
  # membership (403) rather than on authentication (401).
  @denials [401, 403]

  setup do
    %{ws: ws, project: project, admin_raw: admin_raw, token: admin_token} =
      workspace_with_admin("a")

    %{ws: other_ws, project: other_project, admin_raw: other_admin_raw} =
      workspace_with_admin("b")

    %{
      ws: ws,
      project: project,
      admin_raw: admin_raw,
      admin_token: admin_token,
      other_ws: other_ws,
      other_project: other_project,
      other_admin_raw: other_admin_raw
    }
  end

  # A workspace with a project and an api_token holding an ADMIN seat — the
  # shape `:scoped_admin` demands (authority is the membership ROLE, not the
  # token's global permissions).
  defp workspace_with_admin(tag) do
    ws = create_workspace!("roster-#{tag}-#{System.unique_integer([:positive])}")
    project = create_project!(ws)
    raw = "roster-#{tag}-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "roster-#{tag}", @dataset, ["read", "write", "admin"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "admin", "api_token")
    %{ws: ws, project: project, admin_raw: raw, token: token}
  end

  defp req(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("content-type", "application/json")
  end

  defp base(ws, project), do: "/w/#{ws.slug}/p/#{project.slug}/v1"

  defp seat_user!(ws, email, role) do
    {:ok, member} = Members.add_user_member(ws.id, email, role)
    member
  end

  defp unique_email(tag \\ "person"),
    do: "#{tag}-#{System.unique_integer([:positive])}@example.com"

  defp seats(ws_id),
    do: Repo.all(from(m in Membership, where: m.workspace_id == ^ws_id))

  describe "the admin gate" do
    # OBSERVED SHAPE, not a preference: a bearer-less request is denied by the
    # workspace-ROLE gate (403 reason "workspace_role_required"), not by
    # RequireToken (401). That is the whole `:scoped_admin` pipeline's existing
    # behaviour — every route on it answers the same way — so this suite pins
    # what the pipeline does rather than asserting a 401 it has never returned.
    # The 401-vs-403 nit for anonymous callers belongs to the pipeline, not to
    # this endpoint, and is reported separately.
    test "no bearer → denied (403 from the role gate, per the pipeline)", %{
      ws: ws,
      project: project
    } do
      body = scoped_conn() |> get("#{base(ws, project)}/members") |> json_response(403)
      assert body["error"]["code"] == "forbidden"
    end

    test "a MEMBER seat cannot administer the roster, even holding global admin perms",
         %{ws: ws, project: project} do
      raw = "mere-member-#{System.unique_integer([:positive])}"
      {:ok, token} = Auth.create_token(raw, "mere-member", @dataset, ["read", "write", "admin"])
      {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "member", "api_token")

      # The whole point of the :scoped_admin gate: authority is the membership
      # ROLE. A globally-privileged token seated as `member` is not an admin here.
      assert req(raw) |> get("#{base(ws, project)}/members") |> json_response(403)
    end
  end

  describe "roster (index)" do
    test "lists BOTH human and token seats, with identities and never a secret",
         %{ws: ws, project: project, admin_raw: admin_raw} do
      email = unique_email("rostered")
      seat_user!(ws, email, "member")

      body = req(admin_raw) |> get("#{base(ws, project)}/members") |> json_response(200)
      members = body["members"]

      user_row = Enum.find(members, &(&1["principal_type"] == "user"))
      token_row = Enum.find(members, &(&1["principal_type"] == "api_token"))

      assert user_row["identity"] == email
      assert user_row["role"] == "member"
      # The token seat from the fixture — the roster answers "who can reach
      # this workspace", which is not answerable from humans alone.
      assert token_row["identity"] == "roster-a"
      assert token_row["role"] == "admin"

      # No secret material may ride along in any row.
      refute body |> Jason.encode!() |> String.contains?("token_hash")
      refute body |> Jason.encode!() |> String.contains?(admin_raw)
    end

    test "a person carries their display name, null when unset; a token seat has none",
         %{ws: ws, project: project, admin_raw: admin_raw} do
      named = unique_email("named")
      unnamed = unique_email("unnamed")
      seat_user!(ws, named, "member")
      seat_user!(ws, unnamed, "member")

      {:ok, _} =
        named
        |> Barkpark.Accounts.get_user_by_email()
        |> Barkpark.Accounts.update_display_name(%{"display_name" => "Ada Lovelace"})

      members =
        req(admin_raw)
        |> get("#{base(ws, project)}/members")
        |> json_response(200)
        |> Map.get("members")

      by_identity = Map.new(members, &{&1["identity"], &1})
      assert by_identity[named]["display_name"] == "Ada Lovelace"
      assert Map.has_key?(by_identity[unnamed], "display_name")
      assert by_identity[unnamed]["display_name"] == nil
      refute Map.has_key?(by_identity["roster-a"], "display_name")
    end

    test "owners sort before admins before members", %{
      ws: ws,
      project: project,
      admin_raw: admin_raw
    } do
      seat_user!(ws, unique_email("zowner"), "owner")
      seat_user!(ws, unique_email("amember"), "member")

      roles =
        req(admin_raw)
        |> get("#{base(ws, project)}/members")
        |> json_response(200)
        |> Map.fetch!("members")
        |> Enum.map(& &1["role"])

      assert roles == Enum.sort_by(roles, &%{"owner" => 0, "admin" => 1, "member" => 2}[&1])
    end
  end

  describe "seating a human (create)" do
    test "seats by e-mail and writes a user-principal membership row",
         %{ws: ws, project: project, admin_raw: admin_raw} do
      email = unique_email("seated")

      body =
        req(admin_raw)
        |> post("#{base(ws, project)}/members", Jason.encode!(%{email: email, role: "admin"}))
        |> json_response(201)

      assert body["member"]["identity"] == email
      assert body["member"]["role"] == "admin"

      # The row itself is the deliverable — a 201 that wrote nothing would pass
      # a body-only assertion.
      row =
        Repo.one(
          from(m in Membership,
            where:
              m.workspace_id == ^ws.id and m.principal_type == "user" and
                m.principal_id == ^body["member"]["principal_id"]
          )
        )

      assert row.role == "admin"
    end

    test "defaults to the member role", %{ws: ws, project: project, admin_raw: admin_raw} do
      body =
        req(admin_raw)
        |> post("#{base(ws, project)}/members", Jason.encode!(%{email: unique_email()}))
        |> json_response(201)

      assert body["member"]["role"] == "member"
    end

    test "seating the same person twice is a 409, never a silent re-role",
         %{ws: ws, project: project, admin_raw: admin_raw} do
      email = unique_email("twice")
      seat_user!(ws, email, "member")

      body =
        req(admin_raw)
        |> post("#{base(ws, project)}/members", Jason.encode!(%{email: email, role: "admin"}))
        |> json_response(409)

      assert body["error"]["code"] == "already_member"

      # And the role really did NOT change — the danger of a silent re-role is
      # that it is a privilege change wearing an "add" costume.
      assert [%Membership{role: "member"}] =
               Repo.all(
                 from(m in Membership,
                   where: m.workspace_id == ^ws.id and m.principal_type == "user"
                 )
               )
    end

    test "a blank e-mail is a 422", %{ws: ws, project: project, admin_raw: admin_raw} do
      assert req(admin_raw)
             |> post("#{base(ws, project)}/members", Jason.encode!(%{email: "   "}))
             |> json_response(422)
    end
  end

  describe "role changes (update) — last-owner rail" do
    test "changes a role by e-mail and audits the transition once", ctx do
      email = unique_email("promotable")
      member = seat_user!(ctx.ws, email, "member")
      path = "#{base(ctx.ws, ctx.project)}/members/#{email}"

      for _ <- 1..2 do
        body =
          req(ctx.admin_raw)
          |> patch(path, Jason.encode!(%{role: "admin"}))
          |> json_response(200)

        assert body["member"]["role"] == "admin"
      end

      assert [event] =
               Repo.all(
                 from e in Event,
                   where: e.workspace_id == ^ctx.ws.id and e.action == "role_changed"
               )

      assert event.category == "membership"
      assert event.subject == member.principal_id
      assert event.actor_type == "token"
      assert event.actor_id == ctx.admin_token.id

      assert event.metadata == %{
               "principal_type" => "user",
               "from_role" => "member",
               "to_role" => "admin"
             }
    end

    # Owner ruling #5: only an owner manages the owner role, so the rail is
    # exercised by the workspace's ONLY owner (a token) demoting itself.
    test "REFUSES to demote the last owner", %{ws: ws, project: project} do
      %{raw: owner_raw, token: owner_token} = owner_token!(ws)

      body =
        req(owner_raw)
        |> patch(
          "#{base(ws, project)}/members/#{owner_token.id}?principal_type=api_token",
          Jason.encode!(%{role: "member"})
        )
        |> json_response(409)

      assert body["error"]["code"] == "last_owner"
      assert %Membership{role: "owner"} = TenancyAuth.membership(owner_token, ws.id)
    end

    test "ALLOWS demoting an owner when another owner remains — the rail is not a wall",
         %{ws: ws, project: project} do
      %{raw: owner_raw} = owner_token!(ws)
      first = unique_email("owner-one")
      seat_user!(ws, first, "owner")

      assert req(owner_raw)
             |> patch("#{base(ws, project)}/members/#{first}", Jason.encode!(%{role: "member"}))
             |> json_response(200)
    end

    test "an unknown role is a 422 from the changeset", %{
      ws: ws,
      project: project,
      admin_raw: admin_raw
    } do
      email = unique_email("typo")
      seat_user!(ws, email, "member")

      assert req(admin_raw)
             |> patch("#{base(ws, project)}/members/#{email}", Jason.encode!(%{role: "adnim"}))
             |> json_response(422)
    end

    test "an e-mail nobody holds is a 404", %{ws: ws, project: project, admin_raw: admin_raw} do
      assert req(admin_raw)
             |> patch(
               "#{base(ws, project)}/members/nobody-#{System.unique_integer([:positive])}@example.com",
               Jason.encode!(%{role: "admin"})
             )
             |> json_response(404)
    end
  end

  describe "removal (delete) — last-owner rail" do
    test "removes a seat", %{ws: ws, project: project, admin_raw: admin_raw} do
      email = unique_email("removable")
      seat_user!(ws, email, "member")
      before = length(seats(ws.id))

      assert req(admin_raw)
             |> delete("#{base(ws, project)}/members/#{email}")
             |> json_response(200)

      assert length(seats(ws.id)) == before - 1
    end

    test "REFUSES to remove the last owner, and the seat survives",
         %{ws: ws, project: project} do
      %{raw: owner_raw, token: owner_token} = owner_token!(ws)

      body =
        req(owner_raw)
        |> delete("#{base(ws, project)}/members/#{owner_token.id}?principal_type=api_token")
        |> json_response(409)

      assert body["error"]["code"] == "last_owner"
      assert %Membership{role: "owner"} = TenancyAuth.membership(owner_token, ws.id)
    end
  end

  # OWNER RULING 2026-10-03 #5 (task-6bb5d87128f68d7c, task-e70881a7dd2bedb4):
  # only an owner grants, changes or removes the owner role; an admin manages
  # member, admin and custom roles; a re-role never lifts a token seat above
  # the token's own permissions.
  describe "role ceiling — only owners manage owners (ruling #5)" do
    test "an admin cannot promote itself to owner", %{ws: ws, project: project} do
      %{raw: raw, token: token} = workspace_admin_token!(ws)

      body =
        req(raw)
        |> patch(
          "#{base(ws, project)}/members/#{token.id}?principal_type=api_token",
          Jason.encode!(%{role: "owner"})
        )
        |> json_response(403)

      assert body["error"]["code"] == "owner_required"
      assert %Membership{role: "admin"} = TenancyAuth.membership(token, ws.id)
    end

    test "an admin cannot seat a new owner, and no account is created",
         %{ws: ws, project: project, admin_raw: admin_raw} do
      email = unique_email("new-owner")

      body =
        req(admin_raw)
        |> post("#{base(ws, project)}/members", Jason.encode!(%{email: email, role: "owner"}))
        |> json_response(403)

      assert body["error"]["code"] == "owner_required"
      refute Barkpark.Accounts.get_user_by_email(email)
    end

    test "an admin cannot demote an owner", %{ws: ws, project: project, admin_raw: admin_raw} do
      first = unique_email("owner-a")
      second = unique_email("owner-b")
      seat_user!(ws, first, "owner")
      seat_user!(ws, second, "owner")

      body =
        req(admin_raw)
        |> patch("#{base(ws, project)}/members/#{first}", Jason.encode!(%{role: "member"}))
        |> json_response(403)

      assert body["error"]["code"] == "owner_required"
      assert length(owner_rows(ws.id)) == 2
    end

    test "an admin cannot remove an owner", %{ws: ws, project: project, admin_raw: admin_raw} do
      first = unique_email("owner-x")
      second = unique_email("owner-y")
      seat_user!(ws, first, "owner")
      seat_user!(ws, second, "owner")

      body =
        req(admin_raw)
        |> delete("#{base(ws, project)}/members/#{first}")
        |> json_response(403)

      assert body["error"]["code"] == "owner_required"
      assert length(owner_rows(ws.id)) == 2
    end

    test "an owner promotes a member to owner, and removes another owner",
         %{ws: ws, project: project} do
      %{raw: owner_raw} = owner_token!(ws)
      email = unique_email("rising")
      seat_user!(ws, email, "member")

      assert req(owner_raw)
             |> patch("#{base(ws, project)}/members/#{email}", Jason.encode!(%{role: "owner"}))
             |> json_response(200)

      assert req(owner_raw)
             |> delete("#{base(ws, project)}/members/#{email}")
             |> json_response(200)
    end

    test "an owner seats a new owner by e-mail", %{ws: ws, project: project} do
      %{raw: owner_raw} = owner_token!(ws)

      body =
        req(owner_raw)
        |> post(
          "#{base(ws, project)}/members",
          Jason.encode!(%{email: unique_email("seated-owner"), role: "owner"})
        )
        |> json_response(201)

      assert body["member"]["role"] == "owner"
    end

    test "an admin still demotes and removes admins and members",
         %{ws: ws, project: project, admin_raw: admin_raw} do
      email = unique_email("plain-admin")
      seat_user!(ws, email, "admin")

      assert req(admin_raw)
             |> patch("#{base(ws, project)}/members/#{email}", Jason.encode!(%{role: "member"}))
             |> json_response(200)

      assert req(admin_raw)
             |> delete("#{base(ws, project)}/members/#{email}")
             |> json_response(200)
    end

    test "nobody lifts a read-only token seat to admin or owner",
         %{ws: ws, project: project, admin_raw: admin_raw} do
      %{raw: owner_raw} = owner_token!(ws)
      raw = "ceiling-reader-#{System.unique_integer([:positive])}"
      {:ok, reader} = Auth.create_token(raw, "reader", @dataset, ["read"])
      {:ok, _} = TenancyAuth.create_membership(ws.id, reader.id, "member", "api_token")
      path = "#{base(ws, project)}/members/#{reader.id}?principal_type=api_token"

      for {caller, role} <- [{admin_raw, "admin"}, {owner_raw, "admin"}, {owner_raw, "owner"}] do
        body =
          req(caller)
          |> patch(path, Jason.encode!(%{role: role}))
          |> json_response(403)

        assert body["error"]["code"] == "role_exceeds_token"
      end

      assert %Membership{role: "member"} = TenancyAuth.membership(reader, ws.id)
      refute TenancyAuth.workspace_admin?(reader, ws.id)
    end
  end

  defp owner_token!(ws) do
    raw = "roster-owner-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "roster-owner", @dataset, ["read", "write", "admin"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "owner", "api_token")
    %{raw: raw, token: token}
  end

  defp workspace_admin_token!(ws) do
    raw = "roster-admin-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "roster-admin", @dataset, ["read", "write", "admin"])
    {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "admin", "api_token")
    %{raw: raw, token: token}
  end

  defp owner_rows(ws_id),
    do: Repo.all(from(m in Membership, where: m.workspace_id == ^ws_id and m.role == "owner"))

  describe "cross-tenant isolation" do
    test "an admin of A cannot see B's roster", %{
      ws: ws,
      project: project,
      other_ws: other_ws,
      other_project: other_project,
      admin_raw: admin_raw
    } do
      seat_user!(other_ws, unique_email("b-only"), "member")

      # A's admin against B's scope: the workspace-role gate denies.
      assert req(admin_raw)
             |> get("#{base(other_ws, other_project)}/members")
             |> json_response(403)

      # …and A's own roster does not contain B's people.
      identities =
        req(admin_raw)
        |> get("#{base(ws, project)}/members")
        |> json_response(200)
        |> Map.fetch!("members")
        |> Enum.map(& &1["identity"])

      refute Enum.any?(identities, &(&1 && String.starts_with?(&1, "b-only")))
    end

    test "a principal id from B is a 404 in A's scope — and B's seat survives", %{
      ws: ws,
      project: project,
      other_ws: other_ws,
      admin_raw: admin_raw
    } do
      b_member = seat_user!(other_ws, unique_email("b-seat"), "member")
      before = length(seats(other_ws.id))

      assert req(admin_raw)
             |> delete("#{base(ws, project)}/members/#{b_member.principal_id}")
             |> json_response(404)

      # The status alone would not catch a delete that 404s AFTER deleting.
      assert length(seats(other_ws.id)) == before
    end
  end

  describe "token inventory" do
    test "lists the workspace's tokens without secrets", %{
      ws: ws,
      project: project,
      admin_raw: admin_raw
    } do
      body = req(admin_raw) |> get("#{base(ws, project)}/tokens") |> json_response(200)

      assert [row] = body["tokens"]
      assert row["label"] == "roster-a"
      assert row["role"] == "admin"
      refute body |> Jason.encode!() |> String.contains?(admin_raw)
      refute body |> Jason.encode!() |> String.contains?("token_hash")
    end

    # THE INVENTORY IS THE ENUMERATION ORACLE, so its tenancy rail needs its own
    # pin. The revoke leg below is fenced by `Members.token_member?/2` and has a
    # test; the LIST leg is fenced by a different mechanism — the workspace id
    # comes from `conn.assigns[:current_workspace]` and the query joins
    # membership on it — and nothing pinned it. A regression that swapped the
    # join for an unscoped `Repo.all(ApiToken)` would keep every other test in
    # this block green while handing A's admin the label, permissions and id of
    # every credential on the instance, which is exactly the id `token revoke`
    # takes. Both directions are asserted: A cannot READ B's scope, and A's OWN
    # scope does not contain B's rows.
    test "the token inventory does not cross tenants — neither by scope nor by leak", %{
      ws: ws,
      project: project,
      other_ws: other_ws,
      other_project: other_project,
      admin_raw: admin_raw
    } do
      b_raw = "b-inventory-#{System.unique_integer([:positive])}"
      {:ok, b_token} = Auth.create_token(b_raw, "b-inventory", @dataset, ["read"])
      {:ok, _} = TenancyAuth.create_membership(other_ws.id, b_token.id, "member", "api_token")

      # A's admin reaching into B's scope is refused by the workspace-role gate.
      assert req(admin_raw)
             |> get("#{base(other_ws, other_project)}/tokens")
             |> json_response(403)

      # …and B's credential is absent from A's own inventory. Asserted on the
      # id we just created rather than on the row COUNT: every agent shares one
      # test database, so a count is another agent's row away from lying.
      body = req(admin_raw) |> get("#{base(ws, project)}/tokens") |> json_response(200)

      refute b_token.id in Enum.map(body["tokens"], & &1["id"]),
             "workspace A's token inventory must not carry a credential seated only in B — " <>
               "this listing is what feeds `bp token revoke <id>`"

      refute body |> Jason.encode!() |> String.contains?(b_raw)
    end

    # task-9987bbd86dbed475: revoke is instance-wide (the token dies in every
    # workspace), but the only gate was a seat HERE. Rotation already demands
    # admin of every workspace the token sits in; revoke now demands the same.
    test "revoking a token that also sits in a workspace you do not administer is refused", %{
      ws: ws,
      project: project,
      other_ws: other_ws,
      admin_raw: admin_raw
    } do
      shared_raw = "shared-#{System.unique_integer([:positive])}"
      {:ok, shared} = Auth.create_token(shared_raw, "shared", @dataset, ["read"])
      {:ok, _} = TenancyAuth.create_membership(ws.id, shared.id, "member", "api_token")
      {:ok, _} = TenancyAuth.create_membership(other_ws.id, shared.id, "owner", "api_token")

      body =
        req(admin_raw)
        |> delete("#{base(ws, project)}/tokens/#{shared.id}")
        |> json_response(403)

      assert body["error"]["code"] == "forbidden"
      refute Repo.get(Barkpark.Auth.ApiToken, shared.id).revoked_at
    end

    test "revoking a token that holds a seat here stamps revoked_at", %{
      ws: ws,
      project: project,
      admin_raw: admin_raw
    } do
      victim_raw = "victim-#{System.unique_integer([:positive])}"
      {:ok, victim} = Auth.create_token(victim_raw, "victim", @dataset, ["read"])
      {:ok, _} = TenancyAuth.create_membership(ws.id, victim.id, "member", "api_token")

      assert req(admin_raw)
             |> delete("#{base(ws, project)}/tokens/#{victim.id}")
             |> json_response(200)

      assert Repo.get(Barkpark.Auth.ApiToken, victim.id).revoked_at
    end

    test "an admin of A CANNOT revoke B's token — 404, and B's token stays live", %{
      ws: ws,
      project: project,
      other_ws: other_ws,
      admin_raw: admin_raw
    } do
      b_raw = "b-token-#{System.unique_integer([:positive])}"
      {:ok, b_token} = Auth.create_token(b_raw, "b-token", @dataset, ["read"])
      {:ok, _} = TenancyAuth.create_membership(other_ws.id, b_token.id, "member", "api_token")

      assert req(admin_raw)
             |> delete("#{base(ws, project)}/tokens/#{b_token.id}")
             |> json_response(404)

      # The rail is only real if the credential is still usable afterwards.
      refute Repo.get(Barkpark.Auth.ApiToken, b_token.id).revoked_at
    end

    test "a garbage token id is a clean 404, never a 500", %{
      ws: ws,
      project: project,
      admin_raw: admin_raw
    } do
      assert req(admin_raw)
             |> delete("#{base(ws, project)}/tokens/not-a-uuid")
             |> json_response(404)
    end

    # ssw8 — THE REVOKE IS ONLY REAL IF THE CREDENTIAL STOPS WORKING.
    #
    # Every other test in this block asserts a COLUMN: `revoked_at` is stamped,
    # or it is not. That is one inference short of the fact a credential-hygiene
    # fix depends on. The control plane's site-delete path
    # (`BarkparkCloud.Registry.revoke_site_read_token/1`) drives exactly the pair
    # exercised here — the scoped mint `POST /w/:ws/p/:proj/v1/tokens` that
    # `mint_public_read_token/5` calls, then the scoped revoke
    # `DELETE /w/:ws/p/:proj/v1/tokens/:id` — so this is the box-side half of
    # "delete a site, its read token no longer authenticates".
    #
    # The oracle is the AUTH outcome (401), not the body: what a `public-read`
    # token is allowed to SEE is `Plugs.PublicRead`'s business and varies with
    # schema visibility, while "this bearer is no longer a credential" does not.
    # The before-assertion is not decoration — without it a route that 401s for
    # some unrelated reason would make the after-assertion vacuously green.
    test "a revoked site-read token STOPS AUTHENTICATING on the scoped read its site builds with",
         %{ws: ws, project: project, admin_raw: admin_raw} do
      minted =
        req(admin_raw)
        |> post(
          "#{base(ws, project)}/tokens",
          Jason.encode!(%{
            label: "site-read-proof-#{System.unique_integer([:positive])}",
            permissions: ["public-read"],
            dataset: @dataset
          })
        )
        |> json_response(201)

      raw = minted["token"]
      read_path = "#{base(ws, project)}/data/query/#{@dataset}/post"

      before_status = req(raw) |> get(read_path) |> Map.fetch!(:status)

      refute before_status in @denials,
             "the freshly minted token must be ACCEPTED as a credential before the revoke, or " <>
               "the assertion below proves nothing (got #{before_status})"

      assert req(admin_raw)
             |> delete("#{base(ws, project)}/tokens/#{minted["id"]}")
             |> json_response(200)

      after_conn = req(raw) |> get(read_path)

      assert after_conn.status in @denials,
             "a revoked site-read token must no longer reach this workspace's content — this is " <>
               "the whole point of revoking it when its site is deleted (got #{after_conn.status})"

      # WHY 403 AND NOT 401, stated so nobody "corrects" the assertion into a
      # 401-only one and reds it: the scoped read pipeline resolves the bearer
      # SOFTLY (`Plugs.OptionalToken`). A revoked token is simply not assigned,
      # so the request continues as ANONYMOUS and `ResolveWorkspace` refuses it
      # on membership. Either shape is a denial of the credential, which is the
      # fact being pinned; the exact code is that pipeline's business.
      assert Jason.decode!(after_conn.resp_body)["error"]["code"] in ~w(unauthorized forbidden)
    end
  end

  describe "pagination (roster + inventory)" do
    # THE POINT OF THE ROW: both endpoints used to be `def index(conn, _params)`
    # / `def tokens(conn, _params)` over an unbounded `Repo.all`. Every
    # assertion below fails against that shape.
    test "the roster answers ONE DEFAULT PAGE, not the whole workspace", %{
      ws: ws,
      project: project,
      admin_raw: admin_raw
    } do
      # 101 extra seats, so the workspace holds MORE than the default page (100)
      # even counting only what this test seeded. Seats are written directly
      # rather than through `add_user_member/3`: the roster row is the
      # membership, and a principal with no user row still gets a row (with
      # identity: nil), which is exactly the case the module documents.
      seat_principals!(ws, 101)

      body = req(admin_raw) |> get("#{base(ws, project)}/members") |> json_response(200)

      assert length(body["members"]) == 100,
             "the default page must be exactly 100 rows, got #{length(body["members"])}"

      assert body["limit"] == 100
      assert body["offset"] == 0
      assert body["count"] == 100
      assert body["total"] >= 102
      assert body["hasMore"], "a workspace with more than 100 seats must report hasMore"
      assert body["nextOffset"] == 100
    end

    test "consecutive pages neither repeat nor skip a seat, and the last page closes",
         %{ws: ws, project: project, admin_raw: admin_raw} do
      seat_principals!(ws, 6)

      page1 = get_page(admin_raw, "#{base(ws, project)}/members", 3, 0)
      page2 = get_page(admin_raw, "#{base(ws, project)}/members", 3, 3)

      ids1 = Enum.map(page1["members"], & &1["principal_id"])
      ids2 = Enum.map(page2["members"], & &1["principal_id"])

      assert length(ids1) == 3
      assert length(ids2) == 3

      assert ids1 -- ids2 == ids1,
             "page 2 repeated a row from page 1: #{inspect(ids1 -- (ids1 -- ids2))}"

      # NO GAP: the two pages together are the first six rows of the unpaged
      # order. Read the whole roster (this workspace holds 7 seats) and compare.
      all = get_page(admin_raw, "#{base(ws, project)}/members", 1000, 0)
      assert Enum.map(all["members"], & &1["principal_id"]) |> Enum.take(6) == ids1 ++ ids2

      # The final page reports itself as final rather than dangling a nextOffset
      # onto an empty page.
      last = get_page(admin_raw, "#{base(ws, project)}/members", 1000, 0)
      refute last["hasMore"]
      refute Map.has_key?(last, "nextOffset")
      assert last["total"] == length(last["members"])
    end

    test "out-of-range and malformed limit/offset are CLAMPED, never a 500", %{
      ws: ws,
      project: project,
      admin_raw: admin_raw
    } do
      seat_principals!(ws, 3)
      path = "#{base(ws, project)}/members"

      # limit 0 and a negative limit clamp UP to 1 (the query_controller floor).
      assert %{"limit" => 1, "members" => [_]} = get_page(admin_raw, path, 0, 0)
      assert %{"limit" => 1} = get_page(admin_raw, path, -7, 0)

      # An absurd limit clamps DOWN to the 1000 ceiling, and the echoed value
      # reports what the query used — a paginator that trusted the request
      # value would compute the wrong next offset.
      assert %{"limit" => 1000} = get_page(admin_raw, path, 99_999, 0)

      # A negative offset clamps to 0; the ceiling is 100_000.
      assert %{"offset" => 0} = get_page(admin_raw, path, 10, -5)
      assert %{"offset" => 100_000, "members" => []} = get_page(admin_raw, path, 10, 999_999)

      # Garbage falls back to the defaults instead of raising. `limit[]=1`
      # reaches Plug as a LIST, which is the shape that raises
      # FunctionClauseError -> 500 in a parser without a catch-all.
      assert %{"limit" => 100, "offset" => 0} =
               req(admin_raw) |> get("#{path}?limit=abc&offset=xyz") |> json_response(200)

      assert %{"limit" => 100} = req(admin_raw) |> get("#{path}?limit[]=1") |> json_response(200)
    end

    test "the token inventory pages the same way", %{
      ws: ws,
      project: project,
      admin_raw: admin_raw
    } do
      seat_tokens!(ws, 4)
      path = "#{base(ws, project)}/tokens"

      full = get_page(admin_raw, path, 1000, 0)
      # 4 seeded + the fixture's own admin token.
      assert full["total"] == 5
      assert length(full["tokens"]) == 5
      refute full["hasMore"]

      page1 = get_page(admin_raw, path, 2, 0)
      page2 = get_page(admin_raw, path, 2, 2)

      assert length(page1["tokens"]) == 2
      assert page1["total"] == 5
      assert page1["hasMore"]
      assert page1["nextOffset"] == 2

      ids = Enum.map(page1["tokens"] ++ page2["tokens"], & &1["id"])
      assert ids == Enum.uniq(ids), "a token appeared on two pages"
      assert ids == full["tokens"] |> Enum.map(& &1["id"]) |> Enum.take(4)

      # Still no secret material, on a paged read as much as on the whole list.
      refute page1 |> Jason.encode!() |> String.contains?("token_hash")
    end

    # THE TENANCY RAIL, ON EVERY PAGE. A limit/offset bolted onto an UNSCOPED
    # query would satisfy every assertion above while paging through the whole
    # instance. So: seed a second workspace with both kinds of row and walk
    # A's pages to exhaustion, asserting B never appears on any of them.
    test "no page of A's roster or inventory ever carries a row from B", %{
      ws: ws,
      project: project,
      admin_raw: admin_raw,
      other_ws: other_ws
    } do
      b_seats = seat_principals!(other_ws, 5)
      b_tokens = seat_tokens!(other_ws, 5)
      seat_principals!(ws, 5)

      a_member_ids =
        walk_pages(admin_raw, "#{base(ws, project)}/members", "members", "principal_id")

      a_token_ids = walk_pages(admin_raw, "#{base(ws, project)}/tokens", "tokens", "id")

      assert a_member_ids != [], "the walk read nothing — the rail assertion would be vacuous"
      assert a_token_ids != []

      for id <- b_seats do
        refute id in a_member_ids, "B's seat #{id} appeared on a page of A's roster"
      end

      for id <- b_tokens do
        refute id in a_token_ids, "B's token #{id} appeared on a page of A's inventory"
      end
    end

    # THE MANIFEST AND THE ROUTE, PINNED TOGETHER, IN BOTH DIRECTIONS. The
    # `paginated` bit is the only switch the Go CLI reads before it will page
    # (`--all`), warn about truncation, or arm the unreadable_list_page refusal
    # — so a manifest entry that claims pagination over a route that ignores
    # limit is a lie the CLI acts on, and a route that pages under an entry
    # that denies it drops `--limit` before the request is built.
    #
    # Direction 1 (manifest -> route) is this test: for every entry claiming
    # `paginated`, the live route must honour ?limit=.
    # Direction 2 (route -> manifest) is
    # `Barkpark.Plugins.CapabilitiesPaginationFlagTest`, whose whole-manifest
    # guard fails any read declaring --limit AND --offset while flagged
    # `paginated: false`.
    test "workspace.member-ls and token.ls declare pagination AND the route honours it", %{
      ws: ws,
      project: project,
      admin_raw: admin_raw
    } do
      by_id =
        Map.new(
          Barkpark.Plugins.Capabilities.manifest("admin", project: false)["commands"],
          &{&1["id"], &1}
        )

      seat_principals!(ws, 2)
      seat_tokens!(ws, 2)

      for {id, envelope_key, suffix} <- [
            {"workspace.member-ls", "members", "/members"},
            {"token.ls", "tokens", "/tokens"}
          ] do
        cmd = Map.fetch!(by_id, id)

        assert cmd["paginated"],
               "#{id} is `paginated: false` in capabilities.ex while its route pages — " <>
                 "`bp #{String.replace(id, ".", " ")} --limit` would be dropped before the request is built"

        flag_names = Enum.map(cmd["flags"] || [], & &1["name"])
        assert "limit" in flag_names, "#{id} must offer --limit"
        assert "offset" in flag_names, "#{id} must offer --offset"

        limit_flag = Enum.find(cmd["flags"], &(&1["name"] == "limit"))

        assert limit_flag["default"] == 100,
               "#{id} --limit default #{inspect(limit_flag["default"])} does not match the server's 100"

        # The route under test is the one the manifest entry NAMES — a drift
        # test that hard-coded the path would keep passing after the entry was
        # re-pointed somewhere else.
        assert String.ends_with?(cmd["http"]["path_template"], "/v1" <> suffix),
               "#{id} points at #{cmd["http"]["path_template"]}, not /v1#{suffix}"

        path = base(ws, project) <> suffix

        body = req(admin_raw) |> get("#{path}?limit=1") |> json_response(200)

        assert length(body[envelope_key]) == 1,
               "#{id} is `paginated: true` in the manifest but #{path} ignored ?limit=1 " <>
                 "(returned #{length(body[envelope_key])} rows)"

        assert body["total"] > 1, "the ?limit= assertion above would be vacuous with one row"
        assert body["hasMore"]
      end
    end
  end

  # Seed legacy user seats whose users no longer exist, and return their IDs.
  defp seat_principals!(ws, n) do
    for _ <- 1..n do
      id = Ecto.UUID.generate()

      Repo.insert!(%Membership{
        workspace_id: ws.id,
        principal_id: id,
        principal_type: "user",
        role: "member"
      })

      id
    end
  end

  # Mints `n` tokens and seats each. Returns their ids.
  defp seat_tokens!(ws, n) do
    for _ <- 1..n do
      raw = "paged-#{System.unique_integer([:positive])}"

      {:ok, token} =
        Auth.create_token(raw, "paged-#{System.unique_integer([:positive])}", @dataset, ["read"])

      {:ok, _} = TenancyAuth.create_membership(ws.id, token.id, "member", "api_token")
      token.id
    end
  end

  defp get_page(raw, path, limit, offset) do
    req(raw) |> get("#{path}?limit=#{limit}&offset=#{offset}") |> json_response(200)
  end

  # Walks every page to exhaustion, following the server's own nextOffset, and
  # returns the collected ids. Bounded so a hasMore that never clears fails as
  # a loop rather than hanging the suite.
  defp walk_pages(raw, path, envelope_key, id_key),
    do: walk_pages(raw, path, envelope_key, id_key, 0, [], 0)

  defp walk_pages(_raw, path, _key, _id_key, _offset, _acc, 50),
    do: flunk("#{path} never reported a final page — hasMore stayed true for 50 pages")

  defp walk_pages(raw, path, envelope_key, id_key, offset, acc, guard) do
    body = get_page(raw, path, 2, offset)
    acc = acc ++ Enum.map(body[envelope_key], & &1[id_key])

    if body["hasMore"],
      do: walk_pages(raw, path, envelope_key, id_key, body["nextOffset"], acc, guard + 1),
      else: acc
  end
end
