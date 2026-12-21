defmodule Mix.Tasks.Barkpark.PluginBlobs.Sweep do
  @moduledoc """
  Remove plugin-owned blobs that no document or revision names (#36382),
  through each enabled plugin's `blob_sweeper/0` (today Barkifact's). With no
  such plugin enabled it sweeps nothing and says so.

      mix barkpark.plugin_blobs.sweep                     # dry run: report only
      mix barkpark.plugin_blobs.sweep --apply
      mix barkpark.plugin_blobs.sweep --apply --min-age-hours 48

  Blobs younger than `--min-age-hours` (default 24, at least 1) are kept: a
  publish writes its blobs before it commits.

  On a box (a release has no mix tasks), the same function:

      bin/barkpark eval 'Barkpark.Release.sweep_plugin_blobs()'
      bin/barkpark eval 'Barkpark.Release.sweep_plugin_blobs(apply: true)'
  """
  @shortdoc "Remove plugin blobs no row names (dry run by default)"

  use Mix.Task

  @switches [apply: :boolean, min_age_hours: :integer]

  @impl Mix.Task
  def run(args) do
    {opts, _argv, invalid} = OptionParser.parse(args, strict: @switches)
    if invalid != [], do: Mix.raise("Unknown arguments: #{inspect(invalid)}")

    # No Endpoint: a one-shot never binds the live slot's port.
    boot = fn ->
      Mix.Task.run("app.config")
      Barkpark.OneShot.boot!()
    end

    results = Barkpark.Release.sweep_plugin_blobs([boot: boot] ++ opts)

    failed = for {name, {:error, _}} <- results, do: name
    if failed != [], do: Mix.raise("plugin blob sweep failed: #{Enum.join(failed, ", ")}")
  end
end
