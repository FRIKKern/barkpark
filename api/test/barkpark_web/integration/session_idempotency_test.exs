defmodule BarkparkWeb.Integration.SessionIdempotencyTest do
  use BarkparkWeb.ConnCase, async: false

  import Barkpark.TenancyFixtures
  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Accounts, Auth, Content, Idempotency, Repo, Tenancy}
  alias Barkpark.Content.Document
  alias Barkpark.Repo.IdempotencyStore.Key

  setup do
    workspace = create_workspace!()
    project = create_project!(workspace)
    path = route(workspace, project, "production")
    user = member(workspace)
    key = Ecto.UUID.generate()

    %{
      workspace: workspace,
      project: project,
      path: path,
      user: user,
      key: key,
      browser: browser(user, key),
      body: create_body(key)
    }
  end

  test "a verified cookie writes once, including across a new login for the same account", ctx do
    first = post(ctx.browser, ctx.path, ctx.body)
    assert first.status == 200, first.resp_body
    refute first.assigns[:api_token]
    assert get_resp_header(first, "idempotency-replay") == []

    retry = post(browser(ctx.user, ctx.key), ctx.path, ctx.body)
    assert_replay(first, retry)
    assert count(ctx.key) == 1
  end

  test "only the original response sends cookies, even when it sets several", ctx do
    cookies = [{"set-cookie", "first=1"}, {"set-cookie", "second=2"}]
    first = post(prepend_resp_headers(ctx.browser, cookies), ctx.path, ctx.body)
    assert first.status == 200
    assert "first=1" in get_resp_header(first, "set-cookie")
    assert "second=2" in get_resp_header(first, "set-cookie")

    retry = post(browser(ctx.user, ctx.key), ctx.path, ctx.body)
    assert_replay(first, retry)
    refute "first=1" in get_resp_header(retry, "set-cookie")
    refute "second=2" in get_resp_header(retry, "set-cookie")
  end

  test "CSRF, quota and membership gates still run before replay", ctx do
    assert post(ctx.browser, ctx.path, ctx.body).status == 200

    denied = post(delete_req_header(ctx.browser, "x-requested-with"), ctx.path, ctx.body)
    assert json_response(denied, 403)["error"]["code"] == "csrf_required"
    assert get_resp_header(denied, "idempotency-replay") == []

    suspended = Repo.update!(Ecto.Changeset.change(ctx.workspace, suspended: true))
    blocked = post(ctx.browser, ctx.path, ctx.body)
    assert Jason.decode!(blocked.resp_body)["error"]["code"] == "workspace_suspended"
    assert get_resp_header(blocked, "idempotency-replay") == []
    Repo.update!(Ecto.Changeset.change(suspended, suspended: false))

    Repo.delete!(Tenancy.Auth.membership(ctx.user, ctx.workspace.id))
    revoked = post(ctx.browser, ctx.path, ctx.body)
    assert revoked.status == 403
    assert get_resp_header(revoked, "idempotency-replay") == []
    assert count(ctx.key) == 1
  end

  test "one key is independent across users, a same-ID token, projects, datasets and workspaces",
       ctx do
    other = member(ctx.workspace)
    another = create_workspace!()
    {:ok, _} = Tenancy.Auth.create_membership(another.id, ctx.user.id, "member", "user")
    raw = Ecto.UUID.generate()

    {:ok, token} =
      Auth.create_token(raw, "same-id", "production", ["read", "write"], ctx.workspace.id,
        id: ctx.user.id
      )

    assert token.id == ctx.user.id
    bearer = request(ctx.key) |> put_req_header("authorization", "Bearer " <> raw)

    requests = [
      {ctx.browser, ctx.path},
      {browser(other, ctx.key), ctx.path},
      {bearer, ctx.path},
      {ctx.browser, route(ctx.workspace, create_project!(ctx.workspace), "production")},
      {ctx.browser, route(ctx.workspace, ctx.project, "staging")},
      {ctx.browser, route(another, create_project!(another, ctx.project.slug), "production")}
    ]

    for {conn, path} <- requests do
      first = post(conn, path, ctx.body)
      assert first.status == 200, first.resp_body
      assert get_resp_header(first, "idempotency-replay") == []
      assert_replay(first, post(conn, path, ctx.body))
    end

    assert count(ctx.key) == length(requests)
  end

  test "a duplicate in flight gets 409 and only the winner creates a document", ctx do
    winner = pause_request(ctx, :insert)
    duplicate = post(ctx.browser, ctx.path, ctx.body)
    first = resume_request(winner)
    assert json_response(duplicate, 409)["error"]["code"] == "idempotency_key_in_use"
    assert first.status == 200, first.resp_body
    assert_replay(first, post(ctx.browser, ctx.path, ctx.body))
    assert count(ctx.key) == 1
  end

  test "a writer whose lease was reclaimed rolls back while the new owner is pending", ctx do
    original = pause_request(ctx, :insert)
    expire_leases()
    owner = pause_request(ctx, :reclaim)

    stale = resume_request(original)
    assert json_response(stale, 409)["error"]["code"] == "idempotency_key_in_use"
    assert count(ctx.key) == 0
    first = resume_request(owner)
    assert first.status == 200, first.resp_body
    assert_replay(first, post(ctx.browser, ctx.path, ctx.body))
    assert count(ctx.key) == 1
  end

  test "a late success cannot replace a committed fault that a retry already replayed", ctx do
    original = pause_request(ctx, :commit)
    expire_leases()
    fault = post(ctx.browser, ctx.path, ctx.body)
    assert fault.status == 500
    assert get_resp_header(fault, "idempotency-committed") == ["true"]
    assert get_resp_header(fault, "idempotency-replay") == ["true"]

    assert resume_request(original).status == 200
    retry = post(ctx.browser, ctx.path, ctx.body)
    assert_replay(fault, retry)
    assert get_resp_header(retry, "idempotency-committed") == ["true"]
    assert count(ctx.key) == 1
  end

  # Expire the lease without modifying the ownership timestamp.
  defp expire_leases do
    prev = Application.get_env(:barkpark, :idempotency, [])
    on_exit(fn -> Application.put_env(:barkpark, :idempotency, prev) end)
    Application.put_env(:barkpark, :idempotency, Keyword.put(prev, :pending_ttl_seconds, 0))
  end

  defp pause_request(ctx, stage) do
    parent = self()
    barrier = make_ref()

    event =
      if stage == :commit,
        do: [:barkpark, :idempotency, :marked_committed],
        else: [:barkpark, :repo, :query]

    on_exit(fn -> :telemetry.detach(barrier) end)

    task =
      Task.async(fn ->
        :ok =
          :telemetry.attach(
            barrier,
            event,
            &__MODULE__.pause_at/4,
            {self(), parent, barrier, stage}
          )

        try do
          post(ctx.browser, ctx.path, ctx.body)
        after
          :telemetry.detach(barrier)
        end
      end)

    assert_receive {:paused, ^barrier}, 5_000
    {task, barrier}
  end

  defp resume_request({task, barrier}) do
    send(task.pid, barrier)
    Task.await(task)
  end

  def pause_at(_, _, meta, {pid, parent, barrier, stage}) when pid == self() do
    case {stage, meta} do
      {:insert, %{query: ~s(INSERT INTO "idempotency_keys") <> _}} -> pause(parent, barrier)
      {:reclaim, %{query: ~s(UPDATE "idempotency_keys") <> _}} -> pause(parent, barrier)
      {:commit, _} -> Repo.after_commit(fn -> pause(parent, barrier) end)
      _ -> :ok
    end
  end

  def pause_at(_, _, _, _), do: :ok

  defp pause(parent, barrier) do
    :telemetry.detach(barrier)
    send(parent, {:paused, barrier})

    receive do
      ^barrier -> :ok
    after
      10_000 -> :timeout
    end
  end

  test "changed body or query gets 422 without replacing the original receipt", ctx do
    first = post(ctx.browser, ctx.path, ctx.body)
    assert first.status == 200, first.resp_body
    changed = Ecto.UUID.generate()

    for {path, body} <- [{ctx.path, create_body(changed)}, {ctx.path <> "?dryRun=true", ctx.body}] do
      refused = post(ctx.browser, path, body)
      assert json_response(refused, 422)["error"]["code"] == "idempotency_key_reused"
      assert get_resp_header(refused, "idempotency-replay") == []
    end

    assert_replay(first, post(ctx.browser, ctx.path, ctx.body))
    assert count(changed) == 0
    assert count(ctx.key) == 1
  end

  test "a post-commit fault replays the persisted response in a new request process", ctx do
    Application.put_env(:barkpark, :writer_fault, {:after_commit, RuntimeError, "after commit"})
    on_exit(fn -> Application.delete_env(:barkpark, :writer_fault) end)

    {500, headers, body} =
      Task.async(fn ->
        assert_error_sent(500, fn -> post(ctx.browser, ctx.path, ctx.body) end)
      end)
      |> Task.await()

    Application.delete_env(:barkpark, :writer_fault)
    assert {"idempotency-committed", "true"} in headers
    identity = {:user, ctx.user.id, ctx.workspace.id, ctx.project.id, "production"}
    hash = Idempotency.hash_key(ctx.key, identity, "POST", ctx.path)
    assert %Key{state: "completed", status_code: 500, response_body: ^body} = Repo.get!(Key, hash)

    retry = post(browser(ctx.user, ctx.key), ctx.path, ctx.body)
    assert retry.status == 500
    assert retry.resp_body == body
    assert get_resp_header(retry, "idempotency-committed") == ["true"]
    assert get_resp_header(retry, "idempotency-replay") == ["true"]
    assert count(ctx.key) == 1
  end

  test "process loss between commit and send leaves a durable fault, never a second write", ctx do
    probe = make_ref()
    on_exit(fn -> :telemetry.detach(probe) end)

    {pid, monitor} =
      spawn_monitor(fn ->
        :ok =
          :telemetry.attach(
            probe,
            [:barkpark, :idempotency, :marked_committed],
            &__MODULE__.stop_after_commit/4,
            self()
          )

        post(ctx.browser, ctx.path, ctx.body)
      end)

    assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 5_000
    assert count(ctx.key) == 1
    identity = {:user, ctx.user.id, ctx.workspace.id, ctx.project.id, "production"}
    hash = Idempotency.hash_key(ctx.key, identity, "POST", ctx.path)
    assert %Key{state: "committed", response_body: body} = Repo.get!(Key, hash)
    assert post(ctx.browser, ctx.path, ctx.body).status == 409

    Repo.update_all(from(row in Key, where: row.key_hash == ^hash),
      set: [inserted_at: DateTime.add(DateTime.utc_now(), -3600, :second)]
    )

    retry = post(ctx.browser, ctx.path, ctx.body)
    assert retry.status == 500
    assert retry.resp_body == body
    assert get_resp_header(retry, "idempotency-committed") == ["true"]
    assert get_resp_header(retry, "idempotency-replay") == ["true"]
    assert count(ctx.key) == 1
  end

  def stop_after_commit(_, _, _, pid) when pid == self(),
    do: Repo.after_commit(fn -> Process.exit(self(), :kill) end)

  def stop_after_commit(_, _, _, _), do: :ok

  defp route(workspace, project, dataset) do
    {:ok, _} =
      Content.upsert_schema(
        %{"name" => "post", "title" => "Post", "visibility" => "public", "fields" => []},
        dataset,
        workspace_id: workspace.id,
        project_id: project.id
      )

    "/w/#{workspace.slug}/p/#{project.slug}/v1/data/mutate/#{dataset}"
  end

  defp member(workspace) do
    {:ok, user} =
      Accounts.register_user(%{
        email: "#{Ecto.UUID.generate()}@example.com",
        password: "correct-horse-battery"
      })

    {:ok, _} = Tenancy.Auth.create_membership(workspace.id, user.id, "member", "user")
    user
  end

  defp browser(user, key) do
    {:ok, session} = Accounts.create_user_session_token(user)

    request(key)
    |> Plug.Test.init_test_session(%{"user_session" => session})
    |> put_req_header("x-requested-with", "bp-studio")
  end

  defp request(key) do
    scoped_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("idempotency-key", key)
  end

  defp create_body(title),
    do: Jason.encode!(%{mutations: [%{create: %{_type: "post", title: title}}]})

  defp count(title), do: Repo.aggregate(from(doc in Document, where: doc.title == ^title), :count)

  defp assert_replay(first, retry) do
    assert retry.status == first.status
    assert retry.resp_body == first.resp_body
    assert get_resp_header(retry, "idempotency-replay") == ["true"]
  end
end
