defmodule Mix.Tasks.Barkpark.Media.ShareSweep do
  @moduledoc """
  Report, and optionally reset, media folder share links that older code left
  inconsistent (#36425, item 3). See `Barkpark.Media.Storage.ShareSweep`.

  A bare run only reads:

      mix barkpark.media.share_sweep                       # every dataset
      mix barkpark.media.share_sweep --dataset production
      mix barkpark.media.share_sweep --apply               # reset drifted drafts

  `--apply` copies the published link onto each drifted draft. Folders whose
  token is on more than one folder are reported only; their owner rotates the
  link. The report names folders, never tokens.
  """
  @shortdoc "Report (default) or reset drafts whose share link drifted"

  use Mix.Task

  alias Barkpark.Media.Storage.ShareSweep

  @switches [apply: :boolean, dataset: :string]

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")
    Barkpark.OneShot.boot!()

    {opts, _argv, invalid} = OptionParser.parse(args, strict: @switches)
    if invalid != [], do: Mix.raise("Unknown arguments: #{inspect(invalid)}")

    scope = Keyword.take(opts, [:dataset])
    plan = ShareSweep.plan(scope)
    live = Enum.count(plan.drifted, & &1.live)

    Mix.shell().info("""
    drifted      #{length(plan.drifted)}   (draft link differs from the published link; #{live} with a live old token)
    duplicated   #{length(plan.duplicated)}   (one token on more than one folder; resolve refuses it)
    """)

    Enum.each(plan.drifted, fn row ->
      Mix.shell().info(
        "  drifted    #{row.dataset} #{row.workspace_id || "-"} #{row.project_id || "-"} " <>
          "#{row.doc_id} #{row.kind}#{if row.live, do: " live", else: ""}"
      )
    end)

    Enum.each(plan.duplicated, fn %{dataset: ds, folders: folders} ->
      names = Enum.map_join(folders, ", ", &"#{&1.workspace_id || "-"}/#{&1.doc_id}")
      Mix.shell().info("  duplicated #{ds} #{names}")
    end)

    if Keyword.get(opts, :apply, false) do
      {:ok, stats} = ShareSweep.reset_drifted(scope)

      Mix.shell().info("""
      reset        #{stats.reset}
      skipped      #{stats.skipped}   (changed since the report)
      errors       #{length(stats.errors)}
      """)

      if stats.errors != [] do
        Mix.shell().error(inspect(stats.errors, pretty: true))
        exit({:shutdown, 1})
      end
    else
      Mix.shell().info("Report only: nothing was written. Re-run with --apply to reset.")
    end
  end
end
