defmodule BarkparkWeb.Studio.DeskTasksCreateQuotaTest do
  use ExUnit.Case, async: false

  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Auth, Repo, Tenancy, TenancyFixtures}
  alias Barkpark.Content.Document
  alias Barkpark.Tenancy.Quota
  alias BarkparkWeb.Studio.Desk.TaskCreate
  alias Ecto.Adapters.SQL.Sandbox

  test "two Desk creates admitted for the last document slot commit only one task" do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    workspace = TenancyFixtures.create_workspace!()

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      assert {:ok, _} = Tenancy.delete_workspace(workspace)
    end)

    project = TenancyFixtures.create_project!(workspace)
    dataset = workspace.slug
    {:ok, _} = Tenancy.get_or_create_dataset(project, dataset)
    Barkpark.LabelFixtures.register_tags!(dataset, ["quota-task"])
    {:ok, workspace} = Quota.set_quota(workspace, Quota.usage(workspace.id) + 1)

    {:ok, token} =
      Auth.create_token(Ecto.UUID.generate(), "quota test", dataset, ~w(read write), workspace.id)

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      Repo.delete!(token)
    end)

    authz = %{
      api_token: token,
      current_workspace: workspace,
      current_project: project,
      dataset: dataset
    }

    parent = self()
    barrier = make_ref()

    :ok =
      :telemetry.attach(
        barrier,
        [:barkpark, :repo, :query],
        &park_after_count/4,
        {parent, barrier}
      )

    on_exit(fn -> :telemetry.detach(barrier) end)

    writers =
      for {title, description} <- [
            {"Repair bicycle", "Replace worn bearings and tune both derailleurs."},
            {"Purchase groceries", "Find enough celery, onions and potatoes for soup."}
          ] do
        Task.async(fn ->
          :ok = Sandbox.checkout(Repo, sandbox: false)
          %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
          Process.put(barrier, backend)

          params = %{
            "title" => title,
            "description" => description,
            "tags" => %{
              "0" => %{
                "tag" => "quota-task",
                "strength" => "80",
                "rationale" => "This task uses the last document slot."
              }
            }
          }

          TaskCreate.file(params, dataset, authz)
        end)
      end

    backends =
      for %{pid: pid} <- writers do
        assert_receive {^barrier, ^pid, backend, usage}, 10_000
        assert usage == workspace.quota - 1
        backend
      end

    assert Enum.uniq(backends) == backends
    Enum.each(writers, &send(&1.pid, barrier))

    results = Task.await_many(writers, 20_000)
    assert [{:error, refusal}, {:ok, id}] = Enum.sort(results)

    assert refusal ==
             "This workspace has reached its document quota. Delete documents or ask an admin to raise it."

    assert Quota.usage(workspace.id) == workspace.quota

    assert [{^id, "published"}] =
             Repo.all(
               from(d in Document,
                 where: d.workspace_id == ^workspace.id and d.type == "task",
                 select: {d.doc_id, d.status}
               )
             )
  end

  # Park each writer after the preflight count so both observe the last slot
  # before either can start its mutation. Only these two processes opt in.
  defp park_after_count(
         _event,
         _measurements,
         %{source: "documents", query: "SELECT count(" <> _, result: {:ok, %{rows: [[usage]]}}},
         {parent, barrier}
       ) do
    if backend = Process.delete(barrier) do
      send(parent, {barrier, self(), backend, usage})

      receive do
        ^barrier -> :ok
      after
        15_000 -> exit(:quota_barrier_timeout)
      end
    end
  end

  defp park_after_count(_event, _measurements, _meta, _config), do: :ok
end
