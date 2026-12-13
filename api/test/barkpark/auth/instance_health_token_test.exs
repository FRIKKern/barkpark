defmodule Barkpark.Auth.InstanceHealthTokenTest do
  @moduledoc """
  gh-36474: the on-box agent's health-only token (`InstanceHealthToken`) and
  its writer, `start.sh agent-health-token` / `mix barkpark.agent_health_token`.
  """
  use Barkpark.DataCase, async: false

  import Ecto.Query
  import ExUnit.CaptureIO

  alias Barkpark.{AccountsFixtures, Auth, Repo, Tenancy}
  alias Barkpark.Audit.Event
  alias Barkpark.Auth.{ApiToken, InstanceHealthToken}

  setup do
    dir = Path.join(System.tmp_dir!(), "agent-health-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)
    %{token_file: Path.join([dir, "etc", "agent.health.token"])}
  end

  defp raw_in(file), do: file |> File.read!() |> String.trim()

  test "writes a 0600 file whose token is a health-only row with no owner", %{token_file: file} do
    assert {:ok, %{id: id, file: ^file, revoked: 0}} = InstanceHealthToken.mint(file: file)

    raw = raw_in(file)
    assert "bp_health_" <> _ = raw
    assert File.stat!(file).mode |> Bitwise.band(0o777) == 0o600

    row = Repo.get!(ApiToken, id)
    assert row.token_hash == ApiToken.hash_token(raw)
    assert row.kind == "instance_health"
    assert row.permissions == ["instance:health"]
    assert row.label == "barkpark agent health"
    assert is_nil(row.owner_user_id)
    assert is_nil(row.workspace_id)
    assert is_nil(row.expires_at)
    refute Auth.has_permission?(row, "admin")
  end

  test "only verify/1 resolves it: every ordinary bearer door refuses it", %{token_file: file} do
    {:ok, %{id: id}} = InstanceHealthToken.mint(file: file)
    raw = raw_in(file)

    assert {:ok, %ApiToken{id: ^id}} = InstanceHealthToken.verify(raw)
    assert {:error, :unauthorized} = Auth.verify_token(raw)
    assert is_nil(Auth.get_api_token_by_raw(raw))
  end

  test "verify/1 refuses an admin api token and a revoked health token", %{token_file: file} do
    admin_raw = "ih-admin-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(admin_raw, "x", "production", ["read", "write", "admin"])
    assert {:error, :unauthorized} = InstanceHealthToken.verify(admin_raw)

    {:ok, %{id: id}} = InstanceHealthToken.mint(file: file)
    raw = raw_in(file)
    {:ok, _} = Auth.revoke_token(id)
    assert {:error, :unauthorized} = InstanceHealthToken.verify(raw)
    assert {:error, :unauthorized} = InstanceHealthToken.verify("")
    assert {:error, :unauthorized} = InstanceHealthToken.verify(nil)
  end

  describe "verify/1 pins the whole row (R2)" do
    setup %{token_file: file} do
      {:ok, %{id: id}} = InstanceHealthToken.mint(file: file)
      n = System.unique_integer([:positive])
      {:ok, ws} = Tenancy.create_workspace(%{slug: "ihv-#{n}", name: "ihv #{n}"})
      user = AccountsFixtures.register_user("ihv-#{n}@example.com")
      %{id: id, raw: raw_in(file), ws: ws, user: user}
    end

    defp set!(id, field, value),
      do: {1, _} = Repo.update_all(from(t in ApiToken, where: t.id == ^id), set: [{field, value}])

    test "the review's forged row: instance_health kind, workspace-bound, read, any label", ctx do
      raw = "ihv-forged-#{System.unique_integer([:positive])}"

      {:ok, _} =
        %ApiToken{}
        |> ApiToken.changeset(%{
          token_hash: ApiToken.hash_token(raw),
          label: "anything",
          kind: "instance_health",
          permissions: ["read"],
          workspace_id: ctx.ws.id
        })
        |> Repo.insert()

      assert {:error, :unauthorized} = InstanceHealthToken.verify(raw)
      assert {:ok, %ApiToken{id: id}} = InstanceHealthToken.verify(ctx.raw)
      assert id == ctx.id
    end

    test "each pinned column flipped on its own is refused; restored, it verifies again", ctx do
      # seat_scope may only sit beside ["read", "write"] and an expiry; dropped
      # inside this test's transaction so the column can flip on its own.
      Repo.query!("ALTER TABLE api_tokens DROP CONSTRAINT api_tokens_seat_scope_check", [])
      row = Repo.get!(ApiToken, ctx.id)
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      flips = [
        kind: "api",
        kind: "ticket",
        permissions: ["read"],
        permissions: [],
        permissions: ["instance:health", "read"],
        permissions: ["read", "instance:health"],
        label: "barkpark agent health ",
        label: nil,
        workspace_id: ctx.ws.id,
        owner_user_id: ctx.user.id,
        seat_scope: "workspace_admin",
        share_scope: "#{ctx.ws.slug}/default/production",
        revoked_at: now,
        expires_at: DateTime.add(now, -60)
      ]

      for {field, value} <- flips do
        set!(ctx.id, field, value)

        refused = InstanceHealthToken.verify(ctx.raw)
        assert refused == {:error, :unauthorized}, "#{field} = #{inspect(value)} must be refused"

        set!(ctx.id, field, Map.fetch!(row, field))
        restored = InstanceHealthToken.verify(ctx.raw)
        assert match?({:ok, _}, restored), "#{field} restored"
      end

      # A future expiry is not a pinned column: still live until it passes.
      set!(ctx.id, :expires_at, DateTime.add(now, 3600))
      assert {:ok, _} = InstanceHealthToken.verify(ctx.raw)
    end
  end

  test "a re-mint replaces the file and revokes the earlier health token only", %{
    token_file: file
  } do
    admin_raw = "ih-keep-#{System.unique_integer([:positive])}"

    {:ok, admin} =
      Auth.create_token(admin_raw, "barkpark cloud admin", "production", ~w(read write admin))

    {:ok, %{id: first}} = InstanceHealthToken.mint(file: file)
    first_raw = raw_in(file)

    {:ok, %{id: second, revoked: 1}} = InstanceHealthToken.mint(file: file)
    second_raw = raw_in(file)

    assert first != second
    assert first_raw != second_raw
    assert {:error, :unauthorized} = InstanceHealthToken.verify(first_raw)
    assert {:ok, %ApiToken{id: ^second}} = InstanceHealthToken.verify(second_raw)
    assert Repo.get!(ApiToken, first).revoked_at
    assert is_nil(Repo.get!(ApiToken, admin.id).revoked_at)
    assert {:ok, _} = Auth.verify_token(admin_raw)
  end

  test "an unwritable path mints nothing and keeps the earlier token live", %{token_file: file} do
    {:ok, %{id: first}} = InstanceHealthToken.mint(file: file)
    first_raw = raw_in(file)
    before = Repo.aggregate(ApiToken, :count)

    blocked = Path.join([Path.dirname(file), "not-a-dir"])
    File.write!(blocked, "")

    assert {:error, {:write_failed, _, _}} =
             InstanceHealthToken.mint(file: Path.join(blocked, "agent.health.token"))

    assert Repo.aggregate(ApiToken, :count) == before
    assert {:ok, %ApiToken{id: ^first}} = InstanceHealthToken.verify(first_raw)
  end

  test "audits the mint without the secret", %{token_file: file} do
    {:ok, %{id: id}} = InstanceHealthToken.mint(file: file)
    raw = raw_in(file)

    event =
      Repo.one!(
        from e in Event, where: e.action == "agent_health_token_mint" and e.subject == ^id
      )

    assert event.category == "token"
    assert event.actor_type == "system"
    assert event.metadata["kind"] == "instance_health"
    refute inspect(event.metadata) =~ raw
  end

  test "the CLI prints the id and the path, never the token", %{token_file: file} do
    out = capture_io(fn -> assert InstanceHealthToken.cli(["--file", file]) == 0 end)
    raw = raw_in(file)

    assert out =~ "Agent health token id: "
    assert out =~ "Token written to #{file} (mode 0600)."
    refute out =~ raw
    refute out =~ "bp_health_"

    assert capture_io(:stderr, fn -> assert InstanceHealthToken.cli(["--nope"]) == 2 end) =~
             "usage: agent-health-token"
  end

  # The go-live's agent step runs `/opt/barkpark/api/start.sh agent-health-token`
  # (internal/cli/cloud/warmpool.go); the arm it calls must exist in start.sh.
  test "start.sh has the agent-health-token arm the go-live calls" do
    start = File.read!(Path.expand("../../../start.sh", __DIR__))
    assert start =~ "agent-health-token)"
    assert start =~ "exec mix barkpark.agent_health_token"
  end
end
