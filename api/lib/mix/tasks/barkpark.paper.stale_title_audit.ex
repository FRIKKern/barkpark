defmodule Mix.Tasks.Barkpark.Paper.StaleTitleAudit do
  @moduledoc """
  Read-only census of Paper titles that may hold once-hidden text. Prints
  counts and row ids only. Nothing is written: the scan runs in a
  `READ ONLY` transaction that is rolled back. See
  `Barkpark.Content.Papers.StaleTitleAudit` and
  `docs/ops/paper-stale-title-repair.md`.

      mix barkpark.paper.stale_title_audit

  Release form:

      bin/barkpark eval 'Barkpark.OneShot.boot!(); IO.inspect(Barkpark.Content.Papers.StaleTitleAudit.run(), limit: :infinity)'
  """
  @shortdoc "Count Papers whose stored title may hold once-hidden text (read-only)"

  use Mix.Task

  alias Barkpark.Content.Papers.StaleTitleAudit

  @impl Mix.Task
  def run(args) do
    if args != [], do: Mix.raise("This task takes no arguments: #{inspect(args)}")

    Mix.Task.run("app.config")
    Barkpark.OneShot.boot!()

    result = StaleTitleAudit.run()

    for key <- ~w(unbound unbound_mismatched bound_mismatched candidates)a do
      Mix.shell().info("#{key}=#{Map.fetch!(result, key)}")
    end

    for id <- result.candidate_ids, do: Mix.shell().info("candidate #{id}")
    Mix.shell().info("Read-only census. Nothing was written.")
  end
end
