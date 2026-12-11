defmodule BarkparkCloud.NotificationsPlatformAdminEnvTest do
  @moduledoc """
  GR60 step 1 — the FULL platform-operator chain, end to end:

      PLATFORM_ADMIN_USER_IDS (OS env)
        -> the real config/runtime.exs prod block, evaluated through
           `Config.Reader` exactly as a release boot does
        -> Application env `:platform_admin_user_ids`
        -> `PlatformAdmins.admin?/1` (membership by user id)
        -> `Auth.require_platform_operator/2` (the gate on every
           /v1/operator/* route) and `/v1/me`'s `platform_operator` boolean

  The legacy `PLATFORM_ADMIN_EMAILS` is driven through the same boot path to
  show it grants nothing and only produces a boot warning.

  Note what this test does NOT prove: that the variable reaches the CONTAINER.
  That is `cloud/docker-compose.yml`'s bare passthrough line (compose passes
  nothing it does not bare-list), which no Elixir test can observe; the last
  test here is a text tripwire on that line.

  `async: false` — it mutates real OS environment variables AND the
  process-global `:platform_admin_user_ids` / `:platform_admin_emails` keys.
  """
  use BarkparkCloud.DataCase, async: false

  import Plug.Test
  import Plug.Conn

  alias BarkparkCloud.{Accounts, Notifications, PlatformAdmins}
  alias BarkparkCloud.Web.Router

  @opts Router.init([])
  @password "correct-horse-battery"

  # Every env var this test touches: the prod hard-raise requirements, the two
  # that silence the partial-billing IO.warn, and the vars under test.
  @touched ~w(
    DATABASE_URL REGISTRY_ENCRYPTION_KEY STRIPE_SECRET_KEY OAUTH_STATE_SECRET
    STRIPE_WEBHOOK_SECRET STRIPE_PRICE_SUPPORTER PLATFORM_ADMIN_EMAILS
    PLATFORM_ADMIN_USER_IDS
  )

  @keys [:platform_admin_user_ids, :platform_admin_emails]

  setup do
    prior_env = Map.new(@touched, &{&1, System.get_env(&1)})
    prior_config = Map.new(@keys, &{&1, Application.get_env(:barkpark_cloud, &1, [])})

    on_exit(fn ->
      for {name, value} <- prior_env do
        if is_nil(value), do: System.delete_env(name), else: System.put_env(name, value)
      end

      for {key, value} <- prior_config, do: Application.put_env(:barkpark_cloud, key, value)
    end)

    System.put_env(%{
      "DATABASE_URL" => "ecto://user:pass@localhost/platform_admin_env_test",
      "REGISTRY_ENCRYPTION_KEY" => Base.encode64(:crypto.strong_rand_bytes(32)),
      "STRIPE_SECRET_KEY" => "sk_test_platform_admin_env_test",
      "OAUTH_STATE_SECRET" => "platform-admin-env-test-state-secret",
      "STRIPE_WEBHOOK_SECRET" => "whsec_platform_admin_env_test",
      "STRIPE_PRICE_SUPPORTER" => "price_platform_admin_env_test"
    })

    :ok
  end

  ## Chain drivers

  # Set (or clear) the env vars, then walk the release-boot path: evaluate the
  # REAL runtime.exs prod block and install ONLY the two platform-admin keys
  # into Application env — the other keys stay untouched so the sandboxed test
  # Repo keeps its own config. Returns the parsed id entries.
  defp boot_with_env(ids, emails \\ nil) do
    put_or_delete("PLATFORM_ADMIN_USER_IDS", ids)
    put_or_delete("PLATFORM_ADMIN_EMAILS", emails)

    config = Config.Reader.read!("config/runtime.exs", env: :prod, target: :host)

    for key <- @keys do
      Application.put_env(:barkpark_cloud, key, get_in(config, [:barkpark_cloud, key]))
    end

    get_in(config, [:barkpark_cloud, :platform_admin_user_ids])
  end

  defp put_or_delete(name, nil), do: System.delete_env(name)
  defp put_or_delete(name, value), do: System.put_env(name, value)

  ## Fixtures

  defp user_fixture do
    {:ok, user} =
      Accounts.register_user(%{
        email: "user-#{System.unique_integer([:positive])}@example.com",
        password: @password
      })

    user
  end

  defp session_token(user) do
    {:ok, token} = Accounts.create_user_session_token(user)
    token
  end

  # The cheapest operator-gated route; the gate itself is shared by all of them.
  defp operator_call(user) do
    conn(:get, "/v1/operator/fleet")
    |> put_req_header("authorization", "Bearer #{session_token(user)}")
    |> Router.call(@opts)
  end

  ## 1. Unset — the honest, fail-closed default

  test "unset PLATFORM_ADMIN_USER_IDS parses to [] and nobody is an admin" do
    user = user_fixture()

    assert boot_with_env(nil) == []
    assert PlatformAdmins.user_ids() == []
    refute PlatformAdmins.admin?(user)
    assert Notifications.platform_admin_emails() == []
  end

  ## 2. Parse: trimmed, blanks dropped; ids normalise to lowercase

  test "the id list is comma-split, trimmed and blank-dropped; ids match in any case" do
    user = user_fixture()

    assert boot_with_env("  #{String.upcase(user.id)} ,, ") == [String.upcase(user.id)]
    assert PlatformAdmins.user_ids() == [user.id]
    assert PlatformAdmins.admin?(user)
    assert Notifications.platform_admin_emails() == [user.email]
  end

  ## 3. An id with no user is dropped from recipients; siblings survive

  test "an id with no user is dropped from the recipients while a sibling survives" do
    user = user_fixture()
    ghost = Ecto.UUID.generate()

    assert boot_with_env("#{ghost},#{user.id}") == [ghost, user.id]
    assert Notifications.platform_admin_emails() == [user.email]
  end

  ## 4. Invalid-only stays armed with nobody

  test "an id list of only invalid entries admits nobody" do
    user = user_fixture()

    assert boot_with_env("not-a-uuid, 12345") == ["not-a-uuid", "12345"]
    assert PlatformAdmins.user_ids() == []
    assert operator_call(user).status == 403
  end

  ## 5. The gate, from the boot path

  test "require_platform_operator 403s on unset and on another id, 200s on the user's own id" do
    user = user_fixture()

    boot_with_env(nil)
    assert operator_call(user).status == 403, "unset env must fail closed for an authed user"

    boot_with_env(Ecto.UUID.generate())
    assert operator_call(user).status == 403, "an id list without this user is not this user"

    boot_with_env(user.id)
    assert operator_call(user).status == 200
  end

  test "PLATFORM_ADMIN_EMAILS alone grants nothing and warns at boot" do
    user = user_fixture()

    assert boot_with_env(nil, user.email) == []
    assert operator_call(user).status == 403

    assert PlatformAdmins.boot_warnings() == [
             "PLATFORM_ADMIN_EMAILS is no longer used for authorization; set PLATFORM_ADMIN_USER_IDS"
           ]

    log = ExUnit.CaptureLog.capture_log(fn -> PlatformAdmins.warn_at_boot() end)
    assert log =~ "[warning]"
    assert log =~ "PLATFORM_ADMIN_USER_IDS"
    refute log =~ user.email
  end

  ## 5b. No role axis: a TEAM OWNER is refused by the empty allowlist
  ##
  ##     The CONTROL is the allowlisted call at the end: the same owner, the same
  ##     route, one config key apart. Without it a 403 here could equally mean the
  ##     route is broken for everyone.

  test "a TEAM OWNER is 403'd by the empty allowlist, and the body names the platform scope" do
    assert boot_with_env(nil) == []

    owner = user_fixture()
    n = System.unique_integer([:positive])
    {:ok, team} = Accounts.create_team(%{name: "Team #{n}", slug: "team-#{n}"})
    {:ok, _} = Accounts.add_member(team, owner, "owner")
    assert %{role: "owner"} = Accounts.get_membership(team, owner)

    refused = operator_call(owner)
    assert refused.status == 403

    # dr-bl-w8-census-403-cannot-say-the-list-is-empty — this IS the unconfigured
    # arm (`boot_with_env(nil)` above), and it says so with the additive
    # `allowlist` key. The slug, `scope` and `required` match the other arm.
    assert refused.resp_body ==
             ~s({"error":"forbidden","scope":"platform","required":"platform_operator","allowlist":"unconfigured"})

    # CONTROL — the only thing that changes is the allowlist.
    boot_with_env(owner.id)
    allowed = operator_call(owner)
    assert allowed.status == 200
  end

  ## 6. The far end of the chain — and where it was CUT (dr-w19-s5)
  ##
  ##    §1-§5 prove the chain fails CLOSED — an unset variable is nobody, and the
  ##    operator gate 403s. dr-w18-s3 added the other consequence of that same
  ##    empty set: the daily fleet digest resolved the same population, found
  ##    nobody, and used to return a success nothing counted.
  ##
  ##    dr-w19-s5 severed that link rather than living with it. The digest is now
  ##    addressed per-team, to each team's own membership rows, so an unset
  ##    `PLATFORM_ADMIN_EMAILS` no longer silences it at all. Both halves are
  ##    pinned here, because the second is only trustworthy while the first is
  ##    still driven from the REAL runtime.exs boot path: the env is genuinely
  ##    empty, and the digest sends anyway.

  test "an unset variable no longer silences the digest — the audience is the team, not the env" do
    assert boot_with_env(nil) == []

    n = System.unique_integer([:positive])
    {:ok, team} = Accounts.create_team(%{name: "Team #{n}", slug: "team-#{n}"})
    user = user_fixture()
    {:ok, _} = Accounts.add_member(team, user, "owner")

    fleet = [
      %BarkparkCloud.Registry.Barkpark{
        id: Ecto.UUID.generate(),
        team_id: team.id,
        name: "prod",
        slug: "prod",
        update_state: "behind"
      }
    ]

    assert {:ok, %{sent: 1, recipients: [email]}} = Notifications.deliver_fleet_digest(fleet)
    assert email == user.email
  end

  test "a fleet with no reachable recipient is still a COUNTED loss, not a quiet success" do
    _registered = user_fixture()
    assert boot_with_env(nil) == []

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:ok, :no_admins} = Notifications.deliver_fleet_digest([])
      end)

    # The loss is greppable and it is a WARNING. The REASON moved with the
    # address: `no_platform_admins` was the old empty population, and a run that
    # still printed it after dr-w19-s5 would be naming a cause that no longer
    # exists.
    assert log =~ "fleet_digest phase=settled"
    assert log =~ "recipients=0 sent=0"
    assert log =~ "reason=no_team_recipients"
    assert log =~ "[warning]"
  end

  # The one link no Elixir test can OBSERVE is also the one that was broken, and
  # it shipped with nothing watching it. This is the narrowest honest tripwire:
  # a text assertion that the bare passthrough line is still in the
  # x-control-plane environment block. It cannot prove compose forwards the
  # value — but it reds the moment someone reorders or refactors that block and
  # drops the line, which is exactly how the console went dark the first time.
  #
  # Deliberately NOT a general "every runtime.exs env name must be bare-listed"
  # lint: 22 other names are absent today, and deciding which of those are real
  # omissions is its own piece of work (filed, not smuggled in here).
  test "docker-compose.yml still bare-lists the platform-admin variables for the control plane" do
    compose = File.read!(Path.join(__DIR__, "../../docker-compose.yml"))

    [_, control_plane_block | _] = String.split(compose, "x-control-plane:", parts: 2)
    # The anchor block ends where the next top-level key begins.
    block = control_plane_block |> String.split(~r/\n(?=\S)/, parts: 2) |> hd()

    for name <- ~w(PLATFORM_ADMIN_USER_IDS PLATFORM_ADMIN_EMAILS) do
      assert block =~ ~r/^\s*- #{name}\s*$/m,
             """
             cloud/docker-compose.yml's x-control-plane environment: list must carry a
             BARE `- #{name}` entry. Compose passes nothing it does not bare-list,
             so without it an operator can set the variable in
             /opt/barkpark/cloud/.env, see it set on the host, and the container
             never sees it.
             """
    end
  end
end
