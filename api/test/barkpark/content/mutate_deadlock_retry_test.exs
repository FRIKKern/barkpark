defmodule Barkpark.Content.MutateDeadlockRetryTest.Probe do
  @moduledoc false
  # Telemetry handler for both modules below. A handler runs in the emitting
  # process, so only a process that set the probe forwards its events: another
  # test's deadlock retry in the same run never reaches this mailbox.
  @events [[:barkpark, :mutate, :deadlock_retry], [:barkpark, :mutate, :deadlock_exhausted]]

  def attach(test_pid) do
    id = "mutate-deadlock-retry-#{System.unique_integer([:positive])}"
    :ok = :telemetry.attach_many(id, @events, &__MODULE__.handle/4, test_pid)
    id
  end

  def mark, do: Process.put(__MODULE__, true)

  def handle(event, measurements, metadata, test_pid) do
    if Process.get(__MODULE__), do: send(test_pid, {:telemetry, event, measurements, metadata})
  end
end

defmodule Barkpark.Content.MutateDeadlockRetryTest do
  @moduledoc """
  A mutate batch that Postgres aborts with 40P01 runs again from the top, at
  most three attempts (`Content.Mutations`' deadlock retry), and is counted
  (`[:barkpark, :mutate, :deadlock_retry]` / `:deadlock_exhausted`).

  The 40P01 here is injected inside the batch transaction by the test seam
  `Content.BatchFault` (`{:batch_postgres_error, code, counter, n}`), which
  also counts how many transactions ran. The module below forces a real one.

  `async: false`: the seam is `Application.put_env`, which is node-global.
  """
  use Barkpark.DataCase, async: false

  alias Barkpark.{Content, Repo, Tasks, TenancyFixtures}
  alias Barkpark.Content.MutateDeadlockRetryTest.Probe

  @dataset "production"

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id, source: :api]

    for schema_def <- Tasks.schema_definitions(@dataset) do
      attrs =
        schema_def
        |> Map.from_struct()
        |> Map.drop([:__meta__, :id, :inserted_at, :updated_at])
        |> Map.new(fn {k, v} -> {to_string(k), v} end)

      {:ok, _} = Content.upsert_schema(attrs, @dataset, scope)
    end

    handler = Probe.attach(self())
    Probe.mark()

    on_exit(fn ->
      :telemetry.detach(handler)
      Application.delete_env(:barkpark, :writer_fault)
    end)

    %{scope: scope, ws: ws}
  end

  # The seam raises `code` in the first `failing` batch transactions; the
  # returned counter holds how many transactions ran.
  defp arm!(code, failing) do
    counter = :counters.new(1, [])
    Application.put_env(:barkpark, :writer_fault, {:batch_postgres_error, code, counter, failing})
    counter
  end

  defp attempts(counter), do: :counters.get(counter, 1)

  defp create(scope) do
    id = "drafts.deadlock-retry-#{System.unique_integer([:positive])}"

    doc = %{
      "_id" => id,
      "_type" => "task",
      "title" => "Deadlock retry",
      "content" => %{"kind" => "task", "lifecycle_status" => "open"}
    }

    {id, Content.apply_mutations([%{"create" => doc}], @dataset, scope)}
  end

  test "a batch that lost one deadlock runs again and commits", %{scope: scope, ws: ws} do
    counter = arm!(:deadlock_detected, 1)

    {id, result} = create(scope)

    assert {:ok, {_tx, [_created]}} = result
    assert attempts(counter) == 2, "the first attempt failed with 40P01, the second ran"
    assert {:ok, %{doc_id: ^id}} = Content.get_document(id, "task", @dataset, scope)

    ws_id = ws.id

    assert_received {:telemetry, [:barkpark, :mutate, :deadlock_retry], %{count: 1, attempt: 1},
                     %{attempt: 1, dataset: @dataset, workspace_id: ^ws_id}}

    refute_received {:telemetry, [:barkpark, :mutate, :deadlock_retry], _, _}
    refute_received {:telemetry, [:barkpark, :mutate, :deadlock_exhausted], _, _}
  end

  test "a non-deadlock Postgres error is not retried", %{scope: scope} do
    counter = arm!(:lock_not_available, 1)

    error = assert_raise Postgrex.Error, fn -> create(scope) end

    assert error.postgres.code == :lock_not_available
    assert attempts(counter) == 1
    refute_received {:telemetry, [:barkpark, :mutate, _], _, _}
  end

  test "three lost deadlocks give up with the typed rev_mismatch", %{scope: scope} do
    counter = arm!(:deadlock_detected, 3)

    {id, result} = create(scope)

    assert result == {:error, :rev_mismatch}
    assert attempts(counter) == 3
    assert {:error, :not_found} = Content.get_document(id, "task", @dataset, scope)

    assert_received {:telemetry, [:barkpark, :mutate, :deadlock_retry], _, %{attempt: 1}}
    assert_received {:telemetry, [:barkpark, :mutate, :deadlock_retry], _, %{attempt: 2}}
    refute_received {:telemetry, [:barkpark, :mutate, :deadlock_retry], _, _}

    assert_received {:telemetry, [:barkpark, :mutate, :deadlock_exhausted],
                     %{count: 1, attempts: 3}, %{reason: :attempts}}
  end

  test "inside a caller's transaction the deadlock is not retried", %{scope: scope} do
    counter = arm!(:deadlock_detected, 1)

    error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(fn -> create(scope) end)
      end

    assert error.postgres.code == :deadlock_detected
    assert attempts(counter) == 1, "an aborted outer transaction cannot run the batch again"
    refute_received {:telemetry, [:barkpark, :mutate, :deadlock_retry], _, _}

    assert_received {:telemetry, [:barkpark, :mutate, :deadlock_exhausted],
                     %{count: 1, attempts: 1}, %{reason: :outer_transaction}}
  end

  test "the counters are exported to Prometheus" do
    names =
      Enum.map(BarkparkWeb.Telemetry.prometheus_metrics(), &{&1.event_name, &1.tags})

    assert {[:barkpark, :mutate, :deadlock_retry], [:attempt]} in names
    assert {[:barkpark, :mutate, :deadlock_exhausted], [:reason]} in names
  end
