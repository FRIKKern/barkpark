defmodule Barkpark.Content.CreateExclusiveTest do
  @moduledoc """
  task-b6f9ff71d96c42aa — two creates of one new id, a moment apart, both answered 200:
  the second was applied as an update over the first (two CI shards both took one
  dataset lease, 2026-10-16). The mutate door's `create` checks the id is free and the
  writer then writes, so a create racing it can land in between, either before the
  writer's own lookup (it updated that row) or while its insert is in flight (the unique
  index refused it, a 422). Either way the loser is the 409 a create of an existing id
  gets, and the winner's document stands.

  The second order is forced, not timed, as in block_ops_if_rev_lock_test.exs: a holder
  takes the workspace's audit-chain lock, writer A inserts and parks on it uncommitted,
  writer B runs until Postgres reports it waiting, then the holder lets go.
  """
  use Barkpark.ConcurrencyCase, async: false

  alias Barkpark.{Audit, Content, Tenancy, TenancyFixtures}
  alias Barkpark.Content.Broadcast
  alias Barkpark.Tenancy.DefaultScopeCache
  alias BarkparkWeb.HistoryController

  @type_name "create_excl_post"

  setup %{dataset: dataset} do
    {ws, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Create excl",
          "fields" => [%{"name" => "title", "type" => "string"}]
        },
        dataset,
        scope
      )

    {:ok, %{ws_id: ws.id, scope: scope}}
  end

  # Runs `fun` on one held connection and reports that connection's backend pid
  # first, so the test can ask Postgres what the writer is waiting on.
  defp writer(fun) do
    parent = self()

    task =
      Task.async(fn ->
        Repo.checkout(fn ->
          %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()", [])
          send(parent, {:backend, self(), pid})
          fun.()
        end)
      end)

    receive do
      {:backend, tpid, pid} when tpid == task.pid -> {task, pid}
    after
      5_000 -> flunk("writer never reported its backend")
    end
  end

  defp hold_audit_chain!(ws_id) do
    parent = self()

    task =
      Task.async(fn ->
        Repo.transaction(fn ->
          :ok = Audit.lock_chain!(ws_id)
          send(parent, :chain_held)

          receive do
            :release -> Repo.rollback(:released)
          after
            30_000 -> Repo.rollback(:holder_timeout)
          end
        end)
      end)

    receive do
      :chain_held -> task
    after
      5_000 -> flunk("holder never took the audit-chain lock")
    end
  end

  defp wait_until_blocked!(_pid, 0), do: flunk("writer never blocked on a lock")

  defp wait_until_blocked!(pid, tries) do
    case Repo.query!("SELECT wait_event_type FROM pg_stat_activity WHERE pid = $1", [pid]) do
      %{rows: [["Lock"]]} ->
        :ok

      _ ->
        Process.sleep(20)
        wait_until_blocked!(pid, tries - 1)
    end
  end

  defp race!(ws_id, op_a, op_b) do
    holder = hold_audit_chain!(ws_id)
    {a, a_pid} = writer(op_a)
    wait_until_blocked!(a_pid, 250)
    {b, b_pid} = writer(op_b)
    assert a_pid != b_pid
    wait_until_blocked!(b_pid, 250)
    send(holder.pid, :release)
    assert {:error, :released} = Task.await(holder, 15_000)
    {Task.await(a, 15_000), Task.await(b, 15_000)}
  end

  # Stop one writer after its SELECT has completed and before it can use the result.
  defp park_after_document_read(doc_id, fun) do
    parent = self()
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        [:barkpark, :repo, :query],
        fn
          _, _, %{source: "documents", query: "SELECT " <> _, params: [^doc_id | _]}, _ ->
            if Process.delete(handler) do
              send(parent, {:document_read, self()})

              receive do
                :resume_write -> :ok
              after
                15_000 -> exit(:write_barrier_timeout)
              end
            end

          _, _, _, _ ->
            :ok
        end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    {task, backend} =
      writer(fn ->
        Process.put(handler, true)
        fun.()
      end)

    assert_receive {:document_read, pid}, 5_000
    assert pid == task.pid
    {task, backend}
  end

  defp await_result_or_advisory_lock!(_task, _backend, 0),
    do: flunk("writer neither finished nor waited on the destination lock")

  defp await_result_or_advisory_lock!(task, backend, tries) do
    case Task.yield(task, 20) do
      {:ok, result} ->
        {:finished, result}

      nil ->
        case Repo.query!("SELECT wait_event FROM pg_stat_activity WHERE pid = $1", [backend]) do
          %{rows: [["advisory"]]} -> :waiting
          _ -> await_result_or_advisory_lock!(task, backend, tries - 1)
        end
    end
  end

  defp create(id, title, dataset, scope),
    do: fn ->
      Content.apply_mutations(
        [%{"create" => %{"_id" => "drafts." <> id, "_type" => @type_name, "title" => title}}],
        dataset,
        scope
      )
    end

  test "an exclusive create of an id that exists by the time it writes is a conflict, and changes nothing",
       %{dataset: dataset, scope: scope} do
    id = "excl-#{System.unique_integer([:positive])}"

    {:ok, first} =
      Content.create_document(@type_name, %{"doc_id" => id, "title" => "first"}, dataset, scope)

    assert {:error, :conflict} =
             Content.create_document(
               @type_name,
               %{"doc_id" => id, "title" => "second"},
               dataset,
               scope ++ [exclusive: true]
             )

    {:ok, now} = Content.get_document(first.doc_id, @type_name, dataset, scope)
    assert now.rev == first.rev
    assert now.title == "first"
  end

  test "two mutate creates of one id racing: one lands, the other is a conflict, not an update",
       %{dataset: dataset, ws_id: ws_id, scope: scope} do
    id = "excl-race-#{System.unique_integer([:positive])}"

    {a_result, b_result} =
      race!(ws_id, create(id, "from A", dataset, scope), create(id, "from B", dataset, scope))

    assert {:ok, _} = a_result
    assert {:error, :conflict} = b_result
    {:ok, doc} = Content.get_document("drafts." <> id, @type_name, dataset, scope)
    assert doc.title == "from A"
  end

  test "two clones racing for one id leave the winner's draft intact",
       %{dataset: dataset, ws_id: ws_id, scope: scope} do
    id = "clone-race-#{System.unique_integer([:positive])}"
    opts = Keyword.put(scope, :doc_id, id)

    {a_result, b_result} =
      race!(
        ws_id,
        fn -> Content.clone_document(%{title: "from A"}, @type_name, dataset, opts) end,
        fn -> Content.clone_document(%{title: "from B"}, @type_name, dataset, opts) end
      )

    assert {:ok, winner} = a_result
    assert {:error, :conflict} = b_result
    assert {:ok, draft} = Content.get_document("drafts." <> id, @type_name, dataset, scope)
    assert draft.rev == winner.rev
    assert draft.title == "from A (copy)"
  end

  test "direct publish removes a clone draft that commits while it waits",
       %{dataset: dataset, ws_id: ws_id, scope: scope} do
    id = "clone-publish-#{System.unique_integer([:positive])}"

    # The audit lock keeps the clone's insert uncommitted while publish starts.
    {clone_result, publish_result} =
      race!(
        ws_id,
        fn ->
          Content.clone_document(%{title: "source"}, @type_name, dataset, scope ++ [doc_id: id])
        end,
        fn ->
          Content.apply_mutations(
            [
              %{
                "createOrReplace" => %{"_id" => id, "_type" => @type_name, "title" => "published"},
                "publish" => true
              }
            ],
            dataset,
            scope
          )
        end
      )

    assert {:ok, _} = clone_result
    assert {:ok, _} = publish_result
    assert {:ok, published} = Content.get_document(id, @type_name, dataset, scope)
    assert published.title == "published"

    assert {:error, :not_found} =
             Content.get_document("drafts." <> id, @type_name, dataset, scope)
  end

  test "exact-ID createOrReplace sees a clone draft that commits while it waits",
       %{dataset: dataset, ws_id: ws_id, scope: scope} do
    id = "clone-exact-id-#{System.unique_integer([:positive])}"
    attrs = %{"_id" => id, "_type" => @type_name, "title" => "published"}

    {clone_result, publish_result} =
      race!(
        ws_id,
        fn ->
          Content.clone_document(%{title: "source"}, @type_name, dataset, scope ++ [doc_id: id])
        end,
        fn ->
          Content.apply_mutations(
            [%{"createOrReplace" => attrs}],
            dataset,
            scope ++ [exact_ids: true]
          )
        end
      )

    assert {:ok, clone} = clone_result
    assert {:error, {:draft_twin_exists, ^id}} = publish_result
    assert {:error, :not_found} = Content.get_document(id, @type_name, dataset, scope)
    assert {:ok, draft} = Content.get_document(clone.doc_id, @type_name, dataset, scope)
    assert draft.rev == clone.rev
  end

  test "the same production destination in two workspaces takes independent locks" do
    parent = self()
    id = "across-tenants-#{System.unique_integer([:positive])}"

    # Keep each workspace, project and clone inside a transaction that rolls back.
    clone_in_workspace = fn hold? ->
      Broadcast.with_deferred_queue(fn ->
        DefaultScopeCache.transaction(fn ->
          ws = TenancyFixtures.create_workspace!()
          {:ok, project} = Tenancy.create_project_with_dataset(ws, %{name: "Project"})
          opts = [workspace_id: ws.id, project_id: project.id, doc_id: id]

          assert {:ok, clone} =
                   Content.clone_document(%{title: "Source"}, @type_name, "production", opts)

          assert clone.workspace_id == ws.id
          assert clone.project_id == project.id
          assert is_binary(clone.dataset_id)

          if hold? do
            send(parent, :first_clone_written)

            receive do
              :release -> :ok
            after
              15_000 -> exit(:clone_barrier_timeout)
            end
          end

          Repo.rollback({ws.id, project.id, clone.dataset_id})
        end)
      end)
    end

    {a, a_pid} = writer(fn -> clone_in_workspace.(true) end)
    assert_receive :first_clone_written, 5_000
    {b, b_pid} = writer(fn -> clone_in_workspace.(false) end)
    assert a_pid != b_pid
    second = await_result_or_advisory_lock!(b, b_pid, 250)
    send(a.pid, :release)

    assert {:error, {ws_a, project_a, dataset_a}} = Task.await(a)
    if second == :waiting, do: Task.await(b)
    assert {:finished, {:error, {ws_b, project_b, dataset_b}}} = second
    assert ws_a != ws_b
    assert project_a != project_b
    assert dataset_a != dataset_b
  end

  test "a clone waiting on a create and publish batch refuses the published destination",
       %{dataset: dataset, ws_id: ws_id, scope: scope} do
    id = "create-publish-race"

    mutations = [
      %{"create" => %{"_id" => id, "_type" => @type_name, "title" => "from batch"}},
      %{"publish" => %{"id" => id, "type" => @type_name}}
    ]

    {batch, clone} =
      race!(
        ws_id,
        fn -> Content.apply_mutations(mutations, dataset, scope) end,
        fn ->
          Content.clone_document(%{title: "Source"}, @type_name, dataset, [doc_id: id] ++ scope)
        end
      )

    assert {:ok, _} = batch
    assert {:error, :conflict} = clone
    assert {:ok, %{title: "from batch"}} = Content.get_document(id, @type_name, dataset, scope)

    assert {:error, :not_found} =
             Content.get_document("drafts." <> id, @type_name, dataset, scope)
  end

  test "createIfNotExists keeps a clone that can commit after its existence read",
       %{dataset: dataset, scope: scope} do
    id = "create-if-not-exists-race"
    draft_id = "drafts." <> id
    attrs = %{"_id" => draft_id, "_type" => @type_name, "title" => "from mutation"}

    {mutation, mutation_pid} =
      park_after_document_read(draft_id, fn ->
        Content.apply_mutations([%{"createIfNotExists" => attrs}], dataset, scope)
      end)

    {clone, clone_pid} =
      writer(fn ->
        Content.clone_document(%{title: "Source"}, @type_name, dataset, [doc_id: id] ++ scope)
      end)

    assert mutation_pid != clone_pid
    clone_state = await_result_or_advisory_lock!(clone, clone_pid, 250)
    send(mutation.pid, :resume_write)
    assert {:ok, _} = Task.await(mutation, 15_000)
    assert {:ok, draft} = Content.get_document(draft_id, @type_name, dataset, scope)

    case clone_state do
      {:finished, {:ok, winner}} ->
        assert draft.rev == winner.rev
        assert draft.title == "Source (copy)"

      :waiting ->
        assert {:error, :conflict} = Task.await(clone, 15_000)
        assert draft.title == "from mutation"
    end
  end

  test "an unfenced history restore that loses its insert to a clone returns 409",
       %{dataset: dataset, scope: scope} do
    id = "restore-clone-race"
    draft_id = "drafts." <> id

    assert {:ok, _} =
             Content.create_document(
               @type_name,
               %{"doc_id" => id, "title" => "History"},
               dataset,
               scope
             )

    [revision] = Content.list_revisions(id, @type_name, dataset, scope)
    assert {:ok, _} = Content.delete_document(draft_id, @type_name, dataset, scope)

    {restore, restore_pid} =
      park_after_document_read(draft_id, fn ->
        conn =
          Plug.Test.conn(:post, "/")
          |> Plug.Conn.assign(:current_workspace, %{id: scope[:workspace_id]})
          |> Plug.Conn.assign(:current_project, %{id: scope[:project_id]})

        HistoryController.restore(conn, %{
          "id" => revision.id,
          "type" => @type_name,
          "dataset" => dataset
        })
      end)

    {clone, clone_pid} =
      writer(fn ->
        Content.clone_document(%{title: "Source"}, @type_name, dataset, [doc_id: id] ++ scope)
      end)

    assert restore_pid != clone_pid
    assert {:ok, winner} = Task.await(clone, 15_000)
    send(restore.pid, :resume_write)
    assert %{status: 409, resp_body: body} = Task.await(restore, 15_000)
    assert Jason.decode!(body)["error"]["code"] == "conflict"

    assert {:ok, %{rev: rev, title: "Source (copy)"}} =
             Content.get_document(draft_id, @type_name, dataset, scope)

    assert rev == winner.rev
  end
end
