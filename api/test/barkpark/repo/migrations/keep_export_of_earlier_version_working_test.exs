defmodule Barkpark.Repo.Migrations.KeepExportOfEarlierVersionWorkingTest do
  @moduledoc """
  Migration 20261223132647 moves two tables that already hold rows, and goes
  back again, without losing any: rows from before it, rows written while it is
  undone, rows whose workspace is deleted in between, and a row that has no
  proposal.
  """
  use Barkpark.DataCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.Content.ReleaseProofUse
  alias Barkpark.Tenancy.WorkspaceBundle
  alias Barkpark.Tenancy.WorkspaceBundle.Archive

  @version 20_261_223_132_647
  @migration_file Path.expand(
                    "../../../../priv/repo/migrations/20261223132647_keep_export_of_earlier_version_working.exs",
                    __DIR__
                  )

  setup_all do
    Code.require_file(@migration_file)
    :ok
  end

  setup do
    a = create_workspace!()
    b = create_workspace!()
    {:ok, a: {a, create_project!(a)}, b: {b, create_project!(b)}}
  end

  test "rows survive down and up, also those written in between", %{a: a, b: b} do
    kept = reject!(a, "before", true)
    gone = reject!(b, "workspace deleted in between", true)
    prove!("proof-1", "dataset_slug")
    before = rejections()

    migrate!(:down)
    refute column?("proposal_rejections", "workspace_id")
    refute column?("release_proof_uses", "dataset_slug")
    assert rejections() == before
    assert proofs("dataset") == [["proof-1", "press", "receipt proof-1"]]

    # What the version before this migration writes, on the same database.
    between = reject!(a, "in between", false)
    prove!("proof-2", "dataset")
    {ws_b, _} = b
    Repo.query!("DELETE FROM workspaces WHERE id = $1", [Ecto.UUID.dump!(ws_b.id)])

    migrate!(:up)
    {ws_a, _} = a

    assert rejections() == Enum.sort([[kept, "before"], [between, "in between"]])
    refute gone in Enum.map(rejections(), &hd/1)
    assert owners() == %{kept => ws_a.id, between => ws_a.id}

    assert proofs("dataset_slug") == [
             ["proof-1", "press", "receipt proof-1"],
             ["proof-2", "press", "receipt proof-2"]
           ]

    assert %ReleaseProofUse{dataset: "press"} = Repo.get(ReleaseProofUse, "proof-2")
  end

  test "a rejection is exported with its own workspace only, and deleted with it", %{a: a, b: b} do
    mine = reject!(a, "mine", true)
    theirs = reject!(b, "theirs", true)
    prove!("proof-1", "dataset_slug")
    {ws_a, _} = a

    {:ok, bundle} = WorkspaceBundle.export(ws_a.id)
    {manifest, dumps} = Archive.unpack(bundle)
    assert dumps["proposal_rejections"] =~ mine
    refute dumps["proposal_rejections"] =~ theirs
    refute Enum.any?(manifest["tables"], &(&1["name"] == "release_proof_uses"))

    Repo.query!("DELETE FROM workspaces WHERE id = $1", [Ecto.UUID.dump!(ws_a.id)])
    assert rejections() == [[theirs, "theirs"]]
    assert [["proof-1", _, _]] = proofs("dataset_slug")
  end

  test "a row with no proposal does not stop the update, and is not lost", %{a: a} do
    migrate!(:down)
    reject!(a, "with a proposal", false)
    row = no_proposal!("no proposal")

    log = ExUnit.CaptureLog.capture_log(fn -> migrate!(:up) end)
    assert log =~ "1 with no proposal, kept"

    assert [row, "no proposal"] in rejections()
    assert owners()[row] == nil
    assert length(rejections()) == 2

    # From now on a rejection must name its workspace.
    assert_raise Postgrex.Error, ~r/proposal_rejections_workspace_required/, fn ->
      Repo.transaction(fn -> no_proposal!("new") end)
    end
  end

  test "a rejection is exported through its proposal", %{a: {ws, _} = a} do
    reject!(a, "with a proposal", true)
    no_proposal!("no proposal", ws)

    {:ok, bundle} = WorkspaceBundle.export(ws.id)
    {_manifest, dumps} = Archive.unpack(bundle)
    assert dumps["proposal_rejections"] =~ "with a proposal"
    refute dumps["proposal_rejections"] =~ "no proposal"
  end

  # The foreign key is put back `NOT VALID`, as an import does.
  defp no_proposal!(reason, ws \\ nil) do
    id = Ecto.UUID.generate()
    fk = "proposal_rejections_proposal_id_fkey"
    Repo.query!("ALTER TABLE proposal_rejections DROP CONSTRAINT #{fk}")
    {column, value} = if ws, do: {", workspace_id", ", $3"}, else: {"", ""}

    Repo.query!(
      "INSERT INTO proposal_rejections (proposal_id, rejected_by, rejected_at, reason#{column}) " <>
        "VALUES ($1, 'editor', now(), $2#{value})",
      [Ecto.UUID.dump!(id), reason] ++ if(ws, do: [Ecto.UUID.dump!(ws.id)], else: [])
    )

    Repo.query!(
      "ALTER TABLE proposal_rejections ADD CONSTRAINT #{fk} FOREIGN KEY (proposal_id) " <>
        "REFERENCES document_proposals (id) ON DELETE CASCADE NOT VALID"
    )

    id
  end

  defp migrate!(direction) do
    :ok =
      apply(Ecto.Migrator, direction, [
        Repo,
        @version,
        Barkpark.Repo.Migrations.KeepExportOfEarlierVersionWorking,
        [log: false, migration_lock: false]
      ])
  end

  defp reject!({ws, project}, reason, owned?) do
    id = Ecto.UUID.generate()

    Repo.query!(
      """
      INSERT INTO document_proposals
        (id, workspace_id, project_id, dataset, type, doc_id, actor, base_rev, rows, expires, inserted_at)
      VALUES ($1, $2, $3, 'press', 'post', 'd', '{}', 'r', '{}', now(), now())
      """,
      [Ecto.UUID.dump!(id), Ecto.UUID.dump!(ws.id), Ecto.UUID.dump!(project.id)]
    )

    {column, value} = if owned?, do: {", workspace_id", ", $3"}, else: {"", ""}

    Repo.query!(
      "INSERT INTO proposal_rejections (proposal_id, rejected_by, rejected_at, reason#{column}) " <>
        "VALUES ($1, 'editor', now(), $2#{value})",
      [Ecto.UUID.dump!(id), reason] ++ if(owned?, do: [Ecto.UUID.dump!(ws.id)], else: [])
    )

    id
  end

  defp prove!(id, column) do
    Repo.query!(
      "INSERT INTO release_proof_uses (proof_id, project_id, #{column}, release_id, receipt, inserted_at) " <>
        "VALUES ($1, 'p', 'press', 'r', 'receipt ' || $1, now())",
      [id]
    )
  end

  defp rejections do
    Repo.query!("SELECT proposal_id::text, reason FROM proposal_rejections").rows |> Enum.sort()
  end

  defp owners do
    Repo.query!("SELECT proposal_id::text, workspace_id::text FROM proposal_rejections").rows
    |> Map.new(&List.to_tuple/1)
  end

  defp proofs(column) do
    Repo.query!("SELECT proof_id, #{column}, receipt FROM release_proof_uses ORDER BY 1").rows
  end

  defp column?(table, column) do
    Repo.query!(
      "SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = $1 AND column_name = $2",
      [table, column]
    ).num_rows == 1
  end
end
