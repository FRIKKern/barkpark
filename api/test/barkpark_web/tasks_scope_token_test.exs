defmodule BarkparkWeb.TasksScopeTokenTest do
  @moduledoc """
  The `tasks` permission (gh-36514): a `["read", "tasks"]` token runs the task
  verbs and writes nothing else.

  A fleet builder used to hold `["read", "write"]`. That token could also cancel
  or reopen any task row through `/v1/data/mutate` with `ifRevisionID`, and
  write any document in its workspace. `BarkparkWeb.Plugs.TasksScope` is the
  narrower credential; this file pins both halves of it:

    * the verbs work: claim (queue and by id), pulse, renew, stamp, close
      (release and beat, own-only, are in `tasks_scope_release_beat_test.exs`);
    * every other write is 403 and moves nothing, including the reader-arm and
      media writes a plain `read` token can still make;
    * `read` and `write` tokens answer exactly as before;
    * the writes only the clamp refuses (reader-arm comments on
      `/v1/data/mutate`): 403 for `tasks`, 200 for the `read` control, end to
      end and through each of the four token doors on its own;
    * routes are matched by route key, not path;
    * close is `done` only; `cancelled` and `blocked` need `write`;
    * the admin mint issues `["read", "tasks"]` and caps it at the caller;
    * a census: the verb list is exact, every other `:token_root` write refuses
      a `tasks` token, and every token door in `lib/` calls the clamp in its
      parsed code (a comment does not count) or refuses at mount.

  The Studio half (`/login`, LiveAuth, PaperViewer, Caps) is in
  `tasks_scope_studio_test.exs`.

  Assertions on refusals also re-read the store, so a gate that refused AFTER a
  write would still fail here.
  """

  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Repo, Tasks, TenancyFixtures}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Plugins.Registry
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.Plugs.{PluginRouteGuard, RequireToken, TasksScope}

  alias BarkparkWeb.Plugs.{
    OptionalSessionToken,
    OptionalToken,
    RequireBearerOrSessionToken
  }

  import BarkparkWeb.DeskCommentsFixtures, only: [desk_setup: 2, comment_schema!: 0]

  @dataset "production"
  @ctrl BarkparkWeb.TasksController
  @lib Path.expand("../../lib", __DIR__)

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]
    register_task_schemas!(scope)

    # All three bound to the SAME workspace with the membership `create_token`
    # writes, so the only variable is `permissions`.
    %{
      ws: ws,
      project: project,
      scope: scope,
      tasks: token!(["read", "tasks"], ws),
      read: token!(["read"], ws),
      write: token!(["read", "write"], ws)
    }
  end

  # ── The verbs work ────────────────────────────────────────────────────────

  describe "a [read, tasks] token runs the task flow" do
    test "claim -> pulse -> renew -> stamp -> close, every hop 200 and on the row",
         %{conn: conn, scope: scope, tasks: tasks} do
      task = open_task!(scope)
      id = task.doc_id

      claim = post!(conn, tasks, "/v1/tasks/#{id}/claim", %{worker_id: "builder"})
      assert claim.status == 200, claim.resp_body
      assert ok!(claim)["doc"]["claim"]["worker"] == "builder"

      pulse = post!(conn, tasks, "/v1/tasks/#{id}/pulse", %{worker_id: "builder", now: "halfway"})
      assert pulse.status == 200, pulse.resp_body
      epoch = ok!(pulse)["doc"]["claim"]["epoch"]
      assert is_integer(epoch)

      renew = post!(conn, tasks, "/v1/tasks/#{id}/renew", %{pr: 36_514})
      assert renew.status == 200, renew.resp_body
      assert ok!(renew)["doc"]["claim"]["lease_extension"]["pr"] == 36_514

      stamp =
        post!(conn, tasks, "/v1/tasks/#{id}/stamp", %{
          worker_id: "builder",
          observed_epoch: epoch,
          criterion: 0,
          criterion_text: "c1",
          met: true,
          evidence: "tasks_scope_token_test ran green"
        })

      assert stamp.status == 200, stamp.resp_body
      assert [%{"met" => true}] = reload!(id, scope).content["acceptance_criteria"]

      close =
        post!(conn, tasks, "/v1/tasks/#{id}/close", %{worker_id: "builder", observed_epoch: epoch})

      assert close.status == 200, close.resp_body
      assert ok!(close)["doc"]["lifecycle_status"] == "done"
      assert reload!(id, scope).content["lifecycle_status"] == "done"
    end

    test "the queue claim works too", %{conn: conn, scope: scope, tasks: tasks} do
      phase = uniq("tasks-scope-phase")
      task = open_task!(scope, %{"parent_id" => phase})

      resp = post!(conn, tasks, "/v1/tasks/claim", %{worker_id: "builder", phase_id: phase})
      assert resp.status == 200, resp.resp_body
      assert ok!(resp)["doc"]["doc_id"] == task.doc_id
    end

    test "reads stay open", %{conn: conn, scope: scope, tasks: tasks} do
      task = open_task!(scope)

      for path <- ["/v1/tasks", "/v1/tasks/ready", "/v1/tasks/#{task.doc_id}"] do
        resp = conn |> authed(tasks) |> get(path)
        assert resp.status == 200, "GET #{path} answered #{resp.status}: #{resp.resp_body}"
      end
    end
  end

  # ── Every other write is refused ──────────────────────────────────────────

  describe "a [read, tasks] token gets 403 on /v1/data/mutate" do
    test "cancelling a task row with ifRevisionID is refused and the row stays open",
         %{conn: conn, scope: scope, tasks: tasks, ws: ws, project: project} do
      task = open_task!(scope)

      for path <- [
            "/v1/data/mutate/#{@dataset}",
            "/w/#{ws.slug}/p/#{project.slug}/v1/data/mutate/#{@dataset}"
          ] do
        resp =
          post!(conn, tasks, path, %{
            "mutations" => [
              %{
                "patch" => %{
                  "id" => task.doc_id,
                  "type" => "task",
                  "ifRevisionID" => task.rev,
                  "set" => %{"content" => %{"kind" => "task", "lifecycle_status" => "canceled"}}
                }
              }
            ]
          })

        assert_forbidden!(resp, "POST #{path} (cancel a task)")
      end

      reloaded = reload!(task.doc_id, scope)
      assert reloaded.content["lifecycle_status"] == "open"
      assert reloaded.rev == task.rev
    end

    test "creating or patching an ordinary document is refused and nothing lands",
         %{conn: conn, scope: scope, tasks: tasks} do
      {:ok, post} =
        Content.create_document(
          "post",
          %{"doc_id" => uniq("ts-post"), "title" => "before"},
          @dataset,
          scope
        )

      new_id = uniq("ts-new")

      for mutation <- [
            %{"create" => %{"_id" => new_id, "_type" => "post", "title" => "forged"}},
            %{"patch" => %{"id" => post.doc_id, "type" => "post", "set" => %{"title" => "x"}}}
          ] do
        resp = post!(conn, tasks, "/v1/data/mutate/#{@dataset}", %{"mutations" => [mutation]})
        assert_forbidden!(resp, "mutate #{inspect(Map.keys(mutation))}")
      end

      assert {:ok, %{title: "before"}} =
               Content.get_document(post.doc_id, "post", @dataset, scope)

      assert {:error, :not_found} = Content.get_document(new_id, "post", @dataset, scope)
    end
  end

  describe "a [read, tasks] token gets 403 on every other write" do
    test "task verbs outside the list are refused and the row does not move",
         %{conn: conn, scope: scope, tasks: tasks, write: write} do
      task = open_task!(scope)
      claim = post!(conn, write, "/v1/tasks/#{task.doc_id}/claim", %{worker_id: "builder"})
      assert claim.status == 200, claim.resp_body
      before = reload!(task.doc_id, scope)

      # Release and beat are admitted, own-only: tasks_scope_release_beat_test.
      for {path, body} <- [
            {"/v1/tasks/#{task.doc_id}/stage", %{stage: "review"}},
            {"/v1/tasks/#{task.doc_id}/landed", %{pr: 1}},
            {"/v1/tasks/#{task.doc_id}/discharges", %{pr: 1}},
            {"/v1/tasks/#{task.doc_id}/labels", %{add: ["x"]}}
          ] do
        assert_forbidden!(post!(conn, tasks, path, body), "POST #{path}")
      end

      assert reload!(task.doc_id, scope).rev == before.rev
    end

    test "core writes on other pipelines are refused",
         %{conn: conn, tasks: tasks, ws: ws, project: project} do
      workspaces = Repo.aggregate(Barkpark.Tenancy.Workspace, :count, :id)
      tokens = Repo.aggregate(ApiToken, :count, :id)
      scoped = "/w/#{ws.slug}/p/#{project.slug}"

      for {path, body} <- [
            {"/api/workspaces", %{name: uniq("ts-ws")}},
            {"/v1/access", %{workspace_id: ws.id, grantee_email: "x@example.test"}},
            {"/v1/data/search/#{@dataset}/reindex", %{}},
            {scoped <> "/v1/tokens", %{label: "ts", permissions: ["read"]}},
            {scoped <> "/v1/tokens/elevated", %{label: "ts", permissions: ["read", "tasks"]}}
          ] do
        assert_forbidden!(post!(conn, tasks, path, body), "POST #{path}")
      end

      assert Repo.aggregate(Barkpark.Tenancy.Workspace, :count, :id) == workspaces
      assert Repo.aggregate(ApiToken, :count, :id) == tokens
    end

    test "media upload, which a plain read token may make, is refused",
         %{conn: conn, tasks: tasks} do
      for path <- ["/media/upload", "/v1/media/#{@dataset}/upload"] do
        resp = conn |> authed(tasks) |> post(path, "{}")
        assert_forbidden!(resp, "POST #{path}")
      end
    end

    test "the clamp is keyed on METHOD, so an unwritten route is refused too",
         %{tasks: tasks} do
      token = token_struct!(tasks)

      refused =
        :post
        |> Plug.Test.conn("/v1/a-route-nobody-has-written-yet")
        |> Plug.Conn.assign(:api_token, token)
        |> TasksScope.clamp()

      assert refused.halted and refused.status == 403

      passed =
        :get
        |> Plug.Test.conn("/v1/a-route-nobody-has-written-yet")
        |> Plug.Conn.assign(:api_token, token)
        |> TasksScope.clamp()

      refute passed.halted
    end

    test "the token may still revoke itself", %{conn: conn, tasks: tasks} do
      resp = conn |> authed(tasks) |> delete("/v1/auth/app-tokens/current")
      assert resp.status in 200..299, resp.resp_body
      assert {:error, _} = Auth.verify_token(tasks)
    end
  end

  # ── read and write tokens are unchanged ───────────────────────────────────

  describe "controls: read and write tokens answer as before" do
    test "a [read, write] token still mutates and claims", %{conn: conn, scope: scope, write: w} do
      id = uniq("ts-write-post")

      resp =
        post!(conn, w, "/v1/data/mutate/#{@dataset}", %{
          "mutations" => [%{"create" => %{"_id" => id, "_type" => "post", "title" => "ok"}}]
        })

      assert resp.status == 200, resp.resp_body

      task = open_task!(scope)
      claim = post!(conn, w, "/v1/tasks/#{task.doc_id}/claim", %{worker_id: "builder"})
      assert claim.status == 200, claim.resp_body
    end

    test "a [read] token is still refused every task verb", %{conn: conn, scope: scope, read: r} do
      task = open_task!(scope)
      resp = post!(conn, r, "/v1/tasks/#{task.doc_id}/claim", %{worker_id: "builder"})
      assert_forbidden!(resp, "read-token claim")
      assert reload!(task.doc_id, scope).content["lifecycle_status"] == "open"
    end

    test "only a token holding tasks without write or admin is clamped" do
      refute TasksScope.scoped?(%ApiToken{permissions: ["read"]})
      refute TasksScope.scoped?(%ApiToken{permissions: ["read", "write"]})
      refute TasksScope.scoped?(%ApiToken{permissions: ["read", "write", "tasks"]})
      refute TasksScope.scoped?(%ApiToken{permissions: ["admin", "tasks"]})
      refute TasksScope.scoped?(%ApiToken{permissions: nil})
      refute TasksScope.scoped?(nil)
      assert TasksScope.scoped?(%ApiToken{permissions: ["read", "tasks"]})
    end

    test "tasks confers no write anywhere permits?/2 is asked" do
      token = %ApiToken{permissions: ["read", "tasks"]}
      refute TenancyAuth.permits?(token, :write)
      refute TenancyAuth.permits?(token, :admin)
      assert TenancyAuth.permits?(token, :read)
      # The rank is read; `+tasks` is a capability suffix that lifts no rank.
      assert TenancyAuth.tier_of(token) == "read+tasks"
      assert Barkpark.Plugins.Capabilities.base_tier(TenancyAuth.tier_of(token)) == "read"
    end
  end

  # ── The write only the clamp refuses ───────────────────────────────────────
  #
  # `RequireWritePermission` refuses every write above for a read token too, so
  # none of them reaches the clamp. These are the writes a plain `read` token
  # MAY make (the reader arm: `studioComment` has `readerWrites: {create:
  # true}`), so only the clamp stands between a `tasks` token and them. Each
  # test carries the read-token control that gets 200 on the same request.

  describe "the clamp refuses the reader-arm writes a read token may make" do
    setup %{conn: conn} do
      c = desk_setup(conn, "tsclamp")
      comment_schema!()
      %{target: c}
    end

    test "flat /v1/data/mutate: tasks 403, read 200 (RequireToken + OptionalToken)",
         %{conn: conn, tasks: tasks, read: read, target: t} do
      assert_comment_write(conn, "/v1/data/mutate/#{@dataset}", tasks, read, t)
    end

    test "scoped /v1/data/mutate by bearer: tasks 403, read 200 " <>
           "(OptionalSessionToken + RequireBearerOrSessionToken)",
         %{conn: conn, tasks: tasks, read: read, target: t, ws: ws, project: project} do
      path = "/w/#{ws.slug}/p/#{project.slug}/v1/data/mutate/#{@dataset}"
      assert_comment_write(conn, path, tasks, read, t)
    end

    test "scoped /v1/data/mutate by session cookie: tasks 403, read 200 " <>
           "(the session arms of OptionalSessionToken + RequireBearerOrSessionToken)",
         %{conn: conn, tasks: tasks, read: read, target: t, ws: ws, project: project} do
      path = "/w/#{ws.slug}/p/#{project.slug}/v1/data/mutate/#{@dataset}"

      as_session = fn raw ->
        {:ok, sid} = Auth.create_token_session(raw, token_struct!(raw))

        conn
        |> Plug.Test.init_test_session(%{"api_token_session" => sid})
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-requested-with", "XMLHttpRequest")
      end

      refused = as_session.(tasks) |> post(path, Jason.encode!(comment_body(t, "by tasks")))
      assert_forbidden!(refused, "session POST #{path} (tasks)")
      assert comments_on(t) == []

      admitted = as_session.(read) |> post(path, Jason.encode!(comment_body(t, "by read")))

      assert admitted.status == 200,
             "the read control answered #{admitted.status}: #{admitted.resp_body}"

      assert length(comments_on(t)) == 1
    end
  end

  describe "each token door clamps on its own" do
    # Every real write route passes TWO doors (flat mutate: OptionalToken then
    # RequireToken; scoped mutate: OptionalSessionToken then
    # RequireBearerOrSessionToken), so an end-to-end request cannot tell one
    # door's clamp from the other's. Each door is called here on its own, as
    # the router calls it, on the flat reader-arm write above. A door that
    # stops clamping lets the tasks token through and this goes red.
    for {door, opts, arm} <- [
          {RequireToken, [], :bearer},
          {OptionalToken, [], :bearer},
          {OptionalToken, [strict_on_presented: true], :bearer},
          {OptionalSessionToken, [strict_on_presented: true], :bearer},
          {OptionalSessionToken, [], :session},
          {RequireBearerOrSessionToken, [], :bearer},
          {RequireBearerOrSessionToken, [], :session}
        ] do
      test "#{inspect(door)} #{inspect(opts)} by #{arm}: tasks 403, read admitted",
           %{tasks: tasks, read: read} do
        {door, opts, arm} = {unquote(door), unquote(opts), unquote(arm)}
        refused = run_door(door, opts, arm, tasks)

        assert refused.halted and refused.status == 403,
               "#{inspect(door)} let a tasks token write"

        assert %{"error" => %{"code" => "forbidden"}} = Jason.decode!(refused.resp_body)

        admitted = run_door(door, opts, arm, read)
        refute admitted.halted, "#{inspect(door)} refused the read control: #{admitted.resp_body}"
        assert %ApiToken{} = admitted.assigns[:api_token]
      end
    end
  end

  describe "routes are matched by route key, not by path" do
    test "a task-shaped path with a non-verb key is refused; a verb key on any path is admitted",
         %{tasks: tasks} do
      token = token_struct!(tasks)
      pulse = Enum.find(TasksScope.verbs(), &match?({_, _, _, :pulse, _}, &1))

      stage =
        Enum.find(
          for(
            spec <- Registry.collect_routes(%{scope: :token_root}),
            do: PluginRouteGuard.route_key(spec)
          ),
          &match?({:post, "/tasks/:doc_id/stage", @ctrl, :stage, :token_root}, &1)
        )

      assert stage, "the stage route is gone; pick another non-verb task route"

      clamp = fn path, key ->
        conn = Plug.Test.conn(:post, path, %{})

        conn =
          if key, do: Plug.Conn.put_private(conn, PluginRouteGuard.private_key(), key), else: conn

        conn |> Plug.Conn.assign(:api_token, token) |> TasksScope.clamp()
      end

      # The path says pulse/close; the key says stage, or nothing. Refused.
      assert clamp.("/v1/tasks/x/pulse", stage).status == 403
      assert clamp.("/v1/tasks/x/close", nil).status == 403
      assert clamp.("/v1/tasks/claim", nil).status == 403

      # The key says pulse; the path says nothing about tasks. Admitted.
      refute clamp.("/v1/not-a-task-path", pulse).halted
    end
  end

  # ── Close is done only ────────────────────────────────────────────────────

  describe "a [read, tasks] token closes done only" do
    for status <- ["cancelled", "blocked"] do
      test "claim by id, then close #{status}: 403, and the row stays claimed",
           %{conn: conn, scope: scope, tasks: tasks} do
        task = open_task!(scope)
        claim = post!(conn, tasks, "/v1/tasks/#{task.doc_id}/claim", %{worker_id: "builder"})
        assert claim.status == 200, claim.resp_body
        epoch = ok!(claim)["doc"]["claim"]["epoch"]
        before = reload!(task.doc_id, scope)

        close =
          post!(conn, tasks, "/v1/tasks/#{task.doc_id}/close", %{
            worker_id: "builder",
            observed_epoch: epoch,
            lifecycle_status: unquote(status),
            reason: "tasks token probe"
          })

        assert_forbidden!(close, "tasks-token close #{unquote(status)}")
        assert Jason.decode!(close.resp_body)["error"]["reason"] == "tasks_scope"
        after_ = reload!(task.doc_id, scope)
        assert after_.rev == before.rev
        refute after_.content["lifecycle_status"] in ["cancelled", "blocked", "done"]
      end
    end

    test "CONTROL: a [read, write] token still closes cancelled",
         %{conn: conn, scope: scope, write: write} do
      task = open_task!(scope)
      claim = post!(conn, write, "/v1/tasks/#{task.doc_id}/claim", %{worker_id: "builder"})
      assert claim.status == 200, claim.resp_body
      epoch = ok!(claim)["doc"]["claim"]["epoch"]

      close =
        post!(conn, write, "/v1/tasks/#{task.doc_id}/close", %{
          worker_id: "builder",
          observed_epoch: epoch,
          lifecycle_status: "cancelled",
          reason: "write token control"
        })

      assert close.status == 200, close.resp_body
      assert reload!(task.doc_id, scope).content["lifecycle_status"] == "cancelled"
    end

    test "close with an explicit done passes the clamp; unparsed params fail closed",
         %{tasks: tasks} do
      token = token_struct!(tasks)
      close = Enum.find(TasksScope.verbs(), &match?({_, _, _, :close, _}, &1))

      run = fn params ->
        :post
        |> Plug.Test.conn("/v1/tasks/x/close", params)
        |> Plug.Conn.put_private(PluginRouteGuard.private_key(), close)
        |> Plug.Conn.assign(:api_token, token)
        |> TasksScope.clamp()
      end

      refute run.(%{"lifecycle_status" => "done"}).halted
      refute run.(%{}).halted
      assert run.(%{"lifecycle_status" => "Cancelled"}).status == 403
      assert run.(%{"lifecycle_status" => ""}).status == 403

      unparsed = %{run.(%{}) | halted: false, params: %Plug.Conn.Unfetched{aspect: :params}}
      assert TasksScope.closes_not_done?(unparsed, token)
    end
  end

  # ── Overrides (gh-36513, #36519) ──────────────────────────────────────────

  describe "overrides need admin" do
    # #36519 (gh-36513: task overrides require admin) is on main. A `tasks`
    # token has no `admin`, so its close with `holder_override` is refused by
    # TasksController.OverrideGate before the task is looked up.
    test "a tasks token's close with holder_override is 403 and the row does not move",
         %{conn: conn, scope: scope, tasks: tasks, write: write} do
      task = open_task!(scope)
      claim = post!(conn, write, "/v1/tasks/#{task.doc_id}/claim", %{worker_id: "someone-else"})
      assert claim.status == 200, claim.resp_body
      epoch = ok!(claim)["doc"]["claim"]["epoch"]
      before = reload!(task.doc_id, scope)

      close =
        post!(conn, tasks, "/v1/tasks/#{task.doc_id}/close", %{
          worker_id: "builder",
          observed_epoch: epoch,
          holder_override: "tasks token probe"
        })

      assert_forbidden!(close, "tasks-token close with holder_override")
      assert Jason.decode!(close.resp_body)["error"]["code"] == "override_requires_admin"
      assert reload!(task.doc_id, scope).rev == before.rev
    end
  end

  # ── Minting ───────────────────────────────────────────────────────────────

  describe "POST /v1/tokens/elevated mints [read, tasks]" do
    test "an admin mints it, and the minted token runs a claim but not a mutate",
         %{conn: conn, ws: ws, project: project, scope: scope} do
      {admin_raw, _} = admin!(ws)

      resp =
        scoped_conn()
        |> authed(admin_raw)
        |> post(
          "/w/#{ws.slug}/p/#{project.slug}/v1/tokens/elevated",
          Jason.encode!(%{label: uniq("builder"), permissions: ["read", "tasks"]})
        )

      assert resp.status == 201, resp.resp_body
      body = Jason.decode!(resp.resp_body)
      assert Enum.sort(body["permissions"]) == ["read", "tasks"]
      minted = body["token"]

      task = open_task!(scope)
      claim = post!(conn, minted, "/v1/tasks/#{task.doc_id}/claim", %{worker_id: "builder"})
      assert claim.status == 200, claim.resp_body

      mutate =
        post!(conn, minted, "/v1/data/mutate/#{@dataset}", %{
          "mutations" => [%{"create" => %{"_id" => uniq("p"), "_type" => "post", "title" => "x"}}]
        })

      assert_forbidden!(mutate, "minted tasks token on mutate")
    end

    test "a caller cannot mint more than it holds", %{ws: ws} do
      # write implies tasks, so an admin seat holding read+admin may hand on tasks…
      {_, narrow_admin} = admin!(ws, ["read", "admin"])

      assert {:ok, {_, %ApiToken{permissions: ["read", "tasks"]}}} =
               Auth.mint_delegated_token(narrow_admin, ws.id,
                 label: uniq("ok"),
                 permissions: ["read", "tasks"]
               )

      # …but not a literal permission it lacks.
      assert {:error, {:escalation, ["write"]}} =
               Auth.mint_delegated_token(narrow_admin, ws.id,
                 label: uniq("esc"),
                 permissions: ["read", "write"]
               )

      # A tasks token is no minter at all.
      tasks_token = token_struct!(token!(["read", "tasks"], ws))

      assert {:error, :admin_required} =
               Auth.mint_delegated_token(tasks_token, ws.id,
                 label: uniq("self"),
                 permissions: ["read", "tasks"]
               )
    end
  end

  # ── Census ────────────────────────────────────────────────────────────────

  describe "census" do
    test "the verb list is exactly claim, claim by id, pulse, renew, stamp, close, release, beat" do
      # Asserted against the module's own list: growing it is a reviewed diff here.
      assert TasksScope.verbs() == [
               {:post, "/tasks/claim", @ctrl, :claim, :token_root},
               {:post, "/tasks/:doc_id/claim", @ctrl, :claim_by_id, :token_root},
               {:post, "/tasks/:doc_id/pulse", @ctrl, :pulse, :token_root},
               {:post, "/tasks/:doc_id/renew", @ctrl, :renew, :token_root},
               {:post, "/tasks/:doc_id/stamp", @ctrl, :stamp, :token_root},
               {:post, "/tasks/:doc_id/close", @ctrl, :close, :token_root},
               {:post, "/tasks/:doc_id/release", @ctrl, :release, :token_root},
               {:post, "/fleet/beat", @ctrl, :fleet_beat, :token_root}
             ]

      assert TasksScope.self_service() == [{"DELETE", ["v1", "auth", "app-tokens", "current"]}]
    end

    test "every verb is a live :token_root route behind the write gate" do
      # `Router.__routes__/0` leaves the plugin buckets out of the default run
      # (they are tagged `:plugin_routes`), so each verb is checked two ways:
      # its key is one the registry's compile-time collector emits, and the
      # router resolves its path to that controller action behind the gate.
      emitted =
        for spec <- Registry.collect_routes(%{scope: :token_root, phase: :compile}),
            do: PluginRouteGuard.route_key(spec)

      for {verb, path, ctrl, action, :token_root} = key <- TasksScope.verbs() do
        assert key in emitted, "#{inspect(key)} is no :token_root spec any more"

        url = "/v1" <> String.replace(path, ~r/:[a-z_]+/, "census-probe")
        method = verb |> Atom.to_string() |> String.upcase()

        info = Phoenix.Router.route_info(BarkparkWeb.Router, method, url, "localhost")

        assert match?(%{plug: ^ctrl, plug_opts: ^action, pipe_through: _}, info),
               "#{method} #{url} does not reach #{inspect(ctrl)}.#{action}"

        %{pipe_through: pipes} = info

        assert BarkparkWeb.Plugs.RequireWriteForMutation in pipes and
                 PluginRouteGuard in pipes,
               "#{method} #{url} is mounted without the write gate: #{inspect(pipes)}"
      end
    end

    test "every other :token_root write refuses a tasks token before its controller",
         %{conn: conn, tasks: tasks} do
      others =
        for {verb, _, _, _, opts} = spec <- Registry.collect_routes(%{scope: :token_root}),
            Keyword.get(opts, :auth) == :token_root,
            verb not in [:get, :head, :options],
            PluginRouteGuard.route_key(spec) not in TasksScope.verbs(),
            do: spec

      refute others == [], "no other :token_root write exists; this census is vacuous"

      for {verb, path, _, _, _} <- others do
        url = "/v1" <> String.replace(path, ~r/:[a-z_]+/, "census-probe")
        resp = conn |> authed(tasks) |> dispatch(@endpoint, verb, url, "{}")
        assert_forbidden!(resp, "#{verb} #{url}")
      end
    end

    test "every token door in lib/ calls the clamp in code, or refuses tasks tokens at mount" do
      # A door is a module that assigns a resolved `:api_token` onto a conn or
      # socket. Each must CALL the clamp (checked on the parsed code, so a
      # comment that names it does not count) and be one of the doors the
      # "each token door clamps on its own" table drives, or refuse a `tasks`
      # token outright at mount (`tasks_scope_studio_test`) and again if the
      # credential is refreshed before writing (`bulldocs_bpml_write_wall_test`).
      clamped = %{
        "barkpark_web/plugs/require_token.ex" => RequireToken,
        "barkpark_web/plugs/optional_token.ex" => OptionalToken,
        "barkpark_web/plugs/optional_session_token.ex" => OptionalSessionToken,
        "barkpark_web/plugs/require_bearer_or_session_token.ex" => RequireBearerOrSessionToken
      }

      refuses_at_mount = ["barkpark_web/live_auth.ex", "barkpark_web/paper_viewer.ex"]

      # A token can narrow to tasks while the editor is open. Both refresh
      # paths must repeat their mount's refusal even with a member session.
      refuses_on_refresh = %{
        "barkpark_web/live/bulldocs_live/edit.ex" => "barkpark_web/paper_viewer.ex",
        "barkpark_web/live/studio/studio_live/shared/paper.ex" => "barkpark_web/live_auth.ex"
      }

      exempt = %{
        # Its token arm admits only an `admin` token, which `scoped?/1` never is.
        "barkpark_web/plugs/require_ingest_token.ex" => :admin_only,
        # Serves `search:*` only: queries, no writes (one `channel` line).
        "barkpark_web/channels/user_socket.ex" => :read_only_channels
      }

      doors =
        Barkpark.RawPath.wildcard(Path.join(@lib, "**/*.ex"))
        |> Enum.filter(&door?(Barkpark.RawFile.read!(&1)))
        |> Enum.map(&Path.relative_to(&1, @lib))

      refute doors == [], "the door scan found nothing; it is vacuous"

      for door <- doors, not Map.has_key?(exempt, door) do
        ast = Code.string_to_quoted!(Barkpark.RawFile.read!(Path.join(@lib, door)))

        cond do
          Map.has_key?(clamped, door) ->
            assert calls?(ast, :TasksScope, :clamp),
                   "#{door} assigns :api_token but never calls TasksScope.clamp/1"

          door in refuses_at_mount ->
            assert calls?(ast, :TasksScope, :scoped?) or
                     calls?(ast, :LiveAuth, :refuse_tasks_token),
                   "#{door} mounts a socket with :api_token and never refuses a tasks token"

          Map.has_key?(refuses_on_refresh, door) ->
            assert refuses_on_refresh[door] in refuses_at_mount

            assert calls?(ast, :TasksScope, :scoped?),
                   "#{door} refreshes :api_token without checking tasks scope before writing"

          true ->
            flunk(
              "#{door} assigns :api_token and is no known door. Call TasksScope.clamp/1 " <>
                "and add it to the per-door table, or refuse tasks tokens at mount"
            )
        end
      end

      # The read-only exemption holds while the socket routes `search:*` only.
      assert Regex.scan(
               ~r/^\s*channel\(?\s*"([^"]+)"/m,
               Barkpark.RawFile.read!(Path.join(@lib, "barkpark_web/channels/user_socket.ex")),
               capture: :all_but_first
             ) == [["search:*"]],
             "UserSocket routes a new channel; check it writes nothing for a tasks token"

      known =
        Map.keys(clamped) ++ refuses_at_mount ++ Map.keys(refuses_on_refresh) ++ Map.keys(exempt)

      for door <- known do
        assert door in doors, "#{door} is listed but no longer a door; drop it from the list"
      end
    end

    test "the door scan sees every spelling of the assign" do
      for src <- [
            "assign(conn, :api_token, token)",
            "assign(:api_token, tok)",
            "conn |> Plug.Conn.assign(:api_token, resolved)",
            "Plug.Conn.assign(conn, :api_token, t)",
            "assign(socket, :api_token, api_token)",
            "Phoenix.Component.assign(socket, :api_token, whoever)",
            "assign(conn, api_token: t)"
          ] do
        assert door?(src), "the scan misses: #{src}"
      end

      refute door?("assign(:api_token, nil)")
      refute door?("assign_new(:api_token, fn -> nil end)")
    end

    test "the clamp answers with the shared 403 envelope" do
      conn =
        :post
        |> Plug.Test.conn("/v1/x")
        |> Plug.Conn.assign(:api_token, %ApiToken{permissions: ["read", "tasks"]})
        |> TasksScope.clamp()

      assert conn.status == 403
      assert %{"error" => %{"code" => "forbidden"}} = Jason.decode!(conn.resp_body)
      assert function_exported?(RequireToken, :deny, 2)
    end
  end

  # ── helpers ───────────────────────────────────────────────────────────────

  defp token!(perms, ws) do
    raw = "tasks-scope-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "tasks-scope", @dataset, perms, ws.id)
    raw
  end

  defp token_struct!(raw), do: Repo.get_by!(ApiToken, token_hash: ApiToken.hash_token(raw))

  defp admin!(ws, perms \\ ["read", "write", "admin"]) do
    raw = "tasks-scope-admin-#{System.unique_integer([:positive])}"
    {:ok, t} = Auth.create_token(raw, uniq("ts-admin"), @dataset, perms, nil)
    {:ok, _} = TenancyAuth.create_membership(ws.id, t.id, "admin", "api_token")
    {raw, t}
  end

  defp authed(conn, raw) do
    conn
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
  end

  defp post!(conn, raw, path, body), do: conn |> authed(raw) |> post(path, Jason.encode!(body))

  defp ok!(resp) do
    body = Jason.decode!(resp.resp_body)
    assert body["ok"] == true, resp.resp_body
    body
  end

  defp assert_forbidden!(resp, label) do
    refute resp.status == 429, "#{label} was rate-limited and never reached the gate"
    assert resp.status == 403, "#{label} answered #{resp.status}: #{resp.resp_body}"
    assert is_binary(Jason.decode!(resp.resp_body)["error"]["code"]), resp.resp_body
  end

  defp uniq(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  # An assign of a resolved :api_token, in any spelling. `nil` is no door.
  defp door?(src) do
    src =~
      ~r/\bassign(?:_new)?\(\s*(?:[a-z_]\w*\s*,\s*)?:api_token\s*,(?!\s*nil\b|\s*fn\s*->\s*nil\b)/ or
      src =~ ~r/\bassign\(\s*(?:[a-z_]\w*\s*,\s*)?api_token:(?!\s*nil\b)/
  end

  # True when the parsed code calls `<...>.Alias.fun` anywhere. Comments and
  # strings are not calls.
  defp calls?(ast, alias_last, fun) do
    {_, found} =
      Macro.prewalk(ast, false, fn
        {{:., _, [{:__aliases__, _, aliases}, ^fun]}, _, _} = node, acc ->
          {node, acc or List.last(aliases) == alias_last}

        node, acc ->
          {node, acc}
      end)

    found
  end

  defp run_door(door, opts, arm, raw) do
    conn =
      :post
      |> Phoenix.ConnTest.build_conn("/v1/data/mutate/#{@dataset}", %{})
      |> Plug.Test.init_test_session(%{})

    conn =
      case arm do
        :bearer ->
          put_req_header(conn, "authorization", "Bearer " <> raw)

        :session ->
          {:ok, sid} = Auth.create_token_session(raw, token_struct!(raw))

          conn
          |> Plug.Test.init_test_session(%{"api_token_session" => sid})
          |> put_req_header("x-requested-with", "XMLHttpRequest")
      end

    door.call(conn, door.init(opts))
  end

  defp comment_body(t, message) do
    id = "comment-" <> Ecto.UUID.generate()

    %{
      "mutations" => [
        %{
          "create" => %{
            "_id" => id,
            "_type" => "studioComment",
            "documentId" => t.id,
            "documentType" => t.type,
            "fieldPath" => "excerpt",
            "threadId" => id,
            "state" => "open",
            "message" => message
          }
        }
      ]
    }
  end

  defp comments_on(t) do
    Content.list_documents("studioComment", @dataset,
      perspective: :raw,
      filter_map: %{"documentId" => t.id}
    )
  end

  defp assert_comment_write(conn, path, tasks, read, t) do
    refused = post!(conn, tasks, path, comment_body(t, "by tasks"))
    assert_forbidden!(refused, "POST #{path} (tasks)")
    assert comments_on(t) == [], "the tasks token's comment was stored"

    admitted = post!(conn, read, path, comment_body(t, "by read"))

    assert admitted.status == 200,
           "the read control answered #{admitted.status}: #{admitted.resp_body}"

    assert length(comments_on(t)) == 1
  end

  defp open_task!(scope, extra \\ %{}) do
    {:ok, task} =
      Content.create_document(
        "task",
        %{
          "doc_id" => uniq("tasks-scope"),
          "title" => "tasks scope probe",
          "content" =>
            Map.merge(
              %{
                "kind" => "task",
                "lifecycle_status" => "open",
                "acceptance_criteria" => [
                  %{"criterion" => "c1", "met" => false, "evidence" => ""}
                ]
              },
              extra
            )
        },
        @dataset,
        scope
      )

    task
  end

  defp reload!(doc_id, scope) do
    {:ok, doc} = Content.get_document(doc_id, "task", @dataset, scope)
    doc
  end

  defp register_task_schemas!(scope) do
    for schema_def <- Tasks.schema_definitions(@dataset) do
      attrs =
        schema_def
        |> Map.from_struct()
        |> Map.drop([:__meta__, :id, :inserted_at, :updated_at])
        |> Map.new(fn {k, v} -> {to_string(k), v} end)

      {:ok, _} = Content.upsert_schema(attrs, @dataset, scope)
    end
  end
end
