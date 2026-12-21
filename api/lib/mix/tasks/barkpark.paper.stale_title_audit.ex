defmodule Mix.Tasks.Barkpark.Paper.StaleTitleAudit do
  @moduledoc """
  Read-only census of Paper titles that may hold once-hidden text. Prints
  counts and row ids only. Nothing is written: it starts only the repo, not
  the application tree (whose schema bootstrap can write), and the scan runs
  in a `READ ONLY` transaction that is rolled back. See
  `Barkpark.Content.Papers.StaleTitleAudit` and
  `docs/ops/paper-stale-title-repair.md`.

      mix barkpark.paper.stale_title_audit

  Release form:

      bin/barkpark eval 'IO.inspect(Barkpark.Content.Papers.StaleTitleAudit.report(), limit: :infinity)'
  """
  @shortdoc "Count Papers whose stored title may hold once-hidden text (read-only)"

  use Mix.Task

  alias Barkpark.Content.Papers.StaleTitleAudit

  @impl Mix.Task
  def run(args) do
    if args != [], do: Mix.raise("This task takes no arguments: #{inspect(args)}")

    # Config only. `StaleTitleAudit.report/0` starts the repo and nothing else.
    Mix.Task.run("app.config")
    result = StaleTitleAudit.report()

    for key <- ~w(unbound unbound_mismatched bound_mismatched candidates)a do
      Mix.shell().info("#{key}=#{Map.fetch!(result, key)}")
    end

    for id <- result.candidate_ids, do: Mix.shell().info("candidate #{id}")
    Mix.shell().info("Read-only census. Nothing was written.")
  end
end
