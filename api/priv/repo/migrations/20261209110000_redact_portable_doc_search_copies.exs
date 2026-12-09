defmodule Barkpark.Repo.Migrations.RedactPortableDocSearchCopies do
  use Ecto.Migration

  def up do
    execute("""
    CREATE FUNCTION bp_has_portable_doc_bindings(blocks jsonb) RETURNS boolean
    LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
      SELECT coalesce(jsonb_path_exists(
        blocks,
        '$.** ? (@.type == "valueref" || (@.fieldName.type() == "string" && @.fieldName != ""))'
      ), false)
    $$
    """)

    execute("""
    CREATE FUNCTION bp_document_has_portable_doc_bindings(content jsonb) RETURNS boolean
    LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
      SELECT bp_has_portable_doc_bindings(content->'blocks')
          OR bp_has_portable_doc_bindings(content->'body'->'blocks')
          OR (coalesce(jsonb_typeof(content->'body') = 'array', false)
              AND bp_has_portable_doc_bindings(content->'body'))
    $$
    """)

    execute("""
    CREATE FUNCTION bp_strip_portable_doc_bindings(node jsonb) RETURNS jsonb
    LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $$
    BEGIN
      CASE jsonb_typeof(node)
        WHEN 'array' THEN
          RETURN coalesce((SELECT jsonb_agg(bp_strip_portable_doc_bindings(value) ORDER BY ord)
            FROM jsonb_array_elements(node) WITH ORDINALITY AS item(value, ord)), '[]'::jsonb);
        WHEN 'object' THEN
          IF node->>'type' = 'valueref' THEN
            RETURN node - ARRAY['fallback', 'children', 'content', 'text', 'value'];
          ELSIF jsonb_typeof(node->'fieldName') = 'string' AND node->>'fieldName' <> '' THEN
            node := node - 'value';
          END IF;
          RETURN coalesce((SELECT jsonb_object_agg(key, bp_strip_portable_doc_bindings(value))
            FROM jsonb_each(node)), '{}'::jsonb);
        ELSE
          RETURN node;
      END CASE;
    END
    $$
    """)

    execute("""
    ALTER FUNCTION bp_public_search_vector(text, text, uuid, text, jsonb)
      RENAME TO bp_public_search_vector_before_binding_redaction
    """)

    # Bound fields also have a canonical content key subject to the existing
    # schema policy. Pinned copies are omitted even while the target is public
    # so changes to another type do not require reindexing the referencing type.
    execute("""
    CREATE FUNCTION bp_public_search_vector(
      p_type text, p_dataset text, p_dataset_id uuid, p_title text, p_content jsonb
    ) RETURNS tsvector LANGUAGE plpgsql STABLE AS $$
    DECLARE
      clean jsonb := p_content;
      projected jsonb := CASE WHEN jsonb_typeof(p_content->'body') = 'array'
        THEN p_content->'body' ELSE p_content->'body'->'blocks' END;
      slots text[];
      vector tsvector;
    BEGIN
      IF bp_has_portable_doc_bindings(p_content->'blocks') THEN
        clean := jsonb_set(clean, '{blocks}', bp_strip_portable_doc_bindings(clean->'blocks'));
      END IF;

      IF bp_has_portable_doc_bindings(projected) THEN
        clean := CASE WHEN jsonb_typeof(p_content->'body') = 'array'
          THEN jsonb_set(clean, '{body}', bp_strip_portable_doc_bindings(projected))
          ELSE jsonb_set(clean #- '{body,html}', '{body,blocks}', bp_strip_portable_doc_bindings(projected))
        END;
      END IF;

      IF clean IS DISTINCT FROM p_content THEN
        clean := clean - 'body_html' #- '{preview,description}';
      END IF;

      vector := bp_public_search_vector_before_binding_redaction(
        p_type, p_dataset, p_dataset_id, p_title, clean
      );

      IF vector IS NULL AND clean IS DISTINCT FROM p_content THEN
        slots := bp_search_slots(p_type, p_dataset, p_dataset_id, NULL, p_title, clean);
        vector := bp_search_vector_of(p_title, slots[1], slots[2], clean);
      END IF;

      RETURN vector;
    END
    $$
    """)

    execute("""
    CREATE INDEX documents_portable_doc_bindings_type_idx ON documents(type)
    WHERE bp_document_has_portable_doc_bindings(content)
    """)

    refresh()
  end

  def down do
    execute("DROP INDEX documents_portable_doc_bindings_type_idx")
    execute("DROP FUNCTION bp_public_search_vector(text, text, uuid, text, jsonb)")

    execute("""
    ALTER FUNCTION bp_public_search_vector_before_binding_redaction(text, text, uuid, text, jsonb)
      RENAME TO bp_public_search_vector
    """)

    refresh()
    execute("DROP FUNCTION bp_strip_portable_doc_bindings(jsonb)")
    execute("DROP FUNCTION bp_document_has_portable_doc_bindings(jsonb)")
    execute("DROP FUNCTION bp_has_portable_doc_bindings(jsonb)")
  end

  defp refresh do
    execute("""
    UPDATE documents
    SET public_search_vector = bp_public_search_vector(type, dataset, dataset_id, title, content)
    WHERE bp_document_has_portable_doc_bindings(content)
    """)
  end
end
