defmodule Barkpark.Auth.PublishPermissionMintTest do
  @moduledoc """
  The mints that act for a seat that publishes carry `publish` (gh-36046), so
  they keep publishing after `:publish_permission_cutover`:

    * the Studio chat loopback token, when its minter may publish there;
    * a workspace-admin seat token, which the widened
      `api_tokens_seat_scope_check` admits.

  And a cutover that does not parse says so at boot.
  """
  use Barkpark.DataCase, async: false

  import ExUnit.CaptureLog

  alias Barkpark.{Accounts, Auth, Repo, Tenancy}
  alias Barkpark.Auth.{ApiToken, PublishPermission, SeatTokens}
  alias Barkpark.Tenancy.Auth, as: TAuth

  defp workspace! do
    {:ok, ws} =
      Tenancy.create_workspace(%{
        slug: "pp-mint-#{System.unique_integer([:positive])}",
        name: "pp mint"
      })

    ws
  end

  defp user!(ws, role) do
    {:ok, user} =
      Accounts.register_user(%{
        email: "pp-mint-#{System.unique_integer([:positive])}@example.com",
        password: "correct-horse-battery"
      })

    {:ok, _} = TAuth.create_membership(ws.id, user.id, role, "user")
    user
  end

  # A token seated in `ws` with `role`; no membership from the mint itself.
  defp token!(ws, perms, role) do
    {:ok, token} =
      Auth.create_token(
        "pp-mint-#{System.unique_integer([:positive])}",
        "pp",
        "production",
        perms
      )

    {:ok, _} = TAuth.create_membership(ws.id, token.id, role, "api_token")
    token
  end

  defp chat_perms(minter, ws) do
    {:ok, {_raw, token}} =
      Auth.create_claude_session_token(minter, Ecto.UUID.generate(), workspace_id: ws.id)

    Enum.sort(token.permissions)
  end

  describe "the Studio chat loopback token" do
    test "carries `publish` when its token minter holds `publish` or `admin`" do
      ws = workspace!()

      for perms <- [["read", "write", "publish"], ["read", "write", "admin"]] do
        assert chat_perms(token!(ws, perms, "member"), ws) == ~w(chat publish read write),
               "a #{inspect(perms)} minter's chat token should publish"
      end
    end

    test "carries `publish` for a user minter in a seat that publishes" do
      ws = workspace!()

      for role <- ~w(owner admin member) do
        assert chat_perms(user!(ws, role), ws) == ~w(chat publish read write),
               "a #{role} user's chat token should publish"
      end
    end

    test "stays draft-only for a `write`-only token or a contributor seat" do
      ws = workspace!()

      assert chat_perms(token!(ws, ["read", "write"], "member"), ws) == ~w(chat read write)

      assert chat_perms(token!(ws, ["read", "write", "publish"], "contributor"), ws) ==
               ~w(chat read write)

      assert chat_perms(user!(ws, "contributor"), ws) == ~w(chat read write)
    end
  end

  describe "a workspace-admin seat token" do
    test "is minted `read,write,publish`" do
      assert SeatTokens.permissions("workspace_admin", ["read"]) == ~w(read write publish)
      assert SeatTokens.permissions(nil, ["read"]) == ["read"]
    end

    test "the seat check admits the new set and the old one, and nothing wider" do
      ws = workspace!()
      expires = DateTime.utc_now() |> DateTime.add(3600) |> DateTime.truncate(:second)

      insert = fn perms ->
        %ApiToken{}
        |> ApiToken.changeset(%{
          token_hash: ApiToken.hash_token("pp-seat-#{System.unique_integer([:positive])}"),
          label: "pp seat",
          dataset: "production",
          permissions: perms,
          workspace_id: ws.id,
          seat_scope: "workspace_admin",
          expires_at: expires
        })
        |> Repo.insert()
      end

      assert {:ok, _} = insert.(~w(read write publish))
      assert {:ok, _} = insert.(~w(read write))
      assert {:error, changeset} = insert.(~w(read write publish admin))
      assert changeset.errors[:seat_scope], "a seat token with `admin` was admitted"
    end
  end

  describe "rotation keeps `publish` under the never-escalate cap" do
    test "an admin rotates a `publish` token; a `write`-only admin seat may not" do
      ws = workspace!()

      {:ok, target} =
        Auth.create_token(
          "pp-rot-#{System.unique_integer([:positive])}",
          "pp rot",
          "production",
          ~w(read write publish),
          ws.id
        )

      writer = token!(ws, ~w(read write), "admin")
      assert {:error, :forbidden} = Auth.rotate_token(target.id, writer, grace_seconds: 0)

      admin = token!(ws, ~w(read write admin), "admin")
      assert {:ok, {_raw, successor, _}} = Auth.rotate_token(target.id, admin, grace_seconds: 0)
      assert successor.permissions == ~w(read write publish)

      # The control: the same `write`-only actor rotates a `write`-only token.
      {:ok, plain} =
        Auth.create_token(
          "pp-rot-#{System.unique_integer([:positive])}",
          "pp rot",
          "production",
          ~w(read write),
          ws.id
        )

      assert {:ok, _} = Auth.rotate_token(plain.id, writer, grace_seconds: 0)
    end
  end

  describe "the cutover at boot" do
    setup do
      previous = Application.get_env(:barkpark, :publish_permission_cutover)
      on_exit(fn -> Application.put_env(:barkpark, :publish_permission_cutover, previous) end)
    end

    test "a value that does not parse logs a warning; a good one or none stays quiet" do
      Application.put_env(:barkpark, :publish_permission_cutover, "next tuesday")
      log = capture_log(fn -> assert PublishPermission.warn_if_unparsed() == :ok end)
      assert log =~ "BARKPARK_PUBLISH_PERMISSION_CUTOVER does not parse"
      assert log =~ "NO grace"

      for quiet <- ["2027-01-11", ~U[2027-01-11 00:00:00Z], nil] do
        Application.put_env(:barkpark, :publish_permission_cutover, quiet)

        refute capture_log(fn -> PublishPermission.warn_if_unparsed() end) =~
                 "[PublishPermission]",
               "#{inspect(quiet)} should not warn"
      end
    end
  end
end
