defmodule Barkpark.Content.EventLogIdentityTest do
  @moduledoc """
  #27410: `EventLog.log_id/0`, the id a listen stream's welcome frame carries
  as `eventLogId`. Same database → same id; a reset database (no row) or a
  restored copy (another cluster or database oid) → a new id, kept from then
  on.
  """
  use Barkpark.DataCase, async: false

  alias Barkpark.Content.EventLog
  alias Barkpark.Repo

  defp stored do
    %{rows: rows} = Repo.query!("SELECT log_id, database_oid FROM event_log_identity")
    rows
  end

  test "reads the same id every time" do
    id = EventLog.log_id()
    assert {:ok, ^id} = Ecto.UUID.cast(id)
    assert EventLog.log_id() == id
    assert EventLog.log_id() == id
  end

  test "the migration made the row, so a read writes nothing" do
    assert [[_id, _oid]] = stored()
    before = stored()
    _ = EventLog.log_id()
    assert stored() == before
  end

  test "a reset database (no row) gets a new id, and keeps it" do
    old = EventLog.log_id()
    Repo.query!("DELETE FROM event_log_identity")

    new = EventLog.log_id()
    refute new == old
    assert EventLog.log_id() == new
    assert [[_, _]] = stored()
  end

  test "a restored copy (another database oid) gets a new id, and keeps it" do
    old = EventLog.log_id()
    Repo.query!("UPDATE event_log_identity SET database_oid = database_oid + 1")

    new = EventLog.log_id()
    refute new == old
    assert EventLog.log_id() == new

    %{rows: [[oid]]} =
      Repo.query!("SELECT oid::bigint FROM pg_database WHERE datname = current_database()")

    assert [[_, ^oid]] = stored()
  end

  # The first database made in a fresh cluster has oid 16384 in every cluster,
  # so a dump restored onto a new server keeps the oid: the cluster's
  # system_identifier is what differs there.
  test "a copy restored into another cluster (same database oid) gets a new id, and keeps it" do
    old = EventLog.log_id()
    Repo.query!("UPDATE event_log_identity SET system_identifier = system_identifier - 1")

    new = EventLog.log_id()
    refute new == old
    assert EventLog.log_id() == new

    %{rows: [[sys]]} = Repo.query!("SELECT system_identifier FROM pg_control_system()")
    assert %{rows: [[^sys]]} = Repo.query!("SELECT system_identifier FROM event_log_identity")
  end
end