end

defmodule Barkpark.Content.MutateDeadlockRetryTest.RealDeadlock do
  @moduledoc """
  A REAL 40P01 inside the batch transaction, from Postgres. Two unboxed
  connections take two advisory locks in opposite order: the batch takes K1 in
  its `:in_transaction` hook (its last statement, where the audit flush takes
  the chain) and then waits for K2; the other transaction holds K2 and then
  asks for K1. Postgres aborts the waiter whose deadlock check runs first; the
  batch's `deadlock_timeout` is 200 ms and the other's 10 s (both `SET LOCAL`),
  so the batch is the one aborted. The batch runs again (its hook takes no lock the
  second time) and returns; the other transaction gets K1. Nothing is
  committed: the batch is empty and a dry run, the other one rolls back.
  """
  use ExUnit.Case, async: false

  alias Barkpark.{Content, Repo, TenancyFixtures}
  alias Barkpark.Content.MutateDeadlockRetryTest.Probe
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    {ws, _project} = TenancyFixtures.ensure_default_scope!()
    handler = Probe.attach(self())
    on_exit(fn -> :telemetry.detach(handler) end)
    %{ws: ws}
  end

  defp lock!(key), do: Repo.query!("SELECT pg_advisory_xact_lock($1)", [key])

  defp backend_pid do
    %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
    pid
  end

  defp await_waiting_on_lock(pid, deadline_ms) do
    %{rows: [[type]]} =
      Repo.query!("SELECT wait_event_type FROM pg_stat_activity WHERE pid = $1", [pid])

    cond do
      type == "Lock" ->
        :ok

      deadline_ms <= 0 ->
        flunk("the batch never blocked on K2")

      true ->
        Process.sleep(20)
        await_waiting_on_lock(pid, deadline_ms - 20)
    end
  end

  test "a batch Postgres aborts with 40P01 runs again and returns", %{ws: ws} do
    parent = self()
    [k1, k2] = for _ <- 1..2, do: System.unique_integer([:positive])
    runs = :counters.new(1, [])

    hook = fn ->
      :ok = :counters.add(runs, 1, 1)

      if :counters.get(runs, 1) == 1 do
        Repo.query!("SET LOCAL deadlock_timeout = '200ms'")
        lock!(k1)
        send(parent, {:batch_holds_k1, backend_pid()})

        receive do
          :go_batch -> lock!(k2)
        end
      end
    end

    batch =
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)
        Probe.mark()

        Content.apply_mutations([], "production",
          workspace_id: ws.id,
          dry_run: true,
          in_transaction: hook
        )
      end)

    assert_receive {:batch_holds_k1, batch_pid}, 5_000

    other =
      Task.async(fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)

        Repo.transaction(fn ->
          Repo.query!("SET LOCAL deadlock_timeout = '10s'")
          lock!(k2)
          send(parent, :other_holds_k2)

          receive do
            :go_other -> lock!(k1)
          end

          Repo.rollback(:done)
        end)
      end)

    assert_receive :other_holds_k2, 5_000
    send(batch.pid, :go_batch)
    await_waiting_on_lock(batch_pid, 5_000)
    send(other.pid, :go_other)

    assert {:ok, {_tx, []}} = Task.await(batch, 15_000)
    assert Task.await(other, 15_000) == {:error, :done}
    assert :counters.get(runs, 1) == 2, "the first attempt lost the deadlock, the second ran"

    assert_receive {:telemetry, [:barkpark, :mutate, :deadlock_retry], %{attempt: 1}, _}
    refute_receive {:telemetry, [:barkpark, :mutate, :deadlock_exhausted], _, _}, 50
  end
end
