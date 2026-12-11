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

    test "each pairing writes an approval and a mint audit entry, with no secret in either",
         %{ws: ws, user: user, session: session} do
      {pairing, code} = start!()
      {:ok, _} = AppPairings.approve(pairing.id, user, session, @password, ws.id)
      {:ok, %{token: raw, api_token: token}} = AppPairings.collect(pairing.id, @secret)

      assert [approval] = events("app_pairing_approved", pairing.id)
      assert approval.actor_id == user.id
      assert approval.metadata["step_up"] == "password"

      assert [mint] = events("app_token_minted", token.id)
      assert mint.metadata["pairing_id"] == pairing.id
      assert mint.actor_id == user.id

      dump = inspect({approval, mint})

      for needle <- [raw, @secret, code, String.replace(code, "-", ""), @password, user.email] do
        refute dump =~ needle
      end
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
