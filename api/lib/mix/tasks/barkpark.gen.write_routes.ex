defmodule Mix.Tasks.Barkpark.Gen.WriteRoutes do
  use Mix.Task

  alias BarkparkWeb.WriteRoutesCensus

  @shortdoc "Generate or check the write route and effect manifest"
  @moduledoc """
  Run `mix barkpark.gen.write_routes` to regenerate `priv/security/write_routes.json`
  after reviewing the affected handlers in `BarkparkWeb.WriteRoutesCensus`.
  Pass `--check` to fail on drift without writing the file.
  """
  @requirements ["compile"]

  @impl Mix.Task
  def run(args) when args in [[], ["--check"]] do
    path = WriteRoutesCensus.path()
    manifest = WriteRoutesCensus.generate()
    json = WriteRoutesCensus.encode(manifest)

    if args == ["--check"] do
      check!(File.read(path), json)
    else
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, json)
    end

    Mix.shell().info(
      "write_routes.json covers #{length(manifest.routes)} HTTP routes, " <>
        "#{length(manifest.actions)} plugin actions and scheduled publishing"
    )
  end

  def run(_), do: Mix.raise("Usage: mix barkpark.gen.write_routes [--check]")

  @doc false
  def check!({:ok, json}, json), do: :ok

  def check!(_, _) do
    Mix.raise("Stale write_routes.json. Review the changes and run mix barkpark.gen.write_routes")
  end
end
