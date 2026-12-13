defmodule Barkpark.AuditLockOrderTest do
  @moduledoc """
  The audit chain's lock comes BEFORE the shared rows a writer touches, in
  every path (`Barkpark.Audit.lock_chain!/1`). Shared rows broke that
  order and deadlocked the async suite in unrelated tests (40P01 on the
  Default chain's advisory lock, #36749 shard 3 twice, #36595, #25056):

    * a `schema_definitions` row. `Content.upsert_schema/3` wrote it with no
      chain lock, and its caller emitted afterwards (row → audit), while a
      writer that already held audit(ws) — `Tenancy.create_dataset/2`, a
      publish, any earlier emit in the same transaction — upserted the same
      schema name (audit → row). The second insert waits for the first's
      uncommitted row, which waits for the chain lock.
    * the Default `workspaces` row. `vacate_default_seat!/0` updated it with no
      chain lock and emitted afterwards, while another seat-vacating
      transaction that already held audit(Default) updated the same row.
    * the same row through its settings: `Tenancy.set_pull_provenance/3`
      updated it and then emitted, and the theme / locale / time-zone /
      plugin / chat / organization setters updated it with no chain lock in a
      test that emits later, while a transaction holding audit(Default) wrote
      the same row. `TagRegistryProvenanceTest` wrote raw `tag` rows, then
      the Default row through `set_pull_provenance/3`, then emitted (#36765
      shard 3, where a `Barkpark.Tasks.FleetTest` setup queued on the chain
      was the victim).

  Each test runs the two transactions on their own unboxed connections, in
  the order the async suite interleaved them. The first one holds audit(ws)
  and waits; the second runs its shared-row write; the first then writes the
  same row while the second emits. Deterministic: the go signals wait until
  the second transaction is either blocked on a lock (pg_stat_activity) or has
  finished its write. Both roll back, so nothing is committed.
  """
  use ExUnit.Case, async: false

  import Barkpark.TenancyFixtures

  alias Barkpark.{Audit, Content, Repo, Tenancy}
  alias Ecto.Adapters.SQL.Sandbox

  defp emit!(ws_id, subject) do
    {:ok, _} =
      Audit.emit(%{
        category: "content_mutation",
        action: "document.lock_order_probe",
        subject: subject,
        workspace_id: ws_id
      })

    :ok
  end

  # A deadlock victim's Postgrex error is returned, not raised, so the test
  # can assert on it.
  defp in_rolled_back_txn(fun) do
    Repo.transaction(fn ->
      fun.()
      Repo.rollback(:done)
    end)
  rescue
    e in Postgrex.Error -> {:postgres_error, e.postgres[:code]}
    # A victim whose error was swallowed (`set_pull_provenance/3`'s emit) fails
    # on its transaction's next statement instead.
    e in DBConnection.ConnectionError -> {:postgres_error, e.message}
  end

  defp backend_pid do
    %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
    pid
  end

  defp waiting_on_lock?(pid) do
    %{rows: [[type]]} =
      Repo.query!("SELECT wait_event_type FROM pg_stat_activity WHERE pid = $1", [pid])

    type == "Lock"
  end

  # Poll until the second transaction is blocked on a lock (true) or reports
  # its shared-row write done (false).
  defp await_blocked_or_done(pid, done_msg, deadline_ms) do
    receive do
      ^done_msg -> false
    after
      20 ->
        cond do
          waiting_on_lock?(pid) -> true
          deadline_ms <= 0 -> flunk("the second transaction neither blocked nor finished")
          true -> await_blocked_or_done(pid, done_msg, deadline_ms - 20)
        end
    end
  end

  # `first` holds audit(ws) and then runs `first_write`; `second` runs
  # `second_write` and then emits. Returns both outcomes and whether `second`
  # blocked before its write.
  defp race(ws_id, first_write, second_write) do
    parent = self()

    first =
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)

        in_rolled_back_txn(fn ->
          emit!(ws_id, "first-holds-the-chain")
          send(parent, :first_holds_audit)

          receive do
            :go_first -> :ok
          end

          first_write.()
        end)
      end)

    assert_receive :first_holds_audit, 5_000

    second =
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)

        in_rolled_back_txn(fn ->
          send(parent, {:second_pid, backend_pid()})
          second_write.()
          send(parent, :second_wrote)

          receive do
            :go_second -> :ok
          end

          emit!(ws_id, "second-emits-after-its-write")
        end)
      end)

    assert_receive {:second_pid, second_pid}, 5_000
    second_blocked? = await_blocked_or_done(second_pid, :second_wrote, 5_000)

    send(first.pid, :go_first)
    send(second.pid, :go_second)

    {[Task.await(first, 15_000), Task.await(second, 15_000)], second_blocked?}
  end

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    {ws, project} = ensure_default_scope!()
    # Committed up front, so neither racer creates it: creating a dataset takes
    # the chain lock already, which would hide the schema write's own order.
    {:ok, _} = Tenancy.get_or_create_dataset(project, "production")
    %{ws: ws}
  end

  test "upserting a schema does not deadlock with a writer that holds the chain", %{ws: ws} do
    name = "lockorder#{System.unique_integer([:positive])}"

    upsert = fn ->
      {:ok, _} =
        Content.upsert_schema(
          %{"name" => name, "title" => "Lock order", "fields" => []},
          "production",
          workspace_id: ws.id
        )
    end

    {results, second_blocked?} = race(ws.id, upsert, upsert)

    refute Enum.any?(results, &match?({:postgres_error, :deadlock_detected}, &1)),
           "the two transactions deadlocked (40P01): #{inspect(results)}"

    assert results == [{:error, :done}, {:error, :done}]
    assert Audit.verify_chain(ws.id) == :ok

    assert second_blocked?,
           "upsert_schema/3 wrote its row without waiting for the audit chain a " <>
             "concurrent writer holds — it takes the row before audit(ws)"
  end

  test "vacating the Default seat does not deadlock with a vacater that holds the chain",
       %{ws: ws} do
    {results, second_blocked?} =
      race(ws.id, &vacate_default_seat!/0, &vacate_default_seat!/0)

    refute Enum.any?(results, &match?({:postgres_error, :deadlock_detected}, &1)),
           "the two transactions deadlocked (40P01): #{inspect(results)}"

    assert results == [{:error, :done}, {:error, :done}]
    assert Audit.verify_chain(ws.id) == :ok

    assert second_blocked?,
           "vacate_default_seat!/0 updated the Default row without waiting for the " <>
             "audit chain a concurrent writer holds — it takes the row before audit(Default)"
  end

  test "a workspace settings write does not deadlock with a writer that holds the chain",
       %{ws: ws} do
    # first: holds audit(ws), then sets the theme. second: records a pull
    # provenance — its own update, then its own emit — and emits again.
    [theme | _] = Tenancy.known_themes()
    set_theme = fn -> {:ok, _} = Tenancy.set_workspace_theme(ws.id, theme) end

    stamp = fn ->
      {:ok, _} = Tenancy.set_pull_provenance(ws.id, "production", %{"source_server" => "probe"})
    end

    {results, second_blocked?} = race(ws.id, set_theme, stamp)

    # `set_pull_provenance/3` swallows a failed emit, so a deadlock whose victim
    # is its emit shows up as the aborted transaction's next statement failing.
    # Without the chain lock in `update_workspace_row/2`: 40P01 on
    # `UPDATE "workspaces" SET "settings"` against the emit's advisory lock.
    refute Enum.any?(results, &match?({:postgres_error, _}, &1)),
           "the two transactions deadlocked (40P01): #{inspect(results)}"

    assert results == [{:error, :done}, {:error, :done}]
    assert Audit.verify_chain(ws.id) == :ok
    assert second_blocked?
  end
end
