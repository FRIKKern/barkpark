defmodule BarkparkWeb.Plugs.AdmitInstanceHealthTest do
  @moduledoc """
  gh-36474: the on-box agent's health token reaches the two routes the agent
  polls every beat, GET /v1/instance/site-deploy and GET
  /v1/instance/request-stats, and nothing else.

  Each admit is paired with a refusal of the same token elsewhere, and with
  the route still refusing a token it refused before, so a green run cannot
  mean "the gate is gone".
  """
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.RateLimiterSandbox

  import Ecto.Query, only: [from: 2]

  alias Barkpark.{AccountsFixtures, Auth, Repo, Tenancy}
  alias Barkpark.Auth.{ApiToken, InstanceHealthToken}
  alias Barkpark.SelfUpdate.Runner, as: SelfUpdateRunner
  alias Barkpark.Sites.DeployRunner
  alias BarkparkWeb.Plugs.AdmitInstanceHealth

  @site_deploy "/v1/instance/site-deploy"
  @request_stats "/v1/instance/request-stats"

  setup :reset_rate_limiter!

  setup do
    prior_runner = Application.get_env(:barkpark, DeployRunner)
    prior_self_update = Application.get_env(:barkpark, SelfUpdateRunner)
    run_state = Path.join(System.tmp_dir!(), "bp-ih-runs-#{System.unique_integer([:positive])}")
    File.mkdir_p!(run_state)

    # Both apply gates pinned OFF, so an admitted write answers 503 and runs
    # nothing (the write table's admin control reaches them).
    Application.put_env(
      :barkpark,
      DeployRunner,
      Keyword.merge(prior_runner || [], run_state_dir: run_state, enabled: false)
    )

    Application.put_env(
      :barkpark,
      SelfUpdateRunner,
      Keyword.merge(prior_self_update || [], enabled: false)
    )

    prior_allow =
      for k <- [:operator_emails, :operator_token_ids, :operator_fail_closed],
          do: {k, Application.get_env(:barkpark, k)}

    Application.put_env(:barkpark, :operator_emails, [])
    Application.put_env(:barkpark, :operator_token_ids, [])
    Application.put_env(:barkpark, :operator_fail_closed, false)

    dir = Path.join(System.tmp_dir!(), "ih-plug-#{System.unique_integer([:positive])}")
    file = Path.join(dir, "agent.health.token")
    {:ok, %{id: health_id}} = InstanceHealthToken.mint(file: file)
    health = file |> File.read!() |> String.trim()

    admin = "ih-plug-admin-#{System.unique_integer([:positive])}"
    {:ok, admin_row} = Auth.create_token(admin, "ih-admin", "production", ~w(read write admin))

    on_exit(fn ->
      if prior_runner,
        do: Application.put_env(:barkpark, DeployRunner, prior_runner),
        else: Application.delete_env(:barkpark, DeployRunner)

      if prior_self_update,
        do: Application.put_env(:barkpark, SelfUpdateRunner, prior_self_update),
        else: Application.delete_env(:barkpark, SelfUpdateRunner)

      for {k, v} <- prior_allow do
        if is_nil(v),
          do: Application.delete_env(:barkpark, k),
          else: Application.put_env(:barkpark, k, v)
      end

      File.rm_rf(run_state)
      File.rm_rf(dir)
    end)

    %{health: health, health_id: health_id, admin: admin, admin_id: admin_row.id}
  end

  defp workspace! do
    n = System.unique_integer([:positive])
    {:ok, ws} = Tenancy.create_workspace(%{slug: "ih-ws-#{n}", name: "ih #{n}"})
    ws
  end

  defp set!(id, field, value) do
    {1, _} = Repo.update_all(from(t in ApiToken, where: t.id == ^id), set: [{field, value}])
  end

  defp bearer(conn, raw) do
    conn
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("accept", "application/json")
  end

  defp status(conn, method, path, raw) do
    conn
    |> recycle()
    |> bearer(raw)
    |> dispatch(@endpoint, method, path, nil)
    |> Map.fetch!(:status)
  end

  describe "the two routes the agent polls" do
    test "site-deploy and request-stats answer 200 to the health token", %{conn: conn} = ctx do
      body = conn |> bearer(ctx.health) |> get(@site_deploy) |> json_response(200)
      assert is_boolean(body["configured"])

      assert status(conn, :get, @request_stats, ctx.health) == 200
    end

    test "site-deploy admits it with the operator allowlist armed, and still refuses an unlisted admin",
         %{conn: conn} = ctx do
      Application.put_env(:barkpark, :operator_token_ids, [Ecto.UUID.generate()])

      assert status(conn, :get, @site_deploy, ctx.health) == 200
      assert status(conn, :get, @site_deploy, ctx.admin) == 403

      Application.put_env(:barkpark, :operator_token_ids, [ctx.admin_id])
      assert status(conn, :get, @site_deploy, ctx.admin) == 200
    end

    test "a revoked health token is refused 401 on both", %{conn: conn} = ctx do
      {:ok, _} = Auth.revoke_token(ctx.health_id)

      assert status(conn, :get, @site_deploy, ctx.health) == 401
      assert status(conn, :get, @request_stats, ctx.health) == 401
    end

    test "a plain read token is still refused on site-deploy", %{conn: conn} do
      read = "ih-plug-read-#{System.unique_integer([:positive])}"
      {:ok, _} = Auth.create_token(read, "ih-read", "production", ["read"])

      assert status(conn, :get, @site_deploy, read) == 403
    end
  end

  describe "everywhere else the health token is no token at all" do
    test "the neighbouring instance and admin reads refuse it", %{conn: conn} = ctx do
      for path <- [
            "/v1/instance/metrics",
            "/v1/admin/site-deploy",
            "/v1/admin/self-update",
            "/v1/secrets",
            "/v1/plugins",
            "/v1/tokens/current"
          ] do
        assert status(conn, :get, path, ctx.health) == 401,
               "#{path} must refuse the health token like a missing one"

        refute status(conn, :get, path, ctx.admin) == 401,
               "#{path} control: the admin token must get past RequireToken"
      end
    end

    # Off its two GET routes the health token counts as no token at all: 401,
    # never 403, which would say a token exists. The lead's ruling (R2).
    @writes [
      {:post, "/v1/admin/site-deploy"},
      {:post, "/v1/admin/self-update"},
      {:post, "/v1/admin/rollback"},
      {:put, "/v1/secrets/ih_probe_secret"},
      {:delete, "/v1/secrets/ih_probe_secret"},
      {:put, "/v1/plugins/settings/ih_probe_plugin"},
      {:post, "/api/workspaces/ih-probe-import/import"},
      {:post, @site_deploy}
    ]

    # Routes with no handler for the method: there 404 for both tokens is the
    # router's answer, and the gate test below carries the proof.
    @unrouted [{:post, @site_deploy}]

    test "every write path refuses the health token 401; the listed admin gets past the gates",
         %{conn: conn} = ctx do
      Application.put_env(:barkpark, :operator_token_ids, [ctx.admin_id])

      for {method, path} = route <- @writes do
        health = status(conn, method, path, ctx.health)
        admin = status(conn, method, path, ctx.admin)
        label = "#{method |> to_string() |> String.upcase()} #{path}"

        if route in @unrouted do
          assert {health, admin} == {404, 404},
                 "#{label}: no such route, so 404 for both tokens; got health=#{health} admin=#{admin}"
        else
          assert health == 401,
                 "#{label}: the health token must be refused like a missing one (401), got #{health}"

          refute admin in [401, 403],
                 "#{label} control: the listed admin token must get past the token and admin gates, got #{admin}"
        end
      end
    end

    # The same writes through the gate list of GET /v1/instance/site-deploy,
    # :instance_health first: what each write would meet if the pipeline were
    # mounted on it. Reds if AdmitInstanceHealth admits any method but GET/HEAD.
    test "with :instance_health in front, every write still meets the token gate",
         ctx do
      Application.put_env(:barkpark, :operator_token_ids, [ctx.admin_id])

      # The router's own pipeline functions, run in order and stopped at the
      # first halt, as the router runs them for a matched route.
      gate = fn method, path, raw ->
        method
        |> to_string()
        |> String.upcase()
        |> then(&build_conn(&1, path))
        |> Plug.Conn.put_private(:phoenix_endpoint, @endpoint)
        |> Plug.Conn.put_private(:phoenix_router, BarkparkWeb.Router)
        |> bearer(raw)
        |> then(fn c ->
          Enum.reduce_while(
            [:api, :instance_health, :require_admin, :require_platform_operator],
            c,
            fn pipe, acc ->
              next = apply(BarkparkWeb.Router, pipe, [acc, []])
              if next.halted, do: {:halt, next}, else: {:cont, next}
            end
          )
        end)
      end

      for {method, path} <- @writes do
        refused = gate.(method, path, ctx.health)
        label = "#{method |> to_string() |> String.upcase()} #{path}"

        assert refused.halted and refused.status == 401,
               "#{label}: the health token must stop at RequireToken (401), got " <>
                 "halted=#{refused.halted} status=#{inspect(refused.status)}"

        refute AdmitInstanceHealth.admitted?(refused), "#{label}: a write is never admitted"

        admitted = gate.(method, path, ctx.admin)
        refute admitted.halted, "#{label} control: the listed admin passes the same gate list"
      end

      # Control for the gate itself: GET on the same list admits the health token.
      ok = gate.(:get, @site_deploy, ctx.health)
      refute ok.halted
      assert AdmitInstanceHealth.admitted?(ok)
    end
  end

  describe "verify pins the whole row (R2)" do
    # The review's forged row: an import can carry any column, kind included.
    test "a workspace-bound instance_health row with read permission gets 401 on both routes",
         %{conn: conn} = ctx do
      Application.put_env(:barkpark, :operator_token_ids, [ctx.admin_id])
      ws = workspace!()
      raw = "ih-forged-#{System.unique_integer([:positive])}"

      {:ok, _} =
        %ApiToken{}
        |> ApiToken.changeset(%{
          token_hash: ApiToken.hash_token(raw),
          label: "anything",
          kind: InstanceHealthToken.kind(),
          permissions: ["read"],
          workspace_id: ws.id
        })
        |> Repo.insert()

      assert status(conn, :get, @site_deploy, raw) == 401
      assert status(conn, :get, @request_stats, raw) == 401

      # Control: the genuine minted token, same allowlist, same routes.
      assert status(conn, :get, @site_deploy, ctx.health) == 200
      assert status(conn, :get, @request_stats, ctx.health) == 200
    end

    test "each pinned column flipped on its own gets 401 on both routes; restored, 200 again",
         %{conn: conn} = ctx do
      Application.put_env(:barkpark, :operator_token_ids, [ctx.admin_id])
      # seat_scope may only sit beside ["read", "write"] and an expiry; dropped
      # inside this test's transaction so the column can flip on its own.
      Repo.query!("ALTER TABLE api_tokens DROP CONSTRAINT api_tokens_seat_scope_check", [])

      ws = workspace!()

      user =
        AccountsFixtures.register_user(
          "ih-flip-#{System.unique_integer([:positive])}@example.com"
        )

      past = DateTime.utc_now() |> DateTime.add(-3600) |> DateTime.truncate(:second)
      now = DateTime.utc_now() |> DateTime.truncate(:second)
      row = Repo.get!(ApiToken, ctx.health_id)

      for {field, value} <- [
            permissions: ["read"],
            permissions: ["instance:health", "read"],
            label: "barkpark agent health (forged)",
            workspace_id: ws.id,
            owner_user_id: user.id,
            seat_scope: "workspace_admin",
            share_scope: "#{ws.slug}/default/production",
            revoked_at: now,
            expires_at: past
          ] do
        set!(ctx.health_id, field, value)

        for path <- [@site_deploy, @request_stats] do
          assert status(conn, :get, path, ctx.health) == 401,
                 "#{field} = #{inspect(value)}: #{path} must refuse the row"
        end

        set!(ctx.health_id, field, Map.fetch!(row, field))
        assert status(conn, :get, @site_deploy, ctx.health) == 200, "#{field} restored"
      end

      # kind flipped to "api" makes it an ordinary bearer with no admin bit:
      # RequireToken resolves it, RequireAdmin refuses it.
      set!(ctx.health_id, :kind, "api")
      assert status(conn, :get, @site_deploy, ctx.health) == 403
    end
  end

  describe "mount" do
    # `Router.__routes__/0` carries no `:pipe_through` in this Phoenix version;
    # `route_info/4` does, so every declared route is probed with a placeholder
    # segment and its pipelines are read back off the real matcher.
    defp pipelines(verb, path) do
      probe = path |> String.replace(~r{[:*][a-z_]+}, "ih-probe")

      case Phoenix.Router.route_info(BarkparkWeb.Router, verb, probe, "") do
        %{pipe_through: pipes} -> pipes
        _ -> []
      end
    end

    test "the :instance_health pipeline guards exactly the two agent routes" do
      mounted =
        for %{verb: verb, path: path} <- BarkparkWeb.Router.__routes__(),
            verb = verb |> to_string() |> String.upcase(),
            :instance_health in pipelines(verb, path),
            uniq: true,
            do: {verb, path}

      assert Enum.sort(mounted) == [{"GET", @request_stats}, {"GET", @site_deploy}]

      # And in the source: two pipe_through lists name it, no more.
      src = File.read!(Path.join(File.cwd!(), "lib/barkpark_web/router.ex"))
      assert length(Regex.scan(~r/pipe_through\(\[[^\]]*:instance_health/, src)) == 2
    end

    test "on both it runs before every token gate" do
      for path <- [@site_deploy, @request_stats] do
        pipes = pipelines("GET", path)
        at = Enum.find_index(pipes, &(&1 == :instance_health))
        gates = Enum.filter(pipes, &(&1 in [:require_token, :require_admin]))
        assert gates != [], inspect(pipes)

        assert Enum.all?(gates, &(Enum.find_index(pipes, fn p -> p == &1 end) > at)),
               inspect(pipes)
      end
    end
  end
end
