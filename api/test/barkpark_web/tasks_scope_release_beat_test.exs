defmodule BarkparkWeb.TasksScopeReleaseBeatTest do
  @moduledoc """
  `bp task release` and `bp fleet beat` on a `["read", "tasks"]` token
  (gh-36514, round R3).

  Both verbs name their worker in the body, and the name is the client's
  choice. So `TasksScope` admits them by route key, and the controller passes
  the token's id down (`TasksScope.holder_token/1`):

    * release frees a claim only when the newest `task.claimed` event on the
      row names this token. Another token's claim is 403, even when the caller
      names the right worker and epoch.
    * beat writes only the caller's own `listener` row (new, stamped with this
      token, or held by nobody). Another token's live row is 403. A beat
      writes the listener row and nothing else.

  Round R5 closes the way around the release check: a claim naming the worker
  that already holds the row is a renewal, and a renewal writes a fresh
  `task.claimed` event stamped with the caller. So a `tasks` token renews only
  a claim it took. Naming another token's worker is 403, and the holder's
  lease, epoch and claim event stay as they were.

  Refusals re-read the store. Write-token controls show both verbs unchanged
  for every token that is not clamped.
  """

  use BarkparkWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Auth, Content, Repo, Tasks, TenancyFixtures}
  alias Barkpark.Auth.ApiToken
  alias Barkpark.Content.{Document, MutationEvent}

  @dataset "production"

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]

    for schema_def <- Tasks.schema_definitions(@dataset) do
      attrs =
        schema_def
        |> Map.from_struct()
        |> Map.drop([:__meta__, :id, :inserted_at, :updated_at])
        |> Map.new(fn {k, v} -> {to_string(k), v} end)

      {:ok, _} = Content.upsert_schema(attrs, @dataset, scope)
    end

    %{
      scope: scope,
      tasks: token!(["read", "tasks"], ws),
      other_tasks: token!(["read", "tasks"], ws),
      write: token!(["read", "write"], ws)
    }
  end

  # ── release ───────────────────────────────────────────────────────────────

  describe "release: a tasks token frees only a claim it took" do
    test "its own claim: 200, and the row is open and unheld",
         %{conn: conn, scope: scope, tasks: tasks} do
      t = open_task!(scope)
      epoch = claim!(conn, tasks, t, "builder")

      resp = release(conn, tasks, t, "builder", epoch)

      assert resp.status == 200, resp.resp_body
      row = reload!(t.doc_id, scope)
      assert row.content["lifecycle_status"] == "open"
      assert row.content["claim"]["worker"] == nil
    end

    test "another tasks token's claim: 403 with the right worker and epoch, and nothing moves",
         %{conn: conn, scope: scope, tasks: tasks, other_tasks: other} do
      t = open_task!(scope)
      epoch = claim!(conn, other, t, "builder")
      before = reload!(t.doc_id, scope)

      assert_tasks_scope_403!(release(conn, tasks, t, "builder", epoch))
      assert reload!(t.doc_id, scope).rev == before.rev
    end

    test "a write token's claim: 403, and nothing moves",
         %{conn: conn, scope: scope, tasks: tasks, write: write} do
      t = open_task!(scope)
      epoch = claim!(conn, write, t, "builder")
      before = reload!(t.doc_id, scope)

      assert_tasks_scope_403!(release(conn, tasks, t, "builder", epoch))
      assert reload!(t.doc_id, scope).rev == before.rev
    end

    test "a claim it took and then lost to another token's re-claim: 403",
         %{conn: conn, scope: scope, tasks: tasks, other_tasks: other} do
      t = open_task!(scope)
      epoch = claim!(conn, tasks, t, "builder")
      assert release(conn, tasks, t, "builder", epoch).status == 200

      epoch = claim!(conn, other, t, "builder")
      before = reload!(t.doc_id, scope)

      assert_tasks_scope_403!(release(conn, tasks, t, "builder", epoch))
      assert reload!(t.doc_id, scope).rev == before.rev
    end

    test "CONTROL: a write token still releases a claim a tasks token took",
         %{conn: conn, scope: scope, tasks: tasks, write: write} do
      t = open_task!(scope)
      epoch = claim!(conn, tasks, t, "builder")

      assert release(conn, write, t, "builder", epoch).status == 200
      assert reload!(t.doc_id, scope).content["claim"]["worker"] == nil
    end
  end

  # ── renew ─────────────────────────────────────────────────────────────────

  describe "renew: a tasks token renews only a claim it took (R5)" do
    # The reviewer's probe on #36543: the holder claims as `victim-lane`, then
    # a tasks token names that worker. Before R5 the claim was a 200 renewal
    # stamped with the caller's token, and the release that followed passed.
    for owner <- [:other_tasks, :write] do
      test "naming #{owner}'s worker: claim 403, release 403, lease and epoch unchanged",
           %{conn: conn, scope: scope, tasks: tasks} = ctx do
        owner_tok = ctx[unquote(owner)]
        t = open_task!(scope)
        epoch = claim!(conn, owner_tok, t, "victim-lane")
        before = reload!(t.doc_id, scope)
        claimed_before = claim_events(t)

        assert_tasks_scope_403!(claim(conn, tasks, t, "victim-lane"))
        assert_tasks_scope_403!(release(conn, tasks, t, "victim-lane", epoch))

        row = reload!(t.doc_id, scope)
        assert row.rev == before.rev
        assert row.content["lifecycle_status"] == "in_progress"
        assert row.content["claim"]["worker"] == "victim-lane"
        assert row.content["claim"]["epoch"] == epoch
        assert row.content["claim"] == before.content["claim"]
        assert claim_events(t) == claimed_before
        assert hd(claimed_before)["caller_token_id"] == token_id(owner_tok)

        # The real holder still holds it: its own release goes through.
        assert release(conn, owner_tok, t, "victim-lane", epoch).status == 200
      end
    end

    test "its own claim: renewal 200, epoch bumped, and its release still works",
         %{conn: conn, scope: scope, tasks: tasks} do
      t = open_task!(scope)
      epoch = claim!(conn, tasks, t, "builder")

      renewed = claim!(conn, tasks, t, "builder")

      assert renewed > epoch
      assert hd(claim_events(t))["caller_token_id"] == token_id(tasks)
      assert release(conn, tasks, t, "builder", renewed).status == 200
    end

    test "CONTROL: a write token still renews a claim a tasks token took",
         %{conn: conn, scope: scope, tasks: tasks, write: write} do
      t = open_task!(scope)
      epoch = claim!(conn, tasks, t, "builder")

      assert claim!(conn, write, t, "builder") > epoch
      assert reload!(t.doc_id, scope).content["claim"]["worker"] == "builder"
    end
  end

  # ── beat ──────────────────────────────────────────────────────────────────

  describe "beat: a tasks token writes only its own listener row" do
    test "registers, then beats its own row: 200 both times, stamped with the token",
         %{conn: conn, scope: scope, tasks: tasks} do
      worker = uniq("ts-beat")

      first = beat(conn, tasks, worker, "working")
      assert first.status == 200, first.resp_body
      assert Jason.decode!(first.resp_body)["registered"] == true

      second = beat(conn, tasks, worker, "idle")
      assert second.status == 200, second.resp_body
      assert Jason.decode!(second.resp_body)["registered"] == false

      row = listener!(worker, scope)
      assert row.content["status"] == "idle"
      assert row.content["owner_token_id"] == token_id(tasks)
    end

    test "writes the listener row and nothing else", %{conn: conn, tasks: tasks} do
      worker = uniq("ts-beat-only")
      docs = count_not_listener(Document)
      events = count_not_listener(MutationEvent)

      assert beat(conn, tasks, worker, "working").status == 200
      assert beat(conn, tasks, worker, "idle").status == 200

      assert count_not_listener(Document) == docs
      assert count_not_listener(MutationEvent) == events
    end

    test "another tasks token's live row: 403, and the row does not move",
         %{conn: conn, scope: scope, tasks: tasks, other_tasks: other} do
      worker = uniq("ts-beat-theirs")
      assert beat(conn, other, worker, "working").status == 200
      before = listener!(worker, scope)

      assert_tasks_scope_403!(beat(conn, tasks, worker, "blocked"))
      assert listener!(worker, scope).content == before.content
    end

    test "a write token's live row: 403; once it is offline, the tasks token takes it over",
         %{conn: conn, scope: scope, tasks: tasks, write: write} do
      worker = uniq("ts-beat-handover")
      assert beat(conn, write, worker, "working").status == 200
      before = listener!(worker, scope)
      assert before.content["owner_token_id"] == nil

      assert_tasks_scope_403!(beat(conn, tasks, worker, "idle"))
      assert listener!(worker, scope).content == before.content

      age!(worker, scope)
      assert beat(conn, tasks, worker, "idle").status == 200
      assert listener!(worker, scope).content["owner_token_id"] == token_id(tasks)
    end

    test "a row stamped by a revoked token: the new token takes it over (rotation)",
         %{conn: conn, scope: scope, tasks: tasks, other_tasks: old} do
      worker = uniq("ts-beat-rotate")
      assert beat(conn, old, worker, "working").status == 200
      {:ok, _} = Auth.revoke_token(Repo.get!(ApiToken, token_id(old)))

      assert beat(conn, tasks, worker, "working").status == 200
      assert listener!(worker, scope).content["owner_token_id"] == token_id(tasks)
    end

    test "CONTROL: a write token still beats a row a tasks token owns",
         %{conn: conn, scope: scope, tasks: tasks, write: write} do
      worker = uniq("ts-beat-control")
      assert beat(conn, tasks, worker, "working").status == 200

      assert beat(conn, write, worker, "blocked").status == 200
      row = listener!(worker, scope)
      assert row.content["status"] == "blocked"
      assert row.content["owner_token_id"] == token_id(tasks)
    end
  end

  # ── helpers ───────────────────────────────────────────────────────────────

  defp token!(perms, ws) do
    raw = "ts-rb-#{System.unique_integer([:positive])}"
    {:ok, _} = Auth.create_token(raw, "ts-release-beat", @dataset, perms, ws.id)
    raw
  end

  defp token_id(raw), do: Repo.get_by!(ApiToken, token_hash: ApiToken.hash_token(raw)).id

  defp post!(conn, raw, path, body) do
    conn
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
    |> post(path, Jason.encode!(body))
  end

  defp claim(conn, raw, t, worker),
    do: post!(conn, raw, "/v1/tasks/#{t.doc_id}/claim", %{worker_id: worker})

  defp claim!(conn, raw, t, worker) do
    resp = claim(conn, raw, t, worker)
    assert resp.status == 200, resp.resp_body
    Jason.decode!(resp.resp_body)["doc"]["claim"]["epoch"]
  end

  # Every `task.claimed` event on the row, newest first.
  defp claim_events(t) do
    from(e in MutationEvent,
      where:
        e.type == "task" and e.dataset == @dataset and e.doc_id == ^t.doc_id and
          e.mutation == "task.claimed",
      order_by: [desc: e.inserted_at, desc: e.id],
      select: e.document
    )
    |> Repo.all()
  end

  defp release(conn, raw, t, worker, epoch),
    do:
      post!(conn, raw, "/v1/tasks/#{t.doc_id}/release", %{
        worker_id: worker,
        observed_epoch: epoch
      })

  defp beat(conn, raw, worker, status),
    do: post!(conn, raw, "/v1/fleet/beat", %{worker: worker, status: status, ttl: 120})

  defp assert_tasks_scope_403!(resp) do
    assert resp.status == 403, "answered #{resp.status}: #{resp.resp_body}"
    assert Jason.decode!(resp.resp_body)["error"]["reason"] == "tasks_scope", resp.resp_body
  end

  defp listener!(worker, scope) do
    from(d in Document,
      where:
        d.type == "listener" and d.dataset == @dataset and
          d.workspace_id == ^scope[:workspace_id] and
          fragment("?->>'worker' = ?", d.content, ^worker)
    )
    |> Repo.one!()
  end

  # Push the row's last_seen past its ttl, as a stopped listener's would be.
  defp age!(worker, scope) do
    row = listener!(worker, scope)
    old = DateTime.utc_now() |> DateTime.add(-3600, :second) |> DateTime.to_iso8601()

    {1, _} =
      from(d in Document, where: d.id == ^row.id)
      |> Repo.update_all(set: [content: Map.put(row.content, "last_seen", old)])
  end

  defp count_not_listener(schema),
    do: Repo.aggregate(from(r in schema, where: r.type != "listener"), :count, :id)

  defp uniq(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"

  defp open_task!(scope) do
    {:ok, task} =
      Content.create_document(
        "task",
        %{
          "doc_id" => uniq("ts-rb"),
          "title" => "tasks scope release probe",
          "content" => %{
            "kind" => "task",
            "lifecycle_status" => "open",
            "acceptance_criteria" => [%{"criterion" => "c1", "met" => false, "evidence" => ""}]
          }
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
end
