defmodule Barkpark.Repo.Migrations.TrackPaperVisibilityEpochs do
  use Ecto.Migration

  @moduledoc """
  Keep a generation across schema deletion, fallback and changes to named
  object types. A schema edit costs one counter update, never a paper scan.
  A paper snapshots both the shared and workspace generations when its
  integer revision begins. Older rows have no evidence until their next
  revision. Cache refreshes and other same-revision writes cannot renew it.
  """

  def up do
    create table(:paper_visibility_epochs, primary_key: false) do
      add :dataset, :text, primary_key: true
      # The empty string names the shared schema layer. Tenant keys are UUIDs.
      add :scope, :text, primary_key: true
      add :generation, :bigint, null: false
    end

    execute("""
    CREATE FUNCTION bump_paper_visibility_epoch(s schema_definitions) RETURNS void
    LANGUAGE sql AS $$
      INSERT INTO paper_visibility_epochs AS e (dataset, scope, generation)
      SELECT s.dataset, coalesce(s.workspace_id::text, ''), 1
      WHERE s.name = 'paper' OR s.kind = 'object'
         OR EXISTS (SELECT 1 FROM schema_definitions other
                    WHERE other.name = s.name AND other.dataset = s.dataset
                      AND other.kind = 'object' AND other.workspace_id IS NULL)
      ON CONFLICT (dataset, scope) DO UPDATE SET generation = e.generation + 1
    $$
    """)

    execute("""
    CREATE FUNCTION track_paper_visibility_change() RETURNS trigger
    LANGUAGE plpgsql AS $$
    BEGIN
      IF TG_OP = 'UPDATE' THEN
        IF (OLD.name, OLD.kind, OLD.workspace_id, OLD.project_id, OLD.dataset_id,
            OLD.dataset, OLD.fields, OLD.visibility, OLD.owner_scoped)
           IS NOT DISTINCT FROM
           (NEW.name, NEW.kind, NEW.workspace_id, NEW.project_id, NEW.dataset_id,
            NEW.dataset, NEW.fields, NEW.visibility, NEW.owner_scoped) THEN
          RETURN NULL;
        END IF;
        -- A move or change of kind can uncover a different schema at the old key.
        IF (OLD.name, OLD.kind, OLD.workspace_id, OLD.dataset) IS DISTINCT FROM
           (NEW.name, NEW.kind, NEW.workspace_id, NEW.dataset) THEN
          PERFORM bump_paper_visibility_epoch(OLD);
        END IF;
      END IF;
      IF TG_OP = 'DELETE' THEN
        PERFORM bump_paper_visibility_epoch(OLD);
      ELSE
        PERFORM bump_paper_visibility_epoch(NEW);
      END IF;
      RETURN NULL;
    END
    $$
    """)

    execute("""
    CREATE TRIGGER schema_definitions_paper_visibility
    AFTER INSERT OR UPDATE OR DELETE ON schema_definitions
    FOR EACH ROW EXECUTE FUNCTION track_paper_visibility_change()
    """)

    execute("""
    CREATE FUNCTION paper_visibility_epoch(ds text, ws uuid) RETURNS jsonb
    LANGUAGE sql STABLE AS $$
      SELECT jsonb_build_array(
        (SELECT generation FROM paper_visibility_epochs WHERE dataset = ds AND scope = ''),
        (SELECT generation FROM paper_visibility_epochs WHERE dataset = ds AND scope = ws::text))
    $$
    """)

    alter table(:documents) do
      add :paper_visibility_epoch, :map
    end

    execute("""
    CREATE FUNCTION stamp_paper_visibility_epoch() RETURNS trigger
    LANGUAGE plpgsql AS $$
    BEGIN
      IF TG_OP = 'INSERT' OR OLD.type <> 'paper'
         OR coalesce(OLD.content->>'rev', '0') IS DISTINCT FROM coalesce(NEW.content->>'rev', '0') THEN
        NEW.paper_visibility_epoch := paper_visibility_epoch(NEW.dataset, NEW.workspace_id);
      ELSIF (OLD.workspace_id, OLD.project_id, OLD.dataset, OLD.dataset_id, OLD.owner_id)
            IS DISTINCT FROM
            (NEW.workspace_id, NEW.project_id, NEW.dataset, NEW.dataset_id, NEW.owner_id) THEN
        -- Changing the scope or the owner can expose different fields.
        NEW.paper_visibility_epoch := NULL;
      ELSE
        NEW.paper_visibility_epoch := OLD.paper_visibility_epoch;
      END IF;
      RETURN NEW;
    END
    $$
    """)

    execute("""
    CREATE TRIGGER documents_paper_visibility
    BEFORE INSERT OR UPDATE ON documents FOR EACH ROW WHEN (NEW.type = 'paper')
    EXECUTE FUNCTION stamp_paper_visibility_epoch()
    """)
  end

  def down do
    execute("DROP TRIGGER documents_paper_visibility ON documents")
    execute("DROP FUNCTION stamp_paper_visibility_epoch()")
    alter table(:documents), do: remove(:paper_visibility_epoch)
    execute("DROP FUNCTION paper_visibility_epoch(text, uuid)")
    execute("DROP TRIGGER schema_definitions_paper_visibility ON schema_definitions")
    execute("DROP FUNCTION track_paper_visibility_change()")
    execute("DROP FUNCTION bump_paper_visibility_epoch(schema_definitions)")
    drop table(:paper_visibility_epochs)
  end
end
