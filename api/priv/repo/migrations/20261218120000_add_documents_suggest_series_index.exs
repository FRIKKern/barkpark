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
  first non-empty `name`, `title`, `displayName`, `PersonName` or
  `TitleText`, or an array of those), lower-cased, folded with `bp_fold/1`,
  each punctuation mark a space, joined by spaces, with one leading
  space so that `LIKE '% <word>%'` finds a word start anywhere: `Nord-Krim`
  is ` nord krim`, and `krim` finds it. NULL when there is none. The keys,
  the object names and their order are `PrefixSuggest.Series.series_keys/0`
  and `name_keys/0`, which the application reads the values with.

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

  # Punctuation and white space that become a space, so a word after `-`,
  # `.`, `(` or `«` starts a word too. `translate/3`, not a regexp: it runs on
  # every row the index hands back for a recheck.
  @punct "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~" <>
           "\t\n\r\u00a0\u00ab\u00bb\u2010\u2011\u2012\u2013\u2014\u2015" <>
           "\u2018\u2019\u201a\u201b\u201c\u201d\u201e\u201f\u2026"
  @punct_sql String.replace(@punct, "'", "''")
  @punct_spaces String.duplicate(" ", String.length(@punct))

  def up do
    execute("""
    CREATE OR REPLACE FUNCTION bp_suggest_series_text(v jsonb) RETURNS text
    LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
      SELECT CASE jsonb_typeof(v)
        WHEN 'string' THEN nullif(btrim(v #>> '{}'), '')
        WHEN 'object' THEN nullif(btrim(coalesce(
          CASE WHEN jsonb_typeof(v -> 'name') = 'string' THEN nullif(v ->> 'name', '') END,
          CASE WHEN jsonb_typeof(v -> 'title') = 'string' THEN nullif(v ->> 'title', '') END,
          CASE WHEN jsonb_typeof(v -> 'displayName') = 'string'
            THEN nullif(v ->> 'displayName', '') END,
          CASE WHEN jsonb_typeof(v -> 'PersonName') = 'string'
            THEN nullif(v ->> 'PersonName', '') END,
          CASE WHEN jsonb_typeof(v -> 'TitleText') = 'string'
            THEN nullif(v ->> 'TitleText', '') END,
          '')), '')
        ELSE NULL
      END
    $$
    """)

    execute("""
    CREATE OR REPLACE FUNCTION bp_suggest_series(content jsonb) RETURNS text
    LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
      SELECT nullif(' ' || btrim(translate(
        public.bp_fold(lower(string_agg(t, ' ' ORDER BY o1, o2))),
        '#{@punct_sql}', '#{@punct_spaces}')), ' ')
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
