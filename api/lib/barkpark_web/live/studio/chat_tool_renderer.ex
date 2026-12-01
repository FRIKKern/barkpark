defmodule BarkparkWeb.Studio.ChatToolRenderer do
  @moduledoc """
  Renders a Studio-chat tool-call row the way the Claude Code terminal does:
  file-mutating tool calls become real colored line diffs (`+` added, `-`
  removed, unchanged context dim) beneath the `●` tool header.

  ## Dispatch on SHAPE, never on tool NAME

  The tool name is host-binary-dependent — the cmux fork emits `Agent` where
  vanilla Claude Code emits `Task`, and lacks `TodoWrite`/`MultiEdit` entirely.
  So `classify/1` keys on the INPUT MAP's shape (wire-proven on v2.1.205):

    * `%{"file_path", "old_string", "new_string"}`  → `:edit`  (line diff)
    * `%{"file_path", "content"}`                    → `:write` (all-added)
    * `%{"file_path", "edits" => [_ | _]}`           → `:multi_edit` (stacked
      hunks, defensive — unverified on this host)
    * anything else                                   → `:generic` (no diff;
      the caller keeps the existing `●`/`⎿` row)

  A tool renamed by the host binary but carrying an Edit-shaped input STILL
  renders a diff — the whole point of shape dispatch.

  ## One diff engine

  Diffs come from `Barkpark.Papers.TextDiff.diff_lines/2` (DP-LCS, `op ∈ =/+/-`
  per line). We never add a second Myers/diff engine (capability-dup). Chrome is
  emitted design tokens only (`--ok`/`--ok-soft` add, `--danger`/`--danger-soft`
  removed) so `scripts/studio-literal-check.sh` stays green.

  ## Honest truncation is a RENDER concern only

  A diff over `@collapsed_budget` DRAWABLE lines (gap separators never spend
  budget — charter D40) collapses behind a `<details>` (exactly like the
  existing `⎿` output block): the first 20 drawable lines stay in the summary
  with an accurate `+N more lines` (drawable rows only), the rest reveals on
  expand. Persistence
  (recorder.ex) keeps the FULL input verbatim, so a reopened session replays the
  identical diff — truncation never touches the store.

  ## TodoWrite living checklist (charter D39)

  A TodoWrite-shaped call renders as ONE ☐/◐/☒ card that updates in place
  across a turn: the Recorder collapses every TodoWrite of a turn into one
  persisted row and the ChatLive reducer supersedes the in-memory card, so both
  live and replay reach `todo_card/1` with the turn's LATEST list. Tolerant of
  the modern `{content, status, activeForm}` and legacy
  `{content, status, priority, id}` item shapes.

  ## Task / agent spawns (charter D40)

  A sub-agent SPAWN is any `tool_use` that is named `Task`/`Agent` OR carries
  the `{description, prompt, subagent_type}` input shape under any name. The
  spawn row draws the `description` prominent; every frame the sub-agent emits
  carries a top-level `parent_tool_use_id` equal to the spawn's id, and those
  child rows render INDENTED beneath it, live and on replay.
  """
  use Phoenix.Component

  alias Barkpark.Chat.ToolRows
  alias Barkpark.Papers.TextDiff
  alias BarkparkWeb.Studio.TokensGen

  # Lines shown before a diff collapses behind a details/summary. The terminal
  # shows a compact hunk; anything larger folds with an honest overflow count.
  @collapsed_budget 20

  @doc """
  Classify a tool-call input map by SHAPE — thin delegation to the core
  `Barkpark.Chat.ToolRows.classify/1` (the pure derivation lives in core so this
  web module no longer owns it; every caller stays unchanged).
  """
  @spec classify(map() | any()) :: :edit | :write | :multi_edit | :generic
  defdelegate classify(input), to: ToolRows

  @doc "True when the input is a file-mutation shape we render as a diff (core delegation)."
  @spec diff?(map() | any()) :: boolean()
  defdelegate diff?(input), to: ToolRows

  @doc """
  Render the diff for a diff-shaped tool input. A non-diff shape (or an input
  that produces no diff lines) renders nothing — the caller's generic `●`/`⎿`
  row already stands on its own.
  """
  attr :input, :map, required: true

  def tool_diff(assigns) do
    lines = build_lines(assigns.input)
    drawable = Enum.count(lines, &(&1.op != "gap"))
    {head, rest} = budget_split(lines)

    assigns =
      assign(assigns,
        head: head,
        rest: rest,
        added: Enum.count(lines, &(&1.op == "+")),
        removed: Enum.count(lines, &(&1.op == "-")),
        overflow: max(drawable - @collapsed_budget, 0),
        over?: drawable > @collapsed_budget,
        empty?: lines == []
      )

    ~H"""
    <div
      :if={not @empty?}
      class="text-xs"
      style="font-family: var(--font-mono); margin: 4px 0 0 16px; background: var(--muted-surface); border-radius: 6px; padding: 6px 8px; overflow-x: auto; line-height: 1.5;"
    >
      <div class="text-dim" style="font-size: 11px; margin-bottom: 4px;">
        <span style="color: var(--ok);">+<%= @added %></span>
        <span style="color: var(--danger);">−<%= @removed %></span>
      </div>
      <%= if @over? do %>
        <details>
          <summary style="cursor: pointer; list-style: none;">
            <.diff_rows lines={@head} />
            <div class="text-dim" style="font-size: 11px; padding: 1px 0;">
              … +<%= @overflow %> more lines
            </div>
          </summary>
          <.diff_rows lines={@rest} />
        </details>
      <% else %>
        <.diff_rows lines={@head} />
      <% end %>
    </div>
    """
  end

  # One rendered `<div>` per diff line, tokenized by op. Context lines are dim;
  # added/removed carry the soft-background + role-color pair.
  attr :lines, :list, required: true

  defp diff_rows(assigns) do
    ~H"""
    <div
      :for={line <- @lines}
      style={row_style(line.op)}
    ><%= prefix(line.op) %><%= line.text %></div>
    """
  end

  # ── internals ──────────────────────────────────────────────────────────────

  # Split the diff after the budget-th DRAWABLE row (charter D40): a `gap` hunk
  # separator never spends budget — it rides free in the head — and never stays
  # in the summary once the budget is spent (a gap at or past the fold belongs
  # to the `<details>` tail it separates). The overflow footnote counts
  # undisplayed DRAWABLE rows only. Mirrors Components.chat_diff_budget_split/1
  # (string-keyed twin) plus chat_blocks.go and mobile chat.tsx.
  defp budget_split(lines) do
    {head, rest, _drawn} =
      Enum.reduce(lines, {[], [], 0}, fn line, {head, rest, drawn} ->
        if drawn < @collapsed_budget do
          {[line | head], rest, drawn + if(line.op == "gap", do: 0, else: 1)}
        else
          {head, [line | rest], drawn}
        end
      end)

    {Enum.reverse(head), Enum.reverse(rest)}
  end

  # Build the flat diff-line list from the input shape, reusing TextDiff — the
  # ONE line-diff engine. `diff_lines/2` tolerates nil, so a defensively-missing
  # MultiEdit field yields no lines rather than crashing.
  defp build_lines(input) do
    case classify(input) do
      :edit ->
        TextDiff.diff_lines(input["old_string"], input["new_string"])

      :write ->
        # A fresh Write is a pure addition: every content line is `+`.
        TextDiff.diff_lines("", input["content"])

      :multi_edit ->
        multi_edit_lines(input["edits"])

      :generic ->
        []
    end
  end

  # Stack each edit's hunk, separated by a faint gap row. Defensive: MultiEdit is
  # unverified on this host, so a malformed edit entry contributes an empty hunk
  # instead of raising. A side that is not a string (a number, a list) diffs
  # as empty, since TextDiff splits only strings.
  defp multi_edit_lines(edits) when is_list(edits) do
    edits
    |> Enum.filter(&is_map/1)
    |> Enum.map(&{text_side(&1["old_string"]), text_side(&1["new_string"])})
    |> TextDiff.diff_many()
    |> Enum.reject(&(&1 == []))
    |> Enum.intersperse([%{op: "gap", text: ""}])
    |> List.flatten()
  end

  defp multi_edit_lines(_), do: []

  defp text_side(text) when is_binary(text), do: text
  defp text_side(_), do: nil

  defp row_style("+"),
    do:
      "color: var(--ok); background: var(--ok-soft); white-space: pre-wrap; overflow-wrap: anywhere; padding: 0 2px;"

  defp row_style("-"),
    do:
      "color: var(--danger); background: var(--danger-soft); white-space: pre-wrap; overflow-wrap: anywhere; padding: 0 2px;"

  defp row_style("gap"),
    do: "border-top: 1px solid var(--border-muted); margin: 4px 0; height: 0;"

  defp row_style(_),
    do: "color: var(--fg-dim); white-space: pre-wrap; overflow-wrap: anywhere; padding: 0 2px;"

  defp prefix("+"), do: "+ "
  defp prefix("-"), do: "- "
  defp prefix("gap"), do: ""
  defp prefix(_), do: "  "

  # ═══ TodoWrite living checklist (charter D39) ═══════════════════════════════

  @doc """
  Normalize a TodoWrite-shaped `input` into a display list of
  `%{content, status, active_form}` — thin delegation to
  `Barkpark.Chat.ToolRows.parse_todos/1` (the pure derivation lives in core).
  """
  @spec parse_todos(any()) :: [
          %{content: String.t(), status: atom(), active_form: String.t() | nil}
        ]
  defdelegate parse_todos(input), to: ToolRows

  @doc """
  The living checklist card (charter D39). `@todos` is a `parse_todos/1` list;
  an empty list still renders the header + an honest "no items" line, never a
  blank box. Evergreen tokens only (`var(--…)`), so `studio-literal-check` passes.
  """
  attr :todos, :list, required: true

  def todo_card(assigns) do
    ~H"""
    <div style="font-family: var(--font-mono);">
      <div class="text-xs" style="overflow-wrap: anywhere;">
        <span style="color: var(--primary);">●</span>
        <span>Update todos</span>
        <span :if={@todos != []} style="opacity: 0.6;"> · <%= todo_progress(@todos) %></span>
      </div>
      <ul
        :if={@todos != []}
        style="list-style: none; margin: 4px 0 0; padding: 0 0 0 16px; display: flex; flex-direction: column; gap: 2px;"
      >
        <li :for={todo <- @todos} class="text-xs">
          <div style="display: flex; gap: 6px; align-items: baseline;">
            <span aria-hidden="true" style={todo_glyph_style(todo.status)}>
              <%= todo_glyph(todo.status) %>
            </span>
            <span style={todo_text_style(todo.status)} data-gutter-text><%= todo.content %></span>
          </div>
          <div
            :if={todo.status == :in_progress and todo.active_form}
            class="text-dim"
            style="padding-left: 20px; opacity: 0.75;"
          >
            → <%= todo.active_form %>
          </div>
        </li>
      </ul>
      <div :if={@todos == []} class="text-xs text-dim" style="padding-left: 16px;">
        ⎿ no items
      </div>
    </div>
    """
  end

  # ── glyphs + styling (the terminal's checklist marks) ──────────────────────

  # ── the tool row's SETTLE-GATED gutter glyph (transcript tool rows) ─────────
  #
  # A transcript tool row's gutter used to be a constant `●` with no completion
  # semantics — the agents rail already flipped its kind-glyph to ✓/✕ on settle,
  # the rows never did. Two gates, both required, both provable:
  #
  #   SETTLE gate     — the glyph stays NEUTRAL (`●`) for the whole time the row's
  #                     TURN is live. A `tool_result` that lands mid-turn does NOT
  #                     flip it: the turn is still running, and a row that reads
  #                     "done" while its turn can still fail is a lie the terminal
  #                     never tells. Only the turn's terminal `result` frame
  #                     settles the row (`turn_settled`).
  #   PROVENANCE gate — after the settle, ONLY a row that actually carries a
  #                     `tool_result` may claim ✓. A row whose result never
  #                     arrived (the CLI died, the turn was interrupted, the frame
  #                     was dropped) stays NEUTRAL forever — never a fabricated ✓.
  #
  # `tool_error` is written only when a `tool_result` block arrived carrying
  # `is_error: true`, so ✗ is provenance-gated by construction.
  #
  # PURE and single-owner: the Studio row (live + replay) and the Go TUI
  # (`internal/chat` toolRowGlyph) run this SAME truth table over the SAME three
  # envelope facts — `turn_settled` / `tool_error` / `output` — which
  # `chat_controller.message_json` already ships verbatim in every row's
  # `metadata`. The glyph is row-ENVELOPE chrome, not block content (see the PR
  # body): the majority of tool rows (Bash/Read/Grep) project NO block at all.
  # (Search vocabulary: the tool row's GUTTER GLYPH / settled tick / tool row
  # check — this pair is its one owner; the rail's `rail_agent_glyph` and the
  # checklist's `todo_glyph` are different rows entirely.)
  #
  @doc """
  The settle-gated gutter glyph for one transcript tool row: `●` while the row's
  turn is live OR its result never arrived, `✓` once the turn settled with a
  non-error result, `✗` once it settled with an error result.

  Takes the LiveView's tool-row message map (atom keys), which both the live
  append path and `replay_message/2` build from the same three facts.
  """
  @spec settle_glyph(map()) :: String.t()
  def settle_glyph(message) when is_map(message) do
    case settle_state(message) do
      :ok -> "✓"
      :error -> "✗"
      :pending -> "●"
    end
  end

  @doc """
  The tool row's settle STATE — `:pending` (neutral), `:ok`, or `:error`. The
  glyph, the color token, and the `data-tool-state` test hook all derive from
  this ONE cond, so a surface can never disagree with the glyph it draws.
  """
  @spec settle_state(map()) :: :pending | :ok | :error
  def settle_state(message) when is_map(message) do
    cond do
      # SETTLE gate: nothing flips while the turn is still running.
      Map.get(message, :turn_settled) != true -> :pending
      Map.get(message, :tool_error) == true -> :error
      # PROVENANCE gate: ✓ requires a result we actually received.
      is_binary(Map.get(message, :output)) and Map.get(message, :output) != "" -> :ok
      true -> :pending
    end
  end

  # ── the turn fold (task-8f904a88b9bc3d59) ───────────────────────────────────
  #
  # A settled turn's tool rows collapse under ONE header row. The three
  # functions below are that fold's whole vocabulary, and the Go twin
  # (`internal/chat/render.go` turnFoldKey/foldLabel/formatDuration) is a
  # line-for-line mirror of them, pinned byte-for-byte by the SHARED fixture
  # `api/test/support/fixtures/chat_fold_labels.json` which both suites read.
  # A label change that lands on one surface only reds the other surface's test.
  # (Search vocabulary: turn fold / fold-on-settle / "Worked for" header /
  # collapse tool rows / "You stopped after".)

  @doc """
  The fold GROUP KEY for one tool row — the turn it belongs to, or `nil` when
  the row's turn has not settled.

  `turn_settled_at` IS the identity: every row of one turn is stamped by ONE
  `settle_tool_rows/2` UPDATE, so they all carry the same instant, and the next
  turn's UPDATE carries a different one. Nothing is re-derived and no turn id
  had to be invented — a LIVE turn simply has no key, which is exactly why a
  live turn can never fold.
  """
  @spec turn_fold_key(map()) :: String.t() | nil
  def turn_fold_key(message) when is_map(message) do
    with true <- Map.get(message, :turn_settled) == true,
         key when is_binary(key) and key != "" <- Map.get(message, :turn_settled_at) do
      key
    else
      _ -> nil
    end
  end

  @doc """
  The fold header's label: `"Worked for 3m 12s"` for a turn that ran to its own
  end, `"You stopped after 42s"` for one a Stop ended. Reads `turn_outcome` and
  `turn_duration_ms` — both SERVER-stamped (`StudioChat.turn_settle_stamp/1`) —
  and never classifies anything itself.
  """
  @spec fold_label(map()) :: String.t()
  def fold_label(message) when is_map(message) do
    fold_label(Map.get(message, :turn_outcome), Map.get(message, :turn_duration_ms))
  end

  @doc """
  The label formatter, by outcome + duration. THE one place Studio builds this
  string (`internal/chat.foldLabel` is the one place `bp chat` builds it).
  """
  @spec fold_label(String.t() | nil, integer() | nil) :: String.t()
  def fold_label("interrupted", duration_ms),
    do: "You stopped after " <> format_duration(duration_ms)

  def fold_label(_outcome, duration_ms), do: "Worked for " <> format_duration(duration_ms)

  @doc """
  A turn duration as the fold header spells it: `42s`, `3m 12s`, `1h 4m 5s`.
  Sub-second and missing//negative durations read `0s` — an honest zero beats a
  blank header or a crash on a thinner frame.
  """
  @spec format_duration(integer() | nil) :: String.t()
  def format_duration(ms) when is_integer(ms) and ms > 0 do
    total = div(ms, 1000)
    h = div(total, 3600)
    m = rem(div(total, 60), 60)
    s = rem(total, 60)

    cond do
      h > 0 -> "#{h}h #{m}m #{s}s"
      m > 0 -> "#{m}m #{s}s"
      true -> "#{s}s"
    end
  end

  def format_duration(_ms), do: "0s"

  # ── the per-TURN files-changed aggregate (task-eb3a6938ecc8576c) ────────────
  #
  # U1 folds a settled turn under one header. This is what that header SAYS
  # about the turn's effect on the tree: the set of files the turn mutated, each
  # once, with the turn's TOTAL +/- for that path.
  #
  # DERIVED, never re-parsed: the fold walks the SAME `classify/1` shape
  # dispatch and the SAME `build_lines/1` the per-row diff already uses, so a
  # shape the row renders as a diff is exactly a shape the aggregate counts, and
  # the counts are the very lines the reader sees. `Barkpark.Papers.TextDiff` is
  # still the ONE diff engine — adding a second one is capability-dup, banned in
  # this module's own docs above.
  #
  # (Search vocabulary: files changed / per-turn file summary / turn file list /
  # files_changed / what did this turn touch.)

  @doc """
  The files one settled turn changed, as `[%{path:, added:, removed:}]` in
  FIRST-TOUCH order.

  One entry per PATH, not per tool call: a turn that edits the same file three
  times yields ONE entry whose `added`/`removed` are the SUM across those three
  edits. A non-mutating call (`classify/1` says `:generic` — Bash, Read, a
  TodoWrite, an Agent spawn) contributes nothing at all, which is why a turn
  that only read files renders no summary rather than an empty one.

  Order is the order each path was FIRST touched, so the list reads like the
  turn did; a later re-touch sums into the entry already standing, it never
  moves it.
  """
  @spec files_changed([map()]) :: [
          %{path: String.t(), added: non_neg_integer(), removed: non_neg_integer()}
        ]
  def files_changed(rows) when is_list(rows) do
    {order, tally} = Enum.reduce(rows, {[], %{}}, &tally_row/2)

    order
    |> Enum.reverse()
    |> Enum.map(fn path ->
      {added, removed} = Map.fetch!(tally, path)
      %{path: path, added: added, removed: removed}
    end)
  end

  def files_changed(_), do: []

  @doc """
  The summary text for an aggregate: `"1 file changed"` / `"3 files changed"`.
  THE one place Studio builds this string; an empty aggregate has no label
  because it draws no summary at all.
  """
  @spec files_changed_label([map()]) :: String.t()
  def files_changed_label(entries) when is_list(entries) do
    case length(entries) do
      1 -> "1 file changed"
      n -> "#{n} files changed"
    end
  end

  # One row's contribution. The `:generic` clause is the whole non-mutating
  # world: it returns the accumulator UNTOUCHED, so a read-only turn folds to [].
  defp tally_row(row, {order, tally} = acc) do
    input = row_input(row)

    case classify(input) do
      :generic ->
        acc

      _mutating ->
        path = input["file_path"]
        lines = build_lines(input)
        added = Enum.count(lines, &(&1.op == "+"))
        removed = Enum.count(lines, &(&1.op == "-"))

        case Map.fetch(tally, path) do
          {:ok, {a, r}} -> {order, Map.put(tally, path, {a + added, r + removed})}
          :error -> {[path | order], Map.put(tally, path, {added, removed})}
        end
    end
  end

  # A transcript row carries its tool input under `:input` live and `"input"`
  # when it came straight off the stored metadata map. Anything else is a row
  # with no tool call, which `classify/1` answers `:generic` for.
  defp row_input(row) when is_map(row), do: Map.get(row, :input) || Map.get(row, "input") || %{}
  defp row_input(_), do: %{}

  # ── show-active-only, the RUNNING half (task-b66928b2958c8cfa) ──────────────
  #
  # U1 folded a turn once it SETTLED. This is its counterpart while the turn is
  # still RUNNING: the transcript keeps the ACTIVE tool row on screen and folds
  # the rows BEFORE it behind one "+N previous" control, so a long turn can no
  # longer scroll the live row away. The Go twin (`internal/chat/render.go`
  # runningActiveIndex/runningHiddenCount/runningFoldLabel) is a line-for-line
  # mirror, and the SHARED fixture's `running_cases` pins BOTH the count and the
  # label on both surfaces at once.
  #
  # (Search vocabulary: show active only / "+N previous" / running turn fold /
  # collapse previous tool rows / live tool row stays visible.)

  @doc """
  The index of the ACTIVE tool row inside one RUNNING turn's consecutive rows.

  The rule reads the SAME envelope fact `settle_state/1`'s provenance gate reads
  — a row's `output` — and derives nothing else:

    * the active row is the FIRST row still awaiting its `tool_result`, which is
      the one actually executing right now; with parallel tool calls that is the
      first of the pending siblings, and it can be the very first row of the turn;
    * when every result already landed the turn is running WITHOUT a tool in
      flight (the model is thinking), and the LAST row is what the reader is
      watching.

  An empty run has no active row and answers `0`.
  """
  @spec active_row_index([map()]) :: non_neg_integer()
  def active_row_index([]), do: 0

  def active_row_index(rows) when is_list(rows) do
    case Enum.find_index(rows, &awaiting_result?/1) do
      nil -> length(rows) - 1
      index -> index
    end
  end

  @doc """
  N — how many of a RUNNING turn's rows the transcript hides behind its control.

  THE ONE PLACE Studio counts hidden rows (`chat.runningHiddenCount` is `bp
  chat`'s one place). It is the count of rows BEFORE the active one, which for
  the ordinary sequential turn is exactly "the turn's tool rows minus the active
  row"; `0` means nothing is hidden and NO control is drawn at all.
  """
  @spec running_hidden_count([map()]) :: non_neg_integer()
  def running_hidden_count(rows) when is_list(rows), do: active_row_index(rows)

  @doc """
  The running fold's control text for a hidden-row count: `"+3 previous"`.

  THE one place Studio builds this string (`chat.runningFoldLabel` is `bp
  chat`'s), byte-locked to it by the shared fixture's `running_cases`. Called
  only when `n > 0` — a zero count draws no control, so it never needs a label.
  """
  @spec running_fold_label(non_neg_integer()) :: String.t()
  def running_fold_label(n) when is_integer(n), do: "+#{n} previous"

  # Has this row's `tool_result` NOT arrived yet? The same non-empty-binary
  # `output` test the settle provenance gate above makes — one reading of the
  # envelope, two consumers.
  defp awaiting_result?(row) when is_map(row) do
    output = Map.get(row, :output)
    not (is_binary(output) and output != "")
  end

  @doc "The lifecycle color token for a tool row's settle state (tokens only)."
  @spec settle_color(map()) :: String.t()
  def settle_color(message) when is_map(message) do
    case settle_state(message) do
      :ok -> "var(--life-done)"
      :error -> "var(--danger)"
      :pending -> "var(--primary)"
    end
  end

  @doc "The checklist glyph for a todo status (core delegation): ☐ todo · ◐ doing · ☒ done."
  @spec todo_glyph(atom()) :: String.t()
  defdelegate todo_glyph(status), to: ToolRows

  defp todo_glyph_style(:completed), do: "flex: none; color: var(--ok);"
  defp todo_glyph_style(:in_progress), do: "flex: none; color: var(--primary);"
  defp todo_glyph_style(_), do: "flex: none; opacity: 0.6;"

  defp todo_text_style(:completed),
    do: "overflow-wrap: anywhere; opacity: 0.6; text-decoration: line-through;"

  defp todo_text_style(:in_progress),
    do: "overflow-wrap: anywhere; color: var(--primary); font-weight: 600;"

  defp todo_text_style(_), do: "overflow-wrap: anywhere;"

  # "1/3 done" — a compact honest progress summary; in-progress is not "done".
  defp todo_progress(todos) do
    done = Enum.count(todos, &(&1.status == :completed))
    "#{done}/#{length(todos)} done"
  end

  # ═══ Task / agent spawns (charter D40) ══════════════════════════════════════

  # The spawn tool NAMES are host-binary divergence knowledge — sourced from the
  # ONE capability matrix (charter D66) rather than duplicated as a literal here.
  # Compile-time read of a pure constructor: byte-identical to the old
  # `~w(Task Agent)` (the no-tax golden proves the render never moved).
  @spawn_names Barkpark.StudioChat.Runtime.Capabilities.claude().agent_spawn_names

  @doc """
  True when a tool_use is a sub-agent spawn. Tolerant by design: the tool name
  `Task`/`Agent`, OR the `{description, prompt, subagent_type}` input shape under
  any name — the wire has shipped both forms (the cmux fork emits `Agent`).
  """
  @spec spawn?(String.t() | nil, map() | nil) :: boolean()
  def spawn?(name, input) do
    name in @spawn_names or spawn_shape?(input)
  end

  defp spawn_shape?(input) when is_map(input) do
    is_binary(input["description"]) and is_binary(input["prompt"]) and
      is_binary(input["subagent_type"])
  end

  defp spawn_shape?(_), do: false

  @doc """
  The label shown on the ● spawn row: the sub-agent `description` (the human
  headline), suffixed with its `subagent_type` when both are present. Falls back
  to the type, then to the tool name, so a thinner spawn frame still reads
  honestly.
  """
  @spec spawn_label(String.t() | nil, map() | nil) :: String.t()
  def spawn_label(name, input) when is_map(input) do
    desc = input["description"]
    type = input["subagent_type"]

    cond do
      is_binary(desc) and desc != "" and is_binary(type) and type != "" -> "#{desc} · #{type}"
      is_binary(desc) and desc != "" -> desc
      is_binary(type) and type != "" -> type
      true -> name || "Task"
    end
  end

  def spawn_label(name, _input), do: name || "Task"

  # ═══ MCP result chips (charter D64) ═════════════════════════════════════════
  #
  # A DELIBERATE narrow exception to D38's shape-only dispatch: chip
  # classification keys on OUR tool NAME (the `mcp__barkpark__` prefix) — safe
  # ONLY because Barkpark controls the loopback server's naming (`bp mcp serve`).
  # Host tool names stay shape-dispatched (`classify/1` above); this seam never
  # fires for them, so the D38 law is untouched for anything we don't name.
  @mcp_prefix "mcp__barkpark__"

  # The persisted chip envelope's version, read from its OWN writer at COMPILE
  # time (`Barkpark.StudioChat.McpChip`) rather than retyped: a reader and a
  # writer that disagree on this number silently stop chipping every replayed
  # row, which is exactly the failure this envelope exists to fix.
  @chip_envelope_version Barkpark.StudioChat.McpChip.version()

  # Summarize law (charter payload law): task_ready shipped 112,838 chars in ONE
  # block. A chip NEVER dumps a result set — it shows at most this many hits with
  # an honest "+N more"; the store keeps everything for the generic ⎿ row.
  @chip_hit_cap 8

  @list_keys ~w(docs hits results)

  # ── the task_prime queue chip ───────────────────────────────────────────────
  #
  # `task_prime` answers with `{ok, worker, counts, in_progress, ready, rails,
  # recent_events}` — a shape that matches NEITHER the result-LIST branch
  # (docs/hits/results) nor the single-entity branch (doc/doc_id/id), so the
  # richest queue-state tool used to draw no chip at all. Detection stays
  # SHAPE-keyed: the `counts` + `ready` key PAIR is unique to prime among our
  # MCP results, and it is disjoint from both existing branches (a prime payload
  # carries no docs/hits/results and no top-level doc/doc_id/id), so the search
  # and entity chips are byte-unchanged for every payload that is not prime.
  @prime_keys ~w(counts ready)

  # Ready-head rows drawn before the honest "+N more" (payload law, as the
  # search chip's @chip_hit_cap).
  @prime_ready_cap 5

  # The lifecycle vocabulary that OWNS a `--life-*` token (defined in
  # root.html.heex; `rail_status_color/1` in chat_live.ex is the sibling reader).
  # A status outside it is dim-NEUTRAL — an unknown state must never borrow a
  # known state's color, which would report queue state that does not exist.
  @life_states ~w(open ready in_progress blocked done closed cancelled considering researching)

  # Emitted token, never a copied literal (studio-literal-check).
  @life_neutral "var(--fg-dim)"

  # state -> glyph, folded at COMPILE time from the ONE generated lifecycle
  # manifest (`design/tokens.json` -> `BarkparkWeb.Studio.TokensGen.lifecycle/0`,
  # the same table the Go TUI and the board's `Board.glyphs/0` mirror). Folding
  # the generated source is the point: a chip glyph can never drift from the
  # board's, because neither is typed here.
  @life_glyphs Map.new(TokensGen.lifecycle(), fn %{state: st, glyph: g} -> {st, g} end)

  # The fail-open mark for a state outside the manifest: visible, neutral, and
  # unmistakably not one of the known states.
  @life_neutral_glyph "\u00b7"

  # The thought state whose engagement OBJECT is worth surfacing on the chip:
  # "what is being weighed" is the whole content of `considering` (TLV D12,
  # statement-2 visibility). `researching` carries it too once staged.
  @engagement_states ~w(considering researching)

  # Count keys in board order. Any OTHER key the server later adds still renders,
  # appended in sorted order, so the chip never silently drops a lifecycle state.
  @count_order ~w(open ready in_progress blocked done closed cancelled)

  @doc """
  Classify an MCP tool RESULT into a first-class chip, or `nil` (keep the generic
  `●`/`⎿` row). `tool` is the persisted tool name, `output` the single text
  block's text (charter D64). Two gates, both required:

    1. `tool` begins with `mcp__barkpark__` — OUR loopback server.
    2. `output` Jason-decodes to a JSON object. An `is_error` result is a PLAIN
       string (never JSON) and a payload the recorder truncated mid-object is
       invalid JSON — both fail the decode and honestly degrade to the generic
       row. A `{"ok": false}` outcome (e.g. the empty-queue claim) is a real
       non-result and also yields no chip.

  Kind comes from the decoded payload: a `counts` + `ready` pair is a `:prime`
  queue chip (lifecycle counts + a colored ready head); a non-empty result LIST
  (`docs`/`hits`/`results`) is a `:search` chip (inline expandable hits, each
  deep-linked by its OWN `type`); a single entity is a `:task` or `:paper` chip
  by its `type`, deep-linking to the board (`/admin/projects?task=`) or the
  public reader (`/papers/`). Pure + total — the SAME call on the live-append
  and replayed paths yields identical HTML (the `diff?`/`spawn?` parity
  precedent).

  The optional third argument is the persisted chip ENVELOPE
  (`metadata.mcp_chip`, written by `Barkpark.StudioChat.McpChip` — charter D64,
  task-5a49dc55626ea80d). The Recorder caps a row's raw `output` at 4,000
  characters, so a result past that lands in the store cut mid-object and could
  never decode; the envelope carries the same classification facts in a compact
  versioned form, and is preferred when present. A LIVE row has none and takes
  the `output` path exactly as before, so small results are byte-unchanged on
  both paths. A malformed, unknown-version, or redacted envelope falls THROUGH
  to `output` — and a truncated `output` then honestly yields the generic row.
  """
  @spec chip(String.t() | nil, String.t() | nil, map() | nil) :: map() | nil
  def chip(tool, output, envelope \\ nil)

  def chip(tool, output, envelope) when is_binary(tool) do
    structured_chip(tool, envelope) || raw_chip(tool, output)
  end

  def chip(_, _, _), do: nil

  defp raw_chip(tool, output) when is_binary(output) do
    with true <- String.starts_with?(tool, @mcp_prefix),
         {:ok, payload} when is_map(payload) <- decode_payload(output),
         false <- payload["ok"] == false do
      build_chip(mcp_suffix(tool), payload)
    else
      _ -> nil
    end
  end

  defp raw_chip(_, _), do: nil

  # The persisted envelope path. The version must match EXACTLY: a future shape
  # is unknown here and degrades to the generic row rather than being
  # half-interpreted. The reduced payload is the SAME shape a full one is, so it
  # goes through the identical `build_chip/2` — there is no second classifier to
  # drift. Only the summarized counts are restored afterwards, because "+N more"
  # is a receipt and a truncated list must not report itself as the whole set.
  defp structured_chip(tool, %{"v" => @chip_envelope_version, "payload" => payload} = envelope)
       when is_map(payload) do
    with true <- String.starts_with?(tool, @mcp_prefix),
         %{} = chip <- build_chip(mcp_suffix(tool), payload) do
      restore_totals(chip, envelope)
    else
      _ -> nil
    end
  end

  defp structured_chip(_, _), do: nil

  defp restore_totals(%{kind: :search, hits: hits} = chip, %{"list_total" => total})
       when is_integer(total) and total >= 0,
       do: %{chip | total: total, overflow: max(total - length(hits), 0)}

  defp restore_totals(%{kind: :prime, ready: ready} = chip, %{"ready_total" => total})
       when is_integer(total) and total >= 0,
       do: %{chip | ready_total: total, overflow: max(total - length(ready), 0)}

  defp restore_totals(chip, _envelope), do: chip

  defp mcp_suffix(tool),
    do: binary_part(tool, byte_size(@mcp_prefix), byte_size(tool) - byte_size(@mcp_prefix))

  defp decode_payload(output) do
    case Jason.decode(output) do
      {:ok, map} when is_map(map) -> {:ok, map}
      _ -> :error
    end
  end

  # A prime payload is a queue chip; a non-empty result LIST a search chip;
  # otherwise a single entity chip.
  defp build_chip(suffix, payload) do
    cond do
      prime?(payload) ->
        prime_chip(payload)

      true ->
        case result_list(payload) do
          [_ | _] = list -> search_chip(list)
          _ -> entity_chip(payload, suffix)
        end
    end
  end

  defp prime?(payload), do: Enum.all?(@prime_keys, &Map.has_key?(payload, &1))

  defp result_list(payload) do
    Enum.find_value(@list_keys, [], fn k ->
      case payload[k] do
        [_ | _] = list -> list
        _ -> nil
      end
    end)
  end

  # A created/updated/fetched single entity: `{"doc": {…}}` (get/claim), or a
  # top-level receipt carrying its own id (`{"id", "draft", "status"}` from
  # task_create). Deep-links to the board for a task, the reader for a paper.
  defp entity_chip(payload, suffix) do
    case single_entity(payload) do
      nil ->
        nil

      entity ->
        if paper?(entity, suffix) do
          %{kind: :paper, label: entity_label(entity), href: paper_href(entity)}
        else
          %{
            kind: :task,
            label: entity_label(entity),
            href: task_href(entity),
            # nil when the payload carries neither — the chip then renders
            # BYTE-IDENTICALLY to before this slice.
            state: life_state(entity),
            object: engagement_object(entity)
          }
        end
    end
  end

  # The entity's lifecycle state, or nil when the payload does not carry one.
  # UNLIKE `prime_state/1` this does NOT default to "open": a prime ready-head
  # row omits the field exactly when it IS open (a documented payload law), but
  # an arbitrary entity payload that simply lacks the field tells us nothing, and
  # inventing "open" would report a claimable task that may be anything at all.
  defp life_state(entity) when is_map(entity) do
    case entity["lifecycle_status"] do
      s when is_binary(s) and s != "" -> s
      _ -> nil
    end
  end

  defp life_state(_), do: nil

  # `content.engagement.object` — WHAT the task is being weighed for
  # ("research" | "build"). The v1 BRIEF card hoists `engagement` to the top
  # level (`put_brief_engagement/2` in tasks_controller/params.ex); a raw doc
  # payload keeps it under `content`. Read both, top level first. Only the
  # thought states get a marker — an object left on a card that has since moved
  # on is stale data, and drawing it would report a deliberation that ended.
  defp engagement_object(entity) when is_map(entity) do
    with state when state in @engagement_states <- life_state(entity),
         %{} = engagement <- entity["engagement"] || get_in(entity, ["content", "engagement"]),
         object when is_binary(object) and object != "" <- engagement["object"] do
      object
    else
      _ -> nil
    end
  end

  defp engagement_object(_), do: nil

  # The glyph for a lifecycle state — the manifest's own character, or the
  # neutral dot for a state this build has never heard of. Never raises.
  defp life_glyph(state) when is_binary(state),
    do: Map.get(@life_glyphs, state, @life_neutral_glyph)

  defp life_glyph(_), do: @life_neutral_glyph

  defp single_entity(%{"doc" => doc}) when is_map(doc), do: doc
  defp single_entity(%{"doc_id" => _} = payload), do: payload
  defp single_entity(%{"id" => _} = payload), do: payload
  defp single_entity(_), do: nil

  # `type` on the payload is authoritative; the tool-name suffix is a fallback
  # hint for a thinner receipt that omits it.
  defp paper?(entity, suffix) do
    entity["type"] == "paper" or String.starts_with?(suffix, "paper")
  end

  defp entity_label(entity) do
    entity["title"] || entity_id(entity) || "result"
  end

  defp entity_id(entity) do
    first_binary([entity["doc_id"], entity["id"], entity["_id"]])
  end

  defp task_href(entity) do
    case entity_id(entity) do
      id when is_binary(id) and id != "" -> "/admin/projects?task=" <> URI.encode_www_form(id)
      _ -> nil
    end
  end

  defp paper_href(entity) do
    case first_binary([entity["slug"], entity_id(entity)]) do
      slug when is_binary(slug) and slug != "" -> "/papers/" <> slug
      _ -> nil
    end
  end

  # Summarize a result set to at most @chip_hit_cap hits (payload law). Each hit
  # deep-links by its OWN type — a task hit peeks the board, a paper hit opens
  # the reader, anything else is honest inline text (no route exists nor should).
  defp search_chip(list) do
    shown =
      list
      |> Enum.take(@chip_hit_cap)
      |> Enum.map(&hit/1)
      |> Enum.reject(&is_nil/1)

    total = length(list)
    %{kind: :search, hits: shown, total: total, overflow: max(total - length(shown), 0)}
  end

  defp hit(h) when is_map(h) do
    case first_binary([h["title"], entity_id(h)]) do
      label when is_binary(label) and label != "" ->
        %{label: label, type: h["type"], href: hit_href(h), state: life_state(h)}

      _ ->
        nil
    end
  end

  defp hit(_), do: nil

  defp hit_href(%{"type" => "paper"} = h), do: paper_href(h)
  defp hit_href(%{"type" => "task"} = h), do: task_href(h)
  defp hit_href(_), do: nil

  # Summarize a prime payload into `{counts, ready head}`. EVERY field is read
  # defensively: a partial or malformed payload (counts that is not a map, ready
  # that is not a list, rows that are not maps, non-integer count values) yields
  # an EMPTY slice rather than a crash or an invented number — the chip still
  # draws, neutrally, and the generic ⎿ row still holds the full response.
  defp prime_chip(payload) do
    ready = as_list(payload["ready"])

    rows =
      ready
      |> Enum.take(@prime_ready_cap)
      |> Enum.map(&prime_row/1)
      |> Enum.reject(&is_nil/1)

    %{
      kind: :prime,
      counts: prime_counts(payload["counts"]),
      ready: rows,
      ready_total: length(ready),
      overflow: max(length(ready) - length(rows), 0)
    }
  end

  # Board order first, then any unrecognized state the server added, sorted —
  # a new lifecycle state renders (dim-neutral) instead of vanishing.
  defp prime_counts(counts) when is_map(counts) do
    extra =
      counts
      |> Map.keys()
      |> Enum.filter(&(is_binary(&1) and &1 not in @count_order))
      |> Enum.sort()

    for state <- @count_order ++ extra, is_integer(counts[state]) do
      %{state: state, count: counts[state], color: life_color(state)}
    end
  end

  defp prime_counts(_), do: []

  # One ready-head row: its title (or id), its lifecycle color, and the board
  # deep link. A row carrying neither a title nor an id has nothing to draw.
  defp prime_row(row) when is_map(row) do
    case first_binary([row["title"], entity_id(row)]) do
      label when is_binary(label) ->
        state = prime_state(row["lifecycle_status"])
        %{label: label, state: state, color: life_color(state), href: task_href(row)}

      _ ->
        nil
    end
  end

  defp prime_row(_), do: nil

  # A BRIEF card omits `lifecycle_status` exactly when it is "open"
  # (`put_unless(:lifecycle_status, …, "open")` in tasks_controller/params.ex),
  # so an ABSENT value honestly reads open — it is not an unknown state.
  defp prime_state(s) when is_binary(s) and s != "", do: s
  defp prime_state(_), do: "open"

  defp life_color(state) when is_binary(state) do
    if state in @life_states, do: "var(--life-" <> state <> ")", else: @life_neutral
  end

  defp life_color(_), do: @life_neutral

  defp as_list(v) when is_list(v), do: v
  defp as_list(_), do: []

  defp first_binary(values) do
    Enum.find(values, fn v -> is_binary(v) and v != "" end)
  end

  @doc """
  Render an MCP result chip (charter D64). `@chip` is a `chip/2` map. A task or
  paper chip is a single deep-link pill; a search chip is an inline expandable
  hit list, summarized to the first #{@chip_hit_cap} with an honest "+N more".
  Emitted design tokens only (`var(--…)`), so `studio-literal-check` stays green.
  """
  attr :chip, :map, required: true

  def tool_chip(%{chip: %{kind: :search}} = assigns) do
    ~H"""
    <div style="margin: 4px 0 0 16px;">
      <details style="font-family: var(--font-mono); font-size: 12px;">
        <summary
          style="cursor: pointer; list-style: none; display: inline-flex; align-items: center; gap: 6px; padding: 4px 10px; border: 1px solid var(--border-muted); border-radius: 999px; background: var(--muted-surface);"
        >
          <span style="color: var(--primary);">◍</span>
          <span data-gutter-text><%= @chip.total %> <%= result_word(@chip.total) %></span>
        </summary>
        <ul
          :if={@chip.hits != []}
          style="list-style: none; margin: 6px 0 0; padding: 0 0 0 12px; display: flex; flex-direction: column; gap: 3px;"
        >
          <li :for={hit <- @chip.hits} style="display: flex; gap: 6px; align-items: baseline;">
            <span
              data-life-state={hit[:state]}
              style={"color: #{chip_accent(hit)}; flex: none;"}
            ><%= (hit[:state] && life_glyph(hit[:state])) || "·" %></span>
            <a
              :if={hit.href}
              href={hit.href}
              style="color: var(--primary); text-decoration: none; overflow-wrap: anywhere;"
              data-gutter-text
            ><%= hit.label %></a>
            <span
              :if={is_nil(hit.href)}
              style="overflow-wrap: anywhere;"
              data-gutter-text
            ><%= hit.label %></span>
            <span :if={hit.type} class="text-dim" style="opacity: 0.6; flex: none;">
              <%= hit.type %>
            </span>
          </li>
        </ul>
        <div
          :if={@chip.overflow > 0}
          class="text-dim"
          style="padding: 3px 0 0 12px; opacity: 0.7;"
        >
          … +<%= @chip.overflow %> more
        </div>
      </details>
    </div>
    """
  end

  def tool_chip(%{chip: %{kind: :prime}} = assigns) do
    ~H"""
    <div style="margin: 4px 0 0 16px;">
      <details style="font-family: var(--font-mono); font-size: 12px;">
        <summary
          style="cursor: pointer; list-style: none; display: inline-flex; align-items: center; flex-wrap: wrap; gap: 8px; padding: 4px 10px; border: 1px solid var(--border-muted); border-radius: 999px; background: var(--muted-surface);"
        >
          <span style="color: var(--primary); flex: none;"><%= chip_glyph(:prime) %></span>
          <span data-gutter-text><%= @chip.ready_total %> ready</span>
          <span
            :for={c <- @chip.counts}
            style="display: inline-flex; align-items: center; gap: 4px; flex: none;"
          >
            <span style={life_dot_style(c.color)}></span>
            <span class="text-dim" style="opacity: 0.7;"><%= c.state %> <%= c.count %></span>
          </span>
        </summary>
        <ul
          :if={@chip.ready != []}
          style="list-style: none; margin: 6px 0 0; padding: 0 0 0 12px; display: flex; flex-direction: column; gap: 3px;"
        >
          <li :for={row <- @chip.ready} style="display: flex; gap: 6px; align-items: baseline;">
            <span style={life_dot_style(row.color)}></span>
            <a
              :if={row.href}
              href={row.href}
              style="color: var(--primary); text-decoration: none; overflow-wrap: anywhere;"
              data-gutter-text
            ><%= row.label %></a>
            <span
              :if={is_nil(row.href)}
              style="overflow-wrap: anywhere;"
              data-gutter-text
            ><%= row.label %></span>
            <span class="text-dim" style="opacity: 0.6; flex: none;"><%= row.state %></span>
          </li>
        </ul>
        <div
          :if={@chip.overflow > 0}
          class="text-dim"
          style="padding: 3px 0 0 12px; opacity: 0.7;"
        >
          … +<%= @chip.overflow %> more
        </div>
      </details>
    </div>
    """
  end

  def tool_chip(%{chip: %{kind: kind}} = assigns) when kind in [:task, :paper] do
    ~H"""
    <a
      :if={@chip.href}
      href={@chip.href}
      style="display: inline-flex; align-items: center; gap: 6px; margin: 4px 0 0 16px; padding: 4px 10px; border: 1px solid var(--border-muted); border-radius: 999px; background: var(--muted-surface); text-decoration: none; color: inherit; font-family: var(--font-mono); font-size: 12px;"
    >
      <span style={"color: #{chip_accent(@chip)}; flex: none;"}><%= chip_glyph(@chip.kind) %></span>
      <span
        :if={@chip[:state]}
        data-life-state={@chip[:state]}
        style={"color: #{life_color(@chip[:state])}; flex: none; opacity: 0.9;"}
        title={@chip[:state]}
      ><%= life_glyph(@chip[:state]) %></span>
      <span style="overflow-wrap: anywhere;" data-gutter-text><%= @chip.label %></span>
      <span
        :if={@chip[:object]}
        class="text-dim"
        data-engagement-object={@chip[:object]}
        style="opacity: 0.7; flex: none;"
      >⟡ <%= @chip[:object] %></span>
      <span class="text-dim" style="opacity: 0.6; flex: none;">
        <%= chip_kind_label(@chip.kind) %> →
      </span>
    </a>
    <div
      :if={is_nil(@chip.href)}
      style="display: inline-flex; align-items: center; gap: 6px; margin: 4px 0 0 16px; padding: 4px 10px; border: 1px solid var(--border-muted); border-radius: 999px; background: var(--muted-surface); font-family: var(--font-mono); font-size: 12px;"
    >
      <span style={"color: #{chip_accent(@chip)}; flex: none;"}><%= chip_glyph(@chip.kind) %></span>
      <span
        :if={@chip[:state]}
        data-life-state={@chip[:state]}
        style={"color: #{life_color(@chip[:state])}; flex: none; opacity: 0.9;"}
        title={@chip[:state]}
      ><%= life_glyph(@chip[:state]) %></span>
      <span style="overflow-wrap: anywhere;" data-gutter-text><%= @chip.label %></span>
      <span
        :if={@chip[:object]}
        class="text-dim"
        data-engagement-object={@chip[:object]}
        style="opacity: 0.7; flex: none;"
      >⟡ <%= @chip[:object] %></span>
    </div>
    """
  end

  def tool_chip(assigns), do: ~H""

  # A chip's accent: the lifecycle hue when the payload named a state, else the
  # generic primary the pill has always used.
  defp chip_accent(chip) do
    case chip[:state] do
      state when is_binary(state) -> life_color(state)
      _ -> "var(--primary)"
    end
  end

  # The lifecycle dot every prime row and count pill carries. The color is a
  # `var(--life-*)` token (or the neutral token for an unknown state), never a
  # copied literal — studio-literal-check stays green.
  defp life_dot_style(color) do
    "display: inline-block; flex: none; width: 6px; height: 6px; border-radius: 999px; " <>
      "background: " <> color <> ";"
  end

  defp chip_glyph(:prime), do: "◷"
  defp chip_glyph(:task), do: "◈"
  defp chip_glyph(:paper), do: "❐"
  defp chip_glyph(_), do: "●"

  defp chip_kind_label(:task), do: "task"
  defp chip_kind_label(:paper), do: "paper"
  defp chip_kind_label(_), do: ""

  defp result_word(1), do: "result"
  defp result_word(_), do: "results"
end
