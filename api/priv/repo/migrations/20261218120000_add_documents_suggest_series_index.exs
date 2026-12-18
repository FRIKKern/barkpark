defmodule Barkpark.Repo.Migrations.AddDocumentsSuggestSeriesIndex do
  @moduledoc """
  The series names the type-ahead suggests from, and their trigram index
  (task-80c016030f4a4657, #23007: `GET .../v1/data/suggest/:dataset`).

  Titles and contributor names already have folded, indexed search slots
  (migration 20261014150000). A series lives in content: the search's
  type-ahead path matches a whole content word but not the start of one, so
  `krim` never found the series `Krimserien`.

  `bp_suggest_series(content)` is the series text of one document: the
  string values of the content keys `series`, `Series`, `seriesTitle`,
  `SeriesTitle`, `seriesName` and `SeriesName` (a string, an object's
  `title`, `name` or `TitleText`, or an array of those), lower-cased, folded
  with `bp_fold/1`, joined by spaces, with one leading space so that
  `LIKE '% <word>%'` finds a word start anywhere. NULL when there is none.

  The index is a partial GIN trigram index on that expression over the rows
  that have one, so a document with no series costs no entry.
  `Barkpark.Search.PrefixSuggest.Series` must use the identical expression for
  the planner to read it. The function is IMMUTABLE and names the schema of
  every function it calls: CREATE INDEX, VACUUM and ANALYZE run it with
  search_path set to pg_catalog.

  An index build, no table rewrite and no trigger. Built `CONCURRENTLY`, so
  writes continue; an invalid index left by an interrupted build is dropped
  and rebuilt.
  """

  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  @index "documents_suggest_series_trgm_idx"

  def up do
    execute("""
    CREATE OR REPLACE FUNCTION bp_suggest_series_text(v jsonb) RETURNS text
    LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
      SELECT CASE jsonb_typeof(v)
        WHEN 'string' THEN nullif(btrim(v #>> '{}'), '')
        WHEN 'object' THEN nullif(btrim(coalesce(
          CASE WHEN jsonb_typeof(v -> 'title') = 'string' THEN v ->> 'title' END,
          CASE WHEN jsonb_typeof(v -> 'name') = 'string' THEN v ->> 'name' END,
          CASE WHEN jsonb_typeof(v -> 'TitleText') = 'string' THEN v ->> 'TitleText' END,
          '')), '')
        ELSE NULL
      END
    $$
    """)

    execute("""
    CREATE OR REPLACE FUNCTION bp_suggest_series(content jsonb) RETURNS text
    LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
      SELECT ' ' || public.bp_fold(lower(string_agg(t, ' ' ORDER BY o1, o2)))
      FROM (
        SELECT public.bp_suggest_series_text(e) AS t, k.o1, x.o2
        FROM unnest(ARRAY['series', 'Series', 'seriesTitle', 'SeriesTitle',
                          'seriesName', 'SeriesName']) WITH ORDINALITY AS k(key, o1)
        CROSS JOIN LATERAL jsonb_array_elements(
          CASE jsonb_typeof(content -> k.key)
            WHEN 'array' THEN content -> k.key
            WHEN 'string' THEN jsonb_build_array(content -> k.key)
            WHEN 'object' THEN jsonb_build_array(content -> k.key)
            ELSE '[]'::jsonb
          END
        ) WITH ORDINALITY AS x(e, o2)
        WHERE jsonb_typeof(content) = 'object'
      ) s
      WHERE t IS NOT NULL
    $$
    """)

    %{rows: invalid} =
      repo().query!(
        """
        SELECT 1 FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
        WHERE c.relname = $1 AND NOT i.indisvalid
        """,
        [@index]
      )

    if invalid != [] do
      execute("DROP INDEX CONCURRENTLY IF EXISTS #{@index}")
    end

    execute("""
    CREATE INDEX CONCURRENTLY IF NOT EXISTS #{@index} ON documents
    USING GIN (bp_suggest_series(content) gin_trgm_ops)
    WHERE bp_suggest_series(content) IS NOT NULL
    """)
  end

  def down do
    execute("DROP INDEX CONCURRENTLY IF EXISTS #{@index}")
    execute("DROP FUNCTION IF EXISTS bp_suggest_series(jsonb)")
    execute("DROP FUNCTION IF EXISTS bp_suggest_series_text(jsonb)")
  end
end
