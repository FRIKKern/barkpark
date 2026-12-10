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

  alias Barkpark.Auth
  alias Barkpark.Auth.InstanceHealthToken
  alias Barkpark.Sites.DeployRunner

  @site_deploy "/v1/instance/site-deploy"
  @request_stats "/v1/instance/request-stats"

  setup :reset_rate_limiter!

  setup do
    prior_runner = Application.get_env(:barkpark, DeployRunner)
    run_state = Path.join(System.tmp_dir!(), "bp-ih-runs-#{System.unique_integer([:positive])}")
    File.mkdir_p!(run_state)

    Application.put_env(
      :barkpark,
      DeployRunner,
      Keyword.merge(prior_runner || [], run_state_dir: run_state)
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

    test "a write to the admitted path is not admitted", %{conn: conn} = ctx do
      refute status(conn, :post, @site_deploy, ctx.health) in 200..299
      assert status(conn, :post, "/v1/admin/site-deploy", ctx.health) == 401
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
