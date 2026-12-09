defmodule BarkparkWeb.Studio.DeskTasksCreateQuotaTest do
  use ExUnit.Case, async: false

  import BarkparkWeb.ConnCase, only: [scoped_conn: 0]
  import Ecto.Query, only: [from: 2]
  import Phoenix.ConnTest
  import Plug.Conn, only: [get_resp_header: 2, put_req_header: 3]

  alias Barkpark.{Auth, Idempotency, Repo, Tenancy, TenancyFixtures, Unboxed}
  alias Barkpark.Content.Document
  alias Barkpark.Repo.IdempotencyStore.Key
  alias Barkpark.Tenancy.Quota
  alias BarkparkWeb.Studio.Desk.TaskCreate
  alias Ecto.Adapters.SQL.Sandbox

  @endpoint BarkparkWeb.Endpoint

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    workspace = TenancyFixtures.create_workspace!()

    on_exit(fn ->
      Unboxed.run(fn -> assert {:ok, _} = Tenancy.delete_workspace(workspace) end)
    end)

    project = TenancyFixtures.create_project!(workspace)
    dataset = workspace.slug
    {:ok, _} = Tenancy.get_or_create_dataset(project, dataset)
    Barkpark.LabelFixtures.register_tags!(dataset, ["quota-task"])
    {:ok, workspace} = Quota.set_quota(workspace, Quota.usage(workspace.id) + 1)

    raw = Ecto.UUID.generate()
    {:ok, token} = Auth.create_token(raw, "quota test", dataset, ~w(read write), workspace.id)

    on_exit(fn ->
      Unboxed.run(fn -> Repo.delete!(token) end)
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
        &park_writer/4,
        {parent, barrier}
      )

    on_exit(fn -> :telemetry.detach(barrier) end)

    %{authz: authz, barrier: barrier, dataset: dataset, project: project, raw: raw, ws: workspace}
  end

  test "two Desk creates admitted for the last document slot commit only one task", c do
    writers =
      for {title, description} <- [
            {"Repair bicycle", "Replace worn bearings and tune both derailleurs."},
            {"Purchase groceries", "Find enough celery, onions and potatoes for soup."}
          ] do
        writer(c.barrier, fn ->
          TaskCreate.file(desk_params(title, description), c.dataset, c.authz)
        end)
      end

    assert_both_at_last_slot(c, writers)
    Enum.each(writers, &send(&1.pid, c.barrier))

    results = Task.await_many(writers, 20_000)
    assert [{:error, refusal}, {:ok, id}] = Enum.sort(results)

    assert refusal ==
             "This workspace has reached its document quota. Delete documents or ask an admin to raise it."

    assert_only_task(c.ws, id)
  end

  test "the mutate API rolls back when a concurrent Desk create fills the last slot", c do
    path = "/w/#{c.ws.slug}/p/#{c.project.slug}/v1/data/mutate/#{c.dataset}"
    key = Ecto.UUID.generate()
    hash = Idempotency.hash_key(key, c.authz.api_token.id, "POST", path)

    on_exit(fn ->
      Unboxed.run(fn -> Repo.delete_all(from(k in Key, where: k.key_hash == ^hash)) end)
    end)

    api =
      writer(c.barrier, fn ->
        Process.put({c.barrier, :park_after_insert}, true)

        scoped_conn()
        |> put_req_header("authorization", "Bearer " <> c.raw)
        |> put_req_header("content-type", "application/json")
        |> put_req_header("idempotency-key", key)
        |> post(
          path,
          Jason.encode!(%{
            "mutations" => [
              %{
                "create" => %{
                  "_type" => "task",
                  "title" => "Purchase groceries",
                  "content" => %{
                    "kind" => "task",
                    "lifecycle_status" => "open",
                    "description" => "Find enough celery, onions and potatoes for soup.",
                    "tags" => [quota_tag(80)]
                  }
                }
              }
            ]
          })
        )
      end)

    desk =
      writer(c.barrier, fn ->
        params = desk_params("Repair bicycle", "Replace worn bearings and tune both derailleurs.")
        TaskCreate.file(params, c.dataset, c.authz)
      end)

    assert_both_at_last_slot(c, [api, desk])

    # Let Desk commit while the API's draft exists in its open transaction.
    %{pid: api_pid} = api
    barrier = c.barrier
    send(api_pid, barrier)
    assert_receive {^barrier, ^api_pid, :inserted}, 10_000
    send(desk.pid, barrier)
    assert {:ok, id} = Task.await(desk, 10_000)
    send(api_pid, barrier)
    response = Task.await(api, 10_000)
    [request_id] = get_resp_header(response, "x-request-id")

    assert json_response(response, 402) == %{
             "error" => %{
               "code" => "quota_exceeded",
               "message" => "workspace write quota exceeded",
               "hint" =>
                 "This workspace has reached its write quota (details.quota). Remove documents to free capacity, or raise the workspace's quota.",
               "details" => %{"quota" => c.ws.quota},
               "request_id" => request_id
             }
           }

    refute Repo.get(Key, hash)
    assert_only_task(c.ws, id)
  end

  defp desk_params(title, description) do
    %{"title" => title, "description" => description, "tags" => %{"0" => quota_tag("80")}}
  end

  defp quota_tag(strength) do
    %{
      "tag" => "quota-task",
      "strength" => strength,
      "rationale" => "Uses the last document slot."
    }
  end

  defp writer(barrier, write) do
    Task.async(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)
      %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
      Process.put(barrier, backend)
      write.()
    end)
  end

  defp assert_both_at_last_slot(%{barrier: barrier, ws: workspace}, writers) do
    backends =
      for %{pid: pid} <- writers do
        assert_receive {^barrier, ^pid, backend, usage}, 10_000
        assert usage == workspace.quota - 1
        backend
      end

    assert Enum.uniq(backends) == backends
  end

  defp assert_only_task(workspace, id) do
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
  defp park_writer(
         _event,
         _measurements,
         %{source: "documents", query: "SELECT count(" <> _, result: {:ok, %{rows: [[usage]]}}},
         {parent, barrier}
       ) do
    if backend = Process.delete(barrier) do
      send(parent, {barrier, self(), backend, usage})
      await_release(barrier)
    end
  end

  defp park_writer(
         _event,
         _measurements,
         %{source: "documents", query: "INSERT INTO \"documents\"" <> _, result: {:ok, _}},
         {parent, barrier}
       ) do
    if Process.delete({barrier, :park_after_insert}) do
      send(parent, {barrier, self(), :inserted})
      await_release(barrier)
    end
  end

  defp park_writer(_event, _measurements, _meta, _config), do: :ok

  defp await_release(barrier) do
    receive do
      ^barrier -> :ok
    after
      15_000 -> exit(:quota_barrier_timeout)
    end
  end
end
