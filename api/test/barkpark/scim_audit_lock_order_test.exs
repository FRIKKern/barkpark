defmodule Barkpark.ScimAuditLockOrderTest do
  use ExUnit.Case, async: false

  import Barkpark.AccountsFixtures
  import Ecto.Query

  alias Barkpark.{Accounts, Audit, Repo, Scim, Sso, Tenancy, Unboxed}
  alias Barkpark.Accounts.Privacy
  alias Barkpark.Audit.Event
  alias Barkpark.Scim.Group
  alias Barkpark.Tenancy.{AccessRequests, Auth, Workspace, WorkspaceBundle}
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
        send(test, {trace, :completed})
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
        outcome = await_attempt(trace, seat_pid, deprovision_pid, deadline)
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

  test "account erasure and SCIM deprovision serialize on the same user's sessions" do
    {org, workspace, _outside, user} = setup_seats()
    {:ok, _token} = Accounts.create_user_session_token(user)
    parent = self()
    trace = {__MODULE__, make_ref()}
    supervisor = start_supervised!(Task.Supervisor)
    scim_pid = backend_pid()

    {result, erasure} =
      rollback_after(fn ->
        Audit.lock_chains!([nil, workspace.id])

        erasure =
          Task.Supervisor.async_nolink(supervisor, fn ->
            :ok = Sandbox.checkout(Repo, sandbox: false)
            pid = backend_pid()
            send(parent, {trace, :erase_backend, pid})

            trace_queries(trace, fn query, _params ->
              if query =~ ~s(DELETE FROM "user_sessions") do
                send(parent, {trace, :sessions_deleted})
                await_erasure_release(trace, scim_pid, pid, deadline())
              end
            end)

            try do
              rollback_after(fn -> Privacy.erase_subject(user) end)
            after
              :telemetry.detach(trace)
            end
          end)

        assert_receive {^trace, :erase_backend, erase_pid}, 5_000
        assert erase_pid != scim_pid
        await_erasure_release(trace, erase_pid, scim_pid, deadline())
        {Scim.deprovision_user(org, user), erasure}
      end)

    send(erasure.pid, {trace, :scim_finished})
    assert {:ok, %{sessions_revoked: 1}} = result
    assert {:ok, %{sessions_deleted: 1}} = Task.await(erasure, 10_000)
  end

  test "an in-flight group update cannot write a seat after the workspace transfers" do
    {org, workspace, _outside, user} = setup_seats()

    group =
      Repo.insert!(%Group{organization_id: org.id, display_name: "Admins", role_name: "admin"})

    result =
      during_workspace_transfer(workspace, fn ->
        result = Scim.replace_group_members(org, group, [user.id])
        {result, Auth.membership(user, workspace.id).role, role_changes(workspace, user)}
      end)

    assert {{:ok, %{added: 0, removed: 0, unmatched: [user.id]}}, "member", 0} == result
  end

  test "OIDC sync skips a workspace transferred while it waits for the audit lock" do
    {org, workspace, staying, user} = setup_seats()
    assert {:ok, _} = Tenancy.assign_workspace_to_organization(staying, org.id)
    assert {:ok, _} = Auth.create_membership(staying.id, user.id, "member", "user")

    result =
      during_workspace_transfer(workspace, fn ->
        count = Sso.set_org_member_role(org.id, user.id, "admin")

        {count, Auth.membership(user, workspace.id).role, Auth.membership(user, staying.id).role,
         role_changes(workspace, user), role_changes(staying, user)}
      end)

    assert {1, "member", "admin", 0, 1} = result
  end

  test "SCIM hard deprovision preserves the user and seat when a workspace transfers" do
    {org, workspace, staying, user} = setup_seats()
    assert {:ok, _} = Tenancy.assign_workspace_to_organization(staying, org.id)
    assert {:ok, _} = Auth.create_membership(staying.id, user.id, "member", "user")

    result =
      during_workspace_transfer(workspace, fn ->
        result = Scim.deprovision_user(org, user, hard: true)

        {result, Accounts.get_user(user.id), Auth.membership(user, workspace.id),
         Auth.membership(user, staying.id)}
      end)

    assert {{:ok, %{hard: false, hard_requested: true, memberships_dropped: 1}}, %{id: user_id},
            %{role: "member"}, nil} = result

    assert user_id == user.id
  end

  test "an unconfined restore racing hard deprovision cannot recreate a deleted user's seat" do
    {org, _workspace, outside, user} = setup_seats()
    survivor = register_user("#{outside.slug}-survivor@example.com")
    on_exit(fn -> Unboxed.run(Repo, fn -> Repo.delete!(survivor) end) end)

    {:ok, seat} = Auth.create_membership(outside.id, user.id, "member", "user")
    {:ok, valid_seat} = Auth.create_membership(outside.id, survivor.id, "member", "user")
    {:ok, bundle} = WorkspaceBundle.export(outside.id)
    Repo.delete!(seat)
    Repo.delete!(valid_seat)

    parent = self()
    supervisor = start_supervised!(Task.Supervisor)
    deprovision_pid = backend_pid()

    {:ok, restore} =
      Repo.transaction(fn ->
        assert {:ok, %{hard: true}} = Scim.deprovision_user(org, user, hard: true)

        restore =
          Task.Supervisor.async_nolink(supervisor, fn ->
            :ok = Sandbox.checkout(Repo, sandbox: false)
            send(parent, {:restore_backend, backend_pid()})
            WorkspaceBundle.import_bundle(bundle, mode: :merge)
          end)

        assert_receive {:restore_backend, restore_pid}, 5_000
        assert restore_pid != deprovision_pid
        await_blocked_by(restore_pid, deprovision_pid, deadline())
        restore
      end)

    assert {:ok, stats} = Task.await(restore, 30_000)
    refute Accounts.get_user(user.id)
    refute Auth.membership(user, outside.id)
    assert Auth.membership(survivor, outside.id).id == valid_seat.id
    assert stats.tables["workspace_memberships"] == 1
  end

  test "a restore that locks users first finishes before hard deprovision checks seats" do
    {org, _workspace, outside, user} = setup_seats()
    {:ok, seat} = Auth.create_membership(outside.id, user.id, "member", "user")
    {:ok, bundle} = WorkspaceBundle.export(outside.id)
    Repo.delete!(seat)

    parent = self()
    trace = {__MODULE__, make_ref()}
    supervisor = start_supervised!(Task.Supervisor)
    restore_pid = backend_pid()

    deprovision =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Unboxed.run(Repo, fn ->
          send(parent, {trace, :deprovision_backend, backend_pid()})
          assert_receive {^trace, :deprovision}, 5_000

          Scim.deprovision_user(org, user, hard: true)
        end)
      end)

    assert_receive {^trace, :deprovision_backend, deprovision_pid}, 5_000
    assert deprovision_pid != restore_pid

    trace_queries(trace, fn query, _params ->
      if query =~ "WITH locked_users AS MATERIALIZED" and Process.get(trace) == nil do
        Process.put(trace, true)
        send(deprovision.pid, {trace, :deprovision})
        await_blocked_by(deprovision_pid, restore_pid, deadline())
        send(parent, {trace, :blocked})
      end
    end)

    try do
      assert {:ok, %{attempts: 1}} = WorkspaceBundle.import_bundle(bundle, mode: :merge)
    after
      :telemetry.detach(trace)
      Process.delete(trace)
    end

    assert_received {^trace, :blocked}
    assert {:ok, %{hard: false, memberships_dropped: 1}} = Task.await(deprovision, 10_000)
    assert Accounts.get_user(user.id)
    assert Auth.membership(user, outside.id).id == seat.id
  end

  test "a fresh access request waits for restore on users before writing the request" do
    {workspace, user} = setup_access_request_workspace()
    {:ok, bundle} = WorkspaceBundle.export(workspace.id)

    {restore, request} =
      Unboxed.run(Repo, fn ->
        assert AccessRequests.list_for_user(user.id) == []

        race_after_query(
          &(&1 == "LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE"),
          [["RowShareLock"]],
          fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end,
          fn -> AccessRequests.request(user, workspace.slug, nil) end
        )
      end)

    assert {:ok, %{attempts: 1, access_requests_left_out: 0}} = restore
    assert {:ok, %{status: "pending", workspace: slug}} = request
    assert slug == workspace.slug
  end

  test "SCIM group sync can write a seat while restore holds users" do
    {org, workspace, outside, user} = setup_seats()

    group =
      Repo.insert!(%Group{organization_id: org.id, display_name: "Admins", role_name: "admin"})

    {:ok, bundle} = WorkspaceBundle.export(outside.id)

    {restore, sync} =
      race_after_query(
        &(&1 == "LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE"),
        :completed,
        fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end,
        fn -> Scim.add_group_member(org, group, user.id) end
      )

    assert {:ok, %{attempts: 1}} = restore
    assert {:ok, 1} = sync
    assert Auth.membership(user, workspace.id).role == "admin"
  end

  test "restore holding users finishes before a seat request is approved" do
    {workspace, user} = setup_access_request_workspace()
    {:ok, %{id: request_id}} = AccessRequests.request(user, workspace.slug, nil)
    {:ok, bundle} = WorkspaceBundle.export(workspace.id)

    {restore, approval} =
      race_after_query(
        &(&1 == "LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE"),
        [["RowExclusiveLock"]],
        fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end,
        fn -> AccessRequests.approve(workspace.id, request_id, "member", nil) end
      )

    assert {:ok, %{attempts: 1, access_requests_left_out: 1}} = restore
    assert {:ok, %{access_request: %{status: "approved"}}} = approval
    assert Auth.membership(user, workspace.id).role == "member"
  end

  test "approval holding the pending role request finishes before restore locks users" do
    {workspace, user} = setup_access_request_workspace()
    {:ok, bundle} = WorkspaceBundle.export(workspace.id)
    {:ok, _} = Auth.create_membership(workspace.id, user.id, "member", "user")
    {:ok, %{id: request_id}} = AccessRequests.request(user, workspace.slug, nil, "admin")

    {approval, restore} =
      race_after_query(
        &(&1 =~ ~s(FROM "workspace_access_requests") and &1 =~ "FOR UPDATE"),
        [["AccessExclusiveLock"]],
        fn -> AccessRequests.approve(workspace.id, request_id, nil, nil) end,
        fn -> WorkspaceBundle.import_bundle(bundle, mode: :merge) end
      )

    assert {:ok, %{access_request: %{status: "approved"}, member: %{role: "admin"}}} = approval
    assert {:ok, %{attempts: 1}} = restore
    assert Auth.membership(user, workspace.id).role == "admin"
    assert role_changes(workspace, user) == 1
  end

  defp setup_access_request_workspace do
    Barkpark.DeletedWorkspaceResidue.purge_on_exit()
    :ok = Sandbox.checkout(Repo, sandbox: false)
    slug = "access-request-race-#{System.unique_integer([:positive])}"
    {:ok, workspace} = Tenancy.create_workspace(%{slug: slug, name: slug})
    user = register_user("#{slug}@example.com")

    on_exit(fn ->
      Unboxed.run(Repo, fn ->
        {:ok, _} = Tenancy.delete_workspace(workspace)
        Repo.delete!(user)
      end)
    end)

    {workspace, user}
  end

  defp race_after_query(query_matches?, expected_wait, first, second) do
    parent = self()
    trace = {__MODULE__, make_ref()}
    supervisor = start_supervised!(Task.Supervisor)
    first_pid = backend_pid()

    contender =
      Task.Supervisor.async_nolink(supervisor, fn ->
        Unboxed.run(Repo, fn ->
          send(parent, {trace, :backend, backend_pid()})
          assert_receive {^trace, :start}, 5_000
          result = second.()
          send(parent, {trace, :completed})
          result
        end)
      end)

    assert_receive {^trace, :backend, second_pid}, 5_000
    assert first_pid != second_pid

    trace_queries(trace, fn query, _params ->
      if query_matches?.(query) and Process.get(trace) == nil do
        Process.put(trace, true)
        send(contender.pid, {trace, :start})

        wait =
          case await_attempt(trace, second_pid, first_pid, deadline()) do
            :blocked -> restore_race_lock_modes(second_pid)
            outcome -> outcome
          end

        send(parent, {trace, :wait, wait})
      end
    end)

    first_result =
      try do
        first.()
      after
        :telemetry.detach(trace)
        Process.delete(trace)
      end

    second_result = Task.await(contender, 30_000)
    assert_received {^trace, :wait, ^expected_wait}
    {first_result, second_result}
  end

  defp restore_race_lock_modes(pid) do
    # A foreign key check or roster email lookup can also wait on users
    # after taking a write lock that blocks restore.
    %{rows: modes} =
      Repo.query!(
        """
        SELECT mode FROM pg_locks
        WHERE pid = $1
          AND ((relation = 'public.users'::regclass AND NOT granted)
            OR (relation IN ('public.workspace_access_requests'::regclass,
                             'public.workspace_memberships'::regclass)
              AND granted AND mode = 'RowExclusiveLock'))
        ORDER BY mode
        """,
        [pid]
      )

    modes
  end

  defp during_workspace_transfer(workspace, operation) do
    slug = workspace.slug <> "-destination"
    {:ok, destination} = Tenancy.create_organization(%{slug: slug, name: slug})
    on_exit(fn -> Unboxed.run(Repo, fn -> Repo.delete!(destination) end) end)

    parent = self()
    supervisor = start_supervised!(Task.Supervisor)
    transfer_pid = backend_pid()

    {:ok, task} =
      Repo.transaction(fn ->
        Audit.lock_chains!([nil, workspace.id])

        task =
          Task.Supervisor.async_nolink(supervisor, fn ->
            Unboxed.run(Repo, fn ->
              send(parent, {:operation_backend, backend_pid()})
              rollback_after(operation)
            end)
          end)

        assert_receive {:operation_backend, pid}, 5_000
        assert pid != transfer_pid
        await_blocked_by(pid, transfer_pid, deadline())
        assert {:ok, _} = Tenancy.assign_workspace_to_organization(workspace, destination.id)
        task
      end)

    assert Repo.get!(Workspace, workspace.id).organization_id == destination.id
    Task.await(task, 10_000)
  end

  defp role_changes(workspace, user) do
    Repo.aggregate(
      from(e in Event,
        where:
          e.workspace_id == ^workspace.id and e.action == "role_changed" and e.subject == ^user.id
      ),
      :count
    )
  end

  defp await_erasure_release(trace, pid, blocker, deadline) do
    receive do
      {^trace, phase} when phase in [:sessions_deleted, :scim_finished] -> :ok
    after
      0 ->
        unless blocker in blocking_pids(pid) do
          assert System.monotonic_time(:millisecond) < deadline,
                 "expected session or audit lock wait"

          Process.sleep(10)
          await_erasure_release(trace, pid, blocker, deadline)
        end
    end
  end

  defp backend_pid do
    %{rows: [[pid]]} = Repo.query!("SELECT pg_backend_pid()")
    pid
  end

  defp deadline, do: System.monotonic_time(:millisecond) + 5_000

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

  defp await_attempt(trace, pid, blocking_pid, deadline) do
    receive do
      {^trace, :completed} -> :completed
    after
      0 ->
        cond do
          blocking_pid in blocking_pids(pid) ->
            :blocked

          System.monotonic_time(:millisecond) >= deadline ->
            :timeout

          true ->
            Process.sleep(10)
            await_attempt(trace, pid, blocking_pid, deadline)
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
    unless blocking_pid in blocking_pids(pid) do
      assert System.monotonic_time(:millisecond) < deadline, "expected database lock wait"
      Process.sleep(10)
      await_blocked_by(pid, blocking_pid, deadline)
    end
  end

  defp blocking_pids(pid) do
    %{rows: [[blockers]]} = Repo.query!("SELECT pg_blocking_pids($1::integer)", [pid])
    blockers
  end
end
