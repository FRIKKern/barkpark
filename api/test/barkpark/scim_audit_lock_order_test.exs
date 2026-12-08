defmodule Barkpark.ScimAuditLockOrderTest do
  use ExUnit.Case, async: false

  import Barkpark.AccountsFixtures

  alias Barkpark.{Audit, Repo, Scim, Tenancy}
  alias Barkpark.Scim.Group
  alias Barkpark.Tenancy.Auth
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
