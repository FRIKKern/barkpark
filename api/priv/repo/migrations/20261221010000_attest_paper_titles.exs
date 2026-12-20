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
            SELECT CASE WHEN count(part) = count(*)
                        THEN coalesce(string_agg(part, '' ORDER BY ordinality), '') END
              INTO label
              FROM (
                SELECT ordinality, CASE
                  WHEN jsonb_typeof(value->'value') = 'string' THEN value->>'value'
                  WHEN jsonb_typeof(value->'text') = 'string' THEN value->>'text'
                END AS part
                FROM jsonb_array_elements(heading->'content') WITH ORDINALITY
              ) AS nodes;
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
    execute "DROP TRIGGER clear_carried_paper_title ON documents"
    execute "DROP FUNCTION bp_clear_carried_paper_title()"

    alter table(:documents) do
      remove :paper_title_attestation
    end
  end
end
