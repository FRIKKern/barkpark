defmodule Barkpark.Accounts.PrivacyTest do
  use Barkpark.DataCase, async: true

  import Barkpark.TenancyFixtures

  # TOTP codes come from the window-stable helper ONLY — a code minted inline
  # can expire in the gap before the server validates it (honest-gates S1).
  import Barkpark.TotpTestHelper

  alias Barkpark.Accounts
  alias Barkpark.Accounts.{Privacy, User, UserSession, UserEmailToken}
  alias Barkpark.Audit
  alias Barkpark.Audit.Event
  alias Barkpark.Auth
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Auth.AppPairing
  alias Barkpark.Accounts.WebauthnCredential
  alias Barkpark.Sso.SocialIdentity
  alias Barkpark.Access
  alias Barkpark.Access.{ClaimFlow, Grant}
  alias Barkpark.Tenancy
  alias Barkpark.Tenancy.Membership
  alias Barkpark.Repo
  import Ecto.Query

  @password "correct-horse-battery"

  defp subject(email \\ "subject@example.com") do
    {:ok, user} = Accounts.register_user(%{email: email, password: @password})
    user
  end

  # A token row inserted directly, so expiry and ownership can be set freely.
  defp token_row!(attrs) do
    raw = "priv-" <> Ecto.UUID.generate()

    {:ok, token} =
      %ApiToken{}
      |> ApiToken.changeset(
        Map.merge(
          %{token_hash: ApiToken.hash_token(raw), label: "t", permissions: ["read"]},
          attrs
        )
      )
      |> Repo.insert()

    {raw, token}
  end

  # An api-token grantor seated as admin in `ws`, and a grant it mints to `email`.
  defp grant_to!(ws, email) do
    {:ok, grantor} =
      %ApiToken{}
      |> ApiToken.changeset(%{
        token_hash: ApiToken.hash_token("g-" <> Ecto.UUID.generate()),
        label: "grantor",
        permissions: ["read"]
      })
      |> Repo.insert()

    {:ok, _} = Tenancy.Auth.create_membership(ws.id, grantor.id, "admin", "api_token")

    {:ok, %{grant: grant, token: raw}} =
      Access.mint(grantor, %{grantee_email: email, workspace_id: ws.id, capabilities: ["read"]})

    {grant, raw}
  end

  # A collected phone-app pairing approved by `user`, inserted directly.
  defp pairing!(user, device_name, network) do
    now = DateTime.utc_now()

    Repo.insert!(%AppPairing{
      code_hash: Base.encode16(:crypto.strong_rand_bytes(32), case: :lower),
      secret_hash: Base.encode16(:crypto.strong_rand_bytes(32), case: :lower),
      device_name: device_name,
      started_network: network,
      status: "collected",
      approved_by_user_id: user.id,
      approved_session_id: Ecto.UUID.generate(),
      approved_workspace_id: Ecto.UUID.generate(),
      api_token_id: Ecto.UUID.generate(),
      expires_at: DateTime.add(now, 600, :second),
      approved_at: now,
      collected_at: now
    })
  end

  test "standalone reclaim takes the audit chain before deleting sessions" do
    user = subject()
    {:ok, _token} = Accounts.create_user_session_token(user)
    trace = {__MODULE__, make_ref()}

    scope =
      case Tenancy.get_default_workspace() do
        %{id: id} -> id
        nil -> "\x00global"
      end

    global_key = :erlang.crc32("barkpark.audit.chain:" <> scope)

    :ok =
      :telemetry.attach(
        trace,
        [:barkpark, :repo, :query],
        fn _, _, %{query: query, params: params}, {test, trace} ->
          if self() == test do
            cond do
              query =~ "pg_advisory_xact_lock" -> send(test, {trace, {:audit_lock, hd(params)}})
              query =~ ~s(DELETE FROM "user_sessions") -> send(test, {trace, :session_delete})
              true -> :ok
            end
          end
        end,
        {self(), trace}
      )

    try do
      assert {:ok, %{confirmed_at: %DateTime{}}} = Privacy.reclaim_unconfirmed(user)
    after
      :telemetry.detach(trace)
    end

    assert_receive {^trace, first}
    assert first == {:audit_lock, global_key}
    assert_receive {^trace, :session_delete}
  end

  describe "export_subject/1" do
    test "lists passkeys and social identities with non-secret fields only" do
      user = subject("export-creds@example.com")

      pk =
        Repo.insert!(%WebauthnCredential{
          user_id: user.id,
          credential_id: :crypto.strong_rand_bytes(16),
          cose_key: :erlang.term_to_binary(%{-2 => "x", -3 => "y"}),
          nickname: "yubikey"
        })

      si =
        Repo.insert!(%SocialIdentity{user_id: user.id, provider: "github", external_id: "gh-77"})

      # another user's rows stay out of this export
      other = subject("export-creds-other@example.com")

      Repo.insert!(%WebauthnCredential{
        user_id: other.id,
        credential_id: :crypto.strong_rand_bytes(16),
        cose_key: :erlang.term_to_binary(%{}),
        nickname: "theirs"
      })

      export = Privacy.export_subject(user)

      assert [p] = export.passkeys
      assert Map.keys(p) |> Enum.sort() == [:created_at, :id, :last_used_at, :nickname]
      assert p.id == pk.id
      assert p.nickname == "yubikey"

      assert [i] = export.social_identities
      assert Map.keys(i) |> Enum.sort() == [:created_at, :external_id, :id, :provider]
      assert i.id == si.id
      assert i.provider == "github"

      # the export is JSON-encodable (the HTTP surface renders it) and carries
      # no authenticator material
      encoded = Jason.encode!(export)
      refute encoded =~ Base.encode64(pk.credential_id)
      refute encoded =~ Base.encode64(pk.cose_key)
    end

    test "lists the subject's own API tokens by id and name only — no hash or secret" do
      user = subject("export-tokens@example.com")

      {:ok, {raw, pat}} =
        Auth.create_personal_access_token("laptop", ["read"],
          owner_user_id: user.id,
          created_by: user.email
        )

      # someone else's token is not in this subject's export
      other = subject("export-other@example.com")

      {:ok, {_, _}} =
        Auth.create_personal_access_token("theirs", ["read"], owner_user_id: other.id)

      export = Privacy.export_subject(user)

      assert [row] = export.api_tokens
      assert row.id == pat.id
      assert row.name == "laptop"
      assert Map.keys(row) |> Enum.sort() == [:created_at, :expires_at, :id, :name, :revoked_at]

      encoded = Jason.encode!(export)
      refute encoded =~ raw
      refute encoded =~ pat.token_hash
    end

    test "returns the account + related data, without secret material" do
      user = subject()
      {:ok, _token} = Accounts.create_user_session_token(user)
      {:ok, ws} = Tenancy.create_workspace(%{slug: "priv-ws", name: "WS"})
      {:ok, _} = Tenancy.Auth.create_membership(ws.id, user.id, "member", "user")

      export = Privacy.export_subject(user)

      assert export.account.id == user.id
      assert export.account.email == "subject@example.com"
      assert length(export.sessions) == 1
      assert [%{workspace_id: _, role: "member"}] = export.memberships
      # never leak credentials
      refute Map.has_key?(export.account, :hashed_password)
      assert Enum.all?(export.sessions, &(not Map.has_key?(&1, :token_hash)))
    end
  end

  describe "erase_subject/1" do
    test "scrubs PII, revokes access, retains the row, and audits" do
      user = subject("erase-me@example.com")
      {:ok, _} = Accounts.create_user_session_token(user)
      {:ok, _} = Accounts.build_email_token(user, "reset")
      {:ok, ws} = Tenancy.create_workspace(%{slug: "erase-ws", name: "WS"})
      {:ok, _} = Tenancy.Auth.create_membership(ws.id, user.id, "member", "user")
      # arm MFA so we can prove it's cleared
      secret = Accounts.totp_secret()

      {:ok, _user, _codes} =
        Accounts.enable_totp(user, secret, totp_code_stable!(secret))

      user = Accounts.get_user(user.id)
      assert {:ok, summary} = Privacy.erase_subject(user)

      assert summary.sessions_deleted == 1
      assert summary.memberships_deleted == 1
      assert summary.email_tokens_deleted == 1

      # access revoked
      assert Repo.aggregate(from(s in UserSession, where: s.user_id == ^user.id), :count) == 0
      assert Repo.aggregate(from(t in UserEmailToken, where: t.user_id == ^user.id), :count) == 0

      assert Repo.aggregate(
               from(m in Membership,
                 where: m.principal_type == "user" and m.principal_id == ^user.id
               ),
               :count
             ) == 0

      # PII scrubbed, row retained
      erased = Accounts.get_user(user.id)
      assert erased != nil
      assert erased.email == "erased-#{user.id}@erased.invalid"
      assert erased.totp_enabled == false
      assert is_nil(erased.confirmed_at)
      refute User.valid_password?(erased, @password)

      # audited on the tamper-evident trail
      ev =
        Repo.one(from e in Event, where: e.action == "subject_erased" and e.actor_id == ^user.id)

      assert ev.category == "auth"
      assert ev.metadata["pseudonymised"] == true
      assert :ok == Audit.verify_chain(nil)
    end

    test "revokes every API token the subject owns, in the audited revoke path" do
      user = subject("erase-tokens@example.com")

      {:ok, {raw_pat, pat}} =
        Auth.create_personal_access_token("cli", ["read"],
          owner_user_id: user.id,
          created_by: user.email
        )

      # an owned token already past its expiry: revoked too, so the record is final
      past = DateTime.utc_now() |> DateTime.add(-3600) |> DateTime.truncate(:second)
      {_raw_old, old} = token_row!(%{owner_user_id: user.id, expires_at: past})

      # a machine token the subject minted for a workspace: not theirs to lose,
      # but it must stop naming them
      {raw_machine, machine} = token_row!(%{created_by: user.email})

      # another user's token is untouched
      other = subject("erase-bystander@example.com")

      {:ok, {raw_other, _}} =
        Auth.create_personal_access_token("x", ["read"], owner_user_id: other.id)

      assert {:ok, %ApiToken{}} = Auth.verify_token(raw_pat)

      assert {:ok, summary} = Privacy.erase_subject(user)
      assert summary.api_tokens_revoked == 2
      refute Map.has_key?(summary, :revoked_token_ids)

      assert {:error, :unauthorized} = Auth.verify_token(raw_pat)
      assert %DateTime{} = Repo.get!(ApiToken, pat.id).revoked_at
      assert %DateTime{} = Repo.get!(ApiToken, old.id).revoked_at

      assert {:ok, _} = Auth.verify_token(raw_machine)
      assert Repo.get!(ApiToken, machine.id).created_by == "erased-#{user.id}@erased.invalid"
      assert Repo.get!(ApiToken, pat.id).created_by == "erased-#{user.id}@erased.invalid"
      assert {:ok, _} = Auth.verify_token(raw_other)

      # one token_revoked audit row per revoked token, from the shared primitive
      revoked_subjects =
        Repo.all(from e in Event, where: e.action == "token_revoked", select: e.subject)

      assert pat.id in revoked_subjects
      assert old.id in revoked_subjects

      # the erasure event counts them and carries no token material
      ev =
        Repo.one(from e in Event, where: e.action == "subject_erased" and e.actor_id == ^user.id)

      assert ev.metadata["api_tokens_revoked"] == 2
      metadata = Jason.encode!(ev.metadata)
      refute metadata =~ raw_pat
      refute metadata =~ pat.token_hash
      refute metadata =~ pat.id
      assert :ok == Audit.verify_chain(nil)
    end

    test "deletes passkeys and social-login links, which log in without a password" do
      user = subject("erase-creds@example.com")

      Repo.insert!(%WebauthnCredential{
        user_id: user.id,
        credential_id: :crypto.strong_rand_bytes(16),
        cose_key: :erlang.term_to_binary(%{}),
        nickname: "yubikey"
      })

      Repo.insert!(%SocialIdentity{user_id: user.id, provider: "google", external_id: "g-erase"})

      assert {:ok, summary} = Privacy.erase_subject(user)
      assert summary.passkeys_deleted == 1
      assert summary.social_identities_deleted == 1

      assert Repo.aggregate(from(c in WebauthnCredential, where: c.user_id == ^user.id), :count) ==
               0

      assert Repo.aggregate(from(i in SocialIdentity, where: i.user_id == ^user.id), :count) == 0
    end

    test "deletes user_prefs rows -- a per-account search/filter history has nothing to pseudonymise" do
      user = subject("erase-prefs@example.com")
      ws = create_workspace!()

      {:ok, _} =
        Barkpark.UserPrefs.put(user.id, ws.id, "production", "recent_searches", %{
          "queries" => ["a secret project name"]
        })

      assert {:ok, summary} = Privacy.erase_subject(user)
      assert summary.user_prefs_deleted == 1

      assert Repo.aggregate(
               from(p in Barkpark.UserPrefs.UserPref, where: p.user_id == ^user.id),
               :count
             ) == 0
    end

    test "deletes a pending workspace invitation -- an erased identity accepting one later would be a ghost seat" do
      user = subject("erase-invited@example.com")
      ws = create_workspace!()

      {:ok, _invitation} =
        %Barkpark.Tenancy.Invitation{}
        |> Barkpark.Tenancy.Invitation.changeset(
          %{workspace_id: ws.id, user_id: user.id, role: "member", invited_by: "user:someone"},
          Tenancy.Auth.valid_role_names(ws.id)
        )
        |> Repo.insert()

      assert {:ok, summary} = Privacy.erase_subject(user)
      assert summary.invitations_deleted == 1

      assert Repo.aggregate(
               from(i in Barkpark.Tenancy.Invitation, where: i.user_id == ^user.id),
               :count
             ) == 0
    end

    test "deletes the subject's phone-app pairings, which keep a device name and network" do
      user = subject("erase-pairing@example.com")
      other = subject("keep-pairing@example.com")

      pairing!(user, "Kari's iPhone", "203.0.113.0/24")
      kept = pairing!(other, "Ola's phone", "198.51.100.0/24")

      assert {:ok, summary} = Privacy.erase_subject(user)
      assert summary.app_pairings_deleted == 1

      assert Repo.aggregate(
               from(p in AppPairing, where: p.approved_by_user_id == ^user.id),
               :count
             ) == 0

      assert %AppPairing{device_name: "Ola's phone", approved_by_user_id: other_id} =
               Repo.get(AppPairing, kept.id)

      assert other_id == other.id

      ev =
        Repo.one(from e in Event, where: e.action == "subject_erased" and e.actor_id == ^user.id)

      assert ev.metadata["app_pairings_deleted"] == 1
    end

    test "grants addressed to the subject lose the email and cannot be claimed by a new account at it" do
      ws = create_workspace!()
      user = subject("grant-me@example.com")
      user = Accounts.confirm_provisioned_user(user)

      # a pending grant, addressed with different casing (not normalised at mint)
      {pending, pending_raw} = grant_to!(ws, "Grant-Me@Example.com")
      # a grant the subject already claimed
      {claimed, claimed_raw} = grant_to!(ws, "grant-me@example.com")
      assert {:ok, _} = ClaimFlow.resolve(claimed_raw, user)
      # a bystander's grant is untouched
      {bystander, _} = grant_to!(ws, "someone-else@example.com")

      assert {:ok, summary} = Privacy.erase_subject(user)

      # Whoever registers the old address next must not inherit the invitation.
      {:ok, newcomer} =
        Accounts.register_user(%{email: "grant-me@example.com", password: @password})

      newcomer = Accounts.confirm_provisioned_user(newcomer)
      assert :invalid == ClaimFlow.resolve(pending_raw, newcomer)
      assert is_nil(Repo.get!(Grant, pending.id).claimed_at)

      assert Repo.aggregate(
               from(g in Grant,
                 where: fragment("lower(?)", g.grantee_email) == "grant-me@example.com"
               ),
               :count
             ) == 0

      erased = "erased-#{user.id}@erased.invalid"
      assert Repo.get!(Grant, pending.id).grantee_email == erased
      assert Repo.get!(Grant, claimed.id).grantee_email == erased
      assert Repo.get!(Grant, bystander.id).grantee_email == "someone-else@example.com"
      assert summary.grants_pseudonymised == 2

      ev =
        Repo.one(from e in Event, where: e.action == "subject_erased" and e.actor_id == ^user.id)

      assert ev.metadata["grants_pseudonymised"] == 2
    end
  end
end
