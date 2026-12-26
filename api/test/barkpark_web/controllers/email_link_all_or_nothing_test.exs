defmodule BarkparkWeb.EmailLinkAllOrNothingTest do
  @moduledoc """
  Using an email link and the reset that comes with the first one are a single
  step.

    * If any part of it fails, nothing has changed and the link still works.
      The failure is a real database error, raised at each step in turn.
    * Two uses of one link at the same time: one signs in, the other gets the
      answer a used link gets. Each use runs on a database connection of its
      own, and both are shown to be waiting on a lock before either may go on,
      so they overlap in every round.
    * An account confirmed, or a sign-in rule changed, while a link is being
      used: what was decided first holds.
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.AccountsFixtures
  import Barkpark.TenancyFixtures
  import Barkpark.TotpTestHelper
  import Ecto.Query

  alias Barkpark.{Accounts, Auth, LockWaiter, Repo, Tenancy, Unboxed}
  alias Barkpark.Accounts.{User, UserEmailToken, UserSession, WebauthnCredential}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Sso.SocialIdentity
  alias Barkpark.Tenancy.{Membership, Organization, Workspace}
  alias BarkparkWeb.UserSocket

  @password "correct-horse-battery"

  defp uniq(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  defp open(:api, token) do
    scoped_conn()
    |> put_req_header("content-type", "application/json")
    |> post("/v1/auth/magic-login", Jason.encode!(%{token: token}))
  end

  defp open(:browser, token), do: post(scoped_conn(), "/auth/magic/" <> token)

  defp signed_in?(:api, conn), do: conn.status == 201
  defp signed_in?(:browser, conn), do: is_binary(get_session(conn, "user_session"))

  defp refused?(:api, conn),
    do: conn.status == 401 and conn.resp_body =~ "invalid_token"

  defp refused?(:browser, conn),
    do: conn.status == 302 and redirected_to(conn) == "/login/magic"

  defp bearer_status(raw, path) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> get(path)
    |> Map.fetch!(:status)
  end

  # ── all or nothing ─────────────────────────────────────────────────────────

  # Every part the reset touches, read back from the tables.
  defp everything(user) do
    ids = fn schema -> Repo.all(from r in schema, where: r.user_id == ^user.id, select: r.id) end

    %{
      user:
        User
        |> Repo.get!(user.id)
        |> Map.take(~w(hashed_password confirmed_at totp_secret totp_enabled
           recovery_codes_hashed last_totp_at)a),
      sessions: Enum.sort(ids.(UserSession)),
      links: Enum.sort(ids.(UserEmailToken)),
      passkeys: Enum.sort(ids.(WebauthnCredential)),
      linked: Enum.sort(ids.(SocialIdentity)),
      api_tokens:
        Repo.all(
          from t in ApiToken,
            where: t.owner_user_id == ^user.id,
            select: {t.id, t.revoked_at}
        )
    }
  end

  defp account_with_everything! do
    user = register_unconfirmed_user(uniq("whole") <> "@example.com")
    {:ok, session} = Accounts.create_user_session_token(user)

    {:ok, {api_token, _row}} =
      Auth.create_personal_access_token("laptop", ["read"],
        owner_user_id: user.id,
        workspace_id: create_workspace!().id
      )

    Repo.insert!(%WebauthnCredential{
      user_id: user.id,
      credential_id: :crypto.strong_rand_bytes(16),
      cose_key: :erlang.term_to_binary(%{})
    })

    Repo.insert!(%SocialIdentity{user_id: user.id, provider: "github", external_id: uniq("gh")})
    secret = Accounts.totp_secret()
    {:ok, user, _codes} = Accounts.enable_totp(user, secret, totp_code_stable!(secret))
    {:ok, link, _user} = Accounts.build_login_token(user.email)
    %{user: user, session: session, api_token: api_token, link: link}
  end

  # From here on, `operation` on `table` raises on this connection.
  defp fail_at!(table, operation, condition) do
    Repo.query!("""
    CREATE FUNCTION bp_test_email_link_fault() RETURNS trigger AS $fn$
    BEGIN
      RAISE EXCEPTION 'bp_test: fault at % on %', TG_OP, TG_TABLE_NAME;
    END;
    $fn$ LANGUAGE plpgsql
    """)

    Repo.query!("""
    CREATE TRIGGER bp_test_email_link_fault_trg
    BEFORE #{operation} ON #{table}
    FOR EACH ROW WHEN (#{condition}) EXECUTE FUNCTION bp_test_email_link_fault()
    """)
  end

  # In the order the steps run, first to last.
  @steps [
    {"the link", "user_email_tokens", "DELETE", "true"},
    {"sessions", "user_sessions", "DELETE", "true"},
    {"passkeys", "webauthn_credentials", "DELETE", "true"},
    {"linked logins", "social_identities", "DELETE", "true"},
    {"API tokens", "api_tokens", "UPDATE", "NEW.revoked_at IS NOT NULL"},
    {"the account", "users", "UPDATE", "true"},
    {"the audit record", "audit_events", "INSERT", "NEW.action = 'unconfirmed_account_reclaimed'"}
  ]

  for door <- [:api, :browser], {name, table, operation, condition} <- @steps do
    @door door
    @fault {table, operation, condition}

    test "a failure at #{name} leaves everything as it was, and the link still works (#{door})" do
      account = account_with_everything!()
      before = everything(account.user)
      {table, operation, condition} = @fault
      fail_at!(table, operation, condition)

      for id <- before.sessions,
          do: Phoenix.PubSub.subscribe(Barkpark.PubSub, UserSocket.session_disconnect_topic(id))

      for {id, nil} <- before.api_tokens,
          do: Phoenix.PubSub.subscribe(Barkpark.PubSub, UserSocket.disconnect_topic(id))

      error = assert_raise Postgrex.Error, fn -> open(@door, account.link) end
      assert error.postgres.message =~ "bp_test: fault at #{operation} on #{table}"

      refute_received %Phoenix.Socket.Broadcast{event: "disconnect"}

      Repo.query!("DROP TRIGGER bp_test_email_link_fault_trg ON #{table}")
      assert everything(account.user) == before
      assert before.user.confirmed_at == nil
      assert length(before.links) == 1
      assert User.valid_password?(Repo.get!(User, account.user.id), @password)
      assert bearer_status(account.session, "/v1/auth/me") == 200
      assert bearer_status(account.api_token, "/v1/auth/token") == 200

      assert signed_in?(@door, open(@door, account.link))
      now = everything(account.user)
      assert now.user.confirmed_at
      assert {now.links, now.passkeys, now.linked} == {[], [], []}
      assert now.user.totp_enabled == false
      assert [{_id, %DateTime{}}] = now.api_tokens
      assert bearer_status(account.session, "/v1/auth/me") == 401
    end
  end

  # ── two uses at once ───────────────────────────────────────────────────────

  @rounds 20

  for {name, doors} <- [
        {"both at the API", [:api, :api]},
        {"both in the browser", [:browser, :browser]},
        {"one at each door", [:api, :browser]}
      ] do
    @doors doors
    @tag timeout: 180_000
    test "two uses of one link at the same time: one signs in, the other is refused (#{name})" do
      rounds = for _ <- 1..@rounds, do: round!(@doors)
      assert length(rounds) == @rounds
      assert Enum.all?(rounds, &(&1 == :overlapped))
    end
  end

  # ── something else first ───────────────────────────────────────────────────

  for {name, confirm} <- [{"by its own link", :link}, {"by an operator", :operator}],
      door <- [:api, :browser] do
    @confirm confirm
    @door door
    test "an account confirmed #{name} while a sign-in link is used is not reset (#{door})" do
      {user, link} = Unboxed.run(&committed_account!/0)
      {:ok, own_link} = Unboxed.run(fn -> Accounts.build_email_token(user, "confirm") end)

      confirm = fn ->
        case @confirm do
          :link -> {:ok, %User{}} = Accounts.confirm_user(own_link)
          :operator -> %User{} = Accounts.confirm_account_by_operator(user)
        end
      end

      try do
        assert signed_in?(@door, while_held(confirm, fn -> open(@door, link) end))

        Unboxed.run(fn ->
          now = Repo.get!(User, user.id)
          assert now.confirmed_at
          assert User.valid_password?(now, @password)
          # The one from before, and the new one.
          assert Repo.aggregate(from(s in UserSession, where: s.user_id == ^user.id), :count) == 2
        end)
      after
        Unboxed.run(fn -> delete_committed!(user) end)
      end
    end
  end

  test "a confirmation link pressed while a sign-in link is used answers as a used link" do
    {user, link} = Unboxed.run(&committed_account!/0)
    {:ok, own_link} = Unboxed.run(fn -> Accounts.build_email_token(user, "confirm") end)

    try do
      sign_in = fn -> {:reset, %User{}} = Accounts.consume_login_token(link) end
      assert while_held(sign_in, fn -> Accounts.confirm_user(own_link) end) == :error
      assert Unboxed.run(fn -> Repo.get!(User, user.id) end).confirmed_at
    after
      Unboxed.run(fn -> delete_committed!(user) end)
    end
  end

  for door <- [:api, :browser] do
    @door door
    test "an organization that stops allowing email links while one is used refuses it (#{door})" do
      {user, link} = Unboxed.run(&committed_account!/0)
      org = Unboxed.run(fn -> committed_organization!(user) end)

      change_rule = fn ->
        Accounts.Privacy.lock_for_credential_revocation!()
        {:ok, _} = Tenancy.set_organization_allowed_auth_methods(org.id, ["sso"])
      end

      try do
        refused = while_held(change_rule, fn -> open(@door, link) end)
        refute signed_in?(@door, refused)
        assert refused.resp_body =~ "Magic-link sign-in is disabled"

        Unboxed.run(fn ->
          now = Repo.get!(User, user.id)
          assert now.confirmed_at == nil
          assert User.valid_password?(now, @password)
          assert Repo.aggregate(from(s in UserSession, where: s.user_id == ^user.id), :count) == 1
        end)
      after
        Unboxed.run(fn -> delete_committed!(user, org) end)
      end
    end
  end

  # Runs `first` in a transaction that stays open until `second`, on another
  # connection, is waiting for a lock. Returns what `second` returned.
  defp while_held(first, second) do
    holder = hold(first)
    {task, backend} = LockWaiter.start(second)
    LockWaiter.await_lock!(backend)
    send(holder.pid, :release)
    assert {:ok, :released} = Task.await(holder, 15_000)
    Task.await(task, 15_000)
  end

  # These rows are committed: the uses run on real connections, outside the
  # sandbox. Each round deletes its own.
  defp round!(doors) do
    {user, link} = Unboxed.run(&committed_account!/0)

    try do
      holder = hold_link(link)
      uses = for door <- doors, do: {door, LockWaiter.start(fn -> open(door, link) end)}
      backends = for {_door, {_task, backend}} <- uses, do: backend
      assert length(Enum.uniq(backends)) == 2

      # Both are past the lookup and stopped at a lock at the same moment.
      Enum.each(backends, &LockWaiter.await_lock!/1)
      Enum.each(backends, &LockWaiter.await_lock!/1)
      send(holder.pid, :release)
      assert {:ok, :released} = Task.await(holder, 15_000)

      answers = for {door, {task, _backend}} <- uses, do: {door, Task.await(task, 15_000)}
      assert Enum.count(answers, fn {door, conn} -> signed_in?(door, conn) end) == 1
      assert Enum.count(answers, fn {door, conn} -> refused?(door, conn) end) == 1

      Unboxed.run(fn ->
        now = Repo.get!(User, user.id)
        assert now.confirmed_at
        refute User.valid_password?(now, @password)
        assert Repo.aggregate(from(s in UserSession, where: s.user_id == ^user.id), :count) == 1

        assert Repo.aggregate(from(t in UserEmailToken, where: t.user_id == ^user.id), :count) ==
                 0
      end)

      :overlapped
    after
      Unboxed.run(fn -> delete_committed!(user) end)
    end
  end

  defp committed_account! do
    user =
      Repo.insert!(%User{
        email: uniq("twice") <> "@example.com",
        # The cheapest hash: this test makes one account per round.
        hashed_password: Argon2.hash_pwd_salt(@password, t_cost: 1, m_cost: 8)
      })

    {:ok, _session} = Accounts.create_user_session_token(user)
    {:ok, link, _user} = Accounts.build_login_token(user.email)
    {user, link}
  end

  defp committed_organization!(user) do
    slug = uniq("at-once")
    org = Repo.insert!(%Organization{slug: slug, name: slug})
    workspace = Repo.insert!(%Workspace{slug: slug, name: slug, organization_id: org.id})

    Repo.insert!(%Membership{
      workspace_id: workspace.id,
      principal_type: "user",
      principal_id: user.id,
      role: "member"
    })

    org
  end

  defp hold_link(link) do
    hash = UserEmailToken.hash_token(link)

    hold(fn ->
      Repo.one!(from t in UserEmailToken, where: t.token_hash == ^hash, lock: "FOR UPDATE")
    end)
  end

  defp hold(fun) do
    parent = self()

    holder =
      Task.async(fn ->
        Unboxed.run(fn ->
          Repo.transaction(fn ->
            fun.()
            send(parent, {:held, self()})

            receive do
              :release -> :released
            after
              12_000 -> :timeout
            end
          end)
        end)
      end)

    pid = holder.pid
    assert_receive {:held, ^pid}, 5_000
    holder
  end

  defp delete_committed!(user, org \\ nil) do
    {:ok, _} =
      Repo.transaction(fn ->
        # `audit_events` is append-only by trigger; `replica` skips triggers for
        # this transaction only, so the children are deleted by hand.
        Repo.query!("SET LOCAL session_replication_role = replica")
        subjects = for row <- [user, org], row, do: row.id
        Repo.query!("DELETE FROM audit_events WHERE subject = ANY($1)", [subjects])

        if org do
          seats = from m in Membership, where: m.principal_id == ^user.id
          Repo.delete_all(seats)
          Repo.delete_all(from w in Workspace, where: w.organization_id == ^org.id)
          Repo.delete_all(from o in Organization, where: o.id == ^org.id)
        end

        Repo.delete_all(from s in UserSession, where: s.user_id == ^user.id)
        Repo.delete_all(from t in UserEmailToken, where: t.user_id == ^user.id)
        Repo.delete_all(from u in User, where: u.id == ^user.id)
      end)

    refute Repo.get(User, user.id)
  end
end
