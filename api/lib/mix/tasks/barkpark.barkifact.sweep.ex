defmodule Mix.Tasks.Barkpark.Barkifact.Sweep do
  @moduledoc """
  Remove Barkifact blobs that no document or revision names (#36382).

      mix barkpark.barkifact.sweep                     # dry run: report only
      mix barkpark.barkifact.sweep --apply
      mix barkpark.barkifact.sweep --apply --min-age-hours 48

  Blobs younger than `--min-age-hours` (default 24, at least 1) are kept: a
  publish writes its blobs before it commits.

  On a box (a release has no mix tasks), the same function:

      bin/barkpark eval 'Barkpark.Release.sweep_barkifact_blobs()'
      bin/barkpark eval 'Barkpark.Release.sweep_barkifact_blobs(apply: true)'
  """
  @shortdoc "Remove Barkifact blobs no row names (dry run by default)"

  use Mix.Task

  @switches [apply: :boolean, min_age_hours: :integer]

  @impl Mix.Task
  def run(args) do
    {opts, _argv, invalid} = OptionParser.parse(args, strict: @switches)
    if invalid != [], do: Mix.raise("Unknown arguments: #{inspect(invalid)}")

    # No Endpoint: a one-shot never binds the live slot's port.
    Mix.Task.run("app.config")
    Barkpark.OneShot.boot!()

    result = Barkpark.Plugins.Barkifact.Sweep.run(opts)
    Mix.shell().info(Barkpark.Plugins.Barkifact.Sweep.describe(result))
    if match?({:error, _}, result), do: Mix.raise("barkifact blob sweep failed")
  end
end
