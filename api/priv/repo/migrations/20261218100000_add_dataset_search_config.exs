defmodule Barkpark.Repo.Migrations.AddDatasetSearchConfig do
  use Ecto.Migration

  @moduledoc """
  The full-text language of a dataset (gh-23003, task-a8508a0c3d5a7543).

  `search_vector` (20260614220000) stems title, author, category and body in
  English, and the Norwegian fold (`bp_fold`, 20261010073000) reaches only the
  title and author slots. A Norwegian site needs the `norwegian` stemmer and
  the fold on every weighted field: "bøkene" should find "bok".

  ## The setting

  `datasets.search_config`, `english` (the default) or `norwegian`. A CHECK
  constraint holds the allowlist, so the value is safe to cast to `regconfig`.
  Adding the column with a constant default changes the catalog only.

  ## The vector

  `documents.search_vector_lang` is NULL for every document of an `english`
  dataset, so the default costs nothing and `search_vector` stays as it was.
  For any other dataset a BEFORE trigger fills it with
  `bp_search_vector_lang(cfg, title, content)`: the same fields and weights as
  `search_vector`, each folded with `bp_fold` before it is stemmed in `cfg`.
  Folding first matters: Postgres stems "bøkene" to "bøk" and "bok" to "bok",
  while "bokene" stems to "bok". The query side folds the same way
  (`Barkpark.Search.TextConfig`).

  The public vector (20261003200000) of a document in such a dataset is built
  in the same language: `bp_public_search_vector` is wrapped once more, and
  marks the content with `_bp_search_config`, which `bp_search_vector_of(text,
  jsonb)` reads and drops. A marker a writer put in their own content is
  removed first, so only `datasets.search_config` decides.

  ## Online

  The new column is nullable with no default and no row is written here, so
  `documents` is not rewritten. The partial GIN index is built CONCURRENTLY
  over an empty set. Changing a dataset's setting later is
  `mix barkpark.search.text_config`, which reindexes in batches
  (`Barkpark.Search.TextConfigReindex`).
  """

  @disable_ddl_transaction true
  @disable_migration_lock true

  @index "documents_search_vector_lang_idx"

  def up do
    execute(
      "ALTER TABLE datasets ADD COLUMN IF NOT EXISTS search_config text NOT NULL DEFAULT 'english'"
    )

    execute("""
    DO $$
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'datasets_search_config_check') THEN
        ALTER TABLE datasets ADD CONSTRAINT datasets_search_config_check
          CHECK (search_config IN ('english', 'norwegian'));
      END IF;
    END
    $$
    """)

    execute("ALTER TABLE documents ADD COLUMN IF NOT EXISTS search_vector_lang tsvector")

    create_functions()
    install_public_wrapper()

    execute("DROP TRIGGER IF EXISTS documents_search_vector_lang ON documents")

    execute("""
    CREATE TRIGGER documents_search_vector_lang
    BEFORE INSERT OR UPDATE OF content, title, dataset_id ON documents
    FOR EACH ROW EXECUTE FUNCTION bp_documents_search_vector_lang_trg()
    """)

    flush()
    drop_invalid_index()

    execute("""
    CREATE INDEX CONCURRENTLY IF NOT EXISTS #{@index} ON documents
    USING GIN (search_vector_lang) WHERE search_vector_lang IS NOT NULL
    """)
  end

  def down do
    execute("DROP INDEX CONCURRENTLY IF EXISTS #{@index}")
    execute("DROP TRIGGER IF EXISTS documents_search_vector_lang ON documents")
    execute("DROP FUNCTION IF EXISTS bp_documents_search_vector_lang_trg()")

    execute("""
    DO $$
    BEGIN
      IF to_regprocedure('bp_public_search_vector_before_text_config(text,text,uuid,text,jsonb)') IS NOT NULL THEN
        DROP FUNCTION IF EXISTS bp_public_search_vector(text, text, uuid, text, jsonb);
        ALTER FUNCTION bp_public_search_vector_before_text_config(text, text, uuid, text, jsonb)
          RENAME TO bp_public_search_vector;
      END IF;
    END
    $$
    """)

    # The 20261003200000 expression.
    execute("""
    CREATE OR REPLACE FUNCTION bp_search_vector_of(title text, content jsonb) RETURNS tsvector
    LANGUAGE sql IMMUTABLE AS $$
      SELECT
        setweight(to_tsvector('english', coalesce(title, '')), 'A') ||
        setweight(to_tsvector('english', coalesce(content->>'author', '')), 'B') ||
        setweight(to_tsvector('english', coalesce(content->>'category', '')), 'B') ||
        setweight(to_tsvector('simple', coalesce(content->>'slug', '')), 'C') ||
        setweight(jsonb_to_tsvector('english', coalesce(content, '{}'::jsonb), '["string"]'), 'D')
    $$
    """)

    # Rebuild public_search_vector with the restored English function for any
    # dataset that had switched away from English before dropping search_config.
    execute("""
    UPDATE documents d
    SET public_search_vector = public.bp_public_search_vector(d.type, d.dataset, d.dataset_id, d.title, d.content)
    FROM datasets ds
    WHERE d.dataset_id = ds.id
      AND ds.search_config <> 'english'
      AND d.public_search_vector IS NOT NULL
    """)

    execute("DROP FUNCTION IF EXISTS bp_dataset_search_config(uuid)")
    execute("DROP FUNCTION IF EXISTS bp_search_vector_lang(regconfig, text, jsonb)")
    execute("DROP FUNCTION IF EXISTS bp_search_fold_strings(jsonb)")
    execute("ALTER TABLE documents DROP COLUMN IF EXISTS search_vector_lang")
    execute("ALTER TABLE datasets DROP CONSTRAINT IF EXISTS datasets_search_config_check")
    execute("ALTER TABLE datasets DROP COLUMN IF EXISTS search_config")
  end

  defp create_functions do
    # Every string of a content value, folded, as a JSON array. Folding the
    # strings, not the JSON text, leaves the keys alone, so two keys that fold
    # alike cannot collide and drop a value.
    execute("""
    CREATE OR REPLACE FUNCTION bp_search_fold_strings(content jsonb) RETURNS jsonb
    LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
      SELECT coalesce(jsonb_agg(public.bp_fold(v #>> '{}')), '[]'::jsonb)
      FROM jsonb_path_query(coalesce(content, '{}'::jsonb), 'strict $.**') AS v
      WHERE jsonb_typeof(v) = 'string'
    $$
    """)

    # The search_vector expression in `cfg`, every field folded first.
    execute("""
    CREATE OR REPLACE FUNCTION bp_search_vector_lang(cfg regconfig, title text, content jsonb)
    RETURNS tsvector LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
      SELECT
        setweight(to_tsvector(cfg, public.bp_fold(coalesce(title, ''))), 'A') ||
        setweight(to_tsvector(cfg, public.bp_fold(coalesce(content->>'author', ''))), 'B') ||
        setweight(to_tsvector(cfg, public.bp_fold(coalesce(content->>'category', ''))), 'B') ||
        setweight(to_tsvector('simple', coalesce(content->>'slug', '')), 'C') ||
        setweight(jsonb_to_tsvector(cfg, public.bp_search_fold_strings(content), '["string"]'), 'D')
    $$
    """)

    # The language of a dataset, NULL for `english` (and for no dataset).
    execute("""
    CREATE OR REPLACE FUNCTION bp_dataset_search_config(p_dataset_id uuid) RETURNS regconfig
    LANGUAGE sql STABLE PARALLEL SAFE AS $$
      SELECT ds.search_config::regconfig FROM public.datasets ds
      WHERE ds.id = p_dataset_id AND ds.search_config <> 'english'
    $$
    """)

    execute("""
    CREATE OR REPLACE FUNCTION bp_documents_search_vector_lang_trg() RETURNS trigger
    LANGUAGE plpgsql AS $$
    DECLARE
      cfg regconfig;
    BEGIN
      IF NEW.dataset_id IS NOT NULL THEN
        cfg := public.bp_dataset_search_config(NEW.dataset_id);
      END IF;

      NEW.search_vector_lang := CASE WHEN cfg IS NULL THEN NULL
        ELSE public.bp_search_vector_lang(cfg, NEW.title, NEW.content) END;
      RETURN NEW;
    END
    $$
    """)

    # The 20261003200000 expression, unless the content carries the marker
    # the public wrapper below sets.
    execute("""
    CREATE OR REPLACE FUNCTION bp_search_vector_of(title text, content jsonb) RETURNS tsvector
    LANGUAGE sql IMMUTABLE AS $$
      SELECT CASE
        WHEN jsonb_typeof(content) = 'object' AND content ? '_bp_search_config' THEN
          public.bp_search_vector_lang((content->>'_bp_search_config')::regconfig, title,
                                       content - '_bp_search_config')
        ELSE
          setweight(to_tsvector('english', coalesce(title, '')), 'A') ||
          setweight(to_tsvector('english', coalesce(content->>'author', '')), 'B') ||
          setweight(to_tsvector('english', coalesce(content->>'category', '')), 'B') ||
          setweight(to_tsvector('simple', coalesce(content->>'slug', '')), 'C') ||
          setweight(jsonb_to_tsvector('english', coalesce(content, '{}'::jsonb), '["string"]'), 'D')
      END
    $$
    """)
  end

  # Keeps its predecessor under a new name, in one statement, as 20261209110000 did.
  defp install_public_wrapper do
    execute("""
    DO $install$
    BEGIN
      IF to_regprocedure('bp_public_search_vector_before_text_config(text,text,uuid,text,jsonb)') IS NULL THEN
        ALTER FUNCTION bp_public_search_vector(text, text, uuid, text, jsonb)
          RENAME TO bp_public_search_vector_before_text_config;
      END IF;

    CREATE OR REPLACE FUNCTION bp_public_search_vector(
      p_type text, p_dataset text, p_dataset_id uuid, p_title text, p_content jsonb
    ) RETURNS tsvector LANGUAGE plpgsql STABLE AS $$
    DECLARE
      cfg regconfig;
      content jsonb := p_content;
    BEGIN
      IF jsonb_typeof(p_content) = 'object' AND p_content ? '_bp_search_config' THEN
        content := p_content - '_bp_search_config';
      END IF;

      IF p_dataset_id IS NOT NULL THEN
        cfg := public.bp_dataset_search_config(p_dataset_id);
      END IF;

      IF cfg IS NOT NULL AND jsonb_typeof(content) = 'object' THEN
        content := content || jsonb_build_object('_bp_search_config', cfg::text);
      END IF;

      RETURN public.bp_public_search_vector_before_text_config(
        p_type, p_dataset, p_dataset_id, p_title, content
      );
    END
    $$;
    END
    $install$
    """)
  end

  defp drop_invalid_index do
    %{rows: invalid} =
      repo().query!("""
      SELECT 1 FROM pg_index
      WHERE indexrelid = to_regclass('#{@index}') AND NOT indisvalid
      """)

    if invalid != [], do: execute("DROP INDEX CONCURRENTLY #{@index}")
  end
end
