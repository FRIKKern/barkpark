defmodule BarkparkWeb.TasksScopeTokenTest do
  @moduledoc """
  The `tasks` permission (gh-36514): a `["read", "tasks"]` token runs the task
  verbs and writes nothing else.

  A fleet builder used to hold `["read", "write"]`. That token could also cancel
  or reopen any task row through `/v1/data/mutate` with `ifRevisionID`, and
  write any document in its workspace. `BarkparkWeb.Plugs.TasksScope` is the
  narrower credential; this file pins both halves of it:

    * the verbs work: claim (queue and by id), pulse, renew, stamp, close;
    * every other write is 403 and moves nothing, including the reader-arm and
      media writes a plain `read` token can still make;
    * `read` and `write` tokens answer exactly as before;
    * the admin mint issues `["read", "tasks"]` and caps it at the caller;
    * a census: the verb list is exact, every other `:token_root` write refuses
      a `tasks` token, and every token door in `lib/` runs the clamp.

  Assertions on refusals also re-read the store, so a gate that refused AFTER a
  write would still fail here.
  """

  use BarkparkWeb.ConnCase, async: false

  alias Barkpark.{Auth, Content, Repo, Tasks, TenancyFixtures}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Plugins.Registry
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias BarkparkWeb.Plugs.{PluginRouteGuard, RequireToken, TasksScope}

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

      for {path, body} <- [
            {"/v1/tasks/#{task.doc_id}/release", %{worker_id: "builder"}},
            {"/v1/tasks/#{task.doc_id}/stage", %{stage: "review"}},
            {"/v1/tasks/#{task.doc_id}/labels", %{add: ["x"]}},
            {"/v1/fleet/beat", %{worker: "tasks-scope-probe"}}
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
      assert TenancyAuth.tier_of(token) == "read"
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
    test "the verb list is exactly claim, claim by id, pulse, renew, stamp, close" do
      # Asserted against the module's own list: growing it is a reviewed diff here.
      assert TasksScope.verbs() == [
               {:post, "/tasks/claim", @ctrl, :claim, :token_root},
               {:post, "/tasks/:doc_id/claim", @ctrl, :claim_by_id, :token_root},
               {:post, "/tasks/:doc_id/pulse", @ctrl, :pulse, :token_root},
               {:post, "/tasks/:doc_id/renew", @ctrl, :renew, :token_root},
               {:post, "/tasks/:doc_id/stamp", @ctrl, :stamp, :token_root},
               {:post, "/tasks/:doc_id/close", @ctrl, :close, :token_root}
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

        assert %{plug: ^ctrl, plug_opts: ^action, pipe_through: pipes} =
                 Phoenix.Router.route_info(BarkparkWeb.Router, method, url, "localhost"),
               "#{method} #{url} does not reach #{inspect(ctrl)}.#{action}"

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

    test "every token door in lib/ runs the clamp" do
      # A door is a module that assigns a resolved `:api_token` onto a CONN. A
      # new one that forgets `TasksScope.clamp/1` would let a tasks token write
      # through whatever route it serves.
      exempt = %{
        # Its token arm admits only an `admin` token, which `scoped?/1` never is.
        "barkpark_web/plugs/require_ingest_token.ex" => :admin_only,
        # LiveView sockets, not HTTP conns. Their writes ask `:write`, which
        # `tasks` does not satisfy (see the permits?/2 control above).
        "barkpark_web/paper_viewer.ex" => :socket,
        "barkpark_web/live_auth.ex" => :socket
      }

      doors =
        Path.wildcard(Path.join(@lib, "**/*.ex"))
        |> Enum.filter(
          &(File.read!(&1) =~ ~r/assign\((conn, )?:api_token, (token|tok|api_token)\)/)
        )
        |> Enum.map(&Path.relative_to(&1, @lib))

      refute doors == [], "the door scan found nothing; it is vacuous"

      for door <- doors, not Map.has_key?(exempt, door) do
        assert File.read!(Path.join(@lib, door)) =~ "TasksScope.clamp",
               "#{door} assigns :api_token but never calls TasksScope.clamp/1 — " <>
                 "a [read, tasks] token can write through every route it serves"
      end

      for {door, _why} <- exempt do
        assert door in doors, "#{door} is exempt but no longer a door; drop it from the list"
      end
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
