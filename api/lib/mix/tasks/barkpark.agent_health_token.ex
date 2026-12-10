defmodule Mix.Tasks.Barkpark.AgentHealthToken do
  @moduledoc """
  Mint the on-box agent's health token and write it to its file:

      sudo /opt/barkpark/api/start.sh agent-health-token
      MIX_ENV=prod mix barkpark.agent_health_token [--file <path>]

  The token reads `GET /v1/instance/site-deploy` and
  `GET /v1/instance/request-stats` and nothing else. It goes to `--file`
  (default `/etc/barkpark/agent.health.token`, mode 0600), replacing the file;
  earlier health tokens are revoked once it is in place. Only the id and the
  path are printed. See `Barkpark.Auth.InstanceHealthToken`.
  """
  @shortdoc "Mint the agent's health-only token to a root-only file"

  use Mix.Task

  @impl Mix.Task
  def run(argv) do
    Mix.Task.run("app.config")
    Barkpark.OneShot.boot!()

    case Barkpark.Auth.InstanceHealthToken.cli(argv) do
      0 -> :ok
      status -> exit({:shutdown, status})
    end
  end
end
