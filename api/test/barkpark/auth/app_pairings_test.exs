defmodule Barkpark.Auth.AppPairingsTest do
  @moduledoc """
  Pairing a phone app with a code its user approves in Studio
  (`Barkpark.Auth.AppPairings`), driven through the context.

  The full flow ends in a token owned and minted by the approver, so it is
  `self_minted` and passes the owner arm of `HostExecutionGate`. Every refusal
  arm asserts that no token was minted.
  """
  use Barkpark.DataCase, async: false

  import Ecto.Query
  import Barkpark.AccountsFixtures, only: [register_user: 1]

  alias Barkpark.Accounts
  alias Barkpark.Audit.Event
  alias Barkpark.Auth
  alias Barkpark.Auth.{ApiToken, AppPairing, AppPairings}
  alias Barkpark.Auth.AppPairings.Network
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.HostExecutionGate

  @password "correct-horse-battery"
  @secret String.duplicate("s", 40)

  setup do
    {:ok, ws} =
      Tenancy.create_workspace(%{slug: "pair-#{System.unique_integer([:positive])}", name: "P"})

    user = register_user("pair-#{System.unique_integer([:positive])}@example.test")
    {:ok, _} = TenancyAuth.create_membership(ws.id, user.id, "owner", "user")
    %{ws: ws, user: user, session: session!(user)}
  end

  defp session!(user, opts \\ []) do
    {:ok, raw} = Accounts.create_user_session_token(user, opts)
    {%Accounts.User{}, session} = Accounts.verify_user_session(raw)
    session
  end

  defp start!(name \\ "Pixel 9") do
    {:ok, %{pairing: pairing, code: code}} = AppPairings.start(name, @secret)
    {pairing, code}
  end

  defp tokens_of(user),
    do: Repo.aggregate(from(t in ApiToken, where: t.owner_user_id == ^user.id), :count)

  defp expire!(pairing) do
    {1, _} =
      from(p in AppPairing, where: p.id == ^pairing.id)
      |> Repo.update_all(set: [expires_at: DateTime.add(DateTime.utc_now(), -1)])
  end

  defp events(action, subject),
    do: Repo.all(from(e in Event, where: e.action == ^action and e.subject == ^subject))

  defp host_session(ws), do: %{execution_target: "registered_host", owner_workspace_id: ws.id}

  describe "the full flow" do
    test "a code approved with the password gives the app a self-minted token that drives the host",
         %{ws: ws, user: user, session: session} do
      {pairing, code} = start!()
      assert code =~ ~r/\A[A-Z2-9]{4}-[A-Z2-9]{4}\z/
      assert AppPairings.collect(pairing.id, @secret) == :pending

      assert {:ok, found} = AppPairings.find_pending(String.downcase(code))
      assert found.id == pairing.id
      assert found.device_name == "Pixel 9"

      assert {:ok, approved} = AppPairings.approve(pairing.id, user, session, @password, ws.id)
      assert approved.status == "approved"
      assert approved.approved_by_user_id == user.id

      assert {:ok, %{token: raw, api_token: minted}} = AppPairings.collect(pairing.id, @secret)
      assert String.starts_with?(raw, "bpapp_")

      {:ok, token} = Auth.verify_token(raw)
      assert token.id == minted.id
      assert token.owner_user_id == user.id
      assert token.self_minted
      assert token.workspace_id == ws.id
      assert Enum.sort(token.permissions) == ~w(chat read write)

      # The owner arm of the gate (`owner_users_token?/2`) passes for it.
      assert HostExecutionGate.authorize_turn(token, host_session(ws)) == :ok

      # Delivered once: the next poll is gone, and no second token exists.
      assert AppPairings.collect(pairing.id, @secret) == {:error, :gone}
      assert tokens_of(user) == 1

      row = Repo.get!(AppPairing, pairing.id)
      assert row.status == "collected"
      assert row.api_token_id == token.id
    end

    test "an MFA-fresh session approves without a password", %{ws: ws, user: user} do
      session = session!(user, mfa_verified: true)
      {pairing, _code} = start!()

      assert {:ok, _} = AppPairings.approve(pairing.id, user, session, nil, ws.id)
      assert {:ok, %{token: raw}} = AppPairings.collect(pairing.id, @secret)
      assert {:ok, %ApiToken{self_minted: true}} = Auth.verify_token(raw)
    end

    test "each pairing writes an approval and a mint audit entry, with no secret or address in either",
         %{ws: ws, user: user, session: session} do
      {:ok, %{pairing: pairing, code: code}} =
        AppPairings.start("Pixel 9", @secret, "203.0.113.77")

      assert pairing.started_network == "203.0.113.0/24"
      {:ok, _} = AppPairings.approve(pairing.id, user, session, @password, ws.id)
      {:ok, %{token: raw, api_token: token}} = AppPairings.collect(pairing.id, @secret)

      assert [approval] = events("app_pairing_approved", pairing.id)
      assert approval.actor_id == user.id
      assert approval.metadata["step_up"] == "password"

      assert [mint] = events("app_token_minted", token.id)
      assert mint.metadata["pairing_id"] == pairing.id
      assert mint.actor_id == user.id

      dump = inspect({approval, mint})

      for needle <- [
            raw,
            @secret,
            code,
            String.replace(code, "-", ""),
            @password,
            user.email,
            "203.0.113"
          ] do
        refute dump =~ needle
      end
    end

    test "the approval stores the approving session's id", %{ws: ws, user: user, session: session} do
      {pairing, _code} = start!()
      {:ok, approved} = AppPairings.approve(pairing.id, user, session, @password, ws.id)

      assert approved.approved_session_id == session.id
      assert Repo.get!(AppPairing, pairing.id).approved_session_id == session.id
    end
  end

  describe "the approving session" do
    test "signing out everywhere after approval leaves the collect gone, with no token",
         %{ws: ws, user: user, session: session} do
      {pairing, _code} = start!()
      {:ok, _} = AppPairings.approve(pairing.id, user, session, @password, ws.id)

      assert {:ok, revoked} = Accounts.revoke_all_user_sessions(user)
      assert revoked >= 1

      assert AppPairings.collect(pairing.id, @secret) == {:error, :gone}
      assert AppPairings.collect(pairing.id, @secret) == {:error, :gone}
      assert tokens_of(user) == 0
      assert events("app_token_minted", pairing.id) == []
      assert Repo.get!(AppPairing, pairing.id).api_token_id == nil
    end

    test "an approving session that has expired since approval mints nothing",
         %{ws: ws, user: user, session: session} do
      {pairing, _code} = start!()
      {:ok, _} = AppPairings.approve(pairing.id, user, session, @password, ws.id)

      {1, _} =
        from(s in Accounts.UserSession, where: s.id == ^session.id)
        |> Repo.update_all(set: [expires_at: DateTime.add(DateTime.utc_now(), -1)])

      assert AppPairings.collect(pairing.id, @secret) == {:error, :gone}
      assert tokens_of(user) == 0
    end

    test "signing out another session leaves the approval standing",
         %{ws: ws, user: user, session: session} do
      {:ok, other_raw} = Accounts.create_user_session_token(user)
      {pairing, _code} = start!()
      {:ok, _} = AppPairings.approve(pairing.id, user, session, @password, ws.id)

      Accounts.revoke_user_session_token(other_raw)

      assert {:ok, %{token: _}} = AppPairings.collect(pairing.id, @secret)
      assert tokens_of(user) == 1
    end
  end

  describe "racing collects" do
    test "two collects at once deliver exactly one token", %{ws: ws, user: user, session: session} do
      Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})

      {pairing, _code} = start!()
      {:ok, _} = AppPairings.approve(pairing.id, user, session, @password, ws.id)

      results =
        for(_ <- 1..2, do: Task.async(fn -> AppPairings.collect(pairing.id, @secret) end))
        |> Task.await_many(15_000)

      assert Enum.count(results, &match?({:ok, %{token: "bpapp_" <> _}}, &1)) == 1
      assert Enum.count(results, &(&1 == {:error, :gone})) == 1
      assert tokens_of(user) == 1
      assert Repo.get!(AppPairing, pairing.id).status == "collected"
    end
  end

  describe "expiry and single use" do
    test "an expired code is not found, cannot be approved, and the app's poll is gone",
         %{ws: ws, user: user, session: session} do
      {pairing, code} = start!()
      expire!(pairing)

      assert AppPairings.find_pending(code) == {:error, :not_found}

      assert AppPairings.approve(pairing.id, user, session, @password, ws.id) ==
               {:error, :not_found}

      assert AppPairings.collect(pairing.id, @secret) == {:error, :gone}
      assert tokens_of(user) == 0
    end

    test "an approval that expires before the collect mints nothing",
         %{ws: ws, user: user, session: session} do
      {pairing, _code} = start!()
      {:ok, _} = AppPairings.approve(pairing.id, user, session, @password, ws.id)
      expire!(pairing)

      assert AppPairings.collect(pairing.id, @secret) == {:error, :gone}
      assert tokens_of(user) == 0
    end

    test "a used code cannot be found or approved again", %{ws: ws, user: user, session: session} do
      {pairing, code} = start!()
      {:ok, _} = AppPairings.approve(pairing.id, user, session, @password, ws.id)

      assert AppPairings.find_pending(code) == {:error, :not_found}

      assert AppPairings.approve(pairing.id, user, session, @password, ws.id) ==
               {:error, :not_found}

      {:ok, _} = AppPairings.collect(pairing.id, @secret)
      assert AppPairings.find_pending(code) == {:error, :not_found}
      assert AppPairings.collect(pairing.id, @secret) == {:error, :gone}
      assert tokens_of(user) == 1
    end
  end

  describe "step-up" do
    test "approving without step-up fails and costs nothing", %{
      ws: ws,
      user: user,
      session: session
    } do
      {pairing, _code} = start!()

      for password <- [nil, ""] do
        assert AppPairings.approve(pairing.id, user, session, password, ws.id) ==
                 {:error, :step_up_required}
      end

      row = Repo.get!(AppPairing, pairing.id)
      assert row.status == "pending"
      assert row.failed_attempts == 0
      assert AppPairings.collect(pairing.id, @secret) == :pending
      assert tokens_of(user) == 0
    end

    test "a wrong password fails, and the fifth locks the pairing",
         %{ws: ws, user: user, session: session} do
      {pairing, code} = start!()

      for _ <- 1..AppPairings.max_failed_attempts() do
        assert AppPairings.approve(pairing.id, user, session, "not-the-password", ws.id) ==
                 {:error, :invalid_password}
      end

      assert Repo.get!(AppPairing, pairing.id).status == "locked"
      assert AppPairings.find_pending(code) == {:error, :not_found}

      # The shared per-user password budget is spent too, so the lock itself is
      # proven with a step-up that needs no password.
      assert AppPairings.approve(pairing.id, user, session!(user, mfa_verified: true), nil, ws.id) ==
               {:error, :not_found}

      assert AppPairings.collect(pairing.id, @secret) == {:error, :gone}
      assert tokens_of(user) == 0
    end
  end

  describe "who may approve" do
    test "nobody approves with another user's session, an admin included",
         %{ws: ws, user: user, session: session} do
      admin = register_user("pair-admin-#{System.unique_integer([:positive])}@example.test")
      {:ok, _} = TenancyAuth.create_membership(ws.id, admin.id, "admin", "user")
      admin_session = session!(admin)
      {pairing, _code} = start!()

      # The admin's own user with the owner's session, and the owner's user with
      # the admin's session: both refused before any password is checked.
      assert AppPairings.approve(pairing.id, admin, session, @password, ws.id) ==
               {:error, :not_found}

      assert AppPairings.approve(pairing.id, user, admin_session, @password, ws.id) ==
               {:error, :not_found}

      assert Repo.get!(AppPairing, pairing.id).status == "pending"
      assert tokens_of(user) == 0
      assert tokens_of(admin) == 0
    end

    test "an admin who approves gets a token for itself, never for anyone else",
         %{ws: ws, user: owner} do
      admin = register_user("pair-admin-#{System.unique_integer([:positive])}@example.test")
      {:ok, _} = TenancyAuth.create_membership(ws.id, admin.id, "admin", "user")
      {pairing, _code} = start!()

      {:ok, _} = AppPairings.approve(pairing.id, admin, session!(admin), @password, ws.id)
      {:ok, %{token: raw}} = AppPairings.collect(pairing.id, @secret)
      {:ok, token} = Auth.verify_token(raw)

      assert token.owner_user_id == admin.id
      assert tokens_of(owner) == 0
    end

    test "a user with no seat in the workspace cannot approve into it", %{
      user: user,
      session: session
    } do
      {:ok, other} =
        Tenancy.create_workspace(%{
          slug: "pair-x-#{System.unique_integer([:positive])}",
          name: "X"
        })

      {pairing, _code} = start!()

      assert AppPairings.approve(pairing.id, user, session, @password, other.id) ==
               {:error, :no_seat}

      assert Repo.get!(AppPairing, pairing.id).status == "pending"
    end
  end

  describe "brute force" do
    test "wrong poll secrets lock the pairing; the right secret then gets nothing",
         %{ws: ws, user: user, session: session} do
      {pairing, _code} = start!()
      {:ok, _} = AppPairings.approve(pairing.id, user, session, @password, ws.id)

      for _ <- 1..AppPairings.max_failed_attempts() do
        assert AppPairings.collect(pairing.id, String.duplicate("x", 40)) == {:error, :not_found}
      end

      assert Repo.get!(AppPairing, pairing.id).status == "locked"
      assert AppPairings.collect(pairing.id, @secret) == {:error, :gone}
      assert tokens_of(user) == 0
    end

    test "code lookups are metered per user and per IP" do
      source = %{barkpark_rate_limit_scope: "pair-#{System.unique_integer([:positive])}"}

      assert Enum.all?(1..10, fn _ -> AppPairings.allow?(:lookup_user, source, "u1") end)
      refute AppPairings.allow?(:lookup_user, source, "u1")
      assert AppPairings.allow?(:lookup_user, source, "u2")

      assert Enum.all?(1..20, fn _ -> AppPairings.allow?(:lookup_ip, source, "198.51.100.7") end)
      refute AppPairings.allow?(:lookup_ip, source, "198.51.100.7")

      assert Enum.all?(1..5, fn _ -> AppPairings.allow?(:start, source, "198.51.100.7") end)
      refute AppPairings.allow?(:start, source, "198.51.100.7")
    end

    test "starts are keyed per network: an IPv4 address, an IPv6 /64" do
      assert Network.start_key("198.51.100.7") == "198.51.100.7/32"
      assert Network.start_key("2001:db8:1:2:aaaa::1") == "2001:db8:1:2::/64"
      assert Network.start_key("2001:db8:1:2:ffff:ffff:ffff:ffff") == "2001:db8:1:2::/64"
      assert Network.start_key("2001:db8:1:3::1") == "2001:db8:1:3::/64"
      assert Network.start_key("unknown") == "unknown"
    end

    test "the network shown is coarse: an IPv4 /24, an IPv6 /48, nothing for junk" do
      assert Network.coarse("203.0.113.77") == "203.0.113.0/24"
      assert Network.coarse("2001:db8:abcd:12:34::5") == "2001:db8:abcd::/48"
      assert Network.coarse("unknown") == nil
      assert Network.coarse(nil) == nil
    end

    test "a start stores only the coarse network, never the address" do
      {:ok, %{pairing: pairing}} = AppPairings.start("Pixel", @secret, "2001:db8:abcd:12::99")
      row = Repo.get!(AppPairing, pairing.id)

      assert row.started_network == "2001:db8:abcd::/48"
      refute inspect(row) =~ "2001:db8:abcd:12"
    end

    test "a code is stored only as its hash" do
      {pairing, code} = start!()
      row = Repo.get!(AppPairing, pairing.id)
      bare = String.replace(code, "-", "")

      refute row.code_hash =~ bare
      refute row.secret_hash == @secret
      assert row.code_hash == :crypto.hash(:sha256, bare) |> Base.encode16(case: :lower)
    end
  end

  describe "input" do
    test "a start needs a device name and a long enough secret" do
      assert AppPairings.start("", @secret) == {:error, :invalid_device_name}
      assert AppPairings.start(nil, @secret) == {:error, :invalid_device_name}
      assert AppPairings.start("Pixel", "short") == {:error, :invalid_secret}
      assert AppPairings.start("Pixel", nil) == {:error, :invalid_secret}
    end

    test "a device name loses control characters and is cut at 64" do
      assert {:ok, "a b"} = AppPairings.clean_device_name("a\u0000\nb")
      assert {:ok, name} = AppPairings.clean_device_name(String.duplicate("é", 100))
      assert String.length(name) == 64
    end

    test "a typed code with the wrong letters or length matches nothing" do
      {_pairing, code} = start!()
      bare = String.replace(code, "-", "")

      assert AppPairings.find_pending(bare <> "A") == {:error, :not_found}
      assert AppPairings.find_pending(String.slice(bare, 0, 7) <> "0") == {:error, :not_found}
      assert AppPairings.find_pending(nil) == {:error, :not_found}
      assert {:ok, _} = AppPairings.find_pending(" " <> String.downcase(code) <> " ")
    end
  end
end
