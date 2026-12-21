defmodule BarkparkWeb.AppPairingControllerTest do
  @moduledoc """
  The app's half of pairing (`POST /v1/auth/app-pairings`, `…/:id/collect`)
  and what the paired token can do: drive a registered host as its owner, with
  the token recorded on the lease it starts.

  A Cloud-minted app token for the same owner stays not self-minted and is
  still refused at the host.
  """
  use BarkparkWeb.ConnCase, async: false

  @moduletag :requires_plugins

  import Ecto.Query
  import Barkpark.AccountsFixtures, only: [register_user: 1]
  import Barkpark.TenancyFixtures

  alias Barkpark.Accounts
  alias Barkpark.Auth
  alias Barkpark.Auth.{AppPairing, AppPairings}
  alias Barkpark.ChatHosts
  alias Barkpark.ChatHosts.{ExecutionLease, RegisteredHost}
  alias Barkpark.Repo
  alias Barkpark.StudioChat.Runtime.Command
  alias Barkpark.StudioChat.Session
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.HostExecutionGate

  @password "correct-horse-battery"
  @secret "app-secret-" <> String.duplicate("q", 32)
  @fixture Path.expand("../../support/fixtures/chat_host_go_capabilities.json", __DIR__)
  @env_keys [:claude_chat, :public_demo_studio, :operator_emails, :operator_token_ids]

  setup do
    ensure_default_scope!()
    prev = Map.new(@env_keys, &{&1, Application.get_env(:barkpark, &1)})

    Application.put_env(:barkpark, :claude_chat, enabled: true, command: {"cat", []})
    Application.put_env(:barkpark, :public_demo_studio, false)
    Application.put_env(:barkpark, :operator_emails, [])
    Application.put_env(:barkpark, :operator_token_ids, [])

    on_exit(fn ->
      reap_recorders()

      for {key, val} <- prev do
        if is_nil(val),
          do: Application.delete_env(:barkpark, key),
          else: Application.put_env(:barkpark, key, val)
      end
    end)

    ws = create_workspace!()
    owner = register_user("pair-http-#{System.unique_integer([:positive])}@example.test")
    {:ok, _} = TenancyAuth.create_membership(ws.id, owner.id, "owner", "user")
    {host_id, host_row} = enroll_host!(ws)
    %{ws: ws, owner: owner, host: host_id, host_row: host_row}
  end

  # ── fixtures ───────────────────────────────────────────────────────────────

  defp enroll_host!(ws) do
    caps = @fixture |> File.read!() |> Jason.decode!()

    {:ok, issued} =
      ChatHosts.issue_enrollment(ws.id, %{
        name: "pair-host-#{System.unique_integer([:positive])}",
        approved_roots: [System.tmp_dir!()]
      })

    {:ok, %{credential: credential}} =
      ChatHosts.enroll(issued.enrollment_token, %{"protocol_version" => 1, "capabilities" => caps})

    {:ok, host} = ChatHosts.authenticate(credential)
    {:ok, _} = ChatHosts.heartbeat(host, %{"protocol_version" => 1, "capabilities" => caps})
    {issued.host.id, host}
  end

  defp reap_recorders do
    if pid = Process.whereis(Barkpark.StudioChat.RuntimeSupervisor) do
      for {_, child, _, _} <- DynamicSupervisor.which_children(pid), is_pid(child) do
        DynamicSupervisor.terminate_child(pid, child)
      end
    end
  catch
    :exit, _ -> :ok
  end

  defp json_conn(raw \\ nil) do
    conn = scoped_conn() |> put_req_header("content-type", "application/json")
    if raw, do: put_req_header(conn, "authorization", "Bearer #{raw}"), else: conn
  end

  defp start_pairing(body \\ %{device_name: "Pixel 9", secret: @secret}),
    do: json_conn() |> post("/v1/auth/app-pairings", Jason.encode!(body))

  defp collect(id, secret \\ @secret),
    do:
      json_conn() |> post("/v1/auth/app-pairings/#{id}/collect", Jason.encode!(%{secret: secret}))

  defp approve!(owner, ws, id) do
    {:ok, raw} = Accounts.create_user_session_token(owner)
    {_user, session} = Accounts.verify_user_session(raw)
    {:ok, _} = AppPairings.approve(id, owner, session, @password, ws.id)
  end

  defp pair!(owner, ws) do
    %{"pairing_id" => id} = start_pairing() |> json_response(201)
    approve!(owner, ws, id)
    collect(id) |> json_response(201)
  end

  defp host_body(host_id),
    do: %{provider: "claude", execution_target: "registered_host", execution_host_id: host_id}

  defp host_session(ws), do: %{execution_target: "registered_host", owner_workspace_id: ws.id}

  defp leases_for(sid),
    do: Repo.all(from(l in ExecutionLease, where: l.session_id == ^sid))

  # ── the app's calls ────────────────────────────────────────────────────────

  test "start answers a code, then collect is pending, then delivers the token once",
       %{ws: ws, owner: owner} do
    body = start_pairing() |> json_response(201)
    assert %{"pairing_id" => id, "code" => code, "expires_at" => _, "poll_interval" => 3} = body
    assert code =~ ~r/\A[A-Z2-9]{4}-[A-Z2-9]{4}\z/

    assert collect(id) |> json_response(202) == %{"status" => "pending"}

    approve!(owner, ws, id)

    conn = collect(id)
    delivered = json_response(conn, 201)
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert delivered["workspace_id"] == ws.id
    assert {:ok, token} = Auth.verify_token(delivered["token"])
    assert token.self_minted
    assert token.owner_user_id == owner.id

    assert %{"error" => %{"code" => "pairing_expired"}} = collect(id) |> json_response(410)
    refute Repo.get!(AppPairing, id) |> inspect() =~ delivered["token"]
  end

  test "a wrong secret and an unknown id are the same 404" do
    %{"pairing_id" => id} = start_pairing() |> json_response(201)

    assert %{"error" => %{"code" => "not_found"}} =
             collect(id, String.duplicate("w", 40)) |> json_response(404)

    assert %{"error" => %{"code" => "not_found"}} =
             collect(Ecto.UUID.generate()) |> json_response(404)

    assert %{"error" => %{"code" => "not_found"}} = collect("not-a-uuid") |> json_response(404)
  end

  test "an expired pairing is a 410 for the app", %{ws: ws, owner: owner} do
    %{"pairing_id" => id} = start_pairing() |> json_response(201)
    approve!(owner, ws, id)

    from(p in AppPairing, where: p.id == ^id)
    |> Repo.update_all(set: [expires_at: DateTime.add(DateTime.utc_now(), -1)])

    assert %{"error" => %{"code" => "pairing_expired"}} = collect(id) |> json_response(410)
  end

  test "a bad start is a 422 and writes no row" do
    before = Repo.aggregate(AppPairing, :count)

    assert json_response(start_pairing(%{device_name: "", secret: @secret}), 422)
    assert json_response(start_pairing(%{device_name: "Pixel", secret: "short"}), 422)
    assert json_response(start_pairing(%{}), 422)
    assert Repo.aggregate(AppPairing, :count) == before
  end

  test "starts are metered per IP: the sixth in a row is a 429" do
    for _ <- 1..5, do: assert(start_pairing().status == 201)

    conn = start_pairing()
    assert conn.status == 429
    assert get_resp_header(conn, "retry-after") == ["60"]
  end

  defp start_from(ip) do
    %{json_conn() | remote_ip: ip}
    |> post("/v1/auth/app-pairings", Jason.encode!(%{device_name: "Pixel", secret: @secret}))
  end

  test "starts are metered per IPv6 /64: fresh addresses in one /64 run out, another /64 still starts" do
    for host <- 1..5,
        do: assert(start_from({0x2001, 0xDB8, 1, 2, 0, 0, 0, host}).status == 201)

    # Another address in the same /64 shares its bucket.
    assert start_from({0x2001, 0xDB8, 1, 2, 0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF}).status == 429

    # The neighbouring /64 is untouched.
    conn = start_from({0x2001, 0xDB8, 1, 3, 0, 0, 0, 1})
    assert conn.status == 201
    %{"pairing_id" => id} = json_response(conn, 201)
    assert Repo.get!(AppPairing, id).started_network == "2001:db8:1::/48"
  end

  test "pairing secrets and codes are filtered from logged params" do
    filtered =
      Phoenix.Logger.filter_values(%{
        "secret" => @secret,
        "code" => "ABCD-EFGH",
        "password" => "pw",
        "device_name" => "Pixel"
      })

    assert filtered == %{
             "secret" => "[FILTERED]",
             "code" => "[FILTERED]",
             "password" => "[FILTERED]",
             "device_name" => "Pixel"
           }
  end

  # ── what the paired token can do ───────────────────────────────────────────

  test "the paired token drives the owner's host, and the lease records the token",
       %{ws: ws, owner: owner, host: host} do
    %{"token" => raw} = pair!(owner, ws)
    {:ok, token} = Auth.verify_token(raw)
    assert HostExecutionGate.authorize_turn(token, host_session(ws)) == :ok

    created =
      json_conn(raw)
      |> post("/v1/chat/sessions", Jason.encode!(host_body(host)))
      |> json_response(201)

    sid = created["id"]

    assert json_conn(raw)
           |> post("/v1/chat/sessions/#{sid}/messages", Jason.encode!(%{content: "hi"}))
           |> Map.fetch!(:status) == 202

    assert [%{command: %{operation: :send_turn}}] =
             RegisteredHost
             |> Repo.get!(host)
             |> ChatHosts.next_commands()
             |> Enum.filter(&(&1.command.session_id == sid))

    assert [lease] = leases_for(sid)
    assert lease.api_token_id == token.id
  end

  test "a lease no token started records no token", %{ws: ws, host_row: host} do
    session_id = Ecto.UUID.generate()

    {:ok, _} =
      %Session{}
      |> Session.create_changeset(%{
        id: session_id,
        owner_workspace_id: ws.id,
        provider: "claude",
        execution_target: "registered_host",
        execution_host_id: host.id
      })
      |> Repo.insert()

    command = %Command{
      operation: :start,
      provider: "claude",
      session_id: session_id,
      idempotency_key: "pair-#{System.unique_integer([:positive])}",
      payload: %{cwd: System.tmp_dir!(), content: "hello"}
    }

    {:ok, _} = ChatHosts.lease_and_enqueue(host, command, [])
    assert [%ExecutionLease{api_token_id: nil}] = leases_for(session_id)
  end

  test "a Cloud-minted app token for the same owner is still not self-minted",
       %{ws: ws, owner: owner, host: host} do
    {minter_raw, minter} = operator_token!()
    Application.put_env(:barkpark, :operator_token_ids, [minter.id])

    raw =
      json_conn(minter_raw)
      |> post("/v1/auth/app-tokens", Jason.encode!(%{email: owner.email, workspace: ws.slug}))
      |> json_response(201)
      |> Map.fetch!("token")

    {:ok, token} = Auth.verify_token(raw)
    assert token.owner_user_id == owner.id
    refute token.self_minted

    assert HostExecutionGate.authorize_turn(token, host_session(ws)) ==
             {:error, :host_admin_required}

    assert %{"error" => %{"code" => "host_admin_required"}} =
             json_conn(raw)
             |> post("/v1/chat/sessions", Jason.encode!(host_body(host)))
             |> json_response(403)
  end

  defp operator_token! do
    raw = "pair-op-" <> Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(
        raw,
        "cloud",
        "production",
        ["read", "write", "admin"],
        default_workspace_id!()
      )

    {raw, token}
  end
end
