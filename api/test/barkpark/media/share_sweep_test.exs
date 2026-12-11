defmodule Barkpark.Media.Storage.ShareSweepTest do
  @moduledoc """
  The sweep for share links older code left inconsistent (#36425, item 3).

  Before #36423 a stale draft save could write an older share link back onto
  a media folder's draft. Each test plants the row such a save left behind,
  shows what it does to `Share.resolve/3`, then sweeps it.
  """
  use Barkpark.DataCase, async: false

  import ExUnit.CaptureIO
  import Barkpark.TenancyFixtures

  alias Barkpark.BootModeSandbox
  alias Barkpark.Content
  alias Barkpark.Media.Storage.{Share, ShareSweep}
  alias Barkpark.{Release, Repo}
  alias Mix.Tasks.Barkpark.Media.ShareSweep, as: SweepTask

  @type_name "mediaCollection"

  setup do
    ws = create_workspace!()
    proj = create_project!(ws)
    dataset = "sweep-#{System.unique_integer([:positive])}"
    %{ds: dataset, ws: ws, scope: [workspace_id: ws.id, project_id: proj.id]}
  end

  test "a rotated token a stale save put back on the draft resolves until the sweep resets it",
       %{ds: ds, scope: scope} do
    folder!(ds, scope, "rotated")
    assert {:ok, %{token: old}} = Share.create("rotated", ds, scope)
    old_link = link("rotated", ds)
    draft!(ds, scope, "rotated")
    assert {:ok, %{token: new}} = Share.create("rotated", ds, scope)

    plant_draft_link!(ds, "rotated", old_link)

    # The old token is on the draft only, so it resolves and serves the draft.
    assert {:ok, %{doc_id: "drafts.rotated"}} = Share.resolve(old, ds)

    assert %{drifted: [row], duplicated: []} = ShareSweep.plan(dataset: ds)
    assert %{doc_id: "rotated", dataset: ^ds, kind: :token, live: true} = row
    refute inspect(ShareSweep.plan(dataset: ds)) =~ old

    assert {:ok, %{reset: 1, skipped: 0, errors: []}} = ShareSweep.reset_drifted(dataset: ds)

    assert {:error, :not_found} = Share.resolve(old, ds)
    assert {:ok, %{doc_id: "rotated"}} = Share.resolve(new, ds)
    assert link("drafts.rotated", ds) == link("rotated", ds)
    assert %{drifted: [], duplicated: []} = ShareSweep.plan(dataset: ds)
  end

  test "a revoked link re-enabled on the draft is reported as state drift and reset",
       %{ds: ds, scope: scope} do
    folder!(ds, scope, "revoked")
    draft!(ds, scope, "revoked")
    assert {:ok, %{token: token}} = Share.create("revoked", ds, scope)
    enabled = link("drafts.revoked", ds)
    assert {:ok, _} = Share.revoke("revoked", ds, scope)

    plant_draft_link!(ds, "revoked", enabled)

    # The published row wins, so the token answers "expired" today; a publish
    # of the draft would carry the enabled link back.
    assert {:error, :expired} = Share.resolve(token, ds)

    assert %{drifted: [%{doc_id: "revoked", kind: :state, live: false}]} =
             ShareSweep.plan(dataset: ds)

    assert {:ok, %{reset: 1}} = ShareSweep.reset_drifted(dataset: ds)
    assert %{"enabled" => false} = link("drafts.revoked", ds)
    assert %{drifted: []} = ShareSweep.plan(dataset: ds)
  end

  test "consistent folders, unshared folders and draft-only links are not reported",
       %{ds: ds, scope: scope} do
    folder!(ds, scope, "in-step")
    draft!(ds, scope, "in-step")
    assert {:ok, _} = Share.create("in-step", ds, scope)

    folder!(ds, scope, "unshared")
    draft!(ds, scope, "unshared")

    # A legacy link carried by the draft alone, its published twin never shared.
    folder!(ds, scope, "draft-only")
    draft!(ds, scope, "draft-only")
    assert {:ok, _} = Share.create("drafts.draft-only", ds, scope)

    assert ShareSweep.plan(dataset: ds) == %{drifted: [], duplicated: [], unpublished: []}
    assert {:ok, %{reset: 0, skipped: 0, errors: []}} = ShareSweep.reset_drifted(dataset: ds)
  end

  test "a token on folders in two workspaces is reported, without the token, and left alone",
       %{ds: ds, ws: ws_a, scope: scope_a} do
    ws_b = create_workspace!()
    scope_b = [workspace_id: ws_b.id, project_id: create_project!(ws_b).id]

    folder!(ds, scope_a, "folder")
    draft!(ds, scope_a, "folder")
    assert {:ok, %{token: token}} = Share.create("folder", ds, scope_a)
    folder!(ds, scope_b, "folder")
    plant_link!(ws_b.id, ds, link("folder", ds, ws_a.id))

    assert %{drifted: [], duplicated: [%{dataset: ^ds, folders: folders}]} =
             plan = ShareSweep.plan(dataset: ds)

    assert Enum.sort(Enum.map(folders, & &1.workspace_id)) == Enum.sort([ws_a.id, ws_b.id])
    assert Enum.all?(folders, &(&1.doc_id == "folder"))
    refute inspect(plan) =~ token

    assert {:ok, %{reset: 0}} = ShareSweep.reset_drifted(dataset: ds)
    assert link("folder", ds, ws_b.id)["token"] == token
  end

  test "mix barkpark.media.share_sweep reports by default and resets only with --apply",
       %{ds: ds, scope: scope} do
    folder!(ds, scope, "task")
    assert {:ok, %{token: old}} = Share.create("task", ds, scope)
    old_link = link("task", ds)
    draft!(ds, scope, "task")
    assert {:ok, _} = Share.create("task", ds, scope)
    plant_draft_link!(ds, "task", old_link)

    report = capture_io(fn -> run_task(["--dataset", ds]) end)
    assert report =~ "drifted      1"
    assert report =~ "task"
    assert report =~ "Report only"
    refute report =~ old
    assert {:ok, %{doc_id: "drafts.task"}} = Share.resolve(old, ds)

    applied = capture_io(fn -> run_task(["--dataset", ds, "--apply"]) end)
    assert applied =~ "reset        1"
    assert {:error, :not_found} = Share.resolve(old, ds)
  end

  test "Barkpark.Release.media_share_sweep runs the same sweep where mix is absent",
       %{ds: ds, scope: scope} do
    folder!(ds, scope, "release")
    assert {:ok, %{token: old}} = Share.create("release", ds, scope)
    old_link = link("release", ds)
    draft!(ds, scope, "release")
    assert {:ok, _} = Share.create("release", ds, scope)
    plant_draft_link!(ds, "release", old_link)

    report = capture_io(fn -> send(self(), release_sweep(dataset: ds)) end)
    assert_received %{plan: %{drifted: [%{doc_id: "release", live: true}]}, stats: nil}
    assert report =~ "Report only"
    refute report =~ old
    assert {:ok, %{doc_id: "drafts.release"}} = Share.resolve(old, ds)

    applied = capture_io(fn -> send(self(), release_sweep(dataset: ds, apply: true)) end)
    assert_received %{stats: %{reset: 1, skipped: 0, errors: []}}
    assert applied =~ "reset        1"
    refute applied =~ old
    assert {:error, :not_found} = Share.resolve(old, ds)
  end

  # The test repo is already running, so the one-shot boot is a no-op.
  defp release_sweep(opts), do: Release.media_share_sweep([boot: fn -> :ok end] ++ opts)

  defp run_task(argv) do
    prev = Mix.shell()
    Mix.shell(Mix.Shell.IO)

    try do
      BootModeSandbox.protecting(fn -> SweepTask.run(argv) end)
    after
      Mix.shell(prev)
    end
  end

  defp folder!(ds, scope, id) do
    attrs = %{"doc_id" => id, "title" => "Folder", "content" => %{"kind" => "folder"}}
    assert {:ok, _} = Content.create_document(@type_name, attrs, ds, scope)
    assert {:ok, _} = Content.publish_document(id, @type_name, ds, scope)
  end

  defp draft!(ds, scope, id) do
    attrs = %{"doc_id" => id, "title" => "Edited", "content" => %{"kind" => "folder"}}
    assert {:ok, _} = Content.upsert_document(@type_name, attrs, ds, scope)
  end

  defp link(doc_id, ds, ws_id \\ nil) do
    Repo.query!(
      "SELECT content->'shareLink' FROM documents WHERE dataset = $1 AND type = $2 " <>
        "AND doc_id = $3 AND ($4::text IS NULL OR workspace_id = $4::text::uuid)",
      [ds, @type_name, doc_id, ws_id]
    ).rows
    |> then(fn [[link]] -> link end)
  end

  # The row a stale save left before #36423: the draft's link written back.
  defp plant_draft_link!(ds, id, link) do
    %{num_rows: 1} =
      Repo.query!(
        "UPDATE documents SET content = content || jsonb_build_object('shareLink', $4::jsonb) " <>
          "WHERE dataset = $1 AND type = $2 AND doc_id = $3",
        [ds, @type_name, "drafts." <> id, link]
      )
  end

  # The copy a dataset import made before #36444: the link carried verbatim.
  defp plant_link!(ws_id, ds, link) do
    %{num_rows: 1} =
      Repo.query!(
        "UPDATE documents SET content = content || jsonb_build_object('shareLink', $3::jsonb) " <>
          "WHERE workspace_id = $1::text::uuid AND dataset = $2 AND type = $4",
        [ws_id, ds, link, @type_name]
      )
  end
