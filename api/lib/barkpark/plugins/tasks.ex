defmodule Barkpark.Plugins.Tasks do
  @moduledoc """
  Tasks — the W7 task-document substrate, as a first-party plugin.

  Tasks live as rows in the `documents` table (everything is a task: a goal/epic
  is a root task, a phase is a task with children, a rail is the chronological
  child tasks of a task). This was core machinery wired straight into
  `seeds.exs` and `config.exs`; the C4 plugin lift moves the *declarative* parts
  onto the plugin highway, while the heavy lifting stays in core.

  The split (mirroring the Bulldocs lift): *core* keeps the reusable machinery —
  `Barkpark.Tasks` (the schema builder + lifecycle validator + claim/close
  primitives), `Barkpark.Tasks.{TtlSweeper, Compactor, Edge}`, and the
  `/v1/tasks` + `/v1/rail` controllers — and this plugin is the thin wiring
  layer that declares the schema and schedules the cron.

  ## What this module contributes

    * `register_schemas/1` — the `task` document type, built by
      `Barkpark.Tasks.schema_definitions/1`. Auto-registers on every boot via
      `Barkpark.Plugins.Bootstrap.register_all_schemas/0`, idempotent on
      `(name, dataset)`. Replaces the inline registration loop that used to live
      in `seeds.exs`.
    * `oban_crontab/0` — the two task cron entries (TTL sweep every minute,
      compaction every six hours), collected at boot by
      `Barkpark.Plugins.Registry.collect_oban_crontab/0` and merged into the
      host's `Oban.Plugins.Cron` `:crontab` before Oban starts. Replaces the two
      tuples that used to live in `config/config.exs`. The `tasks_ttl` /
      `tasks_compact` queue declarations stay in config — only the worker
      *scheduling* moves here.

    * `register_routes/1` — the `/v1/tasks` endpoints the `bp task` CLI
      consumes, declared with `auth: :token_root` so the dormant
      host-level `scope "/v1", BarkparkWeb do … plugin_routes(scope: :token_root)`
      wrapper mounts them at `/v1/tasks/*` behind the `[:api, :require_token]`
      pipeline. Replaces the explicit `scope "/v1/tasks"` block that used to live
      in `router.ex` (C4-3b). The `TasksController` itself stays in core; this
      plugin only owns the route declarations.

    * `cli_commands/0` — the eleven `task.*` CLI verbs (`ls`, `ready`, `prime`,
      `events`, `get`, `claim`, `close`, `stamp`, `pulse`, `next`, `move`) the
      `/v1/capabilities` manifest exposes. Five
      moved verbatim from `Barkpark.Plugins.Capabilities`'s core verb registry;
      `next` (the queue-based atomic claim), `stamp` (criterion-level mid-claim
      evidence) and `pulse` (now-line heartbeat + lease renewal) were added later. `task` is no
      longer a core noun: the capabilities controller now derives
      `source: "plugin:tasks"` provenance for these commands. The content-graph
      read verbs (`graph` / `graph-orphans` / `graph-dangling`) are NOT here —
      they live in the CORE verb registry (Goal ges/graph-edge-seam) so they
      survive the `:plugins, []` kill switch (the graph roots on ANY doc).

  The persisted `type` discriminator is still `"task"` and the API surface
  (`/v1/tasks`, `/v1/rail`) is unchanged — only the registration/scheduling/routing
  wiring became a plugin.
  """

  use Barkpark.Plugin, manifest_path: "../../../priv/plugins/tasks/plugin.json"

  # Tasks is core content — surfaced in the MAIN tier of the Desk Structure.
  @impl Barkpark.Plugin
  def structure_placement, do: :main

  require Logger

  @doc """
  Declares the `task` and `listener` document types by delegating to
  `Barkpark.Tasks.schema_definitions/1` (`listener` is Personal Dev Fleet
  presence — see `Barkpark.Tasks.Fleet`; its type name is exactly
  `"listener"`, never `"task"`, so the literal `type == "task"` filters in
  the GitHub outbox, `/v1/tasks/events` and `/v1/tasks/prime` structurally
  exclude presence rows).

  `dataset` comes from `opts[:dataset]` when supplied (Bootstrap calls this with
  `[]`), defaulting to `"production"` — matching every other seed schema and the
  legacy `seeds.exs` loop this replaces.
  """
  @impl Barkpark.Plugin
  def register_schemas(opts) do
    dataset = Keyword.get(opts, :dataset, "production")
    Barkpark.Tasks.schema_definitions(dataset)
  end

  @doc """
  Authoring quality gate — a `before_save` structural gate on `type:task`
  document writes (the sheets-gate precedent, `Barkpark.Plugins.Sheets`).

  Three graduated responses, tuned so a well-formed task is the path of least
  resistance (parity §6 layer 2 — a well-formed task is the path of least
  resistance; empty-title tasks must not publish):

    * **empty title → HALT (409).** A task whose resulting title is blank
      (nil or whitespace-only) cannot be saved. The title is read from the
      incoming write, falling back to the stored row on a partial update — so
      a metadata-only patch of an already-titled task is never blocked; only a
      genuine title-less create (or an explicit blanking) halts. Surfaces as
      `{:error, {:halted, reason}}` → HTTP 409 (`content/errors.ex`).
    * **zero acceptance_criteria on a fresh task → SOFT WARN.** A brand-new
      task (no prior row) carrying no acceptance criteria still SAVES; it only
      emits a `Logger.warning`. Never a hard stop — quick authoring and the
      fresh-install invariant stay smooth (no trivial blocks).
    * **malformed acceptance_criteria → HALT (409).** A write whose
      `acceptance_criteria` is not a list, or is a list with a non-map
      (non-`{criterion, met, evidence}`) entry, is rejected. Defense-in-depth
      over `Barkpark.Tasks.Validation` (which rejects the same shapes earlier
      with a 422) — the gate owns the structural contract at the `before_save`
      boundary for any path that reaches it directly.
    * **MERGE-GATED wording without `merge_gate: true` → SOFT WARN.** A
      criterion that OPENS with the `MERGE-GATED` marker but carries no flag
      saves normally and emits a `Logger.warning`. The close-time autostamp
      keys on the FLAG, never on the wording, so the two vocabularies drift
      silently — measured 2026-08-22: 2870 worded criteria, 35 flagged.
      Deliberately narrow (leading position only) and deliberately advisory;
      see `warn_unflagged_merge_gates/1` for why widening it or promoting it
      to a halt is unsafe. On a task's BIRTH the writer sets the flag itself
      (task-0ed428e843b83382), so this nag is left with the edit path.

  Non-task documents pass untouched.
  """
  @impl Barkpark.Plugin
  def lifecycle_hooks do
    %{before_save: [&quality_gate/1], before_publish: [&portable_brief_gate/1]}
  end

  @doc """
  The task write fences, in the order `Barkpark.Content.Writer` ran them when
  it named them directly (task-e5baaaa14ddf2e1c). Each one head-matches on
  `type == "task"` and passes every other write through as `:ok`; each one's
  own moduledoc says what it refuses and why. The ORDER is the contract — it
  decides which refusal a write that trips two fences receives — and
  `pre_write_fences_test.exs` pins it.

  The two change guards (`Barkpark.Tasks.ChangeGuards`, formerly the writer's
  own `ensure_task_transition_legal/6` and
  `ensure_close_reason_lands_with_a_close/6`, task-d91ccf54d43b9800) come
  FIRST, where the writer ran them: before every other fence, so an illegal
  lifecycle transition is refused as one before any sibling judges the write.

  The two birth guards (`Barkpark.Tasks.BirthGuards`, formerly the writer's own
  `ensure_task_born_adjudicated/5` and `ensure_task_surface_declared/5`,
  task-2978357a0701cd10) sit where the writer ran them: after
  `CriteriaRequiredFence`, before dedup, so the pure refusals still come
  before dedup's trigram scan. `Dedup.check_new_task/5` takes no `doc_id`;
  `dedup_check_new_task/6` adapts it to the uniform fence arity.
  """
  @impl Barkpark.Plugin
  def pre_write_fences do
    [
      {Barkpark.Tasks.ChangeGuards, :transition_legal},
      {Barkpark.Tasks.ChangeGuards, :close_reason_lands_with_a_close},
      {Barkpark.Tasks.DraftTerminalFence, :check},
      {Barkpark.Tasks.DatasetTwinFence, :check},
      {Barkpark.Tasks.TerminalCriteriaFence, :check},
      {Barkpark.Tasks.CriteriaRequiredFence, :check},
      {Barkpark.Tasks.BirthGuards, :born_adjudicated},
      {Barkpark.Tasks.BirthGuards, :surface_declared},
      {__MODULE__, :dedup_check_new_task}
    ]
  end

  @doc false
  def dedup_check_new_task(type, attrs, dataset, _doc_id, prev_doc, opts),
    do: Barkpark.Tasks.Dedup.check_new_task(type, attrs, dataset, prev_doc, opts)

  @doc """
  The task gates at the PUBLISH door, formerly named directly in
  `Barkpark.Content.Lifecycle` (task-8273f2f1b24a6de1), each at the position
  it held there — see `Barkpark.Tasks.PublishGuards`:

    * `:door` — `door_gate/4`: transition legality, stale claim, the
      claim-time criteria contract, the criteria regression fence, the
      terminal-criteria fence and the task-door field fence. Last gate before
      the authoring wall and the `:before_publish` hooks.
    * `:in_transaction` — `no_criteria_regression/4`: the criteria and
      terminal fences re-evaluated on the incumbent row locked `FOR UPDATE`.

  `pre_publish_fences_test.exs` pins the order.
  """
  @impl Barkpark.Plugin
  def pre_publish_fences do
    [
      {:door, Barkpark.Tasks.PublishGuards, :door_gate},
      {:in_transaction, Barkpark.Tasks.PublishGuards, :no_criteria_regression}
    ]
  end

  @doc """
  The two task steps the writer ran over a write's attrs at the end of its
  attrs pipeline, on both write doors, when it named them directly
  (task-aed4f02e57d3a760), in the order it ran them:

    * `{:transform, BriefMirror, :maybe_resync_task_brief}` — re-derive the
      brief's `purpose-copy` / `criteria-list` blocks from `description` and
      `acceptance_criteria`.
    * `{:check, Validation, :validate_task_kind}` — the §1 content contract,
      judged on the re-synced attrs. A `:check` here, not a pre-write fence:
      the fences run later (after the prev-doc read and, on create, after the
      label-spine shape gate), so moving it there would change which refusal
      a write that trips both receives.

  `pre_write_transforms_test.exs` pins the order.
  """
  @impl Barkpark.Plugin
  def pre_write_transforms do
    [
      {:transform, Barkpark.Tasks.BriefMirror, :maybe_resync_task_brief},
      {:check, Barkpark.Tasks.Validation, :validate_task_kind}
    ]
  end

  @doc """
  The module papers read task data through — a task chip's criteria segment
  and a task query block's rows and aggregates (task-9c59aa555e1e015e). With
  this plugin out of the load order papers render an explicit "unavailable"
  placeholder instead; `paper_task_resolver_test.exs` pins both paths.
  """
  @impl Barkpark.Plugin
  def paper_task_resolver, do: Barkpark.Tasks.PaperResolver

  @doc """
  The task guards of the RAW mutate door (`/v1/data/mutate`), formerly
  private to `Barkpark.Content.Mutations` (task-b04cbe7823d084a6), each at the
  position it held there — see `Barkpark.Tasks.MutateGuards`:

    * `:before_rev` — the create family's published-fork fence, before the
      revision precondition, then the parent key's spelling.
    * `:after_claim` — after the door's close-CAS and claim fences, before the
      writer: disposition by verb (term, rerun, operating instruction, reopen
      trigger), adoption adjudicated, disposition owner registered — the order
      the door's `with` chain named them in — then the parent key's spelling.

  `mutate_door_fences_test.exs` pins the order.
  """
  @impl Barkpark.Plugin
  def mutate_door_fences do
    [
      {:before_rev, Barkpark.Tasks.MutateGuards, :create_not_forking_published},
      {:before_rev, Barkpark.Tasks.MutateGuards, :parent_key_spelled},
      {:after_claim, Barkpark.Tasks.MutateGuards, :disposition_via_verb},
      {:after_claim, Barkpark.Tasks.MutateGuards, :adoption_adjudicated},
      {:after_claim, Barkpark.Tasks.MutateGuards, :disposition_owner_registered},
      {:after_claim, Barkpark.Tasks.MutateGuards, :parent_key_spelled}
    ]
  end

  @tui_block_types ~w(
    heading paragraph list callout divider section code table figure action
    pullquote embed ingress eyebrow byline diagram asciicast image composite
    arrayOf codelist localizedText form questionnaire PdSheet sheet note stage
    card columns terminal notes cards pipeline status-legend tasks task-list
    task-detail task-board roadmap heatmap stat stats stat-grid gauge-list chart
    dashboard field-string field-slug field-text field-boolean field-select
    field-datetime field-color field-reference field-image
  )

  # Publish wall: a task that cannot render as PortableDoc in the terminal is
  # not a publishable task. Draft authoring remains permissive; publication
  # gives every agent an actionable repair message.
  #
  # ── WHY THE HEAD READS BOTH SPELLINGS (task-c1f155da34d3338f) ─────────────
  #
  # This clause used to be `%{doc: %{"type" => "task"} = doc}` — a STRING key.
  # `:before_save` fires with the raw string-keyed write attrs, so the sibling
  # `quality_gate/1` matches there and every test that hands this function a
  # plain map went green. But `:before_publish` is fired by
  # `Content.Lifecycle.publish_after_gate/5` with `doc: draft`, and `draft` is a
  # `%Barkpark.Content.Document{}` STRUCT whose keys are ATOMS. A struct never
  # matches a string-key pattern, so every publish fell through to the catch-all
  # `portable_brief_gate(_payload), do: :ok` below: the wall was registered,
  # fired, and inert. Measured live on guerrilla 2026-09-18 — a briefless task
  # and a bogus-block-brief task BOTH published 200 through
  # `POST /v1/data/mutate/:dataset`.
  #
  # Both shapes are read now, exactly as `Grip.reject_level_skipping_fact/1` and
  # `Bulldocs.reject_hollow_paper_publish/1` already did on this same seam.
  # `fetch/2` below was ALWAYS struct-safe (it falls back to the atom key), so
  # the head was the whole defect and the body needed no change.
  # ── SCOPE: FIRST PUBLISH ONLY (task-c1f155da34d3338f, ruling) ─────────────
  #
  # The wall applies to a task ENTERING the published corpus, not to every
  # publish forever after. A row that is ALREADY published without a brief —
  # 3 of 20 sampled on the live instance, all of them born before the brief
  # composer existed — keeps publishing: arming a dormant wall must not make
  # the existing corpus un-republishable, which would strand the mutate publish
  # op and the GitHub draft-twin collapse on every legacy row.
  #
  # `published_doc` is `nil` exactly on a birth (`Content.Lifecycle`'s
  # `read_incumbent/4`). A payload that does not carry the key at all reads as
  # `nil` too, and that is the SAFE default: a hook fired with a bare map (the
  # shape the plugin's own unit tests use) still gates.
  #
  # THE BOUNDARY, STATED SO NOBODY HAS TO INFER IT: on a re-publish this gate
  # does not fire AT ALL. A malformed brief on an already-published task is
  # therefore NOT refused here. That is deliberate — the scope is the row's
  # entry into the corpus, not a running brief validator — and it is the price
  # of grandfathering. `Barkpark.Tasks.Validation` still owns brief SHAPE at
  # the 422 layer on every write.
  #
  # `task_doc?/1` (defined beside the edge helpers below) already reads all
  # three spellings — `:type`, `"type"`, `"_type"` — so the head reuses it
  # rather than growing a second, drift-prone copy of the same predicate.
  defp portable_brief_gate(%{doc: doc} = payload) when is_map(doc) do
    cond do
      not task_doc?(doc) -> :ok
      not is_nil(Map.get(payload, :published_doc)) -> :ok
      true -> gate_task_brief(doc)
    end
  end

  defp portable_brief_gate(_payload), do: :ok

  defp gate_task_brief(doc) do
    with content when is_map(content) <- fetch(doc, "content"),
         brief when is_map(brief) <- fetch(content, "brief"),
         1 <- fetch(brief, "version"),
         blocks when is_list(blocks) and blocks != [] <- fetch(brief, "blocks"),
         :ok <- validate_brief_blocks(blocks) do
      :ok
    else
      {:halt, _} = halted ->
        halted

      _ ->
        {:halt,
         "task brief is required before publish — set content.brief to " <>
           "PortableDoc {version: 1, blocks: [...]} so bp task tui can render it"}
    end
  end

  defp validate_brief_blocks(blocks) do
    Enum.reduce_while(blocks, :ok, fn
      %{} = block, :ok ->
        type = fetch(block, "type")

        cond do
          type not in @tui_block_types ->
            {:halt,
             {:halt,
              "task brief contains unsupported block type #{inspect(type)} — " <>
                "use a bp task tui PortableDoc block type (for prose: heading, paragraph, callout, list)"}}

          true ->
            case validate_nested_brief_blocks(block) do
              :ok -> {:cont, :ok}
              {:halt, _} = halted -> {:halt, halted}
            end
        end

      _other, :ok ->
        {:halt, {:halt, "task brief blocks must be PortableDoc objects with a supported type"}}
    end)
  end

  defp validate_nested_brief_blocks(block) do
    with :ok <- validate_optional_block_list(fetch(block, "blocks")),
         :ok <- validate_optional_child(fetch(block, "child")) do
      :ok
    end
  end

  defp validate_optional_block_list(:absent), do: :ok
  defp validate_optional_block_list(list) when is_list(list), do: validate_brief_blocks(list)
  defp validate_optional_block_list(_), do: {:halt, "nested task brief blocks must be a list"}

  defp validate_optional_child(:absent), do: :ok
  defp validate_optional_child(%{} = child), do: validate_brief_blocks([child])
  defp validate_optional_child(_), do: {:halt, "task brief figure child must be a block object"}

  # ── Authoring quality gate (before_save) ──────────────────────────────────

  defp quality_gate(%{doc: %{"type" => "task"} = doc} = payload) do
    prev = Map.get(payload, :prev_doc)

    with :ok <- gate_title(doc, prev) do
      gate_criteria(doc, prev)
    end
  end

  defp quality_gate(_payload), do: :ok

  # Empty-title hard stop. The effective title is what the row WILL carry: the
  # incoming value when the write sets `title`, else the stored title on an
  # update. Only a blank effective title halts — so a partial update of a
  # titled task never trips the gate.
  defp gate_title(doc, prev) do
    title =
      case fetch(doc, "title") do
        :absent -> prev && prev.title
        value -> value
      end

    if blank_title?(title) do
      {:halt,
       "task title is required — a task cannot be saved with an empty title " <>
         "(authoring quality gate)"}
    else
      :ok
    end
  end

  defp blank_title?(nil), do: true
  defp blank_title?(t) when is_binary(t), do: String.trim(t) == ""
  defp blank_title?(_), do: false

  # Acceptance-criteria gate over the INCOMING write's content. Malformed
  # (non-list, or a list with a non-map entry) → halt. Zero criteria (empty
  # list, or key absent) on a genuine create → soft warn, save proceeds. A
  # write that carries no `content` at all (pure metadata patch) is exempt.
  defp gate_criteria(doc, prev) do
    case fetch(doc, "content") do
      content when is_map(content) ->
        eval_criteria(fetch(content, "acceptance_criteria"), prev)

      _ ->
        :ok
    end
  end

  defp eval_criteria(:absent, prev), do: warn_if_create_zero(prev)
  defp eval_criteria([], prev), do: warn_if_create_zero(prev)

  # ONE PREDICATE, BOTH DOORS (cdd-criteria-shape-gate). This clause used to
  # carry its own `Enum.all?(list, &is_map/1)` under a message promising a
  # `{criterion, met, evidence}` contract it did not check — and
  # `Tasks.Validation` carried the identical blind spot on the document-write
  # path. Two doors, one hole, which is how `%{"text" => "..."}` got into
  # production six times. The rule now lives in ONE place
  # (`Barkpark.Tasks.Validation.criteria_violation/1`) and both doors call it,
  # so the two cannot drift: well-tested duplicate predicates still disagree
  # eventually, and nothing goes red when they do.
  defp eval_criteria(list, _prev) when is_list(list) do
    case Barkpark.Tasks.Validation.criteria_violation(list) do
      nil ->
        warn_unflagged_merge_gates(list)
        :ok

      message ->
        {:halt, "acceptance_criteria: " <> message}
    end
  end

  defp eval_criteria(_other, _prev) do
    {:halt, "acceptance_criteria must be a list of {criterion, met, evidence} maps"}
  end

  # A fresh task (no prior row) with no criteria: warn, never block.
  #
  # THE SAME LESSON `warn_unflagged_merge_gates/1` LEARNED SIX CLAUSES BELOW.
  # The Logger line alone let 163 of 975 rows (16.7%) be born with zero
  # criteria in one week on this lane — its only reader was the server
  # journal, which no task author ever sees. 63 of those closed as done with
  # an EMPTY criteria list, which reads to every completeness audit as fully
  # proven, because 0-of-0 is vacuously complete. `Warnings.put/3` rides the
  # mutate SUCCESS envelope (`warnings: [...]`), which the bp CLI prints to
  # stderr (emitWarnings) and Studio folds into its save flash — so the author
  # is told AT BIRTH, before the claim-time criteria gate or the close-time
  # artifact gate can bite. Collect-only-when-listening: a caller with no open
  # collector drops it.
  #
  # STILL AN ADVISORY, NEVER A HALT. Whether a zero-criteria create should be
  # REFUSED is a separate owner policy call (a hard requirement would have
  # blocked all 163 of those creates); this clause changes the CHANNEL only.
  defp warn_if_create_zero(nil) do
    message =
      "a new task is being saved with zero acceptance_criteria — " <>
        "consider adding at least one measurable criterion (soft warning, save proceeds)"

    Logger.warning("task quality gate: " <> message)
    Barkpark.Content.Warnings.put("zero_acceptance_criteria", message, "warning")

    :ok
  end

  defp warn_if_create_zero(_prev), do: :ok

  # THE MERGE-GATE WORDING NAG. The `MERGE-GATED` text convention and the
  # `merge_gate` criterion flag are two vocabularies, and ONLY THE FLAG IS
  # MACHINE-READABLE: `Tasks.Close.autostamp_merge_gate/6` fires on
  # `merge_gate: true` and cannot see the wording. Measured 2026-08-22 over the
  # published corpus: 2870 criteria are worded as merge-gated and 35 carry the
  # flag — so ~2811 rows are wired to a convention the automation cannot see,
  # and a lead who merges expecting an auto-stamp waits forever. This warns the
  # AUTHOR of a new criterion so the gap stops widening; the existing rows are a
  # separate MIGRATION (`pds-w25-backlog-merge-gate-split`).
  #
  # DELIBERATELY NARROW, AND A MISS IS FREE — read this before "improving" it.
  # It matches ONLY the marker in LEADING position. A census of 1845
  # marker-bearing criteria found 1740 leading, 51 NON-leading that are
  # nonetheless genuine gates ("LEAD-OWNED (merge-gated):", "PR merged to main
  # (LEAD CLOSES THIS …)"), and 54 that merely mention merge-gating — position
  # and prose misclassify in OPPOSITE directions, so no text rule separates them
  # cleanly. That refuted a proposed narrowing of the `bp task stamp` REFUSAL,
  # where a false negative lets a builder fabricate a merge close. Here the
  # asymmetry is reversed and benign: a false negative is one un-nagged author.
  #
  # THEREFORE THIS MUST NEVER BECOME A HALT, and it must never be widened to
  # catch the 105 non-leading cases — widening it would nag ~54 authors whose
  # criterion was never a gate. The flag stays the ONLY machine signal:
  # `autostamp_merge_gate` must NOT be taught to read this wording.
  #
  # AT BIRTH THE SERVER NOW ACTS (task-0ed428e843b83382): `Content.Writer`
  # sets `merge_gate: true` on a leading-marker criterion with no key before
  # this hook runs, so a create never reaches the nag for that case. What is
  # left for the nag is the EDIT that adds such a criterion to an existing
  # row, which the birth flag deliberately does not touch (no backfill).
  # The pattern lives in `Barkpark.Tasks.Criteria.leading_merge_gate_marker?/1`,
  # one home for the nag and the birth flag.

  defp warn_unflagged_merge_gates(list) do
    unflagged =
      list
      |> Enum.with_index()
      |> Enum.filter(fn {entry, _i} ->
        merge_gate_worded?(entry) and not merge_gate_declared?(entry)
      end)
      |> Enum.map(fn {_entry, i} -> i end)

    if unflagged != [] do
      message =
        "acceptance_criteria #{inspect(unflagged)} open with the MERGE-GATED " <>
          "marker but carry no `merge_gate: true` — the close-time autostamp keys on the FLAG, not " <>
          "the wording, so a lead merge will not flip them. The server sets the flag itself " <>
          "only when a task is BORN; on this edit, add \"merge_gate\": true to each " <>
          "gate entry — or \"merge_gate\": false if the criterion merely MENTIONS merge-gating " <>
          "and is not one (either explicit value silences this) (soft warning, save proceeds)"

      # Journal copy (grep-able in prod logs) AND the advisory channel: the
      # Logger line alone let 669 unflagged rows accumulate in silence — its
      # only reader was the server journal, which no task author ever sees.
      # Warnings.put rides the mutate SUCCESS envelope (`warnings: [...]`),
      # which the bp CLI prints to stderr (emitWarnings) and Studio folds into
      # its save flash — so the author is told at the moment of authoring.
      # Collect-only-when-listening: a caller with no open collector drops it.
      Logger.warning("task quality gate: " <> message)
      Barkpark.Content.Warnings.put("merge_gate_unflagged", message, "warning")
    end

    :ok
  end

  defp merge_gate_worded?(entry) do
    case Map.get(entry, "criterion") do
      text when is_binary(text) -> Barkpark.Tasks.Criteria.leading_merge_gate_marker?(text)
      _ -> false
    end
  end

  # THREE STATES, NOT TWO — and the nag must read PRESENCE, not truth.
  #
  # This asked `Map.get(entry, "merge_gate") == true`, which folds an EXPLICIT
  # `merge_gate: false` into the same bucket as an absent key, so the nag kept
  # firing after the author had already answered it. `Criteria.merge_gated?/1`
  # documents `false` as the per-row EXEMPTION DOOR: an author declaring that a
  # marker-worded criterion merely TALKS about merge-gating (65 of 1853 corpus
  # matches). The documented fix for a false positive therefore did not silence
  # the instrument that manufactures them, and the only way to make the nag stop
  # was to write `true` — converting a mention into a lead-only gate that `met`
  # has no un-stamp for. MEASURED 2026-09-20 on task-e12850ea45a3d6a0.
  #
  #   key ABSENT        -> the author has not answered; nag.
  #   `merge_gate` false -> answered "not a gate"; silent.
  #   `merge_gate` true  -> answered "a gate"; silent.
  #
  # `fetch/2` (bottom of this file) exists for exactly this distinction: it
  # returns `:absent` only when the key is missing from the map entirely.
  # Nothing else changes — this widens no wording rule and halts nothing; it
  # only stops nagging an author who has already declared an answer.
  defp merge_gate_declared?(entry), do: fetch(entry, "merge_gate") != :absent

  # String-or-atom key fetch that distinguishes an ABSENT key from a present
  # nil/false value (write paths string-key their attrs; the atom fallback is
  # belt-and-braces for a struct/atom-keyed caller). Returns `:absent` when the
  # key is missing entirely.
  defp fetch(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, v} -> v
      :error -> Map.get(map, safe_atom(key), :absent)
    end
  end

  defp fetch(_map, _key), do: :absent

  defp safe_atom(key) do
    String.to_existing_atom(key)
  rescue
    ArgumentError -> :__quality_gate_nonexistent_key__
  end

  @doc """
  Contributes the Tasks desk group to the Studio Structure pane via the
  plugin desk-item highway (`Barkpark.Plugin.desk_items/1`, collected by
  `Barkpark.Plugins.Registry.collect_desk_items/1` after the host's
  built-in groups — see `Barkpark.Structure.build_desk_items/3`).

  Three entries:

    * a `:document_list` for the `task` type, gated on the `task` schema
      actually existing in the requested dataset — mirroring how the host
      groups gate on `Map.has_key?(schemas, name)`, so a dataset that never
      registered the task schema (e.g. a clean `bp setup` profile on a
      non-production dataset) gets no dead "Tasks" row. The list pane opens
      each task in the regular Studio form editor (`PaneBuilder`'s
      `:plugin_document_list` branch).
    * a `:link` to **Projects** (`/admin/projects`) — the Barkpark Projects
      BOARD (`Barkpark.Plugins.Tasks.Web.BoardLive`). Ungated by schema
      presence: the board reads the task corpus globally, so it is reachable
      from any dataset's desk. `/admin/*` (not `/studio/*`) so the desk-link
      scoper leaves the path intact — the pulse dashboard precedent.
    * a `:link` to **Fleet** (`/admin/fleet`) — the Personal Dev Fleet desk
      tile (`Barkpark.Plugins.Tasks.Web.FleetLive`), a read-only listener
      roster. Ungated by schema presence for the same reason: the roster reads
      the `type:listener` corpus globally (PDF-D19).
  """
  @impl Barkpark.Plugin
  def desk_items(dataset), do: desk_items_for(task_schema_present?(dataset))

  # A workspace-scoped desk build skips the presence probe
  # (task-90c3a512181b8537). The probe is `Content.get_schema/2` with NO
  # workspace: it asks whether ANY workspace has a `task` schema in this
  # dataset. Under a `:workspace_id` scope, `Structure.scope_plugin_nodes/4`
  # already gates the Tasks list on the caller's OWN catalog (`task` is
  # plugin-owned, so the list is kept iff it is in scope). There the probe is
  # redundant and reads other workspaces' rows. So a scoped build emits the
  # list and lets the host gate decide. An unscoped build keeps the probe,
  # because the flat desk reads every tenant by design. With no scope this is
  # exactly `desk_items/1`, so the registry's default-lift fingerprint
  # (`resolver_is_default_lift?/4`) still matches.
  @impl Barkpark.Plugin
  def resolve_desk_items(prev, ctx) do
    items =
      if workspace_scoped?(ctx),
        do: desk_items_for(true),
        else: desk_items(Map.get(ctx, :dataset, "production"))

    prev ++ items
  end

  # Same truthiness test as the host gate (`Keyword.get(opts, :workspace_id)`).
  defp workspace_scoped?(%{scope: scope}) when is_list(scope),
    do: Keyword.get(scope, :workspace_id) not in [nil, false]

  defp workspace_scoped?(_ctx), do: false

  defp desk_items_for(task_schema_present?) do
    # The Barkpark Projects board link — the visual kanban over type:task docs
    # (BoardLive at /admin/projects). Ungated by schema presence: the board
    # reads the task corpus GLOBALLY, so it is reachable from any dataset's desk
    # (the pulse dashboard precedent — a plain `:link` to an `/admin/*` ops
    # path, left untouched by the `/studio/<x>` desk-link scoper). The Tasks
    # document-list below stays schema-gated so a dataset that never registered
    # the task schema gets no dead "Tasks" list — but it keeps the Projects
    # link.
    projects_link = %{type: :link, label: "Projects", path: "/admin/projects", icon: "columns"}

    # The Personal Dev Fleet desk tile — a read-only listener roster at
    # /admin/fleet (Barkpark.Plugins.Tasks.Web.FleetLive). Ungated by schema
    # presence, exactly like the Projects link: the roster reads the
    # type:listener corpus GLOBALLY (PDF-D19), so it is reachable from any
    # dataset's desk. `/admin/*` (not `/studio/*`) so the desk-link scoper leaves
    # the path intact — the pulse dashboard precedent. It vanishes with the whole
    # Tasks plugin (the enablement highway skips a disabled plugin's callbacks).
    fleet_link = %{type: :link, label: "Fleet", path: "/admin/fleet", icon: "activity"}

    task_list =
      if task_schema_present? do
        [%{type: :document_list, label: "Tasks", doc_type: "task", icon: "✅"}]
      else
        []
      end

    task_list ++ [projects_link, fleet_link]
  end

  @doc """
  Plugin-contributed top-menu tab — surfaces **Projects** in the Studio topbar
  next to Structure / Media / API, pointing at the Barkpark Projects board
  (`Barkpark.Plugins.Tasks.Web.BoardLive` at `/admin/projects`). Mirrors the
  OnixEdit "Bokbasen" precedent: a plugin-contributed tab for an `/admin/*`
  ops console — rendered in the chrome, route-enforced by the `:ops` gate
  (`["ops", "admin"]`), and it disappears entirely when the Tasks plugin is
  off (the fresh-install invariant). Active for any path under
  `/admin/projects`. `order: 35` sits it just after the built-in API tab
  (orders 10/20/30) and ahead of the flat admin singletons (tmux 40,
  styleguide 50, Bokbasen 50).
  """
  @impl Barkpark.Plugin
  def top_menu_entries do
    [
      %{
        label: "Projects",
        path: "/admin/projects",
        icon: "columns",
        order: 35,
        active_when: "/admin/projects"
      },
      # The Personal Dev Fleet tile (Barkpark.Plugins.Tasks.Web.FleetLive at
      # /admin/fleet) — the read-only listener roster. `order: 36` sits it right
      # after Projects (35). Same `:ops` route enforcement + fresh-install
      # invariant as Projects: the tab disappears entirely when the Tasks plugin
      # is off. Active for any path under /admin/fleet.
      %{
        label: "Fleet",
        path: "/admin/fleet",
        icon: "activity",
        order: 36,
        active_when: "/admin/fleet"
      }
    ]
  end

  # Failure-safe schema probe. The rescue/catch matters beyond defensive
  # style: the Registry's `resolver_is_default_lift?/4` fingerprint RUNS
  # `desk_items("production")` once at registration time — a context with
  # no DB sandbox ownership (tests) and possibly no Repo yet (boot). A
  # raise there would mis-fingerprint the default resolver as an author
  # override and log a spurious "defines both" warning on every
  # registration. No schema reachable → no desk entry, never a crash.
  defp task_schema_present?(dataset) do
    match?({:ok, _}, Barkpark.Content.get_schema("task", dataset))
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  @doc """
  Plugin-contributed supervision children: one start-only boot check.

  Resolves `Barkpark.Tasks.Judge.endpoint/0` once at boot
  (task-6325dacb0e233d75), the plugin-side half of the gh-9531 FAIL-CLOSED
  contract: a configured-but-malformed `ANTHROPIC_API_URL` refuses the node
  instead of surfacing as a dedup judge that quietly never runs (the judge
  fails OPEN by design, so nothing else would ever report it).

  It lives HERE, not in `application.ex`, for the reason
  `Barkpark.Plugins.OnixEdit.register_workers/1` gives: the host must not name
  a removable plugin on a path that runs while it is disabled (`Barkpark.Plugin`
  §Fresh-install invariant). With Tasks disabled this callback never runs.
  The child starts under `Barkpark.Plugins.Supervisor`, which precedes
  `BarkparkWeb.Endpoint`, so a malformed value still refuses the node before
  it listens.
  """
  @impl Barkpark.Plugin
  def register_workers(_ctx) do
    [
      %{
        id: :tasks_judge_endpoint_boot_check,
        start: {__MODULE__, :start_judge_endpoint_check, []},
        restart: :temporary
      }
    ]
  end

  @doc """
  Boot-time resolution of the judge endpoint — the child started by
  `register_workers/1`. Returns `:ignore` on success so no process lingers;
  `Judge.endpoint/0` RAISES on a malformed value, and a raising child start
  takes the supervisor, and with it `Barkpark.Application.start/2`, down.
  """
  @spec start_judge_endpoint_check() :: :ignore
  def start_judge_endpoint_check do
    _ = Barkpark.Tasks.Judge.endpoint()
    :ignore
  end

  @doc """
  Contributes the two task Oban cron entries, moved verbatim from
  `config/config.exs`:

    * `{"* * * * *", Barkpark.Tasks.TtlSweeper}` — W7-05 TTL sweep, runs every
      minute (the finest Oban.Cron granularity; sub-minute cadence is
      intentionally not supported).
    * `{"0 */6 * * *", Barkpark.Tasks.Compactor}` — W7-06 task-document
      compaction, every six hours (coarser than the TTL sweep because
      compaction is batch storage maintenance, not real-time crash recovery; a
      per-task advisory lock serializes it with claim/close/sweep).

  Collected at boot by `Barkpark.Plugins.Registry.collect_oban_crontab/0` and
  appended to the host's `Oban.Plugins.Cron` `:crontab` (C4-1 boot merge).
  """
  @impl Barkpark.Plugin
  def oban_crontab do
    [
      {"* * * * *", Barkpark.Tasks.TtlSweeper},
      {"0 */6 * * *", Barkpark.Tasks.Compactor}
    ]
  end

  @doc """
  The fourteen `/v1/tasks` endpoints the `bp task` CLI consumes, mirroring —
  order-preserving — the `scope "/v1/tasks"` block this replaced in `router.ex`
  (C4-3b), plus later verb additions (stamp, pulse, events). Every spec carries
  `auth: :token_root`, so the dormant host-level
  `scope "/v1", BarkparkWeb do … plugin_routes(scope: :token_root)` wrapper
  mounts them at `/v1/tasks/*` behind the `[:api, :require_token]` pipeline
  (authenticated bearer, NOT admin — claim/close are workflow ops, not document
  mutations; their atomicity lives in `Tasks.claim/2` + `Tasks.close/3`).

  Static routes are declared BEFORE the `/:doc_id` catchall so an empty path
  doesn't match as `:doc_id = ""` — the documented Phoenix static/dynamic
  disambiguation idiom. The `TasksController` stays in core; this plugin owns
  only the route declarations.
  """
  @impl Barkpark.Plugin
  def register_routes(_ctx) do
    [
      {:get, "/tasks", BarkparkWeb.TasksController, :index, auth: :token_root},
      {:get, "/tasks/ready", BarkparkWeb.TasksController, :ready, auth: :token_root},
      # prime must mount BEFORE /tasks/:doc_id or it resolves as a doc id.
      {:get, "/tasks/prime", BarkparkWeb.TasksController, :prime, auth: :token_root},
      # events (the keyset task-events feed) must ALSO mount BEFORE
      # /tasks/:doc_id — same precedent as prime, or `/v1/tasks/events` resolves
      # as `:doc_id = "events"`.
      {:get, "/tasks/events", BarkparkWeb.TasksController, :events, auth: :token_root},
      {:post, "/tasks/claim", BarkparkWeb.TasksController, :claim, auth: :token_root},
      {:post, "/tasks/edges", BarkparkWeb.TasksController, :add_edge, auth: :token_root},
      {:delete, "/tasks/edges", BarkparkWeb.TasksController, :remove_edge, auth: :token_root},
      {:get, "/tasks/:doc_id", BarkparkWeb.TasksController, :show, auth: :token_root},
      {:get, "/tasks/:doc_id/edges", BarkparkWeb.TasksController, :edges, auth: :token_root},
      {:post, "/tasks/:doc_id/claim", BarkparkWeb.TasksController, :claim_by_id,
       auth: :token_root},
      {:post, "/tasks/:doc_id/close", BarkparkWeb.TasksController, :close, auth: :token_root},
      {:post, "/tasks/:doc_id/release", BarkparkWeb.TasksController, :release, auth: :token_root},
      {:post, "/tasks/:doc_id/stamp", BarkparkWeb.TasksController, :stamp, auth: :token_root},
      {:post, "/tasks/:doc_id/pulse", BarkparkWeb.TasksController, :pulse, auth: :token_root},
      {:post, "/tasks/:doc_id/landed", BarkparkWeb.TasksController, :landed, auth: :token_root},
      # THE BACK-LINK MARK (task-29781d0921e5a885): :doc_id is the PRIMARY row
      # the PR's one `Task:` trailer credited; the body's `Discharges:` lines
      # name the SIBLING rows the same merge may also have satisfied, and each
      # gets a readable mark that CANNOT set met. See Tasks.Discharge.
      {:post, "/tasks/:doc_id/discharges", BarkparkWeb.TasksController, :discharges,
       auth: :token_root},
      # The NON-HOLDER lease extension: CI buys grace for a row its open PR
      # names, without holding (or disturbing) the claim. See Tasks.Renew.
      {:post, "/tasks/:doc_id/renew", BarkparkWeb.TasksController, :renew, auth: :token_root},
      {:post, "/tasks/:doc_id/labels", BarkparkWeb.TasksController, :relabel, auth: :token_root},
      {:post, "/tasks/:doc_id/papers", BarkparkWeb.TasksController, :papers, auth: :token_root},
      {:post, "/tasks/:doc_id/sessions", BarkparkWeb.TasksController, :sessions,
       auth: :token_root},
      {:post, "/tasks/:doc_id/move", BarkparkWeb.TasksController, :move, auth: :token_root},
      {:post, "/tasks/:doc_id/stage", BarkparkWeb.TasksController, :stage, auth: :token_root},
      # Personal Dev Fleet presence (Wave A) — literal paths mount at
      # /v1/fleet/* on the same :token_root bucket (the flat /v1/tasks family;
      # AssignDefaultScope resolves scope — PDF-D19). Presence VOCABULARY, not
      # an order protocol: beat writes the listener row, roster reads it.
      {:post, "/fleet/beat", BarkparkWeb.TasksController, :fleet_beat, auth: :token_root},
      {:get, "/fleet/roster", BarkparkWeb.TasksController, :fleet_roster, auth: :token_root},
      # Barkpark Projects — the native task BOARD (read-only :ops LiveView),
      # mounted at /admin/projects (the :ops bucket). /admin (not /studio) so
      # the desk-link scoper leaves the path intact — see desk_items/1 and the
      # pulse dashboard precedent. This is the GUI realization of the task
      # design-language spec; the tasks plugin owns type:task, so the board
      # belongs in its namespace.
      {:live, "/projects", Barkpark.Plugins.Tasks.Web.BoardLive, :index, auth: :ops},
      # The Tasks list beside the board (search, filters, paging); same gate.
      {:live, "/projects/list", Barkpark.Plugins.Tasks.Web.ListLive, :index, auth: :ops},
      # Personal Dev Fleet desk tile — the read-only listener ROSTER
      # (Barkpark.Plugins.Tasks.Web.FleetLive), mounted at /admin/fleet (the
      # :ops bucket, admin-gated). Reads the flat global-per-dataset roster
      # (PDF-D19), 5s poll, no PubSub. /admin (not /studio) so the desk-link
      # scoper leaves the path intact — the Projects precedent above. The tasks
      # plugin owns type:listener presence, so the tile lives in its namespace.
      {:live, "/fleet", Barkpark.Plugins.Tasks.Web.FleetLive, :index, auth: :ops}
      # NOTE: the content-graph reads (/graph/orphans, /graph/dangling,
      # /graph/:id) are NO LONGER declared here. They moved to CORE
      # (router.ex `scope "/v1" … get("/graph/…")`) because the graph roots on
      # ANY content doc, not just tasks — so they must survive the
      # `config :barkpark, :plugins, []` kill switch (fresh-install invariant).
    ]
  end

  # The command-level `views` descriptor for the two task commands that support
  # the brief/full projection (wave axi-brief-views): `task.ready` and
  # `task.prime`. Emitted only under `?views=1`.
  #
  # DECLARED HERE, deliberately — this used to call the capabilities plugin's
  # `agent_views_descriptor/0`, which bought a plugin→core `tasks→capabilities`
  # architecture edge (the cqv8 boundary gate named it) for a four-key
  # constant. The shared CALL was never the guarantee it was documented to be:
  # a plugin can only reach a core module, so the core `search.query`
  # descriptor could never have been pinned by it either.
  #
  # What actually pins `task.ready` / `task.prime` / `search.query` to the
  # byte-identical shape is the WIRE-level contract test —
  # test/barkpark_web/contract/capabilities_manifest_test.exs, describe
  # "command-level `views` descriptor", `@frozen_views` — which asserts all
  # three against a frozen literal over the real `?views=1` response. Edit this
  # map without editing that one and the test reds, whatever module the map
  # lives in. Keep them in step.
  @agent_views %{
    "supported" => ["brief", "full"],
    "default" => "full",
    "default_for_agents" => "brief"
  }

  @doc """
  The CLI verbs Tasks contributes to the `/v1/capabilities` manifest (M3),
  moved verbatim from `Barkpark.Plugins.Capabilities`'s core verb registry (the
  C4 plugin lift — task is no longer a core noun). Each command is grounded in a
  `/v1/tasks` route that `register_routes/1` ABOVE actually mounts; the
  verb/method/path/auth_tier/args/flags are byte-identical to the former core
  definitions — only the provenance changes (the capabilities controller now
  stamps `source: "plugin:tasks"` instead of `"core"`).

  Thirteen verbs over thirteen routes. The GET verbs are `auth_tier: "read"`;
  every POST verb is `auth_tier: "write"` because the `/v1/tasks` scope is
  `:api + :require_token + RequireWriteForMutation` — a bearer alone is enough
  to READ the ledger, and a write-capable permission is required to move it.
  The tier used to read `"read"` across the board, which made the manifest an
  accurate description of a surface that should not have existed: a read-only
  token really could claim, stamp and close (task-a87a3346b8ff736a). NOT admin,
  either way — these are bearer-gated workflow ops, not document mutations:

    * `ls` — `GET /v1/tasks` (paginated). READ, table.
    * `ready` — `GET /v1/tasks/ready` (paginated). READ, table.
    * `events` — `GET /v1/tasks/events?since=<id>` (keyset replay over
      `mutation_events`, id-ASC; the response carries the next `cursor` +
      `has_more`). Takes an OPTIONAL positional `<doc_id>` that rides as
      `?doc_id=` and narrows the replay to ONE task's history — the per-row
      audit view. READ, json.
    * `get` — `GET /v1/tasks/:doc_id`. READ, table.
    * `claim` — `POST /v1/tasks/:doc_id/claim`. WRITES, minimal receipt.
    * `close` — `POST /v1/tasks/:doc_id/close`. WRITES, minimal receipt.
    * `release` — `POST /v1/tasks/:doc_id/release`. WRITES, minimal receipt.
    * `stamp` — `POST /v1/tasks/:doc_id/stamp` (criterion-level mid-claim
      evidence, expressive-agent-loops D8). WRITES, minimal receipt.
    * `next` — `POST /v1/tasks/claim` (queue-based: atomically hand me the next
      ready task in priority order). WRITES, minimal receipt. Returns
      `{"ok":false,"reason":"no_ready"}` with HTTP 200 when the queue is empty —
      a valid outcome, not an error.
    * `move` — `POST /v1/tasks/:doc_id/move` (rail-l3 re-parent). WRITES, minimal
      receipt.
    * `pulse` — `POST /v1/tasks/:doc_id/pulse` (now-line heartbeat + lease
      renewal, one atomic write; no epoch arg — pulse survives fences). WRITES,
      minimal receipt.
    * `unblock` — `DELETE /v1/tasks/edges` (remove a `blocks` edge). WRITES,
      minimal receipt.
    * `stage` — `POST /v1/tasks/:doc_id/stage` (sanctioned thought-state
      transition: considering | researching | open — enforces the Transitions
      legality table, writes/clears content.engagement, no epoch fence). WRITES,
      minimal receipt.

  Plus the `fleet` noun (Personal Dev Fleet presence, Wave A):

    * `roster` — `GET /v1/fleet/roster`. READ, table (the `documents` envelope
      key — PDF-D21).
    * `beat` — `POST /v1/fleet/beat`. WRITES, minimal receipt (zero-row atomic
      heartbeat — PDF-D17).
  """
  @impl Barkpark.Plugin
  def cli_commands do
    [
      %{
        id: "task.ls",
        noun: "task",
        verb: "ls",
        summary: "List tasks in the queue.",
        http: %{method: "GET", path_template: "/v1/tasks"},
        auth_tier: "read",
        args: [],
        flags: [
          # default MUST match the server's actual page size (tasks_controller
          # do_index: Params.parse_limit(params["limit"], 100, 1000)). It was
          # born as 50 — false from day one — and the CLI reads this field to
          # calibrate its "page may be truncated" warning (internal/cli/run.go
          # defaultPageLimit), so every `bp task ls` over a >=50-row corpus
          # printed a false "more may be available" even when the server had
          # returned everything.
          #
          # NOW 100, tracking the index default down from 1000
          # (task-e2f5ecca0be9a6d1). Note that this field is NEVER SENT: run.go
          # applyQuery adds `?limit=` only when `g.limitSet`, so a bare
          # `bp task ls` transmits no limit and the server's own default is what
          # bounds the page. Its ONE job is calibrating defaultPageLimit — which
          # is why leaving it at 1000 would have been the quiet half of this
          # defect: the server would page at 100 and the CLI, comparing 100 rows
          # against a believed limit of 1000, would conclude the page was
          # complete and say nothing. A wrong number here does not truncate
          # anything; it makes a truncation UNANNOUNCED, which is worse.
          %{name: "limit", type: "int", summary: "Max tasks to return.", default: 100},
          %{name: "offset", type: "int", summary: "Task-index row offset.", default: 0},
          # bl-api-tasks-stable-cursor. DECLARED here because a paging model a
          # client cannot discover is a paging model nobody uses: the manifest
          # IS how `bp` and every generated SDK learn the route's affordances,
          # and this one exists precisely so a reader can tell a CLOSED task
          # from one that rotated out of the 1000-row window. Send `?cursor=`
          # empty for page one; the response's `page.next_cursor` (present only
          # when you asked) is the token for the next. Not combinable with
          # `offset` — the server 400s rather than guess which one you meant.
          %{
            name: "cursor",
            type: "string",
            summary:
              "Keyset page cursor over (updated_at, id) — pass empty for page 1, " <>
                "then echo page.next_cursor. Walks past the 1000-row limit cap, " <>
                "so a missing task means closed/absent, not rotated out. Not with offset."
          },
          # gr-bl-close-time-audit-vacuous-green. THE PARENT-SCOPED LISTING,
          # DECLARED. The route has honoured a flat `?parent=` (and its
          # `parent_id` alias) since task-233cb8a1d033c738 — but the CLI
          # declared only limit/offset/cursor, so `bp task ls --parent <epic>`
          # answered `unknown flag --parent for task ls` and the ONLY
          # discoverable parent-scoped read was `bp task get <epic>`, whose
          # `children[]` rail carried no close-time field at all. An operator
          # asking "which children closed in this window?" therefore ran the
          # discoverable command and got a silent zero.
          #
          # Nothing in Go changes: `applyQuery` forwards one query key per
          # DECLARED string flag, so declaring it here IS the wiring, and the
          # rows come back through the index renderer that already carries
          # `updated_at` on both the full and the brief card. That is the whole
          # point of naming it — the answerable route is now the one the help
          # text shows, and `--view=brief` makes it {doc_id, title, priority,
          # assignee, parent_id, updated_at} per row.
          %{
            name: "parent",
            type: "string",
            summary:
              "Narrow the page to the DIRECT children of this parent task id " <>
                "(`parent_id` is an accepted alias server-side). Each row is " <>
                "the full card, claim, assignee and content included. " <>
                "`bp task get <parent>` lists the same children as summaries " <>
                "of at most seven keys (updated_at, the close-time field, " <>
                "included; no claim, assignee or content). Both omit " <>
                "criteria_progress on a row with no criteria."
          }
        ],
        writes: false,
        batch: false,
        paginated: true,
        dry_run: false,
        default_output: "table",
        scoped_prefix: nil
      },
      %{
        id: "task.ready",
        noun: "task",
        verb: "ready",
        # WHAT `ready` RETURNS, said out loud (task tgw10-bl-drafts-in-ready-pool).
        # The old summary — "List executable, unblocked tasks" — was wrong twice.
        # (a) `blocked` IS claimable: Tasks.Validation.claimable_statuses/0 is
        #     ~w(open blocked) by DECISION (spd-b24) — blocking is advisory
        #     metadata; the blocks-edge and content.dependencies gates are what
        #     actually hold work back. So a lifecycle-`blocked` row in the queue
        #     is the design, not a leak.
        # (b) `ready` carries NO documents.status predicate, so an UNPAIRED
        #     `drafts.<id>` row is admitted as itself. That too is deliberate:
        #     `bp task create` lands a draft by default, and excluding drafts
        #     would hide every unpublished task from the queue agents claim from.
        #     Only a draft whose published twin exists in the same scope is
        #     collapsed away (Tasks.Queue axis 3, published-wins).
        # The pin in cli_commands_manifest_test.exs holds this sentence.
        summary:
          "List claimable tasks: lifecycle open or blocked (blocked is claimable by design), " <>
            "dependencies and queue gate cleared, published or unpaired draft, " <>
            "twin-collapsed to the published row — priority order by default. " <>
            "DATASET SCOPE: with no --dataset the page spans EVERY dataset in the caller's " <>
            "workspace/project scope and page.datasets says which; --dataset narrows it. " <>
            "A doc_id living in more than one dataset of that scope is WITHHELD and listed " <>
            "once in page.dataset_ambiguous — the queue will not pick a dataset you did not " <>
            "name (Barkpark.Tasks.TwinResolver rule 3); name one to get the row.",
        http: %{method: "GET", path_template: "/v1/tasks/ready"},
        auth_tier: "read",
        args: [],
        flags: [
          %{name: "limit", type: "int", summary: "Max tasks to return.", default: 50},
          %{name: "offset", type: "int", summary: "Ready-queue row offset.", default: 0},
          # The ENDPOINT knob, declared (task-0084e191d406de96). `?dataset=` is
          # honoured by `TasksController.ready/2` as of this row; declaring it
          # here is what makes the CLI's own forward a three-line change rather
          # than a special case, because `-d/--dataset` is a GLOBAL value flag —
          # `parseGlobals` consumes it wherever it appears, so `flags["dataset"]`
          # is never populated and `applyQuery` cannot forward it from the flag
          # loop (internal/cli/run.go, the same trap documented there for
          # limit/offset). Until that Go forward lands, `bp task ready --dataset`
          # still sends no `?dataset=`; the HTTP route honours it either way.
          %{
            name: "dataset",
            type: "string",
            summary:
              "Narrow the ready page to ONE dataset. Absent: every dataset in the " <>
                "caller's workspace/project scope (page.datasets says which)."
          },
          %{
            name: "order",
            type: "string",
            summary:
              "Optional closure_nearest campaign order: fewest unmet criteria, then oldest, then logical task id."
          }
        ],
        writes: false,
        batch: false,
        paginated: true,
        dry_run: false,
        default_output: "table",
        # Supports the brief/full projection (wave axi-brief-views): agents get
        # a token-thrifty card list by default, humans the full envelope.
        # Emitted only under ?views=1 — Capabilities.maybe_gate_views strips it
        # otherwise, so the default wire shape is byte-identical to today.
        views: @agent_views,
        scoped_prefix: nil
      },
      %{
        id: "task.prime",
        noun: "task",
        verb: "prime",
        summary:
          "One-call agent rehydration: my in-progress claims, the ready head, recent events, lifecycle counts.",
        http: %{method: "GET", path_template: "/v1/tasks/prime"},
        auth_tier: "read",
        args: [],
        flags: [
          %{
            name: "worker",
            type: "string",
            summary: "Narrow in_progress to this worker's claims."
          },
          %{
            name: "limit",
            type: "int",
            summary: "Ready-head and event-window size.",
            default: 10
          },
          %{
            name: "order",
            type: "string",
            summary:
              "Optional closure_nearest order for the ready head; compatibility order remains the default."
          }
        ],
        writes: false,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "json",
        # Supports the brief/full projection (wave axi-brief-views): the brief
        # prime response is the ≤5 KB resume card an agent gets by default.
        # Emitted only under ?views=1 (Capabilities.maybe_gate_views).
        views: @agent_views,
        scoped_prefix: nil
      },
      %{
        id: "task.events",
        noun: "task",
        verb: "events",
        summary:
          "Replay task events since a cursor — a keyset stream over mutation_events, id-ASC. Pass --since <id> (the last event id you saw); the response carries the next `cursor` + `has_more`. The one poll feed every surface reads; omit --since to replay from the start.",
        http: %{method: "GET", path_template: "/v1/tasks/events"},
        auth_tier: "read",
        # OPTIONAL positional (tlv-bl-events-actor-attribution). The template
        # has no `:doc_id` placeholder, so the CLI's arg binder routes it to the
        # query string on this read — `bp task events <id>` IS
        # `GET /v1/tasks/events?doc_id=<id>`. Before it, the command declared
        # ZERO args and any positional was refused ("too many arguments for
        # task events"), so a per-row audit had to replay the whole backlog.
        args: [
          %{
            name: "doc_id",
            required: false,
            type: "string",
            summary:
              "Narrow the replay to ONE task's events, oldest-first. Optional — omit for the global feed. This is the per-row audit view: `bp task events <id> --payload` answers 'who claimed and closed this row, on which epoch, when' from `payload.actor` without reading the (mutable) live claim map off the document. Composes with --since, so `--since <cursor> <id>` is a per-row tail."
          }
        ],
        flags: [
          %{
            name: "since",
            type: "int",
            summary:
              "Resume cursor: return only events whose id is greater than this (the last event id you saw). Omit to replay from the start of the backlog.",
            default: 0
          },
          %{
            name: "limit",
            type: "int",
            summary: "Max events to return per call (1–500).",
            default: 500
          },
          %{
            name: "dataset",
            type: "string",
            summary: "Dataset to read task events from (defaults to production)."
          },
          %{
            name: "payload",
            type: "bool",
            summary:
              "Carry each event's typed payload under `payload`. THE ATTRIBUTION CHANNEL: a `task.claimed` / `task.closed` event's `payload.actor` is `{worker, epoch}` — the identity the CAS fenced on — so close provenance is reconstructable from the feed alone (`task.closed` also carries `payload.closed_by`). THE RECOVERY CHANNEL for a clobbered note: a `task.staged` event's `payload.staged.superseded_note` is the disposition_reason that stage displaced, and `payload.staged.note` the one it wrote. Off by default — two free-text notes ride in one stamp and a page is 500 events, so every poller that does not ask keeps the lean body it always got."
          }
        ],
        writes: false,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "json",
        scoped_prefix: nil
      },
      %{
        id: "task.get",
        noun: "task",
        verb: "get",
        summary: "Fetch one task by id.",
        http: %{method: "GET", path_template: "/v1/tasks/:doc_id"},
        auth_tier: "read",
        args: [
          %{name: "doc_id", required: true, type: "string", summary: "Task document id."}
        ],
        flags: [],
        writes: false,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "table",
        scoped_prefix: nil
      },
      %{
        id: "task.claim",
        noun: "task",
        verb: "claim",
        summary: "Claim a ready task by id.",
        http: %{method: "POST", path_template: "/v1/tasks/:doc_id/claim"},
        auth_tier: "write",
        args: [
          %{
            name: "doc_id",
            required: true,
            type: "string",
            summary: "Task document id to claim."
          },
          %{
            name: "worker_id",
            required: true,
            type: "string",
            summary: "Worker identity claiming the task."
          }
        ],
        flags: [
          %{
            name: "resources",
            type: "string",
            summary:
              "Comma-separated resource strings (e.g. file paths) to fence while this claim is live; 409 resource_conflict if another live claim holds any."
          },
          %{
            name: "observed_rail_rev",
            type: "string",
            summary:
              "The rail_rev (rail ETag) you last observed for this task's parent rail. When it differs from the current rail_rev the response carries a rail_changed notice — advisory, never a gate."
          },
          %{
            name: "set",
            type: "string",
            repeatable: true,
            summary:
              "Extra claim-body fields as key=value (key:=json for typed). THE CRITERIA GATE " <>
                "(task-9554c64bf51a0f81): a claim of a kind:task row stating ZERO acceptance " <>
                "criteria is REFUSED — criteria_unstated — because a row with none can only ever " <>
                "be attested by artifact, and criteria written after the work describe it instead " <>
                "of shaping it. Containers (a decision/goal label, a non-task kind, a row WITH " <>
                "children) are EXEMPT by name, so label a container rather than overriding it. The " <>
                "way through is --set criteria_unstated_override=\"<why this row needs none>\", " <>
                "which lands on the record: the trimmed reason is STORED as " <>
                "claim.criteria_unstated_override on the claimed row and survives pulse and " <>
                "close, while a claim that did not need the override carries no such key. A " <>
                "blank or whitespace-only reason is NOT an override. It needs an admin token (403 override_requires_admin). " <>
                "This is the flag the refusal's own remedy line names, so that remedy is runnable " <>
                "as printed."
          }
        ],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      },
      %{
        id: "task.close",
        noun: "task",
        verb: "close",
        summary:
          "Close a claimed task by id; --set 'criteria:=[…]' updates acceptance criteria in the same atomic write (omitted evidence preserves the stored value; evidence:\"\" clears it). By default fences on a claim-time work digest: if the task's brief (title/description/acceptance_criteria) changed under your claim, the close 409s doc_changed_since_claim and the response names current_rev + changed_fields. To recover: re-read the task, reconcile those changed fields, then close with that current_rev via --set observed_rev=<current_rev> (strict full-rev CAS, bypasses the digest fence). A plain re-read is NOT enough — a same-worker re-read preserves the claim-time work digest, so closing again without observed_rev repeats the same 409. Five honesty gates can also refuse: a done close over unmet acceptance criteria (409 criteria_unmet), a close by a non-holder (409 not_holder), a done/cancelled close of a gh-<num> row born from an outsider's GitHub issue whose ack_gate criterion is unmet (409 acknowledgement_unposted), and a done close of a kind:task row with ZERO acceptance criteria whose reason names no PR+sha and pastes no run (409 close_reason_needs_artifact), and a cancelled close whose reason is absent, empty or whitespace-only (409 cancel_reason_required — a cancel is exempt by name from every other gate, so its reason is its whole record; there is no override, the fix is to pass the reason). The first four each carry a loud on-the-record --set override (criteria_override / holder_override / ack_override / close_reason_override), and none of them discharges another; see the set flag.",
        http: %{method: "POST", path_template: "/v1/tasks/:doc_id/close"},
        auth_tier: "write",
        args: [
          %{
            name: "doc_id",
            required: true,
            type: "string",
            summary: "Task document id to close."
          },
          %{
            name: "worker_id",
            required: true,
            type: "string",
            summary: "Worker identity that holds the claim."
          },
          %{
            name: "observed_epoch",
            required: true,
            type: "int",
            summary:
              "The CURRENT claim epoch — NOT necessarily the one returned at claim time: every `bp task pulse` ADVANCES it, so a stored claim-time epoch is stale after the first heartbeat. Re-read it from the pulse receipt, or with `bp task get <id>` -> .doc.claim.epoch. Optimistic concurrency guard; a stale value is refused 409 fenced_off."
          },
          %{
            name: "lifecycle_status",
            required: false,
            type: "string",
            summary: "done | cancelled | blocked (defaults to done when omitted)."
          },
          %{
            name: "reason",
            required: false,
            type: "string",
            summary: "One-line close rationale, persisted as content.close_reason."
          }
        ],
        flags: [
          %{
            name: "set",
            type: "string",
            repeatable: true,
            summary:
              "Extra close-body fields as key=value (key:=json for typed). The expectation " <>
                "close-out (task-proves-paper): --set 'criteria:=[{\"index\":0,\"met\":true," <>
                "\"evidence\":\"PR #1234\",\"criterion\":\"<the criterion's exact stored wording>\"}]' " <>
                "flips acceptance_criteria met/evidence atomically " <>
                "with the close (same rev CAS — no separate racing mutation). \"criterion\" is " <>
                "REQUIRED on every entry with met=true: the 0-based index alone is unverifiable, so an " <>
                "unguarded met-flip is REJECTED (409 criterion_text_required) rather than silently " <>
                "flipping a neighbouring criterion, and a text that does not match the row at that index " <>
                "is REJECTED too (409 criteria_mismatch). An entry with met=false needs no text. Optional " <>
                "evidence is presence-sensitive: omit the key to preserve stored evidence, or " <>
                "send evidence:\"\" to clear it. THE RUBRIC SHAPE (no index): an entry may instead " <>
                "name its row by wording alone — --set 'criteria:=[{\"criterion\":\"<the exact stored " <>
                "wording>\",\"met\":true,\"evidence\":\"PR #1234\"}]' — which is the row exactly as " <>
                "`bp task get <id>` prints it, so you can flip the rubric you just read without " <>
                "reconstructing 0-based indices. The server resolves it by EXACT text match inside the " <>
                "same close write; the text is its own guard. It must hit exactly one row: no match is " <>
                "REJECTED (409 criterion_not_found), two or more rows sharing that wording are REJECTED " <>
                "(409 criterion_ambiguous — use the indexed shape for those). A text-keyed entry with " <>
                "met=true REQUIRES non-empty evidence (400) — the indexed shape pays for a met-flip with " <>
                "its text guard, and a rubric row read back from the task already carries its evidence. " <>
                "ONE SHAPE PER COMMAND: mixing indexed and text-keyed entries in the same criteria list " <>
                "is REJECTED (400). An entry carrying BOTH index and criterion is the indexed shape with " <>
                "its guard, not a mix. THE CRITERIA GATE (close honesty, PDS-D289): a " <>
                "done close over unmet acceptance criteria is REFUSED — 409 criteria_unmet, naming " <>
                "the 0-based unmet indices. Unmet is measured on the task AS STORED (criteria " <>
                "flipped in this very close command do not count), and a criterion the merge-gate " <>
                "autostamp is about to prove on its own authority (an explicit merge_gate:true " <>
                "marker plus a landed digest riding this close) is deducted before the count. The " <>
                "way through is --set criteria_override=\"<why it is done anyway>\": the close " <>
                "lands ON THE RECORD as close_override.criteria (actor + unmet rows + reason) and " <>
                "the unmet criteria stay met=false — an override never flips them. cancelled and " <>
                "blocked closes are EXEMPT by name (abandoning acceptance criteria is what " <>
                "cancelling means). THE HOLDER GATE (PDS-D288): a close by a worker other than " <>
                "the claim's holder is REFUSED — 409 not_holder — unless it carries --set " <>
                "holder_override=\"<why you are closing someone else's claim>\", recorded as " <>
                "close_override.holder. THE ACKNOWLEDGEMENT GATE (the reporter loop): a done or " <>
                "cancelled close of a gh-<num> row born from an OUTSIDER's GitHub issue is " <>
                "REFUSED — 409 acknowledgement_unposted — while its ack_gate criterion is unmet. " <>
                "The reporter is outside this ledger and the issue is the only surface they can " <>
                "see; post the outcome there, then stamp the criterion with the comment URL. The " <>
                "way through is --set ack_override=\"<why the reporter is not being told>\", " <>
                "recorded as close_override.acknowledgement. criteria_override does NOT discharge " <>
                "it, and blocked closes are EXEMPT by name (cancelled deliberately is not — a " <>
                "cancel is when silence hurts most). THE CLOSE ARTIFACT GATE (PDS-D291): a done " <>
                "close of a kind:task row carrying ZERO acceptance criteria is REFUSED — 409 " <>
                "close_reason_needs_artifact — unless the reason names a PR number AND a 7-40 hex " <>
                "sha, or pastes a run (a ``` fence or a line starting with \"$ \"). D289 above " <>
                "measures the criteria a row HAS, so on a row with none it is vacuously satisfied " <>
                "and a bare prose reason used to close done unchallenged. A landed digest naming " <>
                "both a PR and a commit counts as the artifact. Goals and decisions (kind other " <>
                "than task, a decision/goal label segment, or a row WITH children) are EXEMPT by " <>
                "name, as are cancelled and blocked closes. The way through is --set " <>
                "close_reason_override=\"<why it is done with no artifact>\", recorded as " <>
                "close_override.close_reason; criteria_override does NOT discharge it. " <>
                "THE CANCEL REASON GATE (task-650d7844d8fe7199): a cancelled close whose reason " <>
                "is absent, empty or whitespace-only is REFUSED — 409 cancel_reason_required. " <>
                "Every gate above EXEMPTS cancelled by name, which is right on its own and wrong " <>
                "in combination: for a cancel the reason is not one record among several, it is " <>
                "the ENTIRE record of why the work stopped. There is NO override and no default " <>
                "reason is invented — the fix is to pass the reason as the fifth positional. " <>
                "done and blocked closes are EXEMPT by name. " <>
                "A blank reason is NOT an override for any of " <>
                "the four keys, and every override needs an admin token (403 override_requires_admin). " <>
                "--set observed_rev=<rev> pins the strict full-rev CAS and BYPASSES the default " <>
                "work-digest fence (use when you intend to close against the exact rev you read)."
          },
          %{
            name: "observed_rail_rev",
            type: "string",
            summary:
              "The rail_rev (rail ETag) you last observed for this task's parent rail. When it differs from the current rail_rev the response carries a rail_changed notice — advisory, never a gate."
          }
        ],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      },
      %{
        id: "task.release",
        noun: "task",
        verb: "release",
        summary: "Release a held task claim without waiting for its lease to expire.",
        http: %{method: "POST", path_template: "/v1/tasks/:doc_id/release"},
        auth_tier: "write",
        args: [
          %{
            name: "doc_id",
            required: true,
            type: "string",
            summary: "Task document id to release."
          },
          %{
            name: "worker_id",
            required: true,
            type: "string",
            summary: "Worker identity that holds the claim."
          },
          %{
            name: "observed_epoch",
            required: true,
            type: "int",
            summary:
              "The CURRENT claim epoch — NOT necessarily the one returned at claim time: every `bp task pulse` ADVANCES it, so a stored claim-time epoch is stale after the first heartbeat. Re-read it from the pulse receipt, or with `bp task get <id>` -> .doc.claim.epoch. Optimistic concurrency guard; a stale value is refused 409 fenced_off."
          }
        ],
        flags: [],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      },
      %{
        id: "task.landed",
        noun: "task",
        verb: "landed",
        summary:
          "Record that this task's work LANDED — a commit, a PR number, a sentence — WITHOUT holding its claim. " <>
            "This is the verb CI can actually call: there is no worker_id and no observed_epoch, because a " <>
            "push-to-main workflow holds neither, which is exactly why `bp task stamp` refuses it (409 not_holder) " <>
            "and why `bp task close` is not CI's to call. --commit/--pr/--note/--files are UNIONED into content.landed, so " <>
            "a second landing accumulates a second commit instead of replacing the first, and a close's own land " <>
            "digest is never clobbered (one merge rule, shared with close). " <>
            "--criterion N (ZERO-BASED — the first criterion is 0) additionally flips ONE acceptance criterion to " <>
            "met=true with --note as its evidence, and ONLY when that row is MERGE-SHAPED: it carries " <>
            "\"merge_gate\": true, or its wording says MERGE-GATED / MERGE GATE / PR merged / merged to main. " <>
            "Any other index is refused (409 criterion_not_merge_shaped) and so is a row that is already met " <>
            "(409 criterion_already_met — a landing notice never overwrites somebody's proof). There is no " <>
            "override flag: unlike stamp's --merge-gated, here the predicate gates a PERMIT rather than a " <>
            "refusal, so a false positive would be a SILENT fabricated done and an explicit \"merge_gate\": false " <>
            "on the criterion VETOES the wording. --note is REQUIRED with --criterion (the note IS the evidence). " <>
            "Emits a task.landed event carrying the calling token id. Nothing else is writable through this verb: " <>
            "not lifecycle_status, not the claim, not a second criterion.",
        http: %{method: "POST", path_template: "/v1/tasks/:doc_id/landed"},
        auth_tier: "write",
        args: [
          %{
            name: "doc_id",
            required: true,
            type: "string",
            summary: "Task document id the landing is recorded on."
          }
        ],
        flags: [
          %{
            name: "commit",
            type: "string",
            summary: "The commit sha that landed. Unioned into content.landed.commits."
          },
          %{
            name: "pr",
            type: "string",
            summary: "The PR number that merged. Unioned into content.landed.prs."
          },
          %{
            name: "note",
            type: "string",
            summary:
              "The landing sentence. Unioned into content.landed.notes, and REQUIRED with --criterion because it is the evidence written onto that criterion."
          },
          %{
            name: "files",
            type: "string",
            repeatable: true,
            summary:
              "ONE changed path per occurrence — `--files api/lib/x.ex --files api/test/x_test.exs` — stored at content.landed.files as a LIST, which is the half a landing could not carry until this flag existed: the sha said a merge happened and only the --note PROSE said what it touched, and prose is not queryable. Rides the request BODY as a JSON array (never the query string), so one path and forty arrive in the same shape and a 40-path manifest never reaches the request-line wall. Up to 40 paths are kept verbatim; past that the server stores the count plus the sorted top-level dirs under `file_digests` instead. It is ALSO the overlap guard's only input: with files present the server refuses (409 landing_files_outside_row) a landing whose every path misses every path the row's own text names — a merge sealing work that was not this row's work. Omit it and that check is unmeasurable, and the response says so rather than letting silence read as a pass."
          },
          %{
            name: "criterion",
            type: "int",
            summary:
              "ZERO-BASED index into acceptance_criteria — the first criterion is 0, NOT 1. Flips that ONE row to met=true with --note as evidence, and only when the row is merge-shaped and not already met; any other index is a 409 naming why. Omit it to record the landing sentence alone."
          }
        ],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      },
      %{
        id: "task.stamp",
        noun: "task",
        verb: "stamp",
        summary:
          "Stamp ONE acceptance criterion mid-claim: --criterion N (N is the ZERO-BASED index — the first criterion is 0, NOT 1) with either --met --evidence \"…\" (flips the lock; evidence is REQUIRED, non-empty) or --miss --note \"…\" (records the honest attempt on the criterion's attempts list — bounded to the 5 most recent — WITHOUT flipping met). --met ALSO REQUIRES the criterion's exact stored wording, and it must ride a FILE: --criterion-text-file <path> (or `-` for stdin) reads the bytes without a shell ever touching them. Do NOT retype it inline as --criterion-text \"…\" — criterion wording is MARKDOWN, and a backticked code span inside a double-quoted shell argument is COMMAND SUBSTITUTION, so bash/zsh EXECUTE it and bp is handed text that is not the stored wording. The index alone is unverifiable, so an unguarded met-flip is REJECTED (409 criterion_text_required) rather than silently flipping whatever row the index lands on. If the text does not match the row at N the stamp is REJECTED too (409 criteria_mismatch) — nothing is written. --miss needs no text (it flips nothing). A criterion that is a MERGE GATE — the LEAD's to close when the PR merges — REFUSES a --met (409 merge_gated_criterion) unless you pass --merge-gated \"<why this stamp is yours to make>\" (the override takes a REASON, and a bare --merge-gated is refused; the reason lands at content.merge_gate_autostamp.stamp_overrides[].reason); a builder flipping one fabricates a done before the PR exists. Holder-only + the same epoch fence as close (a lapsed claim can't stamp — renew via re-claim, then restamp); your own stamps to an EXISTING criterion never trip close's work-digest fence — met/evidence/attempts are your progress record, and WorkDigest D5 reduces them away before hashing. A SEED IS THE EXCEPTION, and the refusal is CORRECT: stamping one past the end adds criterion TEXT, text IS work-defining, so your own next DEFAULT-path close is refused 409 doc_changed_since_claim with changed_fields [\"acceptance_criteria\"]. You moved the bar the row will be judged against, so re-read the row and close with --set observed_rev=<the rev you read AFTER the seed>; do not read that 409 as breakage. Emits a task.criterion event. Stamp is progress; close is the seal. THE WITHDRAWAL: --withdraw --note \"<why>\" (with --criterion-text-file) is the verb that LOWERS a met flag when review refutes the proof. It sets met=false so criteria_progress drops, LEAVES the original evidence in place, and appends a signed {who,why,when,superseded_evidence} record to the criterion's withdrawals list. A raw met:true -> met:false patch is still refused — an un-flip that leaves no trace is the silent rewrite append-only exists to prevent. Because review lands AFTER the close, --withdraw is the ONE stamp outcome allowed on a sealed row: on an in_progress row it is holder-only + epoch-fenced like any stamp, and on any other row (done/cancelled/blocked/open) it requires --observed-rev <the rev you read> instead (409 observed_rev_required) — a sealed row keeps its claim only as a receipt, so liveness decides, not presence. Withdrawing an already-unmet criterion is refused (409 criterion_not_met), and a merge gate needs no --merge-gated to be withdrawn — lowering a lock can never fabricate a done. THE AMENDMENT: --amend --amended-criterion-file <path> --note \"<why>\" (with --criterion-text-file) is the verb that CORRECTS A CRITERION'S WORDING when the sentence itself turns out false — e.g. a criterion asserting that code is NOT on origin/main while origin/main carries it, closed \"remains NOT MET\" beside met=true. It replaces acceptance_criteria[N].criterion AND re-derives the brief's criteria-list mirror in ONE rev-fenced write, so both surfaces move or neither does; patching one surface is the half-fix this verb exists to end. It is NEVER a silent rewrite: the superseded sentence is snapshotted onto an UNBOUNDED amendments list with {note,ts,worker,superseded_criterion}. It moves NO lock — met is pinned to its stored value and evidence is untouched — so it can neither fabricate a done nor erase a proof, which is also why a MERGE GATE is amendable with no --merge-gated. Fenced exactly like --withdraw: on an in_progress row holder-only + epoch, on any other row (done/cancelled/blocked/open) --observed-rev <the rev you read> (409 observed_rev_required). The criterion-text CAS is REQUIRED (409 criterion_text_required) — re-wording the wrong neighbour is as much a lie as flipping it. Blank replacement wording is refused (409 amended_criterion_required: emptying a criterion is a DELETION, not a correction), wording identical to the stored text is refused (409 criterion_unchanged), and an amendment can never SEED a criterion one past the end (409 criteria_index_out_of_range). THE SECOND PAIR OF EYES: after an amendment, the worker who amended the criterion cannot --met it (409 amendment_unconfirmed) and cannot close done over it met, until a DIFFERENT worker runs --confirm-amendment --note \"<what you checked>\" with --criterion-text-file holding the NEW wording and --observed-rev <the rev you read> (on every row, live or sealed — the confirmer is not the holder, and the epoch is not bumped). The confirmation is appended to the criterion's confirmations list as {note,ts,worker,amendment} and counts only for the amendment it confirmed; a later amendment needs a new one. The amender confirming their own wording is refused (409 self_confirmation), and so is a confirm of a never-amended criterion (409 nothing_to_confirm).",
        http: %{method: "POST", path_template: "/v1/tasks/:doc_id/stamp"},
        auth_tier: "write",
        args: [
          %{
            name: "doc_id",
            required: true,
            type: "string",
            summary: "Task document id to stamp."
          },
          %{
            name: "worker_id",
            required: true,
            type: "string",
            summary: "Worker identity that holds the claim (holder-only)."
          },
          %{
            name: "observed_epoch",
            required: true,
            type: "int",
            summary:
              "The CURRENT claim epoch — NOT necessarily the one returned at claim time: every `bp task pulse` ADVANCES it, so a stored claim-time epoch is stale after the first heartbeat. Re-read it from the pulse receipt, or with `bp task get <id>` -> .doc.claim.epoch. Same fence as close; a stale value is refused 409 fenced_off."
          }
        ],
        flags: [
          %{
            name: "criterion",
            type: "int",
            summary:
              "ZERO-BASED index into acceptance_criteria — the first criterion is 0, the second is 1 (do NOT pass a 1-based number). This is the criterion to stamp."
          },
          %{
            name: "criterion-text",
            type: "string",
            summary:
              "REQUIRED with --met (optional with --miss): the criterion's exact stored wording, copied verbatim from acceptance_criteria[N].criterion. Do not retype it as an inline shell argument — bp reads it from a FILE with --criterion-text-file <path> (or `-` for stdin), because criterion wording is MARKDOWN and a backticked code span inside a double-quoted shell argument is COMMAND SUBSTITUTION. It is the off-by-one guard — a --met stamp with NO text is REJECTED (409 criterion_text_required), and one whose text does not match the row at --criterion N is REJECTED (409 criteria_mismatch), instead of silently flipping a neighbour."
          },
          %{
            name: "ack_gate",
            type: "bool",
            summary:
              "Mint the GitHub REPORTER-LOOP flag on a criterion this stamp SEEDS (index == the current criteria length). Use it with --miss to give a PRE-GATE gh-<num> row — one born before the acknowledgement criterion existed — the criterion it never got, so the census and the close gate can see the obligation: the flag `ack_gate: true` is the ONLY thing either reads, never the wording. It is mint-only and seed-only: passing it at an in-range index does nothing, and no verb anywhere can clear it. Seeding the obligation does NOT discharge it — the criterion is born unmet, so a done/cancelled close of that row is then refused (409 acknowledgement_unposted) until the comment URL is stamped as evidence."
          },
          %{
            name: "met",
            type: "bool",
            summary: "Mark the criterion met. Requires non-empty --evidence."
          },
          %{
            name: "evidence",
            type: "string",
            summary:
              "Concrete proof for --met (gate output, test names, PR) — required, non-empty."
          },
          %{
            name: "miss",
            type: "bool",
            summary:
              "Record an honest failed attempt. Appends {note,ts,worker} to the criterion's attempts (5 most recent kept); met never flips."
          },
          %{
            name: "note",
            type: "string",
            summary:
              "What was tried and why it missed — required with --miss, non-empty. ALSO required with --withdraw, where it is the REASON the criterion is being withdrawn (it is persisted on the withdrawals record and is the only place the why survives)."
          },
          %{
            name: "withdraw",
            type: "bool",
            summary:
              "WITHDRAW a met criterion that review refuted: met goes to FALSE (criteria_progress drops), the original evidence is LEFT IN PLACE, and a {note,ts,worker,superseded_evidence} record is appended to the criterion's withdrawals list — so the board stops lying without the proof being erased. Requires --note (why) and the criterion's stored wording via --criterion-text-file <path> (or `-` for stdin, so no shell evaluates a backticked code span in it) — the same off-by-one guard --met carries: lowering the wrong neighbour is as much a lie as raising it. Unlike --met/--miss this is allowed on a SEALED row (done/cancelled/released), because a review that refutes a proof normally lands after the close — on an in_progress row it is holder-only + epoch-fenced as usual, and on any other row it requires --observed-rev. Refused with 409 criterion_not_met if the criterion is already met=false."
          },
          %{
            name: "amend",
            type: "bool",
            summary:
              "AMEND a criterion whose WORDING turned out false — the verb for a criterion sentence that asserts something the tree refutes. The stored text at --criterion N is replaced by --amended-criterion-file's contents, the superseded sentence is APPENDED to the criterion's amendments list as {note,ts,worker,superseded_criterion}, and the brief's criteria-list item at the same index is re-derived in the SAME rev-fenced write — both surfaces or neither, because patching one is the half-fix this verb exists to end. met and evidence are PINNED: an amendment corrects the QUESTION, never the verdict, so it can neither fabricate a done nor erase a proof and needs no --merge-gated even on a merge gate. Requires --note (why) and the criterion's CURRENT stored wording via --criterion-text-file (the same off-by-one CAS --met and --withdraw carry). Like --withdraw it is allowed on a SEALED row — on an in_progress row it is holder-only + epoch-fenced, on any other row it requires --observed-rev. Refused 409 amended_criterion_required on blank replacement wording (emptying a criterion is a DELETION), 409 criterion_unchanged when the replacement equals the stored text, and 409 criteria_index_out_of_range when the index is one past the end (an amendment can never seed)."
          },
          %{
            name: "amended-criterion",
            type: "string",
            summary:
              "The REPLACEMENT wording for --amend. Pass it from a FILE — --amended-criterion-file <path> (or `-` for stdin) — never as an inline shell argument: criterion wording is MARKDOWN and a `backticked code span` inside a double-quoted argument is COMMAND SUBSTITUTION, so bash/zsh EXECUTE it and the criterion is rewritten to something nobody authored. Blank is refused (409 amended_criterion_required) and identical-to-stored is refused (409 criterion_unchanged)."
          },
          %{
            name: "confirm-amendment",
            type: "bool",
            summary:
              "CONFIRM a criterion's AMENDED wording as a second pair of eyes. After --amend, the amender cannot --met the criterion (409 amendment_unconfirmed) until a DIFFERENT worker runs this. Pass the NEW wording via --criterion-text-file, a --note saying what you checked, and --observed-rev <the rev you read> on every row. met and evidence are pinned. Refused 409 self_confirmation for the amender and 409 nothing_to_confirm on a never-amended criterion."
          },
          %{
            name: "observed-rev",
            type: "string",
            summary:
              "The doc rev you read, from `bp task get <id> -o json` .doc.rev. REQUIRED for a --withdraw or an --amend on any row that is NOT in_progress, and for a --confirm-amendment on every row (409 observed_rev_required otherwise): such a row has no LIVE lease to fence against — a closed row keeps its claim only as a receipt (closed_at stamped on it) — so the rev is the read-before-write proof instead, the same idea as close's --set observed_rev=<rev>. Ignored on an in_progress row, where the epoch fence applies."
          },
          %{
            name: "merge-gated",
            type: "string",
            summary:
              "TAKES A REASON, NOT A BARE FLAG: --merge-gated \"<why this stamp is the lead's to make, e.g. PR #17107 merged to main as 2ee884f75>\". A bare --merge-gated is refused (bp: merge_gated_reason_required; a direct POST of merge-gated=true: 400 with the same ruling) — while it was a boolean the override cost one word and recorded nothing, so a reflex override and a deliberate one were byte-identical on the record. The reason is PERSISTED on the same write as the flip, at content.merge_gate_autostamp.stamp_overrides[].reason, beside the asserted_worker and the ts — the shape close_override.* already uses. LEAD-OWNED: it needs a token with the admin permission (403 override_requires_admin otherwise). The server checks the token, not the worker_id you typed, so the worker is an ASSERTION, and it is RECORDED as one — a record is appended to content.merge_gate_autostamp.stamp_overrides carrying \"verified\": false, your asserted_worker, and the authenticated_token_id the server actually authenticated. The override lets a --met flip a MERGE GATE (a criterion the lead closes when the PR merges). Without it such a stamp is refused (409 merge_gated_criterion), which is the point — flipping a gate before the PR exists fabricates a done. A criterion counts as a gate if it carries \"merge_gate\": true, or (when it carries no explicit \"merge_gate\" key) if its wording mentions MERGE-GATED / MERGE GATE. That prose fallback is deliberately wide and mis-fires on ~3.5% of marker-bearing rows that merely DISCUSS merge-gating; the fix for those is to set \"merge_gate\": false on the criterion, not to reach for this flag."
          }
        ],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      },
      %{
        id: "task.next",
        noun: "task",
        verb: "next",
        summary: "Atomically claim the next executable task (priority order by default).",
        http: %{method: "POST", path_template: "/v1/tasks/claim"},
        auth_tier: "write",
        args: [
          %{
            name: "worker_id",
            required: true,
            type: "string",
            summary: "Worker identity claiming the task."
          },
          %{
            name: "phase_id",
            required: false,
            type: "string",
            summary: "Restrict the claim to tasks under this phase id."
          }
        ],
        flags: [
          %{
            name: "order",
            type: "string",
            summary:
              "Optional closure_nearest campaign order: fewest unmet criteria, then oldest, then logical task id."
          },
          %{
            name: "observed_rail_rev",
            type: "string",
            summary:
              "The rail_rev (rail ETag) you last observed for the claimed task's parent rail. When it differs from the claimed task's current rail_rev the response carries a rail_changed notice — advisory, never a gate."
          }
        ],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      },
      %{
        id: "task.move",
        noun: "task",
        verb: "move",
        summary:
          "Re-parent a task (rail-l3): move it under another task's rail, or omit new_parent_id to move it to the root. The response carries the destination rail_rev + the source from_rail_rev. EVENT SEMANTICS: a task.reparented event is emitted ONLY when the parent actually CHANGES. A same-parent call is an idempotent no-op — the server returns the row unchanged, writes nothing, and emits NO event and NO broadcast (Barkpark.Tasks.Move: the `same_parent?` arm returns `{:noop, doc}` and never reaches the mutation-event/broadcast path that do_move/4 owns). Do NOT build de-duplication or audit logic around phantom no-op events; they have never existed. The no-op is NOT free, though: BarkparkWeb.Plugs.RateLimit runs as pipeline middleware BEFORE the controller and bills purely by HTTP method class, so a same-parent move still CONSUMES one write-bucket slot.",
        http: %{method: "POST", path_template: "/v1/tasks/:doc_id/move"},
        auth_tier: "write",
        args: [
          %{
            name: "doc_id",
            required: true,
            type: "string",
            summary: "Task document id to move."
          },
          %{
            name: "new_parent_id",
            required: false,
            type: "string",
            summary: "Destination parent task id; omit (or null) to move to the root."
          }
        ],
        flags: [],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      },
      %{
        id: "task.unblock",
        noun: "task",
        verb: "unblock",
        summary:
          "Remove the `blocks` edge that makes from_id wait on to_id (the inverse of POST /v1/tasks/edges). Idempotent: an absent edge answers ok with removed:false. An in_progress dependent is fenced exactly as an edge-add fences it.",
        http: %{method: "DELETE", path_template: "/v1/tasks/edges"},
        auth_tier: "write",
        args: [
          %{name: "from_id", required: true, type: "string", summary: "The dependent task id."},
          %{name: "to_id", required: true, type: "string", summary: "The blocker task id."}
        ],
        flags: [],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      },
      %{
        id: "task.stage",
        noun: "task",
        verb: "stage",
        summary:
          "Stage a task between the thought/backlog states — the sanctioned lifecycle-transition verb. `state` is the target: considering | researching | open, OR the row's OWN current state. Enforces the charter-D7 transition-legality table for those targets: considering⇄researching; considering|researching→open; open→considering; the terminal/blocked reopen edges done→open, cancelled→open, blocked→open, in_progress→open; same→same. THE TERMINAL SAME-STATE ADJUDICATION EDGE (PDS wave 25): a same-state no-op is accepted on EVERY status, not just the stageable ones — done→done, blocked→blocked, in_progress→in_progress — so a FINISHED row can record its disposition/reason/reopen-trigger IN PLACE instead of being resurrected to `open` first (which would leave it saying open while carrying claim.closed_by, and put it back in `bp task ready`). It widens ADJUDICATION, not MOVEMENT: the from-state is read from the locked row, never from your input, so state==current is satisfiable only by a row already in that state, and the write set never includes content.claim — a done→done stage leaves lifecycle_status=done and close attribution byte-identical. (The false-done reopen recipe DEPENDS on reopening a done task — it legitimately re-enters the ready backlog via stage, KEEPING its claim; no epoch machinery.) Writes content.engagement {object,holder,ts,lapse_ttl_seconds,lapses_at} — an EPHEMERAL lease the TtlSweeper deletes wholesale after ~900s — on →considering/researching and clears it on →open; a `note` does NOT ride that lease, it lands on the DURABLE content.disposition_reason (no sweeper owns it) on EVERY target including →open; BREAKING (2026-09-06): a --note that would DISPLACE a different non-blank disposition_reason is now REFUSED with 409 note_would_supersede — the refusal quotes the note it would have destroyed and names --supersede, the flag that allows the replacement on purpose; emits a task.staged event carrying staged.note_key. PDS wave 24: this verb also owns the ADJUDICATION TRIPLE — --disposition (open|parked|closed, normalised here because one writer means one normaliser), --note/content.disposition_reason and --reopen-trigger are written in that same CAS update or not at all, and a --disposition parked with no trigger on the stage and none on the row is refused BEFORE anything is written. Raw /v1/data/mutate changes of content.disposition on a type:task are refused and name this verb. TWO DURABLE SLOTS, TWO LIFETIMES (task-bd7476eecdede252): a VERDICT is a dated measurement a later measurement should replace (--note → content.disposition_reason, override --supersede), while an OPERATING INSTRUCTION is standing guidance nothing newer supersedes (--instruction → content.operating_instruction, override --supersede-instruction). They are SEPARATELY ADDRESSABLE keys with SEPARATE guards, so writing a verdict with --supersede leaves an instruction byte-identical and writing an instruction with --supersede-instruction leaves a verdict byte-identical — before this there was one slot, and a lane ruling on a row that carried pinned guidance could only destroy the guidance or record nothing. Existing rows are NOT reclassified and there is no migration: a legacy content.disposition_reason stays exactly where it is and content.operating_instruction is simply absent. done is reached ONLY through `bp task close`, in_progress ONLY through `bp task claim`, kills go through close (→ cancelled); an illegal transition (e.g. open → done) is a 422 naming from,to. NO epoch fence — thought is not contended work.",
        http: %{method: "POST", path_template: "/v1/tasks/:doc_id/stage"},
        auth_tier: "write",
        args: [
          %{
            name: "doc_id",
            required: true,
            type: "string",
            summary: "Task document id to stage."
          },
          %{
            name: "state",
            required: true,
            type: "string",
            summary:
              "Target lifecycle state: considering | researching | open — or the row's OWN current state (e.g. done on a done row), the same-state no-op that adjudicates a finished row in place without reopening it."
          }
        ],
        flags: [
          %{
            name: "object",
            type: "string",
            summary:
              "What the thought is ABOUT: research | build. Written into content.engagement on a →considering/researching stage (defaults to research); ignored on →open. An invalid value 400s."
          },
          %{
            name: "note",
            type: "string",
            summary:
              "Free-text adjudication reason. Written to the DURABLE content.disposition_reason — NOT to the engagement lease, which the TTL sweeper deletes after ~900s. Recorded on every stageable target. IT REPLACES, IT DOES NOT APPEND: the field holds ONE reason for ONE disposition. BREAKING CHANGE — that replacement is now REFUSED: a --note that would displace a DIFFERENT non-blank existing reason is a 409 (note_would_supersede) and NOTHING is written; the refusal QUOTES the note it would have destroyed (bounded, with its true length) so you read it before deciding, and names --supersede as the remedy. Pass --supersede to replace on purpose. Callers who relied on silent replace must add the flag. Not refused: a stage with no --note, a blank --note, a stage over a blank/absent reason, or a re-stage with the SAME text — none of those destroy anything. Nothing is destroyed even when you do supersede: every stage emits a task.staged event carrying the note IN FULL, so a superseded note is recoverable from `bp task events --payload` as `payload.staged.superseded_note`. A blank note overwrites nothing."
          },
          %{
            name: "supersede",
            type: "bool",
            summary:
              "Allow --note to REPLACE a different non-blank content.disposition_reason already on the row. Without it that write is refused (409 note_would_supersede) and nothing changes — the refusal shows you the text you would have destroyed. Opt-in PER CALL, never sticky: the flag is you saying you read what is there and are replacing it on purpose. The displaced text stays recoverable from `bp task events --payload` as `payload.staged.superseded_note`. No effect without --note, over a blank/absent reason, or on a re-stage with the same text — none of those destroy anything, so none of them are refused. IT DOES NOT REACH THE RERUN: if the row carries a content.disposition_rerun, superseding its reason under that probe is separately refused (409 rerun_would_orphan) until the same call also says --rerun '<command>', --clear-rerun, or --keep-rerun. Two slots with one key to both locks is one slot wearing a costume."
          },
          %{
            name: "worker",
            type: "string",
            summary:
              "The agent/worker owning the thought, stamped into content.engagement.holder."
          },
          %{
            name: "disposition",
            type: "string",
            summary:
              "The adjudication TERM (PDS wave 24): open | parked | closed, trimmed and downcased by this one writer. Written to the DURABLE content.disposition in the SAME CAS update as the transition and the reason. This verb is the ONLY writer: /v1/data/mutate refuses a raw change of content.disposition on a type:task and names this flag. Omitted → the row's existing term is left exactly as it was. Anything outside the vocabulary is a 400."
          },
          %{
            name: "reopen-trigger",
            type: "string",
            summary:
              "What would make a parked row worth reconsidering. Written to the DURABLE content.reopen_trigger. REQUIRED with --disposition parked unless the row already carries one — a park with no trigger is a 422 (missing_reopen_trigger) and NOTHING is written, because a park that cannot say what would reopen it has decided nothing. Blank counts as absent."
          },
          %{
            name: "rerun",
            type: "string",
            summary:
              "PDS wave 28 — THE FOURTH DURABLE KEY: one command an auditor can run to try to prove this reason WRONG. Written to the DURABLE content.disposition_rerun in the SAME CAS update as the rest of the adjudication; the raw /v1/data/mutate door refuses it and names this flag, exactly as it does for content.disposition. OPTIONAL, and that is deliberate: a reason may honestly refuse to be checkable (a licence, a runtime-only probe, a judgment call) and omitting --rerun is a PASS, demoted never rejected. LEGAL SPELLINGS — `git rev-list --count origin/main..<sha> | grep -qx 0`, `git cat-file -e origin/main:<path>`, `git grep -n <token> origin/main -- <path>`; each reports the probe's OWN failure as a non-zero exit. REFUSED SPELLINGS (422 unfalsifiable_rerun, NOTHING written): `git -C` in any spelling (also --git-dir/--work-tree — it retargets the repo the check runs against), a `test`/`[` filesystem predicate (asserts about the local checkout, not origin/main), `$( … )` or backtick command substitution (the exit code becomes the outer command's, swallowing the probe's failure), `git merge-base --is-ancestor` (refused by truth-grip's own screen), a definition-shaped `git grep` pattern ending in a bare identifier (`'defp apply_engagement'` is a PREFIX match that stays green across a suffix rename — terminate it: `'defp apply_engagement('`, `$` or `\\b`; a deliberate family probe takes a character class, `'defp handle_[a-z]'`), and a PIPE-MASKED tail whose last stage merely formats (head/tail/wc/cat/jq/…) — `git show origin/main:<deleted> | head -1` exits 0 while the bare `git show` exits 128. Blank counts as absent. Distinctness is NOT applied to this field (PDS-D391b/PDS-D336(a)): a SHARED rerun over distinct rows is the honest shape."
          },
          %{
            name: "clear-rerun",
            type: "bool",
            summary:
              "REMOVE content.disposition_rerun: after this stage the key is ABSENT (not null). The ONLY door that can subtract this field — `--rerun ''` is blank-is-absent, i.e. a no-op, and /v1/data/mutate refuses the key by name — and the precondition for PDS-D750's REMOVE arm, where a reason that is a pure ruling nothing can check is made honest by taking the probe away rather than by inventing one. It is also one of the three ways past the 409 rerun_would_orphan door (see --supersede). Sending it together with --rerun is a 422 (contradictory_rerun) and NOTHING is written: one re-binds the probe, the other removes it, and the writer must not pick for you. The removal is recoverable — the task.staged event carries disposition_rerun_cleared."
          },
          %{
            name: "instruction",
            type: "string",
            summary:
              "THE SECOND DURABLE SLOT (task-bd7476eecdede252): STANDING GUIDANCE for whoever touches this row next — \"INDEX CONVENTION … READ BEFORE STAMPING\", \"do not execute this row as written\". Written to the DURABLE content.operating_instruction in the SAME CAS update as everything else; the raw /v1/data/mutate door refuses a change of that key and names this flag. IT IS NOT A VERDICT AND DOES NOT SHARE THE VERDICT'S SLOT. --note is a DATED MEASUREMENT a later measurement should replace; an instruction is not dated and nothing supersedes it by being newer. Because the keys are separate and the guards are separate, --supersede (the note's override) can NEVER destroy an instruction, and --supersede-instruction can NEVER destroy a note. Omitted → the row's existing instruction is left exactly as it was; blank counts as absent. Replacing a DIFFERENT non-blank instruction without --supersede-instruction is a 409 (instruction_would_supersede) and NOTHING is written. Legacy rows carry neither reclassification nor a migration: text already sitting in content.disposition_reason stays there and keeps the note's guard — moving it here is a deliberate authored act."
          },
          %{
            name: "supersede-instruction",
            type: "bool",
            summary:
              "Allow --instruction to REPLACE a different non-blank content.operating_instruction already on the row. Without it that write is refused (409 instruction_would_supersede) and nothing changes — the refusal QUOTES the guidance you would have destroyed, with its true length. A SEPARATE FLAG FROM --supersede ON PURPOSE: one override for both slots would mean a caller replacing a verdict on purpose is silently also licensed to destroy standing guidance they never read, which is the collision the second key exists to remove. Opt-in per call, never sticky. The displaced text stays recoverable from `bp task events --payload` as `payload.staged.superseded_instruction`. No effect without --instruction, over a blank/absent instruction, or on a re-write with the same text."
          }
        ],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      },
      %{
        id: "task.pulse",
        noun: "task",
        verb: "pulse",
        summary:
          "Heartbeat a held claim: write the now-line (what you're doing right now) AND renew the lease (epoch bump + ts refresh) in one atomic write. No epoch arg — pulse survives fence bumps; a lost lease (reaped/released/closed) is 409 not_holder, never a silent re-claim. Boards render claim.now with its ts so a stale pulse reads stale.",
        http: %{method: "POST", path_template: "/v1/tasks/:doc_id/pulse"},
        auth_tier: "write",
        args: [
          %{
            name: "doc_id",
            required: true,
            type: "string",
            summary: "Task document id to pulse."
          },
          %{
            name: "worker_id",
            required: true,
            type: "string",
            summary: "Worker identity that holds the claim."
          }
        ],
        flags: [
          %{
            name: "now",
            type: "string",
            summary:
              "The now-line text (required, max 500 bytes), e.g. \"warm-up pinned, rerunning\"."
          },
          %{
            name: "criterion",
            type: "int",
            summary:
              "Optional acceptance_criteria index this pulse is working on (boards spin that lock)."
          }
        ],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      },
      %{
        id: "task.renew",
        noun: "task",
        verb: "renew",
        summary:
          "Buy a claimed row grace while an OPEN pull request names it: stamps a bounded, self-expiring content.claim.lease_extension the TTL sweeper honours. NON-HOLDER — no worker_id, no epoch, and the epoch is NOT bumped, so a lead's stamp/close CAS is undisturbed. Requires a live in_progress claim (409 not_claimed otherwise) and is capped from the first grant (409 extension_cap_reached). --state closed|merged clears the grace it bought.",
        http: %{method: "POST", path_template: "/v1/tasks/:doc_id/renew"},
        auth_tier: "write",
        args: [
          %{
            name: "doc_id",
            required: true,
            type: "string",
            summary: "Task document id whose lease is extended."
          }
        ],
        flags: [
          %{
            name: "pr",
            type: "int",
            summary:
              "The pull request buying the grace (required). The clear is pr-matched, so closing PR #2 cannot cancel PR #1's extension."
          },
          %{
            name: "state",
            type: "string",
            summary:
              "open (default) renews; closed or merged clears the extension this pr bought."
          },
          %{
            name: "reason",
            type: "string",
            summary: "Free-text label stored on the record; defaults to open_pr."
          }
        ],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      },
      %{
        id: "task.discharges",
        noun: "task",
        verb: "discharges",
        summary:
          "Post a merged PR's `Discharges:` citations so every SIBLING row the merge also satisfied learns about it. " <>
            "doc_id is the PRIMARY row — the one the PR's single `Task:` trailer credited; --body is the PR body, " <>
            "and the server parses every column-0 `Discharges: <doc_id> [c<N>]` line out of it (the grammar lives " <>
            "server-side in Barkpark.Tasks.Citations, so there is exactly ONE implementation and no client can " <>
            "drift from it). Each cited row gets a readable discharge_marks note beside the criterion it names, " <>
            "carrying --pr, --commit and the primary row id. NON-HOLDER, like `landed` and `renew`: a push-to-main " <>
            "workflow holds no claim, so there is no worker_id and no observed_epoch. It NEVER sets met=true and " <>
            "never touches lifecycle, the claim or evidence — a back-link may ROUTE a reader, never close a row; " <>
            "only the row's holder decides. A citation naming the primary row itself is skipped (status self), and " <>
            "an unknown id is reported (status not_found) rather than failing the call, because one bad line in a " <>
            "PR body must not swallow the good ones. CI calls this from scripts/landed-mark.sh after a merge; " <>
            "an operator calls it by hand to repair a merge whose citations were never posted.",
        http: %{method: "POST", path_template: "/v1/tasks/:doc_id/discharges"},
        auth_tier: "write",
        args: [
          %{
            name: "doc_id",
            required: true,
            type: "string",
            summary:
              "The PRIMARY task document id — the row the PR's one `Task:` trailer credited. Cited rows come from --body, never from here."
          }
        ],
        flags: [
          %{
            name: "body",
            type: "string",
            summary:
              "The pull request body. Every column-0 `Discharges: <doc_id> [c<N>]` line in it is a citation; c<N> is the ZERO-BASED criterion index, and omitting it marks the row rather than one criterion. A body with no such line cites nothing and is not an error."
          },
          %{
            name: "pr",
            type: "string",
            summary: "The pull request number recorded in every mark this call writes."
          },
          %{
            name: "commit",
            type: "string",
            summary: "The merge sha recorded in every mark this call writes."
          }
        ],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      },
      # ── The fleet noun (Personal Dev Fleet, Wave A) ──────────────────────
      # Presence vocabulary over /v1/fleet/* — beat (heartbeat write) and
      # roster (fail-closed presence read). Dispatch and table rendering are
      # manifest-driven: ZERO Go changes (the roster envelope's `documents`
      # key is what every installed bp binary renders as a real table).
      %{
        id: "fleet.roster",
        noun: "fleet",
        verb: "roster",
        summary:
          "The fleet roster: every listener with online/offline computed server-side (offline iff now - last_seen > ttl_s; missing last_seen = offline, fail closed) plus each worker's current in_progress task.",
        http: %{method: "GET", path_template: "/v1/fleet/roster"},
        auth_tier: "read",
        args: [],
        flags: [
          %{
            name: "dataset",
            type: "string",
            summary: "Dataset to read the roster from (defaults to production)."
          }
        ],
        writes: false,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "table",
        scoped_prefix: nil
      },
      %{
        id: "fleet.beat",
        noun: "fleet",
        verb: "beat",
        summary:
          "Listener presence heartbeat: upsert this worker's listener row (first beat registers it; every later beat is one zero-row atomic write). last_seen is server-stamped — send ttl as data, never a timestamp.",
        http: %{method: "POST", path_template: "/v1/fleet/beat"},
        auth_tier: "write",
        args: [
          %{
            name: "worker",
            required: true,
            type: "string",
            summary: "Worker identity beating (the unique presence key)."
          }
        ],
        flags: [
          %{
            name: "status",
            type: "string",
            summary: "Self-declared state: idle | working | blocked."
          },
          %{
            name: "ttl",
            type: "int",
            summary: "Self-declared staleness budget in seconds (default 120)."
          },
          %{
            name: "agent",
            type: "string",
            summary: "What runs the session: claude-code | codex | custom."
          },
          %{
            name: "scope",
            type: "string",
            summary: "What the listener works on (repo, area, project)."
          },
          %{
            name: "feed",
            type: "string",
            summary:
              "How this listener learns of new orders: sse | poll. Omitted leaves the stored value as it was (a roster row with none reads unknown); anything else is a 422 (invalid_feed) and nothing is written."
          },
          %{
            name: "capacity",
            type: "string",
            summary:
              "Capacity for routing. A JSON object string is validated + stored structured, e.g. '{\"size_class\":\"heavy\",\"slots_total\":2,\"slots_free\":1,\"budget\":5.0}' (size_class: light | standard | heavy | xl); a plain string is a legacy free-form hint, e.g. \"1 task\"."
          },
          %{
            name: "dataset",
            type: "string",
            summary: "Dataset to write the listener row into (defaults to production)."
          }
        ],
        writes: true,
        batch: false,
        paginated: false,
        dry_run: false,
        default_output: "minimal",
        scoped_prefix: nil
      }
      # NOTE: the content-graph read verbs (graph / graph-orphans /
      # graph-dangling over /v1/graph/*) are NO LONGER declared here. They
      # moved to the CORE verb registry (Barkpark.Plugins.Capabilities, the
      # `graph` noun) because the content graph roots on ANY content doc — so
      # the verbs must survive the `config :barkpark, :plugins, []` kill switch
      # alongside their CORE-mounted /v1/graph/* routes (fresh-install
      # invariant).
    ]
    |> Enum.map(&declare_dataset_on_doc_id_route/1)
    |> Enum.map(&declare_dataset_on_index_scope_route/1)
  end

  # ── THE `?dataset=` DISAMBIGUATOR, DECLARED FROM THE ROUTE ──────────────
  # (task-1e3101eaf9a03f84)
  #
  # `GET /v1/tasks/:doc_id` refuses a doc_id that lives in two datasets of one
  # workspace+project with a 409 `ambiguous_dataset` whose message names the
  # remedy: "Name the dataset you mean (?dataset=<name> on the task route)".
  # The SERVER honours that remedy — `find_task_by_doc_id/2` reads
  # `conn.params["dataset"]` and hands it to `Barkpark.Tasks.TwinResolver`. The
  # CLI can forward it too: `globalQueryForwards` (internal/cli/globals.go) puts
  # a TYPED `-d/--dataset` on the request for any command that DECLARES a
  # dataset flag (`commandDeclaresFlag`, internal/cli/run.go). Neither half was
  # broken. The MANIFEST was: `task.get` declared `flags: []`, so the forward
  # was gated off and `bp task get <ambiguous-id> -d production` came back
  # BYTE-IDENTICAL to the refusal that told the caller to type it.
  #
  # DERIVED, NOT LISTED. The predicate is the ROUTE: every task command whose
  # `path_template` carries `:doc_id` resolves through
  # `TasksController.find_task_by_doc_id/2` and can therefore answer
  # `ambiguous_dataset` — so every one of them gets the declaration, and the
  # next `:doc_id` verb someone adds gets it for free. A hand-written list of
  # verbs is the same shape as the defect it repairs: it goes stale silently.
  #
  # NOT declared here, and why:
  #   * `task.ready` and `task.events` already declare their own dataset flag
  #     (the CONTROL — `-d` has worked on both for months); the clause below is
  #     idempotent and leaves an existing declaration exactly as written.
  #   * `task.ls`, `task.prime`, `task.next` carry no `:doc_id`. Their routes
  #     cannot answer `ambiguous_dataset` at all: the index COLLAPSES/withholds
  #     twins (`Tasks.Query.collapse_twins/1`) rather than refusing, and
  #     `POST /v1/tasks/claim` picks off the queue by rank, never by id. Making
  #     the index's own `?dataset=` (#18531) typeable from `bp task ls` is a
  #     real gap, but it is a DIFFERENT rule than this one and is filed
  #     separately rather than bolted on as an exception here.
  #
  # This declaration changes NOTHING when the caller types no `-d`: the forward
  # is gated on `datasetSet` (TYPED IN ARGV), not on the ambient dataset, so a
  # bare `bp task get <ambiguous-id>` still sends no `?dataset=` and still gets
  # the honest 409. The refusal is what this makes followable, not what it
  # replaces.
  # THE RULE ITSELF LIVES IN THE TENANCY KERNEL (task-9a90596e9194f370),
  # `Barkpark.Tenancy.CliDatasetFlag` — ONE definition of the flag literal and
  # of the route predicate, reached INWARD by both of its application points:
  #
  #   * `Barkpark.Plugins.Registry.collect_cli_commands/1` applies it at
  #     ASSEMBLY, over the manifest every plugin contributes to. That closes
  #     the escape hatch this per-list map leaves open on its own:
  #     `session.link-task` targets `POST /v1/tasks/:doc_id/sessions` but is
  #     declared in `Barkpark.Plugins.Bulldocs`, so the map below never sees
  #     it, while its route (`TasksController.sessions/2` →
  #     `find_task_by_doc_id/2`) can answer the very 409 the flag exists to
  #     make followable (task-4968634c648cda54).
  #   * this call, KEPT so `Barkpark.Plugins.Tasks.cli_commands/0` stays
  #     self-consistent when read on its own — tests and tooling do read it
  #     directly, without going through the registry.
  #
  # The shared clause is idempotent, so applying it here and again at assembly
  # appends nothing twice.
  #
  # WHY NOT DELEGATE TO THE REGISTRY, which is where the assembly-point rule
  # was first written: this plugin and the plugins registry are two FEATURE
  # concepts, and `tasks → registry` is a sideways edge. It reddened the
  # advisory architecture Boundary gate on EVERY pull request from 2026-09-18
  # (`new feature→feature sideways edge "tasks>registry" not present in
  # baseline`) for authors who had touched neither file. A rule two features
  # share belongs in the kernel they both already depend on, and `?dataset=`
  # is a tenancy selector by its own nature.
  defp declare_dataset_on_doc_id_route(cmd),
    do: Barkpark.Tenancy.CliDatasetFlag.declare_on_task_doc_id_route(cmd)

  # ── THE `?dataset=` SCOPE SELECTOR, DECLARED FROM THE ROUTE ─────────────
  # (task-052c01b723ce1006)
  #
  # A SECOND rule, deliberately not folded into the one above. The predicate
  # there is "this route can answer a 409 `ambiguous_dataset`, so the refusal's
  # own remedy must be typeable". `GET /v1/tasks` can never answer that: it
  # COLLAPSES/withholds cross-dataset twins (`Tasks.Query`
  # `collapse_cross_dataset_twins/1`) instead of refusing. Bolting task.ls onto
  # the `:doc_id` clause would have needed a hand-written exception, which is
  # the same stale-by-construction shape both rules exist to avoid.
  #
  # THE RULE HERE IS: a command whose ROUTE READS `?dataset=` AS A SCOPE
  # SELECTOR declares it. "Reads it as a scope selector" means the action binds
  # the param and it changes WHICH ROWS come back — not that the param merely
  # reaches the action.
  #
  # MEASURED, route by route, against that rule (api/lib/barkpark_web/
  # controllers/tasks_controller.ex on the commit this landed):
  #
  #   * `GET /v1/tasks` (task.ls) — YES. `do_index/4` binds
  #     `dataset = dataset_param(params)` and hands it to
  #     `maybe_scope_index_dataset/2`: NAMED narrows the page to that dataset
  #     (an empty dataset yields an EMPTY page), ABSENT spans every dataset in
  #     scope and withholds twins. The envelope then NAMES the scope through
  #     `put_dataset_scope/4` — `page.dataset` / `page.datasets` /
  #     `page.dataset_scope` ("named" vs "all-datasets-in-scope") /
  #     `page.dataset_ambiguous`. That is #18531's half; it has been unreachable
  #     from `bp` because `globalQueryForwards` (internal/cli/globals.go) puts a
  #     typed `-d` on the wire only for a command that DECLARES the flag
  #     (`commandDeclaresFlag`, internal/cli/run.go) — so `bp task ls -d x`
  #     silently returned the same global page. No Go change is needed; this
  #     declaration IS the wiring.
  #
  #   * `GET /v1/tasks/prime` (task.prime) — NO, measured not assumed.
  #     `prime/2` passes only `scope_opts(conn)` (workspace/project) to
  #     `Tasks.prime/1` and `Tasks.ready/1`; nothing narrows by dataset. The one
  #     place `prime` touches the param is `seal_docs/2` → `seal_ctx/1` →
  #     `request_dataset/1`, which resolves the "task" SCHEMA for the
  #     field-visibility redaction — it selects which schema redacts, never
  #     which rows return. Declaring a flag there would advertise a narrowing
  #     the route does not perform, which is the defect wearing the opposite
  #     sign. task.prime therefore stays undeclared until its action binds the
  #     param as a selector.
  #
  #   * `POST /v1/tasks/claim` (task.next) — NO. The queue picks by rank, never
  #     by id or dataset.
  #
  #   * `GET /v1/tasks/ready` and `GET /v1/tasks/:doc_id/events` — already
  #     declare their own dataset flag; the clause below is idempotent and
  #     leaves an existing declaration exactly as written.
  @index_dataset_flag %{
    name: "dataset",
    type: "string",
    summary:
      "Narrow the listing to ONE dataset — THE INDEX SCOPE SELECTOR. Absent: the page " <>
        "spans every dataset in the caller's workspace/project scope (`page.datasets` says " <>
        "which) and a doc_id living in more than one of them is WITHHELD and named once in " <>
        "`page.dataset_ambiguous`. Named: only that dataset's rows, `page.dataset_scope` " <>
        "reads \"named\", and a dataset holding no rows answers with an EMPTY page rather " <>
        "than the global one."
  }

  defp declare_dataset_on_index_scope_route(
         %{http: %{method: "GET", path_template: "/v1/tasks"}, flags: flags} = cmd
       )
       when is_list(flags) do
    if Enum.any?(flags, &(&1.name == "dataset")) do
      cmd
    else
      %{cmd | flags: flags ++ [@index_dataset_flag]}
    end
  end

  defp declare_dataset_on_index_scope_route(cmd), do: cmd

  @doc """
  Projects a task document's dependency + hierarchy edges into the content
  graph (Goal ges/graph-edge-seam Phase 3).

  Implemented as the RESOLVER form directly (not the bare additive
  `extract_edges/2`) — the `@resolver_callbacks` entry for
  `resolve_extract_edges` is `{nil, nil, nil, :none}`, so the registry collects
  ONLY the resolver form. This mirrors how plugins implement
  `resolve_doc_actions/2`. The default lift is supplied here explicitly:
  `prev ++ extract_edges(ctx.doc)`.

  PURE — no `get_document`, no `task_edges` query, no DB. It reads ONLY the doc
  payload:

    * `doc.task_edges` — the doc's HYDRATED `task_edges` rows. The authoritative
      dependency store is the `task_edges` table, NOT `content.dependencies`
      (which `Barkpark.Tasks.schema_definitions/1` documents as a DEAD KEY the
      engine never writes/reads). Because this callback must be pure, it cannot
      query `task_edges` itself — the EdgeProjector worker hydrates the rows onto
      the payload via `Tasks.hydrate_edges/1` BEFORE projection (see
      `Barkpark.EdgeProjector.ProjectorWorker`). Each hydrated row carries its
      real `:kind` (`"blocks"` | `"discovered-from"`) which is mapped STRAIGHT
      THROUGH — never hardcoded `"blocks"`. Both kinds are whitelisted in
      `Barkpark.Content.Edge`, so they pass changeset validation.
    * `content.parent_id` — NOT projected here. The task schema declares
      `parent_id` as a `"reference"` field, so the CORE extractor
      (`Barkpark.Content.Edges.extract_edges/2`) already projects it as kind
      `parent_id` — the source-field-name convention every reference edge
      follows. This callback used to emit a SECOND edge for the same
      relationship under kind `parent`, so every parented task carried two
      rows to one parent (measured 2026-09-18: 7062 published tasks carry
      `parent_id`). That clause is GONE; do not reintroduce it. The core edge
      is the one with reach — it also drives `?expand=parent_id`, the Studio
      typeahead and the dangling report.
    * `content.wave_paper` and `content.papers` — the paper this task cites →
      one edge per distinct target, `kind` = the source field name. Neither key
      reaches the CORE extractor as an edge (`wave_paper` is undeclared;
      `papers` is a bare `"array"`, not `arrayOf reference`), so without this
      they contributed nothing to the graph. `design_doc` is a declared
      `reference` and is projected by the core extractor, NOT here — a task
      citing one paper through several keys gets one edge per key, which is
      what `Tasks.Expectations.driven_tasks/2` reports as its `via` list. See
      `paper_citation_edges/2` for the measured corpus impact and for why this
      rides the plugin callback rather than a schema `reference` declaration.

  When `doc.task_edges` is absent (an un-hydrated payload — e.g. a task saved
  outside the projector worker, or a non-task doc), NO dependency edge is
  emitted: the dead `content.dependencies` key is NEVER read, so an un-hydrated
  task simply contributes only its paper-citation edges until the worker
  re-hydrates it on the next rebuild. The core Projector pass resolves dangling targets; this
  callback never does. Guards a `nil` `ctx.doc` (the `{nil, nil, nil, :none}`
  entry skips the registration-time fingerprint, so a nil-doc crash would only
  surface at collection time) → returns `prev` unchanged.
  """
  @impl Barkpark.Plugin
  def resolve_extract_edges(prev, ctx) do
    case Map.get(ctx, :doc) do
      nil -> prev
      doc -> prev ++ extract_edges(doc, ctx)
    end
  end

  @impl Barkpark.Plugin
  def extract_edges(nil, _ctx), do: []

  def extract_edges(doc, _ctx) do
    doc_id = Map.get(doc, :doc_id) || Map.get(doc, "doc_id")
    content = Map.get(doc, :content) || Map.get(doc, "content") || %{}

    if is_binary(doc_id) do
      from_id = Barkpark.Content.published_id(doc_id)

      dep_edges = dep_edges_from_task_edges(doc, from_id)
      paper_edges = paper_citation_edges(content, from_id)

      dep_edges ++ paper_edges
    else
      []
    end
  end

  # Read the HYDRATED `task_edges` rows off the payload. The worker attaches
  # them as `doc.task_edges` — a list of `%{to_id: <doc_id>, kind: <kind>}` maps
  # (PKs already resolved back to doc_ids by `hydrate_edges/1`). Each row's real
  # `kind` is carried straight through (NEVER hardcoded "blocks"), so both
  # `blocks` AND `discovered-from` edges surface. An un-hydrated payload (no
  # `:task_edges` key) yields []. NEVER reads `content.dependencies` (DEAD KEY).
  defp dep_edges_from_task_edges(doc, from_id) do
    doc
    |> hydrated_task_edges()
    |> Enum.flat_map(fn row ->
      to = Map.get(row, :to_id) || Map.get(row, "to_id")
      kind = Map.get(row, :kind) || Map.get(row, "kind")

      if is_binary(to) and to != "" and is_binary(kind) and kind != "" do
        [
          %{
            from_id: from_id,
            to_id: Barkpark.Content.published_id(to),
            kind: kind,
            plugin_source: "tasks"
          }
        ]
      else
        []
      end
    end)
  end

  defp hydrated_task_edges(doc) do
    case Map.get(doc, :task_edges) || Map.get(doc, "task_edges") do
      rows when is_list(rows) -> rows
      _ -> []
    end
  end

  # ── Paper citations: `wave_paper` + `papers` (graph-papers) ────────────────
  #
  # A task points at a Paper through FOUR keys, not three. Any census that
  # enumerates three is wrong — this is the list:
  #
  #   * `design_doc` — declared `"type" => "reference"` on the task schema, so
  #     `Content.Edges.extract_edges/2` projects it. Untouched here.
  #   * `papers` — declared `"type" => "array"`. `extract_field_edges/2` matches
  #     only `"reference"` and `"arrayOf"`-of-`"reference"`; a bare `"array"`
  #     falls to its catch-all `[]` clause.
  #   * `wave_paper` — not declared on the task schema at all, so it is never in
  #     the `fields` list the core extractor folds over. The epic-cycle harness
  #     is its only writer.
  #   * `parent_id` — the FOURTH channel, and the one every earlier census
  #     missed. It is a declared `"reference"` (kind `parent_id`, projected by
  #     the core extractor, NOT here), nominally `refType: "task"`, but it is
  #     legitimately used to hang a task off a PAPER as an epic anchor.
  #     MEASURED on the live corpus 2026-09-18: of 293 distinct `parent_id`
  #     targets, 7 are published papers — `authoring-excellence` (54 children),
  #     `theme-system` (20), `preview-contract` (8), `sp-cond-format` (6),
  #     `important-paper-quality-wave-2-paper-2026-07-31` (5), `sp-sort-filter`
  #     (3), `barkpark-chronicle` (2). Five of those seven doc_ids ALSO name a
  #     published task, so only two are paper-ONLY targets; the schema field
  #     carries `"refTypeTolerant" => true` so neither shape false-flags
  #     dangling (see `Barkpark.Content.Edges`).
  #
  # MEASURED on the live corpus (2026-08-24, 7249 published tasks / 1015
  # published papers): 213 tasks carry `design_doc`, 412 carry `papers`, 4320
  # carry `wave_paper`. Distinct papers reachable through `bp graph tasks` was
  # 24; the three keys together cite 564. Every wave paper the epic-cycle
  # harness has written was disconnected from its own wave.
  #
  # WHY HERE AND NOT ON THE SCHEMA. Taking the plugin-callback route keeps two
  # properties the schema route would break — `papers` stays the
  # v1 read-only array whose sole writer is `POST /v1/tasks/:id/papers` (and its
  # `check_optional_string_list` validation), and `wave_paper` stays undeclared,
  # so declaring it does not hand 4320 rows an editable Studio input on a field
  # the harness owns. `design_doc` also stays the ONE single-reference field, so
  # `?expand=design_doc` is unaffected. `parent_id` went the OTHER way for the
  # opposite reason: it is already a schema `reference` whose declaration buys
  # `?expand=parent_id` and the Studio typeahead, so the plugin's duplicate
  # clause was the one to retire.
  #
  # `kind` IS the source field name, matching the graph-edge-seam convention the
  # core extractor follows, so `Tasks.Expectations.driven_tasks/2` reports the
  # citing channel in its `via` list. That reader is kind-agnostic and already
  # documents the multi-channel case ("a task may cite the paper via more than
  # one field"), so nothing downstream needed a change to read these.
  defp paper_citation_edges(content, from_id) do
    wave_edges =
      content
      |> Map.get("wave_paper")
      |> List.wrap()
      |> paper_edges(from_id, "wave_paper")

    list_edges =
      content
      |> Map.get("papers")
      |> List.wrap()
      |> paper_edges(from_id, "papers")

    wave_edges ++ list_edges
  end

  # One edge per non-blank id. Deduped on the resolved target because
  # `content_edges` is unique on `(from_id, to_id, kind)` — a `papers` list that
  # names the same paper twice (or names both `slug` and `drafts.slug`, which
  # `published_id/1` collapses to one target) must not emit a colliding pair.
  defp paper_edges(values, from_id, kind) do
    values
    |> Enum.filter(&(is_binary(&1) and String.trim(&1) != ""))
    |> Enum.map(&Barkpark.Content.published_id(String.trim(&1)))
    |> Enum.uniq()
    |> Enum.map(fn to_id ->
      %{from_id: from_id, to_id: to_id, kind: kind, plugin_source: "tasks"}
    end)
  end

  @doc """
  Hydrate a task document's payload with its authoritative `task_edges` rows so
  the PURE `extract_edges/2` callback can project them WITHOUT a DB call.

  This is the seam that resolves the purity-vs-correctness contradiction: the
  real dependency data lives in the `task_edges` table (keyed on
  `documents.id`), but `extract_edges/2` must be pure. The EdgeProjector worker
  — which already touches the DB to list the corpus — calls this on each task
  doc BEFORE handing it to the projector. It:

    1. resolves the doc's PK (`documents.id`) — a `%Document{}` already carries
       it as `:id`;
    2. fetches the doc's OUTBOUND `task_edges` rows (`Tasks.edges(pk, direction:
       :outbound, kind: :all)` — every kind, not just `:blocks`);
    3. maps each row's `to_id` (a PK) back to its `doc_id` string, carrying the
       row's `kind`;
    4. attaches the result as `doc.task_edges` (`[%{to_id: doc_id, kind: kind}]`).

  Only `type == "task"` docs are hydrated; any other doc (or a doc whose PK
  cannot be resolved) is returned UNCHANGED. Returns the (possibly hydrated)
  doc.
  """
  @spec hydrate_edges(map()) :: map()
  def hydrate_edges(doc) when is_map(doc) do
    if task_doc?(doc) do
      case doc_pk(doc) do
        pk when is_binary(pk) ->
          rows =
            pk
            |> Barkpark.Tasks.edges(direction: :outbound, kind: :all)
            |> Enum.flat_map(&edge_row_to_payload/1)

          put_task_edges(doc, rows)

        _ ->
          doc
      end
    else
      doc
    end
  end

  def hydrate_edges(doc), do: doc

  @doc """
  Batched `hydrate_edges/1` over a whole corpus — the EdgeProjector rebuild
  path. Per-doc result identical, but the DB cost is FLAT instead of per-doc:
  ONE outbound `task_edges` query over every task doc's PK (all kinds) plus
  ONE `documents` id→doc_id map for the targets — was one `Tasks.edges/2`
  query per task doc plus one `Repo.get/2` per edge row (the rebuild-path
  N+1). Non-task docs, and task docs with no resolvable PK, pass through
  UNCHANGED; input order is preserved.
  """
  @spec hydrate_edges_batch([map()]) :: [map()]
  def hydrate_edges_batch(docs) when is_list(docs) do
    pks =
      docs
      |> Enum.filter(&task_doc?/1)
      |> Enum.map(&doc_pk/1)
      |> Enum.filter(&is_binary/1)
      |> Enum.uniq()

    if pks == [] do
      docs
    else
      payloads_by_pk = task_edge_payloads_by_pk(pks)

      Enum.map(docs, fn doc ->
        with true <- is_map(doc) and task_doc?(doc),
             pk when is_binary(pk) <- doc_pk(doc) do
          put_task_edges(doc, Map.get(payloads_by_pk, pk, []))
        else
          _ -> doc
        end
      end)
    end
  end

  # ONE outbound task_edges query over all task PKs + ONE Document id→doc_id
  # map for the targets; rows whose target row no longer exists are dropped
  # (mirrors edge_row_to_payload/1). Grouped by from_id for the per-doc attach.
  defp task_edge_payloads_by_pk(pks) do
    import Ecto.Query, only: [from: 2]

    edge_rows =
      Barkpark.Repo.all(from(e in Barkpark.Tasks.Edge, where: e.from_id in ^pks))

    doc_id_by_pk =
      case edge_rows |> Enum.map(& &1.to_id) |> Enum.uniq() do
        [] ->
          %{}

        to_pks ->
          from(d in Barkpark.Content.Document,
            where: d.id in ^to_pks,
            select: {d.id, d.doc_id}
          )
          |> Barkpark.Repo.all()
          |> Map.new()
      end

    edge_rows
    |> Enum.group_by(& &1.from_id)
    |> Map.new(fn {from_pk, rows} ->
      payloads =
        Enum.flat_map(rows, fn row ->
          case Map.get(doc_id_by_pk, row.to_id) do
            to_doc_id when is_binary(to_doc_id) -> [%{to_id: to_doc_id, kind: row.kind}]
            _ -> []
          end
        end)

      {from_pk, payloads}
    end)
  end

  # Map a `task_edges` row (PK-keyed) to the payload shape the pure callback
  # reads: `%{to_id: <doc_id>, kind: <kind>}`. Resolves the `to_id` PK back to
  # its `doc_id` string; drops the row if the target row no longer exists.
  defp edge_row_to_payload(%Barkpark.Tasks.Edge{to_id: to_pk, kind: kind}) do
    case Barkpark.Repo.get(Barkpark.Content.Document, to_pk) do
      %Barkpark.Content.Document{doc_id: to_doc_id} when is_binary(to_doc_id) ->
        [%{to_id: to_doc_id, kind: kind}]

      _ ->
        []
    end
  end

  defp edge_row_to_payload(_), do: []

  defp task_doc?(doc) do
    (Map.get(doc, :type) || Map.get(doc, "type") || Map.get(doc, "_type")) == "task"
  end

  defp doc_pk(%Barkpark.Content.Document{id: id}) when is_binary(id), do: id
  defp doc_pk(doc), do: Map.get(doc, :id) || Map.get(doc, "id")

  defp put_task_edges(%Barkpark.Content.Document{} = doc, rows),
    do: Map.put(doc, :task_edges, rows)

  defp put_task_edges(doc, rows) when is_map(doc), do: Map.put(doc, :task_edges, rows)
end
