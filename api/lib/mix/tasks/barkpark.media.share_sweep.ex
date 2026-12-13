defmodule Mix.Tasks.Barkpark.Media.ShareSweep do
  @moduledoc """
  Report, and optionally reset, media folder share links that older code left
  inconsistent (#36425, item 3). See `Barkpark.Media.Storage.ShareSweep`.

  A bare run only reads:

      mix barkpark.media.share_sweep                       # every dataset
      mix barkpark.media.share_sweep --dataset production
      mix barkpark.media.share_sweep --apply               # reset and turn off

  `--apply` copies the published link onto each drifted draft and turns off
  the link of each unpublished folder that still serves its draft. Folders
  whose token is on more than one folder are reported only; their owner
  rotates the link. The report names folders, never tokens.

  A release has no mix; run the same sweep there with
  `bin/barkpark eval 'Barkpark.Release.media_share_sweep()'` (add `apply: true`).
  """
  @shortdoc "Report (default) or fix media folder share links older code left"

  use Mix.Task

  alias Barkpark.Media.Storage.ShareSweep

  @switches [apply: :boolean, dataset: :string]

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")
    Barkpark.OneShot.boot!()

    {opts, _argv, invalid} = OptionParser.parse(args, strict: @switches)
    if invalid != [], do: Mix.raise("Unknown arguments: #{inspect(invalid)}")

    case ShareSweep.run(opts, fn line -> Mix.shell().info(line) end) do
      %{stats: %{errors: [_ | _] = errors}} ->
        Mix.shell().error(inspect(errors, pretty: true))
        exit({:shutdown, 1})

      _ ->
        :ok
    end
  end
end
