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

  import ExUnit.CaptureLog

  alias Barkpark.{Audit, Content, LabelFixtures, QueryCounter, Tenancy, TenancyFixtures, Unboxed}
  alias Barkpark.Content.{Broadcast, Document, Errors, InsertOnly, Revision}
  alias Barkpark.Content.Writer.CreateDestination
  alias Barkpark.Tenancy.DefaultScopeCache
  alias BarkparkWeb.{HistoryController, MutateController}

  @type_name "create_excl_post"

  setup %{dataset: dataset} do
    {ws, project} = Barkpark.TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    register_schema!(dataset, scope)
    {:ok, %{ws_id: ws.id, scope: scope}}
  end

  defp register_schema!(dataset, scope) do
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
  end

  defp scoped_conn(scope) do
    Plug.Test.conn(:post, "/")
    |> Plug.Conn.assign(:current_workspace, %{id: scope[:workspace_id]})
    |> Plug.Conn.assign(:current_project, %{id: scope[:project_id]})
  end

  # Runs `fun` on one held connection and reports that connection's backend pid
  # first, so the test can ask Postgres what the writer is waiting on.
  defp writer(fun) do
    parent = self()

    task =
      Task.async(fn ->
        Unboxed.run(Repo, fn ->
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
    park_after_query(
      fn
        %{query: "SELECT " <> _, params: [^doc_id | _]} -> true
        _ -> false
      end,
      fun
    )
  end

  defp park_after_query(matches?, fun, on_start \\ fn _backend -> :ok end) do
    parent = self()
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        [:barkpark, :repo, :query],
        fn
          _, _, %{source: "documents"} = meta, _ ->
            if Process.get(handler) && matches?.(meta) do
              Process.delete(handler)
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

    on_start.(backend)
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

  test "project-only clone uses the destination project even when Default has the same id",
       %{dataset: dataset, scope: default_scope} do
    Barkpark.DeletedWorkspaceResidue.purge_on_exit()
    workspace = TenancyFixtures.create_workspace!()
    on_exit(fn -> assert {:ok, _} = Tenancy.delete_workspace(workspace) end)
    project = TenancyFixtures.create_project!(workspace)
    project_scope = [workspace_id: workspace.id, project_id: project.id]
    register_schema!(dataset, project_scope)

    id = "project-only-clone"
    assert {:ok, default} = Content.create_document(@type_name, attrs(id), dataset, default_scope)

    source = %{title: "Source"}
    opts = [project_id: project.id, doc_id: id]
    assert {:ok, clone} = Content.clone_document(source, @type_name, dataset, opts)
    assert clone.workspace_id == workspace.id
    assert clone.project_id == project.id
    assert clone.doc_id == default.doc_id
    assert %{id: dataset_id} = Tenancy.get_dataset(project, dataset)
    assert clone.dataset_id == dataset_id

    assert {:error, :conflict} =
             Content.clone_document(%{title: "Other source"}, @type_name, dataset, opts)

    assert Repo.get!(Document, default.id).rev == default.rev
    assert Repo.get!(Document, clone.id).rev == clone.rev
  end

  test "clone and batch create accept the project's uppercase workspace UUID",
       %{dataset: dataset, scope: scope} do
    workspace_id = scope[:workspace_id]
    opts = Keyword.put(scope, :workspace_id, String.upcase(workspace_id))

    assert {:ok, %{workspace_id: ^workspace_id}} =
             Content.clone_document(
               %{title: "Source"},
               @type_name,
               dataset,
               [doc_id: "uppercase-clone"] ++ opts
             )

    assert {:ok, {_, [_]}} =
             Content.apply_mutations([%{"create" => attrs("uppercase-batch")}], dataset, opts)

    assert {:ok, %{workspace_id: ^workspace_id}} =
             Content.get_document("drafts.uppercase-batch", @type_name, dataset, scope)
  end

  defp invalid_project_id(:deleted) do
    Barkpark.DeletedWorkspaceResidue.purge_on_exit()
    workspace = TenancyFixtures.create_workspace!()
    project = TenancyFixtures.create_project!(workspace)
    assert {:ok, _} = Tenancy.delete_workspace(workspace)
    project.id
  end

  defp invalid_project_id(:malformed), do: "not-a-uuid"
  defp invalid_project_id(:non_binary), do: 42
  defp invalid_project_id(:missing), do: Ecto.UUID.generate()

  defp invalid_project_id(:cross_workspace) do
    Barkpark.DeletedWorkspaceResidue.purge_on_exit()
    workspace = TenancyFixtures.create_workspace!()
    on_exit(fn -> assert {:ok, _} = Tenancy.delete_workspace(workspace) end)
    TenancyFixtures.create_project!(workspace).id
  end

  for kind <- [:deleted, :malformed, :non_binary] do
    test "batch refuses a #{kind} project id without writing to Default", %{dataset: dataset} do
      project_id = invalid_project_id(unquote(kind))

      result =
        Content.apply_mutations([%{"create" => attrs("disallowed")}], dataset,
          workspace_id: nil,
          project_id: project_id
        )

      refute Repo.exists?(from d in Document, where: d.dataset == ^dataset)
      assert {:error, {:not_found, "project not found"}} = result
    end

    test "project-only clone refuses a #{kind} project id", %{dataset: dataset} do
      project_id = invalid_project_id(unquote(kind))

      result =
        Content.clone_document(%{title: "Source"}, @type_name, dataset,
          project_id: project_id,
          doc_id: "disallowed"
        )

      refute Repo.exists?(from d in Document, where: d.dataset == ^dataset)
      assert {:error, {:not_found, "project not found"}} = result
    end
  end

  for kind <- [:malformed, :non_binary, :missing, :deleted, :cross_workspace] do
    test "batch refuses a #{kind} project id with an explicit workspace before starting the transaction",
         %{dataset: dataset, ws_id: workspace_id} do
      opts = [workspace_id: workspace_id, project_id: invalid_project_id(unquote(kind))]

      {result, queries} =
        QueryCounter.sql(fn ->
          Content.apply_mutations([%{"create" => attrs("disallowed")}], dataset, opts)
        end)

      assert {:error, {:not_found, "project not found"}} = result

      refute Enum.any?(queries, fn query ->
               String.contains?(String.downcase(query), ["begin", "pg_advisory", ~s("documents")])
             end)
    end

    test "clone refuses a #{kind} project id with an explicit workspace",
         %{dataset: dataset, ws_id: workspace_id} do
      opts = [
        workspace_id: workspace_id,
        project_id: invalid_project_id(unquote(kind)),
        doc_id: "disallowed"
      ]

      assert {:error, {:not_found, "project not found"}} =
               Content.clone_document(%{title: "Source"}, @type_name, dataset, opts)

      refute Repo.exists?(from d in Document, where: d.dataset == ^dataset)
    end
  end

  test "a project-only batch reports the revision mismatch inside an outer transaction",
       %{dataset: dataset, scope: scope} do
    assert {:ok, draft} =
             Content.create_document(@type_name, attrs("revision-mismatch"), dataset, scope)

    patch = %{
      "id" => draft.doc_id,
      "type" => draft.type,
      "ifRevisionID" => "stale",
      "set" => %{"title" => "Refused"}
    }

    assert {:error, result} =
             Repo.transaction(fn ->
               result =
                 Content.apply_mutations([%{"patch" => patch}], dataset,
                   project_id: scope[:project_id]
                 )

               Repo.rollback(result)
             end)

    id = draft.doc_id
    rev = draft.rev

    assert {:error, {:rev_mismatch, %{expected: "stale", actual: ^rev, id: ^id, index: 0}}} =
             result

    assert %{status: 412, code: "precondition_failed"} = Errors.to_envelope(result)
    assert Repo.get!(Document, draft.id).rev == rev
  end

  test "a project-only batch reports a duplicate refusal inside an outer transaction",
       %{dataset: dataset, scope: scope} do
    assert {:ok, draft} =
             Content.create_document(@type_name, attrs("duplicate-draft"), dataset, scope)

    refusal = {:duplicate_of, %{duplicate_of: "incumbent", refused_draft_id: draft.doc_id}}

    assert {:error, result} =
             Repo.transaction(fn ->
               result =
                 Content.apply_mutations([publish("duplicate-draft")], dataset,
                   project_id: scope[:project_id],
                   in_transaction: fn -> Repo.rollback(refusal) end
                 )

               Repo.rollback(result)
             end)

    assert {:error, ^refusal} = result
    assert %{status: 409, code: "duplicate_of"} = Errors.to_envelope(result)
    assert Repo.get!(Document, draft.id).rev == draft.rev
  end

  describe "a duplicate committed after the first publish check" do
    setup %{dataset: dataset, scope: scope} do
      assert {:ok, _} =
               Content.upsert_schema(
                 %{"name" => "paper", "title" => "Paper", "fields" => []},
                 dataset,
                 scope
               )

      labels = LabelFixtures.with_registered_labels(%{}, dataset)

      for id <- ["contender", "incumbent"] do
        assert {:ok, _} =
                 Content.create_document(
                   "paper",
                   %{
                     "_id" => id,
                     "title" => "Preserve the publish refusal after the dedup rollback",
                     "content" => labels
                   },
                   dataset,
                   scope
                 )
      end

      {:ok, draft} = Content.get_document("drafts.contender", "paper", dataset, scope)
      publisher = self()

      # Commit the incumbent on another connection after the contender's first scan.
      Application.put_env(
        :barkpark,
        :dedup_wall_post_check_barrier,
        {dataset, :pre_txn,
         fn ->
           if self() == publisher do
             {task, _backend} =
               writer(fn -> Content.publish_document("incumbent", "paper", dataset, scope) end)

             assert {:ok, %Document{doc_id: "incumbent"}} = Task.await(task)
           end
         end}
      )

      on_exit(fn -> Application.delete_env(:barkpark, :dedup_wall_post_check_barrier) end)
      {:ok, draft: draft, publish: %{"publish" => %{"id" => "contender", "type" => "paper"}}}
    end

    test "standalone publish returns 409 and discards the draft",
         %{dataset: dataset, scope: scope, draft: draft} do
      result = Content.publish_document("contender", "paper", dataset, scope)

      assert_dedup_refusal(result)
      refute Repo.get(Document, draft.id)
    end

    test "standalone batch returns 409 and discards the draft",
         %{dataset: dataset, scope: scope, draft: draft, publish: publish} do
      result = Content.apply_mutations([publish], dataset, scope)

      assert_dedup_refusal(result)
      refute Repo.get(Document, draft.id)
    end

    test "a failed compensating discard event keeps the draft and the duplicate refusal",
         %{dataset: dataset, scope: scope, draft: draft, publish: publish} do
      Repo.query!("""
      ALTER TABLE mutation_events ADD CONSTRAINT bp_test_fail_compensating_discard
      CHECK (dataset <> '#{dataset}' OR doc_id <> 'drafts.contender') NOT VALID
      """)

      on_exit(fn ->
        Repo.query!(
          "ALTER TABLE mutation_events DROP CONSTRAINT bp_test_fail_compensating_discard"
        )
      end)

      {result, log} = with_log(fn -> Content.apply_mutations([publish], dataset, scope) end)

      assert_dedup_refusal(result)
      {:error, {:duplicate_of, payload}} = result
      refute payload.message =~ "was discarded"
      assert log =~ "bp_test_fail_compensating_discard"
      assert Repo.get!(Document, draft.id).rev == draft.rev
    end

    test "the compensating discard commits its audit row",
         %{dataset: dataset, scope: scope, draft: draft, publish: publish} do
      assert_dedup_refusal(Content.apply_mutations([publish], dataset, scope))
      refute Repo.get(Document, draft.id)

      assert %Audit.Event{action: "document.discardDraft", metadata: %{"rev" => rev}} =
               Repo.one(
                 from e in Audit.Event,
                   where: e.workspace_id == ^draft.workspace_id and e.subject == ^draft.doc_id,
                   where: e.action == "document.discardDraft",
                   where: fragment("?->>'dataset' = ?", e.metadata, ^dataset)
               )

      assert rev == draft.rev
    end

    test "compensation discards only the refused type when two publishes share one id",
         %{dataset: dataset, scope: scope, draft: paper_draft, publish: publish_paper} do
      assert {:ok, other_draft} =
               Content.create_document(@type_name, attrs("contender"), dataset, scope)

      result = Content.apply_mutations([publish("contender"), publish_paper], dataset, scope)

      assert_dedup_refusal(result)
      assert Repo.get!(Document, other_draft.id).rev == other_draft.rev
      refute Repo.get(Document, paper_draft.id)
      assert {:error, :not_found} = Content.get_document("contender", @type_name, dataset, scope)
    end

    test "batch inside an outer transaction returns 409 and leaves the draft",
         %{dataset: dataset, scope: scope, draft: draft, publish: publish} do
      assert {:error, result} =
               Repo.transaction(fn ->
                 result = Content.apply_mutations([publish], dataset, scope)
                 Repo.rollback(result)
               end)

      assert_dedup_refusal(result)
      assert Repo.get!(Document, draft.id).rev == draft.rev
    end
  end

  defp assert_dedup_refusal(result) do
    assert {:error, {:duplicate_of, %{duplicate_of: "incumbent"}}} = result

    assert %{status: 409, code: "duplicate_of", details: %{duplicate_of: "incumbent"}} =
             Errors.to_envelope(result)
  end

  test "a malformed project UUID returns no dataset", %{dataset: dataset} do
    assert Tenancy.get_dataset("not-a-uuid", dataset) == nil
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

  test "a workspace-only conditional publish and clone use one destination lock across UUID case",
       %{dataset: dataset, ws_id: ws_id} do
    id = "case-insensitive-destination"
    upper_scope = [workspace_id: String.upcase(ws_id)]
    lower_scope = [workspace_id: ws_id]
    assert upper_scope != lower_scope
    owner = self()
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        [:barkpark, :repo, :query],
        fn
          _,
          _,
          %{query: "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", params: [key]},
          owner
          when owner == self() ->
            send(owner, {:destination_lock, key})

          _, _, _, _ ->
            :ok
        end,
        owner
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    assert {:ok, _} =
             Content.clone_document(
               %{title: "Source"},
               @type_name,
               dataset,
               lower_scope ++ [doc_id: id]
             )

    key = Jason.encode!(["document-destination", ws_id, dataset, id])
    assert_received {:destination_lock, ^key}

    assert {:error, {:draft_twin_exists, ^id}} =
             Content.apply_mutations(
               [%{"createIfNotExists" => attrs(id)}],
               dataset,
               upper_scope ++ [exact_ids: true]
             )

    assert_received {:destination_lock, ^key}
    assert {:ok, ^lower_scope} = CreateDestination.resolve_project_scope(upper_scope)

    assert {:ok, :ok} =
             Repo.transaction(fn -> InsertOnly.lock!(id, dataset, upper_scope[:workspace_id]) end)

    assert_received {:destination_lock, ^key}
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

  defp park_after_first_mutation(fun, parent, handler) do
    Process.put(handler, true)

    Process.put(:barkpark_mutations_between_barrier, fn ->
      send(parent, {:first_mutation, self()})

      receive do
        :resume_write -> :ok
      after
        15_000 -> exit(:write_barrier_timeout)
      end
    end)

    fun.()
  end

  defp wait_for_first_mutation_or_lock!(_task, _backend, _blocker, 0),
    do: flunk("second batch neither applied its first mutation nor blocked on a lock")

  defp wait_for_first_mutation_or_lock!(task, backend, blocker, tries) do
    receive do
      {:first_mutation, pid} when pid == task.pid -> :applied
    after
      20 ->
        case Repo.query!(
               "SELECT wait_event, pg_blocking_pids(pid) FROM pg_stat_activity WHERE pid = $1",
               [backend]
             ) do
          %{rows: [["advisory", [^blocker]]]} -> :waiting
          _ -> wait_for_first_mutation_or_lock!(task, backend, blocker, tries - 1)
        end
    end
  end

  defp race_reverse_batches!(batch_a, batch_b, expected_second \\ :waiting) do
    parent = self()
    handler = make_ref()

    # Mutations retries 40P01 once, so successful API results can hide a deadlock.
    :ok =
      :telemetry.attach(
        handler,
        [:barkpark, :repo, :query],
        fn
          _, _, %{result: {:error, %Postgrex.Error{postgres: %{pg_code: "40P01"}}}}, _ ->
            if Process.get(handler), do: send(parent, :deadlock)

          _, _, _, _ ->
            :ok
        end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler) end)
    {a, a_backend} = writer(fn -> park_after_first_mutation(batch_a, parent, handler) end)
    a_pid = a.pid
    assert_receive {:first_mutation, ^a_pid}, 5_000

    {b, b_backend} = writer(fn -> park_after_first_mutation(batch_b, parent, handler) end)
    assert a_backend != b_backend

    second = wait_for_first_mutation_or_lock!(b, b_backend, a_backend, 250)
    send(a.pid, :resume_write)
    send(b.pid, :resume_write)

    results = Task.await_many([a, b], 15_000)
    refute_received :deadlock
    assert second == expected_second
    results
  end

  defp publish(id), do: %{"publish" => %{"id" => id, "type" => @type_name}}
  defp attrs(id), do: %{"_id" => id, "_type" => @type_name, "title" => id}

  test "reverse create and publish batches serialize before either can deadlock",
       %{dataset: dataset, scope: scope} do
    batch = fn first, second ->
      Content.apply_mutations(
        [%{"create" => attrs(first)}, %{"create" => attrs(second)}, publish(first)],
        dataset,
        scope
      )
    end

    assert [
             {:ok,
              {_, [%{operation: "create"}, %{operation: "create"}, %{operation: "publish"}]}},
             {:error, :conflict}
           ] = race_reverse_batches!(fn -> batch.("a", "b") end, fn -> batch.("b", "a") end)

    assert {:ok, %{title: "a"}} = Content.get_document("a", @type_name, dataset, scope)
    assert {:ok, %{title: "b"}} = Content.get_document("drafts.b", @type_name, dataset, scope)
  end

  defp create_pair(dataset, scope, ids) do
    mutations = Enum.map(ids, &%{"create" => attrs(&1)})
    Content.apply_mutations(mutations, dataset, scope)
  end

  test "project-only and explicitly scoped Default creates serialize on the same lock",
       %{dataset: dataset, scope: scope} do
    assert [{:ok, {_, [%{operation: "create"}, %{operation: "create"}]}}, {:error, :conflict}] =
             race_reverse_batches!(
               fn -> create_pair(dataset, [project_id: scope[:project_id]], ["a", "b"]) end,
               fn -> create_pair(dataset, scope, ["b", "a"]) end
             )
  end

  test "reverse creates in a project outside Default cannot deadlock with Default creates",
       %{dataset: dataset, scope: default_scope} do
    Barkpark.DeletedWorkspaceResidue.purge_on_exit()
    workspace = TenancyFixtures.create_workspace!()
    on_exit(fn -> assert {:ok, _} = Tenancy.delete_workspace(workspace) end)

    project = TenancyFixtures.create_project!(workspace)
    project_scope = [workspace_id: workspace.id, project_id: project.id]
    register_schema!(dataset, project_scope)

    results =
      race_reverse_batches!(
        fn -> create_pair(dataset, [project_id: project.id], ["a", "b"]) end,
        fn -> create_pair(dataset, default_scope, ["b", "a"]) end,
        :applied
      )

    assert [
             {:ok, {_, [%{id: "drafts.a"}, %{id: "drafts.b"}]}},
             {:ok, {_, [%{id: "drafts.b"}, %{id: "drafts.a"}]}}
           ] = results

    for scope <- [project_scope, default_scope], id <- ["drafts.a", "drafts.b"] do
      assert {:ok, %{workspace_id: workspace_id, project_id: project_id}} =
               Content.get_document(id, @type_name, dataset, scope)

      assert workspace_id == scope[:workspace_id]
      assert project_id == scope[:project_id]
    end
  end

  test "reverse replace, patch and publish batches serialize on the patch destinations",
       %{dataset: dataset, scope: scope} do
    for id <- ["a", "b"] do
      assert {:ok, _} = Content.create_document(@type_name, attrs(id), dataset, scope)
    end

    batch = fn first, second ->
      mutations = [
        %{"createOrReplace" => attrs(first)},
        %{"patch" => %{"id" => second, "type" => @type_name, "set" => %{"title" => "Patched"}}},
        publish(first)
      ]

      Content.apply_mutations(mutations, dataset, scope)
    end

    results = race_reverse_batches!(fn -> batch.("a", "b") end, fn -> batch.("b", "a") end)

    for result <- results do
      assert {:ok,
              {_,
               [%{operation: "createOrReplace"}, %{operation: "update"}, %{operation: "publish"}]}} =
               result
    end
  end

  for {scope_label, project_only} <- [{"project", false}, {"project-only", true}] do
    test "workspace and #{scope_label} batches publish the same drafts under the same destination locks",
         %{dataset: dataset} do
      Barkpark.DeletedWorkspaceResidue.purge_on_exit()
      workspace = TenancyFixtures.create_workspace!()
      on_exit(fn -> assert {:ok, _} = Tenancy.delete_workspace(workspace) end)

      _default = TenancyFixtures.create_project!(workspace, "default")
      project = TenancyFixtures.create_project!(workspace, "editorial")
      workspace_scope = [workspace_id: workspace.id]
      project_scope = workspace_scope ++ [project_id: project.id]
      second_scope = if unquote(project_only), do: [project_id: project.id], else: project_scope
      register_schema!(dataset, project_scope)

      for id <- ["a", "b"] do
        assert {:ok, %{project_id: project_id}} =
                 Content.create_document(@type_name, attrs(id), dataset, project_scope)

        assert project_id == project.id
      end

      assert [{:ok, {_, [%{id: "a"}, %{id: "b"}]}}, {:error, :not_found}] =
               race_reverse_batches!(
                 fn ->
                   Content.apply_mutations([publish("a"), publish("b")], dataset, workspace_scope)
                 end,
                 fn ->
                   Content.apply_mutations([publish("b"), publish("a")], dataset, second_scope)
                 end
               )

      for id <- ["a", "b"] do
        assert {:ok, %{project_id: project_id}} =
                 Content.get_document(id, @type_name, dataset, project_scope)

        assert project_id == project.id
      end
    end
  end

  defp insert_legacy_draft!(dataset, scope) do
    assert {:ok, draft} =
             Content.create_document(@type_name, attrs("drafts.valid"), dataset, scope)

    legacy =
      Repo.insert!(%Document{
        doc_id: "drafts.drafts.valid",
        type: draft.type,
        dataset: draft.dataset,
        dataset_id: draft.dataset_id,
        workspace_id: draft.workspace_id,
        project_id: draft.project_id,
        status: "draft",
        title: "Legacy",
        rev: "legacy",
        content: %{}
      })

    {draft, legacy}
  end

  test "createIfNotExists refuses a repeated draft prefix even if the legacy row exists",
       %{dataset: dataset, scope: scope} do
    {draft, legacy} = insert_legacy_draft!(dataset, scope)

    assert {:error, %Ecto.Changeset{errors: [doc_id: {"use a single drafts. prefix", _}]}} =
             Content.apply_mutations(
               [%{"createIfNotExists" => attrs(legacy.doc_id)}],
               dataset,
               scope
             )

    assert {:ok, {_, [%{id: "drafts.valid", operation: "noop"}]}} =
             Content.apply_mutations(
               [%{"createIfNotExists" => attrs(draft.doc_id)}],
               dataset,
               scope
             )

    assert Repo.get!(Document, legacy.id).rev == legacy.rev
  end

  test "createIfNotExists rejects a repeated draft prefix when the mutation also carries delete",
       %{dataset: dataset, scope: scope} do
    {draft, legacy} = insert_legacy_draft!(dataset, scope)

    mutation = fn create_id, delete_id ->
      %{
        "delete" => %{"id" => delete_id, "type" => draft.type},
        "createIfNotExists" => attrs(create_id)
      }
    end

    for exact_ids <- [false, true] do
      opts = Keyword.put(scope, :exact_ids, exact_ids)

      assert {:error, %Ecto.Changeset{errors: [doc_id: {"use a single drafts. prefix", _}]}} =
               Content.apply_mutations([mutation.(legacy.doc_id, draft.doc_id)], dataset, opts)

      assert {:ok, {_, [%{id: "drafts.valid", operation: "noop"}]}} =
               Content.apply_mutations([mutation.(draft.doc_id, legacy.doc_id)], dataset, opts)
    end

    assert Repo.get!(Document, legacy.id).rev == legacy.rev
    assert {:ok, %{rev: rev}} = Content.get_document(draft.doc_id, draft.type, dataset, scope)
    assert rev == draft.rev
  end

  test "dated createIfNotExists validates a doc_id before a sibling delete",
       %{dataset: dataset, scope: scope} do
    {draft, legacy} = insert_legacy_draft!(dataset, scope)

    assert {:ok, published} = Content.publish_document("valid", draft.type, dataset, scope)
    assert {:ok, twin} = Content.create_document(draft.type, attrs(draft.doc_id), dataset, scope)

    opts = Keyword.put(scope, :exact_ids, true)

    mutation = %{
      "delete" => %{"id" => published.doc_id, "type" => published.type},
      "createIfNotExists" => %{"doc_id" => legacy.doc_id, "type" => legacy.type}
    }

    assert {:error, %Ecto.Changeset{errors: [doc_id: {"use a single drafts. prefix", _}]}} =
             Content.apply_mutations([mutation], dataset, opts)

    assert Repo.get!(Document, published.id).rev == published.rev
    assert Repo.get!(Document, twin.id).rev == twin.rev
    assert Repo.get!(Document, legacy.id).rev == legacy.rev

    assert {:ok, {_, [%{id: "new-published", operation: "createOrReplace"}]}} =
             Content.apply_mutations(
               [put_in(mutation, ["createIfNotExists", "doc_id"], "new-published")],
               dataset,
               opts
             )

    assert Repo.get!(Document, published.id).rev == published.rev
  end

  test "dated createIfNotExists cannot overwrite a clone published during its existence check",
       %{dataset: dataset, scope: scope} do
    id = "dated-clone"
    attrs = %{"_id" => id, "_type" => @type_name, "title" => "from mutation"}

    assert {:ok, _} =
             Content.clone_document(
               %{title: "Source"},
               @type_name,
               dataset,
               [doc_id: id] ++ scope
             )

    {mutation, mutation_pid} =
      park_after_query(
        fn
          %{query: "SELECT " <> _, params: [^id | _]} -> true
          %{query: "SELECT " <> _, params: [ids | _]} when is_list(ids) -> id in ids
          _ -> false
        end,
        fn ->
          conn = %{
            scoped_conn(scope)
            | path_params: %{"api_version" => "2025-02-19", "workspace_slug" => "default"},
              params: %{},
              body_params: %{}
          }

          MutateController.mutate(conn, %{
            "dataset" => dataset,
            "mutations" => [%{"createIfNotExists" => attrs}]
          })
        end
      )

    {publish, publish_pid} =
      writer(fn -> Content.publish_document(id, @type_name, dataset, scope) end)

    assert mutation_pid != publish_pid
    state = await_result_or_advisory_lock!(publish, publish_pid, 250)
    send(mutation.pid, :resume_write)
    result = Task.await(mutation, 15_000)

    {:ok, published} =
      case state do
        {:finished, result} -> result
        :waiting -> Task.await(publish, 15_000)
      end

    assert {:ok, %{rev: rev, title: "Source (copy)"}} =
             Content.get_document(id, @type_name, dataset, scope)

    assert rev == published.rev
    assert state == :waiting
    assert %{status: 409, resp_body: body} = result
    assert Jason.decode!(body)["error"]["details"]["draft"] == "drafts." <> id
  end

  for id_key <- ["_id", "doc_id"] do
    test "dated createIfNotExists preserves a draft committed after the existence read (#{id_key})",
         %{dataset: dataset, scope: scope} do
      id = "dated-draft-race"
      draft_id = "drafts." <> id
      ids = [id, draft_id]
      attrs = %{unquote(id_key) => id, "_type" => @type_name, "title" => "From mutation"}

      {mutation, mutation_pid} =
        park_after_query(
          &match?(%{query: "SELECT " <> _, params: [^ids | _]}, &1),
          fn ->
            Content.apply_mutations([%{"createIfNotExists" => attrs}], dataset,
              exact_ids: true,
              workspace_id: scope[:workspace_id],
              project_id: scope[:project_id]
            )
          end
        )

      {create, create_pid} =
        writer(fn ->
          Content.create_document(
            @type_name,
            %{"_id" => id, "title" => "From writer"},
            dataset,
            scope
          )
        end)

      assert mutation_pid != create_pid
      assert {:ok, draft} = Task.await(create, 5_000)
      send(mutation.pid, :resume_write)
      result = Task.await(mutation, 15_000)

      assert %Document{} = stored = Repo.get(Document, draft.id)
      assert {stored.rev, stored.title, stored.content} == {draft.rev, draft.title, draft.content}
      assert Content.get_document(id, @type_name, dataset, scope) == {:error, :not_found}
      assert {:error, {:draft_twin_exists, ^id}} = result
    end
  end

  test "dated createIfNotExists refuses a draft committed after the writer checked for it",
       %{dataset: dataset, scope: scope} do
    id = "draft-after-build-read"
    draft_id = "drafts." <> id

    {mutation, mutation_pid} =
      park_after_document_read(draft_id, fn ->
        Content.apply_mutations(
          [%{"createIfNotExists" => attrs(id)}],
          dataset,
          Keyword.put(scope, :exact_ids, true)
        )
      end)

    {create, create_pid} =
      writer(fn -> Content.create_document(@type_name, attrs(id), dataset, scope) end)

    assert mutation_pid != create_pid
    assert {:ok, draft} = Task.await(create, 5_000)
    send(mutation.pid, :resume_write)
    result = Task.await(mutation, 15_000)

    assert Repo.get!(Document, draft.id).rev == draft.rev
    assert Content.get_document(id, @type_name, dataset, scope) == {:error, :not_found}
    assert {:error, {:draft_twin_exists, ^id}} = result
  end

  defp uncommitted_document(id, status, dataset, scope) do
    parent = self()
    %{id: dataset_id} = Tenancy.get_dataset(scope[:project_id], dataset)

    result =
      writer(fn ->
        Repo.transaction(fn ->
          doc =
            Repo.insert!(%Document{
              doc_id: id,
              type: @type_name,
              dataset: dataset,
              dataset_id: dataset_id,
              workspace_id: scope[:workspace_id],
              project_id: scope[:project_id],
              status: status,
              title: "Winner",
              rev: "winner-rev",
              content: %{}
            })

          send(parent, :winner_inserted)

          receive do
            :commit -> doc
          after
            15_000 -> Repo.rollback(:commit_barrier_timeout)
          end
        end)
      end)

    assert_receive :winner_inserted, 5_000
    result
  end

  test "dated createIfNotExists treats a concurrent published insert as a no-op and commits the batch",
       %{dataset: dataset, scope: scope} do
    id = "published-insert-race"
    parent = self()
    {create, create_pid} = uncommitted_document(id, "published", dataset, scope)

    report_tx = fn checkpoint ->
      %{rows: [[tx_id]]} = Repo.query!("SELECT txid_current()", [])
      send(parent, {checkpoint, tx_id})
    end

    {mutation, mutation_pid} =
      writer(fn ->
        Process.put(:barkpark_mutations_between_barrier, fn -> report_tx.(:before_collision) end)

        Content.apply_mutations(
          [
            %{"create" => attrs("drafts.first")},
            %{"createIfNotExists" => attrs(id)},
            %{"create" => attrs("drafts.sibling")}
          ],
          dataset,
          scope ++ [exact_ids: true, in_transaction: fn -> report_tx.(:after_collision) end]
        )
      end)

    assert mutation_pid != create_pid
    wait_until_blocked!(mutation_pid, 250)
    send(create.pid, :commit)
    assert {:ok, published} = Task.await(create, 5_000)

    assert {:ok,
            {_,
             [
               %{id: "drafts.first", operation: "create"},
               %{id: ^id, operation: "noop", document: %{"title" => "Winner"}},
               %{id: "drafts.sibling", operation: "create"}
             ]}} = Task.await(mutation, 15_000)

    assert_received {:before_collision, tx_id}
    assert_received {:after_collision, ^tx_id}
    assert Repo.get!(Document, published.id).rev == published.rev
    assert {:ok, _} = Content.get_document("drafts.sibling", @type_name, dataset, scope)
  end

  for {route, exact_ids, status, id, operation} <- [
        {"dated", true, "published", "vanishing-winner", "createOrReplace"},
        {"legacy", false, "draft", "drafts.vanishing-winner", "create"}
      ] do
    test "#{route} createIfNotExists retries after the competing row disappears",
         %{dataset: dataset, scope: scope} do
      id = unquote(id)
      {create, create_pid} = uncommitted_document(id, unquote(status), dataset, scope)

      {mutation, _backend} =
        park_after_query(
          &match?(%{result: {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}}}, &1),
          fn ->
            Content.apply_mutations(
              [%{"createIfNotExists" => attrs(id)}, %{"create" => attrs("drafts.sibling")}],
              dataset,
              Keyword.put(scope, :exact_ids, unquote(exact_ids))
            )
          end,
          fn mutation_pid ->
            assert mutation_pid != create_pid
            wait_until_blocked!(mutation_pid, 250)
            send(create.pid, :commit)
          end
        )

      assert {:ok, winner} = Task.await(create, 5_000)
      assert {:ok, _} = Repo.delete(winner)
      send(mutation.pid, :resume_write)

      operation = unquote(operation)

      assert {:ok, {_, [%{id: ^id, operation: ^operation}, %{id: "drafts.sibling"}]}} =
               Task.await(mutation, 15_000)

      assert {:ok, %{title: ^id, status: unquote(status)}} =
               Content.get_document(id, @type_name, dataset, scope)
    end
  end

  test "ifAbsent restore retries when the row that won the insert disappears",
       %{dataset: dataset, scope: scope} do
    id = "restore-vanishing-row"

    assert {:ok, original} =
             Content.create_document(
               @type_name,
               %{"doc_id" => id, "title" => "History"},
               dataset,
               scope
             )

    [revision] = Content.list_revisions(id, @type_name, dataset, scope)
    assert {:ok, _} = Content.delete_document(original.doc_id, @type_name, dataset, scope)

    parent = self()
    on_exit(fn -> Application.delete_env(:barkpark, :writer_fault) end)

    Application.put_env(:barkpark, :writer_fault, {
      :insert_only_before_insert,
      fn ->
        create =
          Task.async(fn ->
            Content.create_document(
              @type_name,
              %{"doc_id" => id, "title" => "Gone"},
              dataset,
              scope
            )
          end)

        send(parent, {:competing, Task.await(create, 5_000)})
      end
    })

    {restore, _backend} =
      park_after_query(
        fn
          %{result: {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}}} -> true
          _ -> false
        end,
        fn ->
          HistoryController.restore(scoped_conn(scope), %{
            "id" => revision.id,
            "type" => @type_name,
            "dataset" => dataset,
            "ifAbsent" => true
          })
        end
      )

    assert_receive {:competing, {:ok, competing}}
    Application.delete_env(:barkpark, :writer_fault)
    # Lifecycle delete shares the destination lock held by the parked restore.
    # A direct row delete models the disappearance without taking that lock.
    assert {:ok, _} = Repo.delete(competing)
    send(restore.pid, :resume_write)

    assert %{status: 200} = Task.await(restore, 15_000)

    assert {:ok, %{title: "History"}} =
             Content.get_document(original.doc_id, @type_name, dataset, scope)
  end

  test "restore rejects historical IDs with repeated draft prefixes",
       %{dataset: dataset, scope: scope} do
    historical =
      %Revision{
        doc_id: "drafts.drafts.history",
        title: "History",
        content: %{},
        status: "draft",
        action: "create",
        type: @type_name,
        dataset: dataset,
        workspace_id: scope[:workspace_id],
        project_id: scope[:project_id]
      }
      |> Repo.insert!()

    response =
      HistoryController.restore(scoped_conn(scope), %{
        "id" => historical.id,
        "type" => @type_name,
        "dataset" => dataset
      })

    assert %{status: 422, resp_body: body} = response
    assert Jason.decode!(body)["error"]["details"]["doc_id"] == ["use a single drafts. prefix"]

    assert {:error, %Ecto.Changeset{errors: [doc_id: _]}} =
             Content.check_restore(historical.id, @type_name, dataset, scope)

    assert {:error, %Ecto.Changeset{errors: [doc_id: _]}} =
             Content.upsert_document(@type_name, %{"doc_id" => historical.doc_id}, dataset, scope)

    assert {:error, :not_found} =
             Content.get_document(historical.doc_id, @type_name, dataset, scope)
  end

  test "lifecycle refuses repeated draft prefixes and exact deletion can clean up a legacy row",
       %{dataset: dataset, scope: scope} do
    assert {:ok, draft} =
             Content.create_document(
               @type_name,
               %{"doc_id" => "drafts.valid", "title" => "Valid"},
               dataset,
               scope
             )

    assert {:ok, %{doc_id: "valid"}} =
             Content.publish_document(draft.doc_id, @type_name, dataset, scope)

    assert {:ok, %{doc_id: "drafts.valid"}} =
             Content.unpublish_document(draft.doc_id, @type_name, dataset, scope)

    id = "drafts.drafts.valid"

    legacy =
      %Document{
        doc_id: id,
        type: @type_name,
        dataset: dataset,
        dataset_id: draft.dataset_id,
        workspace_id: draft.workspace_id,
        project_id: draft.project_id,
        status: "draft",
        title: "Legacy",
        rev: "legacy",
        content: %{}
      }
      |> Repo.insert!()

    for operation <- [:publish_document, :unpublish_document, :discard_draft, :delete_document] do
      assert {:error, %Ecto.Changeset{errors: [doc_id: {"use a single drafts. prefix", _}]}} =
               apply(Content, operation, [id, @type_name, dataset, scope])
    end

    assert {:ok, %{id: legacy_id}} =
             Content.delete_exact_draft(id, @type_name, dataset, legacy.rev, scope)

    assert legacy_id == legacy.id

    assert {:ok, %{title: "Valid"}} =
             Content.get_document(draft.doc_id, @type_name, dataset, scope)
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
        HistoryController.restore(scoped_conn(scope), %{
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
