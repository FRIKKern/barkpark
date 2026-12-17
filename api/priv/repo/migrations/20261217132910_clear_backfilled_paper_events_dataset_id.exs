defmodule Barkpark.Repo.Migrations.ClearBackfilledPaperEventsDatasetId do
  use Ecto.Migration

  @moduledoc """
  task-36581225afea4b2a (#26225). Clears the `paper_events.dataset_id` values
  that no writer checked, and only those.

  Before this release `Event.changeset/2` did not cast `dataset_id`: no writer
  stamped it. Every value on a row inserted before then came from a migration:

    * the 2026-05 backfill (20260527132000) put the Default project's
      `production` on every row, whatever its paper;
    * its corrective pass (20260527143000) re-resolved rows outside the Default
      project from their paper's dataset string (pass 1, which picks one
      arbitrarily for a twin slug) or put the Default `production` back
      (pass 2, orphans).

  From this release on, writers stamp the paper's real dataset and a
  dataset-bound token trusts the stamp (`Bulldocs.EventDataset`).

  ## up/0 — clear a legacy stamp its paper does not confirm

  A row is cleared only when BOTH hold:

    1. LEGACY: `inserted_at` is before 2026-12-17 13:29:10 UTC, this
       migration's version. Rows written by this release's writers come later,
       so a rollback and re-run never touches them.
    2. UNCONFIRMED: the stamp is not exactly what the paper lookup gives. A
       stamp is confirmed when its dataset is in the row's own project, and the
       paper documents (published or draft) with the row's `paper_slug` in the
       row's workspace and project all sit in that one dataset. A
       backfilled `production` on a `staging` paper, a deleted paper, a twin
       slug, a goal-only row and a pass-2 orphan are all unconfirmed. A pass-1
       binding that matches its paper (a non-`production` one included) is
       kept.

  A cleared row falls back to the paper lookup it was read through before.

  The cleared `(id, dataset_id)` pairs are kept in
  `paper_events_dataset_clear_backup` first, so `down/0` can restore them. A
  re-run adds to that table and never drops it, so a value cleared by an
  earlier run is not lost. A re-run clears a backed-up row only when its
  current stamp is still unconfirmed, so a binding corrected since the first
  run is kept.

  ## down/0 — restore the cleared values

  Puts each backed-up value back on its row when the row is still unstamped,
  then drops the backup. Without the backup table it does nothing. A later
  `up/0` clears the restored values again (they are still legacy and
  unconfirmed) and leaves every newer stamp alone.
  """

  # Eligibility of a row `pe`: its current stamp is not what the paper lookup
  # gives. Checked when backing up and again when clearing, so a binding
  # corrected after an earlier `up` is never cleared.
  @unconfirmed """
  NOT EXISTS (
    SELECT 1
    FROM datasets s
    WHERE s.id = pe.dataset_id
      AND s.project_id = pe.project_id
      AND pe.paper_slug IS NOT NULL
      AND EXISTS (
        SELECT 1 FROM documents d
        WHERE d.type = 'paper'
          AND d.doc_id IN (pe.paper_slug, 'drafts.' || pe.paper_slug)
          AND d.workspace_id IS NOT DISTINCT FROM pe.workspace_id
          AND d.project_id = pe.project_id
          AND d.dataset = s.slug
      )
      AND NOT EXISTS (
        SELECT 1 FROM documents d
        WHERE d.type = 'paper'
          AND d.doc_id IN (pe.paper_slug, 'drafts.' || pe.paper_slug)
          AND d.workspace_id IS NOT DISTINCT FROM pe.workspace_id
          AND d.project_id = pe.project_id
          AND d.dataset IS DISTINCT FROM s.slug
      )
  )
  """

  def up, do: do_up(repo())
  def down, do: do_down(repo())

  @doc false
  def apply_up(repo \\ Barkpark.Repo), do: do_up(repo)
  @doc false
  def apply_down(repo \\ Barkpark.Repo), do: do_down(repo)

  defp do_up(repo) do
    repo.query!(
      """
      CREATE TABLE IF NOT EXISTS paper_events_dataset_clear_backup (
        id uuid PRIMARY KEY,
        dataset_id uuid NOT NULL
      )
      """,
      []
    )

    repo.query!(
      """
      INSERT INTO paper_events_dataset_clear_backup (id, dataset_id)
      SELECT pe.id, pe.dataset_id
      FROM paper_events pe
      WHERE pe.dataset_id IS NOT NULL
        AND pe.inserted_at < TIMESTAMP '2026-12-17 13:29:10'
        AND #{@unconfirmed}
      ON CONFLICT (id) DO NOTHING
      """,
      []
    )

    repo.query!(
      """
      UPDATE paper_events pe
      SET dataset_id = NULL
      FROM paper_events_dataset_clear_backup b
      WHERE b.id = pe.id
        AND pe.dataset_id IS NOT NULL
        AND pe.inserted_at < TIMESTAMP '2026-12-17 13:29:10'
        AND #{@unconfirmed}
      """,
      []
    )

    :ok
  end

  defp do_down(repo) do
    %{rows: [[exists]]} =
      repo.query!(
        "SELECT to_regclass('public.paper_events_dataset_clear_backup') IS NOT NULL",
        []
      )

    if exists do
      repo.query!(
        """
        UPDATE paper_events pe
        SET dataset_id = b.dataset_id
        FROM paper_events_dataset_clear_backup b
        WHERE b.id = pe.id
          AND pe.dataset_id IS NULL
        """,
        []
      )

      repo.query!("DROP TABLE paper_events_dataset_clear_backup", [])
    end

    :ok
  end
end
