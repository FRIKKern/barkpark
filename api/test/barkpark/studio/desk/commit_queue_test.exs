defmodule Barkpark.Studio.Desk.CommitQueueTest do
  use ExUnit.Case, async: true

  alias Barkpark.Content.ValueUndo
  alias Barkpark.Studio.Desk.CommitQueue

  @key {"actor", "project", "production", "post", "drafts.a"}
  @base %{rev: "r0", field_revs: %{"title" => 0, "subtitle" => 0}}
  @title %{field: "title", draft: "New title", selection: {4, 5}}
  @subtitle %{field: "subtitle", draft: "New subtitle", selection: {0, 2}}

  setup do
    start_supervised!({Registry, keys: :unique, name: __MODULE__.Registry})
    tasks = start_supervised!(Task.Supervisor)
    supervisor = start_supervised!({DynamicSupervisor, strategy: :one_for_one})
    opts = [registry: __MODULE__.Registry, supervisor: supervisor, task_supervisor: tasks]
    %{opts: opts}
  end

  test "two panels enqueue within 50 ms with no self-412s, two revisions and two undo steps",
       %{opts: opts} do
    original = %{"title" => "Old title", "subtitle" => "Old subtitle"}
    store = start_supervised!({Agent, fn -> %{base: @base, doc: original, conflicts: 0} end})
    parent = self()

    commit = fn edit, base ->
      send(parent, {:attempt, self(), edit, base})

      receive do
        :write -> Agent.get_and_update(store, &write(&1, edit, base))
      end
    end

    {:ok, queue} = CommitQueue.open(@key, @base, opts)

    panel = fn edit ->
      Task.async(fn ->
        {:ok, ^queue} = CommitQueue.open(@key, @base, opts)
        send(parent, {:ready, self()})

        receive do
          :edit -> send(parent, {:queued, edit, CommitQueue.enqueue(queue, edit, commit)})
        end

        for _ <- 1..2 do
          receive do
            {CommitQueue, ^queue, {:committed, id, change, receipt}} ->
              {id, change, receipt}
          end
        end
      end)
    end

    first = panel.(@title)
    second = panel.(@subtitle)
    assert_receive {:ready, _}
    assert_receive {:ready, _}

    started = System.monotonic_time(:microsecond)
    send(first.pid, :edit)
    assert_receive {:queued, @title, id1}
    send(second.pid, :edit)
    assert_receive {:queued, @subtitle, id2}
    assert System.monotonic_time(:microsecond) - started <= 50_000

    assert_receive {:attempt, worker1, @title, @base}

    assert %{status: :committing, pending: [{^id1, @title}, {^id2, @subtitle}]} =
             CommitQueue.snapshot(queue)

    refute_received {:attempt, _, _, _}

    send(worker1, :write)
    assert_receive {CommitQueue, ^queue, {:committed, ^id1, @title, %{rev: "r1"} = r1}}
    assert_receive {:attempt, worker2, @subtitle, base}
    assert base == %{rev: "r1", field_revs: %{"title" => 1, "subtitle" => 0}}
    send(worker2, :write)
    assert_receive {CommitQueue, ^queue, {:committed, ^id2, @subtitle, %{rev: "r2"} = r2}}

    assert %{status: :idle, pending: [], base: final} = CommitQueue.snapshot(queue)
    assert final == %{rev: "r2", field_revs: %{"title" => 1, "subtitle" => 2}}
    assert %{conflicts: 0, doc: saved, base: ^final} = Agent.get(store, & &1)
    assert saved == %{"title" => "New title", "subtitle" => "New subtitle"}
    steps = Task.await(first)
    assert steps == [{id1, @title, r1}, {id2, @subtitle, r2}]
    assert Task.await(second) == steps

    assert [after_one, ^original] =
             Enum.scan(Enum.reverse(steps), saved, fn {_, edit, receipt}, doc ->
               undo(doc, edit, receipt)
             end)

    assert after_one == %{original | "title" => "New title"}
    refute_received {CommitQueue, ^queue, {:committed, _, _, _}}
  end

  defp write(%{base: base} = store, edit, base) do
    n = Enum.max(Map.values(base.field_revs)) + 1
    next = %{rev: "r#{n}", field_revs: Map.put(base.field_revs, edit.field, n)}
    receipt = Map.merge(next, %{event_id: n, saved_over: Map.fetch!(store.doc, edit.field)})
    {{200, receipt}, %{store | base: next, doc: Map.put(store.doc, edit.field, edit.draft)}}
  end

  defp write(store, _, _) do
    {{412, %{code: "precondition_failed"}}, %{store | conflicts: store.conflicts + 1}}
  end

  defp undo(doc, edit, receipt) do
    Map.update!(doc, edit.field, &ValueUndo.revert_steps([{edit.draft, receipt.saved_over}], &1))
  end

  test "concurrent opens share a queue and each component of the key isolates it", %{opts: opts} do
    panels =
      for _ <- 1..8 do
        Task.async(fn ->
          {:ok, queue} = CommitQueue.open(@key, @base, opts)

          receive do
            :queue -> queue
          end
        end)
      end

    {:ok, queue} = CommitQueue.open(@key, @base, opts)

    for panel <- panels do
      send(panel.pid, :queue)
      assert Task.await(panel) == queue
    end

    assert [{^queue, _}] = Registry.lookup(__MODULE__.Registry, @key)

    for index <- 0..4 do
      key = put_elem(@key, index, "other")
      assert {:ok, other} = CommitQueue.open(key, @base, opts)
      refute other == queue
    end
  end

  test "listen drops own events before and after confirmation and preserves remote order", %{
    opts: opts
  } do
    {:ok, queue} = CommitQueue.open(@key, @base, opts)
    id = CommitQueue.enqueue(queue, @title, controlled_commit())
    assert_receive {:dispatch, worker, @title, @base}
    for event_id <- [10, 11, 12, 11], do: CommitQueue.listen(queue, %{event_id: event_id})
    assert %{status: :committing} = CommitQueue.snapshot(queue)
    refute_received {CommitQueue, _, _}

    send(worker, {:reply, {201, receipt(11)}})
    assert_receive {CommitQueue, ^queue, {:committed, ^id, @title, _}}
    CommitQueue.listen(queue, %{event_id: 11})
    CommitQueue.listen(queue, %{event_id: 13})

    for expected <- [10, 12, 13] do
      assert_receive {CommitQueue, ^queue, {:listen, %{event_id: actual}}}
      assert actual == expected
    end

    refute_received {CommitQueue, _, _}
  end

  for {status, code} <- [{412, "precondition_failed"}, {422, "field_revision_conflict"}] do
    test "#{status} freezes edits and selections until the user resumes on a fresh base",
         %{opts: opts} do
      {:ok, queue} = CommitQueue.open(@key, @base, opts)
      commit = controlled_commit()
      first = CommitQueue.enqueue(queue, @title, commit)
      second = CommitQueue.enqueue(queue, @subtitle, commit)
      assert_receive {:dispatch, worker, @title, @base}
      assert {:error, :not_frozen} = CommitQueue.discard(queue, @base, 0)

      failure = {unquote(status), %{code: unquote(code)}}
      send(worker, {:reply, failure})
      assert_receive {CommitQueue, ^queue, {:frozen, ^first, ^failure, token}}
      third = CommitQueue.enqueue(queue, @title, commit)

      assert %{
               status: {:frozen, {^first, ^failure, ^token}},
               base: @base,
               pending: [{^first, @title}, {^second, @subtitle}, {^third, @title}]
             } =
               CommitQueue.snapshot(queue)

      refute_received {:dispatch, _, _, _}

      fresh = %{rev: "r3", field_revs: %{"title" => 3}}
      assert :ok = CommitQueue.resume(queue, fresh, token)
      assert_receive {:dispatch, retry, @title, ^fresh}
      send(retry, {:reply, {200, receipt(4)}})
      assert_receive {:dispatch, next, @subtitle, %{rev: "r4", field_revs: %{"title" => 4}}}
      send(next, {:reply, {200, receipt(5)}})
      assert_receive {:dispatch, last, @title, %{rev: "r5"}}
      send(last, {:reply, {200, receipt(6)}})
      assert_receive {CommitQueue, ^queue, {:committed, ^third, @title, _}}
      assert %{status: :idle, pending: []} = CommitQueue.snapshot(queue)
    end
  end

  test "discard clears all frozen edits and only a new edit dispatches", %{opts: opts} do
    {:ok, queue} = CommitQueue.open(@key, @base, opts)
    commit = controlled_commit()
    first = CommitQueue.enqueue(queue, @title, commit)
    CommitQueue.enqueue(queue, @subtitle, commit)
    assert_receive {:dispatch, worker, @title, @base}
    send(worker, {:reply, {412, %{code: "precondition_failed"}}})
    assert_receive {CommitQueue, ^queue, {:frozen, ^first, _, token}}

    fresh = %{rev: "r8", field_revs: %{"title" => 8}}
    assert :ok = CommitQueue.discard(queue, fresh, token)
    assert %{status: :idle, pending: [], base: ^fresh} = CommitQueue.snapshot(queue)
    refute_received {:dispatch, _, _, _}
    CommitQueue.enqueue(queue, @title, commit)
    assert_receive {:dispatch, next, @title, ^fresh}
    send(next, {:reply, {200, receipt(9)}})
    assert_receive {CommitQueue, ^queue, {:committed, _, @title, _}}
  end

  test "an incomplete receipt, a server failure and a lost worker never advance the head",
       %{opts: opts} do
    {:ok, queue} = CommitQueue.open(@key, @base, opts)
    first = CommitQueue.enqueue(queue, @title, controlled_commit())
    second = CommitQueue.enqueue(queue, @subtitle, controlled_commit())

    for response <- [{200, %{rev: "r1"}}, {503, receipt(1)}] do
      assert_receive {:dispatch, worker, @title, @base}
      send(worker, {:reply, response})
      assert_receive {CommitQueue, ^queue, {:frozen, ^first, ^response, token}}
      assert :ok = CommitQueue.resume(queue, @base, token)
    end

    assert_receive {:dispatch, last, @title, @base}
    Process.exit(last, :kill)

    assert_receive {CommitQueue, ^queue,
                    {:frozen, ^first, {:error, {:dispatch_exit, :killed}}, _}}

    assert %{pending: [{^first, @title}, {^second, @subtitle}]} = CommitQueue.snapshot(queue)
    refute_received {:dispatch, _, _, _}
  end

  test "reopening a frozen draft retains the edit and never adopts a stale panel base", %{
    opts: opts
  } do
    commit = controlled_commit()
    parent = self()

    panel =
      Task.async(fn ->
        {:ok, queue} = CommitQueue.open(@key, @base, opts)
        id = CommitQueue.enqueue(queue, @title, commit)
        send(parent, {:opened, queue, id})

        receive do
          {CommitQueue, ^queue, {:frozen, ^id, reason, token}} ->
            CommitQueue.listen(queue, %{event_id: 42})
            {reason, token}
        end
      end)

    assert_receive {:opened, queue, id}
    assert_receive {:dispatch, worker, @title, @base}
    conflict = {422, %{code: "field_revision_conflict"}}
    send(worker, {:reply, conflict})
    assert {^conflict, token} = Task.await(panel)

    # Wait for the queue's monitor, which can fire after Task.await/1 returns.
    assert Enum.any?(1..100, fn _ ->
             if map_size(:sys.get_state(queue).panels) == 0 do
               true
             else
               Process.sleep(1)
               false
             end
           end)

    assert :sys.get_state(queue).listening == []

    assert {:ok, ^queue} = CommitQueue.open(@key, %{@base | rev: "stale"}, opts)

    assert %{base: @base, status: {:frozen, {^id, ^conflict, ^token}}, pending: [{^id, @title}]} =
             CommitQueue.snapshot(queue)

    refute_received {:dispatch, _, _, _}
  end

  test "the last panel can leave while a commit completes", %{opts: opts} do
    commit = controlled_commit()

    queue =
      Task.async(fn ->
        {:ok, queue} = CommitQueue.open(@key, @base, opts)
        CommitQueue.enqueue(queue, @title, commit)
        queue
      end)
      |> Task.await()

    ref = Process.monitor(queue)
    assert_receive {:dispatch, worker, @title, @base}
    send(worker, {:reply, {200, receipt(1)}})
    assert_receive {:DOWN, ^ref, :process, ^queue, :normal}
  end

  test "timeout kills the worker, freezes both edits and ignores late messages", %{opts: opts} do
    {:ok, queue} = CommitQueue.open(@key, @base, Keyword.put(opts, :commit_timeout_ms, 200))
    commit = controlled_commit()
    first = CommitQueue.enqueue(queue, @title, commit)
    second = CommitQueue.enqueue(queue, @subtitle, commit)
    assert_receive {:dispatch, worker, @title, @base}
    monitor = Process.monitor(worker)
    %{flight: {%Task{ref: ref}, _}} = :sys.get_state(queue)

    assert_receive {CommitQueue, ^queue, {:frozen, ^first, :commit_timeout, token}}, 1_000
    assert_receive {:DOWN, ^monitor, :process, ^worker, :killed}
    send(queue, {ref, {200, receipt(99)}})

    assert %{
             status: {:frozen, {^first, :commit_timeout, ^token}},
             base: @base,
             pending: [{^first, @title}, {^second, @subtitle}]
           } = CommitQueue.snapshot(queue)

    refute_received {:dispatch, _, _, _}

    assert :ok = CommitQueue.resume(queue, @base, token)
    assert_receive {:dispatch, retry, @title, @base}
    %{flight: {_, timer}} = :sys.get_state(queue)
    send(queue, {:commit_timeout, ref})
    send(queue, {ref, {200, receipt(99)}})
    send(queue, {:DOWN, ref, :process, worker, :killed})
    assert %{status: :committing, base: @base} = CommitQueue.snapshot(queue)
    refute_received {CommitQueue, ^queue, {:committed, _, _, _}}
    refute_received {:dispatch, _, _, _}
    send(retry, {:reply, {200, receipt(1)}})
    assert_receive {:dispatch, next, @subtitle, %{rev: "r1"}}
    assert Process.read_timer(timer) == false
    send(next, {:reply, {200, receipt(2)}})
    assert_receive {CommitQueue, ^queue, {:committed, ^second, @subtitle, _}}
  end

  test "a stale decision cannot resume or discard a later conflict", %{opts: opts} do
    {:ok, queue} = CommitQueue.open(@key, @base, opts)
    commit = controlled_commit()
    first = CommitQueue.enqueue(queue, @title, commit)
    assert_receive {:dispatch, worker, @title, @base}
    conflict = {412, %{code: "precondition_failed"}}
    send(worker, {:reply, conflict})
    assert_receive {CommitQueue, ^queue, {:frozen, ^first, ^conflict, old}}
    assert :ok = CommitQueue.discard(queue, @base, old)
    assert_receive {CommitQueue, ^queue, {:resolved, :discard, @base}}

    second = CommitQueue.enqueue(queue, @subtitle, commit)
    assert_receive {:dispatch, next, @subtitle, @base}
    send(next, {:reply, conflict})
    assert_receive {CommitQueue, ^queue, {:frozen, ^second, ^conflict, current}}
    assert current > old
    third = CommitQueue.enqueue(queue, @title, commit)
    stale = %{@base | rev: "stale"}
    assert {:error, :stale_freeze_token} = CommitQueue.discard(queue, stale, old)
    assert {:error, :stale_freeze_token} = CommitQueue.resume(queue, stale, old)

    assert %{
             status: {:frozen, {^second, ^conflict, ^current}},
             base: @base,
             pending: [{^second, @subtitle}, {^third, @title}]
           } = CommitQueue.snapshot(queue)

    refute_received {CommitQueue, ^queue, {:resolved, _, _}}
    refute_received {:dispatch, _, _, _}
  end

  test "the pending limit includes the active edit and applies while frozen", %{opts: opts} do
    {:ok, queue} = CommitQueue.open(@key, @base, Keyword.put(opts, :max_pending, 2))
    commit = controlled_commit()
    first = CommitQueue.enqueue(queue, @title, commit)
    second = CommitQueue.enqueue(queue, @subtitle, commit)
    assert_receive {:dispatch, worker, @title, @base}
    assert {:error, :queue_full} = CommitQueue.enqueue(queue, @title, commit)
    send(worker, {:reply, {412, %{}}})
    assert_receive {CommitQueue, ^queue, {:frozen, ^first, _, token}}
    assert {:error, :queue_full} = CommitQueue.enqueue(queue, @title, commit)
    assert %{pending: [{^first, @title}, {^second, @subtitle}]} = CommitQueue.snapshot(queue)
    assert :ok = CommitQueue.discard(queue, @base, token)
    assert is_reference(CommitQueue.enqueue(queue, @subtitle, commit))
    assert_receive {:dispatch, next, @subtitle, @base}
    send(next, {:reply, {200, receipt(1)}})
    assert_receive {CommitQueue, ^queue, {:committed, _, @subtitle, _}}
  end

  test "only the most recent distinct confirmed IDs suppress echoes", %{opts: opts} do
    {:ok, queue} = CommitQueue.open(@key, @base, Keyword.put(opts, :max_confirmed_ids, 2))

    for n <- [10, 7, 7, 5] do
      id = CommitQueue.enqueue(queue, @title, fn _, _ -> {200, receipt(n)} end)
      assert_receive {CommitQueue, ^queue, {:committed, ^id, @title, _}}
    end

    for n <- [7, 10, 5], do: CommitQueue.listen(queue, %{event_id: n})
    assert %{status: :idle} = CommitQueue.snapshot(queue)
    assert_received {CommitQueue, ^queue, {:listen, %{event_id: 10}}}
    refute_received {CommitQueue, ^queue, {:listen, _}}
  end

  test "listen overflow across a commit and freeze requests one refresh on resolution", %{
    opts: opts
  } do
    {:ok, queue} = CommitQueue.open(@key, @base, Keyword.put(opts, :max_buffered_events, 2))
    id = CommitQueue.enqueue(queue, @title, controlled_commit())
    assert_receive {:dispatch, worker, @title, @base}
    CommitQueue.listen(queue, %{event_id: 1})
    assert %{status: :committing} = CommitQueue.snapshot(queue)
    send(worker, {:reply, {422, %{}}})
    assert_receive {CommitQueue, ^queue, {:frozen, ^id, _, token}}
    CommitQueue.listen(queue, %{event_id: 2})
    assert length(:sys.get_state(queue).listening) == 2
    for n <- 3..100, do: CommitQueue.listen(queue, %{event_id: n})
    assert :sys.get_state(queue).listening == :overflow
    refute_received {CommitQueue, ^queue, _}

    assert :ok = CommitQueue.discard(queue, @base, token)
    assert_received {CommitQueue, ^queue, :listen_refresh_required}
    CommitQueue.listen(queue, %{event_id: 101})
    assert_receive {CommitQueue, ^queue, {:listen, %{event_id: 101}}}
    refute_received {CommitQueue, ^queue, {:listen, _}}
    refute_received {CommitQueue, ^queue, :listen_refresh_required}
  end

  test "a dead task supervisor freezes each attempt without losing edits", %{opts: opts} do
    :ok = stop_supervised(Task.Supervisor)
    {:ok, queue} = CommitQueue.open(@key, @base, opts)
    commit = controlled_commit()
    first = CommitQueue.enqueue(queue, @title, commit)
    assert_receive {CommitQueue, ^queue, {:frozen, ^first, {:dispatch_failed, _}, old}}
    second = CommitQueue.enqueue(queue, @subtitle, commit)
    assert :ok = CommitQueue.resume(queue, @base, old)
    assert_receive {CommitQueue, ^queue, {:frozen, ^first, {:dispatch_failed, _}, current}}
    assert current > old

    assert %{
             status: {:frozen, {^first, {:dispatch_failed, _}, ^current}},
             pending: [{^first, @title}, {^second, @subtitle}]
           } = CommitQueue.snapshot(queue)

    refute_received {:dispatch, _, _, _}
  end

  test "a full task supervisor freezes the edit and can recover on resume", %{opts: opts} do
    tasks = start_supervised!({Task.Supervisor, max_children: 1}, id: :limited)
    {:ok, busy} = Task.Supervisor.start_child(tasks, fn -> Process.sleep(:infinity) end)
    {:ok, queue} = CommitQueue.open(@key, @base, Keyword.put(opts, :task_supervisor, tasks))
    id = CommitQueue.enqueue(queue, @title, controlled_commit())

    assert_receive {CommitQueue, ^queue,
                    {:frozen, ^id, {:dispatch_failed, %RuntimeError{}}, token}}

    assert %{pending: [{^id, @title}]} = CommitQueue.snapshot(queue)

    :ok = Task.Supervisor.terminate_child(tasks, busy)
    assert :ok = CommitQueue.resume(queue, @base, token)
    assert_receive {:dispatch, worker, @title, @base}
    send(worker, {:reply, {200, receipt(1)}})
    assert_receive {CommitQueue, ^queue, {:committed, ^id, @title, _}}
  end

  defp controlled_commit do
    parent = self()

    fn edit, base ->
      send(parent, {:dispatch, self(), edit, base})

      receive do
        {:reply, result} -> result
      end
    end
  end

  defp receipt(n), do: %{rev: "r#{n}", field_revs: %{"title" => n}, event_id: n}
end
