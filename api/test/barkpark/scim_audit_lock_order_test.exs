defmodule Barkpark.ScimAuditLockOrderTest do
  use ExUnit.Case, async: false

  import Barkpark.AccountsFixtures

  alias Barkpark.{Accounts, Audit, Repo, Scim, Tenancy}
  alias Barkpark.Scim.Group
  alias Barkpark.Tenancy.{Auth, Workspace}
  alias Ecto.Adapters.SQL.Sandbox

  test "group replacement and user deprovision can contend for the same seat" do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    slug = "scim-lock-order-#{System.unique_integer([:positive])}"
    {:ok, org} = Tenancy.create_organization(%{slug: slug, name: slug})
    {:ok, workspace} = Tenancy.create_workspace(%{slug: slug, name: slug})
    {:ok, workspace} = Tenancy.assign_workspace_to_organization(workspace, org.id)
    user = register_user("#{slug}@example.com")
    {:ok, _} = Auth.create_membership(workspace.id, user.id, "member", "user")

    group =
      %Group{organization_id: org.id, display_name: "Admins", role_name: "admin"}
      |> Repo.insert!()

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      {:ok, _} = Tenancy.delete_workspace(workspace)
      Repo.delete!(org)
      Repo.delete!(user)
    end)

    parent = self()
    supervisor = start_supervised!(Task.Supervisor)

    {sync_result, deprovision} =
      rollback_after(fn ->
        %{rows: [[sync_pid]]} = Repo.query!("SELECT pg_backend_pid()")
        Audit.lock_chains!([nil, workspace.id])

        deprovision =
          Task.Supervisor.async_nolink(supervisor, fn ->
            :ok = Sandbox.checkout(Repo, sandbox: false)

            rollback_after(fn ->
              %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
              send(parent, {:deprovision_backend, pid})
              Scim.deprovision_user(org, user)
            end)
          end)

        assert_receive {:deprovision_backend, deprovision_pid}, 5_000
        assert deprovision_pid != sync_pid

        # Start the reconciliation only once deprovision is waiting on our
        # audit lock. If it already deleted the seat, the reconcile deadlocks.
        await_blocked_by(deprovision_pid, sync_pid, System.monotonic_time(:millisecond) + 5_000)
        {Scim.replace_group_members(org, group, [user.id]), deprovision}
      end)

    assert sync_result == {:ok, %{added: 1, removed: 0, unmatched: []}}
    assert {:ok, %{memberships_dropped: 1}} = Task.await(deprovision, 10_000)
  end

  test "group replacement excludes a lower-key workspace attached after the locks" do
    {org, workspace, outside, user} = setup_seats()
    {:ok, _} = Auth.create_membership(outside.id, user.id, "member", "user")

    group =
      Repo.insert!(%Group{organization_id: org.id, display_name: "Admins", role_name: "admin"})

    original_key = workspace_key(workspace)
    outside_key = workspace_key(outside)
    assert outside_key < original_key

    test = self()
    trace = {__MODULE__, make_ref()}
    supervisor = start_supervised!(Task.Supervisor)

    sync =
      Task.Supervisor.async_nolink(supervisor, fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)

        trace_queries(trace, fn query, params ->
          if query =~ "pg_advisory_xact_lock" do
            [key] = params
            send(test, {trace, :audit_lock, key})

            if key == original_key and Process.get(trace) == nil do
              Process.put(trace, true)
              assert_receive {^trace, :attached}, 5_000
            end
          end
        end)

        try do
          rollback_after(fn ->
            result = Scim.replace_group_members(org, group, [user.id])

            {result, Auth.membership(user, workspace.id).role,
             Auth.membership(user, outside.id).role}
          end)
        after
          :telemetry.detach(trace)
        end
      end)

    assert_receive {^trace, :audit_lock, ^original_key}, 5_000
    assert {:ok, _} = Tenancy.assign_workspace_to_organization(outside, org.id)
    send(sync.pid, {trace, :attached})

    result = Task.await(sync, 10_000)
    refute_received {^trace, :audit_lock, ^outside_key}
    assert {{:ok, %{added: 1, removed: 0, unmatched: []}}, "admin", "member"} = result
  end

  test "an outside seat insert racing hard deprovision cannot leave an orphan" do
    {org, _workspace, outside, user} = setup_seats()
    test = self()
    trace = {__MODULE__, make_ref()}
    supervisor = start_supervised!(Task.Supervisor)

    seat =
      Task.Supervisor.async_nolink(supervisor, fn ->
        :ok = Sandbox.checkout(Repo, sandbox: false)
        %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
        send(test, {trace, :seat_backend, pid})
        assert_receive {^trace, :insert}, 5_000
        result = Auth.create_membership(outside.id, user.id, "member", "user")
        send(test, {trace, :insert_completed})
        result
      end)

    assert_receive {^trace, :seat_backend, seat_pid}, 5_000
    %{rows: [[deprovision_pid]]} = Repo.query!("SELECT pg_backend_pid()")
    assert seat_pid != deprovision_pid

    trace_queries(trace, fn query, _params ->
      if query =~ ~s(FROM "workspace_memberships") and query =~ "NOT" do
        # The outside-seat check has already read its snapshot. Hold the
        # deprovision transaction here until the other connection tries its insert.
        send(seat.pid, {trace, :insert})
        deadline = System.monotonic_time(:millisecond) + 5_000
        outcome = await_seat_attempt(trace, seat_pid, deprovision_pid, deadline)
        send(test, {trace, :seat_attempt, outcome})
      end
    end)

    try do
      assert {:ok, %{hard: true, memberships_dropped: 1}} =
               Scim.deprovision_user(org, user, hard: true)
    after
      :telemetry.detach(trace)
    end

    seat_result = Task.await(seat, 10_000)
    assert Accounts.get_user(user.id) == nil
    assert Auth.membership(user, outside.id) == nil
    assert_received {^trace, :seat_attempt, :blocked}
    assert {:error, %Ecto.Changeset{}} = seat_result
  end

  defp setup_seats do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    slug = "scim-race-#{System.unique_integer([:positive])}"
    {:ok, org} = Tenancy.create_organization(%{slug: slug, name: slug})

    workspace =
      Repo.insert!(%Workspace{
        id: "00000000-0000-4000-8000-000000000001",
        slug: slug,
        name: slug,
        organization_id: org.id
      })

    outside =
      Repo.insert!(%Workspace{
        id: "00000000-0000-4000-8000-000000000002",
        slug: "#{slug}-outside",
        name: "#{slug}-outside"
      })

    user = register_user("#{slug}@example.com")
    {:ok, _} = Auth.create_membership(workspace.id, user.id, "member", "user")

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      {:ok, _} = Tenancy.delete_workspace(outside)
      {:ok, _} = Tenancy.delete_workspace(workspace)
      Repo.delete!(org)
      if current = Accounts.get_user(user.id), do: Repo.delete!(current)
    end)

    {org, workspace, outside, user}
  end

  defp trace_queries(trace, callback) do
    :ok =
      :telemetry.attach(
        trace,
        [:barkpark, :repo, :query],
        fn _, _, %{query: query, params: params}, {owner, callback} ->
          if self() == owner, do: callback.(query, params)
        end,
        {self(), callback}
      )
  end

  defp workspace_key(workspace), do: :erlang.crc32("barkpark.audit.chain:" <> workspace.id)

  defp await_seat_attempt(trace, pid, blocking_pid, deadline) do
    receive do
      {^trace, :insert_completed} -> :completed
    after
      0 ->
        %{rows: [[blockers]]} = Repo.query!("SELECT pg_blocking_pids($1::integer)", [pid])

        cond do
          blocking_pid in blockers ->
            :blocked

          System.monotonic_time(:millisecond) >= deadline ->
            :timeout

          true ->
            Process.sleep(10)
            await_seat_attempt(trace, pid, blocking_pid, deadline)
        end
    end
  end

  defp rollback_after(fun) do
    # Keep the real transactions and row locks while leaving the audit chains
    # untouched for the rest of the suite.
    {:error, {:finished, result}} = Repo.transaction(fn -> Repo.rollback({:finished, fun.()}) end)
    result
  end

  defp await_blocked_by(pid, blocking_pid, deadline) do
    %{rows: [[blockers]]} = Repo.query!("SELECT pg_blocking_pids($1::integer)", [pid])

    unless blocking_pid in blockers do
      assert System.monotonic_time(:millisecond) < deadline, "deprovision never waited for sync"
      Process.sleep(10)
      await_blocked_by(pid, blocking_pid, deadline)
    end
  end
end