end

defmodule Barkpark.Media.Storage.ShareSweepRaceTest do
  @moduledoc """
  The sweep racing a share rotation on the same folder.

  The rotation holds the folder's identity lock in an open transaction. The
  sweep has already listed the folder as drifted. It must wait on that lock,
  before any row, and decide again from what it reads once it holds it. A
  sweep that took the published link before the lock would write the
  replaced token back onto the draft.
  """
  use Barkpark.ConcurrencyCase, async: false

  alias Barkpark.Content
  alias Barkpark.Content.Broadcast
  alias Barkpark.Media.Storage.{Share, ShareSweep}

  @type_name "mediaCollection"
  @id "sweep-race"

  test "a sweep waiting on a rotation keeps the newest token and revives none", %{dataset: ds} do
    {workspace, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: workspace.id, project_id: project.id]
    folder = %{"doc_id" => @id, "title" => "Folder", "content" => %{"kind" => "folder"}}

    assert {:ok, _} = Content.create_document(@type_name, folder, ds, scope)
    assert {:ok, _} = Content.publish_document(@id, @type_name, ds, scope)
    assert {:ok, %{token: first}} = Share.create(@id, ds, scope)
    first_link = link(@id, ds)
    assert {:ok, _} = Content.upsert_document(@type_name, folder, ds, scope)
    assert {:ok, %{token: second}} = Share.create(@id, ds, scope)

    # The row a stale save left before #36423.
    %{num_rows: 1} =
      Repo.query!(
        "UPDATE documents SET content = content || jsonb_build_object('shareLink', $3::jsonb) " <>
          "WHERE dataset = $1 AND doc_id = $2",
        [ds, "drafts." <> @id, first_link]
      )

    parent = self()

    race =
      Task.async(fn ->
        run_concurrently(2, fn
          0 ->
            send(parent, {:rotator, self()})
            assert_receive {:sweeper, sweeper, backend}, 10_000

            Broadcast.with_deferred_queue(fn ->
              Repo.transaction(fn ->
                %{rows: [[mine]]} = Repo.query!("SELECT pg_backend_pid()")
                assert {:ok, %{token: third}} = Share.create(@id, ds, scope)
                send(sweeper, :sweep)
                send(parent, {:sweeper_waits_on, blocked_on(backend, mine)})
                third
              end)
            end)

          1 ->
            %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
            send(parent, {:sweeper, self(), backend})
            assert_receive :sweep, 10_000
            ShareSweep.reset_drifted(dataset: ds)
        end)
      end)

    assert_receive {:rotator, rotator}, 10_000
    assert_receive {:sweeper, sweeper, backend}, 10_000
    send(rotator, {:sweeper, sweeper, backend})

    runs = Task.await(race, 30_000)
    assert_genuinely_concurrent!(runs)
    [%{result: {:ok, third}}, %{result: {:ok, stats}}] = runs

    # The sweep queued on the folder lock, before it held any row.
    assert_receive {:sweeper_waits_on, "advisory"}, 1_000
    assert %{reset: 0, skipped: 1, errors: []} = stats

    assert {:error, :not_found} = Share.resolve(first, ds)
    assert {:error, :not_found} = Share.resolve(second, ds)
    assert {:ok, %{doc_id: @id}} = Share.resolve(third, ds)
    assert link("drafts." <> @id, ds) == link(@id, ds)
  end

  defp link(doc_id, ds) do
    case Repo.query!(
           "SELECT content->'shareLink' FROM documents WHERE dataset = $1 AND doc_id = $2",
           [ds, doc_id]
         ).rows do
      [[link]] -> link
      [] -> nil
    end
  end

  # The lock type `backend` waits for once Postgres reports `blocker` blocking it.
  defp blocked_on(backend, blocker) do
    Enum.find_value(1..250, fn _ ->
      case Repo.query!(
             """
             SELECT l.locktype FROM pg_locks l
             WHERE l.pid = $1 AND NOT l.granted
               AND $2 = ANY(pg_blocking_pids($1))
             LIMIT 1
             """,
             [backend, blocker]
           ).rows do
        [[locktype]] ->
          locktype

        [] ->
          Process.sleep(20)
          nil
      end
    end)
  end
end
