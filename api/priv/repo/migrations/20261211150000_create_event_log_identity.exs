defmodule Barkpark.Repo.Migrations.CreateEventLogIdentity do
  use Ecto.Migration

  # #27410: the event log's own id, which a listen stream's welcome frame
  # carries. One row per database, made here so the usual read writes nothing;
  # `Barkpark.Content.EventLog.log_id/0` makes it again when it is missing.
  # `database_oid` is the oid of the database the row was made in: a dump
  # restored into another database reads a different oid there and gets a new
  # id, because its event ids can repeat ones a client has already seen.
  def change do
    create table(:event_log_identity, primary_key: false) do
      add :singleton, :boolean, primary_key: true, default: true
      add :log_id, :binary_id, null: false
      add :database_oid, :bigint, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:event_log_identity, :event_log_identity_singleton_check,
             check: "singleton"
           )

    execute(
      """
      INSERT INTO event_log_identity (singleton, log_id, database_oid, inserted_at, updated_at)
      SELECT true, gen_random_uuid(), oid::bigint, now(), now()
      FROM pg_database WHERE datname = current_database()
      """,
      "SELECT 1"
    )
  end
end
