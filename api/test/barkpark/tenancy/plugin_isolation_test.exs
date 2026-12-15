defmodule Barkpark.Tenancy.PluginIsolationTest do
  use Barkpark.DataCase, async: true

  alias Barkpark.Tenancy.DatasetDelete

  # The differential runs with plugins off in both databases. A disabled
  # plugin can still have data to clean up until its tables are removed.
  test "dataset deletion sweeps GitHub conflicts only while their table exists" do
    table = "github_sync_conflicts"
    assert table in DatasetDelete.swept_tables() == table_exists?(table)
  end

  test "the Bulldocs backup is classified as non-tenant only while it exists" do
    table = "paper_events_dataset_rescope_backup"
    assert table in DatasetDelete.dataset_id_tables().not_tenant == table_exists?(table)
  end

  defp table_exists?(table) do
    %{rows: [[exists?]]} = Repo.query!("SELECT to_regclass($1) IS NOT NULL", ["public." <> table])
    exists?
  end
end
