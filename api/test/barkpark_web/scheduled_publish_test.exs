defmodule BarkparkWeb.ScheduledPublishTest do
  @moduledoc """
  Scheduled publish of a draft (task-8e88b5539acafdae). Owner decision
  2026-10-10: the publish runs AS the person who scheduled it, their identity
  goes into history, and it is refused if they lost write access by then.
  """
  # @impacted-by lib/barkpark/content/scheduled_publishes.ex
  # @impacted-by lib/barkpark/content/lifecycle.ex
  # @impacted-by lib/barkpark/content/publish_approval.ex
  use BarkparkWeb.ConnCase, async: false
  use Oban.Testing, repo: Barkpark.Repo

  import Ecto.Query

  alias Barkpark.{Auth, Content, Repo, TenancyFixtures}
  alias Barkpark.Content.{CallerContext, MutationEvent, Revision, ScheduledPublishes}
  alias Barkpark.Content.Workers.ScheduledPublishWorker
  alias Barkpark.Tenancy.Auth, as: TenancyAuth
  alias Barkpark.Tenancy.Membership

  @dataset "production"
  @type_name "notice"

  setup tags do
    fields = [
      %{"name" => "title", "title" => "Title", "type" => "string"}
      | Map.get(tags, :extra_fields, [])
    ]

    {:ok, _} =
      Content.upsert_schema(
        %{
          "name" => @type_name,
          "title" => "Notice",
          "visibility" => "public",
          "fields" => fields
        },
        @dataset
      )

    %{ws_id: TenancyFixtures.default_workspace_id!()}
  end

  @tag extra_fields: [
         %{"name" => "author", "type" => "reference", "validation" => %{"required" => true}}
       ]
  test "a scheduled publish records the schema refusal and keeps the draft", %{ws_id: ws_id} do
    {raw, _} = token!(ws_id)
    {id, draft} = new_draft!()

    assert %{"schedule" => %{"_id" => schedule_id}} =
             raw
             |> schedule(%{"id" => id, "type" => @type_name, "publishAt" => future()})
             |> json_response(201)

    assert :ok = perform_job(ScheduledPublishWorker, %{"id" => schedule_id})
    assert {:ok, %{status: "failed", reason: "author: Required"}} = fetch(schedule_id)
    assert {:ok, %{rev: rev}} = Content.get_document(draft.doc_id, @type_name, @dataset)
    assert rev == draft.rev
    refute published?(id)
  end

  defp token!(ws_id, perms \\ ~w(read write publish)) do
    raw = "sched-#{System.unique_integer([:positive])}"
    {:ok, token} = Auth.create_token(raw, "sched", @dataset, perms, ws_id)
    {raw, token}
  end

  defp new_draft! do
    id = "sched-doc-#{System.unique_integer([:positive])}"

    {:ok, draft} =
      Content.create_document(@type_name, %{"doc_id" => id, "title" => "D"}, @dataset)

    {id, draft}
  end

  defp future(seconds \\ 3600),
    do: DateTime.utc_now() |> DateTime.add(seconds) |> DateTime.to_iso8601()

  defp authed(raw) do
    scoped_conn()
    |> put_req_header("authorization", "Bearer " <> raw)
    |> put_req_header("content-type", "application/json")
  end

  defp approved_schedule(type, id, dataset, time, opts) do
    opts = BarkparkWeb.PublishReviewTestHelpers.approved_opts(id, type, dataset, opts)
    ScheduledPublishes.schedule(type, id, dataset, time, opts)
  end

  defp schedule(raw, body) do
    approved =
      BarkparkWeb.PublishReviewTestHelpers.approve_token(raw, @dataset, body["id"], body["type"])

    submit_schedule(raw, Map.merge(body, approved))
  end

  defp submit_schedule(raw, body),
    do: raw |> authed() |> post("/v1/data/schedules/#{@dataset}", Jason.encode!(body))

  defp published?(id), do: match?({:ok, _}, Content.get_document(id, @type_name, @dataset))

  defp events(id, kind) do
    Repo.all(
      from e in MutationEvent,
        where: e.doc_id == ^"drafts.#{id}" and e.mutation == ^kind,
        select: e.id
    )
  end

  test "schedule, list, then the job publishes AS the scheduler", %{ws_id: ws_id} do
    {raw, token} = token!(ws_id)
    {id, _} = new_draft!()

    body =
      schedule(raw, %{"id" => id, "type" => @type_name, "publishAt" => future()})
      |> json_response(201)

    sched = body["schedule"]
    assert sched["status"] == "scheduled"
    assert sched["documentId"] == id
    assert sched["scheduledBy"]["kind"] == "api_token"
    assert sched["scheduledBy"]["id"] == token.id
    assert_enqueued(worker: ScheduledPublishWorker, args: %{id: sched["_id"]})
    assert [_] = events(id, "schedule")

    listed =
      raw |> authed() |> get("/v1/data/schedules/#{@dataset}?id=#{id}") |> json_response(200)

    assert [%{"_id" => listed_id}] = listed["result"]["schedules"]
    assert listed_id == sched["_id"]
    refute published?(id)

    assert :ok = perform_job(ScheduledPublishWorker, %{"id" => sched["_id"]})

    {:ok, live} = Content.get_document(id, @type_name, @dataset)
    audit = Repo.get_by!(Content.PublishApproval, published_rev: live.rev)
    assert audit.actor_id == token.id
    assert audit.draft_rev == sched["ifRevisionID"]
    assert {:ok, %{status: "published"}} = fetch(sched["_id"])

    # History names the scheduler, not a system user.
    rev =
      Repo.one(
        from r in Revision,
          where: r.doc_id == ^id and r.action == "publish",
          order_by: [desc: r.inserted_at],
          limit: 1
      )

    assert rev.actor_kind == "api_token"
    assert rev.actor_id == token.id
  end

  test "a user scheduler is named in history", %{ws_id: ws_id} do
    user =
      Barkpark.AccountsFixtures.register_user(
        "sched-#{System.unique_integer([:positive])}@example.com"
      )

    {:ok, _} = TenancyAuth.create_membership(ws_id, user.id, "member", "user")
    {id, _} = new_draft!()

    {:ok, row} =
      approved_schedule(@type_name, id, @dataset, future(),
        caller_context: CallerContext.from_user(user.id, load_grants: false),
        workspace_id: ws_id
      )

    assert {:ok, %{status: "published"}} = ScheduledPublishes.run(row.id)
    assert published?(id)

    rev =
      Repo.one(
        from r in Revision,
          where: r.doc_id == ^id and r.action == "publish",
          order_by: [desc: r.inserted_at],
          limit: 1
      )

    assert rev.actor_kind == "user"
    assert rev.actor_id == user.id
    assert rev.actor_user_id == user.id
  end

  describe "refused when the scheduler lost write access by then" do
    test "a user removed from the workspace", %{ws_id: ws_id} do
      user =
        Barkpark.AccountsFixtures.register_user(
          "sched-#{System.unique_integer([:positive])}@example.com"
        )

      {:ok, seat} = TenancyAuth.create_membership(ws_id, user.id, "member", "user")
      {id, _} = new_draft!()

      {:ok, row} =
        approved_schedule(@type_name, id, @dataset, future(),
          caller_context: CallerContext.from_user(user.id, load_grants: false),
          workspace_id: ws_id
        )

      Repo.delete!(seat)

      assert {:ok, %{status: "refused", reason: reason}} = ScheduledPublishes.run(row.id)
      assert reason =~ "no longer has write access"
      refute published?(id)
      assert [_] = events(id, "unschedule")
    end

    test "a token whose seat lost write (control: same token publishes while seated)",
         %{ws_id: ws_id} do
      {_raw, token} = token!(ws_id)
      {id, _} = new_draft!()
      ctx = CallerContext.from_token(token, workspace_id: ws_id)

      {:ok, row} =
        approved_schedule(@type_name, id, @dataset, future(),
          caller_context: ctx,
          workspace_id: ws_id
        )

      Membership
      |> Repo.get_by!(principal_id: token.id, principal_type: "api_token", workspace_id: ws_id)
      |> Repo.delete!()

      assert {:ok, %{status: "refused"}} = ScheduledPublishes.run(row.id)
      refute published?(id)

      # Control: the same shape publishes while the seat exists.
      {_raw2, token2} = token!(ws_id)
      {id2, _} = new_draft!()

      {:ok, row2} =
        approved_schedule(@type_name, id2, @dataset, future(),
          caller_context: CallerContext.from_token(token2, workspace_id: ws_id),
          workspace_id: ws_id
        )

      assert {:ok, %{status: "published"}} = ScheduledPublishes.run(row2.id)
      assert published?(id2)
    end

    test "a revoked token", %{ws_id: ws_id} do
      {_raw, token} = token!(ws_id)
      {id, _} = new_draft!()

      {:ok, row} =
        approved_schedule(@type_name, id, @dataset, future(),
          caller_context: CallerContext.from_token(token, workspace_id: ws_id),
          workspace_id: ws_id
        )

      {:ok, _} = Auth.revoke_token(token)

      assert {:ok, %{status: "refused", reason: reason}} = ScheduledPublishes.run(row.id)
      assert reason =~ "revoked or expired"
      refute published?(id)
    end
  end

  test "the list reads soonest first; order=desc reads the latest first", %{ws_id: ws_id} do
    {raw, _} = token!(ws_id)

    ids =
      for secs <- [7200, 3600, 10_800] do
        {id, _} = new_draft!()

        schedule(raw, %{"id" => id, "type" => @type_name, "publishAt" => future(secs)})
        |> json_response(201)

        id
      end

    [late, soon, latest] = ids

    listed = fn query ->
      raw
      |> authed()
      |> get("/v1/data/schedules/#{@dataset}?type=#{@type_name}" <> query)
      |> json_response(200)
      |> get_in(["result", "schedules"])
      |> Enum.map(& &1["documentId"])
      |> Enum.filter(&(&1 in ids))
    end

    assert listed.("") == [soon, late, latest]
    assert listed.("&order=asc") == [soon, late, latest]
    assert listed.("&order=desc") == [latest, late, soon]
    # Anything else keeps the default, as a server without the parameter does.
    assert listed.("&order=sideways") == [soon, late, latest]
  end

  test "status takes a comma list of statuses; an unknown status is 400", %{ws_id: ws_id} do
    {raw, _} = token!(ws_id)

    [pending, paused, cancelled] =
      for _ <- 1..3 do
        {id, _} = new_draft!()

        sched =
          schedule(raw, %{"id" => id, "type" => @type_name, "publishAt" => future()})
          |> json_response(201)

        {id, sched["schedule"]["_id"]}
      end

    base = "/v1/data/schedules/#{@dataset}"
    raw |> authed() |> post("#{base}/#{elem(paused, 1)}/pause", "{}") |> json_response(200)
    raw |> authed() |> delete("#{base}/#{elem(cancelled, 1)}") |> json_response(200)

    ids = Enum.map([pending, paused, cancelled], &elem(&1, 0))
    get_list = fn query -> raw |> authed() |> get("#{base}?type=#{@type_name}" <> query) end

    listed = fn query ->
      query
      |> get_list.()
      |> json_response(200)
      |> get_in(["result", "schedules"])
      |> Enum.map(& &1["documentId"])
      |> Enum.filter(&(&1 in ids))
      |> Enum.sort()
    end

    assert listed.("&status=scheduled,paused") == Enum.sort([elem(pending, 0), elem(paused, 0)])
    assert listed.("") == [elem(pending, 0)]
    assert listed.("&status=cancelled") == [elem(cancelled, 0)]
    assert listed.("&status=all") == Enum.sort(ids)

    for bad <- ["&status=pending", "&status[]=x", "&status=", "&status=scheduled,nope"] do
      body = bad |> get_list.() |> json_response(400)
      assert body["error"]["code"] == "malformed"
      assert body["error"]["message"] =~ "scheduled, paused"
    end
  end

  # task-44cfe871ea0edc30: the index pages; without limit/offset it reads as before.
  test "the list pages with limit and offset; nextOffset walks every row once", %{ws_id: ws_id} do
    {raw, _} = token!(ws_id)
    type = "page-#{System.unique_integer([:positive])}"

    {:ok, _} =
      Content.upsert_schema(
        %{"name" => type, "title" => "Paged", "visibility" => "public", "fields" => []},
        @dataset
      )

    ids =
      for secs <- [3600, 7200, 7200, 10_800, 14_400] do
        id = "sched-page-#{System.unique_integer([:positive])}"
        {:ok, _} = Content.create_document(type, %{"doc_id" => id}, @dataset)

        schedule(raw, %{"id" => id, "type" => type, "publishAt" => future(secs)})
        |> json_response(201)

        id
      end

    read = fn query ->
      raw
      |> authed()
      |> get("/v1/data/schedules/#{@dataset}?type=#{type}" <> query)
      |> json_response(200)
      |> Map.fetch!("result")
    end

    whole = read.("")

    assert whole["page"] == %{
             "limit" => 500,
             "offset" => 0,
             "hasMore" => false,
             "nextOffset" => nil
           }

    all = Enum.map(whole["schedules"], & &1["documentId"])
    assert Enum.sort(all) == Enum.sort(ids)

    walk = fn walk, offset, acc ->
      page = read.("&limit=2&offset=#{offset}")
      assert page["page"]["limit"] == 2
      assert page["page"]["hasMore"] == (page["page"]["nextOffset"] != nil)
      acc = acc ++ Enum.map(page["schedules"], & &1["documentId"])

      case page["page"]["nextOffset"] do
        nil -> acc
        next -> walk.(walk, next, acc)
      end
    end

    # Pages in the list's own order, the 7200 tie included: no row twice, none missed.
    assert walk.(walk, 0, []) == all
    assert read.("&limit=2&offset=4")["page"]["nextOffset"] == nil
    assert read.("&limit=2&offset=9")["schedules"] == []

    # Not a positive integer: the default, as an unknown order is.
    for bad <- ["0", "-3", "two", "2.5"] do
      assert read.("&limit=#{bad}")["page"]["limit"] == 500
    end

    assert read.("&offset=-1")["page"]["offset"] == 0
    assert read.("&limit=9999")["page"]["limit"] == 500
  end

  test "cancel: the schedule ends, the job does nothing, the draft stays", %{ws_id: ws_id} do
    {raw, _} = token!(ws_id)
    {id, _} = new_draft!()

    sched =
      schedule(raw, %{"id" => id, "type" => @type_name, "publishAt" => future()})
      |> json_response(201)
      |> Map.fetch!("schedule")

    cancelled =
      raw
      |> authed()
      |> delete("/v1/data/schedules/#{@dataset}/#{sched["_id"]}")
      |> json_response(200)

    assert cancelled["schedule"]["status"] == "cancelled"
    assert [_] = events(id, "unschedule")

    assert :ok = perform_job(ScheduledPublishWorker, %{"id" => sched["_id"]})
    refute published?(id)

    # A second cancel is a conflict, not a silent success.
    assert raw
           |> authed()
           |> delete("/v1/data/schedules/#{@dataset}/#{sched["_id"]}")
           |> json_response(409)
  end

  # task-29663e18251a8b4c: cancelled schedules can expire; nothing else ever does.
  test "the sweep deletes cancelled schedules past the window, never pending, paused or finished",
       %{ws_id: ws_id} do
    alias Barkpark.Content.ScheduledPublish
    alias Barkpark.Content.Workers.ScheduledPublishSweeper

    {raw, _} = token!(ws_id)

    rows =
      for _ <- 1..5 do
        {id, _} = new_draft!()

        schedule(raw, %{"id" => id, "type" => @type_name, "publishAt" => future()})
        |> json_response(201)
        |> get_in(["schedule", "_id"])
      end

    [old_cancelled, new_cancelled, pending, paused, old_finished] = rows

    for id <- [old_cancelled, new_cancelled] do
      raw |> authed() |> delete("/v1/data/schedules/#{@dataset}/#{id}") |> json_response(200)
    end

    raw
    |> authed()
    |> post("/v1/data/schedules/#{@dataset}/#{paused}/pause")
    |> json_response(200)

    long_ago = DateTime.add(DateTime.utc_now(), -31 * 86_400)

    Repo.update_all(from(s in ScheduledPublish, where: s.id == ^old_cancelled),
      set: [completed_at: long_ago]
    )

    # A finished row and the live ones, all old: kept whatever their age.
    Repo.update_all(from(s in ScheduledPublish, where: s.id == ^old_finished),
      set: [status: "missed", completed_at: long_ago]
    )

    Repo.update_all(from(s in ScheduledPublish, where: s.id in ^[pending, paused]),
      set: [updated_at: long_ago, inserted_at: long_ago]
    )

    # Off by default: no window configured, nothing goes.
    assert Barkpark.Content.ScheduledPublishes.cancelled_ttl_days() == nil
    assert {:ok, %{deleted: 0}} = perform_job(ScheduledPublishSweeper, %{})
    assert Repo.get(ScheduledPublish, old_cancelled)

    assert {:ok, %{deleted: deleted}} = perform_job(ScheduledPublishSweeper, %{"days" => 30})
    assert deleted >= 1
    refute Repo.get(ScheduledPublish, old_cancelled)

    for id <- [new_cancelled, pending, paused, old_finished] do
      assert Repo.get(ScheduledPublish, id), "kept #{id}"
    end

    assert Repo.get(ScheduledPublish, pending).status == "scheduled"
    assert Repo.get(ScheduledPublish, paused).status == "paused"

    # With the window at 0 days, the other cancelled one goes too; still nothing else.
    assert {:ok, %{deleted: _}} = perform_job(ScheduledPublishSweeper, %{"days" => 0})
    refute Repo.get(ScheduledPublish, new_cancelled)
    for id <- [pending, paused, old_finished], do: assert(Repo.get(ScheduledPublish, id))

    # A purged schedule's job, still waiting, does nothing.
    assert :ok = perform_job(ScheduledPublishWorker, %{"id" => old_cancelled})
  end

  test "pause keeps the time and runs nothing; resume re-arms it; a paused one can be cancelled",
       %{ws_id: ws_id} do
    {raw, _} = token!(ws_id)
    {id, _} = new_draft!()

    sched =
      schedule(raw, %{"id" => id, "type" => @type_name, "publishAt" => future()})
      |> json_response(201)
      |> Map.fetch!("schedule")

    base = "/v1/data/schedules/#{@dataset}/#{sched["_id"]}"
    post_json = fn path, body -> raw |> authed() |> post(path, Jason.encode!(body)) end

    paused = post_json.(base <> "/pause", %{}) |> json_response(200)
    assert paused["schedule"]["status"] == "paused"
    assert paused["schedule"]["publishAt"] == sched["publishAt"]
    refute_enqueued(worker: ScheduledPublishWorker, args: %{id: sched["_id"]})
    assert :ok = perform_job(ScheduledPublishWorker, %{"id" => sched["_id"]})
    refute published?(id)
    assert post_json.(base <> "/pause", %{}) |> json_response(409)

    later = future(7200)
    resumed = post_json.(base <> "/resume", %{"publishAt" => later}) |> json_response(200)
    assert resumed["schedule"]["status"] == "scheduled"
    {:ok, want, _} = DateTime.from_iso8601(later)
    {:ok, got, _} = DateTime.from_iso8601(resumed["schedule"]["publishAt"])
    assert DateTime.compare(want, got) == :eq
    assert_enqueued(worker: ScheduledPublishWorker, args: %{id: sched["_id"]})
    assert post_json.(base <> "/resume", %{}) |> json_response(409)

    # Paused again, then cancelled (Delete schedule on a paused one).
    assert post_json.(base <> "/pause", %{}) |> json_response(200)

    assert raw |> authed() |> delete(base) |> json_response(200) |> get_in(["schedule", "status"]) ==
             "cancelled"
  end

  test "a pinned rev that moved fails the schedule and leaves the draft", %{ws_id: ws_id} do
    {raw, _} = token!(ws_id)
    {id, draft} = new_draft!()

    sched =
      schedule(raw, %{
        "id" => id,
        "type" => @type_name,
        "publishAt" => future(),
        "ifRevisionID" => draft.rev
      })
      |> json_response(201)
      |> Map.fetch!("schedule")

    {:ok, _} =
      Content.upsert_document(@type_name, %{"doc_id" => id, "title" => "Edited"}, @dataset)

    assert {:ok, %{status: "failed", reason: reason}} = ScheduledPublishes.run(sched["_id"])
    assert reason =~ "draft changed"
    refute published?(id)
  end

  test "scheduling without the publisher's confirmation refuses the draft", %{ws_id: ws_id} do
    {raw, _} = token!(ws_id)
    {id, _} = new_draft!()
    request = %{"id" => id, "type" => @type_name, "publishAt" => future()}

    assert json_response(submit_schedule(raw, request), 428)["error"]["code"] ==
             "publish_approval_required"

    assert events(id, "schedule") == []
  end

  test "a second scheduler cannot submit another token's review", %{ws_id: ws_id} do
    {reviewer, _} = token!(ws_id)
    {other, _} = token!(ws_id)
    {id, draft} = new_draft!()

    approval =
      BarkparkWeb.PublishReviewTestHelpers.approve_token(reviewer, @dataset, id, @type_name)

    body = Map.put(approval, "publishAt", future())

    assert json_response(submit_schedule(other, body), 409)["error"]["code"] ==
             "publish_review_stale"

    assert events(id, "schedule") == []
    assert {:ok, stored} = Content.get_document(draft.doc_id, @type_name, @dataset)

    assert {stored.id, stored.rev, stored.title, stored.content} ==
             {draft.id, draft.rev, draft.title, draft.content}

    refute published?(id)
  end

  test "a legacy schedule without approval evidence cannot publish", %{ws_id: ws_id} do
    {raw, _} = token!(ws_id)
    {id, draft} = new_draft!()
    request = %{"id" => id, "type" => @type_name, "publishAt" => future()}
    schedule_id = schedule(raw, request) |> json_response(201) |> get_in(["schedule", "_id"])
    {:ok, row} = fetch(schedule_id)
    assert is_binary(row.approval_digest)
    row |> Ecto.Changeset.change(approval_digest: nil, draft_rev: nil) |> Repo.update!()

    assert {:ok, %{status: "failed", reason: reason}} = ScheduledPublishes.run(schedule_id)
    assert reason =~ "review is missing"
    assert {:ok, stored} = Content.get_document(draft.doc_id, @type_name, @dataset)

    assert {stored.id, stored.rev, stored.title, stored.content} ==
             {draft.id, draft.rev, draft.title, draft.content}

    refute published?(id)
    refute Repo.get_by(Content.PublishApproval, draft_id: draft.id)
  end

  describe "only the reviewed revision can replace a published row" do
    # The job runs inline. Queue timing, retries and concurrent database sessions are out of scope.
    @describetag :revision_contract
    @describetag timeout: 10_000
    @describetag extra_fields: [%{"name" => "body", "type" => "string"}]

    setup %{ws_id: ws_id} do
      {raw, token} = token!(ws_id)
      {id, _} = new_draft!()
      {:ok, base} = Content.publish_document(id, @type_name, @dataset)
      draft = save!(id, "Reviewed")

      review =
        raw
        |> authed()
        |> post("/v1/data/publish-review/#{@dataset}", %{"id" => id, "type" => @type_name})
        |> json_response(200)

      assert review["draftRevision"] == draft.rev
      assert review["publishedRevision"] == base.rev
      assert review["result"] == %{"title" => draft.title, "content" => draft.content}

      # No ifRevisionID. The server must carry the reviewed revision on its own.
      request = %{
        "id" => id,
        "type" => @type_name,
        "publishAt" => future(),
        "publishApproval" => %{"confirm" => true, "review" => review["review"]}
      }

      %{
        raw: raw,
        actor: token.id,
        id: id,
        base: base,
        draft: draft,
        review: review,
        request: request
      }
    end

    test "an edit between review and scheduling needs a new review", ctx do
      edited = save!(ctx.id, "Edited")
      assert_stale_schedule(ctx, ctx.request, edited)
    end

    test "a new published revision invalidates review even with identical public values", ctx do
      # Change only the base revision so neither the draft pin nor the diff can detect it.
      base = Repo.update!(Ecto.Changeset.change(ctx.base, rev: Content.Writer.generate_rev()))
      refute base.rev == ctx.base.rev
      assert_stale_schedule(%{ctx | base: base}, ctx.request, ctx.draft)
    end

    @tag :edit_and_restore
    test "restoring the reviewed content still requires a new review", ctx do
      edited = save!(ctx.id, "Edited")
      refute edited.content == ctx.draft.content
      restored = save!(ctx.id, "Reviewed")

      assert {restored.id, restored.title, restored.content} ==
               {ctx.draft.id, ctx.draft.title, ctx.draft.content}

      refute restored.rev in [ctx.draft.rev, edited.rev]
      assert_stale_schedule(ctx, ctx.request, restored)
    end

    test "a review for the same document in another dataset is stale", ctx do
      save!(ctx.id, "Reviewed", "staging")

      other =
        BarkparkWeb.PublishReviewTestHelpers.approve_token(ctx.raw, "staging", ctx.id, @type_name)

      assert_stale_schedule(ctx, Map.merge(ctx.request, other), ctx.draft)
    end

    @changed "the draft changed after it was scheduled"
    @stale "the review is missing or stale. Review the document and schedule it again."

    worker_states = [
      unchanged: nil,
      edit_before_worker: @changed,
      edit_between_reads: @changed,
      missing_digest: @stale,
      mismatched_digest: @stale,
      other_actor: @stale
    ]

    assert length(worker_states) == 6

    for {state, reason} <- worker_states do
      @tag state: state, reason: reason
      test "worker with #{state}", ctx do
        %{"schedule" => %{"_id" => job, "ifRevisionID" => pin}} =
          submit_schedule(ctx.raw, ctx.request) |> json_response(201)

        assert pin == ctx.draft.rev
        {:ok, row} = fetch(job)
        assert row.draft_rev == pin
        assert is_binary(row.approval_digest) and row.approval_digest != ""

        before_job = prepare_job(ctx, row)

        assert :ok = perform_job(ScheduledPublishWorker, %{"id" => job})

        expected_draft =
          if ctx.state == :edit_between_reads do
            assert_received {:edited, edited}
            refute edited.rev == pin
            edited
          else
            before_job
          end

        {:ok, finished} = fetch(job)
        assert finished.reason == ctx.reason

        if ctx.state == :unchanged do
          assert finished.status == "published"
          assert {:ok, live} = Content.get_document(ctx.id, @type_name, @dataset)
          assert %{"title" => live.title, "content" => live.content} == ctx.review["result"]
          refute live.rev in [ctx.base.rev, pin]

          assert {:error, :not_found} =
                   Content.get_document(ctx.draft.doc_id, @type_name, @dataset)

          audit = Repo.get_by!(Content.PublishApproval, published_rev: live.rev)

          assert {audit.draft_id, audit.draft_rev, audit.base_rev} ==
                   {ctx.draft.id, pin, ctx.base.rev}

          assert {audit.actor_id, audit.diff_digest} == {ctx.actor, ctx.review["diffDigest"]}
        else
          assert finished.status == "failed"
          assert_versions_preserved(ctx, expected_draft)
        end
      end
    end
  end

  defp prepare_job(%{state: :edit_before_worker} = ctx, _) do
    edited = save!(ctx.id, "Edited")
    refute edited.rev == ctx.draft.rev
    edited
  end

  defp prepare_job(ctx, row) do
    case ctx.state do
      :unchanged ->
        :ok

      :edit_between_reads ->
        edit_on_publish(ctx.id)

      :missing_digest ->
        Repo.update!(Ecto.Changeset.change(row, approval_digest: nil))

      :mismatched_digest ->
        Repo.update!(Ecto.Changeset.change(row, approval_digest: "wrong"))

      :other_actor ->
        {_, other} = token!(ctx.ws_id)
        Repo.update!(Ecto.Changeset.change(row, principal_id: other.id))
    end

    ctx.draft
  end

  defp save!(id, body, dataset \\ @dataset) do
    attrs = %{"doc_id" => id, "title" => "Notice", "content" => %{"body" => body}}
    {:ok, draft} = Content.upsert_document(@type_name, attrs, dataset)
    draft
  end

  # The synchronous start event falls after the worker's check and before
  # Lifecycle reads the draft. Only the process running this job may edit it.
  defp edit_on_publish(id) do
    key = make_ref()
    event = [:barkpark, :content, :lifecycle, :start]
    :ok = :telemetry.attach(key, event, &__MODULE__.edit_draft/4, {self(), id})
    on_exit(fn -> :telemetry.detach(key) end)
  end

  def edit_draft(_, _, %{op: :publish}, {pid, id}) when self() == pid,
    do: send(pid, {:edited, save!(id, "Edited")})

  def edit_draft(_, _, _, _), do: :ok

  defp assert_stale_schedule(ctx, request, draft) do
    assert json_response(submit_schedule(ctx.raw, request), 409)["error"]["code"] ==
             "publish_review_stale"

    refute Repo.get_by(Content.ScheduledPublish, doc_id: ctx.id)
    assert_versions_preserved(ctx, draft)
  end

  defp assert_versions_preserved(ctx, draft) do
    assert {:ok, stored} = Content.get_document(draft.doc_id, @type_name, @dataset)
    assert {:ok, live} = Content.get_document(ctx.id, @type_name, @dataset)
    fields = [:id, :rev, :title, :content]
    assert Map.take(stored, fields) == Map.take(draft, fields)
    assert Map.take(live, fields) == Map.take(ctx.base, fields)
    refute Repo.get_by(Content.PublishApproval, draft_id: ctx.draft.id)
  end

  describe "refusals at schedule time" do
    test "a past publishAt is 422", %{ws_id: ws_id} do
      {raw, _} = token!(ws_id)
      {id, _} = new_draft!()

      body =
        schedule(raw, %{"id" => id, "type" => @type_name, "publishAt" => future(-60)})
        |> json_response(422)

      assert body["error"]["code"] == "validation_failed"
    end

    test "a second pending schedule for the same document is 409", %{ws_id: ws_id} do
      {raw, _} = token!(ws_id)
      {id, _} = new_draft!()
      body = %{"id" => id, "type" => @type_name, "publishAt" => future()}

      assert schedule(raw, body) |> json_response(201)
      assert schedule(raw, body) |> json_response(409)
    end

    test "no draft is 404", %{ws_id: ws_id} do
      {raw, _} = token!(ws_id)

      assert submit_schedule(raw, %{
               "id" => "nope-#{System.unique_integer()}",
               "type" => @type_name,
               "publishAt" => future()
             })
             |> json_response(404)
    end

    test "a read-only token cannot schedule or cancel", %{ws_id: ws_id} do
      {raw, _} = token!(ws_id, ["read"])
      {id, _} = new_draft!()

      assert submit_schedule(raw, %{"id" => id, "type" => @type_name, "publishAt" => future()})
             |> json_response(403)

      assert raw
             |> authed()
             |> delete("/v1/data/schedules/#{@dataset}/#{Ecto.UUID.generate()}")
             |> json_response(403)
    end
  end

  defp fetch(id) do
    case Repo.get(Barkpark.Content.ScheduledPublish, id) do
      nil -> :error
      row -> {:ok, row}
    end
  end
end
