defmodule Barkpark.Tasks.Criteria do
  @moduledoc """
  Per-task acceptance-criteria progress — the `{met, total}` counter behind
  the task-chip `2/5` segment (wire spec
  `portabledoc-inline-liveref-taskchip-wire` §4) and the `criteria_progress`
  field on the `/v1/tasks` envelopes (lvw-t6).

  Semantics (wire §4, amended — read & surface only, never a gate):

    * an entry counts as MET only when its `met` key is EXACTLY `true` —
      a missing `met`, `"yes"`, `1`, or any other non-`true` value counts
      as UNMET, never crashes. `Barkpark.Tasks.Validation` enforces only
      "list of maps" (top-level shape), so entries may be arbitrary garbage;
      a non-map entry also counts as unmet.
    * criteria absent, `nil`, `[]`, or non-list garbage → `nil` — the
      consumer OMITS the progress segment entirely, never renders `0/0`.

  Pure functions, no DB. The single owner of this computation — the t7
  chip resolver (Elixir pre-resolve pass), the tasks API envelope, and the
  Studio checklist badge all call here.
  """

  alias Barkpark.Content.Document

  @doc """
  Computes `%{met: m, total: t}` from a task's content map (or `%Document{}`),
  reading `content.acceptance_criteria`. Returns `nil` when criteria are
  absent, empty, or not a list — callers omit the segment, not "0/0".
  """
  # @canonical capability:task-criteria-progress aka:met,total,acceptance_criteria,checklist,progress doc:docs/setup/TASK-SYSTEM.md
  @spec progress(Document.t() | map() | nil) ::
          %{met: non_neg_integer(), total: pos_integer()} | nil
  def progress(%Document{content: content}), do: progress(content)

  def progress(%{} = content) do
    content
    |> fetch(:acceptance_criteria)
    |> of_list()
  end

  def progress(_), do: nil

  @doc """
  Computes `%{met: m, total: t}` from a raw `acceptance_criteria` value
  (the `[%{"criterion" => …, "met" => …, "evidence" => …}]` list). Same
  tolerance contract as `progress/1`; `nil` for anything but a non-empty
  list.
  """
  @spec of_list(term()) :: %{met: non_neg_integer(), total: pos_integer()} | nil
  def of_list(list) when is_list(list) and list != [] do
    %{met: Enum.count(list, &met?/1), total: length(list)}
  end

  def of_list(_), do: nil

  # `met` must be EXACTLY boolean true (wire §4). Entries arrive string-keyed
  # from the JSONB store; tolerate atom keys for in-memory callers, mirroring
  # Validation's fetch. Non-map entries are unmet by definition.
  defp met?(%{} = entry), do: fetch(entry, :met) == true
  defp met?(_), do: false

  @doc """
  Reports whether ONE acceptance-criteria entry is a MERGE GATE — a row the
  LEAD closes when the PR merges, never the builder. `Tasks.Stamp` refuses a
  builder's `met` flip on such a row without the explicit `--merge-gated`
  override (a builder flipping it fabricates a done before the PR exists).

  STRUCTURAL FIRST, PROSE ONLY AS A FALLBACK — and the fallback is deliberately
  WIDE. Read this before "improving" it; the narrowing has been proposed and
  measured-refuted twice.

    * `merge_gate: true`  → GATE. The authoritative signal, the same one
      `Tasks.Close.autostamp_merge_gate/6` keys on. Decides ALONE: a flagged
      row is a gate even when its prose never says so (measured 2026-08-22:
      **14 flagged criteria carry no marker wording at all** — every one of
      them a silent false PERMIT under a text-only guard).
    * `merge_gate: false` → NOT A GATE. An EXPLICIT author declaration that
      this row merely TALKS ABOUT merge-gating. This is the exemption door for
      the prose fallback's false positives: it is opt-in, per-row, and can
      never widen the hole, because only an author writing `false` can open it.
    * key absent → the prose convention decides, via `@merge_gate_worded`.

  WHY THE PROSE ARM IS WIDE AND MUST STAY WIDE. The two error directions are
  NOT symmetric: a false positive is a LOUD refusal the caller can override in
  one flag, while a false negative is a SILENT permit that lets a builder
  fabricate a lead's merge close and nothing ever objects. Re-measured over
  the live corpus 2026-09-17 (9062 rows, 38004 criteria; first measured
  2026-08-22 as 65 of 1853 = 3.51%):

    * 2668 criteria are marker-worded. 1360 carry an explicit `true` and 146
      an explicit `false` (23 of those marker-worded), so the prose arm alone
      decides 1587. Read by hand, **66 merely MENTION** merge-gating: 2.47%
      of the 2668, or 4.16% of the 1587 the prose arm decides (a seeded
      random 40 of the 1587 found 2, 5.0%, consistent). All loud, all
      overridable, all fixable by the author with `merge_gate: false` — yet
      that remedy's take-up is 23 marker-worded rows against 66 that need it.
      The rate held while structure took over.
    * position does NOT separate the two: of the 2026-08-22 sample's 65
      mentions one LEADS with the marker, while 43 genuine gates carry it
      mid-sentence ("LEAD-OWNED (merge-gated): PR merged to main"). An
      anchored/leading-only
      predicate would therefore MISS 43 real gates to save 64 loud refusals —
      trading a loud error for a silent one, the wrong way round.

  The `MERGE GATE` (no "D") spelling is included for the same reason: it was
  absent from the original predicate, and adding it converts **120 genuine
  gates that this guard silently permitted** into refusals, at a cost of 18
  further loud false positives. `Plugins.Tasks`'s authoring nag keeps its OWN,
  deliberately NARROW leading-position regex — do not unify them: there a
  false positive nags an innocent author, so the asymmetry is reversed.
  """
  # @canonical capability:merge-gate-criterion-predicate aka:merge_gated,merge-gated,isMergeGatedText,merge gate,lead closes,stampMergeGateBlocked doc:docs/setup/TASK-SYSTEM.md
  @spec merge_gated?(term()) :: boolean()
  def merge_gated?(%{} = entry) do
    case fetch(entry, :merge_gate) do
      true -> true
      false -> false
      _ -> worded_merge_gate?(fetch(entry, :criterion))
    end
  end

  def merge_gated?(_), do: false

  # An explicit SUPERSET of the predicate this replaced (`isMergeGatedText`:
  # contains "MERGE-GATED" or "MERGE GATED", case-insensitively). The first
  # alternative reproduces it verbatim; the second adds the "MERGE GATE" /
  # "MERGE-GATE" spelling it missed. Written as a union, not a rewrite, so the
  # "never narrower" property is readable off the pattern itself.
  @merge_gate_worded ~r/MERGE[-\s]GATED|MERGE[-\s]GATE\b/i

  defp worded_merge_gate?(text) when is_binary(text),
    do: Regex.match?(@merge_gate_worded, text)

  defp worded_merge_gate?(_), do: false

  # THE NARROW PREDICATE: the marker OPENS the criterion. One home for the
  # pattern the authoring nag (`Barkpark.Plugins.Tasks`) and the birth flag
  # (`flag_leading_merge_gates/1`) both read, so the two cannot disagree about
  # what "a leading MERGE-GATED" is.
  @merge_gate_lead ~r/^\s*[\[\(]?\s*\*{0,2}\s*MERGE[-\s]GATED\b/i

  @doc """
  True when the `MERGE-GATED` marker OPENS `text`. An optional `[`/`(` and up
  to two `*` may precede it. This is a DECLARATION, as opposed to a criterion
  that mentions gating somewhere in its prose. Anchored at the start, so a
  prefix of the criterion decides it identically.
  """
  @spec leading_merge_gate_marker?(term()) :: boolean()
  def leading_merge_gate_marker?(text) when is_binary(text),
    do: Regex.match?(@merge_gate_lead, text)

  def leading_merge_gate_marker?(_), do: false

  @doc """
  THE BIRTH FLAG (task-0ed428e843b83382, part 3 of the task-d1654bf0d20d5009
  ruling). This sets `"merge_gate" => true` on every criterion that opens with
  the marker and carries NO `merge_gate` key. Every other entry is returned
  unchanged. It also returns the zero-based indices it flagged.

  WHY IT IS SAFE TO ACT ON POSITION, measured over the live ledger on
  2026-10-03 (every published task, 40,977 criteria, 3,047 of them worded
  as a merge gate in any spelling):

      wording                              flag true  flag false  absent
      opens with MERGE-GATED     (2580)       1262          7       1311
      opens with "MERGE GATE"    (253)         103          0        150
      marker buried in prose     (214)          11         21        182

  Where an author answered the question explicitly, a MERGE-GATED marker
  that opens the criterion meant a gate 1262 times in 1269 (99.4%). A buried
  marker meant NOT a gate 21 times in 32. Position is what separates a
  declaration from a mention, and the authors who flagged by hand agree. Two
  verbatim buried cases show what flagging a mention would do. "The four
  lead-gated rows are adjudicated `open` — NOT closed …" would be stamped met
  on a merge, which asserts the opposite of what it says. "Every
  machine-checkable merge gate is verified with `gh pr view` …" would be
  marked done by work nobody did. That is the fabricated done `Tasks.Close`
  refuses to permit off wording, so a buried marker is never flagged.

  The "MERGE GATE" spelling (no -D) is left alone ON PURPOSE. It is outside
  the marker the ruling names, and the nag shares this predicate. A miss
  costs one unflagged row its author can still flag, whereas a false flag
  costs a fabricated done.

  DECLARED INTENT ALWAYS WINS. An entry that carries `merge_gate` at all,
  `true` or `false`, is never touched. `false` is the documented exemption
  door: 7 leading-marker criteria on the ledger use it.

  It runs on a task's BIRTH only (`Barkpark.Content.Writer`). It is NOT a
  backfill. The 1311 existing unflagged leading rows are a separate question
  with a separate blast radius.
  """
  @spec flag_leading_merge_gates(term()) :: {term(), [non_neg_integer()]}
  def flag_leading_merge_gates(list) when is_list(list) do
    {entries, flagged} =
      list
      |> Enum.with_index()
      |> Enum.map_reduce([], fn {entry, i}, acc ->
        if birth_flaggable?(entry) do
          {Map.put(entry, gate_key(entry), true), [i | acc]}
        else
          {entry, acc}
        end
      end)

    {entries, Enum.reverse(flagged)}
  end

  def flag_leading_merge_gates(other), do: {other, []}

  defp birth_flaggable?(%{} = entry) do
    not Map.has_key?(entry, "merge_gate") and not Map.has_key?(entry, :merge_gate) and
      leading_merge_gate_marker?(fetch(entry, :criterion))
  end

  defp birth_flaggable?(_), do: false

  # Write the flag in the entry's own key style: an atom-keyed entry (an
  # in-process caller) must not end up carrying both "criterion" spellings.
  defp gate_key(entry),
    do: if(Map.has_key?(entry, :criterion), do: :merge_gate, else: "merge_gate")

  @doc """
  The COMPACT PER-CRITERION STATE SEQUENCE — one character per acceptance
  criterion, in checklist order — for a caller that must render the
  per-criterion ladder without shipping the criteria themselves.

      "m"  MET            — `met` is EXACTLY boolean `true` (`met?/1`)
      "a"  ATTEMPTED      — unmet, but carrying at least one well-formed
                            honest-miss entry in `attempts[]` (charter D8)
      "o"  OPEN           — unmet and untouched

  WHY THIS EXISTS. `progress/1` answers `%{met: m, total: t}` — a FRACTION
  with no per-item state — and the board's ladder
  (`internal/taskboard/components.go`, `criteriaLadder`) draws one rung per
  criterion off each item's own state. A fraction cannot rebuild a ladder, so
  a projection that drops `content.acceptance_criteria` collapses every row's
  ladder unless it carries this sequence beside the fraction. It carries NO
  criterion text, NO evidence and NO attempt notes — which is the entire
  point: it is bounded at one byte per criterion.

  THE "a" PREDICATE MIRRORS THE CONSUMER EXACTLY. `decodeAttempts`
  (`internal/taskboard/fetch.go`) keeps an attempt only when the entry is a
  MAP; a non-list `attempts`, or a list of scalars, decodes to no attempts and
  therefore to no amber rung. This function applies the same rule, so the
  sequence and a full-view decode of the same row agree rung for rung.

  Same omission law as `progress/1`: `nil` for absent, empty or non-list
  criteria — the caller omits the segment, never an empty string.
  """
  @spec marks(Document.t() | map() | nil) :: binary() | nil
  def marks(%Document{content: content}), do: marks(content)

  def marks(%{} = content) do
    content
    |> fetch(:acceptance_criteria)
    |> marks_of_list()
  end

  def marks(_), do: nil

  @doc """
  `marks/1` over a raw `acceptance_criteria` value. Same tolerance contract:
  `nil` for anything but a non-empty list.
  """
  @spec marks_of_list(term()) :: binary() | nil
  def marks_of_list(list) when is_list(list) and list != [] do
    Enum.map_join(list, "", &mark/1)
  end

  def marks_of_list(_), do: nil

  defp mark(entry) do
    cond do
      met?(entry) -> "m"
      attempted?(entry) -> "a"
      true -> "o"
    end
  end

  # An attempt counts only when it is a MAP — the exact tolerance of the Go
  # consumer's decodeAttempts, which skips every non-map element.
  defp attempted?(%{} = entry) do
    case fetch(entry, :attempts) do
      list when is_list(list) -> Enum.any?(list, &is_map/1)
      _ -> false
    end
  end

  defp attempted?(_), do: false

  @doc """
  Fetches the entry at `index` from a raw `acceptance_criteria` list, or `nil`
  when the list or the index is unusable. Lets a guard ask "is the row I am
  about to flip a merge gate?" without duplicating list-shape tolerance.
  """
  @spec at(term(), term()) :: map() | nil
  def at(list, index)
      when is_list(list) and is_integer(index) and index >= 0 do
    case Enum.at(list, index) do
      %{} = entry -> entry
      _ -> nil
    end
  end

  def at(_, _), do: nil

  @doc """
  The document door's writer stamp on a task's criteria (task-f029755fe1bf75c2).
  The body is `Tasks.CriteriaReview.stamp_rewriters/3`; it is reached through
  this module because `Content.Writer` already calls it.
  """
  @spec stamp_rewriters(list(), term(), map()) :: list()
  defdelegate stamp_rewriters(list, was_content, by), to: Barkpark.Tasks.CriteriaReview

  # String key first (the persisted shape), atom fallback — via Map.fetch so a
  # present-but-false value is not masked (the Validation.fetch precedent).
  defp fetch(map, key) when is_atom(key) do
    case Map.fetch(map, Atom.to_string(key)) do
      {:ok, v} -> v
      :error -> Map.get(map, key)
    end
  end
end
