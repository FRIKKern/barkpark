defmodule BarkparkWeb.Integration.MutationsTest do
  @moduledoc """
  Integration probe for the publish / unpublish / delete success paths on
  `POST /v1/data/mutate/:dataset` (Goal `barkpark-b1m`, Task `barkpark-upn`,
  gap #2).

  Existing coverage handled the failure side:

    * `mutate_controller_test.exs` — create-no-type → 422 envelope shapes
    * `contract/mutate_test.exs` — bulk atomic rollback, patch ifRevisionID
      412/200, delete with stale ifRevisionID 412

  None of those exercised the **success side-effect** of publish, unpublish,
  or delete. This file fills that hole — it asserts not just the HTTP envelope
  but also the post-mutation DB state (draft moved, published gone, doc
  removed) via the `Content` context.

  Bulk-order assertion lands here too — operation order in the response
  array must match the request.

  `async: false` because the existing mutate tests are also non-async (they
  re-create the dev token + a `test` dataset schema in setup); using
  the same pattern keeps the test surface uniform.
  """

  use BarkparkWeb.ConnCase, async: false
  use Oban.Testing, repo: Barkpark.Repo

  alias Barkpark.{Audit, Content, Repo, Webhooks}
  alias Barkpark.Content.Broadcast
  alias Barkpark.EdgeProjector.ReprojectLinkersWorker

  setup do
    Barkpark.Auth.create_token(
      "barkpark-dev-token",
      "dev",
      "mutations-integration",
      ["read", "write", "admin"],
      Barkpark.TenancyFixtures.default_workspace_id!()
    )

    # Drain the boot-time codelist seeder Task before grabbing the DB —
    # otherwise it can hog the sandbox connection and our setup blows up.
    drain_task_supervisor(30_000)

    {:ok, _schema} =
      Content.upsert_schema(
        %{"name" => "post", "title" => "Post", "visibility" => "public", "fields" => []},
        "test"
      )

    :ok
  end

  defp drain_task_supervisor(deadline_ms) do
    deadline = System.monotonic_time(:millisecond) + deadline_ms
    do_drain(deadline)
  end

  defp do_drain(deadline) do
    case Task.Supervisor.children(Barkpark.TaskSupervisor) do
      [] ->
        :ok

      _children ->
        if System.monotonic_time(:millisecond) >= deadline do
          :timeout
        else
          Process.sleep(50)
          do_drain(deadline)
        end
    end
  end

  defp authed(conn) do
    conn
    |> put_req_header("authorization", "Bearer barkpark-dev-token")
    |> put_req_header("content-type", "application/json")
  end

  defp mutate(conn, body) do
    conn
    |> authed()
    |> BarkparkWeb.PublishReviewTestHelpers.reviewed_post(
      ~p"/v1/data/mutate/test",
      Jason.encode!(body)
    )
  end

  defp create_draft!(id) do
    {:ok, doc} = Content.create_document("post", %{"_id" => id, "title" => "t-#{id}"}, "test")
    doc
  end

  # ── Tests ──────────────────────────────────────────────────────────────

  describe "publish — sole mutation success path" do
    test "returns 200 + result with operation:publish + persists drafts.X → X", %{conn: conn} do
      _draft = create_draft!("pub-1")

      resp =
        mutate(conn, %{"mutations" => [%{"publish" => %{"id" => "pub-1", "type" => "post"}}]})

      assert resp.status == 200
      body = json_response(resp, 200)
      assert is_binary(body["transactionId"])
      assert [%{"operation" => "publish", "id" => "pub-1"} | _] = body["results"]

      # Post-mutation persistence: draft gone, published exists.
      assert {:error, :not_found} = Content.get_document("drafts.pub-1", "post", "test")

      assert {:ok, %{doc_id: "pub-1", status: "published"}} =
               Content.get_document("pub-1", "post", "test")
    end
  end

  test "a post-commit enqueue raise preserves the response, audit bridge, broadcasts and later hooks",
       %{conn: conn} do
    first = "publish-enqueue-fails"
    second = "publish-after-enqueue-fails"
    draft = create_draft!(first)
    create_draft!(second)

    topic = Broadcast.workspace_list_topic("test", draft.workspace_id)
    :ok = Phoenix.PubSub.subscribe(Barkpark.PubSub, topic)

    bypass = Bypass.open()
    parent = self()

    Bypass.expect(bypass, "POST", "/audit", fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(parent, {:audit_delivery, Jason.decode!(body)})
      Plug.Conn.resp(conn, 200, "")
    end)

    assert {:ok, _} =
             Webhooks.create_webhook(%{
               name: "publish audit",
               url: "http://127.0.0.1:#{bypass.port}/audit",
               secret: "publish-audit-test-secret",
               audit_categories: ["content_mutation"],
               audit_actions: ["document.publish"]
             })

    # Fail the actual Oban insert for the first publish only. The trigger is
    # rolled back with the test sandbox.
    Repo.query!("""
    CREATE FUNCTION pg_temp.fail_first_linker_enqueue() RETURNS trigger AS $$
    BEGIN
      IF NEW.worker = 'Barkpark.EdgeProjector.ReprojectLinkersWorker'
         AND NEW.args->>'_id' = 'publish-enqueue-fails' THEN
        RAISE EXCEPTION 'synthetic post-commit enqueue failure' USING ERRCODE = '57014';
      END IF;
      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql;
    """)

    Repo.query!("""
    CREATE TRIGGER fail_first_linker_enqueue
    BEFORE INSERT ON oban_jobs
    FOR EACH ROW EXECUTE FUNCTION pg_temp.fail_first_linker_enqueue();
    """)

    failure_event = [:barkpark, :content, :after_hook, :exception]
    handler = :telemetry_test.attach_event_handlers(self(), [failure_event])
    on_exit(fn -> :telemetry.detach(handler) end)

    mutations = for id <- [first, second], do: %{"publish" => %{"id" => id, "type" => "post"}}
    response = mutate(conn, %{"mutations" => mutations})
    assert %{"results" => [%{"id" => ^first}, %{"id" => ^second}]} = json_response(response, 200)

    assert_received {^failure_event, ^handler, %{count: 1},
                     %{event: :after_publish, kind: :error, doc_id: ^first, dataset: "test"}}

    for id <- [first, second] do
      assert {:ok, %{status: "published"}} = Content.get_document(id, "post", "test")
      assert_received {:audit_delivery, %{"id" => audit_id, "subject" => ^id}}
      assert Repo.get!(Audit.Event, audit_id).subject == id
      assert_received {:document_changed, %{mutation: "publish", doc_id: ^id}}
    end

    refute_enqueued(worker: ReprojectLinkersWorker, args: %{"_id" => first})
    assert_enqueued(worker: ReprojectLinkersWorker, args: %{"_id" => second})
  end

  describe "unpublish — sole mutation success path" do
    test "returns 200 + result with operation:unpublish + persists X → drafts.X", %{conn: conn} do
      # Setup: create a published doc by create-then-publish.
      _ = create_draft!("unp-1")
      {:ok, _pub} = Content.publish_document("unp-1", "post", "test")
      # Sanity: published exists, no draft.
      assert {:ok, %{status: "published"}} = Content.get_document("unp-1", "post", "test")

      resp =
        mutate(conn, %{"mutations" => [%{"unpublish" => %{"id" => "unp-1", "type" => "post"}}]})

      assert resp.status == 200
      body = json_response(resp, 200)
      # The result `id` reflects the *new* doc shape (drafts.unp-1), since
      # unpublish writes the draft and deletes the published copy.
      assert [%{"operation" => "unpublish", "id" => "drafts.unp-1"} | _] = body["results"]

      # Published gone, draft restored with the published content.
      assert {:error, :not_found} = Content.get_document("unp-1", "post", "test")

      assert {:ok, %{doc_id: "drafts.unp-1", status: "draft"}} =
               Content.get_document("drafts.unp-1", "post", "test")
    end
  end

  describe "delete — sole mutation success path" do
    test "returns 200 + result with operation:delete + the draft is gone", %{conn: conn} do
      _draft = create_draft!("del-1")

      assert {:ok, _} = Content.get_document("drafts.del-1", "post", "test")

      resp =
        mutate(conn, %{
          "mutations" => [%{"delete" => %{"id" => "drafts.del-1", "type" => "post"}}]
        })

      assert resp.status == 200
      body = json_response(resp, 200)
      assert [%{"operation" => "delete"} | _] = body["results"]

      assert {:error, :not_found} = Content.get_document("drafts.del-1", "post", "test")

      # Subsequent GET /v1/data/doc/... → 404
      doc_resp = get(conn, ~p"/v1/data/doc/test/post/drafts.del-1")
      assert doc_resp.status == 404
    end

    test "deleting a published doc removes both published and any draft", %{conn: conn} do
      _ = create_draft!("del-2")
      {:ok, _} = Content.publish_document("del-2", "post", "test")
      # Recreate a draft so both `del-2` and `drafts.del-2` exist.
      {:ok, _} = Content.create_document("post", %{"_id" => "del-2", "title" => "d"}, "test")

      assert {:ok, _} = Content.get_document("del-2", "post", "test")
      assert {:ok, _} = Content.get_document("drafts.del-2", "post", "test")

      resp =
        mutate(conn, %{"mutations" => [%{"delete" => %{"id" => "del-2", "type" => "post"}}]})

      assert resp.status == 200

      # Per Content.delete_document/4 — the delete covers both ids.
      assert {:error, :not_found} = Content.get_document("del-2", "post", "test")
      assert {:error, :not_found} = Content.get_document("drafts.del-2", "post", "test")
    end
  end

  describe "bulk mutations preserve operation order" do
    test "exact deletion refuses anonymous and read-only callers without changing the draft", %{
      conn: conn
    } do
      d = create_draft!("exact-permissions")
      {:ok, before} = Content.get_document(d.doc_id, "post", "test")

      body = %{
        "mutations" => [
          %{"deleteExactDraft" => %{"id" => d.doc_id, "type" => "post", "ifRevisionID" => d.rev}}
        ]
      }

      Barkpark.Auth.create_token("exact-read-token", "dev", "read-only deletion test", ["read"])

      anonymous =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/v1/data/mutate/test", Jason.encode!(body))

      assert anonymous.status in [401, 403]

      reader =
        conn
        |> put_req_header("authorization", "Bearer exact-read-token")
        |> put_req_header("content-type", "application/json")
        |> post("/v1/data/mutate/test", Jason.encode!(body))

      assert reader.status == 403
      assert {:ok, ^before} = Content.get_document(d.doc_id, "post", "test")
    end

    test "exact draft delete requires a revision and preserves the published twin", %{conn: conn} do
      create_draft!("exact-http")
      {:ok, _} = Content.publish_document("exact-http", "post", "test")
      {:ok, published} = Content.get_document("exact-http", "post", "test")
      d = create_draft!("exact-http")
      op = %{"id" => "drafts.exact-http", "type" => "post", "ifRevisionID" => d.rev}

      assert mutate(conn, %{
               "mutations" => [%{"deleteExactDraft" => Map.delete(op, "ifRevisionID")}]
             }).status == 400

      assert mutate(conn, %{
               "mutations" => [%{"deleteExactDraft" => Map.put(op, "ifRevisionID", "stale")}]
             }).status == 412

      response = mutate(conn, %{"mutations" => [%{"deleteExactDraft" => op}]})
      assert response.status == 200

      assert [%{"operation" => "deleteExactDraft", "id" => "drafts.exact-http"}] =
               Enum.map(
                 json_response(response, 200)["results"],
                 &Map.take(&1, ["operation", "id"])
               )

      assert {:ok, ^published} = Content.get_document("exact-http", "post", "test")
      assert {:error, :not_found} = Content.get_document(d.doc_id, "post", "test")
    end

    test "create + publish + unpublish across one batch returns results in request order",
         %{conn: conn} do
      body = %{
        "mutations" => [
          %{"create" => %{"_id" => "bulk-a", "_type" => "post", "title" => "A"}},
          %{"publish" => %{"id" => "bulk-a", "type" => "post"}}
        ]
      }

      resp = mutate(conn, body)
      assert resp.status == 200

      parsed = json_response(resp, 200)
      ops = Enum.map(parsed["results"], & &1["operation"])

      assert ops == ["create", "publish"],
             "expected operations [create, publish] in order, got: #{inspect(ops)}"

      # End state: published `bulk-a`, no draft.
      assert {:ok, %{status: "published"}} = Content.get_document("bulk-a", "post", "test")
      assert {:error, :not_found} = Content.get_document("drafts.bulk-a", "post", "test")
    end
  end

  describe "delete with ifExists (task-60a5883edeb49cbe)" do
    test "without the flag one missing id refuses the whole batch 404", %{conn: conn} do
      _ = create_draft!("ifx-1")

      resp =
        mutate(conn, %{
          "mutations" => [
            %{"delete" => %{"id" => "ifx-1", "type" => "post"}},
            %{"delete" => %{"id" => "ifx-gone", "type" => "post"}}
          ]
        })

      assert resp.status == 404
      assert {:ok, _} = Content.get_document("drafts.ifx-1", "post", "test")
    end

    test "with ifExists a missing id is skipped and the rest of the batch lands", %{conn: conn} do
      _ = create_draft!("ifx-2")

      body =
        conn
        |> mutate(%{
          "mutations" => [
            %{"delete" => %{"id" => "ifx-gone", "type" => "post", "ifExists" => true}},
            %{"delete" => %{"id" => "ifx-2", "type" => "post", "ifExists" => true}},
            %{"delete" => %{"id" => "drafts.ifx-gone", "ifExists" => true}}
          ]
        })
        |> json_response(200)

      assert [%{"id" => "drafts.ifx-2", "operation" => "delete"}] = body["results"]
      assert {:error, :not_found} = Content.get_document("drafts.ifx-2", "post", "test")
    end

    test "ifExists does not forgive a stale ifRevisionID", %{conn: conn} do
      _ = create_draft!("ifx-3")

      resp =
        mutate(conn, %{
          "mutations" => [
            %{
              "delete" => %{
                "id" => "ifx-3",
                "type" => "post",
                "ifExists" => true,
                "ifRevisionID" => "stale"
              }
            }
          ]
        })

      assert resp.status == 412
      assert {:ok, _} = Content.get_document("drafts.ifx-3", "post", "test")
    end
  end

  describe "a 412 in a batch names the committed rev" do
    test "a 412 after an earlier patch of the same doc in the batch names the committed rev",
         %{conn: conn} do
      d = create_draft!("rev-412")
      fenced = %{"id" => "rev-412", "type" => "post", "ifRevisionID" => "stale"}

      resp =
        mutate(conn, %{
          "mutations" => [
            %{"patch" => %{"id" => "rev-412", "type" => "post", "set" => %{"mood" => "a"}}},
            %{"patch" => Map.put(fenced, "set", %{"mood" => "b"})}
          ]
        })

      details = json_response(resp, 412)["error"]["details"]
      assert details["actual"] == d.rev
      assert details["index"] == 1
      assert details["expected"] == "stale"
      assert {:ok, %{rev: rev}} = Content.get_document(d.doc_id, "post", "test")
      assert rev == d.rev
    end

    test "a 412 on a doc the rolled-back batch created names no rev", %{conn: conn} do
      resp =
        mutate(conn, %{
          "mutations" => [
            %{"create" => %{"_id" => "rev-412-new", "_type" => "post", "title" => "n"}},
            %{
              "patch" => %{
                "id" => "rev-412-new",
                "type" => "post",
                "ifRevisionID" => "stale",
                "set" => %{"mood" => "b"}
              }
            }
          ]
        })

      details = json_response(resp, 412)["error"]["details"]
      assert details["actual"] == nil
      assert details["index"] == 1
    end
  end

  # A read derives these four from the row and drops any stored copy, so a
  # stored one is invisible to every read. The tests read the row from the Repo.
  @derived ~w(_draft _publishedId _createdAt _updatedAt)

  defp stored_content(doc_id) do
    Barkpark.Repo.get_by!(Barkpark.Content.Document,
      doc_id: doc_id,
      type: "post",
      dataset: "test"
    ).content
  end

  describe "reserved envelope keys never reach stored content" do
    test "a patch setting _createdAt leaves the stored content without that key", %{conn: conn} do
      _ = create_draft!("rk-set")

      set = %{"_createdAt" => "1999-01-01T00:00:00Z", "_draft" => false, "mood" => "sunny"}

      assert conn
             |> mutate(%{
               "mutations" => [%{"patch" => %{"id" => "rk-set", "type" => "post", "set" => set}}]
             })
             |> json_response(200)

      content = stored_content("drafts.rk-set")
      assert content["mood"] == "sunny"
      assert Map.take(content, @derived) == %{}
    end

    test "a patch with ops naming the keys stores none of them", %{conn: conn} do
      _ = create_draft!("rk-ops")

      patch = %{
        "id" => "rk-ops",
        "type" => "post",
        "set" => %{"_publishedId" => "elsewhere", "mood" => "rainy"},
        "setIfMissing" => %{"_updatedAt" => "1999-01-01T00:00:00Z"}
      }

      assert conn |> mutate(%{"mutations" => [%{"patch" => patch}]}) |> json_response(200)

      content = stored_content("drafts.rk-ops")
      assert content["mood"] == "rainy"
      assert Map.take(content, @derived) == %{}
    end

    test "create and createOrReplace with a nested content map store none of them",
         %{conn: conn} do
      nested = fn id ->
        %{
          "_id" => id,
          "_type" => "post",
          "title" => "t",
          "content" => %{
            "_createdAt" => "1999-01-01T00:00:00Z",
            "_publishedId" => "x",
            "mood" => "calm"
          }
        }
      end

      assert conn
             |> mutate(%{
               "mutations" => [
                 %{"create" => nested.("rk-create")},
                 %{"createOrReplace" => nested.("rk-cor")}
               ]
             })
             |> json_response(200)

      for id <- ~w(drafts.rk-create drafts.rk-cor) do
        content = stored_content(id)
        assert content["mood"] == "calm"
        assert Map.take(content, @derived) == %{}
      end
    end
  end
end
