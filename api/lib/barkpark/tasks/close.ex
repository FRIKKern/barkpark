defmodule Barkpark.Tasks.Close do
  @moduledoc false
  # Task close + the blocked→open cascade. Extracted from the Barkpark.Tasks
  # facade (which defdelegates close/3 here). Fencing-epoch CAS, the
  # already-terminal guard, and the dependent-unblock walk all live together so
  # the close contract is one cohesive unit.
  #
  # THE CLOSE HONESTY GATES (PDS-D288/PDS-D289/PDS-D290) — READ THIS BEFORE CHANGING THEM.
  # Three checks ride the same in-lock `with` chain as the epoch fence:
  #
  #   * HOLDER — the closer must be (or have been) the lease holder. A foreign
  #     close is not refused outright forever: it is refused UNTIL the caller
  #     passes `:holder_override` with a reason, which is written into the doc as
  #     `close_override.holder` (actor + held_by + reason + ts). That shape is
  #     deliberate: 76 of 2,064 recorded closes are foreign and EVERY foreign
  #     closer is a LEAD sealing a merge-gated task, so a hard refusal would
  #     break the epic-cycle seal ritual. What changes is that the deliberate
  #     ones are now LOUD and the accidental ones stop.
  #   * CRITERIA — a `done` close over unmet acceptance criteria needs
  #     `:criteria_override` with a reason, recorded as `close_override.criteria`
  #     (actor + the unmet rows + reason + ts). `cancelled` and `blocked` are
  #     EXEMPT BY NAME — abandoning criteria is the point of cancelling. There is
  #     no third criterion state: this is accept-unmet-with-a-recorded-reason.
  #   * WORKER ID — sentinel ids (`""`, `None`, `null`, `nil`, `-`) are refused.
  #   * ACKNOWLEDGEMENT — a `done` or `cancelled` close of a row BORN from an
  #     outsider's GitHub issue (`gh-<num>`, see `Github.Acknowledgement`) needs
  #     its `ack_gate` criterion stamped met, or `:ack_override` with a reason,
  #     recorded as `close_override.acknowledgement`. Measured 2026-08-24: of the
  #     11 intaken issues, 8 carried no non-bot comment at all — the bridge's own
  #     birth backlink, up to 29 days old, was the only thing ever said to those
  #     reporters, while their bugs were fixed in this repo. The row that closed
  #     `done` over it (`gh-11555`) carried ZERO criteria, so the CRITERIA gate
  #     above was vacuously satisfied and could not see it.
  #     `blocked` is exempt BY NAME; `cancelled` deliberately is NOT — see
  #     `check_acknowledgement/3`.
  #   * CLOSE ARTIFACT (PDS-D291) — a `done` close of a `kind: "task"` row that
  #     carries ZERO acceptance criteria needs an ARTIFACT in its close_reason:
  #     a PR number (`#123`) together with a 7-40 hex sha, or a pasted run
  #     (a ``` fence, or a line starting with `$ `). Otherwise `:close_reason_override`
  #     with a reason, recorded as `close_override.close_reason`. This is the
  #     complement of the CRITERIA gate, not a duplicate of it: D289 measures
  #     criteria that EXIST, so on a row with none it is vacuously satisfied and
  #     a bare prose reason closed `done` unchallenged (LEAD3-jsweb measured 14
  #     of 15 closes in one lane on exactly that shape). Container rows are
  #     exempt BY NAME — `kind != "task"`, a `decision`/`goal` label segment, or
  #     a row that HAS children (TASK-SYSTEM.md §5 "Decisions and goals may omit
  #     them"; schema.ex: "a goal is a root task, a phase is a task with
  #     children") — as are `cancelled` and `blocked` closes.
  #   * CANCEL REASON (task-650d7844d8fe7199) — a `cancelled` close whose reason
  #     is absent, empty or whitespace-only is REFUSED (`:cancel_reason_required`).
  #     Every gate above exempts `cancelled` by name, which is right on its own
  #     and wrong in combination: for a cancel the reason is the ENTIRE record,
  #     and it was the one field a caller could omit. Measured 2026-09-06: two
  #     real rows cancelled with `""` in one minute, rc=0, `close_reason` absent.
  #     `done` and `blocked` are exempt BY NAME. There is NO override and NO
  #     default — the escape hatch is to pass the reason.
  #   * CRITERIA RAISE (task-8ca0bd7a8ed50f14) — a `cancelled` or `blocked` close
  #     whose `criteria` payload flips any criterion's `met` from false to TRUE
  #     is REFUSED (`{:criteria_raised_on_abandon, indices}`). This is the exact
  #     complement of the CRITERIA gate above: D289 exempts those two lifecycles
  #     from being REQUIRED to prove criteria, and that exemption was silently
  #     also letting them WRITE proof. Main's ruling: A CANCEL MAY ABANDON
  #     ACCEPTANCE CRITERIA. IT MAY NEVER ASSERT THEM. Lowering met, clearing
  #     evidence and editing criterion text stay allowed on both lifecycles, and
  #     every exemption above is untouched — a cancel over UNMET criteria still
  #     closes. There is NO override, for the same reason CANCEL REASON has
  #     none: the honest move is to not assert it.
  #
  # NONE OF THIS IS AUTHORIZATION. `worker_id` arrives as a client-supplied body
  # param (`tasks_controller.ex` close/2), never from the api_token, so a caller
  # who wants to close someone else's task can simply claim to be them. These
  # gates stop ACCIDENTS and make deliberate foreign/unproven closes AUDITABLE
  # for the first time; they are not an access-control boundary and must never
  # be described as one.

  import Ecto.Query, only: [from: 2]

  import Barkpark.Tasks.Internal,
    only: [
      generate_rev: 0,
      fenced_content_write: 4,
      insert_mutation_event!: 3,
      insert_mutation_event!: 5,
      caller_stamp: 2,
      actor_stamp: 2,
      merge_criteria: 2,
      merge_landed: 2,
      normalize_landed_list: 1,
      safe_atom: 1,
      task_broadcast: 4,
      emit_broadcasts: 1,
      close_holder: 2,
      unmet_criteria: 1,
      check_worker_id: 1
    ]

  alias Barkpark.Tasks.SessionId
  alias Barkpark.Tasks.LockKey
  alias Barkpark.Content.{Document, Scope}
  alias Barkpark.Plugins.Github.Acknowledgement
  alias Barkpark.Repo
  alias Barkpark.Tasks.AmendmentConfirmation
  alias Barkpark.Tasks.Blockers
  alias Barkpark.Tasks.Criteria
  alias Barkpark.Tasks.Edges
  alias Barkpark.Tasks.FlightRecorder
  alias Barkpark.Tasks.WorkDigest

  @closed_lifecycle_statuses ~w(done cancelled blocked)
  @event_task_closed "task.closed"
  # Merge-event reconcile emits a criterion-level event (same kind Stamp emits),
  # so the reconciliation shows up in the events feed without a lifecycle flip.
  @event_task_criterion "task.criterion"

  # The third `@autostamp_key` sub-key, declared HERE rather than beside its
  # prose (`THE DISCREPANCY`, far below) because a module attribute has to
  # exist before the line that reads it — `write_reconcile/6` folds a
  # discrepancy into the merge-event write hundreds of lines earlier than the
  # section that builds one.
  @discrepancy_key "discrepancy"
  @event_task_mutated "task.mutated"
  # Advisory cross-task notice (task-obsession layer 4): a task closed with a
  # land digest whose files overlap another in-progress task's claimed scope.
  @event_landed_under_you "task.landed_under_you"

  @doc """
  The three terminal lifecycle statuses a close may write.

  Public because the refusal has to be able to NAME them: an
  `{:error, {:invalid_lifecycle, s}}` that lists nothing leaves the caller
  guessing, and a second hand-written copy of the list in the HTTP layer is a
  copy that drifts (`BarkparkWeb.TasksController.Params.criteria_hint/2` reads
  it from here).
  """
  @spec closed_lifecycle_statuses() :: [String.t()]
  def closed_lifecycle_statuses, do: @closed_lifecycle_statuses

  # `close/3` keeps the contract every existing caller pattern-matches on:
  # `{:ok, %Document{}}`. `close_with_receipt/3` is the same call that also says
  # WHICH of the two success shapes happened — `:closed` for a write that landed
  # here, `:already_closed` for a replay of one that landed earlier. The
  # controller uses the receipt so the response body can say "already closed"
  # instead of claiming this call did the closing; nobody else has to care.
  def close(task_id, worker_id, opts \\ []) when is_binary(worker_id) do
    case close_with_receipt(task_id, worker_id, opts) do
      {:ok, doc, _receipt} -> {:ok, doc}
      {:error, reason} -> {:error, reason}
    end
  end

  def close_with_receipt(task_id, worker_id, opts \\ []) when is_binary(worker_id) do
    observed_epoch = Keyword.fetch!(opts, :observed_epoch)
    new_status = Keyword.get(opts, :lifecycle_status, "done")
    observed_rev_opt = Keyword.get(opts, :observed_rev)
    reason = Keyword.get(opts, :reason)
    criteria = Keyword.get(opts, :criteria, [])
    # Land digest (task-obsession layer 3): what this task actually changed —
    # `%{"prs" => [...], "files" => [...], "capability_slugs" => [...]}`. Written
    # to content.landed atomically with the close, so closed tasks become a
    # queryable ledger of touched surfaces (the CI re-land check reads it).
    landed = Keyword.get(opts, :landed)
    # Audit stamp: the api_token id that drove this close (nil for internal
    # callers), threaded into the task.closed mutation_event's document map.
    caller_token_id = Keyword.get(opts, :caller_token_id)
    session = Keyword.get(opts, :session)
    # THE FLIGHT RECORDER'S CLOSING FRAME (task-a42dccec2fe4a406). Agent-written
    # prose, already BOUNDED and already refused by the controller if it is over
    # the wall — by the time it reaches here it is either a validated binary or
    # `nil`, and `nil` writes NO key (see FlightRecorder.put_context_compact/2).
    context_compact = Keyword.get(opts, :context_compact)
    # The two LOUD overrides (PDS-D288/PDS-D289). Each is a non-empty reason string;
    # absent (or blank) means "no override", and the corresponding gate refuses.
    overrides = %{
      holder: override_reason(Keyword.get(opts, :holder_override)),
      criteria: override_reason(Keyword.get(opts, :criteria_override)),
      # DELIBERATELY ITS OWN KEY. `criteria_override` must not discharge the
      # acknowledgement gate: those are two different admissions ("this work is
      # done though a criterion is unproven" vs "I am closing an outsider's bug
      # report without telling them"), and folding them would let the first
      # silently buy the second — which is how a reporter gets orphaned by a
      # close that looked fully accounted for.
      acknowledgement: override_reason(Keyword.get(opts, :ack_override)),
      # ALSO ITS OWN KEY, for the same reason `acknowledgement` is. The admission
      # here is "this row named no criteria AND I am naming no artifact, and it is
      # done anyway" — a different sentence from D289's "a criterion I can name is
      # unproven". Folding it into `criteria_override` would let the override that
      # gets reached for routinely buy the one that must not be routine, and on a
      # ZERO-criteria row `criteria_override` is a no-op today, so reusing it would
      # give an existing flag a second meaning that only bites where it currently
      # means nothing — the worst place to hide a new refusal.
      close_reason: override_reason(Keyword.get(opts, :close_reason_override))
    }

    cond do
      new_status not in @closed_lifecycle_statuses ->
        {:error, {:invalid_lifecycle, new_status}}

      # Sentinel worker ids die before the DB — a close attributed to "None" is
      # a missing value wearing a worker's clothes (PDS-D290).
      match?({:error, _}, check_worker_id(worker_id)) ->
        check_worker_id(worker_id)

      true ->
        do_close_txn(
          task_id,
          worker_id,
          observed_epoch,
          observed_rev_opt,
          new_status,
          reason,
          criteria,
          landed,
          caller_token_id,
          session,
          overrides,
          context_compact
        )
    end
  end

  # A reason only overrides when it has words. `nil`, `""`, whitespace and
  # non-strings are NOT an override — an unexplained override is exactly the
  # silent foreign close this gate exists to end.
  defp override_reason(reason) when is_binary(reason) do
    case String.trim(reason) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp override_reason(_), do: nil

  @doc """
  Merge-event bridge (ledger-merge-criterion-autostamp): auto-stamp a task's
  explicit `"merge_gate" => true` acceptance criterion when its PR merges, WITHOUT
  a human issuing the landed close. This is the initiator PR #3039 left missing —
  #3039 shipped the safe close-time autostamp seam (`autostamp_merge_gate/6`) but
  nothing fired it on a GitHub merge. This reuses the SAME marker semantics + the
  SAME `merge_criteria` rev-CAS write, so it is not a second mutation path.

  `task_id` is `documents.id` (a resolved UUID — the caller maps the PR's
  `Task: <doc_id>` trailer through `Content.get_document/4` first). `landed` names
  the merge artifact, `%{"prs" => [<number>], "commit" => <merge_sha>}`.

  Deliberately STAMP-ONLY — it never flips `lifecycle_status`. A close hides
  every other unmet criterion under a terminal lifecycle and (unlike a stamp)
  is fenced to the live claim epoch the merge event does not hold; leaving the
  lifecycle untouched preserves partial acceptance truth (a half-proven task
  reads as merge-gate-met but still `in_progress`, never fully done) and lets the
  lead keep close/3's judgment + claim/epoch semantics. The `merge_gate` marker
  itself is the authorization — the write can touch NOTHING else.

  Idempotent, named outcomes (never a silent no-op or double evidence):

    * `{:ok, :stamped, [index]}`   — one or more merge-gate criteria flipped met,
      evidence naming the PR, merge commit, and trigger source.
    * `{:ok, :already_stamped}`    — every merge-gate criterion is already met
      (a replayed/duplicate merge event, or a lead already closed). No write.
    * `{:ok, :unflagged_merge_gates, [index]}` — nothing carries the flag, but
      one or more criteria READ as merge gates. Nothing is stamped (a wide
      permit fabricates dones — see `reconcile_locked/4`); the indices are
      named so the strand is visible instead of silent.
    * `{:ok, :no_marker}`          — the task carries NO `merge_gate:true`
      criterion. The absence is NAMED (loud), never a text/position fallback, so
      an unmarked legacy gate is detectable rather than silently guessed.
    * `{:ok, :no_guardable_marker}`— an unmet merge-gate criterion exists but has
      no wording to CAS against (D56). Left for a human, close is never faked.
    * `{:error, :unknown_task}`    — no document at `task_id`.
    * `{:error, :stale_rev}`       — lost a concurrent rev-CAS race; the caller
      may retry (the merge event is replay-safe via `:already_stamped`).
  """
  @spec reconcile_merge_gate(String.t(), map(), keyword()) ::
          {:ok, :stamped, [non_neg_integer()]}
          | {:ok, :already_stamped | :no_marker | :no_guardable_marker}
          | {:ok, :unflagged_merge_gates, [non_neg_integer()]}
          | {:error, :unknown_task | :stale_rev | term()}
  def reconcile_merge_gate(task_id, landed, opts \\ [])
      when is_binary(task_id) and is_map(landed) do
    worker_id = Keyword.get(opts, :worker_id, "github-merge")
    ts_iso = Keyword.get(opts, :ts_iso) || DateTime.to_iso8601(DateTime.utc_now())

    result =
      Repo.transaction(fn ->
        _ = Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", [LockKey.task(task_id)])

        # global-read: task-close by-PK — task_id IS the Document PK; tenancy is resolved by the caller's CAS claim (worker+epoch) inside this per-task advisory-locked txn, not a workspace_id thread (internal-worker posture).
        case Repo.get(Document, task_id) do
          nil ->
            {:error, :unknown_task}

          %Document{} = doc ->
            reconcile_locked(doc, worker_id, landed, ts_iso)
        end
      end)

    case result do
      {:ok, {:ok, :stamped, indices, _updated, broadcasts}} ->
        :ok = emit_broadcasts(broadcasts)
        {:ok, :stamped, indices}

      {:ok, {:discrepancy_recorded, verdict, broadcasts}} ->
        :ok = emit_broadcasts(broadcasts)
        verdict

      {:ok, other} ->
        other

      {:error, reason} ->
        {:error, reason}
    end
  end

  # In-lock reconciliation over the freshly-read doc. Classifies the merge-gate
  # criteria BEFORE writing so `:no_marker` (never marked) is distinguishable
  # from `:already_stamped` (marked + met) — criterion-4 named idempotency.
  # WHY THIS FILTER IS NARROW, AND WHY SYMMETRY WITH stamp.ex IS NOT A GOAL
  # (task-d1654bf0d20d5009).
  #
  # `Criteria.merge_gated?/1` is flag-OR-PROSE. `stamp.ex` uses it and this file
  # does not, which reads like an oversight and has been filed as one. It is not.
  #
  # A WIDE predicate is safe gating a REFUSAL and dangerous gating a PERMIT.
  # In `stamp.ex` the wide predicate REFUSES a builder's `--met`: a false
  # positive there costs one extra `--merge-gated` flag. Here it would PERMIT:
  # `reconcile_locked/4` composes evidence and writes synthetic met-flips when a
  # PR merges. A false positive here FABRICATES A DONE, which is the one outcome
  # this ledger exists to prevent. `landed.ex` reasons the same way and inverts
  # one arm for exactly this reason (see its moduledoc on the deliberate width).
  #
  # MEASURED on the live ledger, 14,699 criteria: 501 are worded as merge gates
  # while carrying no flag. 427 of those OPEN with the marker and are genuine
  # gate declarations; the other 74 bury it in prose and are criteria ABOUT
  # gating rather than gates. Widening this filter would auto-mark those 74 met
  # on the next merge. They are not close calls — one reads "The four lead-gated
  # rows are adjudicated `open` — NOT closed", and marking it met asserts the
  # opposite of what it says. Another requires verification work: "Every
  # machine-checkable merge gate is verified with `gh pr view` and mergeCommit
  # ancestry, then stamped and closed on the CURRENT claim."
  #
  # So the flag stays the permit. The prose-worded-but-unflagged criteria are
  # not stamped and not ignored either: they are NAMED in the receipt below, so
  # the invisibility that made this worth filing becomes a sentence somebody can
  # act on instead of silence.
  defp reconcile_locked(%Document{} = doc, worker_id, landed, ts_iso) do
    indexed =
      doc.content
      |> merge_gate_criteria_list()
      |> Enum.with_index()

    gates =
      Enum.filter(indexed, fn {entry, _i} ->
        is_map(entry) and Map.get(entry, "merge_gate") == true
      end)

    unflagged = unflagged_worded_gates(indexed)

    # THE RECONCILIATION (task-4ab4a5b58bce97a6). The merge webhook is the only
    # witness this ledger has, and it arrives AFTER the close. Compare what the
    # close ASSERTED against what the server has now OBSERVED, and thread the
    # verdict through EVERY arm below — including `:already_stamped`, which is
    # the case that matters most: the close already flipped the gate on the
    # asserted bytes, so if that assertion is the false one, this is the only
    # moment anything can say so.
    discrepancy = merge_discrepancy_record(doc.content, landed, ts_iso)

    cond do
      gates == [] and unflagged != [] ->
        # Nothing to stamp — and saying `:no_marker` here would be true but
        # useless, because the row DOES carry something that reads like a gate.
        # Name the criteria rather than count them: a count says there is a
        # problem, a list says where.
        record_discrepancy_only(
          doc,
          discrepancy,
          {:ok, :unflagged_merge_gates, Enum.map(unflagged, fn {_entry, i} -> i end)}
        )

      gates == [] ->
        record_discrepancy_only(doc, discrepancy, {:ok, :no_marker})

      Enum.all?(gates, fn {entry, _i} -> Map.get(entry, "met") == true end) ->
        record_discrepancy_only(doc, discrepancy, {:ok, :already_stamped})

      true ->
        evidence = compose_reconcile_evidence(worker_id, landed, ts_iso)
        synthetic = merge_gate_synthetics(doc.content, evidence, MapSet.new())

        if synthetic == [] do
          # Unmet merge-gate criteria exist but none carry guardable text — the
          # D56 fail-closed guard has nothing to CAS against, so a human must
          # stamp them. Never faked through the hole.
          record_discrepancy_only(doc, discrepancy, {:ok, :no_guardable_marker})
        else
          write_reconcile(doc, synthetic, worker_id, landed, ts_iso, discrepancy)
        end
    end
  end

  # The stamp write: fold the synthetic met-flips through the SHARED
  # `merge_criteria` rev-CAS (the same D56-guarded merge close uses) and update
  # ONLY the criteria + rev + the autostamp provenance record —
  # `lifecycle_status` is deliberately never touched. A durable `task.criterion`
  # mutation_event records the reconciliation.
  #
  # The provenance record rides this write for the SAME reason it rides the
  # close write (see `@autostamp_key`): a reader must be able to tell an
  # autostamped criterion from a hand-proven one WITHOUT parsing evidence prose.
  # This is the VERIFIED half — a real merge event was observed — so it lands
  # under "merge_event" with `verified: true`, next to (never on top of) any
  # earlier unverified close-time assertion.
  defp write_reconcile(%Document{} = doc, synthetic, worker_id, landed, ts_iso, discrepancy) do
    observed_rev = doc.rev
    new_rev = generate_rev()
    indices = Enum.map(synthetic, &Map.get(&1, "index"))

    with {:ok, new_content} <- merge_criteria(doc.content, synthetic) do
      new_content =
        merge_autostamp_record(new_content, "merge_event", %{
          "verified" => true,
          "source" => "github_merge_event",
          "indices" => indices,
          "asserted_worker" => worker_id,
          "prs" => asserted_prs(landed),
          "landed" => landed_summary(landed),
          "ts" => ts_iso
        })
        |> merge_autostamp_record(@discrepancy_key, discrepancy)

      case fenced_content_write(doc, observed_rev, new_content, new_rev) do
        {:ok, updated} ->
          ev =
            insert_mutation_event!(
              updated,
              @event_task_criterion,
              observed_rev,
              "github-merge",
              %{"merge_reconcile" => %{"indices" => indices, "worker" => worker_id}}
            )

          {:ok, :stamped, indices, updated,
           [task_broadcast(updated, @event_task_criterion, ev, observed_rev)]}

        :stale ->
          {:error, :stale_rev}
      end
    end
  end

  # Reconcile evidence names the PR, the merge commit, and the trigger source
  # (`worker_id`, e.g. "github-merge") — no live claim, so no epoch to cite.
  defp compose_reconcile_evidence(worker_id, landed, ts_iso) do
    "auto: merge-reconciled by #{worker_id} — landed #{landed_summary(landed)} at #{ts_iso}"
  end

  # Repo.get/2 with the binary_id cast taken FIRST: a non-UUID task_id is a miss,
  # never a raise. See the cast-guard note in do_close_txn.
  #
  # THE JUSTIFICATION TRAVELS WITH THE READ, not with its old address. Extracting
  # this helper moved the `Repo.get` out from under the `# global-read:` comment
  # that licensed it and left the comment behind on the call site — the read did
  # not change, but its licence stopped covering it, and tenant-scope-check named
  # exactly that. A justification anchored to a LOCATION rather than to the
  # statement it justifies is one refactor away from being false.
  defp fetch_task(task_id) when is_binary(task_id) do
    case Ecto.UUID.cast(task_id) do
      # global-read: task-close by-PK — task_id IS the Document PK; tenancy is resolved by the caller's CAS claim (worker+epoch) inside the per-task advisory-locked txn in do_close_txn, not a workspace_id thread (internal-worker posture).
      {:ok, uuid} -> Repo.get(Document, uuid)
      :error -> nil
    end
  end

  defp fetch_task(_), do: nil

  defp do_close_txn(
         task_id,
         worker_id,
         observed_epoch,
         observed_rev_opt,
         new_status,
         reason,
         criteria,
         landed,
         caller_token_id,
         session,
         overrides,
         context_compact
       ) do
    result =
      Repo.transaction(fn ->
        # 1. Advisory lock — per-task, on `LockKey.task/1` = 'task:' <> the
        #    document's UUID PRIMARY KEY (`task_id` here IS the uuid; it is
        #    NOT the doc_id slug). hashtext gives a deterministic int4 key;
        #    pg_advisory_xact_lock takes an int4 or bigint and auto-releases
        #    at COMMIT/ROLLBACK.
        _ = Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", [LockKey.task(task_id)])

        # global-read: task-close by-PK — task_id IS the Document PK; tenancy is resolved by the caller's CAS claim (worker+epoch) inside this per-task advisory-locked txn, not a workspace_id thread (internal-worker posture).
        #
        # THE CAST GUARD (cch-w39-bl). `Document`'s PK is a `:binary_id`, so a
        # task_id that is not a UUID does not MISS — it raises
        # `Ecto.Query.CastError` from inside the transaction, which surfaces as a
        # 500 rather than a refusal. A cancel aimed at an id that cannot exist
        # must FAIL LOUDLY AND LEGIBLY, and "loudly" means the caller is told
        # `not_found`, not handed a stacktrace: an operator reading a 500 goes
        # looking for an outage, while `not_found` sends them to re-read the id
        # they typed. Same shape as `Repo`'s uuid-guarded fetch elsewhere in this
        # tree. A malformed id and an absent id are the SAME fact here — there is
        # no document — and both must reach the same refusal.
        case fetch_task(task_id) do
          nil ->
            {:error, :not_found}

          %Document{} = doc ->
            observed_rev = observed_rev_opt || doc.rev

            # Already-terminal guard. Under the advisory lock, a serialized
            # 2nd+ caller reads the row AFTER the winner committed → sees
            # `lifecycle_status` already in a terminal state. Without this
            # the default-observed-rev path would let every caller "succeed"
            # in turn (CAS passes against the just-read rev). Treat the
            # already-terminal row as a lost race; the explicit-rev CAS
            # path below still wins/loses on rev when callers pass their
            # own observation.
            cond do
              observed_rev_opt == nil and
                  Map.get(doc.content, "lifecycle_status") in @closed_lifecycle_statuses ->
                # THE RETRY ARM (task-17224f58d3bda3bd). The guard below is
                # right for two DIFFERENT closers racing; it was wrong for the
                # SAME closer retrying. Measured 2026-09-02: five closes exited
                # rc=6 `stale_claim` while their write had in fact landed, each
                # with its own reason stored verbatim. Attempt 1 commits, its
                # response is lost or times out under load, attempt 2 reads the
                # now-terminal row and is told the write failed — and the
                # natural recovery makes it worse, because a re-claim then
                # fails `not_ready` on an already-closed row. Under this
                # ledger's measured load (429s, pool saturation) a slow first
                # response tripping a client retry is the ordinary case.
                #
                # So a replay by the SAME worker to the SAME terminal status is
                # answered with the STORED row as a success receipt. Nothing is
                # written: no event, no broadcast, no cascade — those already
                # fired for the write that really happened, and re-firing them
                # would double-count an unblock. The stored `close_reason`,
                # `claim.closed_by` and `claim.closed_at` stay byte-identical,
                # so the first close keeps its authorship and its reason.
                #
                # EVERYTHING ELSE STILL LOSES THE RACE. A row closed by ANOTHER
                # worker, or closed to a DIFFERENT status than this call asks
                # for, is a genuine lost race and keeps `stale_claim` — an
                # idempotency that cannot tell a retry from a lost race would
                # be worse than the bug it cures.
                if idempotent_replay?(doc, worker_id, new_status) do
                  {:already_closed, doc}
                else
                  {:error, :stale_claim}
                end

              true ->
                # The honesty gates sit HERE, on the `doc` read at the top of
                # this txn under the per-task advisory lock — the only place
                # where the PRE-close state is visible, the read is serialized,
                # and a refusal aborts before any content is written. Anywhere
                # downstream of `merge_criteria` (which runs inside
                # `apply_close_update`'s single rev-CAS write) is decorative by
                # construction: a closer that flips its own criteria in the
                # closing command would gate against its own claim.
                with :ok <- check_fencing(doc, observed_epoch),
                     {:ok, holder_record} <- check_close_holder(doc, worker_id, overrides.holder),
                     # The work-digest fence stays AHEAD of the criteria gate:
                     # if the brief itself moved under the claim, "your criteria
                     # are unmet" is the wrong thing to say — re-read first.
                     :ok <- check_work_digest(doc, observed_rev_opt),
                     :ok <- check_criteria_payload(doc, criteria),
                     # THE RAISE GATE (task-8ca0bd7a8ed50f14). Runs AFTER the payload
                     # dry-run so a malformed entry keeps its own error, and
                     # BEFORE D289 because D289 is exempt on exactly the two
                     # lifecycles this gate exists for. Main's ruling, verbatim:
                     # A CANCEL MAY ABANDON ACCEPTANCE CRITERIA. IT MAY NEVER
                     # ASSERT THEM.
                     :ok <- check_criteria_raise(doc, new_status, criteria),
                     # AHEAD of the criteria gate, and a test caught why. The
                     # acknowledgement criterion IS an acceptance criterion, so
                     # with the order reversed D289 fires first and the caller
                     # hears `criteria_unmet: [0]` — a message that says nothing
                     # about a waiting reporter and points at
                     # `criteria_override`, the ONE override that must never
                     # discharge this. The refusal a caller actually sees has to
                     # be the one that teaches; running first is what makes it so.
                     {:ok, ack_record} <-
                       check_acknowledgement(doc, new_status, overrides.acknowledgement),
                     {:ok, criteria_record} <-
                       check_criteria_proven(
                         doc,
                         new_status,
                         criteria,
                         landed,
                         overrides.criteria,
                         overrides.acknowledgement
                       ),
                     :ok <-
                       check_amendments_confirmed(doc, new_status, criteria, landed, worker_id),
                     # LAST of the honesty gates on purpose. It fires ONLY on a
                     # row D289 cannot see (zero criteria), so its order relative
                     # to D289 is immaterial for correctness — but a caller whose
                     # row DOES carry criteria must hear the specific
                     # `criteria_unmet` refusal, never this one, and running last
                     # makes that true by construction.
                     {:ok, artifact_record} <-
                       check_close_artifact(
                         doc,
                         new_status,
                         reason,
                         landed,
                         overrides.close_reason
                       ),
                     # LAST of the honesty gates, after D291, because the two
                     # are disjoint by STATUS — D291 fires only on `done`, this
                     # only on `cancelled` — so no caller can ever be shown the
                     # wrong one of the pair, whichever order they sit in.
                     :ok <- check_cancel_reason(new_status, reason),
                     {:ok, updated} <-
                       apply_close_update(
                         doc,
                         worker_id,
                         observed_rev,
                         new_status,
                         reason,
                         criteria,
                         landed,
                         compose_override_record(
                           holder_record,
                           criteria_record,
                           ack_record,
                           artifact_record,
                           worker_id
                         ),
                         caller_token_id,
                         session,
                         context_compact
                       ) do
                  # THE CLOSER IS NAMED ON EVERY CLOSE (pds-bl-close-audit-gaps).
                  #
                  # `apply_close_update/10` stamps `closed_by` into the CLAIM, so
                  # a row that was never claimed took its `_ ->` arm and the
                  # whole close — document and event alike — named nobody.
                  # Measured on the guerrilla ledger 2026-09-06: 139 of 6,617
                  # terminal rows carry no claim map at all (84 done, 53
                  # cancelled, 2 blocked), three of them closed inside the
                  # trailing 14 days. The count is an absence, not a blind
                  # probe: 6,332 rows DO carry `claim.closed_by`.
                  #
                  # EVERY ONE OF THOSE 139 IS LEGITIMATELY CLAIMLESS — container
                  # and root rows, and killed backlog rows nobody ever picked
                  # up, which is why `cancelled` and `blocked` are exempt from
                  # the criteria gate BY NAME. (A LEAD sealing somebody else's
                  # row is NOT among them: that row HAS a claim, so it takes the
                  # claim arm and `holder_override` records the foreign seal.)
                  # "Never claimed" and "closed by nobody" are DIFFERENT FACTS
                  # and the ledger has to keep telling them apart, so the
                  # identity is recorded HERE, on the event an audit reads,
                  # beside the `caller_token_id` stamp already on it — and the
                  # DOCUMENT goes on saying, truthfully, that nobody ever held
                  # this row.
                  #
                  # SYNTHESISING A CLAIM WOULD HAVE BEEN THE DESTRUCTIVE FIX. It
                  # erases the never-held fact a container row depends on, and
                  # it silently converts `idempotent_replay?/3` — which refuses
                  # to answer a replay on a claimless row precisely so an
                  # unidentifiable second caller is not handed a success
                  # receipt — into exactly that receipt.
                  #
                  # Both actors stay distinguishable and stay labelled for what
                  # they are: `closed_by` is the name the caller ASSERTED (a
                  # client-supplied body param — see the moduledoc), while
                  # `caller_token_id` is the bearer the server AUTHENTICATED.
                  # Metadata only; nothing here authorizes anything.
                  ev =
                    insert_mutation_event!(
                      updated,
                      @event_task_closed,
                      observed_rev,
                      "api",
                      # tlv-bl-events-actor-attribution: `closed_by` alone
                      # names the actor but not the LEASE it acted on, so two
                      # closes by the same worker across a re-claim are
                      # indistinguishable on the feed. `actor` adds the epoch
                      # the CAS actually fenced on, read from the row AS
                      # WRITTEN (`updated`) rather than from the request, so
                      # the event records what committed. A claimless close
                      # (container / root rows) stamps no `actor` key at all.
                      caller_stamp(caller_token_id, session)
                      |> Map.put("closed_by", worker_id)
                      |> Map.merge(
                        actor_stamp(worker_id, get_in(updated.content, ["claim", "epoch"]))
                      )
                      |> Map.merge(SessionId.session_stamp(session))
                    )

                  unblocked = cascade_unblock_dependents!(updated)
                  landed = notify_landed_under_you!(updated, worker_id)

                  {:ok, updated,
                   [
                     task_broadcast(updated, @event_task_closed, ev, observed_rev)
                     | unblocked ++ landed
                   ]}
                end
            end
        end
      end)

    case result do
      {:ok, {:ok, doc, broadcasts}} ->
        :ok = emit_broadcasts(broadcasts)
        {:ok, doc, :closed}

      # The retry arm. No broadcasts to emit by construction — the write this
      # call is replaying already emitted them.
      {:ok, {:already_closed, doc}} ->
        {:ok, doc, :already_closed}

      {:ok, {:error, reason}} ->
        {:error, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # A REPLAY, not a race: this exact worker already closed this row to this
  # exact status. `closed_by` is stamped by `apply_close_update/10` on every
  # close that carries a claim, so it is the authorship record, and comparing
  # it to the caller is what separates "your own write landed" from "somebody
  # else got here first".
  #
  # A row with NO claim map is deliberately NOT a replay. Container and
  # never-claimed rows close without a claim being invented, so they store no
  # `closed_by` at all — there is nothing to compare, and answering `{:ok, …}`
  # to an unidentifiable second caller would hand a success receipt to whoever
  # asked last. Those keep `stale_claim`.
  defp idempotent_replay?(%Document{content: content}, worker_id, new_status) do
    case content do
      %{"claim" => %{"closed_by" => closed_by}} ->
        closed_by == worker_id and Map.get(content, "lifecycle_status") == new_status

      _ ->
        false
    end
  end

  # Fencing applies only to tasks that carry a claim lease. A task with NO claim
  # record has no lease to fence against, so it closes gracefully (`:ok`) — what
  # lets a never-claimed root/container task close via this same path. A task
  # WITH a claim ALWAYS requires the epoch to match (the dead-worker guard).
  defp check_fencing(%Document{content: content}, observed_epoch) do
    case content do
      %{"claim" => %{"epoch" => row_epoch}} when row_epoch == observed_epoch -> :ok
      %{"claim" => %{"epoch" => _}} -> {:error, :fenced_off}
      # No claim lease — nothing to fence against, close cleanly.
      _ -> :ok
    end
  end

  # HOLDER GATE (PDS-D288). `check_fencing/2` above proves the caller observed
  # the CURRENT epoch; it never once compares WHO is closing, so worker-B closing
  # worker-A's task on A's epoch has always been `{:ok, doc}` with
  # `claim.worker = "worker-A", claim.closed_by = "worker-B"` — a ledger row that
  # reads like A finished the work. `Internal.close_holder/2` carries the three
  # allow-arms (unclaimed / holder / self-resume). A foreign close is refused
  # UNLESS the caller passes an explicit reason, in which case it succeeds and
  # the reason + both identities are written into the close. Refusal is the
  # DEFAULT, the override is the escape hatch — never the other way round.
  defp check_close_holder(%Document{} = doc, worker_id, override_reason) do
    case close_holder(doc, worker_id) do
      {:ok, _arm} ->
        {:ok, nil}

      # A claim map outlives its lease (task-9da6b9544b747bba): when the named
      # worker's lease is dead the refusal carries `:lapsed`, so the 409 says
      # nobody holds the row instead of "held by" a lane that left days ago.
      # Same gate, same `not_holder` token, same override.
      {:error, {:not_holder, held}} when is_nil(override_reason) ->
        if Barkpark.Tasks.QueueGate.claim_lease_live?(doc.content),
          do: {:error, {:not_holder, held}},
          else: {:error, {:not_holder, held, :lapsed}}

      {:error, {:not_holder, held}} ->
        {:ok, %{"held_by" => held, "reason" => override_reason}}
    end
  end

  # A malformed criteria payload keeps its OWN error, ahead of the unmet gate.
  # `merge_criteria/2` is pure over the content map, so running it here as a
  # dry-run costs one map walk and buys precedence: a caller whose index is out
  # of range, whose text guard is stale, or whose met-flip carries no text hears
  # about THAT (`:criteria_index_out_of_range` / `:criteria_mismatch` /
  # `:criterion_text_required`) rather than a confusing "criteria unmet". The
  # real write still runs the same merge inside `apply_close_update/8` — this
  # discards its result and only propagates the error.
  defp check_criteria_payload(_doc, []), do: :ok

  defp check_criteria_payload(%Document{content: content}, criteria) do
    case merge_criteria(content, criteria) do
      {:ok, _dry_run} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  # THE RAISE GATE (task-8ca0bd7a8ed50f14) — the WRITING half of the honesty
  # exemptions, which nothing guarded.
  #
  # Every honesty gate on this path exempts `cancelled` and `blocked` BY NAME,
  # and that is right for the REQUIRING half: abandoning acceptance criteria is
  # what cancelling MEANS. It is wrong for the WRITING half, because the same
  # command that abandons the row can flip a criterion to met on its way out and
  # the exemption removes the only thing that was stopping it. MEASURED
  # 2026-09-08 on the live server: `close … cancelled --set criteria:=[{met:
  # true}]` and the identical `blocked` close both returned EXIT 0 over a
  # `"merge_gate" => true` criterion, leaving met=true on a terminal row with no
  # override and no autostamp trace — while `bp task stamp --met` on the SAME
  # criterion refuses at exit 5 and names its own detector. One door guarded and
  # loud, another unguarded and silent, both writing the same field.
  #
  # SCOPED TO RAISING, and to raising only. Lowering `met`, clearing evidence
  # and editing criterion text all still land on a cancel — a closer correcting
  # the record downward is the honest direction, and refusing it would make
  # cancelling harder, which the row's own criterion 2 rules out. The predicate
  # is a met-bit DIFF against the doc as read inside this txn, not a scan of the
  # payload's shape: a text-keyed entry, an index-keyed entry and a re-assert of
  # an already-met criterion all resolve through `merge_criteria/2` first, so
  # none of them can route around it and an idempotent no-op is not punished.
  #
  # NOT limited to `merge_gate` criteria. The gate that made this measurable was
  # a merge gate, but the principle is about the LIFECYCLE, not the marker: a
  # cancelled row asserting ANY criterion it never proved is the same lie in a
  # smaller font.
  defp check_criteria_raise(_doc, status, _criteria)
       when status not in ~w(cancelled blocked),
       do: :ok

  defp check_criteria_raise(_doc, _status, []), do: :ok

  defp check_criteria_raise(%Document{content: content}, _status, criteria)
       when is_list(criteria) do
    case raised_criteria_indices(content, criteria) do
      [] -> :ok
      indices -> {:error, {:criteria_raised_on_abandon, indices}}
    end
  end

  # A non-list payload is `:invalid_criteria`, which `check_criteria_payload/2`
  # already refused one line earlier. Falling through as :ok here keeps THAT the
  # error the caller hears rather than shadowing it with this one.
  defp check_criteria_raise(_doc, _status, _criteria), do: :ok

  # The met-bit diff. `merge_criteria/2` is pure over the content map, so this
  # is the same dry-run the payload check just made, read for a different fact.
  # An error is impossible here in practice (the payload check ran first) and is
  # answered `[]` rather than crashing, so this gate can never be the one that
  # reports a malformed payload.
  defp raised_criteria_indices(content, criteria) do
    case merge_criteria(content, criteria) do
      {:ok, merged} ->
        stored = met_bits(content)

        merged
        |> met_bits()
        |> Enum.with_index()
        |> Enum.filter(fn {met, index} -> met and not Enum.at(stored, index, false) end)
        |> Enum.map(fn {_met, index} -> index end)

      {:error, _reason} ->
        []
    end
  end

  defp met_bits(content) do
    case Map.get(content, "acceptance_criteria") do
      list when is_list(list) -> Enum.map(list, &(Map.get(&1, "met") == true))
      _ -> []
    end
  end

  # CRITERIA GATE (PDS-D289). Scoped to `done` ONLY: `cancelled` and `blocked`
  # are exempt BY NAME below — abandoning acceptance criteria is precisely what
  # cancelling a task MEANS, and a blocked close is an honest partial. Unmet is
  # measured on the doc AS READ, so the closing command's own criteria payload
  # cannot satisfy the gate it is being measured against.
  #
  # ONE deduction: criteria the merge-gate auto-stamp is about to prove ON ITS
  # OWN AUTHORITY (an explicit `"merge_gate" => true` marker plus a land digest
  # riding this close — `autostamp_merge_gate/6`) are not counted. Those are not
  # a closer asserting its own proof; the marker + the merge artifact ARE the
  # proof, and counting them would refuse every lead seal close and re-break the
  # exact ritual D288 protects.
  #
  # BOTH DIRECTIONS, NOT ONE (task-c652c3ba8129c607). "Measured on the doc AS
  # READ" was written to defeat ONE direction of the flip — a closer raising an
  # unmet criterion to `met: true` in the closing write and grading its own
  # homework. It does defeat that. But a predicate that reads only the BEFORE
  # snapshot is blind to the write it is gating, so the MIRROR sailed through:
  # stamp a criterion `met: true`, then close `done` with
  # `--set criteria:=[{"index":0,"met":false}]`. The gate reads the pre-write
  # row (nothing unmet), passes, and the SAME rev-CAS write lowers the lock.
  # REPRODUCED VERBATIM on prod row task-8e3942fa840b8bf3 (2026-09-06):
  # close rc=0, `lifecycle_status: "done"`, criterion stored `met: false`, and
  # NO `close_override` key on the raw read-back at all. The server's only
  # answer was the post-write advisory `acceptance_criteria: 0/1 met`. That is
  # not a false-done in the usual direction — the row reads honestly unmet —
  # it is an ATTRIBUTION hole: `close_override.criteria` exists precisely to
  # record WHO closed over an unmet criterion and WHY, and this path produces
  # the same outcome with none of it.
  #
  # So the unmet set is the UNION of the two snapshots: unmet BEFORE the write
  # (the original defence — a criterion this close is about to raise still
  # counts, because the closer may not prove its own homework) and unmet AFTER
  # the close's own `criteria` payload is merged in (the new arm — a criterion
  # this close is about to LOWER counts too, because the row ENDS unmet). Union,
  # never replacement: measuring only the post-merge state would hand the
  # false->true closer exactly the pass D289 was built to deny.
  #
  # WHY THE UNION AND NOT THE TWO NARROWER FIXES. Refusing a `true -> false`
  # flip inside `merge_criteria` would be the exact mirror of the existing
  # `flips_met_true?/1` rule, but it gates on the SHAPE of the write (a flip)
  # rather than on the OUTCOME (a `done` row carrying an unmet criterion), and
  # it offers no override — the closer with a real reason to lower a lock and
  # close anyway would have no way to say so ON THE RECORD, which is the very
  # thing missing here. Promoting the post-write `0/1 met` advisory to the 409
  # its own text describes is smaller still, but that advisory is computed from
  # the STORED row after the write has already committed, and it cannot see
  # `criteria_override` — promoting it verbatim would refuse the overridden
  # closes D289 deliberately permits. This arm widens a predicate that gates a
  # REFUSAL, and that refusal is appealable by `criteria_override` — the one
  # key whose absence IS the defect. A wide predicate gating a refusal is cheap
  # and appealable; a wide predicate gating a permit fabricates.
  defp check_criteria_proven(
         %Document{} = doc,
         "done",
         criteria,
         landed,
         override_reason,
         ack_override
       ) do
    case unmet_across_close(doc, criteria, landed, ack_override) do
      [] ->
        {:ok, nil}

      unmet when is_nil(override_reason) ->
        {:error, {:criteria_unmet, Enum.map(unmet, &Map.get(&1, "index"))}}

      unmet ->
        {:ok, %{"unmet" => unmet, "reason" => override_reason}}
    end
  end

  # Exempt BY NAME — not by falling through a catch-all.
  defp check_criteria_proven(%Document{}, status, _criteria, _landed, _override, _ack_override)
       when status in ~w(cancelled blocked),
       do: {:ok, nil}

  # The union of the pre-write and post-merge unmet sets, keyed by index and
  # returned in index order (the `criteria_unmet` refusal prints these, and a
  # refusal whose indices arrive in write order rather than row order reads as
  # a different bug).
  #
  # The post-merge snapshot runs the SAME `unmet_after_autostamp/3` against a
  # doc whose content has the close's payload merged in, so both arms inherit
  # the merge-gate and acknowledgement deductions identically — a criterion the
  # autostamp is about to prove must not be counted by either arm.
  #
  # A merge error here yields the PRE-write set alone rather than crashing:
  # `check_criteria_payload/2` runs AHEAD of this gate in the same `with` chain
  # and already dry-ran the identical merge, so a malformed payload has aborted
  # the close with its own named error before this line is ever reached. This
  # clause exists so the union is total, not because the error is reachable.
  defp unmet_across_close(%Document{content: content} = doc, criteria, landed, ack_override) do
    before = unmet_after_autostamp(doc, landed, ack_override)

    after_merge =
      case merge_criteria(content || %{}, criteria) do
        {:ok, merged} -> unmet_after_autostamp(%{doc | content: merged}, landed, ack_override)
        {:error, _reason} -> []
      end

    (before ++ after_merge)
    |> Enum.uniq_by(&Map.get(&1, "index"))
    |> Enum.sort_by(&Map.get(&1, "index"))
  end

  # THE SECOND-EYES GATE, CLOSE SIDE (task-e9c6aa61af536112). Stamp refuses
  # the amender's --met while their amendment is unconfirmed; this covers the
  # other order. A worker who stamps met FIRST and amends AFTER leaves met=true
  # on wording only they have seen, and a `done` close would seal it. Read from
  # the criteria AS THIS CLOSE LEAVES THEM — payload and merge-gate autostamp
  # both merged in — so neither can route around it. No override: the fix is
  # another worker's `--confirm-amendment`, and an escape would make the second
  # pair of eyes optional again. Any post-claim rewording counts (task-f029755fe1bf75c2).
  defp check_amendments_confirmed(
         %Document{content: content} = doc,
         "done",
         criteria,
         landed,
         worker_id
       ) do
    ts_iso = DateTime.utc_now() |> DateTime.to_iso8601()
    updates = criteria ++ autostamp_merge_gate(doc, criteria, worker_id, "done", landed, ts_iso)

    merged =
      case merge_criteria(content || %{}, updates) do
        {:ok, merged} -> merged
        {:error, _reason} -> content || %{}
      end

    case AmendmentConfirmation.unconfirmed_at_close(merged, worker_id) do
      [] -> :ok
      indices -> {:error, {:amendment_unconfirmed, indices}}
    end
  end

  defp check_amendments_confirmed(_doc, _status, _criteria, _landed, _worker_id), do: :ok

  # ACKNOWLEDGEMENT GATE — the reporter loop.
  #
  # A `gh-<num>` row is not an internal task. It exists because somebody OUTSIDE
  # this ledger filed a bug, and the only surface they can see is their GitHub
  # issue, where the bridge's birth backlink promised them updates. Closing that
  # row is the moment the promise comes due.
  #
  # MEASURED 2026-08-24, which is why this refuses rather than warns: 11 issues
  # had been intaken; 8 carried no non-bot comment at all, and 5 of those were
  # still OPEN — the bridge's own backlink, oldest 29 days old, was everything
  # those reporters ever heard, while the defects they reported had been fixed
  # here. The platform's existing answer to the shape of that gap is
  # `Plugins.Tasks.warn_if_create_zero/1`, a soft `Logger.warning` on a
  # zero-criteria task; it fired on 9 of those 11 births and changed nothing,
  # because its only reader is the server journal. A second warning would have
  # been the same instrument aimed at the same blind spot. So this REFUSES — in the exact
  # PDS-D288/PDS-D289 idiom, which means "refuse UNLESS you say why on the record",
  # not a wall: `--set ack_override="<reason>"` always lands.
  #
  # `blocked` is exempt BY NAME (the same honest-partial reasoning as the criteria
  # gate: work continues, so the reporter's answer is not yet due).
  # `cancelled` is deliberately NOT exempt, and that DIVERGES from the criteria
  # gate above on purpose: abandoning acceptance criteria is what cancelling
  # MEANS, but "we are not going to do this" is the single message an outsider
  # most needs and is least likely to ever receive. A cancel is the case where
  # silence is worst, so it is the last place to hand out an exemption.
  #
  # THIS IS NOT AUTHORIZATION, and it is not proof the comment was posted — the
  # stamp is a self-report like every other criterion. It makes the obligation
  # impossible to close over UNKNOWINGLY, and every deliberate skip auditable.
  defp check_acknowledgement(%Document{} = doc, status, override_reason)
       when status in ~w(done cancelled) do
    content = doc.content || %{}

    cond do
      not Acknowledgement.intake_born?(doc.doc_id, content) ->
        {:ok, nil}

      Acknowledgement.acknowledged?(content) ->
        {:ok, nil}

      is_nil(override_reason) ->
        {:error, {:acknowledgement_unposted, Acknowledgement.issue_number(content)}}

      true ->
        {:ok,
         %{
           "issue" => Acknowledgement.issue_number(content),
           "had_criterion" => Acknowledgement.has_criterion?(content),
           "reason" => override_reason
         }}
    end
  end

  # `blocked` — exempt BY NAME, like the criteria gate. Every other lifecycle is
  # unreachable here (`close/3` refuses anything outside the three terminal
  # statuses before the txn opens), so this clause is the blocked arm and not a
  # catch-all standing in for one.
  defp check_acknowledgement(%Document{}, _status, _override), do: {:ok, nil}

  # ─── CLOSE ARTIFACT GATE (PDS-D291) — the hole D289 cannot see ───────────
  #
  # D289 above measures the criteria a row HAS. On a row with NONE it is
  # vacuously satisfied: `unmet_criteria/1` returns `[]`, the gate answers
  # `{:ok, nil}`, and a `done` close lands on whatever prose the closer typed.
  # That is not a corner: LEAD3-jsweb measured 14 of 15 closes in one lane
  # sitting on zero-criteria rows, and the `gh-11555` close the acknowledgement
  # gate above was built for went through the same hole ("carried ZERO criteria,
  # so the CRITERIA gate was vacuously satisfied and could not see it").
  #
  # Main's ruling on task-ce0c0ffff6edde23 (2026-09-02) is the law this
  # implements, verbatim: "a row with ZERO acceptance criteria may close done
  # only when its close_reason names the merged PR number + sha (or the run
  # output) that discharged its title; if no such artifact exists it is NOT
  # done — add criteria or cancel with the reason. A merge condition written
  # only in prose does not bind."
  #
  # WHAT COUNTS AS AN ARTIFACT (`close_artifact?/2`): a PR number (`#123`) AND a
  # 7-40 hex sha, in either order, anywhere in the reason; or a pasted run — a
  # ``` fence or a line beginning `$ `. Both name something a reader can go
  # LOOK AT. A `landed` digest that carries both a PR and a commit counts too:
  # it is the STRUCTURED form of the very same two facts, and refusing it would
  # force the lead seal ritual to retype machine-readable values into prose.
  #
  # EXEMPT BY NAME, never by falling through:
  #   * `cancelled` / `blocked` — same reasoning as D289; abandoning the work is
  #     what cancelling MEANS, and the ruling itself offers "cancel with the
  #     reason" as the honest exit.
  #   * `kind != "task"` — the ruling is scoped to task rows.
  #   * a `decision` or `goal` label segment — TASK-SYSTEM.md §5: "Real work
  #     tasks carry acceptance_criteria … Decisions and goals may omit them."
  #   * a row that HAS children. This is NOT an invented rule: the board decides
  #     goal-ness by `parent_id` (Board.facets/1 reads `card.parent_id`; the
  #     `:goal` swimlane groups on it), and `Tasks.Schema`'s own sentence is "a
  #     goal is a root task, a phase is a task with children". A row somebody
  #     else names as parent is a container in exactly that vocabulary, and its
  #     artifacts live on its children, not in its own close_reason.
  #
  # Like every gate above this is REFUSE-UNLESS-YOU-SAY-WHY, not a wall:
  # `--set close_reason_override="<why>"` always lands, on the record.
  defp check_close_artifact(%Document{} = doc, "done", reason, landed, override_reason) do
    cond do
      close_artifact_exempt?(doc) -> {:ok, nil}
      close_artifact?(reason, landed, stored_landed(doc)) -> {:ok, nil}
      is_nil(override_reason) -> {:error, :close_reason_needs_artifact}
      true -> {:ok, %{"reason" => override_reason, "close_reason" => reason}}
    end
  end

  # Exempt BY NAME — `cancelled` and `blocked`, the same two D289 exempts.
  defp check_close_artifact(%Document{}, status, _reason, _landed, _override)
       when status in ~w(cancelled blocked),
       do: {:ok, nil}

  # ─── THE CANCEL REASON GATE (task-650d7844d8fe7199) ──────────────────────
  #
  # Every gate above this one EXEMPTS `cancelled` BY NAME — the criteria gate
  # (D289) and the close artifact gate (D291) — because abandoning the
  # acceptance criteria is precisely what cancelling MEANS, and main's ruling on
  # task-ce0c0ffff6edde23 offers "cancel with the reason" as the honest exit
  # from D291. Those exemptions are right. Their COMBINED effect was not: on a
  # cancel the reason is not one record among several, it is the ENTIRE record,
  # and it was the one field a caller was allowed to omit.
  #
  # MEASURED 2026-09-06 ~05:27Z, twice inside one minute, on real rows: a
  # scripting fault expanded `$(cat reason.txt)` to the empty string and
  #
  #     bp task close task-e1920c0a8cd3013b lead-cli 1 cancelled "" --yes
  #
  # returned rc=0 and printed `✓ the store holds it — lifecycle_status=cancelled`.
  # Read back: lifecycle `cancelled`, `close_reason` ABSENT, and no record
  # anywhere of why the work was abandoned. `apply_close_update/10` writes
  # `close_reason` only for a non-empty binary (blank never clobbers a stored
  # value — right for a replay, and the reason this landed silently), so a blank
  # reason on a first close writes NOTHING and says so to nobody. That is the
  # absent-vs-zero collapse this tree refuses everywhere else, on the one status
  # whose reason nothing else backs.
  #
  # BLANK MEANS ABSENT **OR** WHITESPACE-ONLY. `nil` and `""` are the shapes the
  # measured fault produced; `" "` is the same fault with a stray space and is
  # strictly worse, because today it DOES write — storing a space as the whole
  # justification for abandoning a task. A gate that refuses "" and accepts " "
  # would be a gate you can typo your way past.
  #
  # SCOPED TO `cancelled` ONLY, and `blocked` is deliberately NOT included even
  # though the filing invited it. Three facts say they are different shapes:
  # `blocked` is an HONEST PARTIAL — the work continues, so no final record is
  # due yet (the same reasoning that exempts it from the acknowledgement gate);
  # `@terminal_for_disposition` is `~w(done cancelled)`, so the ledger itself
  # does not count a block as an ending; and the Studio board DRAGS to blocked
  # through `Board.restage_plan/4` -> `{:close, "blocked"}` with NO reason and
  # no affordance to type one, so refusing blank there would break a shipped UI
  # path that has no fix available to its user. `done` is untouched: it is
  # governed by the criteria gate and the close artifact gate, and refusing
  # blank there would break the lead seal closes whose record is the landed
  # digest.
  #
  # NO OVERRIDE, and that is not an oversight. Every other gate here is
  # REFUSE-UNLESS-YOU-SAY-WHY because its escape hatch costs a sentence the
  # caller may not have. This gate's escape hatch IS that sentence: the fix is
  # to pass the reason, so an override would be a second way to spell "no
  # reason". And NO DEFAULT — synthesizing "cancelled" would manufacture a
  # record nobody wrote, which is worse than a refusal.
  #
  # A REPLAY NEVER REACHES HERE. `idempotent_replay?/3` answers an already-
  # terminal row above, before this `with` chain opens, so re-closing a row
  # cancelled long ago (blank reason and all) still returns its stored receipt.
  defp check_cancel_reason("cancelled", reason) do
    if blank_reason?(reason), do: {:error, :cancel_reason_required}, else: :ok
  end

  # `done` and `blocked` — exempt BY NAME, never by falling through a catch-all.
  # `close_with_receipt/3` refuses anything outside the three terminal statuses
  # before the txn opens, so these two are the whole remainder.
  defp check_cancel_reason(status, _reason) when status in ~w(done blocked), do: :ok

  # Anything that is not a binary carrying a non-whitespace character is blank.
  # `nil` (the field omitted) and `""` (the measured fault) are the same fact —
  # no reason was given — and the ledger has no business telling them apart here.
  defp blank_reason?(reason) do
    not (is_binary(reason) and String.trim(reason) != "")
  end

  # The container exemptions live in `Tasks.CriteriaExemption` — ONE definition,
  # because the claim-time gate (task-9554c64bf51a0f81) consults the same
  # question and two lists that must agree are a divergence waiting to happen.
  defdelegate close_artifact_exempt?(doc), to: Barkpark.Tasks.CriteriaExemption, as: :exempt?

  # ── What counts as an artifact ───────────────────────────────────────────
  #
  # `#\d+` AND a 7-40 hex sha, in either order and anywhere in the text; OR a
  # pasted run. The sha floor of 7 is what keeps a PR number from doubling as
  # its own sha — a 4-5 digit `#14383` cannot satisfy `[0-9a-f]{7,40}`.
  @pr_number ~r/#\d+/
  @hex_sha ~r/\b[0-9a-f]{7,40}\b/i
  # A pasted run: a ``` fence, or a line whose first non-space characters are
  # `$ ` (the shell-prompt convention every close packet in this repo uses).
  @run_block ~r/```|(?:^|\n)[ \t]*\$ \S/

  # THREE ARMS, AND THE ORDER IS THE POINT (cch-w63). The STRUCTURED field is
  # asked first and second; prose is the last resort, not the first.
  #
  #   1. the caller's `landed` digest — what this close asserts.
  #   2. the row's STORED `content.landed` — what the merge path already
  #      RECORDED, at merge time, without anyone being awake.
  #   3. the prose reason.
  #
  # ARM 2 IS THE NEW ONE AND IT CLOSES A MEASURED HOLE. `POST
  # /v1/tasks/:id/landed` (Tasks.Landed, PR #14993) is called by
  # .github/workflows/landed-mark.yml on every push to main and writes
  # `content.landed = %{"prs" => [...], "commits" => [...]}` on the row the
  # squash body's `Task:` trailer names. That is the structured row-to-PR link
  # this gate exists to demand — and until now the gate could not see it: it
  # read ONLY the digest the CLOSER passed. A row whose merge sha was recorded
  # by CI days earlier still had to have the same two facts RETYPED INTO PROSE
  # (`#17092 ... 3aea6e99a`) before it could close done, and the `@pr_number` +
  # `@hex_sha` regexes below are what accepted the retyping. So the machine
  # already held the answer and made a human reconstruct it from a sentence,
  # which is the reconstruction the structured field was built to end.
  #
  # IT CANNOT WEAKEN THE GATE. `landed_artifact?/1` is unchanged and is the same
  # predicate all three arms are judged by: a PR number AND a 7-40 hex sha. A
  # stored digest that names only a PR, only a commit, or neither still fails
  # arm 2 exactly as a caller-supplied one does, and a row with no
  # `content.landed` at all reaches arm 3 with the behaviour it has today. The
  # only closes this admits are closes whose evidence the SERVER ITSELF wrote.
  defp close_artifact?(reason, landed, stored) do
    landed_artifact?(landed) or
      landed_artifact?(stored) or
      (is_binary(reason) and
         (Regex.match?(@run_block, reason) or
            (Regex.match?(@pr_number, reason) and Regex.match?(@hex_sha, reason))))
  end

  # The row's own landing record, as the merge path left it. `nil` for a row
  # that never landed — `landed_artifact?/1`'s non-map clause reads that as no
  # artifact, so an absent key is never an accidental pass.
  defp stored_landed(%Document{content: content}) when is_map(content),
    do: Map.get(content, "landed")

  defp stored_landed(_doc), do: nil

  # The structured twin of the prose form: a land digest that names BOTH a PR and
  # a commit. `%{"prs" => [...], "commit" => <sha>}` is written by the lead seal
  # and by the merge-event bridge; demanding those same two facts be retyped into
  # prose would break the ritual D288's comment above spells out, for no gain.
  #
  # It reads the SAME key vocabulary `landed_summary/1` reads — `prs` and
  # `commit` OR `commits`, string or atom key, list or scalar. Accepting a
  # narrower vocabulary HERE than the function that RENDERS the digest would
  # refuse a close whose own receipt line names the merge: the merge-event
  # bridge writes `commits`, the lead seal writes `commit`, and a gate that knew
  # only one of them would refuse half the sealed closes in the repo.
  defp landed_artifact?(landed) when is_map(landed) do
    raw_prs = Map.get(landed, "prs") || Map.get(landed, safe_atom("prs"))

    raw_commits =
      Map.get(landed, "commit") || Map.get(landed, "commits") ||
        Map.get(landed, safe_atom("commit")) || Map.get(landed, safe_atom("commits"))

    prs = raw_prs |> normalize_landed_list() |> Enum.reject(&(&1 in [nil, ""]))
    commits = normalize_landed_list(raw_commits)

    prs != [] and Enum.any?(commits, &(is_binary(&1) and Regex.match?(@hex_sha, &1)))
  end

  defp landed_artifact?(_landed), do: false

  defp unmet_after_autostamp(%Document{content: content}, landed, ack_override) do
    autostamped =
      if is_map(landed) and map_size(landed) > 0 and witnessed_prs(content, landed) != [] do
        content
        |> merge_gate_synthetics("", MapSet.new())
        |> MapSet.new(&Map.get(&1, "index"))
      else
        MapSet.new()
      end

    # A SECOND deduction, in the same spirit as the merge-gate one above and
    # bounded just as narrowly. An acknowledgement criterion is itself an
    # acceptance criterion, so a close that already answered it with a recorded
    # `ack_override` would otherwise be refused AGAIN by this gate, for the same
    # single fact, and the only way through would be to pass `criteria_override`
    # as well. That is the reflexive-override habit the D56 hints exist to
    # prevent: make people pass `criteria_override` routinely and it stops
    # meaning anything. So the ack rows — AND ONLY the ack rows, addressed by
    # `Acknowledgement.criterion_indices/1` — drop out when this close carries
    # an ack override. The reverse never holds: `criteria_override` cannot
    # discharge the acknowledgement gate, which runs BEFORE this one and reads
    # `ack_override` alone.
    acknowledged =
      if is_nil(ack_override) do
        MapSet.new()
      else
        MapSet.new(Acknowledgement.criterion_indices(content))
      end

    content
    |> unmet_criteria()
    |> Enum.reject(&MapSet.member?(autostamped, Map.get(&1, "index")))
    |> Enum.reject(&MapSet.member?(acknowledged, Map.get(&1, "index")))
  end

  # The durable override record, or nil when neither gate was overridden. ONE
  # `close_override` map so a re-read of the closed doc answers "was this close
  # honest?" in a single key — `actor` is who closed, `held_by` is who the ledger
  # thought held the lease, `reason` is why they overrode it anyway.
  defp compose_override_record(nil, nil, nil, nil, _worker_id), do: nil

  defp compose_override_record(
         holder_record,
         criteria_record,
         ack_record,
         artifact_record,
         worker_id
       ) do
    ts_iso = DateTime.utc_now() |> DateTime.to_iso8601()

    %{}
    |> maybe_put_override("holder", holder_record, worker_id, ts_iso)
    |> maybe_put_override("criteria", criteria_record, worker_id, ts_iso)
    |> maybe_put_override("acknowledgement", ack_record, worker_id, ts_iso)
    |> maybe_put_override("close_reason", artifact_record, worker_id, ts_iso)
  end

  defp maybe_put_override(acc, _key, nil, _worker_id, _ts_iso), do: acc

  defp maybe_put_override(acc, key, record, worker_id, ts_iso) do
    Map.put(acc, key, Map.merge(record, %{"actor" => worker_id, "ts" => ts_iso}))
  end

  # "Edited-under-you becomes a 409, never a silent close." When the caller did
  # NOT pin an explicit observed_rev AND the claim carries a work_digest, the
  # doc's current work-defining fields (title/brief/description/acceptance_criteria —
  # for criteria, only each entry's `criterion` TEXT is work-defining; the
  # met/evidence/attempts progress subfields a mid-claim `stamp` writes are
  # excluded by WorkDigest D5, so a worker's own stamps to an EXISTING
  # criterion never fence its close. A stamp that SEEDS a criterion is the
  # exception and fences correctly: it adds criterion TEXT, which IS the work
  # definition, so the holder must re-read and pin observed_rev before sealing
  # a row whose bar it just moved)
  # are re-digested inside this close txn and compared to the claim-time stamp.
  # Drift → {:error, {:doc_changed_since_claim, current_rev, changed_fields}} so
  # the worker re-reads the changed brief before closing against stale
  # assumptions. Three deliberate escape hatches keep this narrow:
  #   * an explicit observed_rev bypasses the digest check (the caller opted
  #     into today's strict full-rev CAS instead — see do_close_txn),
  #   * a claim WITHOUT a work_digest (pre-existing/legacy leases) closes
  #     exactly as before (back-compat), and
  #   * self-edits to code_refs/labels/last_worked_at never trip it — those
  #     fields are outside the digest by design (WorkDigest).
  defp check_work_digest(_doc, observed_rev_opt) when observed_rev_opt != nil, do: :ok

  defp check_work_digest(%Document{content: content} = doc, _no_observed_rev) do
    case content do
      %{"claim" => %{"work_digest" => stored} = claim} when is_binary(stored) ->
        field_digests = Map.get(claim, "work_field_digests", %{})
        current = WorkDigest.combined(WorkDigest.field_digests(doc.title, content))

        if current == stored do
          :ok
        else
          changed = WorkDigest.changed_fields(field_digests, doc.title, content)
          {:error, {:doc_changed_since_claim, doc.rev, changed}}
        end

      _ ->
        :ok
    end
  end

  defp apply_close_update(
         %Document{} = doc,
         worker_id,
         observed_rev,
         new_status,
         reason,
         criteria,
         landed,
         override_record,
         caller_token_id,
         session,
         context_compact
       ) do
    new_rev = generate_rev()
    ts_iso = DateTime.utc_now() |> DateTime.to_iso8601()

    # Stamp close metadata into the claim lease when one exists (work-tasks).
    # A never-claimed root/container task has no claim — close it without
    # inventing one; we only flip lifecycle_status.
    new_content =
      case doc.content do
        %{"claim" => claim} when is_map(claim) ->
          updated_claim =
            claim
            |> Map.put("closed_by", worker_id)
            |> Map.put("closed_at", ts_iso)
            # WHICH SESSION sealed the row (task-f79e39f4992749a5). `closed_by`
            # is the LANE worker id, so a close by a woken predecessor of the
            # same lane was indistinguishable from the live session's.
            # `closed_session` records the server-derived session beside it and
            # leaves `session` / `session_origin` alone, so a reader can still
            # see the claim-vs-close split. Attribution only; the close CAS
            # still fences on `worker + epoch` exactly as before.
            |> then(fn c ->
              if is_binary(session), do: Map.put(c, "closed_session", session), else: c
            end)
            # Beside `closed_by` / `closed_at` because it IS close metadata: the
            # compact of what this lease learned, stamped on the lease it
            # learned it under. A close that carries none leaves the claim map
            # byte-identical — there is no empty-compact arm, for the same
            # reason there is no empty-override arm two functions down.
            |> FlightRecorder.put_context_compact(context_compact)

          doc.content
          |> Map.put("lifecycle_status", new_status)
          |> Map.put("claim", updated_claim)

        _ ->
          Map.put(doc.content, "lifecycle_status", new_status)
      end

    # THE CLOSE-SIDE DISPOSITION ADVANCE (task-e91cbd0cceafc44e).
    #
    # `close` wrote no adjudication term at all — `git grep -c disposition` over
    # this file returned 0 — so a row staged `open` or `parked` and LATER closed
    # kept its pre-close term forever. That is not hypothetical: a census of
    # 1,320 dispositioned rows found 42 terminal rows still carrying `open` or
    # `parked`, their `disposition_reason` reading "AWAITING MERGE" and "STAYS
    # OPEN" beside a `close_reason` describing finished work. Two fields on one
    # row asserting opposite things, and every later reader had to guess which.
    #
    # SAME TRANSACTION, not a follow-up write: this rides the single rev-CAS
    # `fenced_content_write` below, so lifecycle and disposition advance together
    # or not at all. A second call could fail after the lifecycle landed and
    # recreate exactly the contradiction being closed.
    #
    # ONLY THE TERM MOVES. `disposition_reason` is deliberately NOT touched — it
    # is the durable WHY somebody wrote by hand, and a close has no better text
    # for it than the one already there; `close_reason` carries the close's own
    # sentence. Overwriting the reason to match the term would destroy the more
    # informative of the two.
    #
    # `Stage` REMAINS THE SANCTIONED VERB for a caller-chosen disposition. This
    # is not a second door into the vocabulary: close advances to exactly one
    # value, "closed", on exactly the terminal statuses, and a caller cannot
    # name a term here. The raw `/v1/data/mutate` refusal on `content.disposition`
    # is untouched.
    #
    # ABSENT STAYS ABSENT. A row that never carried a disposition is not GIVEN
    # one by being closed — birth adjudication is `ensure_disposition_via_verb`'s
    # business, and inventing a term here would manufacture an adjudication
    # nobody made.
    new_content = advance_disposition_on_close(new_content, new_status)

    # Dossier close rationale: one scalar write riding the close call. Blank
    # reasons never overwrite an existing value.
    new_content =
      case reason do
        r when is_binary(r) and r != "" -> Map.put(new_content, "close_reason", r)
        _ -> new_content
      end

    # Land digest rides the same close CAS as close_reason. Only a non-empty map
    # writes; a blank/absent digest never clobbers an existing one (a re-close or
    # a CI backfill can add it later without erasing a prior write).
    new_content = merge_landed(new_content, landed)

    # The loud override record rides the SAME rev-CAS write as the lifecycle
    # flip — an overridden close and its confession land together or not at all.
    new_content = merge_override_record(new_content, override_record)

    # Expectation close-out (living-values §8/§9 — "task proves paper"):
    # acceptance-criteria met/evidence updates ride the SAME rev-CAS write as
    # the lifecycle flip, following the close_reason precedent above. A
    # separate content mutation would race this CAS (close/3 otherwise writes
    # only lifecycle_status/claim/close_reason); folding it into the one
    # UPDATE makes close-and-evidence atomic — both land or neither does.
    # Merge is index-targeted and NEVER rewrites criterion text (the paper's
    # claim citation): only `met` + `evidence` flip. A conflicting update
    # (index out of range, or a `criterion` text guard that no longer
    # matches) aborts the whole close with a CAS-flavoured error so the
    # caller re-reads and retries — deliberate race handling, not silent
    # partial state.
    #
    # Merge-gate auto-stamp (Felix wave-9): the LEAD's merge close synthesizes
    # a met=true update for any acceptance criterion carrying an explicit
    # "merge_gate":true marker so no reviewer hand-patches it. See
    # `autostamp_merge_gate/6` for the conservative guards — it only fires on a
    # terminal `done` close that carries a land digest, and never touches an
    # index the caller already targeted, so a builder's pre-merge close (no
    # landed) is untouched. Runs through the SAME merge_criteria rev-CAS write.
    #
    # NOTHING HERE OBSERVES A MERGE (cch-w66-s2). The whole trigger is the
    # caller's own `landed` bytes, so the synthetics are computed ONCE and used
    # twice: once as criteria updates, and once as the provenance record that
    # names them as caller-asserted rather than verified. Both ride this single
    # rev-CAS write, so an autostamp and its confession land together or not at
    # all — the same discipline `close_override` already follows.

    # THE CLOSE-BODY DOOR (cch-w56-bl). `--set criteria:=[…]` flips the identical
    # `met` bit `Tasks.Stamp` guards, and nothing on this path ever asked whether
    # the criterion was a merge gate. A `done` close is stopped only
    # INCIDENTALLY, by the D289 criteria gate counting unmet criteria; a
    # `cancelled` close is exempt from every honesty gate on this path BY NAME —
    # correct on its own, since abandoning acceptance criteria is what cancelling
    # means, and wrong in combination, because the same command can flip a
    # declared gate to met on its way out. Measured on the live server: exit
    # zero, no flag, no marker check, no trace, and the met bit is what survives.
    #
    # A RECEIPT, NOT A REFUSAL. Refusing here would strand the legitimate arrears
    # sweep — a lead closing a genuinely merged, fully-green carrier by hand is
    # how 215 of these have been stamped — so the close still succeeds and the
    # ledger now names what was asserted. It is computed from the CALLER's own
    # criteria, deliberately BEFORE the synthetics are appended below: the
    # autostamp has its own `"close"` record, and counting its indices here
    # would confess the same act twice under two different names.
    new_content =
      merge_autostamp_record(
        new_content,
        "close_body_flips",
        close_body_flip_record(
          doc,
          criteria,
          worker_id,
          caller_token_id,
          new_status,
          ts_iso
        )
      )

    autostamps = autostamp_merge_gate(doc, criteria, worker_id, new_status, landed, ts_iso)
    criteria = if is_list(criteria), do: criteria ++ autostamps, else: criteria

    new_content =
      merge_autostamp_record(
        new_content,
        "close",
        close_autostamp_record(
          autostamps,
          worker_id,
          caller_token_id,
          landed,
          witnessed_prs(doc.content, landed),
          ts_iso
        )
      )

    with {:ok, new_content} <- merge_criteria(new_content, criteria) do
      case fenced_content_write(doc, observed_rev, new_content, new_rev) do
        {:ok, updated} -> {:ok, updated}
        :stale -> {:error, :stale_claim}
      end
    end
  end

  # merge_criteria/2 (the `[%{"index" => i, "met" => bool, "evidence" => str,
  # "criterion" => guard}]` close-out merge) moved to `Tasks.Internal` — ONE
  # definition shared with `Tasks.Stamp`, so mid-claim stamps and close-time
  # flips cannot drift. Imported above.

  # Land digest merge moved to `Tasks.Internal.merge_landed/2` — ONE definition
  # shared with `Tasks.Landed` (the non-holder landing mark), so a close's land
  # digest and a CI landing sentence accumulate under one rule instead of two.
  # Imported above.

  # A close that overrode nothing writes nothing (no empty `close_override` key
  # to make an honest close look confessed). A prior override on a re-closed
  # task is merged over, never erased.
  defp merge_override_record(content, record) when is_map(record) and map_size(record) > 0 do
    existing =
      case Map.get(content, "close_override") do
        m when is_map(m) -> m
        _ -> %{}
      end

    Map.put(content, "close_override", Map.merge(existing, record))
  end

  defp merge_override_record(content, _record), do: content

  # Merge-gate auto-stamp (Felix wave-9). Kills the recurring ledger toil where
  # the final "PR merged"/LEAD-CLOSED acceptance criterion is left met=false at
  # builder-close time and a reviewer hand-patches it every wave. When the LEAD
  # closes on merge, synthesize a met=true criteria update for any criterion the
  # AUTHOR explicitly marked with `"merge_gate" => true`.
  #
  # CONSERVATIVE by design — the union of ALL these must hold or nothing is
  # stamped (a builder's honest pre-merge close is never touched):
  #   * new_status is the terminal `done` (a cancelled/blocked close is not a merge),
  #   * a non-empty `landed` digest rides the close (the LEAD merge close carries
  #     one; a builder pre-merge close does not — this is what prevents recreating
  #     the Mode-A false-true bug),
  #   * the criterion carries the EXPLICIT `"merge_gate" => true` marker — never a
  #     text / last-entry / index heuristic (only 14/34 Felix children carry the
  #     'MERGE GATE' text convention, so a heuristic would both miss and misfire),
  #   * it is still `met` != true (idempotent — an already-stamped gate is left alone),
  #   * the caller's `criteria` payload did NOT already target that index (an
  #     explicit caller update always wins; we never overwrite it),
  #   * the criterion carries a non-empty `criterion` TEXT — see below.
  # The synthetic update rides the SAME merge_criteria + rev-CAS write as every
  # other close-time criteria flip, so it lands atomically with the close or not
  # at all.
  #
  # D56 (wave 5): merge_criteria now FAILS CLOSED on any met-flip that carries no
  # `"criterion"` text guard. This autostamp used to be the one blessed index-only
  # met-flip in the codebase — the exact hole that let a wrong index fabricate a
  # done — so it now threads the STORED text of the very row it is stamping into
  # the update. The guard is trivially satisfiable here (the index and the text
  # are read from the same in-lock list, so they cannot disagree), and threading
  # it keeps ONE rule with ZERO internal exemptions. A merge_gate criterion with
  # no text is UNGUARDABLE, so it is skipped rather than stamped through a hole —
  # authoring a merge-gate criterion with no wording is degenerate, and the close
  # still succeeds (that criterion is simply left for a human to stamp).
  #
  # cch-w66-s2: it returns the SYNTHETICS ONLY (the caller appends them), because
  # the same list is also what the provenance record names. Two readers, one
  # computation — a second traversal could disagree with the one that wrote.
  defp autostamp_merge_gate(%Document{} = doc, criteria, worker_id, "done", landed, ts_iso)
       when is_map(landed) and map_size(landed) > 0 and is_list(criteria) do
    if witnessed_prs(doc.content, landed) == [] do
      []
    else
      targeted = MapSet.new(criteria, &Map.get(&1, "index"))
      evidence = compose_merge_gate_evidence(doc, worker_id, landed, ts_iso)
      merge_gate_synthetics(doc.content, evidence, targeted)
    end
  end

  defp autostamp_merge_gate(_doc, _criteria, _worker, _status, _landed, _ts_iso), do: []

  # THE TRACE (cch-w66-s2). An autostamped criterion used to be indistinguishable
  # from a hand-proven one: `unmet_after_autostamp/2` deducts the gate from the
  # D289 unmet set, so `check_criteria_proven/6` returns `{:ok, nil}` and NO
  # `close_override` is minted — the deduction erased itself. This key is that
  # deduction's receipt, in `close_override`'s shape and by its precedent: ONE
  # content key a re-read answers "was this criterion PROVEN, or merely asserted?"
  # from, without parsing evidence prose.
  #
  # Two sub-keys, never overwriting each other, because they are two different
  # claims about the world:
  #   * "close"       — a close carried a `landed` map. NOTHING was observed;
  #     `verified: false`. The actor is recorded twice on purpose:
  #     `asserted_worker` is the client-supplied `worker_id` (see the
  #     "NONE OF THIS IS AUTHORIZATION" note in this module's header — not
  #     authorization, a caller can claim to be anyone) and
  #     `authenticated_token_id` is the api_token the server actually
  #     authenticated (nil for internal callers). A record that named only the
  #     first would carry the fabricator's chosen name and nothing else.
  #   * "merge_event" — `reconcile_merge_gate/3` saw a real merge webhook;
  #     `verified: true`.
  @autostamp_key "merge_gate_autostamp"

  defp close_autostamp_record([], _worker_id, _caller_token_id, _landed, _witnessed, _ts_iso),
    do: nil

  defp close_autostamp_record(autostamps, worker_id, caller_token_id, landed, witnessed, ts_iso) do
    %{
      "verified" => false,
      "source" => "close_landed_digest",
      "indices" => Enum.map(autostamps, &Map.get(&1, "index")),
      "asserted_worker" => worker_id,
      "authenticated_token_id" => caller_token_id,
      "landed" => landed_summary(landed),
      "witnessed_prs" => witnessed,
      "ts" => ts_iso
    }
  end

  # THE CLOSE-BODY FLIP RECORD (cch-w56-bl), in `close_autostamp_record/6`'s
  # shape and under its key: one act, one record, naming every declared merge
  # gate this close body raised from unmet to met.
  #
  # IT KEYS ON THE TRANSITION, not on being named. A criterion already met is
  # not raised by a close that mentions it, so mentioning it asserts nothing —
  # the same reason `merge_gate_synthetics/3` skips an already-met gate. And it
  # keys on the STORED criterion via `Criteria.merge_gated?/1`, never on the
  # caller's own text: the verdict has to come from what the ledger holds.
  #
  # `lifecycle_status` is recorded because it is the whole point. Every honesty
  # gate on this path exempts `cancelled` by name — which is why that arm flipped
  # declared gates at exit zero — so a reader must be able to see, on the record
  # itself, which close carried the flip.
  #
  # A close that raised no gate writes nothing (the nil clause below), so an
  # honest close stays byte-identical.
  defp close_body_flip_record(%Document{} = doc, criteria, worker_id, token_id, status, ts_iso)
       when is_list(criteria) do
    stored = Map.get(doc.content || %{}, "acceptance_criteria")

    indices =
      criteria
      |> Enum.filter(fn update ->
        is_map(update) and Map.get(update, "met") == true and
          raises_a_gate?(Criteria.at(stored, Map.get(update, "index")))
      end)
      |> Enum.map(&Map.get(&1, "index"))

    case indices do
      [] ->
        nil

      _ ->
        %{
          "verified" => false,
          "source" => "close_body_criteria",
          "indices" => indices,
          "lifecycle_status" => status,
          "asserted_worker" => worker_id,
          "authenticated_token_id" => token_id,
          "ts" => ts_iso
        }
    end
  end

  defp close_body_flip_record(_doc, _criteria, _worker, _token, _status, _ts), do: nil

  defp raises_a_gate?(nil), do: false

  defp raises_a_gate?(entry),
    do: Map.get(entry, "met") != true and Criteria.merge_gated?(entry)

  # A close that autostamped nothing writes nothing (mirrors
  # `merge_override_record/2`: an honest close leaves no receipt to explain
  # away). A prior record is merged over per sub-key, never erased — an
  # unverified close-time assertion stays readable after a later merge event
  # verifies the same criterion.
  defp merge_autostamp_record(content, _key, nil), do: content

  defp merge_autostamp_record(content, key, record) when is_map(record) do
    existing =
      case Map.get(content, @autostamp_key) do
        m when is_map(m) -> m
        _ -> %{}
      end

    Map.put(content, @autostamp_key, Map.put(existing, key, record))
  end

  # Shared merge-gate synthetic builder (used by the lead-close autostamp above
  # AND by `reconcile_merge_gate/3`, the merge-event bridge). Given the stored
  # criteria list, the composed `evidence`, and the set of indices the caller
  # ALREADY targets (an explicit caller update always wins), it returns synthetic
  # `%{"index","met","evidence","criterion"}` updates for every criterion that is
  # ALL of: an explicit `"merge_gate" => true` marker, not already `met`, not
  # caller-targeted, and carrying non-empty guardable text (the D56 fail-closed
  # guard has nothing to CAS against otherwise, so it is skipped — never stamped
  # through a hole). ONE definition keeps both writers on the exact same marker
  # semantics: no text/position/index heuristic, no drift.
  defp merge_gate_synthetics(content, evidence, %MapSet{} = targeted) do
    content
    |> merge_gate_criteria_list()
    |> Enum.with_index()
    |> Enum.filter(fn {entry, i} ->
      is_map(entry) and Map.get(entry, "merge_gate") == true and
        Map.get(entry, "met") != true and not MapSet.member?(targeted, i) and
        guardable_text(entry) != nil
    end)
    |> Enum.map(fn {entry, i} ->
      %{
        "index" => i,
        "met" => true,
        "evidence" => evidence,
        "criterion" => guardable_text(entry)
      }
    end)
  end

  # The stored criterion wording, or nil when there is nothing to CAS against.
  defp guardable_text(%{"criterion" => text}) when is_binary(text) and text != "", do: text
  defp guardable_text(_entry), do: nil

  # Criteria that READ as merge gates but carry no `merge_gate: true`, and are
  # not already met. `Criteria.merge_gated?/1` is the shared predicate, so an
  # explicit `merge_gate: false` still VETOES the wording here — a criterion
  # whose author declared it is not a gate is not reported as a stranded one.
  defp unflagged_worded_gates(indexed) do
    Enum.filter(indexed, fn {entry, _i} ->
      is_map(entry) and Map.get(entry, "merge_gate") != true and
        Map.get(entry, "met") != true and Criteria.merge_gated?(entry)
    end)
  end

  defp merge_gate_criteria_list(content) do
    case Map.get(content, "acceptance_criteria") do
      list when is_list(list) -> list
      _ -> []
    end
  end

  # The close-time autostamp's evidence sentence (cch-w66-s2).
  #
  # It used to read "auto: lead-closed on merge by <worker> (epoch <n>) — landed
  # <what>", which asserted TWO things nothing on this path observed: that the
  # closer is a LEAD (`worker_id` is a client-supplied body param — see the
  # "NONE OF THIS IS AUTHORIZATION" note in this module's header)
  # and that a MERGE happened (no GitHub call runs here, and none may: this
  # executes under `pg_advisory_xact_lock`, where a network round-trip converts a
  # fabrication bug into an availability bug). A scratch worker paid a gate citing
  # a foreign epic's PR and the ledger recorded it as a lead-closed merge.
  #
  # So the sentence now names exactly what was supplied — a caller-asserted land
  # digest, by a claimed worker, at a time — and says plainly that no merge was
  # observed. It must stay DISTINGUISHABLE from `compose_reconcile_evidence/3`,
  # which is written only after a real merge webhook:
  #
  #   this   : "auto: UNVERIFIED merge-gate autostamp — no merge observed; caller-asserted land digest from worker "lead-w" (epoch 5) naming PR #456 at <ts>"
  #   webhook: "auto: merge-reconciled by github-merge — landed PR #456 (commit abc123) at <ts>"
  #
  # The claim epoch is read from the doc's own claim lease (nil for an unclaimed
  # container close → rendered "?"); the landed summary prefers PR numbers, then a
  # commit sha, then file paths, so the evidence names the artifact it was HANDED.
  defp compose_merge_gate_evidence(%Document{content: content}, worker_id, landed, ts_iso) do
    epoch =
      case get_in(content, ["claim", "epoch"]) do
        nil -> "?"
        e -> to_string(e)
      end

    "auto: UNVERIFIED merge-gate autostamp — no merge observed; caller-asserted land digest " <>
      "from worker #{inspect(worker_id)} (epoch #{epoch}) naming #{landed_summary(landed)} at #{ts_iso}"
  end

  # THE WITNESS (cch-w65). The close-time autostamp used to fire on the caller's
  # bytes alone: any non-empty `landed` map on a terminal `done` close stamped
  # every `merge_gate: true` criterion met, and `unmet_after_autostamp/3` deducted
  # those same indices from the D289 criteria gate, so the close carried no
  # `close_override` record either. Nothing checked WHO was closing or WHETHER
  # the cited PR had anything to do with this task. A scratch worker paid a merge
  # gate citing a foreign epic's merged PR that it had never touched, and the
  # ledger stamped it.
  #
  # This closes the PR-REFERENCES-TASK axis, and it closes it against the server's
  # OWN observation rather than the caller's assertion. The `pull_request` merge
  # webhook resolves a merged PR to a task through THAT PR's `Task: <doc_id>`
  # trailer (`Plugins.Github.MergeEvents`), and `write_reconcile/5` persists what
  # it saw under `@autostamp_key`'s "merge_event" sub-key. So the ledger already
  # holds a verified PR→task join; the close path simply never read it. Now it
  # does: a close-time autostamp fires only for a PR the server watched arrive on
  # THIS task, and an unwitnessed assertion stamps nothing.
  #
  # The refusal is deliberately NOT a new error. The gate is left unmet, so the
  # existing criteria gate refuses the close and names the index, and a closer who
  # means it passes `criteria_override` — which is RECORDED in
  # `close_override.criteria`. That is the whole change in one sentence: a silent
  # fabrication becomes a signed one.
  #
  # NO NETWORK CALL IS ADDED, and none may be: this runs under
  # `pg_advisory_xact_lock`, where a GitHub round-trip would trade a fabrication
  # bug for an availability bug.
  #
  # WHAT THIS DOES NOT CLOSE: the ACTOR-AUTHORITY axis. `worker_id` is a
  # client-supplied body param (see the "NONE OF THIS IS AUTHORIZATION" note in
  # this module's header) and proves nothing, and `caller_token_id` — the bearer
  # the server really authenticated — carries no lead/reviewer role this ledger
  # models, so there is no authority to check it against. A caller who holds a
  # write token can still name any worker. What they can no longer do is have the
  # server manufacture a proof for a PR it never saw land here.
  defp witnessed_prs(content, landed) when is_map(content) and is_map(landed) do
    asserted = asserted_prs(landed)

    case asserted do
      [] ->
        []

      _ ->
        observed = MapSet.new(observed_prs(content))
        Enum.filter(asserted, &MapSet.member?(observed, &1))
    end
  end

  defp witnessed_prs(_content, _landed), do: []

  # The PR numbers a caller's land digest names, as strings — the SAME key
  # vocabulary `landed_summary/1` reads, so the evidence sentence and the witness
  # join can never disagree about which PRs were asserted.
  defp asserted_prs(landed) when is_map(landed) do
    (Map.get(landed, "prs") || Map.get(landed, safe_atom("prs")))
    |> normalize_landed_list()
    |> Enum.map(&to_string/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp asserted_prs(_landed), do: []

  # The PR numbers the server itself observed merging into THIS task. Records
  # written before this key existed carry only the prose summary, so those are
  # read back through the `#<number>` shape `landed_summary/1` emits — a whole
  # token, never a substring, so a witnessed #45 cannot vouch for an asserted
  # #456.
  defp observed_prs(content) do
    case get_in(content, [@autostamp_key, "merge_event"]) do
      %{} = record -> record_prs(record)
      _ -> []
    end
  end

  # The PR numbers an autostamp RECORD names. Records written before the `prs`
  # key existed carry only the prose summary, so those are read back through the
  # `#<number>` shape `landed_summary/1` emits. ONE definition, because the
  # witness join (`observed_prs/1`) and the discrepancy reconciliation
  # (`merge_discrepancy_record/3`) must never disagree about which PRs a stored
  # record claims — that disagreement IS the false verdict.
  defp record_prs(record) when is_map(record) do
    case asserted_prs(record) do
      [] -> summary_prs(Map.get(record, "landed"))
      prs -> prs
    end
  end

  defp record_prs(_record), do: []

  # ─── THE DISCREPANCY (task-4ab4a5b58bce97a6) ──────────────────────────────
  #
  # `@autostamp_key`'s "close" sub-key records that a close-time merge-gate
  # autostamp rested on the CALLER'S ASSERTION (`verified: false`). It was a
  # receipt and nothing more: nothing in the system ever went back and asked
  # whether the assertion turned out to be TRUE. This is that second look, and
  # it is deliberately here rather than in the close:
  #
  #   * the close runs under `pg_advisory_xact_lock` and cannot make a network
  #     call, so at close time there is nothing new to learn;
  #   * the merge webhook is the server's OWN observation and arrives later.
  #
  # So verification stays ASYNC, on the merge-event path, exactly where the row
  # asked for it. The record is NAMED — it says which PRs were asserted, which
  # the server has actually observed on this task, and which of the asserted
  # ones remain unwitnessed — because a boolean would only say "something is
  # wrong" while a reader needs to know WHICH PR the close leaned on.
  #
  # WHAT IT DOES NOT DO: it does not un-stamp, un-close, or refuse anything.
  # 76/2064 closes are foreign lead seals (D288/D289) and a hard refusal breaks
  # the seal ritual — the wave declined that policy on purpose. This makes the
  # false assertion LEGIBLE, which is the half that was missing.
  defp merge_discrepancy_record(content, landed, ts_iso) when is_map(content) do
    case get_in(content, [@autostamp_key, "close"]) do
      %{} = close_record ->
        build_discrepancy(content, close_record, landed, ts_iso)

      _ ->
        nil
    end
  end

  defp merge_discrepancy_record(_content, _landed, _ts_iso), do: nil

  defp build_discrepancy(content, close_record, landed, ts_iso) do
    asserted = record_prs(close_record)
    # What the server has observed on THIS task: every prior merge event, plus
    # the one being reconciled right now.
    observed = Enum.uniq(observed_prs(content) ++ asserted_prs(landed))
    observed_set = MapSet.new(observed)
    unwitnessed = Enum.reject(asserted, &MapSet.member?(observed_set, &1))

    cond do
      unwitnessed == [] ->
        nil

      # Idempotent across replayed deliveries: a record that already says the
      # same thing is not rewritten, so a redelivered webhook does not burn a
      # rev restating a discrepancy the row already carries.
      already_recorded?(content, unwitnessed, observed) ->
        nil

      true ->
        %{
          "verified" => true,
          "source" => "merge_event_reconcile",
          "kind" => "asserted_pr_not_merged_for_this_task",
          "asserted_prs" => asserted,
          "unwitnessed_prs" => unwitnessed,
          "observed_prs" => observed,
          "close_indices" => Map.get(close_record, "indices"),
          "asserted_worker" => Map.get(close_record, "asserted_worker"),
          "authenticated_token_id" => Map.get(close_record, "authenticated_token_id"),
          "message" => discrepancy_message(unwitnessed, observed),
          "ts" => ts_iso
        }
    end
  end

  defp already_recorded?(content, unwitnessed, observed) do
    case get_in(content, [@autostamp_key, @discrepancy_key]) do
      %{"unwitnessed_prs" => ^unwitnessed, "observed_prs" => ^observed} -> true
      _ -> false
    end
  end

  defp discrepancy_message(unwitnessed, observed) do
    seen =
      case observed do
        [] -> "no PR at all"
        prs -> "PR " <> Enum.map_join(prs, ", ", &"##{&1}")
      end

    "the close asserted " <>
      "PR " <>
      Enum.map_join(unwitnessed, ", ", &"##{&1}") <>
      " as this task's landing and the merge-gate autostamp was written on those bytes; " <>
      "the server has since observed #{seen} merge for this task and has never observed " <>
      Enum.map_join(unwitnessed, ", ", &"##{&1}") <>
      " here. The stamp stands and is NOT withdrawn — this record names what it rests on."
  end

  # A discrepancy found on an arm that stamps nothing still has to be STORED —
  # `:already_stamped` is precisely the case where the close got there first.
  # The verdict returned to the caller is unchanged either way: a lost rev-CAS
  # race leaves the record for the next delivery rather than turning a
  # successful reconcile into an error the webhook would retry forever.
  defp record_discrepancy_only(_doc, nil, verdict), do: verdict

  #
  # task-415cc445dacc889a: the record moves the rev, so it carries the same
  # `task.criterion` event `write_reconcile/6` writes for this key, in this
  # transaction. Without it the one record naming a false close was invisible
  # to `bp task events`, SSE and the board, and the silent rev move tripped the
  # next CAS writer's fence with nothing to explain it. The broadcast rides
  # back out to `reconcile_merge_gate/3`, which emits it after commit.
  defp record_discrepancy_only(%Document{} = doc, record, verdict) do
    new_content = merge_autostamp_record(doc.content || %{}, @discrepancy_key, record)
    observed_rev = doc.rev

    case fenced_content_write(doc, observed_rev, new_content, generate_rev()) do
      {:ok, updated} ->
        ev =
          insert_mutation_event!(
            updated,
            @event_task_criterion,
            observed_rev,
            "github-merge",
            %{"merge_reconcile" => %{"discrepancy" => true}}
          )

        {:discrepancy_recorded, verdict,
         [task_broadcast(updated, @event_task_criterion, ev, observed_rev)]}

      :stale ->
        verdict
    end
  end

  defp summary_prs(summary) when is_binary(summary) do
    ~r/#(\d+)/
    |> Regex.scan(summary)
    |> Enum.map(fn [_, number] -> number end)
    |> Enum.uniq()
  end

  defp summary_prs(_summary), do: []

  defp landed_summary(landed) do
    prs = normalize_landed_list(Map.get(landed, "prs") || Map.get(landed, safe_atom("prs")))
    commit = Map.get(landed, "commit") || Map.get(landed, "commits")
    files = normalize_landed_list(Map.get(landed, "files") || Map.get(landed, safe_atom("files")))

    cond do
      # Merge-event reconcile carries BOTH a PR number and the merge commit sha —
      # name both so the evidence points at the exact merge artifact (criterion 1).
      prs != [] and is_binary(commit) and commit != "" ->
        "PR " <> Enum.map_join(prs, ", ", &"##{&1}") <> " (commit #{commit})"

      prs != [] ->
        "PR " <> Enum.map_join(prs, ", ", &"##{&1}")

      is_binary(commit) and commit != "" ->
        "commit #{commit}"

      files != [] ->
        Enum.join(files, ", ")

      true ->
        "merge"
    end
  end

  # After a task flips to `done`, walk every inbound `blocks` edge and flip the
  # dependent's lifecycle_status "blocked"→"open" IFF every one of ITS blockers
  # is now `done`. Same advisory-lock-guarded transaction so two concurrent
  # closes can't double-flip the same dependent. Returns one broadcast bundle
  # per flipped dependent for the caller to announce after commit.
  defp cascade_unblock_dependents!(%Document{content: %{"lifecycle_status" => "done"}} = parent) do
    parent
    |> Map.fetch!(:id)
    |> Edges.dependents(kind: :blocks)
    |> Enum.flat_map(fn %Document{} = dep ->
      if all_blockers_done?(dep) and Map.get(dep.content, "lifecycle_status") == "blocked" do
        new_rev = generate_rev()
        new_content = Map.put(dep.content, "lifecycle_status", "open")

        # The stored row, not a reconstruction: this receipt is BROADCAST —
        # `Content.Broadcast` copies `doc.updated_at` onto three PubSub topics —
        # so a struct-merge here ships a stale timestamp to every LiveView and
        # SSE consumer. The hard match on `{:ok, _}` preserves the previous
        # `{1, _} =` assertion: under the per-task advisory lock a lost fence
        # here is a bug, not a race to swallow.
        {:ok, unblocked} = fenced_content_write(dep, dep.rev, new_content, new_rev)

        ev = insert_mutation_event!(unblocked, @event_task_mutated, dep.rev)
        [task_broadcast(unblocked, @event_task_mutated, ev, dep.rev)]
      else
        []
      end
    end)
  end

  defp cascade_unblock_dependents!(_non_done_parent), do: []

  # Land-under-you notice (task-obsession layer 4, the genuinely-new half — the
  # rest of "scope overlap" is already the claim.resources / resource_conflict
  # machinery). When a task closes carrying a land digest, any IN-PROGRESS task
  # whose claimed scope (content.claim.resources) intersects the landed files
  # gets a `task.landed_under_you` mutation event so its worker knows to rebase.
  #
  # PURE NOTIFICATION — never mutates the affected task; it rides the existing
  # mutation-event/broadcast channel (same as the unblock cascade). ADVISORY —
  # emitted after the close has already committed. Tenant-scoped and fail-closed:
  # an unscoped closer (nil workspace) emits nothing rather than blasting every
  # tenant.
  defp notify_landed_under_you!(%Document{content: content} = closed, by_worker) do
    files =
      content
      |> get_in(["landed", "files"])
      |> List.wrap()
      |> Enum.filter(&is_binary/1)

    ws = Map.get(closed, :workspace_id)

    if files == [] or is_nil(ws) do
      []
    else
      do_notify_landed(closed, files, ws, by_worker)
    end
  end

  defp do_notify_landed(%Document{} = closed, files, ws, by_worker) do
    project_id = Map.get(closed, :project_id)

    from(d in Document,
      where: d.type == "task",
      where: fragment("?->>'kind'", d.content) == "task",
      where: fragment("?->>'lifecycle_status'", d.content) == "in_progress",
      # SQL-side overlap: the claim holds at least one of the landed files.
      where: fragment("jsonb_exists_any(?->'claim'->'resources', ?)", d.content, ^files),
      where: d.id != ^closed.id,
      where: d.dataset == ^closed.dataset
    )
    |> Scope.scope_to_workspace(ws, project_id)
    |> Repo.all()
    |> Enum.map(fn %Document{} = affected ->
      meta = %{
        "landed_under_you" => %{
          "landed_task" => closed.doc_id,
          "files" => resource_overlap(affected, files),
          "by_worker" => by_worker
        }
      }

      ev =
        insert_mutation_event!(affected, @event_landed_under_you, affected.rev, "api", meta)

      task_broadcast(affected, @event_landed_under_you, ev, affected.rev)
    end)
  end

  defp resource_overlap(%Document{content: content}, files) do
    held =
      content
      |> get_in(["claim", "resources"])
      |> List.wrap()

    Enum.filter(files, &(&1 in held))
  end

  # cch-w3-task-birth-attribution: a blocker must be done AND attributable —
  # the same predicate the ready queue and the claim door use. See
  # Tasks.DependencySatisfaction for why this is a read-side narrowing rather
  # than a guard on the birth path.
  #
  # The cascade-unblock also used to read ONLY the `blocks` edges, so a row held
  # back by `content.dependencies` could be flipped from `blocked` to `open`
  # here by the close of an unrelated blocker — the queue would then keep
  # withholding it, and nothing would say why. `Tasks.Blockers` is the ONE
  # blocker set; the queue, the claim door and this sweep all read it.
  defp all_blockers_done?(%Document{} = dep), do: Blockers.all_satisfied?(dep)

  # `done` and `cancelled` are terminal; `blocked` is an honest partial and the
  # row is still live work, so its disposition is left alone. The guard is on
  # the PRESENCE of a disposition, so an unadjudicated row stays unadjudicated.
  @terminal_for_disposition ~w(done cancelled)

  defp advance_disposition_on_close(content, new_status)
       when new_status in @terminal_for_disposition do
    case Map.get(content, "disposition") do
      nil -> content
      _present -> Map.put(content, "disposition", "closed")
    end
  end

  defp advance_disposition_on_close(content, _non_terminal), do: content
end
