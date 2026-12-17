defmodule Barkpark.Repo.Migrations.ClearBackfilledPaperEventsDatasetId do
  use Ecto.Migration

  @moduledoc """
  task-36581225afea4b2a (#26225). Clears every `paper_events.dataset_id`
  present before this release.

  Until now nothing wrote that column on insert: every value in it came from
  the 2026-05 backfill (20260527132000), which stamped `production` on every
  row unchecked, and its corrective pass (20260527143000), which only fixed
  the project. From this release on, writers stamp the paper's real dataset
  and a dataset-bound token trusts the stamp (`Bulldocs.EventDataset`). A
  backfilled `production` on an event of a `staging` paper would hand that
  event to a `production` token.

  Clearing puts those rows back on the paper lookup they were read through
  before. Rows written after this migration keep their stamp.

  `down/0` is a no-op: the cleared values were never checked, and putting them
  back would only make the bound-token drain trust them again.
  """

  def up, do: do_up(repo())
  def down, do: :ok

  @doc false
  def apply_up(repo \\ Barkpark.Repo), do: do_up(repo)

  defp do_up(repo) do
    repo.query!("UPDATE paper_events SET dataset_id = NULL WHERE dataset_id IS NOT NULL", [])
    :ok
  end
end
