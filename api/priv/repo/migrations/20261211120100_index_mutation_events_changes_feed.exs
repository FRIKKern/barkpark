defmodule Barkpark.Repo.Migrations.IndexMutationEventsChangesFeed do
  @moduledoc """
  The index behind `GET /v1/data/changes/:dataset` (barkpark#36447):

      WHERE dataset = $1 AND (COALESCE(xact_id, '0'), id) > ($2, $3) …
      ORDER BY COALESCE(xact_id, '0'), id LIMIT $4

  `(dataset, COALESCE(xact_id, '0'::xid8), id)` serves the equality, the row
  comparison and the order from one forward scan, so a page stops after
  `limit` rows. The expression must match `Content.EventLog.changes_page/4`
  character for character.

  Built `CONCURRENTLY` (no write lock on a 2.2 GB table), so it runs outside a
  transaction, on one checked-out connection that lifts the role's 60 s
  `statement_timeout` for the build. An invalid leftover from a cancelled
  build is dropped first, as in
  `20260902001100_add_mutation_events_task_feed_index.exs`.
  """
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  @index "mutation_events_changes_feed_idx"

  def up do
    repo().checkout(fn ->
      repo().query!("SET statement_timeout = 0", [], timeout: :infinity)
      drop_invalid_leftover!()

      repo().query!(
        """
        CREATE INDEX CONCURRENTLY IF NOT EXISTS mutation_events_changes_feed_idx
          ON mutation_events (dataset, (COALESCE(xact_id, '0'::xid8)), id)
        """,
        [],
        timeout: :infinity
      )

      repo().query!("RESET statement_timeout", [], timeout: :infinity)
    end)
  end

  def down do
    repo().checkout(fn ->
      repo().query!("SET statement_timeout = 0", [], timeout: :infinity)
      repo().query!("DROP INDEX CONCURRENTLY IF EXISTS #{@index}", [], timeout: :infinity)
      repo().query!("RESET statement_timeout", [], timeout: :infinity)
    end)
  end

  defp drop_invalid_leftover! do
    %{rows: rows} =
      repo().query!(
        """
        SELECT 1
          FROM pg_index i
          JOIN pg_class c ON c.oid = i.indexrelid
         WHERE c.relname = $1 AND NOT i.indisvalid
        """,
        [@index],
        timeout: :infinity
      )

    if rows != [] do
      repo().query!("DROP INDEX CONCURRENTLY IF EXISTS #{@index}", [], timeout: :infinity)
    end
  end
end
