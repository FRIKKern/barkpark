defmodule Barkpark.Tasks.Internal do
  @moduledoc false
  # Shared low-level primitives for the task CAS write paths. Extracted from
  # `Barkpark.Tasks` so the facade and the per-operation modules
  # (`Tasks.Mutations`, …) reuse one definition instead of each carrying its own
  # rev/event/broadcast helpers. Pure substrate — no public task API lives here.

  import Ecto.Query, only: [from: 2]

  alias Barkpark.Content
  alias Barkpark.Content.{CallerContext, Document, LiveWriteGate, MutationEvent}
  alias Barkpark.Repo
  alias Barkpark.Tasks.AmendmentConfirmation
  alias Barkpark.Tasks.BriefMirror
  alias Barkpark.Tasks.CriteriaReview
  alias Barkpark.ManagedRuntime.WriteAdmission.Door

  # New rev token, same shape as `Content.generate_rev/0`. Kept here so the task
  # modules do not depend on a private function in another module.
  def generate_rev do
    :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
  end

  def current_epoch(%Document{content: %{"claim" => %{"epoch" => e}}}) when is_integer(e), do: e
  def current_epoch(_), do: 0

  # ─── THE HELD PREDICATE (task-4787fdd569f3aff4) ───────────────────────────
  #
  # "Is this row HELD right now?" has exactly ONE authoritative answer, and it
  # is `content.claim.worker` being a NON-BLANK binary. Every server-side door
  # already fences on that field and nothing else:
  #
  #   * `Tasks.ClaimFence.verify_task/2` (claim_fence.ex:58) refuses
  #     `:task_not_claimed` on `not is_binary(Map.get(claim, "worker"))`;
  #   * `Tasks.Internal.check_holder/2` (below) compares `claim.worker`;
  #   * `Tasks.Release.check_releasable/1` calls a row STRANDED on
  #     `claim.worker` alone;
  #   * `Tasks.QueueGate.live_claim_worker/1` starts from a non-blank
  #     `claim.worker`.
  #
  # THREE PRESENCE TESTS ARE FALSE TESTS OF HELDNESS, because `Tasks.Release`
  # deliberately PRESERVES the claim object as an audit trail
  # (`Release.apply_release_update/1`) — it nulls `worker` and nothing else:
  #
  #   claim != nil        -> TRUE on a released row  (the map survives)
  #   claim.epoch != nil  -> TRUE on a released row  (BUMPED, not cleared)
  #   has_key?(claim, "worker") -> TRUE on a released row (the key stays, nil)
  #
  # Measured on the live store: 48 of 400 open rows answer "claimed" to any of
  # those, hiding genuinely available work from reconciliation sweeps.
  #
  # THE RETAINED EPOCH IS LOAD-BEARING, NOT RESIDUE. `Tasks.Claim` computes the
  # next lease as `current_epoch(doc) + 1` (claim.ex, `current_epoch/1` call sites), reading it straight
  # off the released row, so the epoch is what keeps the fence MONOTONIC across
  # release-then-reclaim; and `Tasks.Close.check_fencing/2` (close.ex, its `{:error, :fenced_off}` arm)
  # refuses `:fenced_off` whenever a claim map carries an epoch that does not
  # match the caller's. Clearing it would let a stale holder's old-epoch close
  # land on the next worker's lease. DO NOT "CLEAN IT UP".
  #
  # So: read `held?/1` when you mean "held". Read `current_epoch/1` when you
  # mean "the number the next CAS must carry". They are different questions and
  # a released row is exactly the row on which they disagree.
  # NOT stamped `@canonical capability:task-held-predicate` yet: the marker's
  # binding pin lives at scripts/canonical-marker-bindings.pin, outside this
  # change's fence. Stamp both together (task-4787fdd569f3aff4 follow-up).
  @spec held?(map() | nil) :: boolean()
  def held?(content), do: not is_nil(holder(content))

  @doc false
  @spec holder(map() | nil) :: String.t() | nil
  def holder(content) do
    case claim_map(content) do
      nil ->
        nil

      claim ->
        case Map.get(claim, "worker") do
          worker when is_binary(worker) -> if String.trim(worker) == "", do: nil, else: worker
          _ -> nil
        end
    end
  end

  # Task verbs run synchronously in the request process. Keep the caller for the
  # whole action, including queue selection and each cited task in a discharge.
  # Some verbs pass only an audit token id, which cannot describe a user's seat.
  @caller_key {__MODULE__, :live_write_caller}

  def with_live_write_caller(%CallerContext{} = caller, fun) when is_function(fun, 0) do
    previous = Process.put(@caller_key, caller)

    try do
      fun.()
    catch
      {__MODULE__, :publish_not_permitted} -> {:error, :publish_not_permitted}
    after
      if previous, do: Process.put(@caller_key, previous), else: Process.delete(@caller_key)
    end
  end

  # Unwind the transaction before returning the refusal. In particular, an
  # edge insert or delete can precede the dependent task's revision change.
  # Fleet beats also use this writer. A published listener is a live row.
  def check_live_write!(%Document{} = doc) do
    opts = [caller_context: Process.get(@caller_key), workspace_id: doc.workspace_id]

    case LiveWriteGate.check(doc.doc_id, opts) do
      :ok -> :ok
      {:error, :publish_not_permitted} -> throw({__MODULE__, :publish_not_permitted})
    end
  end

  # ─── The fenced content write (PDS-D451: the receipt is the STORED row) ───
  #
  # Every task CAS write path used to do the same two things: run a rev-fenced
  # `Repo.update_all(set: [content:, rev:, updated_at:])`, which returns a ROW
  # COUNT and never a row, and then RECONSTRUCT the receipt as
  # `%{doc | content: new_content, rev: new_rev}`. That reconstruction is a
  # statement of INTENT, not of storage: `updated_at` is deliberately written to
  # the DB and deliberately absent from the struct, so every claim/stamp/close
  # receipt carried the PREVIOUS write's timestamp — measured, byte-exact, on
  # every verb. Worse as a CLASS: `documents` carries `slug_text`/`author_text`/
  # `category_text` as `GENERATED ALWAYS AS (…) STORED` (`Content.Document`,
  # `read_after_writes: true`), which a struct-merge cannot recompute at all.
  #
  # IMPLEMENTATION CHOSEN: `select: d` on the update query, so it compiles to
  # `UPDATE … RETURNING` and the row Postgres actually holds — generated columns
  # included — comes back in ONE statement. This is the idiom the document spine
  # already uses (`content/writer.ex` fenced update, `auth.ex consume_login_ticket`).
  # The alternative, `Repo.get!(Document, doc.id)` in the `{1, _}` branch, is
  # equally correct under the per-task `pg_advisory_xact_lock` every caller holds,
  # but costs a second round trip and reads a row the same txn just wrote.
  # NEVER Ecto's `:returning` option — `update_all` SILENTLY IGNORES it and
  # yields `{count, nil}` (documented in-repo at `auth.ex` consume_login_ticket).
  #
  # Returns `{:ok, stored_doc}` on a won fence and `:stale` on a lost one. The
  # atom is deliberately NOT an `{:error, …}` tuple: callers map it to their own
  # existing error (`:stale_claim` for the lifecycle/claim arms, `:stale_rev` for
  # the merge reconcile), so no caller's return shape moves.
  # The one write door for every task verb (Barkdown C083, D-managed-writers): a held managed
  # instance refuses here by raising, since the eighteen callers match {:ok, _} | :stale.
  def fenced_content_write(%Document{} = doc, observed_rev, new_content, new_rev) do
    check_live_write!(doc)

    Door.admit!(fn ->
      admitted_fenced_content_write(doc, observed_rev, new_content, new_rev)
    end)
  end

  @doc "Run a Desk task action with field locks and announce its writes after commit."
  def with_desk_field_locks(fun) when is_function(fun, 0) do
    Process.put({__MODULE__, :desk_task_broadcasts}, [])

    try do
      transaction =
        Repo.transaction(fn ->
          case fun.() do
            {:error, {:read_only_fields, _} = reason} -> Repo.rollback(reason)
            result -> result
          end
        end)

      case transaction do
        {:ok, result} ->
          {__MODULE__, :desk_task_broadcasts}
          |> Process.get()
          |> Enum.reverse()
          |> Enum.each(&emit_committed_broadcasts/1)

          result

        {:error, reason} ->
          {:error, reason}
      end
    after
      Process.delete({__MODULE__, :desk_task_broadcasts})
    end
  end

  defp check_desk_fields!(doc, new_content) do
    if Process.get({__MODULE__, :desk_task_broadcasts}) do
      opts = [
        desk_field_locks: true,
        workspace_id: doc.workspace_id || :shared_only,
        project_id: doc.project_id
      ]

      attrs = %{"content" => new_content}

      case Barkpark.Content.ReadOnlyFields.check_desk(doc.type, doc, attrs, doc.dataset, opts) do
        :ok -> :ok
        {:error, reason} -> Repo.rollback(reason)
      end
    end
  end

  defp admitted_fenced_content_write(%Document{} = doc, observed_rev, new_content, new_rev) do
    new_content = resync_brief_on_mirrored_change(doc, new_content)
    check_desk_fields!(doc, new_content)
    # Postgres stores no NUL: a 422 naming the path, not a 500.
    :ok = Barkpark.Content.NulByte.refuse!(:content, new_content)

    query =
      from(d in Document,
        where: d.id == ^doc.id and d.rev == ^observed_rev,
        select: d
      )
      |> Document.stamp_update(doc, new_rev, new_content)

    case Repo.update_all(query,
           set: [content: new_content, rev: new_rev, updated_at: DateTime.utc_now()]
         ) do
      {1, [stored]} -> {:ok, stored}
      {0, _} -> :stale
    end
  end

  # ─── The brief mirror on the TASK door (task-59ced18605d8ef81) ────────────
  #
  # WHICH DOORS PR #16279 CLOSED, AND WHICH IT DID NOT. That PR ended brief
  # drift by calling `BriefMirror.maybe_resync_task_brief/2` from the attrs
  # pipeline of `Content.Writer` — `create_document/4` and
  # `upsert_document/4`. Those are the DOCUMENT doors: `bp doc
  # patch`, the MCP bridge, Studio, raw HTTP. They are covered and stay covered
  # (`Tasks.BriefMirrorWiringTest` pins both).
  #
  # It did NOT close this one, and this one is the whole `bp task` verb family.
  # `fenced_content_write/4` is a bare rev-fenced `Repo.update_all` that never
  # passes through `Content.Writer`, so nothing in that pipeline — the brief
  # mirror included — runs on it. Eighteen modules across `api/lib` call it:
  # claim, close, compactor, discharge, fence, fleet, landed, move, mutations,
  # pulse, release, renew, stage, stamp, ttl_sweeper, this module, plus the two
  # GitHub plugin callers (`plugins/github/adopt.ex`, `link.ex`). Half a fix
  # read as a whole one, which is why it is written down here rather than left
  # for the next reader to re-derive.
  #
  # WHAT THIS IS AND IS NOT. It is not a repair for a live drift: a structural
  # sweep of all 18 callers (write shapes only — `Map.put(` / `put_in(` /
  # `Map.merge(`) enumerates 53 distinct literal keys they write and
  # `"description"` is not among them, while the three `"criterion"` writes are
  # two integer indices (discharge, pulse) and one CAS guard that
  # `apply_criteria_update/2` refuses unless it EQUALS the stored text. So no
  # verb shipping today drifts a brief here and no verb's behaviour changes.
  # The defect is that the door is STRUCTURALLY INCAPABLE of re-deriving, and
  # nothing tested that. The day a verb starts writing a mirrored block, the
  # drift returns silently. This closes the capability gap; the detector for it
  # is `test/barkpark/tasks/internal_brief_mirror_cas_test.exs`.
  #
  # MECHANISM, AND WHY NOT THE OBVIOUS ONE. The invariant is: A TASK CAS WRITE
  # NEVER STORES A MIRRORED FIELD ITS OWN BRIEF CONTRADICTS. Three ways to hold
  # it were on the table.
  #
  #   * Call the mirror UNCONDITIONALLY, as `Content.Writer` does. Rejected on
  #     two counts. Cost: claim/pulse/stamp/renew are the hot path and would
  #     each walk and rebuild the brief's blocks on every write, for a result
  #     identical to the input in every case that ships today. Worse, it makes
  #     every claim and pulse an UNRECORDED CONTENT EDIT — it would silently
  #     repair the historically-drifted rows `gr-bl-brief-drift-backfill-714`
  #     is measuring, moving that sweep's population under it. A CAS write must
  #     change what its verb named and nothing else.
  #   * REFUSE a write that carries a changed mirrored block. Rejected: it
  #     converts a latent gap into a runtime wall in front of a verb nobody has
  #     written yet, and `Content.Writer` already treats such an edit as
  #     supported (its own moduledoc records a client-side refusal being built
  #     first and rejected on evidence).
  #   * RE-DERIVE ONLY WHEN A MIRRORED INPUT ACTUALLY MOVED. Chosen. The cost on
  #     the hot path is one `==` on the description term plus, only when the
  #     criteria list is not the same term, one pass extracting the criterion
  #     texts on each side — and the verbs that rebuild the list (stamp, close,
  #     landed, discharge) carry the criterion binaries through unchanged, so
  #     that comparison is pointer-equal per element and single-digit in length.
  #     No verb shipping today reaches the mirror at all.
  #
  # The detector is deliberately keyed on the STORED row, and it carries arms in
  # BOTH directions: a description / criterion-text / criteria-membership change
  # must reach the brief, and a claim-shaped write must leave an in-sync brief
  # byte-identical AND leave a stale one stale.
  defp resync_brief_on_mirrored_change(%Document{type: "task"} = doc, new_content)
       when is_map(new_content) do
    if mirrored_inputs_moved?(doc.content, new_content) do
      case BriefMirror.maybe_resync_task_brief(
             %{"content" => new_content, "title" => doc.title},
             "task"
           ) do
        %{"content" => resynced} -> resynced
        _ -> new_content
      end
    else
      new_content
    end
  end

  defp resync_brief_on_mirrored_change(_doc, new_content), do: new_content

  # The two blocks `BriefMirror` derives, and only those: `purpose-copy` from
  # `content["description"]` and `criteria-list` from the criterion TEXTS of
  # `content["acceptance_criteria"]`. Everything else a verb writes — met,
  # evidence, attempts, withdrawals, discharge_marks, claim, lifecycle — is
  # invisible to the mirror and must not trigger a re-derive.
  #
  # Deliberately MORE sensitive than the mirror's own rule (no trimming, blanks
  # kept), so the only possible error is a needless re-derive, which is a no-op.
  # A `nil`/absent stored content cannot be compared, so it counts as moved.
  defp mirrored_inputs_moved?(old, new) when is_map(old) do
    Map.get(old, "description") != Map.get(new, "description") or
      criterion_texts_moved?(
        Map.get(old, "acceptance_criteria"),
        Map.get(new, "acceptance_criteria")
      )
  end

  defp mirrored_inputs_moved?(_old, _new), do: true

  defp criterion_texts_moved?(same, same), do: false

  defp criterion_texts_moved?(old, new),
    do: stored_criterion_texts(old) != stored_criterion_texts(new)

  defp stored_criterion_texts(list) when is_list(list) do
    Enum.map(list, fn
      entry when is_map(entry) -> Map.get(entry, "criterion")
      _ -> nil
    end)
  end

  defp stored_criterion_texts(_), do: []

  # Holder check shared by the holder-gated write paths (release, stamp, pulse):
  # the caller must BE the lease holder — `claim.worker` must equal `worker_id`
  # — or the write is `{:error, :not_holder}`. A task with no claim at all also
  # fails (nil ≠ worker_id): there is no lease to act on. Extracted from
  # `Tasks.Release` (D7, expressive-agent-loops) so every new holder-only verb
  # reuses one definition instead of growing its own subtly-different copy.
  #
  # THE HOLDER KEY IS `claim.worker`, AND `claim.worker_id` DOES NOT EXIST
  # (task-371c506d42be02cd). `worker_id` is the REQUEST parameter name — the
  # JSON body key of claim/pulse/release/stamp/close, and the argument name
  # below — never a key of the STORED claim map. The authority is the writer:
  # `Tasks.Claim` builds `new_claim` with `"worker" => worker_id`, so the value
  # goes in under `worker_id` and comes back out under `worker`.
  #
  # This matters because a reader that probes the readback for `worker_id` gets
  # nil on EVERY row (measured 2026-09-14: 199 claim objects across 1133 live
  # rows, 199 carry `worker`, 0 carry `worker_id`), and a field that is nil
  # everywhere discriminates nothing — a lapse check keyed on it takes the
  # "unheld" branch unconditionally and re-claims under the live holder, whose
  # close is a CAS on (worker, epoch). The discriminator for "is this row held"
  # is the PRESENCE OF THE CLAIM MAP (nil when unclaimed), not a key inside it.
  #
  # `claim_holder_key_test.exs` reds if this gate and the stored readback ever
  # name different keys.
  def check_holder(%Document{content: content}, worker_id) do
    case get_in(content, ["claim", "worker"]) do
      ^worker_id -> :ok
      _ -> {:error, :not_holder}
    end
  end

  # ─── Close-honesty predicates (PDS-D288 / D289 / D290) ────────────────────
  #
  # THESE ARE HONESTY GATES, NOT AUTHORIZATION. `worker_id` is a client-supplied
  # body param (`tasks_controller.ex` close/2 reads it straight out of the JSON
  # body), never derived from the api_token — anyone who can call close can name
  # any worker. What these predicates buy is that the LEDGER stops recording a
  # close as if the closer held the lease and the criteria were proven when
  # neither was true: an ACCIDENT is refused, and a DELIBERATE foreign close has
  # to say so out loud and is auditable afterwards. Do not sell them as access
  # control.

  # Close-holder predicate (PDS-D288). Deliberately NOT `check_holder/2` above:
  # that one fails on a nil claim, which would refuse every never-claimed
  # root/container close AND every self-resume close. Three allow-arms:
  #
  #   * `:unclaimed`   — no claim map at all. Nothing was ever leased, so there
  #     is no holder to contradict (this is what `Close.check_fencing/2`'s bare
  #     `_ -> :ok` has always permitted, preserved verbatim).
  #   * `:holder`      — `claim.worker == worker_id`. The ordinary close.
  #   * `:self_resume` — the lease was given up (`claim.worker` nil) and THIS
  #     worker is the one who gave it up. BOTH keys are checked on purpose: a
  #     TTL reap writes `previous_worker` (`ttl_sweeper.ex`) while a voluntary
  #     release writes `released_by` (`release.ex`), so keying on one silently
  #     refuses the other path.
  #
  # Anything else is `{:error, {:not_holder, held_by}}` — the caller may retry
  # with an explicit, recorded override (see `Tasks.Close`), never silently.
  def close_holder(%Document{content: content}, worker_id) when is_binary(worker_id) do
    case claim_map(content) do
      nil ->
        {:ok, :unclaimed}

      claim ->
        cond do
          Map.get(claim, "worker") == worker_id ->
            {:ok, :holder}

          is_nil(Map.get(claim, "worker")) and
              worker_id in [Map.get(claim, "previous_worker"), Map.get(claim, "released_by")] ->
            {:ok, :self_resume}

          true ->
            {:error, {:not_holder, held_by(claim)}}
        end
    end
  end

  # Who the ledger believes holds (or last held) the lease — the `held_by` the
  # override record has to name. nil when the claim map names nobody at all.
  def held_by(claim) when is_map(claim) do
    Map.get(claim, "worker") || Map.get(claim, "previous_worker") ||
      Map.get(claim, "released_by")
  end

  def held_by(_), do: nil

  defp claim_map(content) do
    case Map.get(content || %{}, "claim") do
      claim when is_map(claim) -> claim
      _ -> nil
    end
  end

  # Every acceptance criterion that is NOT proven, as
  # `[%{"index" => i, "criterion" => text_or_nil}]` in list order. Counting
  # matches `Tasks.Criteria.progress/1` exactly: `met` must be EXACTLY `true`,
  # and garbage (a non-map entry, a missing key, `"yes"`, `1`) counts as UNMET
  # rather than crashing — an unreadable criterion is not a proven one. Absent
  # or non-list criteria yield `[]` (nothing to prove, never "0/0").
  def unmet_criteria(content) do
    case Map.get(content || %{}, "acceptance_criteria") do
      list when is_list(list) ->
        list
        |> Enum.with_index()
        |> Enum.reject(fn {entry, _i} -> met?(entry) end)
        |> Enum.map(fn {entry, i} -> %{"index" => i, "criterion" => criterion_text(entry)} end)

      _ ->
        []
    end
  end

  defp met?(entry) when is_map(entry),
    do: Map.get(entry, "met") == true or Map.get(entry, :met) == true

  defp met?(_entry), do: false

  defp criterion_text(entry) when is_map(entry) do
    case Map.get(entry, "criterion") || Map.get(entry, :criterion) do
      text when is_binary(text) -> text
      _ -> nil
    end
  end

  defp criterion_text(_entry), do: nil

  # Sentinel worker ids (PDS-D290). 21 recorded closes carry the literal string
  # `"None"` as `closed_by` — a stringified null from some caller's templating,
  # accepted because `Params.fetch_string/2` only asks for a non-empty binary.
  # A close attributed to "None" reads as a real close to every downstream gate,
  # so refuse the shapes that can only be a missing value, at the engine.
  @sentinel_worker_ids ~w(none null nil -)

  def check_worker_id(worker_id) when is_binary(worker_id) do
    trimmed = String.trim(worker_id)

    if trimmed == "" or String.downcase(trimmed) in @sentinel_worker_ids do
      {:error, {:sentinel_worker_id, worker_id}}
    else
      :ok
    end
  end

  # ─── Acceptance-criteria merge (shared by Close and Stamp) ────────────────
  #
  # Applies updates onto content["acceptance_criteria"]. An update names its row
  # in one of TWO dialects, and a caller speaks exactly one of them per command
  # (the mixed-array refusal lives one layer up, in `Params.parse_criteria/1`,
  # where it costs no document read):
  #
  #   * INDEXED — `%{"index" => i, …}`, 0-based, with `"criterion"` as the
  #     stored-text CAS. REQUIRED on any met-flip (D56, below).
  #   * TEXT-KEYED — `%{"criterion" => "<the exact stored wording>", …}` with no
  #     index: the AUTHORING rubric shape, resolved to an index here by exact
  #     match (see `apply_criteria_update/2`'s text-keyed clause). It carries its
  #     own guard by construction, so it can never flip a neighbour.
  #
  # Orthogonally, two update KINDS, discriminated by the presence of an
  # `"attempt"` key:
  #
  #   * met/evidence (close + `stamp --met`): `met` defaults to true —
  #     CLOSE-TIME semantics, you are proving the expectation. Callers that
  #     must never flip a lock implicitly (stamp) always pass `met`
  #     EXPLICITLY; the default exists for the close body's back-compat.
  #     An omitted `evidence` key preserves the stored value; an explicitly
  #     present string is written verbatim, including `""` to clear it.
  #   * miss (`stamp --miss`): `"attempt" => %{"note","ts","worker"}` appends
  #     to the entry's `attempts` list, bounded to the @attempts_bound most
  #     recent, and PINS `met` to its current stored value — explicitly
  #     written, never inherited from the met→true default above, which would
  #     flip a lock on an honest miss (the proven footgun D8 names).
  #   * withdrawal (`stamp --withdraw`, D745): `"withdrawal" => %{"note","ts",
  #     "worker"}` LOWERS `met` to false and APPENDS the record to the entry's
  #     `withdrawals` list, snapshotting the evidence it supersedes. See the
  #     WITHDRAWAL block below.
  #   * confirmation (`stamp --confirm-amendment`, task-e9c6aa61af536112):
  #     `"confirmation" => %{"note","ts","worker"}` APPENDS to the entry's
  #     `confirmations` list, bound to the amendment it confirms, and PINS
  #     `met`. See `Tasks.AmendmentConfirmation`.
  #
  # The stored `criterion` text is touched by exactly ONE update kind — the
  # AMENDMENT (`"amendment"` + `"amended_criterion"`, task-a1df012e89b1e289) —
  # and that one preserves what it replaces. Every other update leaves the
  # wording alone. The `"criterion"` guard is a
  # CAS at criteria grain: it must equal the stored text at that index or the
  # whole write aborts with :criteria_mismatch (the caller's view of the list is
  # stale — rows reordered/edited since read, or the index is off by one).
  # Conflicts (index out of range, guard mismatch) abort the CALLER's whole
  # transaction — deliberate race handling, not silent partial state.
  #
  # FAIL CLOSED ON A MET-FLIP (D56, wave 5). The guard used to be OPTIONAL, so
  # in the wild it never fired: an index-only `met: true` update landed silently
  # on whatever row the (frequently 1-based-by-habit) index happened to hit, and
  # five of eight Wave-4 builders shifted their evidence onto a NEIGHBOUR — one
  # of them fabricating a met=true on a merge-gated criterion it could not
  # possibly have proven. A guard that reads as protection and is not is worse
  # than no guard. So: ANY update whose effective `met` is `true` MUST carry a
  # non-empty `"criterion"` text, or it is `{:error, :criterion_text_required}`.
  # The two permissive paths that flip NOTHING are untouched:
  #
  #   * `--miss` (an `"attempt"` key) — records an honest attempt, pins `met` to
  #     its stored value. Nothing to fabricate, no text needed.
  #   * an explicit `met: false` — un-flipping / an honest unmet close.
  #
  # Blast radius is accepted and named: every caller that flips a lock by index
  # alone now gets a 409 telling it exactly what to pass (see the controller's
  # `criteria_hint/2`). Close's own merge-gate autostamp threads the stored text
  # in (close.ex `autostamp_merge_gate/6`) rather than riding the old hole.
  #
  # THE WITHDRAWAL (D745, wave 62). A met flag that review later refutes had no
  # verb: the write surface offers `--met` and `--miss` only, so a reviewer who
  # found a stamped proof false could not lower the lock and wrote the
  # correction into the criterion's own `evidence` prose instead
  # ("[WITHDRAWN BY WAVE REVIEW … the ledger refuses a met:true -> met:false
  # patch, so read this evidence, not the flag]"). Twelve criteria across two
  # rows now carry exactly that, and every board reads them MET. The fix is not
  # "permit a silent un-flip" — an un-flip that leaves no trace is the same
  # unaccountable rewrite the append-only instinct exists to refuse. It is to
  # make the withdrawal FIRST-CLASS:
  #
  #   * `met` goes to FALSE, so criteria_progress drops and every board that
  #     counts locks tells the truth without reading prose.
  #   * `evidence` is NOT touched. The original stamp stays exactly where it was
  #     written and stays readable — the append-only guarantee is kept by
  #     ADDING, never by clearing.
  #   * a record lands on the entry's `withdrawals` list naming WHO withdrew it,
  #     WHY, WHEN, and the evidence it supersedes (snapshotted at withdrawal
  #     time, so a later re-stamp cannot quietly rewrite what was withdrawn).
  #   * the list is UNBOUNDED, deliberately, unlike `attempts`. A bound is a
  #     silent drop, and a silent drop of a correction is the defect this verb
  #     exists to end. Withdrawals are rare; attempts are chatter.
  #
  # A withdrawal carries the SAME `"criterion"` text CAS as a met-flip. Lowering
  # the wrong neighbour is as much a lie as raising it, so both directions fail
  # closed on a missing guard (`:criterion_text_required`).
  @attempts_bound 5

  def merge_criteria(content, []), do: {:ok, content}

  def merge_criteria(content, updates) when is_list(updates) do
    existing =
      case Map.get(content, "acceptance_criteria") do
        list when is_list(list) -> list
        _ -> []
      end

    updates
    |> Enum.reduce_while({:ok, existing, MapSet.new()}, fn update, {:ok, acc, seeded} ->
      case apply_criteria_update(acc, update, seeded) do
        {:ok, next, next_seeded} -> {:cont, {:ok, next, next_seeded}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, merged, _seeded} -> {:ok, Map.put(content, "acceptance_criteria", merged)}
      {:error, reason} -> {:error, reason}
    end
  end

  def merge_criteria(_content, _other), do: {:error, :invalid_criteria}

  # TEXT-KEYED ENTRIES (the AUTHORING rubric shape). An update with NO "index"
  # but a non-empty "criterion" names its row the way `bp task get` prints it —
  # `%{"criterion" => …, "met" => …, "evidence" => …}`, exactly the stored row —
  # so an agent can flip the rubric it just read instead of reconstructing
  # 0-based indices by hand (the ergonomic half of gh-2314).
  #
  # Resolution is EXACT string equality against the stored `criterion` text,
  # performed HERE — inside the caller's transaction, against the list as the
  # write sees it — never in the pure param parser, which has no document. The
  # resolved index then falls through to the SAME indexed clause below, so a
  # text-keyed update inherits every guard verbatim: the text it resolved by IS
  # the `criterion` CAS, which means a met-flip is guarded by construction.
  #
  # AMBIGUITY IS REFUSED, NEVER GUESSED. Two stored rows may carry identical
  # wording; picking the first would be the same silent-neighbour bug D56 closed
  # for unguarded indices, wearing a different hat. Zero matches is equally
  # loud. Both abort the whole write:
  #
  #   * `:criterion_not_found`  — no stored row has that exact wording (the text
  #     was edited, or the caller retyped rather than copied).
  #   * `:criterion_ambiguous`  — 2+ rows share it; pass `"index"` to say which.
  defp apply_criteria_update(list, %{"criterion" => text} = update, seeded)
       when is_binary(text) and text != "" and not is_map_key(update, "index") do
    case resolve_criterion_index(list, text) do
      {:ok, index} -> apply_criteria_update(list, Map.put(update, "index", index), seeded)
      {:error, reason} -> {:error, reason}
    end
  end

  defp apply_criteria_update(list, %{"index" => index} = update, seeded)
       when is_integer(index) and index >= 0 do
    cond do
      # SAME-WRITE CREATE-AND-MEET (the seeding loophole, closed). An index this
      # very merge appended is not a row the caller READ — it is a row the
      # caller just invented — so a second update in the same payload must not
      # be able to reach it. Without this, a two-entry payload could seed a
      # criterion at index N and flip it met at index N in one call, which is
      # exactly the self-grading the seed's `met: false` birth rule exists to
      # prevent. Refused wholesale (even for a miss, which flips nothing): no
      # honest caller edits a criterion it created microseconds earlier, and a
      # narrower rule would be another guard that reads as protection while
      # leaving a shape open.
      MapSet.member?(seeded, index) ->
        {:error, :criterion_seed_not_met}

      match?(%{}, Enum.at(list, index)) ->
        update_stored_criterion(list, index, update, seeded)

      # THE SEED (task-00f5bc88af7de2e9). Exactly ONE past the end appends.
      # Before this clause, `Enum.at/2` missed on every index against `[]` and
      # a row whose `acceptance_criteria` key was absent (or stored `[]`) could
      # never be given a criterion by ANY writer — close `--set criteria` and
      # stamp both answered `:criteria_index_out_of_range`, and a raw HTTP
      # content mutate, outside every honesty gate, was the only remaining
      # door. `index + 2` and beyond stay out of range.
      index == length(list) ->
        seed_criterion(list, index, update, seeded)

      true ->
        {:error, :criteria_index_out_of_range}
    end
  end

  defp apply_criteria_update(_list, _update, _seeded), do: {:error, :invalid_criteria}

  # THE SEED CLAUSE. A new criterion is BORN UNMET, always, and it has to say
  # what it is:
  #
  #   * NON-EMPTY TEXT IS MANDATORY. An index-only update one past the end is
  #     byte-indistinguishable from the 1-based-by-habit off-by-one the range
  #     guard exists to catch (D56's five-of-eight builders), so it keeps
  #     answering `:criteria_index_out_of_range`. A failed read must never be
  #     spelled the same way as a successful append.
  #   * DUPLICATE TEXT IS THE OFF-BY-ONE SIGNATURE, not a new criterion: a
  #     caller naming wording the row already stores meant the stored row and
  #     mis-counted, so it is `:criteria_mismatch` — the same error an in-range
  #     stale guard gets.
  #   * A SEED THAT ASSERTS SATISFACTION IS REFUSED (`:criterion_seed_not_met`).
  #     That covers an explicit `met: true` AND the met-key-absent default
  #     (close-time semantics make an index+evidence update a met-flip), so an
  #     evidence key with no explicit `met: false` cannot smuggle a proof in.
  #     Seeding must not become the false-done vector wearing a helpful face:
  #     if a closer could invent a criterion and mark it met in one call, it
  #     would grade its own homework and the ledger would read as proven work.
  #   * A WITHDRAWAL CANNOT SEED. There is nothing to lower on a row that does
  #     not exist; the index names no criterion, so it is out of range.
  #
  # `--miss` seeds honestly: the attempt path pins `met` to the stored value,
  # which on a newborn entry is `false`. That is what makes `bp task stamp` a
  # seeding door at all, so a criteria-less row is reachable from the writer
  # surface a caller actually uses rather than from raw HTTP alone.
  defp seed_criterion(list, index, update, seeded) do
    text = Map.get(update, "criterion")

    cond do
      withdraws?(update) ->
        {:error, :criteria_index_out_of_range}

      # AN AMENDMENT CANNOT SEED (task-a1df012e89b1e289). There is no wording
      # to supersede on a row that does not exist, so an amendment one past the
      # end is a caller whose index is wrong — not a caller inventing a
      # criterion. Same verdict as a withdrawal, for the same reason: a failed
      # read must never be spelled the same way as a successful append.
      amends?(update) ->
        {:error, :criteria_index_out_of_range}

      # A CONFIRMATION CANNOT SEED either: a row that does not exist carries
      # no amendment to confirm.
      confirms?(update) ->
        {:error, :criteria_index_out_of_range}

      not guarded?(text) ->
        {:error, :criteria_index_out_of_range}

      Enum.any?(list, &(is_map(&1) and Map.get(&1, "criterion") == text)) ->
        {:error, :criteria_mismatch}

      flips_met_true?(update) ->
        {:error, :criterion_seed_not_met}

      true ->
        base =
          %{"criterion" => text, "met" => false, "evidence" => ""}
          |> maybe_mint_ack_gate(update)

        case apply_entry_update(base, update) do
          {:ok, entry} -> {:ok, list ++ [entry], MapSet.put(seeded, index)}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  # THE ACKNOWLEDGEMENT FLAG, MINTED ON THE SEED AND NOWHERE ELSE
  # (task-66cc8ad999fa5a24).
  #
  # `Github.Acknowledgement` recognises the reporter-loop criterion by
  # `"ack_gate" => true` and *by nothing else* — the merge_gate lesson taken as
  # law, so wording is free to be re-authored without changing what the gate
  # reads. `Intake` mints the flag on the birth path. But the ELEVEN rows born
  # BEFORE that gate existed carry no such criterion, and every writer with a
  # `bp` verb built the newborn entry from a fixed base and then wrote only
  # `met` / `evidence` / `attempts` — so a hand-added criterion came out
  # UNFLAGGED. It read like an acknowledgement to a human and was invisible to
  # the census and the close gate: the exact wording-versus-flag drift the flag
  # exists to refuse, reproduced on the flag itself.
  #
  # Three properties make this safe to accept from a caller:
  #
  #   * SEED ONLY. A stored criterion cannot be retro-flagged — an in-range
  #     update never reaches here — so the flag on any row is either `Intake`'s
  #     or was minted with that row, never attached to someone else's criterion
  #     after the fact.
  #   * MINT ONLY, never release. Nothing here (or in `apply_entry_update/2`,
  #     which `Map.put`s onto the stored entry) can clear the flag, so the door
  #     opens in the direction that ADDS an obligation and in no other.
  #   * THE LITERAL `true` AND NOTHING ELSE, matching `flagged?/1`'s own test. A
  #     truthy-ish value silently minting a gate is how a guard starts lying.
  defp maybe_mint_ack_gate(entry, update) do
    if Map.get(update, "ack_gate") == true do
      Map.put(entry, "ack_gate", true)
    else
      entry
    end
  end

  # The in-range path — every guard exactly as D56 and D745 left it.
  defp update_stored_criterion(list, index, update, seeded) do
    case Enum.at(list, index) do
      %{} = entry ->
        guard = Map.get(update, "criterion")

        cond do
          # Stale/off-by-one view of the list: the caller named a criterion, and
          # it is not the one stored at `index`. Abort the whole write.
          is_binary(guard) and guard != Map.get(entry, "criterion") ->
            {:error, :criteria_mismatch}

          # Fail closed: a met-flip with no text to CAS against is exactly the
          # false-done vector (an unverifiable index landing on a neighbour).
          flips_met_true?(update) and not guarded?(guard) ->
            {:error, :criterion_text_required}

          # A withdrawal LOWERS a lock, so it cannot fabricate a done — but an
          # unguarded index would lower the WRONG row, which is its own lie.
          # Same guard, same error, one definition for both directions.
          withdraws?(update) and not guarded?(guard) ->
            {:error, :criterion_text_required}

          # A withdrawal of a criterion that was never met records a retraction
          # of nothing. Refuse it rather than write a misleading history entry
          # onto an already-honest row.
          withdraws?(update) and Map.get(entry, "met") != true ->
            {:error, :criterion_not_met}

          # ── THE AMENDMENT'S THREE GUARDS (task-a1df012e89b1e289) ──────────
          #
          # An amendment REWRITES the criterion text, which is the one field
          # every other update path leaves alone, so it answers to the same CAS
          # the met-flip and the withdrawal do — and to two of its own.
          #
          # UNGUARDED INDEX. Re-wording the wrong neighbour is as much a lie as
          # flipping it, and worse in one respect: a flipped neighbour is
          # visible as a wrong `met`, while a re-worded one silently becomes a
          # criterion nobody ever wrote. Same error, one definition, all three
          # directions.
          amends?(update) and not guarded?(guard) ->
            {:error, :criterion_text_required}

          # BLANK REPLACEMENT. Emptying a criterion is a DELETION wearing a
          # correction's clothes: the row keeps its index and its met flag and
          # stops saying what was proven. Refused with its own name so the
          # caller is not told to pass a guard they already passed.
          not amended_text?(update) and amends?(update) ->
            {:error, :amended_criterion_required}

          # A NO-OP. The guard already proved the stored text equals `guard`,
          # so a replacement equal to it changes nothing and would mint an
          # amendments record asserting a correction that never happened —
          # the record's own discriminating power, spent on noise.
          amends?(update) and Map.get(update, "amended_criterion") == Map.get(entry, "criterion") ->
            {:error, :criterion_unchanged}

          # ── THE CONFIRMATION'S THREE GUARDS (task-e9c6aa61af536112) ───────
          #
          # The text CAS IS the confirmation: the confirmer proves they read
          # the wording they vouch for by passing it byte for byte.
          confirms?(update) and not guarded?(guard) ->
            {:error, :criterion_text_required}

          # A criterion reworded after the claim by a write that left no
          # amendment record still has words to confirm (task-f029755fe1bf75c2):
          # `Stamp` reads the claim and marks the update, because this merge
          # sees only the list.
          confirms?(update) and AmendmentConfirmation.last_amender(entry) == nil and
              Map.get(update, "changed_since_claim") != true ->
            {:error, :nothing_to_confirm}

          # The amender confirming their own wording is the one pair of eyes
          # this verb exists to add a second to. Only while that wording is
          # the current one: an amender whose words were overwritten since is
          # a reader of the new words, not their writer (task-f029755fe1bf75c2).
          # The same authenticated caller under another worker name is the
          # amender too (`AmendmentConfirmation.same_caller?/2`).
          confirms?(update) and self_confirmation?(entry, update) ->
            {:error, :self_confirmation}

          true ->
            with {:ok, entry} <- apply_entry_update(entry, update) do
              {:ok, List.replace_at(list, index, entry), seeded}
            end
        end

      _ ->
        {:error, :criteria_index_out_of_range}
    end
  end

  # Exact-match row lookup for a text-keyed update. Exactly one hit resolves;
  # zero and many are both named refusals (see the clause above).
  defp resolve_criterion_index(list, text) do
    list
    |> Enum.with_index()
    |> Enum.filter(fn {entry, _i} -> is_map(entry) and Map.get(entry, "criterion") == text end)
    |> case do
      [{_entry, index}] -> {:ok, index}
      [] -> {:error, :criterion_not_found}
      _many -> {:error, :criterion_ambiguous}
    end
  end

  # A guard only guards when it has words: `nil` and `""` are no guard at all.
  # (An `""` that "matches" a text-less criterion row must not buy a free flip.)
  defp guarded?(guard), do: is_binary(guard) and guard != ""

  # Does this update flip the lock to true? The miss path (an `"attempt"` key)
  # never flips — it pins met to the stored value. Everything else is the
  # met/evidence path, where an ABSENT `"met"` key means true (close's
  # back-compat default), so an index+evidence update flips too.
  defp flips_met_true?(%{"attempt" => %{}}), do: false
  defp flips_met_true?(%{"withdrawal" => %{}}), do: false
  # An amendment PINS met to its stored value (see apply_entry_update below), so
  # it flips nothing in either direction and cannot fabricate a done.
  defp flips_met_true?(%{"amendment" => %{}}), do: false
  defp flips_met_true?(%{"confirmation" => %{}}), do: false
  defp flips_met_true?(update), do: Map.get(update, "met", true) == true

  # A withdrawal is discriminated by its `"withdrawal"` record, never by the
  # `met: false` it also carries — an honest unmet close writes that too and is
  # not a withdrawal.
  defp withdraws?(%{"withdrawal" => %{}}), do: true
  defp withdraws?(_update), do: false

  # An amendment is discriminated by its `"amendment"` RECORD, never by the
  # presence of `"amended_criterion"` — the record is what makes the correction
  # signed, and an update carrying replacement text with no record is not an
  # amendment, it is a malformed one.
  defp amends?(%{"amendment" => %{}}), do: true
  defp amends?(_update), do: false

  # An amendment made before the claim read the criteria did not write words
  # changed since then: `Stamp` has already held the confirmer to the writer
  # of those words (`CriteriaReview.confirmable/4`), and the amender of the
  # words the claim read is a reader of the new ones (task-f029755fe1bf75c2).
  defp self_confirmation?(entry, update) do
    amendment = AmendmentConfirmation.current_amendment(entry)
    record = Map.get(update, "confirmation")

    not (Map.get(update, "changed_since_claim") == true and
           AmendmentConfirmation.before?(amendment, Map.get(record, "read_at"))) and
      (AmendmentConfirmation.same_worker?(
         Map.get(amendment || %{}, "worker"),
         Map.get(record, "worker")
       ) or AmendmentConfirmation.same_caller?(amendment, record))
  end

  defp confirms?(%{"confirmation" => %{}}), do: true
  defp confirms?(_update), do: false

  # Replacement wording only counts when it has words. `nil`, a non-string and
  # a whitespace-only string are all "no wording", so none of them can reach the
  # write and blank a criterion.
  defp amended_text?(update) do
    case Map.get(update, "amended_criterion") do
      text when is_binary(text) -> String.trim(text) != ""
      _ -> false
    end
  end

  # Miss path: append the attempt, bound the list, PIN met explicitly to its
  # current stored value (normalized to a boolean — only a stored `true` is
  # met; absent/malformed pins `false`). A miss NEVER flips a lock.
  defp apply_entry_update(entry, %{"attempt" => %{} = attempt}) do
    attempts =
      case Map.get(entry, "attempts") do
        list when is_list(list) -> list
        _ -> []
      end

    {:ok,
     entry
     |> Map.put("met", Map.get(entry, "met") == true)
     |> Map.put("attempts", Enum.take(attempts ++ [attempt], -@attempts_bound))}
  end

  # Withdrawal path (D745): lower the lock, append the record, and LEAVE THE
  # EVIDENCE ALONE. The record snapshots the evidence it supersedes so the
  # withdrawn proof is legible even if the criterion is later re-stamped, and
  # the list is unbounded because dropping a correction silently is the whole
  # defect. Ordered before the met/evidence clause so a withdrawal never falls
  # through to it.
  defp apply_entry_update(entry, %{"withdrawal" => %{} = record}) do
    withdrawals =
      case Map.get(entry, "withdrawals") do
        list when is_list(list) -> list
        _ -> []
      end

    record =
      Map.put(record, "superseded_evidence", to_string(Map.get(entry, "evidence") || ""))

    {:ok,
     entry
     |> Map.put("met", false)
     |> Map.put("withdrawals", withdrawals ++ [record])}
  end

  # AMENDMENT PATH (task-a1df012e89b1e289): correct a criterion's TEXT and
  # PRESERVE the sentence it replaces. Ordered before the met/evidence clause so
  # an amendment never falls through to it.
  #
  # Three properties, each the reason a silent rewrite was refused for so long:
  #
  #   * the superseded wording is snapshotted onto the record, so the sentence
  #     a reader was once shown stays readable even after a second amendment;
  #   * `met` is PINNED to its stored value — written explicitly, never
  #     inherited from the met→true default, which is exactly the lock-flipping
  #     footgun D8 names — and `evidence` is not touched at all. An amendment
  #     corrects the QUESTION, never the verdict;
  #   * the list is UNBOUNDED, like `withdrawals` and unlike `attempts`. A
  #     bound is a silent drop, and a silent drop of a correction is the whole
  #     defect this verb exists to end.
  #
  # The SECOND SURFACE rides `fenced_content_write/4` above, which re-derives
  # `brief.blocks[criteria-list]` in the same rev-fenced statement: one write,
  # both surfaces or neither. Patching one is the half-fix this was found by.
  defp apply_entry_update(entry, %{"amendment" => %{} = record, "amended_criterion" => new_text})
       when is_binary(new_text) do
    amendments =
      case Map.get(entry, "amendments") do
        list when is_list(list) -> list
        _ -> []
      end

    record =
      record
      |> Map.put("superseded_criterion", to_string(Map.get(entry, "criterion") || ""))
      |> Map.put("criterion_digest", CriteriaReview.digest(new_text))

    {:ok,
     entry
     |> Map.put("met", Map.get(entry, "met") == true)
     |> Map.put("criterion", new_text)
     |> Map.put("amendments", amendments ++ [record])}
  end

  # CONFIRMATION PATH (task-e9c6aa61af536112): append the signed record, bound
  # to the amendment it confirms by the amendment COUNT at confirm time, and
  # PIN met. It vouches for the QUESTION; it never moves the verdict.
  defp apply_entry_update(entry, %{"confirmation" => %{} = record}) do
    confirmations =
      case Map.get(entry, "confirmations") do
        list when is_list(list) -> list
        _ -> []
      end

    record =
      record
      |> Map.put("amendment", AmendmentConfirmation.amendment_count(entry))
      |> Map.put("criterion_digest", CriteriaReview.digest(Map.get(entry, "criterion")))

    {:ok,
     entry
     |> Map.put("met", Map.get(entry, "met") == true)
     |> Map.put("confirmations", confirmations ++ [record])}
  end

  # Met/evidence path (close-time semantics — see merge_criteria/2 above).
  defp apply_entry_update(entry, update) do
    met = Map.get(update, "met", true)

    if is_boolean(met) do
      entry = Map.put(entry, "met", met)

      case Map.fetch(update, "evidence") do
        :error -> {:ok, entry}
        {:ok, evidence} when is_binary(evidence) -> {:ok, Map.put(entry, "evidence", evidence)}
        {:ok, _invalid} -> {:error, :invalid_criteria}
      end
    else
      {:error, :invalid_criteria}
    end
  end

  # ─── The land digest (ONE merge rule, shared) ─────────────────────────────
  #
  # UNION into any existing `content.landed` so a re-close, a CI backfill and a
  # non-holder landing mark ACCUMULATE rather than clobber. A nil/empty/
  # malformed payload leaves content untouched (never erases a prior digest).
  #
  # This lived as a `defp` on `Tasks.Close` until `Tasks.Landed` needed the SAME
  # rule (task-59fe7b40b719b379): two verbs write one key, so they must not grow
  # two subtly-different merges — the `merge_criteria` precedent, applied to the
  # digest.
  #
  # `commits` and `notes` joined the key list with that move. They are the two
  # halves of a landing SENTENCE ("this commit, and what it means") that only a
  # landing mark carries; before, a caller that passed either got a 2xx and no
  # persisted key. Widening a union can only persist MORE of what a caller
  # actually sent — no existing close passes them, so close's stored shape is
  # unchanged.
  # `landings` is the PAIRED key and the reason the union has to hold maps as
  # well as scalars (cch-w63). `prs` and `commits` are PARALLEL LISTS: a row
  # that accumulated four landings carries four numbers and four shas, and
  # NOTHING in the stored shape says which sha paid which PR — the pairing
  # existed only inside the `notes` SENTENCE ("landed on main as <sha> by PR
  # #<n>"), i.e. exactly the prose reconstruction a structured field is meant to
  # end. `landings` carries `%{"pr" => "<n>", "commit" => "<sha>"}` so the two
  # facts are joined at the point they were known, by the writer that knew both.
  #
  # It is ADDITIVE, never a replacement: `prs` and `commits` keep being written
  # and every existing reader (close's artifact gate, reland-check.yml,
  # landed-open-report.sh) is untouched. A landing that knows only one half
  # still writes that half into its scalar list and no pair — a half-pair would
  # assert an association nobody observed.
  # `file_digests` is the BOUNDED spelling of `files` (task-726717ba693eb424).
  # A landing that changed more paths than a ledger row should carry verbatim
  # stores `%{"count" => n, "dirs" => [sorted top-level dirs]}` under this key
  # INSTEAD of `files`, so the two shapes never mix inside one list and a reader
  # can tell a verbatim list from a summary by WHICH KEY IS PRESENT rather than
  # by inspecting the elements. Union-merged like every other key: two big
  # landings on one row accumulate two digests.
  @landed_keys ~w(prs files file_digests capability_slugs commits notes landings)

  def merge_landed(content, landed) when is_map(landed) and map_size(landed) > 0 do
    existing =
      case Map.get(content, "landed") do
        m when is_map(m) -> m
        _ -> %{}
      end

    merged =
      Enum.reduce(@landed_keys, existing, fn key, acc ->
        case normalize_landed_list(Map.get(landed, key) || Map.get(landed, safe_atom(key))) do
          [] -> acc
          incoming -> Map.put(acc, key, Enum.uniq((Map.get(acc, key) || []) ++ incoming))
        end
      end)

    if map_size(merged) == 0, do: content, else: Map.put(content, "landed", merged)
  end

  def merge_landed(content, _), do: content

  def normalize_landed_list(nil), do: []
  def normalize_landed_list(list) when is_list(list), do: Enum.reject(list, &is_nil/1)
  def normalize_landed_list(scalar), do: [scalar]

  def safe_atom(k) do
    String.to_existing_atom(k)
  rescue
    ArgumentError -> :__missing__
  end

  # Mutation-events insert. The existing `mutation_events` schema (used by the
  # document spine) is reused verbatim — the `mutation` text column carries our
  # `task.claimed` / `task.closed` / `task.mutated` kinds, the `document` map
  # carries an Envelope-shaped view of the post-update row. Tenancy stamps mirror
  # `Content.save_event/6` so workspace-scoped `recent_activity` reads surface
  # task ops.
  #
  # `source` (P2 push origin tag) defaults to "api" so task events are LOCAL by
  # default → pushable, routed to the claim/epoch path by `type`. Stamping
  # "sync" for a remote-claim-mirror-back requires a seam through tasks.ex and
  # is DEFERRED to P3 — all current callers (in tasks.ex, untouched) use the
  # default.
  #
  # `extra_document` is merged into the `document` map so a typed op can carry
  # its own payload alongside the Envelope-shaped view — e.g. the rail-l3
  # `task.reparented` event stamps `%{"reparented" => %{"from" => …, "to" => …}}`
  # and the rail-l4 allow-and-fence `task.mutated` event stamps
  # `%{"fenced" => "edge_added", "edge" => …}`. It mirrors how `TtlSweeper`
  # nests its `"lease_expired"` reap payload. Defaults to `%{}` (no-op merge),
  # so the claim/close/relabel callers passing arity 3/4 are untouched.
  def insert_mutation_event!(doc, kind, previous_rev, source \\ "api", extra_document \\ %{}),
    do:
      Door.admit!(fn ->
        admitted_insert_mutation_event!(doc, kind, previous_rev, source, extra_document)
      end)

  defp admitted_insert_mutation_event!(
         %Document{} = doc,
         kind,
         previous_rev,
         source,
         extra_document
       ) do
    %MutationEvent{}
    |> Ecto.Changeset.change(%{
      dataset: doc.dataset,
      type: doc.type,
      doc_id: doc.doc_id,
      mutation: kind,
      rev: doc.rev,
      previous_rev: previous_rev,
      source: to_string(source),
      document: Map.merge(envelope_document(doc), extra_document),
      workspace_id: doc.workspace_id,
      project_id: doc.project_id,
      dataset_id: doc.dataset_id,
      inserted_at: DateTime.utc_now()
    })
    |> Repo.insert!()
  end

  # ─── THE ENVELOPE HALF OF `mutation_events.document` ──────────────────────
  #
  # ONE definition of the Envelope-shaped view a task mutation event carries,
  # so a READER can say what is envelope and what is a writer's typed stamp
  # WITHOUT re-listing the stamps by hand. `Tasks.Events.replay_since/3`'s
  # `:payload` projection is exactly `document` MINUS `envelope_keys/0` MINUS
  # `audit_keys/0` — which is why these two lists live next to the writer that
  # produces them rather than in the reader that subtracts them. Move a key
  # into the envelope here and the feed stops projecting it in the same commit.
  @envelope_keys ~w(doc_id type title status content rev)

  # The audit stamps a writer merges alongside the envelope that are NOT for
  # the poll feed. `caller_stamp/1`'s `caller_token_id` attributes the event to
  # the authenticated bearer; that is an audit fact for the store, not a field
  # a statusline / TUI / deck poller should receive.
  @audit_keys ~w(caller_token_id)

  @doc "The Envelope-shaped view of `doc` that every task mutation event carries."
  @spec envelope_document(Document.t()) :: map()
  def envelope_document(%Document{} = doc) do
    %{
      "doc_id" => doc.doc_id,
      "type" => doc.type,
      "title" => doc.title,
      "status" => doc.status,
      "content" => doc.content,
      "rev" => doc.rev
    }
  end

  @doc "The keys `envelope_document/1` writes — the half a payload reader subtracts."
  @spec envelope_keys() :: [String.t()]
  def envelope_keys, do: @envelope_keys

  @doc "Writer-merged keys that are audit stamps, never feed payload."
  @spec audit_keys() :: [String.t()]
  def audit_keys, do: @audit_keys

  # Audit stamp: the id of the api_token that drove this workflow mutation.
  # Returns an `extra_document`-shaped fragment so it merges into the event's
  # `document` map (see `insert_mutation_event!/5`) as `"caller_token_id"`,
  # attributing the event to the CALLING TOKEN — distinct from the self-declared
  # `content.claim.worker`. Backward-compatible: an anonymous / tokenless /
  # internal caller (no bearer resolved to `conn.assigns[:api_token]`) threads
  # `nil` and emits NO key, so pre-existing events stay byte-identical.
  # `session` (optional 2nd arg) is the SessionId-derived session discriminator
  # for this request — see `caller_identity_stamp/2` for why it rides here.
  def caller_stamp(token_id, session \\ nil) do
    base = if is_binary(token_id), do: %{"caller_token_id" => token_id}, else: %{}
    Map.merge(base, caller_identity_stamp(token_id, session))
  end

  # ─── THE SERVER-DERIVED CALLER IDENTITY (task-56adb45f973e242f) ───────────
  #
  # WHO the SERVER measured making this mutation — as distinct from every
  # other identity on a task event, all of which are the audited party's own
  # self-report:
  #
  #   * `content.claim.worker` / `closed_by` / `actor.worker` — a free-form
  #     string the CLIENT chooses and the server stores verbatim. It is the
  #     handle the CAS fences on, which makes it the right thing to fence with
  #     and the WRONG thing to attribute with: an agent that writes
  #     `worker: "lead-api"` is believed.
  #   * `caller_token_id` — server-authenticated, but an `audit_keys/0` member,
  #     so `Tasks.Events`' `:payload` projection SUBTRACTS it. It reached no
  #     read surface at all: the live measurement on this row's filing found
  #     the default feed projection at exactly `{at, doc_id, event, id, rev}`
  #     and concluded there was no attribution anywhere. It was half right —
  #     `actor` (the self-report) does project under `--payload`; the
  #     server-measured half did not project under ANY projection.
  #
  # So this is the ONE key on a task event that the client cannot choose:
  #
  #     "caller" => %{"kind" => "api_token",
  #                   "id"   => <the token the server AUTHENTICATED>,
  #                   "session" => <SessionId.derive/2 — HMAC(secret_key_base,
  #                                 token_id <> 0 <> client key), never the
  #                                 client's key and not replayable from the
  #                                 stored row>}
  #
  # DELIBERATELY NOT AN AUDIT KEY. `audit_keys/0` is the list the payload
  # projection removes; putting `caller` there would reproduce exactly the
  # defect this closes. `caller_token_id` STAYS an audit key and stays written,
  # byte for byte, so nothing that reads the raw `mutation_events.document`
  # changes.
  #
  # NIL-SAFE, AND THAT IS CRITERION 2. A tokenless/internal/test caller
  # (`nil`, `nil`) emits NO `caller` key — not `%{}`, not `""`. Historical rows
  # are never touched and never backfilled, so a reader that finds no `caller`
  # on an event is reading UNMEASURED, not "measured, nobody". An empty-string
  # placeholder would destroy precisely that distinction across the whole back
  # catalogue.
  @spec caller_identity_stamp(term(), term()) :: map()
  def caller_identity_stamp(token_id, session \\ nil) do
    # `token_id != ""` is not defensive noise: an empty-string token id is the
    # exact placeholder criterion 2 forbids. Without it this emits
    # `%{"caller" => %{"kind" => "api_token", "id" => ""}}` — a row that reads
    # MEASURED, NOBODY where the truth is UNMEASURED. (This arm was red on the
    # first run of `caller_identity_stamp/2 never emits an empty placeholder`.)
    named? = is_binary(token_id) and token_id != ""

    identity =
      %{}
      |> maybe_put("kind", if(named?, do: "api_token"))
      |> maybe_put("id", if(named?, do: token_id))
      |> maybe_put("session", if(is_binary(session) and session != "", do: session))

    if map_size(identity) == 0, do: %{}, else: %{"caller" => identity}
  end

  # ─── THE ACTOR STAMP (tlv-bl-events-actor-attribution) ────────────────────
  #
  # WHO held the lease, and on WHICH epoch, at the moment this mutation
  # committed — stamped ONTO the event so a close/claim is attributable from
  # the event feed alone.
  #
  # THE GAP THIS CLOSES. A done-set audit (wave 7, 2026-08-18) replayed 560
  # task events and could not attribute a single close to a worker: every
  # projected row was exactly `{at, doc_id, event, id, rev}`, so per-row close
  # provenance was recoverable ONLY by fetching each done row's top-level
  # `content.claim` map — N document reads to answer "who closed what, when".
  # The claim map is the LIVE lease and is mutable (a later re-claim, a pulse,
  # a compaction), so it is also not a history: it says who holds the row NOW,
  # not who closed it THEN. The event is the durable, append-only record, and
  # this is the field that makes it answer the question.
  #
  # WHY IT IS A TYPED STAMP AND NOT AN ENVELOPE KEY. `Tasks.Events`'s
  # `:payload` projection is `document` MINUS `envelope_keys/0` MINUS
  # `audit_keys/0`, so an `extra_document` merge surfaces on
  # `bp task events --payload` the moment it is written, with no reader edit —
  # the derived-projection contract `events.ex` documents. It is deliberately
  # NOT an audit key: `caller_token_id` is the bearer the server
  # AUTHENTICATED, while `actor` is the worker identity the ledger's CAS
  # actually fenced on, which is the one an auditor reconstructs provenance
  # from.
  #
  # Nil-safe in both slots: a claimless close (139 of 6,617 terminal rows on
  # the guerrilla ledger carry no claim at all — container and root rows) emits
  # the keys it has and NO `actor` key when it has neither, so those events
  # stay byte-identical and go on saying, truthfully, that nobody held the row.
  @spec actor_stamp(term(), term()) :: map()
  def actor_stamp(worker, epoch) do
    actor =
      %{}
      |> maybe_put("worker", if(is_binary(worker) and worker != "", do: worker))
      |> maybe_put("epoch", if(is_integer(epoch), do: epoch))

    if map_size(actor) == 0, do: %{}, else: %{"actor" => actor}
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  # Every CAS write path bypasses Content's canonical write path
  # (`tap_broadcast/5`), so these mirror its PubSub so the SSE listen endpoint
  # and workspace activity reads see task ops. Content stays the single owner of
  # the topic shapes — task_broadcast/4 only assembles the payload; emit fires it.
  def task_broadcast(%Document{} = doc, kind, %MutationEvent{} = ev, previous_rev) do
    %{doc: doc, kind: kind, event_id: ev.id, previous_rev: previous_rev}
  end

  def emit_broadcasts(broadcasts) when is_list(broadcasts) do
    case Process.get({__MODULE__, :desk_task_broadcasts}) do
      nil ->
        emit_committed_broadcasts(broadcasts)

      queued ->
        Process.put({__MODULE__, :desk_task_broadcasts}, [broadcasts | queued])
        :ok
    end
  end

  defp emit_committed_broadcasts(broadcasts) do
    Enum.each(broadcasts, fn %{doc: doc, kind: kind, event_id: eid, previous_rev: prev} ->
      Content.broadcast_document_mutation(doc, kind, event_id: eid, previous_rev: prev)
    end)

    # PubSub alone never reaches the web front's paper cache: a paper whose
    # task block QUERIES this task is announced over the webhook path so it
    # refreshes within seconds, not the 300 s cache TTL. Off the request path,
    # fail-open (tlv-bl-web-task-cache-bust).
    Barkpark.Tasks.PaperRefresh.notify(broadcasts)
  end
end
