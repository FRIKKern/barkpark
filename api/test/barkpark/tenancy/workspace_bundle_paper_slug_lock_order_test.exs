defmodule Barkpark.Tenancy.WorkspaceBundlePaperSlugLockOrderTest do
  @moduledoc """
  task-86282a1c190bd937, review of #30097: a restore of the Default workspace
  takes the publish-scope lock (`PaperSlugCheck.restore!/2`). A publish takes
  that lock first and reads `documents` after it. The restore took it after
  its DDL pass, which holds `documents` in ACCESS EXCLUSIVE, so a publish
  that held the lock and then read `documents` deadlocked with it (40P01).
  The restore now takes the lock before the DDL pass, in the publish's order.

  The publisher here is a raw transaction in the publish's order: the scope
  lock, a wait until the restore is seen waiting for that lock, then a read of
  `documents`. Real connections (`ConcurrencyCase`), so every write commits.
  The test deletes every row it committed, by id, and fails if any is left.
  """
  use Barkpark.ConcurrencyCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Content, LabelFixtures}
  alias Barkpark.Content.{DedupWall, Document}
  alias Barkpark.Tenancy.WorkspaceBundle

  # Every committed table this test can write outside its dataset: the
  # Default scope `ensure_default_scope!/0` makes on an empty DB, and what the
  # merge lands with it (projects, datasets, schemas).
  @scope_tables ~w(workspaces projects datasets schema_definitions)

  setup %{dataset: ds} do
    before = committed_rows()

    # Runs before ConcurrencyCase's own purge (on_exit is last-in, first-out).
    on_exit(fn ->
      purge_dataset!(ds)

      # By exact id: each row this test created. A workspace's projects,
      # datasets and schemas go with it (ON DELETE CASCADE).
      for table <- ~w(workspaces schema_definitions datasets projects),
          id <- created_ids(before, table) do
        Repo.query!("DELETE FROM #{table} WHERE id = $1::text::uuid", [id])
      end

      # Put every seat back as it was. A merge of the Default's own bundle
      # used to clear its seat (task-bbb670b769b4d676); this still guards it.
      for [id, _slug, seat] <- before["workspaces"] do
        Repo.query!("UPDATE workspaces SET is_default = $2 WHERE id = $1::text::uuid", [id, seat])
      end

      Barkpark.Tenancy.DefaultScopeCache.invalidate()

      if committed_rows() != before do
        raise "the lock-order test left committed rows behind: " <>
                inspect(
                  Map.new(
                    @scope_tables,
                    &{&1, MapSet.difference(committed_rows()[&1], before[&1])}
                  )
                )
      end
    end)

    :ok
  end

  # Each scope table's committed rows as `[id | cols]`; a workspace carries its
  # slug and seat, so a flipped `is_default` counts as a leftover too.
  defp committed_rows do
    Map.new(@scope_tables, fn table ->
      cols = if table == "workspaces", do: ", slug, is_default", else: ""
      %{rows: rows} = Repo.query!("SELECT id::text#{cols} FROM #{table}", [])
      {table, MapSet.new(rows)}
    end)
  end

  # The ids of `table` this test created: in the DB now, not in `before`.
  defp created_ids(before, table) do
    ids = fn rows -> MapSet.new(rows, &hd/1) end
    committed_rows()[table] |> ids.() |> MapSet.difference(ids.(before[table])) |> Enum.to_list()
  end

  defp waiting_on_advisory? do
    Enum.any?(1..100, fn _ ->
      %{rows: [[n]]} =
        Repo.query!(
          "SELECT count(*) FROM pg_stat_activity WHERE wait_event_type = 'Lock' " <>
            "AND wait_event = 'advisory' AND datname = current_database()",
          []
        )

      n > 0 or (Process.sleep(50) && false)
    end)
  end

  defp outcome(fun) do
    fun.()
  rescue
    e -> {:raised, e.__struct__, Exception.message(e) |> String.slice(0, 200)}
  end

  test "a publish holding the scope lock and a Default restore both finish", %{dataset: ds} do
    {ws, p} = ensure_default_scope!()
    slug = "lock-order-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "paper", "title" => "Papers", "visibility" => "public", "fields" => []},
        ds,
        workspace_id: ws.id,
        project_id: p.id
      )

    LabelFixtures.register_tags!(ds)

    {:ok, _} =
      Content.upsert_paper(
        LabelFixtures.paper_attrs(%{
          "slug" => slug,
          "title" => "Lock order",
          "dataset" => ds,
          "workspace_id" => ws.id,
          "project_id" => p.id,
          "blocks" => [
            %{"id" => "h-1", "type" => "heading", "text" => "Lock order"},
            %{
              "id" => "b-1",
              "type" => "paragraph",
              "content" => [%{"type" => "text", "value" => "Body"}]
            }
          ]
        })
      )

    {:ok, bundle} = WorkspaceBundle.export(ws.id)
    parent = self()

    publish =
      Task.async(fn ->
        outcome(fn ->
          Repo.transaction(
            fn ->
              :ok = DedupWall.lock_publish_scope!("paper", ds, workspace_id: ws.id)
              send(parent, :held)
              receive do: (:go -> :ok)
              Repo.aggregate(from(d in Document, where: d.dataset == ^ds), :count)
            end,
            timeout: 30_000
          )
        end)
      end)

    assert_receive :held, 5_000

    restore =
      Task.async(fn -> outcome(fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end) end)

    # The control: the restore reached the lock the publisher holds.
    assert waiting_on_advisory?()
    send(publish.pid, :go)

    assert {:ok, n} = Task.await(publish, 30_000)
    assert n > 0
    assert {:ok, _} = Task.await(restore, 30_000)
  end
end
