defmodule BarkparkWeb.TasksBlockedNoticeDatasetTest do
  @moduledoc """
  The `blocked_while_claimed` notice follows the dataset the request is held
  to (task-5a02924e469a41d9, #26231).

  The notice read `Tasks.unsatisfied_blockers/1`, which lists every blocker's
  doc_id whatever its dataset. A `blocks` edge from a dataset-bound token's
  own claimed task onto a production task therefore handed the bound token
  the production row's doc_id on prime and on a claim renewal.

  The notice must still fire: a claimed task blocked only from outside the
  dataset reads as blocked, with a count in place of the ids.
  """
  use BarkparkWeb.ConnCase, async: false

  # Plugins-off: the Tasks plugin's /v1/tasks routes.
  @moduletag :requires_plugins

  import Barkpark.TenancyFixtures

  alias Barkpark.{Auth, Content, Tasks, Tenancy}

  @own "bound-own"
  @prod "production"

  setup do
    ws = create_workspace!("blocked-ds-#{System.unique_integer([:positive])}")
    proj = create_project!(ws, "default")
    scope = [workspace_id: ws.id]

    for ds <- [@prod, @own] do
      {:ok, _} = Tenancy.get_or_create_dataset(proj, ds)
      upsert_task_schemas!(ds, scope)
      Barkpark.LabelFixtures.register_tags!(ds)
    end

    t = task!(@own, scope, new_id(), "T-IN-#{@own}")
    p = task!(@prod, scope, "prod-" <> new_id(), "P-BLOCKS-IN-#{@prod}")

    {:ok, ws: ws, scope: scope, t: t, p: p}
  end

  defp bearer(ws, opts) do
    raw = "blocked-ds-" <> Ecto.UUID.generate()
    {:ok, _} = Auth.create_token(raw, "blocked ds", @own, ["read", "write", "admin"], ws.id, opts)
    scoped_conn() |> put_req_header("authorization", "Bearer " <> raw)
  end

  defp new_id, do: "blocked-ds-#{System.unique_integer([:positive])}"

  defp claim(conn, doc_id, worker) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/v1/tasks/#{doc_id}/claim", Jason.encode!(%{worker_id: worker}))
    |> response(200)
  end

  defp prime(conn, worker), do: conn |> get("/v1/tasks/prime?worker=#{worker}") |> response(200)

  defp blocked_notice(raw, task_doc_id) do
    raw
    |> Jason.decode!()
    |> Map.get("notices", [])
    |> Enum.find(&(&1["type"] == "blocked_while_claimed" and &1["task_id"] == task_doc_id))
  end

  # Claims T as `worker`, then files T ← P (P blocks T). Returns the raw prime
  # and renewal bodies.
  defp claim_then_block(conn, ctx, worker, extra_blockers \\ []) do
    claim(conn, ctx.t.doc_id, worker)

    for blocker <- [ctx.p | extra_blockers] do
      {:ok, _} = Tasks.add_dep(ctx.t, blocker, "blocks", nil)
    end

    [prime: prime(conn, worker), renew: claim(conn, ctx.t.doc_id, worker)]
  end

  describe "the dataset-bound token" do
    test "is told its claimed task is blocked from outside, without the other row's id", ctx do
      conn = bearer(ctx.ws, dataset_bound: true)

      for {door, raw} <- claim_then_block(conn, ctx, "w-bound") do
        refute raw =~ ctx.p.doc_id, "#{door} leaked the production blocker's doc_id"
        refute raw =~ "P-BLOCKS-IN"

        notice = blocked_notice(raw, ctx.t.doc_id)
        assert notice, "#{door} dropped blocked_while_claimed: the task must still read blocked"
        assert notice["blockers"] == []
        assert notice["blockers_outside_dataset"] == 1
      end
    end

    test "still names a blocker inside its own dataset", ctx do
      conn = bearer(ctx.ws, dataset_bound: true)
      q = task!(@own, ctx.scope, new_id(), "Q-BLOCKS-IN-#{@own}")

      for {door, raw} <- claim_then_block(conn, ctx, "w-bound-mixed", [q]) do
        refute raw =~ ctx.p.doc_id, "#{door} leaked the production blocker's doc_id"

        notice = blocked_notice(raw, ctx.t.doc_id)
        assert notice["blockers"] == [q.doc_id]
        assert notice["blockers_outside_dataset"] == 1
      end
    end
  end

  describe "an unbound token (control)" do
    test "still gets the other dataset's blocker by doc_id when naming no dataset", ctx do
      conn = bearer(ctx.ws, [])

      for {door, raw} <- claim_then_block(conn, ctx, "w-unbound") do
        notice = blocked_notice(raw, ctx.t.doc_id)
        assert notice, "#{door} dropped blocked_while_claimed"
        assert notice["blockers"] == [ctx.p.doc_id]
        refute Map.has_key?(notice, "blockers_outside_dataset")
      end
    end

    test "still gets the other dataset's blocker by doc_id even when passing ?dataset=", ctx do
      conn = bearer(ctx.ws, [])
      worker = "w-unbound-qs"
      claim(conn, ctx.t.doc_id, worker)
      {:ok, _} = Tasks.add_dep(ctx.t, ctx.p, "blocks", nil)

      prime_raw =
        conn |> get("/v1/tasks/prime?worker=#{worker}&dataset=#{@own}") |> response(200)

      renew_raw =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(
          "/v1/tasks/#{ctx.t.doc_id}/claim?dataset=#{@own}",
          Jason.encode!(%{worker_id: worker})
        )
        |> response(200)

      for {door, raw} <- [prime: prime_raw, renew: renew_raw] do
        notice = blocked_notice(raw, ctx.t.doc_id)
        assert notice, "#{door} dropped blocked_while_claimed"
        assert notice["blockers"] == [ctx.p.doc_id]
        refute Map.has_key?(notice, "blockers_outside_dataset")
      end
    end
  end

  test "Tasks.unsatisfied_blockers/2 splits by the held dataset", ctx do
    {:ok, _} = Tasks.add_dep(ctx.t, ctx.p, "blocks", nil)

    assert Tasks.unsatisfied_blockers(ctx.t.id) == [ctx.p.doc_id]
    assert Tasks.unsatisfied_blockers(ctx.t.id, nil) == {[ctx.p.doc_id], 0}
    assert Tasks.unsatisfied_blockers(ctx.t.id, @own) == {[], 1}
    assert Tasks.unsatisfied_blockers(ctx.t.id, @prod) == {[ctx.p.doc_id], 0}
  end

  defp upsert_task_schemas!(dataset, scope) do
    for schema_def <- Tasks.schema_definitions(dataset) do
      attrs =
        schema_def
        |> Map.from_struct()
        |> Map.drop([:__meta__, :id, :inserted_at, :updated_at])
        |> Map.new(fn {k, v} -> {to_string(k), v} end)

      {:ok, _} = Content.upsert_schema(attrs, dataset, scope)
    end
  end

  defp task!(dataset, scope, doc_id, title) do
    content =
      %{
        "kind" => "task",
        "brief" => Barkpark.TaskBriefFixtures.brief(),
        "description" => "fixture #{doc_id} #{dataset}",
        "lifecycle_status" => "open",
        "dedup_bypass" => true,
        "acceptance_criteria" => [%{"criterion" => "fixture", "met" => false}]
      }
      |> Map.merge(Barkpark.LabelFixtures.weighted_labels())

    attrs = %{"doc_id" => doc_id, "title" => title, "content" => content}
    {:ok, _} = Content.create_document("task", attrs, dataset, scope)
    {:ok, pub} = Content.publish_document(doc_id, "task", dataset, scope)
    pub
  end
end
