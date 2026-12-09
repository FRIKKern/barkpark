defmodule Barkpark.Repo.Migrations.RedactPortableDocSearchCopies do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true
  @batch_size 500
  @index "documents_portable_doc_bindings_type_id_idx"
  @statistics "documents_portable_doc_bindings_stats"
  # An earlier draft of this migration indexed (id) alone. A database that ran
  # it keeps that index, which depends on the predicate function below.
  @earlier_index "documents_portable_doc_bindings_id_idx"

  # Postgres 17 runs CREATE INDEX, VACUUM and ANALYZE with search_path set to
  # pg_catalog only, and the predicate below backs a partial index and extended
  # statistics. So every call one of these functions makes to a function of
  # ours names its schema (as in 20261014150000_add_documents_search_slots).

  def up do
    execute("DROP INDEX CONCURRENTLY IF EXISTS #{@earlier_index}")

    execute("""
    CREATE OR REPLACE FUNCTION bp_has_portable_doc_bindings(blocks jsonb) RETURNS boolean
    LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
      SELECT coalesce(jsonb_path_exists(
        blocks,
        '$.** ? (@.type == "valueref" || (@.fieldName.type() == "string" && @.fieldName != ""))'
      ), false)
    $$
    """)

    # PL/pgSQL so the planner keeps the call whole instead of inlining it into
    # separate path tests. The statistics below can then estimate it.
    execute("""
    CREATE OR REPLACE FUNCTION bp_document_has_portable_doc_bindings(content jsonb) RETURNS boolean
    LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $$
    BEGIN
      RETURN public.bp_has_portable_doc_bindings(content->'blocks')
          OR public.bp_has_portable_doc_bindings(content->'body'->'blocks')
          OR (coalesce(jsonb_typeof(content->'body') = 'array', false)
              AND public.bp_has_portable_doc_bindings(content->'body'));
    END
    $$
    """)

    execute("""
    CREATE OR REPLACE FUNCTION bp_strip_portable_doc_bindings(node jsonb) RETURNS jsonb
    LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $$
    BEGIN
      CASE jsonb_typeof(node)
        WHEN 'array' THEN
          RETURN coalesce((SELECT jsonb_agg(public.bp_strip_portable_doc_bindings(value) ORDER BY ord)
            FROM jsonb_array_elements(node) WITH ORDINALITY AS item(value, ord)), '[]'::jsonb);
        WHEN 'object' THEN
          IF node->>'type' = 'valueref' THEN
            -- A node keeps its pinned value at the top level, a mark in attrs.
            node := node - ARRAY['fallback', 'children', 'content', 'text', 'value'];
            IF jsonb_typeof(node->'attrs') = 'object' THEN
              node := jsonb_set(node, '{attrs}', (node->'attrs') - 'fallback');
            END IF;
            RETURN node;
          ELSIF jsonb_typeof(node->'fieldName') = 'string' AND node->>'fieldName' <> '' THEN
            node := node - 'value';
          ELSIF jsonb_typeof(node->'marks') = 'array' AND EXISTS (
            SELECT 1 FROM jsonb_array_elements(node->'marks') AS mark(value)
            WHERE mark.value->>'type' = 'valueref'
          ) THEN
            -- A text leaf with a valueref mark carries the pinned value as text.
            node := node - ARRAY['text', 'value'];
          END IF;
          RETURN coalesce((SELECT jsonb_object_agg(key, public.bp_strip_portable_doc_bindings(value))
            FROM jsonb_each(node)), '{}'::jsonb);
        ELSE
          RETURN node;
      END CASE;
    END
    $$
    """)

    # Bound fields also have a canonical content key subject to the existing
    # schema policy. Pinned copies are omitted even while the target is public
    # so changes to another type do not require reindexing the referencing type.
    # Install the wrapper and preserve its predecessor in one statement.
    execute("""
    DO $install$
    BEGIN
      IF to_regprocedure('bp_public_search_vector_before_binding_redaction(text,text,uuid,text,jsonb)') IS NULL THEN
        ALTER FUNCTION bp_public_search_vector(text, text, uuid, text, jsonb)
          RENAME TO bp_public_search_vector_before_binding_redaction;
      END IF;

    CREATE OR REPLACE FUNCTION bp_public_search_vector(
      p_type text, p_dataset text, p_dataset_id uuid, p_title text, p_content jsonb
    ) RETURNS tsvector LANGUAGE plpgsql STABLE AS $$
    DECLARE
      clean jsonb := p_content;
      projected jsonb := CASE WHEN jsonb_typeof(p_content->'body') = 'array'
        THEN p_content->'body' ELSE p_content->'body'->'blocks' END;
      slots text[];
      vector tsvector;
    BEGIN
      IF public.bp_has_portable_doc_bindings(p_content->'blocks') THEN
        clean := jsonb_set(clean, '{blocks}', public.bp_strip_portable_doc_bindings(clean->'blocks'));
      END IF;

      IF public.bp_has_portable_doc_bindings(projected) THEN
        clean := CASE WHEN jsonb_typeof(p_content->'body') = 'array'
          THEN jsonb_set(clean, '{body}', public.bp_strip_portable_doc_bindings(projected))
          ELSE jsonb_set(clean #- '{body,html}', '{body,blocks}', public.bp_strip_portable_doc_bindings(projected))
        END;
      END IF;

      IF clean IS DISTINCT FROM p_content THEN
        clean := clean - 'body_html' #- '{preview,description}';
      END IF;

      vector := public.bp_public_search_vector_before_binding_redaction(
        p_type, p_dataset, p_dataset_id, p_title, clean
      );

      IF vector IS NULL AND clean IS DISTINCT FROM p_content THEN
        slots := public.bp_search_slots(p_type, p_dataset, p_dataset_id, NULL, p_title, clean);
        vector := public.bp_search_vector_of(p_title, slots[1], slots[2], clean);
      END IF;

      RETURN vector;
    END
    $$;
    END
    $install$
    """)

    flush()
    drop_invalid_index()

    # Keyed by type so a non-admin single-type search can ask whether a type has
    # any bindings without testing every document of the type.
    execute("""
    CREATE INDEX CONCURRENTLY IF NOT EXISTS #{@index} ON documents(type, id)
    WHERE public.bp_document_has_portable_doc_bindings(content)
    """)

    # Without these the planner guesses that many documents of a type have
    # bindings and reads the whole table rather than the partial index.
    execute("""
    CREATE STATISTICS IF NOT EXISTS #{@statistics} (mcv)
    ON type, (public.bp_document_has_portable_doc_bindings(content)) FROM documents
    """)

    refresh()
    execute("ANALYZE documents")
  end

  def down do
    execute("""
    DO $$
    BEGIN
      IF to_regprocedure('bp_public_search_vector_before_binding_redaction(text,text,uuid,text,jsonb)') IS NOT NULL THEN
        DROP FUNCTION IF EXISTS bp_public_search_vector(text, text, uuid, text, jsonb);
        ALTER FUNCTION bp_public_search_vector_before_binding_redaction(text, text, uuid, text, jsonb)
          RENAME TO bp_public_search_vector;
      END IF;
    END
    $$
    """)

    refresh()

    execute("DROP INDEX CONCURRENTLY IF EXISTS #{@index}")
    execute("DROP INDEX CONCURRENTLY IF EXISTS #{@earlier_index}")
    execute("DROP STATISTICS IF EXISTS #{@statistics}")
    execute("DROP FUNCTION IF EXISTS bp_strip_portable_doc_bindings(jsonb)")
    execute("DROP FUNCTION IF EXISTS bp_document_has_portable_doc_bindings(jsonb)")
    execute("DROP FUNCTION IF EXISTS bp_has_portable_doc_bindings(jsonb)")
  end

  defp drop_invalid_index do
    %{rows: invalid} =
      repo().query!("""
      SELECT 1 FROM pg_index
      WHERE indexrelid = to_regclass('#{@index}') AND NOT indisvalid
      """)

    if invalid != [], do: execute("DROP INDEX CONCURRENTLY #{@index}")
  end

  defp refresh do
    flush()
    refresh_batch(nil)
  end

  # Pages in (type, id) order, the order of the partial index, so each batch
  # is a range scan of it. The UPDATE writes only the search vector, so the
  # predicate holds for the same rows throughout and no row is seen twice.
  defp refresh_batch(after_key) do
    {after_clause, params} =
      case after_key do
        nil -> {"", [@batch_size]}
        [type, id] -> {"AND (type, id) > ($2::text, $3::uuid)", [@batch_size, type, id]}
      end

    %{rows: rows} =
      repo().query!(
        """
        WITH batch AS MATERIALIZED (
          SELECT type, id FROM documents
          WHERE public.bp_document_has_portable_doc_bindings(content) #{after_clause}
          ORDER BY type, id LIMIT $1
        ),
        updated AS (
          UPDATE documents d
          SET public_search_vector =
            public.bp_public_search_vector(d.type, d.dataset, d.dataset_id, d.title, d.content)
          FROM batch
          WHERE d.id = batch.id AND public.bp_document_has_portable_doc_bindings(d.content)
        )
        SELECT type, id FROM batch ORDER BY type DESC, id DESC LIMIT 1
        """,
        params,
        prepare: :unnamed
      )

    case rows do
      [[type, id]] -> refresh_batch([type, id])
      [] -> :ok
    end
  end
end
