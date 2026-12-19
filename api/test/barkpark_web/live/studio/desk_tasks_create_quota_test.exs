defmodule BarkparkWeb.Studio.DeskTasksCreateQuotaTest do
  use ExUnit.Case, async: false

  import BarkparkWeb.ConnCase, only: [scoped_conn: 0]
  import Ecto.Query, only: [from: 2]
  import Phoenix.ConnTest
  import Plug.Conn, only: [get_resp_header: 2, put_req_header: 3]

  alias Barkpark.{Auth, Content, Idempotency, PluginEnv, Repo, Tenancy, TenancyFixtures, Unboxed}
  alias Barkpark.Content.Document
  alias Barkpark.Plugins.Indx.{IndexerWorker, Lifecycle}
  alias Barkpark.Plugins.OnixEdit.Bokbasen.PublishWorker
  alias Barkpark.Repo.IdempotencyStore.Key
  alias Barkpark.Tenancy.Quota
  alias BarkparkWeb.Studio.Desk.TaskCreate
  alias Ecto.Adapters.SQL.Sandbox

  @endpoint BarkparkWeb.Endpoint
  @bokbasen_env "BARKPARK_BOKBASEN_WORKSPACE_IDS"

  defmodule ApiIndexerHook do
    def lifecycle_hooks, do: %{after_save: [&after_save/1]}

    defp after_save(%{ctx: %{source: :api}} = payload) do
      # Give the hook its own connection so its Oban insert can survive an API rollback.
      :ok = Sandbox.checkout(Repo, sandbox: false)
      Lifecycle.enqueue_rebuild(payload)
    end

    defp after_save(_payload), do: :ok
  end

  defmodule ApiBokbasenHook do
    def lifecycle_hooks, do: %{after_publish: [&after_publish/1]}

    defp after_publish(payload) do
      # The dispatcher runs this hook in its own process. Give it a real checkout.
      Unboxed.run(fn ->
        Barkpark.Plugins.OnixEdit.Lifecycle.publish_to_bokbasen_if_book(payload)
      end)
    end
  end

  setup context do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    workspace = TenancyFixtures.create_workspace!()
    dataset = workspace.slug

    on_exit(fn ->
      Unboxed.run(fn ->
        assert {:ok, _} = Tenancy.delete_workspace(workspace)

        # The writers commit outside the sandbox, so their jobs need explicit cleanup.
        Repo.delete_all(
          from(j in Oban.Job,
            where:
              fragment("?->>'scope' = ? OR ?->>'dataset' = ?", j.args, ^dataset, j.args, ^dataset)
          )
        )
      end)
    end)

    project = TenancyFixtures.create_project!(workspace)
    {:ok, _} = Tenancy.get_or_create_dataset(project, dataset)
    Barkpark.LabelFixtures.register_tags!(dataset, ["quota-task"])
    usage = Quota.usage(workspace.id)
    {:ok, workspace} = Quota.set_quota(workspace, usage + Map.get(context, :quota_slots, 1))

    raw = Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "quota test", dataset, ~w(read write publish), workspace.id)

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

    %{
      authz: authz,
      barrier: barrier,
      dataset: dataset,
      project: project,
      raw: raw,
      usage: usage,
      ws: workspace
    }
  end

  test "two Desk creates admitted for the last document slot commit only one task", c do
    writers =
      for {title, description} <- [
            {"Repair bicycle", "Replace worn bearings and tune both derailleurs."},
            {"Purchase groceries", "Find enough celery, onions and potatoes for soup."}
          ] do
        {:ok, reviewed} = TaskCreate.review(desk_params(title, description), c.dataset, c.authz)
        writer(c.barrier, fn -> TaskCreate.file(reviewed, c.dataset, c.authz) end)
      end

    assert_admitted_together(c, writers)
    Enum.each(writers, &send(&1.pid, c.barrier))

    results = Task.await_many(writers, 20_000)
    assert [{:error, refusal}, {:ok, id}] = Enum.sort(results)

    assert refusal ==
             "This workspace has reached its document quota. Delete documents or ask an admin to raise it."

    assert_only_task(c.ws, id)
  end

  test "a quota-refused API batch runs no after_save hook and enqueues no INDX job", c do
    c = with_api_probe(c)
    {response, [id]} = race_api_against_desk(c, fn -> api_create(c, false) end)

    assert_quota_refused(response, c.ws.quota)
    refute Repo.get(Key, c.hash)
    assert_only_task(c.ws, id)
    assert Repo.all(indexer_jobs(c.ws.id)) == []
    refute_received {:api_after_save, _}
  end

  @tag quota_slots: 2
  test "a quota-refused publish batch leaves no Bokbasen job, and retry after raising quota enqueues one",
       c do
    c = with_api_request(c)
    :ok = PluginEnv.with_plugins([ApiBokbasenHook], c)

    prior = System.get_env(@bokbasen_env)
    System.put_env(@bokbasen_env, c.ws.id)

    on_exit(fn ->
      if prior, do: System.put_env(@bokbasen_env, prior), else: System.delete_env(@bokbasen_env)
    end)

    scope = [workspace_id: c.ws.id, project_id: c.project.id]

    assert {:ok, _} =
             Content.upsert_schema(%{"name" => "book", "title" => "Book"}, c.dataset, scope)

    book_id = "quota-book"

    attrs = %{"_id" => "drafts." <> book_id, "_type" => "book", "title" => "Quota book"}
    conn = scoped_conn() |> put_req_header("authorization", "Bearer " <> c.raw)

    op =
      BarkparkWeb.PublishReviewTestHelpers.approve(
        conn,
        c.path,
        %{"id" => book_id, "type" => "book"},
        attrs
      )

    mutations = [%{"create" => attrs}, %{"publish" => op}]

    # The API preflight counts both operations, so two Desk creates fill its two slots.
    publish = fn -> api_mutate(c, false, mutations) end
    {response, [_first, _second]} = race_api_against_desk(c, publish)

    assert_quota_refused(response, c.ws.quota)
    refute Repo.get(Key, c.hash)
    assert Quota.usage(c.ws.id) == c.ws.quota
    refute Repo.get_by(Document, workspace_id: c.ws.id, type: "book")

    jobs =
      from(j in Oban.Job,
        where:
          j.worker == ^Oban.Worker.to_string(PublishWorker) and
            fragment("?->>'dataset' = ?", j.args, ^c.dataset)
      )

    assert Repo.all(jobs) == []

    assert {:ok, _} = Quota.set_quota(c.ws, c.ws.quota + 2)

    assert %{"results" => [_, %{"operation" => "publish", "id" => ^book_id}]} =
             json_response(publish.(), 200)

    assert [%Oban.Job{args: %{"document_id" => ^book_id}}] = Repo.all(jobs)
  end

  test "dryRun rechecks quota when Desk fills the last slot after preflight", c do
    c = with_api_probe(c)
    {response, [id]} = race_api_against_desk(c, fn -> api_create(c, true) end)

    assert_quota_refused(response, c.ws.quota)
    refute Repo.get(Key, c.hash)
    assert_only_task(c.ws, id)
    assert Repo.all(indexer_jobs(c.ws.id)) == []
    refute_received {:api_after_save, _}
  end

  test "a committed API batch runs after_save once and enqueues an INDX job", c do
    c = with_api_probe(c)
    response = api_create(c, false)

    assert %{"results" => [%{"id" => id}]} = json_response(response, 200)
    assert Repo.get_by(Document, doc_id: id, workspace_id: c.ws.id)
    assert Repo.get(Key, c.hash)
    assert_received {:api_after_save, false}
    refute_received {:api_after_save, _}

    assert [%Oban.Job{args: %{"scope" => scope, "types" => ["task"]}}] =
             Repo.all(indexer_jobs(c.ws.id))

    assert scope == c.dataset
  end

  defp race_api_against_desk(c, mutate) do
    api =
      writer(c.barrier, fn ->
        Process.put({c.barrier, :park_after_insert}, true)
        mutate.()
      end)

    desk_creates = [
      {"Repair bicycle", "Replace worn bearings and tune both derailleurs."},
      {"Purchase groceries", "Find enough celery, onions and potatoes for soup."}
    ]

    desk_writers =
      for {title, description} <- Enum.take(desk_creates, c.ws.quota - c.usage) do
        {:ok, reviewed} = TaskCreate.review(desk_params(title, description), c.dataset, c.authz)
        writer(c.barrier, fn -> TaskCreate.file(reviewed, c.dataset, c.authz) end)
      end

    assert_admitted_together(c, [api | desk_writers])

    # Let Desk commit while the API's draft exists in its open transaction.
    %{pid: api_pid} = api
    barrier = c.barrier
    send(api_pid, barrier)
    assert_receive {^barrier, ^api_pid, :inserted}, 10_000

    ids =
      for desk <- desk_writers do
        send(desk.pid, barrier)
        assert {:ok, id} = Task.await(desk, 10_000)
        id
      end

    send(api_pid, barrier)
    {Task.await(api, 10_000), ids}
  end

  defp with_api_probe(c) do
    c = with_api_request(c)
    :ok = PluginEnv.with_plugins([ApiIndexerHook], c)

    parent = self()
    probe = make_ref()

    :ok =
      :telemetry.attach(
        probe,
        [:barkpark, :hooks, :after_save],
        fn _, _, _, _ ->
          if Process.get(probe), do: send(parent, {:api_after_save, Repo.in_transaction?()})
        end,
        nil
      )

    on_exit(fn -> :telemetry.detach(probe) end)

    Map.put(c, :probe, probe)
  end

  defp with_api_request(c) do
    path = "/w/#{c.ws.slug}/p/#{c.project.slug}/v1/data/mutate/#{c.dataset}"
    key = Ecto.UUID.generate()
    hash = Idempotency.hash_key(key, c.authz.api_token.id, "POST", path)

    on_exit(fn ->
      Unboxed.run(fn -> Repo.delete_all(from(k in Key, where: k.key_hash == ^hash)) end)
    end)

    Map.merge(c, %{path: path, key: key, hash: hash})
  end

  defp indexer_jobs(workspace_id) do
    from(j in Oban.Job,
      where:
        j.worker == ^Oban.Worker.to_string(IndexerWorker) and
          fragment("?->>'workspace_id' = ?", j.args, ^workspace_id)
    )
  end

  defp api_create(c, dry_run) do
    Process.put(c.probe, true)

    api_mutate(c, dry_run, [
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
    ])
  end

  defp api_mutate(c, dry_run, mutations) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> c.raw)
    |> put_req_header("content-type", "application/json")
    |> put_req_header("idempotency-key", c.key)
    |> post(c.path, Jason.encode!(%{"dryRun" => dry_run, "mutations" => mutations}))
  end

  defp assert_quota_refused(response, quota) do
    [request_id] = get_resp_header(response, "x-request-id")

    assert json_response(response, 402) == %{
             "error" => %{
               "code" => "quota_exceeded",
               "message" => "workspace write quota exceeded",
               "hint" =>
                 "This workspace has reached its write quota (details.quota). Remove documents to free capacity, or raise the workspace's quota.",
               "details" => %{"quota" => quota},
               "request_id" => request_id
             }
           }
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

  defp assert_admitted_together(%{barrier: barrier, usage: expected_usage}, writers) do
    backends =
      for %{pid: pid} <- writers do
        assert_receive {^barrier, ^pid, backend, usage}, 10_000
        assert usage == expected_usage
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

  # Park the opted-in writers after the preflight count so they all see the
  # same quota usage before any of them can start a mutation.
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
