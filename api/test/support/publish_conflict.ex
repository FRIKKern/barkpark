defmodule Barkpark.PublishConflict do
  @moduledoc false

  alias Barkpark.Repo

  # Fail both insert attempts while the lookup for the winning row stays empty.
  # The trigger and setting are rolled back with the test's sandbox transaction.
  def inject!(id) do
    Repo.query!("SELECT set_config('barkpark.test_publish_conflict', $1, true)", [id])

    Repo.query!("""
    CREATE FUNCTION pg_temp.fail_publish_insert() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      IF NEW.doc_id = current_setting('barkpark.test_publish_conflict', true) THEN
        RAISE unique_violation USING CONSTRAINT = 'documents_doc_id_type_dataset_id_index';
      END IF;
      RETURN NEW;
    END;
    $$
    """)

    Repo.query!("""
    CREATE TRIGGER fail_publish_insert BEFORE INSERT ON documents
    FOR EACH ROW EXECUTE FUNCTION pg_temp.fail_publish_insert();
    """)
  end
end
