defmodule Barkpark.Sync.PusherTest do
  @moduledoc """
  The core PUSH seam, tested directly through the pure `Pusher.drain/3` with an
  INJECTED transport (invariant #7 — no network, no sleeps). Covers: happy-path
  cursor + doc-rev ledger advance; CAS conflict PRESERVES the loser and advances
  WITHOUT overwriting the remote (invariant #5); transient halt does NOT advance
  (invariant #3); phantom double-push reconciles without a conflict; task
  reconcile via the claim/epoch contract, NOT a content merge (invariant #6).
  """
  use Barkpark.DataCase, async: false

  import ExUnit.CaptureLog

  alias Barkpark.Content.MutationEvent
  alias Barkpark.Sync.{Pusher, PushConflict, PushCursor, PushDocRev}

  @dataset "test"

  test "mutate_url is SCOPED to /w/<ws>/p/<proj> (regression: live run caught the flat URL)" do
    ctx = %{
      url: "https://api.barkpark.cloud",
      workspace: "gyldendal",
      project: "default",
      dataset: "production"
    }

    assert Pusher.mutate_url(ctx) ==
             "https://api.barkpark.cloud/w/gyldendal/p/default/v1/data/mutate/production"
  end

  setup do
    %{source: "push-#{System.unique_integer([:positive])}", dataset: @dataset}
  end

  # workspace_id (charter D55) is a stamped attribution column on the push
  # ledger tables, NOT part of the {source, dataset[, …]} keys — nil here keeps
  # the drain mechanics identical while exercising the stamped write path.
  defp ctx(source), do: %{workspace_id: nil, source: source, dataset: @dataset}

  defp doc_event(id, doc_id, rev, opts \\ []) do
    %MutationEvent{
      id: id,
      dataset: @dataset,
      type: Keyword.get(opts, :type, "post"),
      doc_id: doc_id,
      mutation: Keyword.get(opts, :mutation, "create"),
      rev: rev,
      document: Keyword.get(opts, :document, %{"_id" => doc_id, "_type" => "post", "_rev" => rev})
    }
  end

  # A recording push_fun that forwards every call to the test process so we can
  # assert WHICH ids were pushed (and prove an id is NOT re-pushed).
  defp recording_push(test_pid, reply_fun) do
    fn _ctx, event, base ->
      send(test_pid, {:pushed, event.id, base})
      reply_fun.(event)
    end
  end

  test "happy path: acks advance the cursor to max id and update the doc-rev ledger",
       %{source: source} do
    test_pid = self()
    events = [doc_event(1, "a", "ra"), doc_event(2, "b", "rb"), doc_event(3, "c", "rc")]

    push = recording_push(test_pid, fn ev -> {:ok, "remote-#{ev.doc_id}"} end)
    funs = %{push_fun: push, claim_fun: nil, close_fun: nil}

    {results, cursor} = Pusher.drain(events, ctx(source), funs)

    assert results == [
             {1, {:ok, "remote-a"}},
             {2, {:ok, "remote-b"}},
             {3, {:ok, "remote-c"}}
           ]

    assert cursor == 3
    assert PushCursor.get(source, @dataset) == 3
    assert PushDocRev.get(source, @dataset, "a") == "remote-a"
    assert PushDocRev.get(source, @dataset, "b") == "remote-b"
    assert PushDocRev.get(source, @dataset, "c") == "remote-c"

    assert_received {:pushed, 1, nil}
    assert_received {:pushed, 2, nil}
    assert_received {:pushed, 3, nil}
  end

  test "CAS conflict PRESERVES the loser, advances, never overwrites the remote, no re-push",
       %{source: source} do
    test_pid = self()
    # intended rev "rx"; remote reports a DIFFERENT actual "r-other" → a TRUE conflict.
    event = doc_event(7, "x", "rx")

    push =
      recording_push(test_pid, fn _ev ->
        {:error, {:rev_mismatch, %{expected: "rbase", actual: "r-other"}}}
      end)

    funs = %{push_fun: push, claim_fun: nil, close_fun: nil}

    {results, cursor} = Pusher.drain([event], ctx(source), funs)

    assert results == [{7, {:conflict, :rev_mismatch}}]
    # advanced PAST the conflict (write-then-advance)…
    assert cursor == 7
    assert PushCursor.get(source, @dataset) == 7

    # …the loser is PRESERVED durably with the full local envelope.
    assert [row] = PushConflict.list_open(source, @dataset)
    assert row.event_id == 7
    assert row.kind == "rev_mismatch"
    assert row.local_document["_id"] == "x"
    assert row.expected_remote_rev == "rbase"
    assert row.actual_remote_rev == "r-other"

    # The remote was NOT overwritten: the doc-rev ledger holds no winning rev.
    assert PushDocRev.get(source, @dataset, "x") == nil

    # Pushed exactly once — never re-attempted within the drain.
    assert_received {:pushed, 7, _}
    refute_received {:pushed, 7, _}
  end

  test "transient halt does NOT advance the cursor; replay resumes from the failed event",
       %{source: source} do
    test_pid = self()
    events = [doc_event(1, "a", "ra"), doc_event(2, "b", "rb"), doc_event(3, "c", "rc")]

    push =
      recording_push(test_pid, fn
        %{id: 2} -> {:error, :transient}
        ev -> {:ok, "remote-#{ev.doc_id}"}
      end)

    funs = %{push_fun: push, claim_fun: nil, close_fun: nil}

    {results, cursor} = Pusher.drain(events, ctx(source), funs)

    assert results == [{1, {:ok, "remote-a"}}, {2, {:error, :transient}}]
    # cursor stuck at the last SUCCESS (1), never past the un-pushed event 2.
    assert cursor == 1
    assert PushCursor.get(source, @dataset) == 1

    # event 3 was never pushed (drain halted at 2).
    assert_received {:pushed, 1, _}
    assert_received {:pushed, 2, _}
    refute_received {:pushed, 3, _}

    # Replay: Outbox would now return id > 1 → [2, 3]. With 2 transient cleared,
    # the drain resumes from event 2 and completes.
    push2 = recording_push(test_pid, fn ev -> {:ok, "remote-#{ev.doc_id}"} end)

    {results2, cursor2} =
      Pusher.drain([Enum.at(events, 1), Enum.at(events, 2)], ctx(source), %{
        funs
        | push_fun: push2
      })

    assert results2 == [{2, {:ok, "remote-b"}}, {3, {:ok, "remote-c"}}]
    assert cursor2 == 3
    assert PushCursor.get(source, @dataset) == 3
  end

  test "phantom double-push: rev_mismatch whose actual == intended rev reconciles, no conflict",
       %{source: source} do
    # Ledger is stale ("stale-base"); the remote ALREADY holds our intended rev.
    PushDocRev.put(nil, source, @dataset, "p", "stale-base")
    event = doc_event(9, "p", "rp")

    # actual == the rev we intended to land ("rp") → phantom, not a conflict.
    push = fn _ctx, _ev, base ->
      assert base == "stale-base"
      {:error, {:rev_mismatch, %{expected: "stale-base", actual: "rp"}}}
    end

    funs = %{push_fun: push, claim_fun: nil, close_fun: nil}

    {results, cursor} = Pusher.drain([event], ctx(source), funs)

    assert results == [{9, {:ok, :reconciled}}]
    assert cursor == 9
    assert PushCursor.get(source, @dataset) == 9
    # ledger reconciled to the remote's actual…
    assert PushDocRev.get(source, @dataset, "p") == "rp"
    # …and NO conflict was recorded.
    assert PushConflict.list_open(source, @dataset) == []
  end

  test "task reconcile via claim/epoch (not a content merge): fenced_off → conflict, cursor advances",
       %{source: source} do
    test_pid = self()

    closed =
      doc_event(11, "t1", "rt", mutation: "task.closed", type: "task")
      |> Map.update!(:document, fn d ->
        Map.put(d, "content", %{"claim" => %{"worker" => "w1", "epoch" => 4}})
      end)

    # close transport receives observed_epoch read from document.content.claim.epoch.
    close_fun = fn _ctx, event, body ->
      send(test_pid, {:closed, event.doc_id, body})
      {:error, {:fenced_off, %{}}}
    end

    # push_fun MUST NOT be called for a task event (no /v1/data/mutate path).
    push_fun = fn _ctx, _ev, _base ->
      send(test_pid, :push_called)
      flunk("task hit the doc push path")
    end

    funs = %{push_fun: push_fun, claim_fun: nil, close_fun: close_fun}

    {results, cursor} = Pusher.drain([closed], ctx(source), funs)

    assert results == [{11, {:conflict, :fenced_off}}]
    assert cursor == 11
    assert PushCursor.get(source, @dataset) == 11

    assert_received {:closed, "t1", body}
    assert body.observed_epoch == 4
    assert body.worker_id == "w1"
    refute_received :push_called

    # Conflict recorded via the claim/epoch path; kind reflects the remote reason.
    assert [row] = PushConflict.list_open(source, @dataset)
    assert row.event_id == 11
    assert row.kind == "fenced_off"
  end

  describe "reason_atom/1 (untrusted remote reason → safe kind, no atom-table DoS)" do
    test "whitelisted reasons map to their existing atoms" do
      assert Pusher.reason_atom("fenced_off") == :fenced_off
      assert Pusher.reason_atom("stale_claim") == :stale_claim
      assert Pusher.reason_atom("resource_conflict") == :resource_conflict
    end

    test "any other reason degrades to :transient (never String.to_atom on arbitrary input)" do
      assert Pusher.reason_atom("nope") == :transient
      assert Pusher.reason_atom("some-never-seen-string") == :transient
      assert Pusher.reason_atom("") == :transient
    end
  end

  test "task reconcile fed an unknown remote reason degrades to a transient halt, never a raise",
       %{source: source} do
    closed =
      doc_event(21, "t9", "rt", mutation: "task.closed", type: "task")
      |> Map.update!(:document, fn d ->
        Map.put(d, "content", %{"claim" => %{"worker" => "w1", "epoch" => 1}})
      end)

    # The default close transport (`task_post/3`) maps an
    # `%{"ok" => false, "reason" => ...}` body through reason_atom/1; a hostile
    # unknown reason becomes {:error, {:transient, resp}}, which reconcile_task/4's
    # catch-all degrades to {:error, :transient} — never a CaseClauseError raise.
    close_fun = fn _ctx, _event, _body ->
      resp = %{"ok" => false, "reason" => "nope"}
      {:error, {Pusher.reason_atom(resp["reason"]), resp}}
    end

    funs = %{push_fun: nil, claim_fun: nil, close_fun: close_fun}

    # Must NOT raise, and must yield a safe transient halt (cursor not advanced).
    {results, cursor} = Pusher.drain([closed], ctx(source), funs)

    assert results == [{21, {:error, :transient}}]
    assert cursor == 0
    assert PushConflict.list_open(source, @dataset) == []
  end

  # The server's own answer (`Content.PublishApproval.error/1`).
  @review_wanted %{
    "error" => %{
      "code" => "publish_approval_required",
      "message" => "Review the full document and confirm publication."
    }
  }

  test "a publication the remote wants reviewed is kept as a conflict and the queue goes on",
       %{source: source} do
    test_pid = self()
    changed = %{"_id" => "b", "_type" => "post", "_rev" => "rb", "body" => "my words"}
    events = [doc_event(1, "a", "ra"), doc_event(2, "b", "rb", document: changed)]
    events = events ++ [doc_event(3, "c", "rc")]

    push =
      recording_push(test_pid, fn
        %{id: 2} -> Pusher.push_result({:ok, %{status: 428, body: @review_wanted}})
        ev -> {:ok, "remote-#{ev.doc_id}"}
      end)

    funs = %{push_fun: push, claim_fun: nil, close_fun: nil}

    capture_log(fn ->
      assert {[
                {1, {:ok, "remote-a"}},
                {2, {:conflict, :publish_approval_required}},
                {3, {:ok, "remote-c"}}
              ], 3} = Pusher.drain(events, ctx(source), funs)
    end)

    assert PushCursor.get(source, @dataset) == 3
    assert_received {:pushed, 3, nil}

    assert [row] = PushConflict.list_open(source, @dataset)
    assert row.event_id == 2
    assert row.kind == "publish_approval_required"
    assert row.local_document == changed
    # Nothing landed there, so there is no remote rev to build on.
    assert PushDocRev.get(source, @dataset, "b") == nil
  end

  test "push_result/1: only a 428 that names the review leaves the queue; other refusals halt it" do
    answer = fn status, body -> Pusher.push_result({:ok, %{status: status, body: body}}) end

    assert answer.(428, @review_wanted) == {:error, :publish_approval_required}

    for {status, body} <- [
          {428, %{"error" => %{"code" => "precondition_required"}}},
          {428, ""},
          {428, %{}},
          {403, %{"error" => %{"code" => "publish_approval_required"}}},
          {403, %{"error" => %{"code" => "forbidden"}}},
          {503, %{}}
        ] do
      assert answer.(status, body) == {:error, :transient}, "#{status} #{inspect(body)}"
    end

    assert Pusher.push_result({:error, :timeout}) == {:error, :transient}
    assert {:error, {:rev_mismatch, _}} = answer.(409, %{"error" => %{"code" => "conflict"}})
    details = %{"expected" => "r1", "actual" => "r2"}

    assert answer.(412, %{"error" => %{"details" => details}}) ==
             {:error, {:rev_mismatch, %{expected: "r1", actual: "r2"}}}

    assert answer.(200, %{"results" => [%{"document" => %{"_rev" => "r9"}}]}) == {:ok, "r9"}
  end

  test "every conflict logs a warning and is counted, with the document and the reason",
       %{source: source} do
    event_name = [:barkpark, :sync, :push, :conflict]
    ref = :telemetry_test.attach_event_handlers(self(), [event_name])
    on_exit(fn -> :telemetry.detach(ref) end)

    answers = %{
      1 => {409, %{"error" => %{"code" => "conflict"}}, "rev_mismatch"},
      2 =>
        {412, %{"error" => %{"details" => %{"expected" => "r1", "actual" => "r2"}}},
         "rev_mismatch"},
      3 => {428, @review_wanted, "publish_approval_required"}
    }

    push = fn _ctx, event, _base ->
      {status, body, _} = answers[event.id]
      Pusher.push_result({:ok, %{status: status, body: body}})
    end

    claim = fn _ctx, _event, _body -> {:error, {:fenced_off, %{}}} end

    task =
      doc_event(4, "task-d", "rd",
        type: "task",
        mutation: "task.claimed",
        document: %{"content" => %{"claim" => %{"worker" => "w"}}}
      )

    secret = %{"_id" => "doc-1", "_type" => "post", "body" => "not for the log"}

    events = [
      doc_event(1, "doc-1", "ra", document: secret),
      doc_event(2, "doc-2", "rb"),
      doc_event(3, "doc-3", "rc"),
      task
    ]

    ctx = Map.put(ctx(source), :url, "https://remote.example")
    funs = %{push_fun: push, claim_fun: claim, close_fun: nil}
    log = capture_log(fn -> assert {_, 4} = Pusher.drain(events, ctx, funs) end)

    for {id, doc_id, type, reason} <- [
          {1, "doc-1", "post", "rev_mismatch"},
          {2, "doc-2", "post", "rev_mismatch"},
          {3, "doc-3", "post", "publish_approval_required"},
          {4, "task-d", "task", "fenced_off"}
        ] do
      line = log |> String.split("\n") |> Enum.find(&(&1 =~ "push conflict at event #{id}:"))
      assert line, "no warning for event #{id}"
      assert line =~ "[warning]"
      assert line =~ inspect(doc_id)
      assert line =~ reason
      assert line =~ "https://remote.example"

      assert_received {^event_name, ^ref, %{count: 1},
                       %{source: ^source, event_id: ^id, doc_id: ^doc_id} = metadata}

      assert metadata.type == type
      assert metadata.reason == reason
    end

    refute log =~ "not for the log"
  end

  describe "payload_mutations/3 (F2 fail-closed seam)" do
    test "nil base → fail-closed create (no ifRevisionID, NOT createOrReplace)" do
      doc = %{"_id" => "d", "_type" => "post", "_rev" => "r1"}

      assert Pusher.payload_mutations(doc, "post", nil) ==
               [%{"create" => %{"_id" => "d", "_type" => "post", "content" => %{}}}]
    end

    test "known base → createOrReplace carrying ifRevisionID" do
      doc = %{"_id" => "d", "_type" => "post", "_rev" => "r1"}

      assert [%{"createOrReplace" => create}] = Pusher.payload_mutations(doc, "post", "rev1")
      assert create["ifRevisionID"] == "rev1"
      assert create["_id"] == "d"
      refute Map.has_key?(create, "create")
    end

    # Older servers store a guard that stands beside the fields. They read the
    # outer key as the guard and `content` as the document, as this one does.
    test "the fields go under content, with the guard outside" do
      doc = %{
        "_id" => "d",
        "_type" => "post",
        "_rev" => "r1",
        "_draft" => true,
        "title" => nil,
        "body" => "hi",
        "status" => "sold",
        "ifRevisionID" => "mine",
        "ifMatch" => "too"
      }

      fields = Map.take(doc, ~w(body status ifRevisionID ifMatch))
      body = %{"_id" => "d", "_type" => "post", "title" => nil, "content" => fields}

      assert Pusher.payload_mutations(doc, "post", nil) == [%{"create" => body}]

      assert Pusher.payload_mutations(doc, "post", "rev1") ==
               [%{"createOrReplace" => Map.put(body, "ifRevisionID", "rev1")}]
    end

    test "a field of the document's own named content stays a field" do
      doc = %{"_id" => "d", "_type" => "post", "content" => %{"a" => 1}, "body" => "hi"}
      assert [%{"create" => %{"content" => fields}}] = Pusher.payload_mutations(doc, "post", nil)
      assert fields == %{"content" => %{"a" => 1}, "body" => "hi"}
    end

    test "also when the document's other fields are all named as columns" do
      keys = %{"_id" => "d", "_type" => "post", "title" => "T"}
      content = %{"content" => %{"a" => 1}}

      for more <- [%{}, %{"status" => "review"}, %{"doc_id" => "INV-42", "type" => "x"}] do
        fields = Map.merge(content, more)
        doc = keys |> Map.merge(fields) |> Map.merge(%{"_rev" => "r1", "_draft" => true})
        body = Map.put(keys, "content", fields)

        assert Pusher.payload_mutations(doc, "post", nil) == [%{"create" => body}]

        assert Pusher.payload_mutations(doc, "post", "rev1") ==
                 [%{"createOrReplace" => Map.put(body, "ifRevisionID", "rev1")}]
      end
    end

    test "an event document that has its fields under content is sent as it is" do
      doc = %{
        "doc_id" => "d",
        "type" => "task",
        "title" => "T",
        "status" => "draft",
        "rev" => "r1",
        "content" => %{"kind" => "task"}
      }

      assert Pusher.payload_mutations(doc, "task", nil) == [%{"create" => doc}]

      assert Pusher.payload_mutations(doc, "task", "rev1") ==
               [%{"createOrReplace" => Map.put(doc, "ifRevisionID", "rev1")}]
    end
  end

  test "fail-closed: never-pushed doc whose remote exists → conflict, loser preserved, remote NOT overwritten",
       %{source: source} do
    # No PushDocRev primed → push_doc reads base_rev == nil → default transport
    # would issue `create`; the remote already holds the doc → 409 :conflict,
    # which `push/3` maps to {:rev_mismatch, %{expected: nil, actual: nil}}.
    event = doc_event(13, "exists", "rnew")

    push = fn _ctx, _ev, base ->
      # Proves we sent NO CAS base (fail-closed create path).
      assert base == nil
      {:error, {:rev_mismatch, %{expected: nil, actual: nil}}}
    end

    funs = %{push_fun: push, claim_fun: nil, close_fun: nil}

    {results, cursor} = Pusher.drain([event], ctx(source), funs)

    # actual == nil → phantom_double_push? is false → a SAFE conflict, no overwrite.
    assert results == [{13, {:conflict, :rev_mismatch}}]
    assert cursor == 13
    assert PushCursor.get(source, @dataset) == 13

    # The loser is preserved durably…
    assert [row] = PushConflict.list_open(source, @dataset)
    assert row.event_id == 13
    assert row.kind == "rev_mismatch"
    assert row.local_document["_id"] == "exists"

    # …and the remote was NEVER overwritten (ledger holds no winning rev).
    assert PushDocRev.get(source, @dataset, "exists") == nil
  end
end
