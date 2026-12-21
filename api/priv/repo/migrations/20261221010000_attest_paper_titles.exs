defmodule Barkpark.Repo.Migrations.AttestPaperTitles do
  use Ecto.Migration

  def up do
    alter table(:documents) do
      add :paper_title_attestation, :string, size: 64
    end

    # A maintenance write can change blocks without rotating rev. Discard
    # any carried proof in that case, even outside Document.changeset.
    execute """
    CREATE FUNCTION bp_clear_carried_paper_title() RETURNS trigger
    LANGUAGE plpgsql AS $$
    BEGIN
      NEW.paper_title_attestation := NULL;
      RETURN NEW;
    END
    $$
    """

    execute """
    CREATE TRIGGER clear_carried_paper_title
    BEFORE UPDATE OF content ON documents
    FOR EACH ROW WHEN (OLD.paper_title_attestation IS NOT NULL
      AND OLD.paper_title_attestation = NEW.paper_title_attestation)
    EXECUTE FUNCTION bp_clear_carried_paper_title()
    """

    # Follow BlockOps.inline_plain_text/1 in document order. A NULL in any
    # branch must stop the entire heading, including later siblings. Never
    # trim inside a mark. Limit recursion to PortableDoc.Validate.max_depth/0.
    execute """
    CREATE FUNCTION bp_paper_inline_text(nodes jsonb, depth integer) RETURNS text
    LANGUAGE plpgsql IMMUTABLE STRICT PARALLEL SAFE AS $$
    DECLARE
      formats CONSTANT text[] := ARRAY['strong', 'bold', 'em', 'italic', 'link', 'code',
        'underline', 'highlight', 'strike', 'strikethrough', 's', 'sub', 'sup', 'wikilink'];
      node jsonb;
      mark jsonb;
      part text;
      parts text[] := '{}';
    BEGIN
      IF depth NOT BETWEEN 0 AND 100 OR jsonb_typeof(nodes) <> 'array' THEN
        RETURN NULL;
      END IF;
      FOR node IN SELECT value FROM jsonb_array_elements(nodes)
      LOOP
        IF NOT coalesce(node->>'type' = 'text' OR node->>'type' = ANY(formats), false) THEN
          RETURN NULL;
        END IF;
        IF node ? 'marks' THEN
          IF jsonb_typeof(node->'marks') <> 'array' THEN RETURN NULL; END IF;
          FOR mark IN SELECT value FROM jsonb_array_elements(node->'marks')
          LOOP
            IF coalesce(mark->>'type', mark #>> '{}', '') <> ALL(formats) THEN
              RETURN NULL;
            END IF;
          END LOOP;
        END IF;
        IF jsonb_typeof(node->'value') = 'string' THEN
          part := node->>'value';
        ELSIF jsonb_typeof(node->'text') = 'string' THEN
          part := node->>'text';
        ELSIF jsonb_typeof(node->'children') = 'array' THEN
          part := public.bp_paper_inline_text(node->'children', depth + 1);
        ELSIF jsonb_typeof(node->'content') = 'array' THEN
          part := public.bp_paper_inline_text(node->'content', depth + 1);
        ELSE
          RETURN NULL;
        END IF;
        IF part IS NULL THEN RETURN NULL; END IF;
        parts := array_append(parts, part);
      END LOOP;
      RETURN array_to_string(parts, '');
    END
    $$
    """

    # BlockOps.paper_title/2 for pre-attestation rows. Only inline arrays
    # are trimmed (Unicode White_Space, as in String.trim/1). An unknown
    # node can supply text, so stop there and let Elixir decide the row.
    execute """
    CREATE FUNCTION bp_paper_legacy_title(body jsonb, slug text) RETURNS text
    LANGUAGE plpgsql IMMUTABLE PARALLEL SAFE AS $$
    DECLARE
      heading jsonb;
      label text;
      whitespace CONSTANT text := U&'\\0009\\000A\\000B\\000C\\000D\\0020\\0085\\00A0\\1680\\2000\\2001\\2002\\2003\\2004\\2005\\2006\\2007\\2008\\2009\\200A\\2028\\2029\\202F\\205F\\3000';
    BEGIN
      IF public.bp_document_has_portable_doc_bindings(body) THEN RETURN NULL; END IF;
      IF jsonb_typeof(body->'title') = 'string' AND body->>'title' <> '' THEN
        RETURN body->>'title';
      END IF;
      IF jsonb_typeof(body->'blocks') = 'array' THEN
        FOR heading IN SELECT value FROM jsonb_array_elements(body->'blocks') WITH ORDINALITY
                       WHERE value->>'type' = 'heading' ORDER BY ordinality
        LOOP
          IF jsonb_typeof(heading->'text') = 'string' AND heading->>'text' <> '' THEN
            RETURN heading->>'text';
          END IF;
          IF jsonb_typeof(heading->'content') = 'array' THEN
            label := public.bp_paper_inline_text(heading->'content', 0);
            IF label IS NULL THEN RETURN NULL; END IF;
            label := btrim(label, whitespace);
            IF label <> '' THEN RETURN label; END IF;
          END IF;
        END LOOP;
      END IF;
      RETURN regexp_replace(slug, '^drafts[.]', '');
    END
    $$
    """
  end

  def down do
    execute "DROP FUNCTION bp_paper_legacy_title(jsonb, text)"
    execute "DROP FUNCTION bp_paper_inline_text(jsonb, integer)"
    execute "DROP TRIGGER clear_carried_paper_title ON documents"
    execute "DROP FUNCTION bp_clear_carried_paper_title()"

    alter table(:documents) do
      remove :paper_title_attestation
    end
  end
end
