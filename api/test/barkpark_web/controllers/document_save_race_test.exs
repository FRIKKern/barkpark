defmodule BarkparkWeb.DocumentSaveRaceTest do
  # Each request uses its own committed connection, including the post-crash read.
  use ExUnit.Case, async: false

  import Barkpark.DocumentSaveFixtures
  import Ecto.Query
  import Phoenix.ConnTest, only: [json_response: 2]

  alias Barkpark.{DeletedWorkspaceResidue, Repo, Tenancy, TenancyFixtures, Unboxed}
  alias Barkpark.Content.{Broadcast, DocumentOpsLock, DocumentSaveRequest, MutationEvent}

  setup do
    DeletedWorkspaceResidue.purge_on_exit()

    Unboxed.run(fn ->
      ws = TenancyFixtures.create_workspace!()
      on_exit(fn -> Unboxed.run(fn -> {:ok, _} = Tenancy.delete_workspace(ws) end) end)
      ctx = seed("production", ws, TenancyFixtures.create_project!(ws))
      caller = ctx.token.id

      on_exit(fn ->
        Unboxed.run(fn ->
          Repo.delete_all(from r in DocumentSaveRequest, where: r.caller_id == ^caller)
        end)
      end)

      ctx
    end)
  end

  defp connection(fun) do
    parent = self()

    task =
      Task.async(fn ->
        Unboxed.run(fn ->
          %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
          send(parent, {:backend, self(), backend})
          fun.()
        end)
      end)

    pid = task.pid
    assert_receive {:backend, ^pid, backend}, 5_000
    {task, backend}
  end

  defp blocked_by!(waiter, holder, attempts \\ 250)
  defp blocked_by!(_, _, 0), do: flunk("the second connection never waited for the first")

  defp blocked_by!(waiter, holder, attempts) do
    case Repo.query!("SELECT pg_blocking_pids($1)", [waiter]) do
      %{rows: [[pids]]} ->
        unless holder in pids do
          Process.sleep(10)
          blocked_by!(waiter, holder, attempts - 1)
        end
    end
  end

  # Hold just the receipt row. The first request can take the document lock
  # and change the draft, but cannot rotate or block the receipt and commit.
  # The next connection must wait on that first request, not on our row.
  defp race(id, first, second) do
    {:ok, {a, b}} =
      Repo.transaction(fn ->
        %{rows: [[holder]]} = Repo.query!("SELECT pg_backend_pid()")
        Repo.one!(from r in DocumentSaveRequest, where: r.next_id == ^id, lock: "FOR UPDATE")
        {a, one} = connection(first)
        blocked_by!(one, holder)
        {b, two} = connection(second)
        refute one == two
        blocked_by!(two, one)

        # Waiting on the deleted draft row would also show the first PID.
        # Verify the two-integer advisory lock before letting it commit.
        assert %{rows: [[true]]} =
                 Repo.query!(
                   """
                   SELECT EXISTS (SELECT FROM pg_locks WHERE pid = $1 AND NOT granted
                                  AND locktype = 'advisory' AND objsubid = 2)
                   """,
                   [two]
                 )

        {a, b}
      end)

    {Task.await(a, 15_000), Task.await(b, 15_000)}
  end

  defp events(ctx) do
    draft = "drafts." <> ctx.doc.doc_id
    Repo.aggregate(from(e in MutationEvent, where: e.doc_id == ^draft), :count)
  end

  for route <- ["/ops", "/fields/body/ops"] do
    test "#{route} sees one commit across a duplicate and a racing check", ctx do
      Unboxed.run(fn ->
        path = ctx.base <> unquote(route)
        id = open_id(ctx, path)
        before = events(ctx)
        write = fn -> submit(ctx, path, batch(id, ctx.rev)) end
        {a, b} = race(id, write, write)
        receipt = result(a)
        assert result(b) == receipt
        assert events(ctx) == before + 1

        next = receipt["next"]
        edit = batch(next, receipt["rev"], "Tomorrow")
        {a, b} = race(next, fn -> submit(ctx, path, edit) end, fn -> settle(ctx, path, next) end)
        assert result(a) == result(b)
        assert result(b)["outcome"] == "committed"
        assert events(ctx) == before + 2
        assert read(ctx)["_rev"] == result(b)["rev"]
      end)
    end

    test "#{route} waits for discard and cannot recreate the draft", ctx do
      Unboxed.run(fn ->
        path = ctx.base <> unquote(route)
        id = open_id(ctx, path)
        peer = open_id(ctx, path)
        saved = result(submit(ctx, path, batch(peer, ctx.rev)))
        doc = ctx.doc

        discard = fn ->
          Barkpark.Content.discard_draft(doc.doc_id, doc.type, ctx.dataset, ctx.scope)
        end

        late = fn -> submit(ctx, path, batch(id, ctx.rev, "Late")) end
        {removed, response} = race(id, discard, late)
        assert {:ok, %{rev: rev}} = removed
        assert rev == saved["rev"]
        error = json_response(response, 409)["error"]
        assert error["code"] == "request_retired"
        assert error["details"] == result(settle(ctx, path, id))
        assert result(settle(ctx, path, peer)) == saved
        assert read(ctx)["_rev"] == ctx.rev
      end)
    end

    test "#{route} retirement at the lock fences the write still in flight", ctx do
      Unboxed.run(fn ->
        path = ctx.base <> unquote(route)
        id = open_id(ctx, path)
        before = events(ctx)

        {a, b} =
          race(
            id,
            fn -> settle(ctx, path, id) end,
            fn -> submit(ctx, path, batch(id, ctx.rev)) end
          )

        assert result(a)["outcome"] == "retired"
        assert json_response(b, 409)["error"]["details"] == result(a)
        assert read(ctx)["_rev"] == ctx.rev
        assert events(ctx) == before
      end)
    end
  end

  test "a create and untyped delete lock the new document before destination locks", ctx do
    Unboxed.run(fn ->
      id = Ecto.UUID.generate()
      attrs = %{"_id" => id, "_type" => ctx.doc.type, "id" => "content", "type" => "note"}
      ops = [%{"create" => attrs}, %{"delete" => %{"id" => "drafts." <> id}}]

      {:ok, task} =
        Repo.transaction(fn ->
          %{rows: [[holder]]} = Repo.query!("SELECT pg_backend_pid()")
          :ok = DocumentOpsLock.lock_batch!(ops, ctx.dataset, ctx.scope)

          {probe, waiter} =
            connection(fn ->
              Repo.transaction(fn -> DocumentOpsLock.lock!(id, ctx.doc.type, ctx.dataset) end)
            end)

          blocked_by!(waiter, holder)
          probe
        end)

      assert Task.await(task, 15_000) == {:ok, :ok}
    end)
  end

  test "receipt failure rolls back the write, but losing a committed reply cannot", ctx do
    Unboxed.run(fn ->
      path = ctx.base <> "/ops"
      id = open_id(ctx, path)
      caller = Barkpark.Content.CallerContext.from_token(ctx.token)
      opts = [caller_context: caller, source: :api] ++ ctx.scope
      before = events(ctx)
      topic = Broadcast.doc_topic(ctx.doc.doc_id, ctx.doc.type, ctx.ws.id, ctx.dataset)
      :ok = Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)
      parent = self()
      listeners = Application.get_env(:barkpark, :after_write_listeners)

      Application.put_env(:barkpark, :after_write_listeners, [fn event -> send(parent, event) end])

      on_exit(fn ->
        if listeners,
          do: Application.put_env(:barkpark, :after_write_listeners, listeners),
          else: Application.delete_env(:barkpark, :after_write_listeners)
      end)

      previous = Application.get_env(:barkpark, :writer_fault)
      fault = fn -> raise "receipt store failed" end

      try do
        Application.put_env(:barkpark, :writer_fault, {:before_save_receipt, fault})

        assert_raise RuntimeError, "receipt store failed", fn ->
          Barkpark.Content.DocumentSaves.run(
            {:write, id, batch(id, ctx.rev)["save"]},
            ctx.doc.doc_id,
            ctx.doc.type,
            ctx.dataset,
            nil,
            opts
          )
        end
      after
        if previous,
          do: Application.put_env(:barkpark, :writer_fault, previous),
          else: Application.delete_env(:barkpark, :writer_fault)
      end

      assert read(ctx)["_rev"] == ctx.rev
      assert events(ctx) == before
      refute_received {:doc_updated, _}
      refute_received %{event: :after_save}
      refute Repo.get_by!(DocumentSaveRequest, next_id: id).decided_id
      {task, _} = connection(fn -> result(settle(ctx, path, id)) end)
      retired = Task.await(task, 15_000)
      assert retired["outcome"] == "retired"
      next = retired["next"]

      # Let the HTTP request process exit without passing on the response.
      {lost, _} =
        connection(fn ->
          assert submit(ctx, path, batch(next, ctx.rev)).status == 200
          :dropped
        end)

      assert Task.await(lost, 15_000) == :dropped
      saved = result(settle(ctx, path, next))
      assert saved["rev"] == read(ctx)["_rev"]
      assert result(submit(ctx, path, batch(next, ctx.rev))) == saved
      assert_receive {:doc_updated, _}, 1_000
      assert_receive %{event: :after_save}, 1_000
      refute_received {:doc_updated, _}
      refute_received %{event: :after_save}
      assert events(ctx) == before + 1
    end)
  end

  test "the oldest slot commits while another holder opens at capacity", ctx do
    Unboxed.run(fn ->
      path = ctx.base <> "/ops"
      id = open_id(ctx, path)
      row = Repo.get_by!(DocumentSaveRequest, next_id: id)
      now = DocumentSaveRequest.now()
      attrs = Map.take(row, ~w(document lock_key destination member caller_id expires_at)a)

      rows =
        for _ <- 1..511, do: Map.merge(attrs, %{next_id: Ecto.UUID.generate(), opened_at: now})

      {511, _} = Repo.insert_all(DocumentSaveRequest, rows)

      {write, new} =
        race(id, fn -> submit(ctx, path, batch(id, ctx.rev)) end, fn -> open_id(ctx, path) end)

      assert is_binary(new) and new != id
      assert result(settle(ctx, path, id)) == result(write)
      assert read(ctx)["_rev"] == result(write)["rev"]
    end)
  end

  test "expiry uses database time after acquiring the lock", ctx do
    Unboxed.run(fn ->
      path = ctx.base <> "/ops"
      id = open_id(ctx, path)
      result(submit(ctx, path, batch(id, ctx.rev)))

      {:ok, waiter} =
        Repo.transaction(fn ->
          DocumentOpsLock.lock!(ctx.doc.doc_id, ctx.doc.type, ctx.dataset)
          %{rows: [[holder]]} = Repo.query!("SELECT pg_backend_pid()")
          {task, pid} = connection(fn -> settle(ctx, path, id) end)
          blocked_by!(pid, holder)
          now = DocumentSaveRequest.now()
          rows = where(DocumentSaveRequest, [r], r.decided_id == ^id)
          Repo.update_all(rows, set: [expires_at: now])
          task
        end)

      assert Task.await(waiter, 15_000).status == 410
    end)
  end
end
