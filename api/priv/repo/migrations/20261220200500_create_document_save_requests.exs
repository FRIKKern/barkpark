defmodule Barkpark.Repo.Migrations.CreateDocumentSaveRequests do
  use Ecto.Migration

  def change do
    # One slot per open canvas. A draft, a revision and even the whole
    # document can disappear before the author checks a lost reply.
    create table(:document_save_requests) do
      add :document, :text, null: false
      add :lock_key, :integer, null: false
      add :destination, :text, null: false
      add :member, :boolean, null: false
      add :caller_id, :uuid, null: false
      add :next_id, :uuid, null: false
      add :blocked, :boolean, null: false, default: false
      add :decided_id, :uuid
      add :digest, :text
      add :rev, :text
      add :no_op, :boolean
      add :opened_at, :utc_datetime_usec, null: false
      add :expires_at, :utc_datetime_usec, null: false
    end

    create index(:document_save_requests, [:document, :expires_at])
    create index(:document_save_requests, [:expires_at])
    create unique_index(:document_save_requests, [:next_id])
    create unique_index(:document_save_requests, [:decided_id])

    create constraint(:document_save_requests, :save_receipt_size,
             check: """
             octet_length(document) <= 96 AND octet_length(destination) <= 96
             AND octet_length(digest) <= 96 AND octet_length(rev) <= 256
             """
           )

    # Both columns draw from ONE namespace. Only the row's previous next
    # may become decided. Check fresh IDs against both indexes, including
    # the row being rotated. Concurrent fresh collisions hit the unique index.
    execute(
      """
      CREATE FUNCTION barkpark_check_save_ids() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF (TG_OP = 'INSERT' AND NEW.decided_id IS NOT NULL)
           OR (TG_OP = 'UPDATE' AND NEW.decided_id IS DISTINCT FROM OLD.next_id)
           OR EXISTS (SELECT FROM document_save_requests
                      WHERE next_id = NEW.next_id OR decided_id = NEW.next_id) THEN
          RAISE EXCEPTION 'invalid save request rotation' USING ERRCODE = '23505';
        END IF;
        RETURN NEW;
      END;
      $$
      """,
      "DROP FUNCTION barkpark_check_save_ids()"
    )

    execute(
      """
      CREATE TRIGGER check_save_ids BEFORE INSERT OR UPDATE OF next_id, decided_id
      ON document_save_requests FOR EACH ROW EXECUTE FUNCTION barkpark_check_save_ids()
      """,
      "DROP TRIGGER check_save_ids ON document_save_requests"
    )
  end
end
