defmodule Barkpark.Tasks.Stamp do
  @moduledoc false
  # Criterion-level MID-CLAIM evidence (expressive-agent-loops D3/D6/D7/D8) —
  # stamp ONE acceptance criterion while the claim is live instead of only at
  # close. Stamp is progress, close is the seal: close still validates the
  # full set; a stamped criterion just makes the ledger narrate the run live.
  #
  # Two outcomes, evidence or nothing (D3):
  #
  #   * `{:met, evidence}` — flips the criterion's `met` to true and writes the
  #     (REQUIRED, non-empty) evidence. A met without evidence is rejected
  #     before any DB work — a lock never flips on an empty claim. It ALSO
  #     requires `:criterion_text` (D56): the index alone is not enough to
  #     identify a criterion, and an unguarded index-only met-flip is the
  #     proven false-done vector (`:criterion_text_required`).
  #   * `{:miss, note}` — records the honest attempt WITHOUT flipping: appends
  #     `%{"note","ts","worker"}` to the criterion's `attempts` list (bounded
  #     to the 5 most recent, app-enforced) and PINS `met` explicitly to its
  #     current value. The merge default met→true is never inherited (D8's
  #     proven lock-flipping footgun).
  #   * `{:withdraw, note}` — THE WITHDRAWAL (D745). Review found the stamped
  #     proof false: lower `met` to false, leave the original `evidence`
  #     untouched, and append a `withdrawals` record naming who/why/when plus
  #     the evidence it supersedes. See THE WITHDRAWAL below.
  #   * `{:amend, {new_criterion, note}}` — THE AMENDMENT
  #     (task-a1df012e89b1e289). Review found the criterion SENTENCE false:
  #     replace the wording, PRESERVE the sentence it replaces on an
  #     `amendments` record naming who/why/when, and touch neither `met` nor
  #     `evidence`. See THE AMENDMENT below.
  #
  # Stamp joins the CLOSE lock family (D6): the controller resolves doc_id →
  # `documents.id` and this module locks `task:<uuid>` — it must serialize
  # with close over the same criteria list. Same advisory-lock + in-lock
  # re-read + CAS-on-rev + durable mutation_event + post-commit broadcast
  # shape as `Tasks.Close` / `Tasks.Release`.
  #
  # Auth = holder + epoch (D7): the caller must BE the lease holder
  # (`Internal.check_holder/2`, shared with Release) AND pass close's exact
  # epoch fence — a lapsed/fenced claim cannot stamp; renew (same-worker
  # re-claim) then restamp. Only an `in_progress` task has a live claim to
  # stamp under; anything else is `{:not_in_progress, status}`.
  #
  # The claim-time work_digest is NOT checked here (stamp is progress, not the
  # seal) and — by WorkDigest's D5 narrowing — the stamp's own writes never
  # trip the digest fence on the later default-path close.
  #
  # Emits a `task.criterion` mutation_events row in the SAME transaction (D8,
  # one event funnel), its document map carrying a `"criterion_stamp"` payload
  # (`index`, `result` "met"|"miss"|"withdrawn", `worker`) so the events feed
  # and every board can render the stamp without diffing content. A withdrawal
  # additionally carries `"withdrawn" => true` on that payload, so a feed
  # consumer can select corrections without string-matching the result.
  #
  # A stamp that WRITES EVIDENCE also carries `evidence_sha256` (over the raw
  # bytes, before any normalisation) and `evidence_bytes`. THE LIMIT BELONGS
  # WITH THE FIELD: these prove the evidence at index N CHANGED between two
  # stamps. They do NOT prove misalignment, and they CANNOT recover what was
  # written. Anyone reading this as "the feed carries evidence provenance" will
  # conclude the ledger can reconstruct a misfiled stamp — it cannot. Before
  # they existed a misaligned stamp that was later re-stamped left no trace
  # anywhere: overwritten in the row, never captured here.
  #
  # THE WITHDRAWAL (D745, wave 62). Before this verb existed, a reviewer who
  # refuted a stamped proof had no write that could lower the lock — `--met`
  # only raises and `--miss` pins — so the correction went into the criterion's
  # own evidence prose and every board kept reading MET. Twelve criteria across
  # two rows carry exactly that today. `--withdraw` is the missing verb, and it
  # is deliberately NOT a permission to un-flip silently: it lowers the lock,
  # keeps the superseded evidence readable, and signs the correction.
  #
  # AUTHORITY, and why it differs from `--met` (this is the load-bearing part).
  # A stamp proves work in flight, so it is holder-only, epoch-fenced and
  # `in_progress`-only. A withdrawal is the OPPOSITE animal: reviews land AFTER
  # the close, which is precisely when the false flag starts lying to boards.
  # Both real instances of the class are sealed rows — one `done`, one
  # `cancelled` — so an in_progress-only withdrawal could not correct a single
  # live instance of the defect it was built for. The fence is therefore chosen
  # from the STORED row:
  #
  #   * an `in_progress` row fences exactly like a stamp — holder-only plus the
  #     same epoch CAS. Nothing changes for work in flight.
  #   * any other row (done, cancelled, blocked, open) has no LIVE lease to
  #     fence against, so the caller must instead pin `:observed_rev` to the rev
  #     it read. That is the same read-before-write proof close offers as
  #     `--set observed_rev=…`: you cannot correct a row you did not read.
  #     Missing → `:observed_rev_required`; stale → `:stale_claim`.
  #
  # LIVENESS, NOT PRESENCE, picks the arm. A closed row KEEPS its claim as a
  # receipt — close stamps `closed_at`/`closed_by` onto it instead of deleting
  # it — so branching on "has a claim" would force a reviewer to type the
  # departed holder's worker id and its final epoch, impersonating the worker
  # whose proof they are refuting. Both live instances of this defect are
  # exactly that shape: cch-w58-s2 carries worker "lead-loop" epoch 10 with
  # closed_at 2026-08-19, and arpss-share-link-object-authz-close carries
  # worker "decide-arpss-w8-sharelink" epoch 7.
  #
  # This never lets a withdrawal fabricate anything: it only ever LOWERS a
  # lock, appends a signed record, and leaves the seal, the close_reason and
  # the original evidence exactly as they were.

  # THE POST-CLOSE ATTEMPT (task-d68754135a6a9f66). `--miss` on a TERMINAL row
  # (`done` / `cancelled`) is admitted on the same fence as a withdrawal, and
  # for the same measured reason. A closer who has legitimately verified
  # something about a sealed row had NO sanctioned per-criterion write — every
  # stamp came back `not_in_progress:done` — so they reached for a raw
  # `/v1/data/mutate` that pastes ONE evidence string across every remaining
  # criterion. That substitution is measurable: roughly 43-57 tasks and 95-130
  # criteria carry it, and one row confesses it verbatim in its own evidence
  # ("stamp failed on already-closed task, criteria corrected via mutate").
  #
  # ONLY the attempt shape is admitted. `{:met, _}` on a terminal row is still
  # `{:not_in_progress, status}` — a met-flip after close rewrites the very
  # verdict the close sealed, and it OVERWRITES `evidence`, which is precisely
  # what makes the met path unsafe behind the seal. An attempt overwrites
  # nothing: `Internal.apply_entry_update`'s attempt clause PINS `met` to its
  # stored value and touches neither `evidence` nor the criterion text, so a
  # post-close miss is append-only by construction rather than by convention.
  #
  # `cancelled` is NOT distinguished from `done`. Both are terminal, both keep
  # their claim as a receipt, and the harm the seal guards against — a rewritten
  # verdict — is identical under either label; a rule that split them would only
  # invite the raw mutate back on whichever side it refused.
  #
  # OPEN and BLOCKED rows are deliberately NOT admitted. They keep
  # `{:not_in_progress, status}`: those rows can still be CLAIMED and stamped
  # under a live lease, so the instrument is not missing there, and this change
  # stays as narrow as the defect it cures.
  #
  # The attempts bound stays SHARED at 5 (`Internal.@attempts_bound`) rather
  # than getting a separate post-close bucket. A second list is a second thing
  # every board, renderer and reader must know about, and the eviction it would
  # buy is theoretical: a post-close annotator writes ONE attempt per criterion,
  # so evicting a builder's five mid-claim attempts takes five separate sweeps
  # over the same criterion. If that ever happens, a separate bound is a purely
  # additive change with no migration.
  #
  # The `task.criterion` event carries `"post_close" => true` when the STORED
  # row was terminal at stamp time, so a board can select post-close annotation
  # out of live progress on a boolean instead of joining against lifecycle.

  # THE AMENDMENT (task-a1df012e89b1e289). `--withdraw` corrects a false
  # ANSWER. Nothing corrected a false QUESTION. A criterion's TEXT was
  # immutable once its row sealed: `close --set criteria` is close-only,
  # `--withdraw` lowers `met` and cannot edit wording, `/v1/data/mutate` refuses
  # the key and names the task verbs, `stage` reaches only row-level slots, and
  # `Tasks.TerminalCriteriaFence` refuses the document door outright. So a
  # criterion sentence proven FALSE could not be corrected anywhere a reader
  # reaches.
  #
  # That is not hypothetical. Two rows on main today assert an absence the tree
  # refutes while reading met=true: `jf-w1-engine-narrow-dark-fixes` c4 ("the
  # code they describe is NOT on origin/main") against the `.bp-lineage__body`
  # `overflow-wrap` and `.bp-duel__table` `overflow-x` rules in
  # paper-surface.css, and `jf-w1-media-cors-upstream` c3 ("No PR was ever
  # opened") against `pipeline :media_public_cors` in BarkparkWeb.Router
  # (PR #15408, merged). Both close with "This criterion
  # remains NOT MET" beside met=true. An audit reading criteria text rather than
  # the tree concludes the opposite of the truth, in both directions.
  #
  # IT IS `--withdraw`'s SHAPE, deliberately, rather than a second one:
  #
  #   * NEVER A SILENT REWRITE. The superseded wording is snapshotted onto an
  #     unbounded `amendments` list with who / why / when, so the sentence a
  #     reader was once shown stays readable.
  #   * THE SAME AUTHORITY SPLIT. Liveness, not presence, picks the fence — an
  #     `in_progress` row is holder + epoch, any other row pins `--observed-rev`
  #     — because a sealed row keeps its claim only as a RECEIPT and a presence
  #     test would make a corrector impersonate the departed holder.
  #   * THE SAME CRITERION-TEXT CAS, mandatory. Re-wording the wrong neighbour
  #     is as much a lie as flipping it.
  #   * IT MOVES NO LOCK. `met` is pinned to its stored value and `evidence` is
  #     untouched, so it can neither fabricate a done nor erase a proof — which
  #     is also why a MERGE GATE is amendable with no `--merge-gated`.
  #
  # BOTH SURFACES IN ONE CAS, and this is the half-fix the gap was FOUND by. A
  # task carries its criteria twice: `acceptance_criteria[N].criterion` and
  # `brief.blocks[criteria-list].items[N]`, and the brief is what `bp task get`
  # prints FIRST. The second surface is not patched here — it is re-derived by
  # `Internal.fenced_content_write/4`, whose `resync_brief_on_mirrored_change/2`
  # runs inside the same rev-fenced `Repo.update_all`. One statement, one rev,
  # both surfaces or neither. Writing the brief separately would be two CAS
  # writes with a window between them, which is the defect wearing a fix's
  # clothes.
  #
  # THE REJECTED ALTERNATIVE, recorded so it is not re-proposed: a deliberate
  # reopen -> `close --set criteria` cycle. It puts a finished row back in
  # `bp task ready`, disturbs close attribution, and is precisely the
  # resurrection the done->done adjudication edge exists to avoid.

  import Barkpark.Tasks.Internal,
    only: [
      generate_rev: 0,
      fenced_content_write: 4,
      insert_mutation_event!: 5,
      caller_stamp: 1,
      check_holder: 2,
      merge_criteria: 2,
      task_broadcast: 4,
      emit_broadcasts: 1
    ]

  alias Barkpark.Tasks.AmendmentConfirmation
  alias Barkpark.Tasks.LockKey
  alias Barkpark.Content.Document
  alias Barkpark.Repo
  alias Barkpark.Tasks.Criteria
  alias Barkpark.Tasks.CriteriaReview
  alias Barkpark.Tasks.EvidenceDurability

  @event_task_criterion "task.criterion"

  # THE ONE RECEIPT KEY. Deliberately the SAME content key `Tasks.Close` writes
  # its autostamp provenance under (`Close`'s `@autostamp_key`): a reader asking
  # "was this criterion PROVEN, or merely asserted?" must have ONE place to look,
  # whichever door did the asserting. `merge_gate_override_receipt_test.exs`
  # reads both doors through a single constant, so a drift between the two
  # literals reds there rather than splitting the answer across two keys.
  @autostamp_key "merge_gate_autostamp"

  # A LIST, unlike close's sub-keys — see `append_override_record/2`.
  @stamp_override_key "stamp_overrides"

  # The TERMINAL lifecycles — sealed by close, and the only statuses on which
  # a post-close `--miss` attempt is admitted. `open` / `blocked` stay refused:
  # they can still be claimed, so the per-criterion instrument is not missing
  # there. Kept as a literal list because it is used in a guard.
  @terminal_statuses ~w(done cancelled)

  @doc """
  Stamp one acceptance criterion on a claimed task.

  ## Arguments
    * `task_id` — `documents.id` (uuid) of the task (the controller resolves
      the wire `doc_id`, close's `find_task_by_doc_id` pattern).
    * `worker_id` — must equal the lease holder (`content.claim.worker`).
    * `opts`
      * `:observed_epoch` (required integer) — close's exact epoch fence.
      * `:criterion` (required integer ≥ 0) — index into
        `content.acceptance_criteria`.
      * `:outcome` (required) — `{:met, evidence}` | `{:miss, note}` |
        `{:withdraw, note}` | `{:amend, {new_criterion, note}}`.
      * `:criterion_text` — the criterion's EXPECTED stored text, threaded into
        the merge as the `"criterion"` CAS key. **REQUIRED for `{:met, _}`**
        (D56): without it the merge fails closed with
        `:criterion_text_required`, because an index-only met-flip silently
        lands on whatever row the index hits (the 1-based-habit off-by-one that
        fabricated a done in Wave 4). With it, a mis-based index whose text does
        not match the row is REJECTED (`:criteria_mismatch`) instead of flipping
        the neighbour. OPTIONAL for `{:miss, _}` — a miss flips nothing.
      * `:observed_rev` (optional string) — REQUIRED for `{:withdraw, _}` and
        `{:amend, _}` on a
        row that carries no claim (a sealed / released row) AND for
        `{:miss, _}` on a TERMINAL row (`done` / `cancelled`): the `rev` the
        caller read. It is CAS'd against the stored rev inside the lock. Unused
        on any row stamped under a live claim, where the epoch fence applies
        instead.
      * `:merge_gated` (optional NON-EMPTY REASON STRING, default absent) — the
        LEAD-OWNED override that releases the MERGE-GATE refusal below. It is a
        REASON, not a boolean: `true` (or any other non-string) releases
        NOTHING, because an override that costs one word and records nothing is
        indistinguishable on the record from the reflex it is supposed to make
        expensive. The controller refuses the legacy bare-boolean spelling with
        a 400 rather than reading it as a reason-less override. LEAD-OWNED is a
        CONVENTION, not an authorization: nothing checks that the caller is a
        lead, and nothing can, because the server authenticates an api_token and
        not the `worker_id` the caller typed (`check_merge_gate/6` says so at the
        point of permit). Without it a `{:met, _}` on a merge-gated row fails
        with `:merge_gated_criterion`.
        USING IT MINTS A RECEIPT: an override that actually lifts the refusal
        appends a record to `content.merge_gate_autostamp.stamp_overrides` on
        the same rev-CAS write as the flip (see `check_merge_gate/6`), and the
        REASON is a field on that record — `close_override.*`'s shape, where
        `reason` sits beside the actor and the ts. The flag on a row that is NOT
        a gate lifts nothing and records nothing.
      * `:caller_token_id` (optional) — audit stamp on the event row.
      * `:caller_user_id` (optional) — the token's owner. With the token it is
        recorded on an amendment and on a confirmation, so the writer of a
        wording cannot confirm it under another worker name or token.

  THE MERGE-GATE REFUSAL. A criterion the LEAD closes on merge is not the
  builder's to flip — flipping it fabricates a done before the PR exists (the
  live footgun that fabricated a done in wave 4). `Criteria.merge_gated?/1`
  decides, reading the STORED row inside the close-family lock: the structural
  `merge_gate` flag when the author set one, the wide prose convention
  otherwise. The check lives HERE, not in the CLI, for two reasons that the
  CLI-side version could not satisfy: only the server can see the stored
  `merge_gate` flag (the CLI has nothing but the `--criterion-text` the caller
  typed), and a CLI-only guard is bypassed entirely by a direct POST to this
  endpoint.

  Errors: `:not_found`, `{:not_in_progress, status}`, `:not_holder`,
  `:fenced_off`, `:stale_claim`, `:criteria_index_out_of_range`,
  `:criteria_mismatch`, `:criterion_text_required`, `:evidence_required`,
  `:note_required`, `:invalid_criteria`, `:merge_gated_criterion`,
  `:branch_only_evidence`,
  `:observed_rev_required`, `:criterion_not_met`,
  `:amended_criterion_required`, `:criterion_unchanged`,
  `{:amendment_unconfirmed, [index]}`, `:nothing_to_confirm`,
  `:self_confirmation`.
  """
  def stamp(task_id, worker_id, opts \\ []) when is_binary(worker_id) do
    observed_epoch = Keyword.fetch!(opts, :observed_epoch)
    index = Keyword.fetch!(opts, :criterion)
    outcome = Keyword.fetch!(opts, :outcome)
    criterion_text = Keyword.get(opts, :criterion_text)
    caller_token_id = Keyword.get(opts, :caller_token_id)
    # A REASON or nothing. A non-string (the legacy `true`) is not an override.
    merge_gated = normalize_merge_gated(Keyword.get(opts, :merge_gated))
    observed_rev = Keyword.get(opts, :observed_rev)
    # The reporter-loop flag, carried only to the SEED clause of
    # `Internal.merge_criteria/2` — the literal `true` and nothing else.
    ack_gate = Keyword.get(opts, :ack_gate) == true

    with {:ok, update, result_tag} <- build_update(index, outcome, worker_id, criterion_text),
         update = update |> put_ack_gate(ack_gate) |> put_confirmer(opts) do
      do_stamp_txn(
        task_id,
        worker_id,
        observed_epoch,
        update,
        result_tag,
        caller_token_id,
        merge_gated,
        observed_rev
      )
    end
  end

  # Build the merge_criteria update for the outcome — the ONLY place a stamp
  # payload is shaped, so `met` is always explicit and a miss always carries
  # its attempt. Validation is here (not just the controller) so internal
  # callers get the same evidence-or-nothing contract.
  #
  # `criterion_text` is the criteria-grain CAS: `put_guard` sets the `"criterion"`
  # key on the update map ONLY when a non-empty string is given, so
  # `Internal.merge_criteria` rejects a mis-based / off-by-one index
  # (`:criteria_mismatch`) whose text does not match the stored row. A blank / nil
  # guard leaves the update unguarded — which merge_criteria now REFUSES on a
  # met-flip (`:criterion_text_required`, D56). The refusal lives in
  # merge_criteria, not here, so EVERY write path (stamp AND close) fails closed
  # from one definition; a miss carries no lock to flip and stays permissive.
  defp build_update(index, _outcome, _worker, _text)
       when not (is_integer(index) and index >= 0),
       do: {:error, :invalid_criteria}

  # THE DURABILITY CHECK sits here, on the ONE clause that writes a met
  # criterion's evidence, so every caller of every stamp surface meets it. It
  # runs BEFORE the transaction: a refusal costs the stamper one line while the
  # missing sha is still in their hands, which is the whole economics of
  # task-f6fba9a87369ce8e. Six weeks later no audit can recover it.
  defp build_update(index, {:met, evidence}, _worker, text)
       when is_binary(evidence) and evidence != "" do
    case EvidenceDurability.check(evidence) do
      :ok ->
        {:ok, put_guard(%{"index" => index, "met" => true, "evidence" => evidence}, text), "met"}

      {:error, :branch_only_evidence} = err ->
        err
    end
  end

  defp build_update(_index, {:met, _no_evidence}, _worker, _text),
    do: {:error, :evidence_required}

  defp build_update(index, {:miss, note}, worker, text) when is_binary(note) and note != "" do
    attempt = %{
      "note" => note,
      "ts" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "worker" => worker
    }

    {:ok, put_guard(%{"index" => index, "attempt" => attempt}, text), "miss"}
  end

  defp build_update(_index, {:miss, _no_note}, _worker, _text), do: {:error, :note_required}

  # The withdrawal update. `met` is written EXPLICITLY false (never inferred),
  # and the record carries the signature — who, why, when — that the prose
  # convention it replaces could only assert. `merge_criteria` snapshots the
  # superseded evidence onto the record, because only it can see the stored row.
  defp build_update(index, {:withdraw, note}, worker, text)
       when is_binary(note) and note != "" do
    record = %{
      "note" => note,
      "ts" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "worker" => worker
    }

    {:ok, put_guard(%{"index" => index, "met" => false, "withdrawal" => record}, text),
     "withdrawn"}
  end

  defp build_update(_index, {:withdraw, _no_note}, _worker, _text), do: {:error, :note_required}

  # The amendment update. Both halves are mandatory and each has its OWN
  # refusal, because "pass a note" and "pass the replacement wording" are two
  # different mistakes and a single error would send half the callers to the
  # wrong fix. The blank-text refusal lives here AND in `merge_criteria` — here
  # so it costs the caller one line before any DB work, there so every write
  # path fails closed from one definition.
  #
  # `merge_criteria` snapshots the superseded wording onto the record, because
  # only it can see the stored row.
  defp build_update(index, {:amend, {new_criterion, note}}, worker, text)
       when is_binary(new_criterion) and is_binary(note) do
    cond do
      String.trim(note) == "" ->
        {:error, :note_required}

      String.trim(new_criterion) == "" ->
        {:error, :amended_criterion_required}

      true ->
        record = %{
          "note" => note,
          "ts" => DateTime.utc_now() |> DateTime.to_iso8601(),
          "worker" => worker
        }

        update = %{
          "index" => index,
          "amendment" => record,
          "amended_criterion" => new_criterion
        }

        {:ok, put_guard(update, text), "amended"}
    end
  end

  defp build_update(_index, {:amend, _malformed}, _worker, _text),
    do: {:error, :invalid_criteria}

  # The confirmation update (task-e9c6aa61af536112). The note says what the
  # confirmer checked; `merge_criteria` binds the record to the amendment it
  # confirms, because only it can see the stored row.
  defp build_update(index, {:confirm, note}, worker, text) when is_binary(note) do
    if String.trim(note) == "" do
      {:error, :note_required}
    else
      record = %{
        "note" => note,
        "ts" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "worker" => worker
      }

      {:ok, put_guard(%{"index" => index, "confirmation" => record}, text), "confirmed"}
    end
  end

  defp build_update(_index, _outcome, _worker, _text), do: {:error, :invalid_criteria}

  # THE BACKFILL DOOR (task-66cc8ad999fa5a24). `--ack-gate` rides a `--miss`
  # seed so a maintainer can give a PRE-GATE `gh-<num>` row the acknowledgement
  # criterion it was born without. The flag is only ever MINTED, and only by
  # `Internal.seed_criterion/4` — an in-range index drops it on the floor, which
  # is why it can be passed on any stamp without becoming a way to retro-flag
  # somebody else's criterion. Seeding the obligation never discharges it: the
  # newborn entry is `met: false`, so the close gate refuses the row until the
  # comment URL is stamped.
  defp put_ack_gate(update, true), do: Map.put(update, "ack_gate", true)
  defp put_ack_gate(update, _), do: update

  # Thread the expected criterion text into the merge as the CAS `"criterion"`
  # key — only when it is a real, non-empty string (nil/"" stay permissive).
  defp put_guard(update, text) when is_binary(text) and text != "",
    do: Map.put(update, "criterion", text)

  defp put_guard(update, _text), do: update

  # THE OVERRIDE IS A REASON (pds-bl-merge-gated-override-carries-no-reason).
  # Only a non-blank string releases the merge-gate refusal; `true`, `false`,
  # `nil` and every other shape read as "not asked for". Deliberately NOT
  # tolerant of `true`: the whole point is that the escape stops being free, and
  # a compatibility clause here would keep the free spelling alive forever on the
  # one path that matters. Nothing new is permitted — a caller who passed `true`
  # before now gets the same refusal an unflagged caller gets.
  defp normalize_merge_gated(reason) when is_binary(reason) do
    case String.trim(reason) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_merge_gated(_), do: nil

  defp do_stamp_txn(
         task_id,
         worker_id,
         observed_epoch,
         update,
         result_tag,
         caller_token_id,
         merge_gated,
         observed_rev
       ) do
    result =
      Repo.transaction(fn ->
        # Close-family advisory lock (D6): serialize with close/release/move
        # over the same task row + criteria list.
        _ = Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", [LockKey.task(task_id)])

        # Tenancy was resolved and authorized at the controller (doc_id →
        # task.id), and the holder + epoch-CAS checks below bind the caller to
        # this exact row. Same accepted posture as Close/Release's re-read.
        # global-read: by-PK re-read inside the close-family advisory lock
        case Repo.get(Document, task_id) do
          nil ->
            {:error, :not_found}

          %Document{} = doc ->
            with :ok <- authorize(doc, worker_id, observed_epoch, observed_rev, result_tag),
                 :ok <- check_amendment_confirmed(doc, update, result_tag, worker_id),
                 {:ok, update} <- mark_changed_since_claim(doc, update, result_tag, worker_id),
                 {:ok, override} <-
                   check_merge_gate(doc, update, result_tag, merge_gated, worker_id,
                     caller_token_id: caller_token_id
                   ),
                 {:ok, updated} <- apply_stamp_update(doc, update, override) do
              ev =
                insert_mutation_event!(
                  updated,
                  @event_task_criterion,
                  doc.rev,
                  "api",
                  Map.merge(
                    %{
                      "criterion_stamp" =>
                        %{
                          "index" => update["index"],
                          "result" => result_tag,
                          "worker" => worker_id
                        }
                        |> then(fn p ->
                          if result_tag == "withdrawn",
                            do: Map.put(p, "withdrawn", true),
                            else: p
                        end)
                        |> then(fn p ->
                          # Same shape as the withdrawal marker: a feed consumer
                          # selects text corrections on a BOOLEAN rather than by
                          # string-matching the result tag.
                          if result_tag == "amended",
                            do: Map.put(p, "amended", true),
                            else: p
                        end)
                        |> then(fn p ->
                          if result_tag == "confirmed",
                            do: Map.put(p, "amendment_confirmed", true),
                            else: p
                        end)
                        |> then(fn p ->
                          # EVIDENCE PROVENANCE — a DIGEST, never the prose.
                          #
                          # WHAT IT PROVES, AND THE LIMIT IN THE SAME BREATH:
                          # it proves the evidence at index N CHANGED between
                          # two stamps. It does NOT prove misalignment, and it
                          # CANNOT recover what was written. Read it as "index
                          # N's evidence at T1 differs from index N's at T2" and
                          # nothing more — a reader who takes it as "the feed
                          # carries evidence provenance" will conclude the
                          # ledger can reconstruct a misfiled stamp. It cannot.
                          #
                          # WHY IT EXISTS: this event carried {index, result,
                          # worker} and never the evidence, so a stamp written
                          # misaligned and later re-stamped left NO trace — not
                          # in the row (overwritten) and not here (never
                          # captured). Only `--withdraw` preserved anything.
                          # Measuring the realised harm of the inert
                          # --criterion-text guard hit exactly that wall: the one
                          # row where misalignment is KNOWN to have happened sat
                          # inside the sample and read correctly aligned,
                          # because it was repaired before close.
                          #
                          # BOTH FIELDS, not the digest alone: the byte length is
                          # what separates a TRUNCATION from a REWRITE when
                          # someone is comparing two differing digests weeks
                          # later, and it costs nothing to carry.
                          #
                          # RAW BYTES, BEFORE ANY NORMALISATION. Normalising
                          # first would make two writers differing only in
                          # trailing whitespace produce the SAME digest — a
                          # detector blind to the case where a tool mangled the
                          # text, which is the case most worth catching.
                          case update["evidence"] do
                            ev when is_binary(ev) and ev != "" ->
                              Map.merge(p, %{
                                "evidence_sha256" =>
                                  :sha256 |> :crypto.hash(ev) |> Base.encode16(case: :lower),
                                "evidence_bytes" => byte_size(ev)
                              })

                            _ ->
                              p
                          end
                        end)
                        |> then(fn p ->
                          # The override is LOUD on the event feed too, on a
                          # boolean — a board can select asserted merge gates
                          # without re-reading the document or parsing prose.
                          if override, do: Map.put(p, "merge_gated_override", true), else: p
                        end)
                        |> then(fn p ->
                          # (d) of task-d68754135a6a9f66: a board must be able
                          # to tell an annotation of a SEALED row from live
                          # progress, on a boolean, without joining lifecycle
                          # or string-matching. Read from the STORED row as it
                          # was inside the lock — `doc`, not `updated`.
                          if terminal?(doc), do: Map.put(p, "post_close", true), else: p
                        end)
                    },
                    caller_stamp(caller_token_id)
                  )
                )

              {:ok, updated, [task_broadcast(updated, @event_task_criterion, ev, doc.rev)]}
            end
        end
      end)

    case result do
      {:ok, {:ok, doc, broadcasts}} ->
        :ok = emit_broadcasts(broadcasts)
        {:ok, doc}

      {:ok, {:error, reason}} ->
        {:error, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # THE AUTHORITY SPLIT (D745). A stamp proves work in flight; a withdrawal
  # corrects a proof that review refuted, which happens after the close. The
  # two therefore cannot share one fence — see the moduledoc for why an
  # in_progress-and-holder-only withdrawal could not reach either live instance
  # of the defect.
  #
  # `--met` / `--miss` keep their contract EXACTLY: in_progress, holder-only,
  # epoch-fenced.
  # THE POST-CLOSE ATTEMPT (task-d68754135a6a9f66). A `--miss` on a TERMINAL
  # row is fenced exactly like a withdrawal on one: there is no live lease, so
  # the rev the caller READ is the fence. This clause sits ahead of the shared
  # met/miss clause below, so ONLY the attempt shape reaches it — a `{:met, _}`
  # on the same row falls to that clause and is refused
  # `{:not_in_progress, status}`, which is the whole safety property.
  #
  # The worker id is still recorded (it signs the attempt) but it is NOT
  # checked: a closed row keeps its claim as a RECEIPT, so a holder test would
  # force an annotator to type the departed closer's worker id — impersonating
  # them to record an observation about their row. Liveness, not presence, picks
  # the arm, exactly as D745 decided for the withdrawal.
  defp authorize(
         %Document{content: %{"lifecycle_status" => status}} = doc,
         _worker_id,
         _observed_epoch,
         observed_rev,
         "miss"
       )
       when status in @terminal_statuses do
    check_observed_rev(doc, observed_rev)
  end

  defp authorize(doc, worker_id, observed_epoch, _observed_rev, tag)
       when tag in ["met", "miss"] do
    with :ok <- check_in_progress(doc),
         :ok <- check_holder(doc, worker_id) do
      check_fencing(doc, observed_epoch)
    end
  end

  # A withdrawal on a row that is STILL IN FLIGHT is fenced identically to a
  # stamp — a live lease has a holder, and the holder answers for it.
  defp authorize(
         %Document{content: %{"lifecycle_status" => "in_progress"}} = doc,
         worker_id,
         observed_epoch,
         _observed_rev,
         "withdrawn"
       ) do
    with :ok <- check_holder(doc, worker_id) do
      check_fencing(doc, observed_epoch)
    end
  end

  # A withdrawal on any other row — closed, cancelled, blocked, open, released
  # — has no LIVE lease to fence against, so the rev the caller READ is the
  # fence instead. Close already spells that proof `--set observed_rev=<rev>`;
  # same idea, same CAS.
  #
  # Liveness, not presence, is what is tested. A closed row KEEPS its claim as
  # a receipt (close stamps `closed_at`/`closed_by` onto it rather than
  # deleting it), so a presence test would demand that a reviewer type the
  # long-departed holder's worker id and its final epoch — impersonating the
  # very worker whose proof they are refuting. The holder gate exists to stop
  # exactly that, so it is not repurposed to require it.
  defp authorize(%Document{} = doc, _worker_id, _observed_epoch, observed_rev, "withdrawn") do
    check_observed_rev(doc, observed_rev)
  end

  # THE AMENDMENT inherits the withdrawal's authority split verbatim
  # (task-a1df012e89b1e289), and for the same measured reason: both live
  # specimens of the false-criterion class are SEALED rows, so an
  # in_progress-only amendment could not correct a single instance of the defect
  # it was built for. A row still in flight has a holder who answers for it;
  # every other row answers to the rev the caller READ.
  defp authorize(
         %Document{content: %{"lifecycle_status" => "in_progress"}} = doc,
         worker_id,
         observed_epoch,
         _observed_rev,
         "amended"
       ) do
    with :ok <- check_holder(doc, worker_id) do
      check_fencing(doc, observed_epoch)
    end
  end

  defp authorize(%Document{} = doc, _worker_id, _observed_epoch, observed_rev, "amended") do
    check_observed_rev(doc, observed_rev)
  end

  # A CONFIRMATION comes from a worker who by definition is not the one who
  # amended, so on a live row it is almost never the holder. It answers to the
  # rev the caller READ on every row, live or sealed, and never to the epoch,
  # which it does not bump: the holder's own stamps and close are undisturbed.
  defp authorize(%Document{} = doc, _worker_id, _observed_epoch, observed_rev, "confirmed") do
    check_observed_rev(doc, observed_rev)
  end

  # THE SECOND-EYES GATE (task-e9c6aa61af536112). A met-flip by the worker
  # whose amendment of this criterion is still unconfirmed is refused, read from
  # the STORED entry inside the lock. An index that does not resolve falls
  # through to `merge_criteria`, which owns that taxonomy.
  defp check_amendment_confirmed(%Document{content: content}, update, "met", worker_id) do
    index = Map.get(update, "index")

    entry =
      (content || %{})
      |> Map.get("acceptance_criteria")
      |> Criteria.at(index)

    if AmendmentConfirmation.same_worker?(
         AmendmentConfirmation.awaiting_amender(entry),
         worker_id
       ),
       do: {:error, {:amendment_unconfirmed, [index]}},
       else: :ok
  end

  defp check_amendment_confirmed(_doc, _update, _tag, _worker_id), do: :ok

  # A CONFIRMATION OF WORDS CHANGED AFTER THE CLAIM (task-f029755fe1bf75c2).
  # Close refuses a met criterion reworded after the claim until someone other
  # than the writer of its current words confirms them, whichever door wrote
  # them (`Tasks.CriteriaReview`). The writer is refused here; the update is
  # marked so `merge_criteria` does not answer `:nothing_to_confirm`, and the
  # record is bound to the baseline it confirms against (`read_at`).
  defp mark_changed_since_claim(%Document{content: content}, update, "confirmed", worker_id) do
    content = content || %{}
    claim = Map.get(content, "claim") || %{}
    record = Map.get(update, "confirmation") || %{}

    confirmer = %{
      "worker" => worker_id,
      "token" => Map.get(record, "authenticated_token_id"),
      "user" => Map.get(record, "authenticated_user_id")
    }

    update =
      if claim == %{},
        do: update,
        else: put_in(update, ["confirmation", "read_at"], CriteriaReview.read_time(claim))

    case CriteriaReview.confirmable(
           Map.get(content, "acceptance_criteria"),
           Map.get(update, "index"),
           claim,
           confirmer
         ) do
      :self -> {:error, :self_confirmation}
      :ok -> {:ok, Map.put(update, "changed_since_claim", true)}
      :unchanged -> {:ok, update}
    end
  end

  defp mark_changed_since_claim(_doc, update, _tag, _worker_id), do: {:ok, update}

  # Who amends or confirms, as the server knows them: the caller's token and
  # its owner. A writer is compared on these as well as on the worker name.
  defp put_confirmer(update, opts) do
    case Enum.find(["confirmation", "amendment"], &is_map(Map.get(update, &1))) do
      nil -> update
      key -> Map.put(update, key, put_caller(Map.fetch!(update, key), opts))
    end
  end

  defp put_caller(record, opts) do
    Enum.reduce(
      [
        {"authenticated_token_id", Keyword.get(opts, :caller_token_id)},
        {"authenticated_user_id", Keyword.get(opts, :caller_user_id)}
      ],
      record,
      fn
        {key, value}, acc when is_binary(value) and value != "" -> Map.put(acc, key, value)
        _none, acc -> acc
      end
    )
  end

  # THE READ-BEFORE-WRITE FENCE, shared by the sealed-row withdrawal (D745) and
  # the post-close attempt (task-d68754135a6a9f66): you cannot annotate a row
  # you did not read. Same CAS close already spells `--set observed_rev=...`.
  defp check_observed_rev(%Document{} = doc, observed_rev) do
    cond do
      not (is_binary(observed_rev) and observed_rev != "") -> {:error, :observed_rev_required}
      observed_rev != doc.rev -> {:error, :stale_claim}
      true -> :ok
    end
  end

  # Only an in-flight task has a live claim to stamp under. Mirrors
  # Release.check_in_progress — a done/cancelled task's ledger is sealed by
  # close; RAISING a lock there would rewrite history behind the seal. Two
  # append-only verbs are exempt on a terminal row (see authorize/5), and
  # `{:met, _}` is deliberately not one of them:
  #
  #   * a WITHDRAWAL never raises a lock, never touches the seal or the
  #     close_reason, and only appends a signed correction;
  #   * a post-close `--miss` ATTEMPT pins `met` to its stored value and writes
  #     neither `evidence` nor any criterion text.
  #
  # Both then answer to the observed_rev CAS instead of holder + epoch.
  defp check_in_progress(%Document{content: content}) do
    case Map.get(content || %{}, "lifecycle_status") do
      "in_progress" -> :ok
      other -> {:error, {:not_in_progress, other}}
    end
  end

  defp terminal?(%Document{content: content}),
    do: Map.get(content || %{}, "lifecycle_status") in @terminal_statuses

  # EXACTLY Close.check_fencing (D7): epoch must match a present claim; a
  # missing claim would pass here but is unreachable — check_holder already
  # rejected it (`nil` ≠ worker_id).
  defp check_fencing(%Document{content: content}, observed_epoch) do
    case content do
      %{"claim" => %{"epoch" => row_epoch}} when row_epoch == observed_epoch -> :ok
      %{"claim" => %{"epoch" => _}} -> {:error, :fenced_off}
      _ -> :ok
    end
  end

  # THE MERGE-GATE REFUSAL (cch-w49). Refuse a builder's met-flip on a row the
  # LEAD closes on merge, unless the caller passed the explicit `--merge-gated`
  # override. Read the STORED criterion at the index — never the caller's
  # `--criterion-text` — so the verdict comes from what the ledger holds rather
  # than from what the caller chose to type; the criterion-text CAS in
  # `merge_criteria` already refuses a text that disagrees with the row, but
  # this guard must not DEPEND on that ordering to be sound.
  #
  # A miss flips no lock and is never refused. An index that does not resolve
  # to a stored map falls through to `merge_criteria`, which owns the
  # out-of-range / mismatch taxonomy — this guard never invents those errors.
  # THE RECEIPT (cch-w56-bl). The override used to be neither loud nor recorded:
  # an overridden criterion and a hand-proven one were byte-identical in the
  # store — same key set, same `met`, and the only differing field
  # (`merge_gate`) describes the criterion's TYPE, not that an override was
  # used. The refusal above is deliberately WIDE because a false refusal is loud
  # and recoverable while a false permit is silent; an override that is itself
  # silent makes that reasoning self-defeating. So this returns `{:ok, record}`
  # rather than a bare `:ok`, and the record rides the SAME rev-CAS write as the
  # flip it explains — an override and its confession land together or not at
  # all, exactly as `Close.merge_override_record/2` already does for a close.
  #
  # ONLY AN OVERRIDE THAT LIFTED SOMETHING MINTS. The record keys on the STORED
  # criterion being a gate, not on the caller having typed the flag: a flag that
  # released no refusal asserted nothing, and minting there would smear override
  # records across honest rows until the receipt stopped discriminating. An
  # ordinary stamp therefore stays byte-identical, mirroring
  # `Close.merge_autostamp_record/3`'s nil clause — an honest act leaves no
  # receipt to explain away.
  #
  # THIS IS NOT AUTHORIZATION, and the record says so twice on purpose (the
  # `Close.close_autostamp_record/6` precedent): `asserted_worker` is the
  # client-supplied worker id, which a caller can claim to be anyone, and
  # `authenticated_token_id` is the api_token the server actually
  # authenticated. A record naming only the first would carry the overrider's
  # chosen name and nothing else.
  defp check_merge_gate(_doc, _update, "miss", _merge_gated, _worker_id, _opts), do: {:ok, nil}

  # A withdrawal LOWERS a lock, so it cannot fabricate a done before the PR
  # exists — the exact harm the merge gate exists to prevent. A reviewer who
  # refutes a merge gate's proof must be able to say so without a lead-only
  # override, so this is never refused — and there is nothing to confess.
  defp check_merge_gate(_doc, _update, "withdrawn", _merge_gated, _worker_id, _opts),
    do: {:ok, nil}

  # An amendment moves NO lock — `met` is pinned to its stored value — so it
  # cannot fabricate a done before the PR exists either. A gate whose WORDING is
  # wrong must be correctable by the reviewer who found it wrong, without a
  # lead-only override, and there is nothing to confess.
  defp check_merge_gate(_doc, _update, "amended", _merge_gated, _worker_id, _opts),
    do: {:ok, nil}

  # A confirmation moves no lock either.
  defp check_merge_gate(_doc, _update, "confirmed", _merge_gated, _worker_id, _opts),
    do: {:ok, nil}

  defp check_merge_gate(%Document{content: content}, update, _tag, merge_gated, worker_id, opts) do
    entry =
      (content || %{})
      |> Map.get("acceptance_criteria")
      |> Criteria.at(Map.get(update, "index"))

    # The LEFT side of this pair is the REFUSAL SET and it is untouched by the
    # reason requirement: `Criteria.merge_gated?/1` decides which criteria are
    # gates, exactly as before. Only the RIGHT side changed — the escape now
    # requires a reason, so this can refuse MORE and never less.
    case {Criteria.merge_gated?(entry), is_binary(merge_gated)} do
      {true, false} -> {:error, :merge_gated_criterion}
      {true, true} -> {:ok, override_record(update, entry, worker_id, merge_gated, opts)}
      {false, _} -> {:ok, nil}
    end
  end

  # `close_autostamp_record/6`'s shape, one door over: what was asserted, by
  # whom, when, about which criterion, and that NOTHING was verified. The
  # criterion text and the asserted evidence are snapshotted here because a
  # later stamp can overwrite both on the criterion itself, and then the
  # override's own claim would be unreadable.
  # `reason` is the override's whole point: without it the record said WHO
  # asserted and WHEN, and never WHY — so a reflex override and a deliberate one
  # produced identical receipts. The field name and its place beside the actor
  # and the ts are `close_override.*`'s (Close.maybe_put_override/5), not a new
  # shape.
  defp override_record(update, entry, worker_id, reason, opts) do
    %{
      "verified" => false,
      "source" => "stamp_merge_gated_override",
      "reason" => reason,
      "indices" => [Map.get(update, "index")],
      "criterion" => Map.get(entry || %{}, "criterion"),
      "asserted_evidence" => Map.get(update, "evidence"),
      "asserted_worker" => worker_id,
      "authenticated_token_id" => Keyword.get(opts, :caller_token_id),
      "ts" => DateTime.utc_now() |> DateTime.to_iso8601()
    }
  end

  # In-lock re-read is `doc`; the final write is rev-CAS'd against that read
  # (defense in depth under the advisory lock, same as apply_close_update).
  defp apply_stamp_update(%Document{} = doc, update, override) do
    with {:ok, new_content} <- merge_criteria(doc.content, [update]) do
      new_content = append_override_record(new_content, override)
      new_rev = generate_rev()

      case fenced_content_write(doc, doc.rev, new_content, new_rev) do
        {:ok, updated} -> {:ok, updated}
        :stale -> {:error, :stale_claim}
      end
    end
  end

  # APPEND, never overwrite. `Close.merge_autostamp_record/3` replaces per
  # sub-key because its two sub-keys are two different claims about ONE
  # criterion set; here each override is a separate act on a separate criterion,
  # so replacing would erase the very record the previous override left. A
  # non-list value found under the key is treated as absent rather than crashed
  # on, the same tolerance `Criteria` applies to stored garbage.
  defp append_override_record(content, nil), do: content

  defp append_override_record(content, record) when is_map(record) do
    parent =
      case Map.get(content, @autostamp_key) do
        m when is_map(m) -> m
        _ -> %{}
      end

    existing =
      case Map.get(parent, @stamp_override_key) do
        l when is_list(l) -> l
        _ -> []
      end

    Map.put(content, @autostamp_key, Map.put(parent, @stamp_override_key, existing ++ [record]))
  end
end
