defmodule Barkpark.Auth.OperatorTokenIdsTest do
  @moduledoc """
  #36511: an admin token rotation or recovery keeps the operator token-id list
  current, with no env edit.

  Rotation runs over HTTP exactly as Barkpark Cloud's
  `AdminTokenRotation` does: the old token mints its successor on
  `/tokens/elevated`, then revokes itself with `?successor=<new id>`.
  Recovery runs `AdminTokenRecovery.mint/1` with `:replaces`.

  After each, the new token reaches an operator route and Cloud's member-only
  mint (`POST /v1/auth/app-tokens/member`) for a user in a workspace the token
  holds no seat in, and the old id is off `RequirePlatformOperator.allowlist/0`.
  The env list (`:operator_token_ids`) is never touched by the code under test.

  Every refusal checks that nothing moved: the old token stays live and listed,
  and the would-be successor is not listed.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query

  alias Barkpark.{Accounts, Auth, Repo}
  alias Barkpark.Audit.Event
  alias Barkpark.Auth.{AdminTokenRecovery, ApiToken, OperatorTokenIds}
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.Plugs.RequirePlatformOperator

  @keys [:operator_emails, :operator_token_ids, :operator_fail_closed]
  @admin ["read", "write", "admin"]
  @password "correct-horse-battery-staple"

  setup do
    prev = for k <- @keys, do: {k, Application.fetch_env(:barkpark, k)}

    on_exit(fn ->
      for {k, v} <- prev do
        case v do
          {:ok, v} -> Application.put_env(:barkpark, k, v)
          :error -> Application.delete_env(:barkpark, k)
        end
      end
    end)

    Application.put_env(:barkpark, :operator_emails, [])
    Application.delete_env(:barkpark, :operator_fail_closed)

    # Cloud's admin token is bound to, and seated in, the Default workspace.
    ws = Barkpark.Tenancy.get_default_workspace()
    project = create_project!(ws)
    {old_raw, old} = seated_admin!(ws)

    # The env list as the cp-ops arm writes it: Cloud's admin token id.
    Application.put_env(:barkpark, :operator_token_ids, [old.id])

    dir = Path.join(System.tmp_dir!(), "oti-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)

    %{
      ws: ws,
      project: project,
      old_raw: old_raw,
      old: old,
      token_file: Path.join(dir, "admin-token")
    }
  end

  defp seated_admin!(ws) do
    raw = "oti-#{System.unique_integer([:positive])}"
    {:ok, t} = Auth.create_token(raw, "cloud-#{raw}", "production", @admin, ws.id)
    # The mint seats it: admin permissions give an admin seat.
    assert TenancyAuth.workspace_admin?(t, ws.id)
    {raw, t}
  end

  defp req(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer #{raw}")
    |> put_req_header("content-type", "application/json")
  end

  defp base(ctx), do: "/w/#{ctx.ws.slug}/p/#{ctx.project.slug}/v1"

  # Cloud's step 2: the held token mints its successor.
  defp mint_successor(ctx, raw) do
    body = %{label: "barkpark cloud admin", permissions: @admin, no_expiry: true}
    resp = req(raw) |> post("#{base(ctx)}/tokens/elevated", Jason.encode!(body))
    assert resp.status in 200..299, resp.resp_body
    %{"token" => new_raw, "id" => new_id} = Jason.decode!(resp.resp_body)
    {new_raw, new_id}
  end

  # Cloud's step 5: the old token revokes itself and names its successor.
  defp revoke(ctx, raw, id, successor) do
    req(raw) |> delete("#{base(ctx)}/tokens/#{id}?successor=#{successor}")
  end

  # Cloud's member-only mint, for a user seated in a workspace the bearer
  # holds no seat in.
  defp member_mint(raw, extra \\ %{}) do
    target = create_workspace!("oti-target-#{System.unique_integer([:positive])}")
    email = "oti-#{System.unique_integer([:positive])}@example.com"
    {:ok, user} = Accounts.register_user(%{email: email, password: @password})
    {:ok, _} = TenancyAuth.create_membership(target.id, user.id, "member", "user")

    req(raw)
    |> post(
      "/v1/auth/app-tokens/member",
      Jason.encode!(Map.merge(%{email: email, workspace: target.slug}, extra))
    )
  end

  # A route behind `:require_platform_operator`.
  defp operator_route(raw), do: req(raw) |> get("/v1/plugins")

  defp token(id), do: Repo.get!(ApiToken, id)
  defp listed(id), do: RequirePlatformOperator.listed?(token(id))
  defp list, do: RequirePlatformOperator.allowlist().token_ids

  defp moved_audits(to) do
    Repo.all(
      from e in Event,
        where: e.action == "operator_token_id_moved" and e.subject == ^to,
        order_by: e.id
    )
  end

  defp assert_operator(raw, id) do
    assert listed(id)
    assert id in list()
    refute operator_route(raw).status == 403
    resp = member_mint(raw)
    assert resp.status == 201, resp.resp_body
  end

  defp assert_nothing_moved(ctx, other_id) do
    assert token(ctx.old.id).revoked_at == nil
    assert listed(ctx.old.id)
    refute listed(other_id)
    refute other_id in list()
    assert Repo.aggregate(OperatorTokenIds, :count) == 0
    assert moved_audits(other_id) == []
  end

  describe "rotation (Cloud's DELETE ...?successor=)" do
    test "the successor takes the slot at once; the old id leaves the list", ctx do
      # Control: the old token is the operator before the rotation.
      assert_operator(ctx.old_raw, ctx.old.id)

      {new_raw, new_id} = mint_successor(ctx, ctx.old_raw)
      refute listed(new_id)
      assert operator_route(new_raw).status == 403

      resp = revoke(ctx, ctx.old_raw, ctx.old.id, new_id)
      assert resp.status == 200, resp.resp_body

      assert %{"revoked" => %{"id" => old_id}, "operator_slot_to" => ^new_id} =
               Jason.decode!(resp.resp_body)

      assert old_id == ctx.old.id

      # No env edit: the env list still names only the old id.
      assert Application.get_env(:barkpark, :operator_token_ids) == [ctx.old.id]

      assert_operator(new_raw, new_id)
      refute ctx.old.id in list()
      assert list() == [new_id]
      assert operator_route(ctx.old_raw).status == 401

      assert [event] = moved_audits(new_id)
      assert event.category == "token"
      assert event.actor_type == "api_token"
      assert event.actor_id == ctx.old.id

      assert event.metadata == %{
               "from" => ctx.old.id,
               "to" => new_id,
               "root" => ctx.old.id,
               "via" => "rotation"
             }

      revoked =
        Repo.one!(
          from e in Event, where: e.action == "token_revoked" and e.subject == ^ctx.old.id
        )

      assert revoked.metadata["operator_slot_to"] == new_id
    end

    test "a second rotation moves the slot on again and retires the first successor", ctx do
      {a_raw, a_id} = mint_successor(ctx, ctx.old_raw)
      assert revoke(ctx, ctx.old_raw, ctx.old.id, a_id).status == 200

      {b_raw, b_id} = mint_successor(ctx, a_raw)
      resp = revoke(ctx, a_raw, a_id, b_id)
      assert resp.status == 200, resp.resp_body
      assert Jason.decode!(resp.resp_body)["operator_slot_to"] == b_id

      assert_operator(b_raw, b_id)
      refute listed(a_id)
      assert list() == [b_id]
    end

    test "a successor the old token did not mint is refused 409; nothing moves", ctx do
      {_raw, other} = seated_admin!(ctx.ws)

      resp = revoke(ctx, ctx.old_raw, ctx.old.id, other.id)
      assert resp.status == 409
      assert Jason.decode!(resp.resp_body)["error"]["code"] == "operator_slot_not_moved"
      assert_nothing_moved(ctx, other.id)
    end

    test "a revoked successor is refused 409; nothing moves", ctx do
      {_new_raw, new_id} = mint_successor(ctx, ctx.old_raw)
      {:ok, _} = Auth.revoke_token(new_id)

      assert revoke(ctx, ctx.old_raw, ctx.old.id, new_id).status == 409
      assert_nothing_moved(ctx, new_id)
    end

    test "a successor holding a permission the old token lacks is refused 409", ctx do
      {_new_raw, new_id} = mint_successor(ctx, ctx.old_raw)

      token(new_id)
      |> Ecto.Changeset.change(permissions: @admin ++ ["chat"])
      |> Repo.update!()

      assert revoke(ctx, ctx.old_raw, ctx.old.id, new_id).status == 409
      assert_nothing_moved(ctx, new_id)
    end

    test "another admin cannot hand on the slot; only the token itself may", ctx do
      {other_raw, _other} = seated_admin!(ctx.ws)
      {_new_raw, new_id} = mint_successor(ctx, ctx.old_raw)

      resp = revoke(ctx, other_raw, ctx.old.id, new_id)
      assert resp.status == 409
      assert Jason.decode!(resp.resp_body)["error"]["message"] =~ "only the token itself"
      assert_nothing_moved(ctx, new_id)
    end

    test "for a token not on the list, ?successor= is a plain revoke", ctx do
      {raw, t} = seated_admin!(ctx.ws)
      {new_raw, new_id} = mint_successor(ctx, raw)

      resp = revoke(ctx, raw, t.id, new_id)
      assert resp.status == 200
      refute Map.has_key?(Jason.decode!(resp.resp_body), "operator_slot_to")
      assert token(t.id).revoked_at
      refute listed(new_id)
      assert operator_route(new_raw).status == 403
      assert Repo.aggregate(OperatorTokenIds, :count) == 0
    end

    test "rows stop counting when the env list is cleared (fails closed to UNSET)", ctx do
      {new_raw, new_id} = mint_successor(ctx, ctx.old_raw)
      assert revoke(ctx, ctx.old_raw, ctx.old.id, new_id).status == 200
      assert listed(new_id)

      Application.put_env(:barkpark, :operator_token_ids, [])
      refute RequirePlatformOperator.armed?()
      refute listed(new_id)
      assert list() == []

      # Fail-closed mode with an empty env list: the row admits nobody.
      Application.put_env(:barkpark, :operator_fail_closed, true)
      assert operator_route(new_raw).status == 403
    end
  end

  describe "the env list stays authoritative" do
    test "a retired row never hides a live token's env id", ctx do
      {new_raw, new_id} = mint_successor(ctx, ctx.old_raw)
      assert revoke(ctx, ctx.old_raw, ctx.old.id, new_id).status == 200

      # An operator later lists a live token by env whose id carries a
      # retired row (here: un-revoke the old token by hand, as a stand-in).
      token(ctx.old.id) |> Ecto.Changeset.change(revoked_at: nil) |> Repo.update!()

      assert ctx.old.id in list()
      assert listed(ctx.old.id)
      assert_operator(new_raw, new_id)
    end

    test "an env id with no row is listed as before", ctx do
      assert list() == [ctx.old.id]
      assert_operator(ctx.old_raw, ctx.old.id)
    end
  end

  describe "recovery (admin-token --replaces)" do
    test "the recovered token takes the old token's slot; the old one is revoked", ctx do
      assert {:ok, r} =
               AdminTokenRecovery.mint(
                 label: "admin (recovered)",
                 file: ctx.token_file,
                 replaces: ctx.old.id
               )

      assert r.replaced == ctx.old.id
      assert r.revoked == [ctx.old.id]
      new_raw = ctx.token_file |> File.read!() |> String.trim()

      assert Application.get_env(:barkpark, :operator_token_ids) == [ctx.old.id]
      assert token(ctx.old.id).revoked_at
      assert_operator(new_raw, r.id)
      refute ctx.old.id in list()
      assert list() == [r.id]

      assert [event] = moved_audits(r.id)
      assert event.actor_type == "system"

      assert event.metadata == %{
               "from" => ctx.old.id,
               "to" => r.id,
               "root" => ctx.old.id,
               "via" => "recovery"
             }
    end

    test "an id not on the list mints nothing", ctx do
      {_raw, other} = seated_admin!(ctx.ws)
      before = Repo.aggregate(ApiToken, :count)

      assert {:error, {:not_listed, id}} =
               AdminTokenRecovery.mint(label: "x", file: ctx.token_file, replaces: other.id)

      assert id == other.id
      assert Repo.aggregate(ApiToken, :count) == before
      refute File.exists?(ctx.token_file)
      assert token(other.id).revoked_at == nil
      assert Repo.aggregate(OperatorTokenIds, :count) == 0
    end

    test "with the env list empty, --replaces mints nothing", ctx do
      Application.put_env(:barkpark, :operator_token_ids, [])
      before = Repo.aggregate(ApiToken, :count)

      assert {:error, :operator_list_unset} =
               AdminTokenRecovery.mint(label: "x", file: ctx.token_file, replaces: ctx.old.id)

      assert Repo.aggregate(ApiToken, :count) == before
      assert token(ctx.old.id).revoked_at == nil
    end

    test "without --replaces, recovery lists nothing", ctx do
      assert {:ok, r} = AdminTokenRecovery.mint(label: "x", file: ctx.token_file)
      refute listed(r.id)
      assert listed(ctx.old.id)
      assert Repo.aggregate(OperatorTokenIds, :count) == 0
    end
  end

  describe "recovery after a rotation (review B1)" do
    setup ctx do
      {b_raw, b_id} = mint_successor(ctx, ctx.old_raw)
      assert revoke(ctx, ctx.old_raw, ctx.old.id, b_id).status == 200
      assert Application.get_env(:barkpark, :operator_token_ids) == [ctx.old.id]
      %{b_raw: b_raw, b_id: b_id}
    end

    test "--replaces <env id> revokes the token the rotation moved the slot to", ctx do
      assert {:ok, r} =
               AdminTokenRecovery.mint(
                 label: "recovered",
                 file: ctx.token_file,
                 replaces: ctx.old.id
               )

      assert r.replaced == ctx.old.id
      assert r.revoked == [ctx.b_id]
      new_raw = ctx.token_file |> File.read!() |> String.trim()

      assert token(ctx.b_id).revoked_at
      refute listed(ctx.b_id)
      # Revoked, so the operator route turns it away at authentication.
      assert operator_route(ctx.b_raw).status == 401
      assert list() == [r.id]
      assert_operator(new_raw, r.id)
      assert live_listed() == [r.id]

      assert [event] = moved_audits(r.id)

      assert event.metadata == %{
               "from" => ctx.b_id,
               "to" => r.id,
               "root" => ctx.old.id,
               "via" => "recovery"
             }
    end

    test "--replaces <the rotated-to id> does the same", ctx do
      assert {:ok, r} =
               AdminTokenRecovery.mint(
                 label: "recovered",
                 file: ctx.token_file,
                 replaces: ctx.b_id
               )

      assert r.revoked == [ctx.b_id]
      assert token(ctx.b_id).revoked_at
      assert list() == [r.id]
      assert live_listed() == [r.id]
    end

    test "a second recovery revokes the first recovered token", ctx do
      file2 = ctx.token_file <> "-2"

      assert {:ok, r1} =
               AdminTokenRecovery.mint(label: "r1", file: ctx.token_file, replaces: ctx.old.id)

      assert {:ok, r2} = AdminTokenRecovery.mint(label: "r2", file: file2, replaces: ctx.old.id)

      assert r2.revoked == [r1.id]
      assert token(r1.id).revoked_at
      assert list() == [r2.id]
      assert live_listed() == [r2.id]
    end
  end

  describe "rows follow their env root (review B2)" do
    setup ctx do
      {b_raw, b_id} = mint_successor(ctx, ctx.old_raw)
      assert revoke(ctx, ctx.old_raw, ctx.old.id, b_id).status == 200
      {x_raw, x} = seated_admin!(ctx.ws)
      %{b_raw: b_raw, b_id: b_id, x_raw: x_raw, x: x}
    end

    test "env [X] after A→B: B is no longer listed", ctx do
      Application.put_env(:barkpark, :operator_token_ids, [ctx.x.id])

      refute listed(ctx.b_id)
      refute OperatorTokenIds.listed?(ctx.b_id)
      assert list() == [ctx.x.id]
      assert operator_route(ctx.b_raw).status == 403
      assert_operator(ctx.x_raw, ctx.x.id)
    end

    test "env [A, X] after A→B: B is listed, A is not", ctx do
      Application.put_env(:barkpark, :operator_token_ids, [ctx.old.id, ctx.x.id])

      assert_operator(ctx.b_raw, ctx.b_id)
      assert Enum.sort(list()) == Enum.sort([ctx.x.id, ctx.b_id])
    end

    test "env [] after A→B: nothing is listed", ctx do
      Application.put_env(:barkpark, :operator_token_ids, [])

      assert list() == []
      refute OperatorTokenIds.listed?(ctx.b_id)
      refute OperatorTokenIds.listed?(ctx.old.id)
    end

    test "the root carries down a chain: A→B→C, then env [X] drops C", ctx do
      {c_raw, c_id} = mint_successor(ctx, ctx.b_raw)
      assert revoke(ctx, ctx.b_raw, ctx.b_id, c_id).status == 200
      assert Repo.get!(OperatorTokenIds, c_id).root_token_id == ctx.old.id

      Application.put_env(:barkpark, :operator_token_ids, [ctx.x.id])
      refute listed(c_id)
      assert operator_route(c_raw).status == 403
    end

    test "with the root dropped, --replaces <B> finds no slot and mints nothing", ctx do
      Application.put_env(:barkpark, :operator_token_ids, [ctx.x.id])
      before = Repo.aggregate(ApiToken, :count)

      assert {:error, {:not_listed, _}} =
               AdminTokenRecovery.mint(label: "x", file: ctx.token_file, replaces: ctx.b_id)

      assert Repo.aggregate(ApiToken, :count) == before
      assert token(ctx.b_id).revoked_at == nil
    end
  end

  describe "the successor must match the old token (review N1)" do
    test "a read-only token the old token minted is refused 409", ctx do
      body = %{label: "anything", permissions: ["read"]}
      resp = req(ctx.old_raw) |> post("#{base(ctx)}/tokens", Jason.encode!(body))
      assert resp.status in 200..299, resp.resp_body
      %{"id" => id} = Jason.decode!(resp.resp_body)

      assert revoke(ctx, ctx.old_raw, ctx.old.id, id).status == 409
      assert_nothing_moved(ctx, id)
    end

    test "an app token minted for another user is refused 409", ctx do
      resp = member_mint(ctx.old_raw, %{permissions: ["read", "write"]})
      assert resp.status == 201, resp.resp_body
      raw = Jason.decode!(resp.resp_body)["token"]
      id = Repo.get_by!(ApiToken, token_hash: ApiToken.hash_token(raw)).id

      assert revoke(ctx, ctx.old_raw, ctx.old.id, id).status == 409
      assert_nothing_moved(ctx, id)
    end

    test "a successor with fewer permissions is refused 409", ctx do
      {_new_raw, new_id} = mint_successor(ctx, ctx.old_raw)
      token(new_id) |> Ecto.Changeset.change(permissions: ["read", "write"]) |> Repo.update!()

      assert revoke(ctx, ctx.old_raw, ctx.old.id, new_id).status == 409
      assert_nothing_moved(ctx, new_id)
    end

    test "a successor in another workspace is refused 409", ctx do
      {_new_raw, new_id} = mint_successor(ctx, ctx.old_raw)
      other = create_workspace!("oti-other-#{System.unique_integer([:positive])}")
      token(new_id) |> Ecto.Changeset.change(workspace_id: other.id) |> Repo.update!()

      assert revoke(ctx, ctx.old_raw, ctx.old.id, new_id).status == 409
      assert_nothing_moved(ctx, new_id)
    end

    test "a successor with another owner is refused 409", ctx do
      {_new_raw, new_id} = mint_successor(ctx, ctx.old_raw)
      email = "oti-owner-#{System.unique_integer([:positive])}@example.com"
      {:ok, user} = Accounts.register_user(%{email: email, password: @password})
      token(new_id) |> Ecto.Changeset.change(owner_user_id: user.id) |> Repo.update!()

      assert revoke(ctx, ctx.old_raw, ctx.old.id, new_id).status == 409
      assert_nothing_moved(ctx, new_id)
    end
  end

  describe "one listed view (review N2)" do
    test "listed?/1 and token_ids/0 agree on a retired env id", ctx do
      {_b_raw, b_id} = mint_successor(ctx, ctx.old_raw)
      assert revoke(ctx, ctx.old_raw, ctx.old.id, b_id).status == 200

      refute OperatorTokenIds.listed?(ctx.old.id)
      refute ctx.old.id in OperatorTokenIds.token_ids()

      for id <- [ctx.old.id, b_id] do
        assert OperatorTokenIds.listed?(id) == id in OperatorTokenIds.token_ids()
      end
    end

    test "listed?/1 is false for every id when the env list is empty", ctx do
      {_b_raw, b_id} = mint_successor(ctx, ctx.old_raw)
      assert revoke(ctx, ctx.old_raw, ctx.old.id, b_id).status == 200
      Application.put_env(:barkpark, :operator_token_ids, [])

      refute OperatorTokenIds.listed?(b_id)
      refute OperatorTokenIds.listed?(ctx.old.id)
    end

    test "an unreadable table leaves the env list alone and lists no row", ctx do
      {_b_raw, b_id} = mint_successor(ctx, ctx.old_raw)
      assert revoke(ctx, ctx.old_raw, ctx.old.id, b_id).status == 200
      {_x_raw, x} = seated_admin!(ctx.ws)
      Application.put_env(:barkpark, :operator_token_ids, [x.id])
      Repo.query!("ALTER TABLE operator_token_ids RENAME TO operator_token_ids_gone")

      assert OperatorTokenIds.listed?(x.id)
      refute OperatorTokenIds.listed?(b_id)
      assert OperatorTokenIds.token_ids() == [x.id]
    end
  end

  # Ids on the list whose token is still live.
  defp live_listed, do: Enum.filter(list(), &(token(&1).revoked_at == nil))
end
