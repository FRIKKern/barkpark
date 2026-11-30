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
  `documents`. Real connections (`ConcurrencyCase`), so every write commits
  and is purged after.
  """
  use Barkpark.ConcurrencyCase, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Content, LabelFixtures}
  alias Barkpark.Content.{DedupWall, Document}
  alias Barkpark.Tenancy.WorkspaceBundle

  setup %{dataset: ds} do
    # Runs before ConcurrencyCase's own purge (on_exit is last-in, first-out).
    on_exit(fn ->
      purge_dataset!(ds)
      Repo.query!("DELETE FROM datasets WHERE slug = $1", [ds])
    end)

    :ok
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
