defmodule Barkpark.Repo.Migrations.AddDocumentsTaskSearchTrgmIndex do
  use Ecto.Migration

  @moduledoc """
  A trigram index for the Tasks list's text search (FRIKKern/barkpark#26359).

  ## The gap

  `Barkpark.Plugins.Tasks.Web.ListQuery` matches `q` as a substring of the
  title OR of the doc id with its `drafts.` prefix stripped:

      title ILIKE $1 OR regexp_replace(doc_id, '^drafts\\.', '') ILIKE $1

  The title arm already has trigram indexes (`documents_title_trgm_idx`,
  20260526181000, and `documents_title_trgm_gist_idx`, 20260910100000), but
  the doc id arm is a function of the column that no index matched. Postgres
  can only use indexes for an `OR` when every arm has one, so each search
  keystroke read every task row.

  ## The index

      USING gin ((regexp_replace(doc_id, '^drafts\\.', '')) gin_trgm_ops)
        WHERE type = 'task'

  With it, the planner can answer the `OR` with a `BitmapOr`: a title
  trigram index for one arm, this one for the other. The expression must stay
  exactly the one `ListQuery.filter_text/3` sends, or the planner stops
  matching it. The partial `WHERE type = 'task'` holds the index to the task
  corpus, which the list query always carries. `pg_trgm` is enabled by
  20260526181000.

  ## Concurrency and the statement timeout

  The same shape as 20260902001000: `CREATE INDEX CONCURRENTLY` on one checked
  out connection with `statement_timeout = 0`, after dropping an INVALID index
  of this name left by an earlier timed-out build. Additive and reversible.
  """

  @disable_ddl_transaction true
  @disable_migration_lock true

  @index_name "documents_task_search_trgm_idx"

  def up do
    repo().checkout(fn ->
      repo().query!("SET statement_timeout = 0", [], timeout: :infinity)

      drop_invalid_index()

      repo().query!(
        """
        CREATE INDEX CONCURRENTLY IF NOT EXISTS #{@index_name}
          ON documents USING gin ((regexp_replace(doc_id, '^drafts\\.', '')) gin_trgm_ops)
          WHERE type = 'task'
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
      repo().query!("DROP INDEX CONCURRENTLY IF EXISTS #{@index_name}", [], timeout: :infinity)
      repo().query!("RESET statement_timeout", [], timeout: :infinity)
    end)
  end

  defp drop_invalid_index do
    %{rows: rows} =
      repo().query!(
        """
        SELECT 1
          FROM pg_index i
          JOIN pg_class c ON c.oid = i.indexrelid
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE c.relname::text = $1
           AND n.nspname = current_schema()
           AND NOT i.indisvalid
        """,
        [@index_name],
        timeout: :infinity
      )

    if rows != [] do
      repo().query!("DROP INDEX CONCURRENTLY IF EXISTS #{@index_name}", [], timeout: :infinity)
    end
  end
end
