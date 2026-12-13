defmodule BarkparkWeb.TasksOverrideAdminGateTest do
  @moduledoc """
  Task overrides require the `admin` permission (gh-36513).

  Every override field on every task route is sent by a `["read", "write"]`
  token, the tier `/tokens/elevated` mints for a delegated worker (no owner, no
  admin). Each answers `403 override_requires_admin` and leaves the row as it
  was: same rev, same content, no new mutation event. The same override from an
  admin token passes, as it did before. A plain claim, stamp and close from the
  member token, with no override, still pass, and so does a cancel.

  The field table is `BarkparkWeb.TasksController.OverrideGate.fields/0`. The
  first describe block reads it, so a field added there is probed here without
  an edit; `override_gate_census_test.exs` makes sure no override reaches a
  route without being in that table.
  """

  use BarkparkWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]

  alias Barkpark.{Auth, Content, Repo, Tasks, TenancyFixtures}
  alias Barkpark.Content.{Document, MutationEvent}
  alias BarkparkWeb.TasksController.OverrideGate

  @dataset "production"
  @reason "a written reason for the override"
  @merge_gate "[MERGE-GATED — the lead closes this] PR merged to main"

  setup do
    {ws, project} = TenancyFixtures.ensure_default_scope!()
    scope = [workspace_id: ws.id, project_id: project.id]
    register_schemas!(scope)

    %{
      scope: scope,
      admin: mint_token!(["read", "write", "admin"]),
      member: mint_token!(["read", "write"])
    }
  end

  test "the gated fields are exactly these, on these routes" do
    assert OverrideGate.fields() == %{
             claim: ["execution_policy_override"],
             claim_by_id: ["criteria_unstated_override", "execution_policy_override"],
             close: [
               "holder_override",
               "criteria_override",
               "ack_override",
               "close_reason_override"
             ],
             stamp: ["merge_gated"]
           }

    assert OverrideGate.code() == "override_requires_admin"
    assert "override_requires_admin" in Barkpark.Content.Errors.known_codes()
  end

  describe "a read+write token sending an override gets 403 and changes nothing" do
    test "every field on every route", %{conn: conn, scope: scope, admin: admin, member: member} do
      assert "admin" not in token_permissions(member)

      probes =
        for {route, fields} <- OverrideGate.fields(), field <- fields do
          {route, field}
        end

      # Read off the table, so a field added there is probed here too.
      assert length(probes) == 8

      for {route, field} <- probes do
        {doc, path, body} = refused_probe(conn, scope, admin, route, field)
        before = snapshot(doc)

        resp = conn |> authed(member) |> post(path, Jason.encode!(body))

        assert resp.status == 403,
               "#{route} #{field} from a read+write token answered #{resp.status}: #{resp.resp_body}"

        error = Jason.decode!(resp.resp_body)["error"]
        assert error["code"] == "override_requires_admin"
        assert error["details"]["fields"] == [field]
        assert error["details"]["route"] == Atom.to_string(route)
        assert error["message"] =~ "Nothing was written"

        assert snapshot(doc) == before, "#{route} #{field}: a refused override wrote to the row"
      end
    end

    test "criteria_unstated_override nested under `set` is gated too",
         %{conn: conn, scope: scope, member: member} do
      doc = mk_task!(scope, %{"acceptance_criteria" => []})
      before = snapshot(doc)

      resp =
        conn
        |> authed(member)
        |> post(
          "/v1/tasks/#{doc.doc_id}/claim",
          Jason.encode!(%{worker_id: "w-member", set: %{criteria_unstated_override: @reason}})
        )

      assert resp.status == 403
      error = Jason.decode!(resp.resp_body)["error"]
      assert error["details"]["fields"] == ["criteria_unstated_override"]
      assert snapshot(doc) == before
    end

    test "the merge-gated spelling with a hyphen is gated too",
         %{conn: conn, scope: scope, admin: admin, member: member} do
      {doc, epoch} = claimed_task!(conn, scope, admin, [criterion(@merge_gate)])
      before = snapshot(doc)

      resp =
        conn
        |> authed(member)
        |> post(
          "/v1/tasks/#{doc.doc_id}/stamp",
          Jason.encode!(%{
            "worker_id" => "w-1",
            "observed_epoch" => epoch,
            "criterion" => 0,
            "criterion_text" => @merge_gate,
            "met" => true,
            "evidence" => "PR #1 merged as abc1234",
            "merge-gated" => @reason
          })
        )

      assert resp.status == 403
      assert snapshot(doc) == before
    end

    test "two overrides in one close are both named",
         %{conn: conn, scope: scope, admin: admin, member: member} do
      {doc, epoch} = claimed_task!(conn, scope, admin, [criterion("not done yet")])

      resp =
        conn
        |> authed(member)
        |> post(
          "/v1/tasks/#{doc.doc_id}/close",
          Jason.encode!(%{
            worker_id: "w-2",
            observed_epoch: epoch,
            holder_override: @reason,
            criteria_override: @reason
          })
        )

      assert resp.status == 403

      assert Jason.decode!(resp.resp_body)["error"]["details"]["fields"] ==
               ["holder_override", "criteria_override"]
    end
  end

  describe "an admin token's override behaves as before" do
    test "close: holder_override closes someone else's claim",
         %{conn: conn, scope: scope, admin: admin} do
      {doc, epoch} = claimed_task!(conn, scope, admin, [criterion("done", true)])

      resp =
        close(conn, admin, doc, %{
          worker_id: "w-2",
          observed_epoch: epoch,
          holder_override: @reason
        })

      assert resp.status == 200, resp.resp_body
      assert stored(doc).content["close_override"]["holder"]["reason"] == @reason
    end

    test "close: criteria_override closes over an unmet criterion",
         %{conn: conn, scope: scope, admin: admin} do
      {doc, epoch} = claimed_task!(conn, scope, admin, [criterion("not done yet")])

      resp =
        close(conn, admin, doc, %{
          worker_id: "w-1",
          observed_epoch: epoch,
          criteria_override: @reason
        })

      assert resp.status == 200, resp.resp_body
      assert stored(doc).content["close_override"]["criteria"]["reason"] == @reason
    end

    test "close: close_reason_override closes a criteria-less row done",
         %{conn: conn, scope: scope, admin: admin} do
      {doc, epoch} = claimed_task!(conn, scope, admin, [])

      resp =
        close(conn, admin, doc, %{
          worker_id: "w-1",
          observed_epoch: epoch,
          close_reason_override: @reason
        })

      assert resp.status == 200, resp.resp_body
      assert stored(doc).content["close_override"]["close_reason"]["reason"] == @reason
    end

    test "close: ack_override passes the gate", %{conn: conn, scope: scope, admin: admin} do
      {doc, epoch} = claimed_task!(conn, scope, admin, [criterion("done", true)])

      resp =
        close(conn, admin, doc, %{worker_id: "w-1", observed_epoch: epoch, ack_override: @reason})

      assert resp.status == 200, resp.resp_body
      assert stored(doc).content["lifecycle_status"] == "done"
    end

    test "stamp: merge_gated flips a merge-gated criterion",
         %{conn: conn, scope: scope, admin: admin} do
      {doc, epoch} = claimed_task!(conn, scope, admin, [criterion(@merge_gate)])

      resp =
        conn
        |> authed(admin)
        |> post("/v1/tasks/#{doc.doc_id}/stamp", Jason.encode!(merge_gated_stamp(epoch)))

      assert resp.status == 200, resp.resp_body
      [row] = stored(doc).content["acceptance_criteria"]
      assert row["met"] == true
    end

    test "claim by id: criteria_unstated_override claims a criteria-less row",
         %{conn: conn, scope: scope, admin: admin} do
      doc = mk_task!(scope, %{"acceptance_criteria" => []})

      resp =
        conn
        |> authed(admin)
        |> post(
          "/v1/tasks/#{doc.doc_id}/claim",
          Jason.encode!(%{worker_id: "w-1", criteria_unstated_override: @reason})
        )

      assert resp.status == 200, resp.resp_body
      assert stored(doc).content["claim"]["criteria_unstated_override"] == @reason
    end

    test "claim by id and queue claim: execution_policy_override is frozen into the claim",
         %{conn: conn, scope: scope, admin: admin} do
      policy = %{"version" => 1, "model" => "override-model"}
      doc = mk_task!(scope)

      by_id =
        conn
        |> authed(admin)
        |> post(
          "/v1/tasks/#{doc.doc_id}/claim",
          Jason.encode!(%{worker_id: "w-1", execution_policy_override: policy})
        )

      assert by_id.status == 200, by_id.resp_body

      assert stored(doc).content["claim"]["execution_policy"]["resolved"]["model"] ==
               "override-model"

      phase = uniq("override-phase")
      queued = mk_task!(scope, %{"parent_id" => phase})

      queue =
        conn
        |> authed(admin)
        |> post(
          "/v1/tasks/claim",
          Jason.encode!(%{worker_id: "w-1", phase_id: phase, execution_policy_override: policy})
        )

      assert queue.status == 200, queue.resp_body
      assert Jason.decode!(queue.resp_body)["ok"] == true

      assert stored(queued).content["claim"]["execution_policy"]["resolved"]["model"] ==
               "override-model"
    end
  end

  describe "a read+write token without an override is unaffected" do
    test "queue claim, stamp and close pass", %{conn: conn, scope: scope, member: member} do
      phase = uniq("member-phase")
      doc = mk_task!(scope, %{"parent_id" => phase, "acceptance_criteria" => [criterion("work")]})

      claim =
        conn
        |> authed(member)
        |> post("/v1/tasks/claim", Jason.encode!(%{worker_id: "w-member", phase_id: phase}))

      assert claim.status == 200, claim.resp_body
      epoch = Jason.decode!(claim.resp_body)["doc"]["claim"]["epoch"]

      stamp =
        conn
        |> authed(member)
        |> post(
          "/v1/tasks/#{doc.doc_id}/stamp",
          Jason.encode!(%{
            worker_id: "w-member",
            observed_epoch: epoch,
            criterion: 0,
            criterion_text: "work",
            met: true,
            evidence: "tests green at abc1234"
          })
        )

      assert stamp.status == 200, stamp.resp_body

      close = close(conn, member, doc, %{worker_id: "w-member", observed_epoch: epoch})
      assert close.status == 200, close.resp_body
      assert stored(doc).content["lifecycle_status"] == "done"
    end

    test "claim by id passes", %{conn: conn, scope: scope, member: member} do
      doc = mk_task!(scope)

      resp =
        conn
        |> authed(member)
        |> post("/v1/tasks/#{doc.doc_id}/claim", Jason.encode!(%{worker_id: "w-member"}))

      assert resp.status == 200, resp.resp_body
    end

    test "a blank override is not an override", %{conn: conn, scope: scope, member: member} do
      doc = mk_task!(scope)

      claim =
        conn
        |> authed(member)
        |> post(
          "/v1/tasks/#{doc.doc_id}/claim",
          Jason.encode!(%{worker_id: "w-member", criteria_unstated_override: "  "})
        )

      assert claim.status == 200, claim.resp_body
      epoch = Jason.decode!(claim.resp_body)["doc"]["claim"]["epoch"]

      resp =
        close(conn, member, doc, %{
          worker_id: "w-member",
          observed_epoch: epoch,
          holder_override: "",
          criteria_override: "   "
        })

      assert resp.status == 200, resp.resp_body
    end

    test "merge-gated spelled off is not an override",
         %{conn: conn, scope: scope, admin: admin, member: member} do
      {doc, epoch} = claimed_task!(conn, scope, admin, [criterion("work")])

      resp =
        conn
        |> authed(member)
        |> post(
          "/v1/tasks/#{doc.doc_id}/stamp",
          Jason.encode!(%{
            "worker_id" => "w-1",
            "observed_epoch" => epoch,
            "criterion" => 0,
            "criterion_text" => "work",
            "met" => true,
            "evidence" => "tests green at abc1234",
            "merge_gated" => "false"
          })
        )

      assert resp.status == 200, resp.resp_body
    end

    test "cancel over unmet criteria needs no override",
         %{conn: conn, scope: scope, admin: admin, member: member} do
      {doc, epoch} = claimed_task!(conn, scope, admin, [criterion("never done")])

      resp =
        close(conn, member, doc, %{
          worker_id: "w-1",
          observed_epoch: epoch,
          lifecycle_status: "cancelled",
          reason: "superseded by another task"
        })

      assert resp.status == 200, resp.resp_body
      assert stored(doc).content["lifecycle_status"] == "cancelled"
    end
  end

  # ── fixtures ──────────────────────────────────────────────────────────────

  # One request per {route, field} that a read+write token sends. The row each
  # one names is set up by the admin token, so the 403 is the only thing the
  # member's request can be answered with.
  defp refused_probe(conn, scope, admin, :close, field) do
    {doc, epoch} = claimed_task!(conn, scope, admin, [criterion("not done yet")])
    body = %{"worker_id" => "w-1", "observed_epoch" => epoch, field => @reason}
    {doc, "/v1/tasks/#{doc.doc_id}/close", body}
  end

  defp refused_probe(conn, scope, admin, :stamp, "merge_gated") do
    {doc, epoch} = claimed_task!(conn, scope, admin, [criterion(@merge_gate)])
    {doc, "/v1/tasks/#{doc.doc_id}/stamp", merge_gated_stamp(epoch)}
  end

  defp refused_probe(_conn, scope, _admin, :claim_by_id, field) do
    doc = mk_task!(scope, %{"acceptance_criteria" => []})
    {doc, "/v1/tasks/#{doc.doc_id}/claim", %{"worker_id" => "w-member", field => value(field)}}
  end

  defp refused_probe(_conn, scope, _admin, :claim, field) do
    phase = uniq("refused-phase")
    doc = mk_task!(scope, %{"parent_id" => phase})
    body = %{"worker_id" => "w-member", "phase_id" => phase, field => value(field)}
    {doc, "/v1/tasks/claim", body}
  end

  defp value("execution_policy_override"), do: %{"version" => 1, "model" => "override-model"}
  defp value(_field), do: @reason

  defp merge_gated_stamp(epoch) do
    %{
      "worker_id" => "w-1",
      "observed_epoch" => epoch,
      "criterion" => 0,
      "criterion_text" => @merge_gate,
      "met" => true,
      "evidence" => "PR #1 merged as abc1234",
      "merge_gated" => @reason
    }
  end

  defp criterion(text, met \\ false), do: %{"criterion" => text, "met" => met}

  # A row claimed by "w-1" through the admin token. A criteria-less row is
  # claimed with the criteria-unstated override, which only the admin may send.
  defp claimed_task!(conn, scope, admin, criteria) do
    doc = mk_task!(scope, %{"acceptance_criteria" => criteria})

    body =
      if criteria == [],
        do: %{worker_id: "w-1", criteria_unstated_override: "fixture row"},
        else: %{worker_id: "w-1"}

    resp = conn |> authed(admin) |> post("/v1/tasks/#{doc.doc_id}/claim", Jason.encode!(body))
    assert resp.status == 200, "fixture claim refused: #{resp.resp_body}"
    {doc, Jason.decode!(resp.resp_body)["doc"]["claim"]["epoch"]}
  end

  defp close(conn, token, doc, body) do
    conn |> authed(token) |> post("/v1/tasks/#{doc.doc_id}/close", Jason.encode!(body))
  end

  defp mk_task!(scope, content_extra \\ %{}) do
    doc_id = uniq("override-gate")

    content =
      Map.merge(
        %{
          "kind" => "task",
          "brief" => Barkpark.TaskBriefFixtures.brief(),
          "lifecycle_status" => "open",
          "acceptance_criteria" => [criterion("the fixture is closeable", true)]
        },
        content_extra
      )

    {:ok, doc} =
      Content.create_document(
        "task",
        %{"doc_id" => doc_id, "title" => doc_id, "content" => content},
        @dataset,
        scope
      )

    doc
  end

  defp stored(%Document{id: id}), do: Repo.get!(Document, id)

  defp snapshot(%Document{} = doc) do
    fresh = stored(doc)

    %{
      content: fresh.content,
      rev: fresh.rev,
      events:
        Repo.aggregate(from(e in MutationEvent, where: e.doc_id == ^fresh.doc_id), :count, :id)
    }
  end

  # The tier `/tokens/elevated` mints for a delegated worker: no owner, the
  # permissions named here and nothing else.
  defp mint_token!(permissions) do
    raw = "barkpark-test-override-gate-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Auth.create_token(
        raw,
        "test-override-gate",
        "test",
        permissions,
        TenancyFixtures.default_workspace_id!()
      )

    raw
  end

  defp token_permissions(raw) do
    Repo.get_by!(Barkpark.Auth.ApiToken, token_hash: Barkpark.Auth.ApiToken.hash_token(raw)).permissions
  end

  defp authed(conn, raw) do
    conn
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
  end

  defp register_schemas!(scope) do
    for schema_def <- Tasks.schema_definitions(@dataset) do
      attrs =
        schema_def
        |> Map.from_struct()
        |> Map.drop([:__meta__, :id, :inserted_at, :updated_at])
        |> Map.new(fn {k, v} -> {to_string(k), v} end)

      {:ok, _} = Content.upsert_schema(attrs, @dataset, scope)
    end
  end

  defp uniq(prefix), do: "#{prefix}-#{System.unique_integer([:positive])}"
end
