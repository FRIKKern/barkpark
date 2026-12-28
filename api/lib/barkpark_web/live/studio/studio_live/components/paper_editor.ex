defmodule BarkparkWeb.Studio.StudioLive.Components.PaperEditor do
  @moduledoc """
  The Beta paper-editor function-component cluster, split out of
  `BarkparkWeb.Studio.StudioLive.Components` to keep both modules well under the
  per-file token budget. Holds the Classic⇄Beta editor mode toggle
  (`editor_mode_toggle/1`), the Beta block editor (`paper_block_editor/1`), the
  Storage-Model-A Properties panel (`properties_panel/1`), and the
  per-block-type edit fields (`paper_block_fields/1`), plus the private helpers
  used exclusively by them (`beta_doc_stats/1`, `beta_node_text/1`,
  `descriptor_for/2`, `prop_label/2`, `prop_badge/1`, `prop_at_cap?/1`).

  Imported back into `StudioLive` (alongside `Components`) so the
  `<.paper_block_editor ...>` / `<.editor_mode_toggle ...>` call sites keep
  resolving verbatim. `Components.studio_paper_view/1` and
  `Components.studio_live_shell/1` render these same components, so `Components`
  imports this module. Behavior-preserving move.
  """
  use BarkparkWeb, :html

  import BarkparkWeb.StudioComponents.Controls, only: [bp_select: 1]
  # sup-w5 — reuse the classic editor's server-truth halt banner (charter D5/D6:
  # the editor never authors halt copy, it mirrors the server reason verbatim).
  import BarkparkWeb.StudioComponents.Editor, only: [paper_halt_banner: 1]

  import BarkparkWeb.Studio.StudioLive.Components.TechnicalBlockEditor,
    only: [technical_block_editor: 1]

  alias Barkpark.Content
  alias Barkpark.Content.Papers.Template
  alias Barkpark.PortableDoc.{Projection, Render, Slots, TaskResolver}
  alias Barkpark.PortableDoc.Render.{Compose, Figures, SectionLayout}
  alias Barkpark.PortableDoc.Render.Components, as: RenderComponents
  alias BarkparkWeb.Components.FieldInputs
  alias BarkparkWeb.Studio.StudioLive.Blocks
  alias BarkparkWeb.Studio.StudioLive.Components.TechnicalBlockEditor
  alias BarkparkWeb.Studio.StudioLive.PaperCanvas
  alias Phoenix.LiveView.JS

  # t9 — the task block types whose boundary widget paints a LIVE preview
  # (mirrors TaskResolver's @snapshot_types + @detail_type). These are the fleet
  # blocks that can carry a `query` and thus need the session-scoped preview map
  # (loading state until the rows resolve).
  @task_preview_types ~w(tasks task-list task-board roadmap task-detail)

  # pdd-t8 — the FULL non-prose fleet whose boundary widget paints the reader's own
  # HTML (rule 3: one producer, byte for byte). Beyond the query-carrying task types
  # above, these are the STATIC component blocks that render directly from their own
  # carried data (no query, no scope) — cards / pipeline / notes / status-legend /
  # form / asciicast. `diagram` is absent: it rides its editable bpDiagram atom in a
  # canvas run, not a boundary widget. Keep aligned with shared/paper.ex:
  # @fleet_render_types (the canvas-node twin of this boundary paint).
  #
  # t12a NOTE — as of the pdd-t12 partition FLIP, a top-level fleet block in the
  # flag-ON PAPER PANE (canvas_eligible) no longer reaches this boundary widget: it is
  # now CANVAS-ELIGIBLE (paper_canvas.ex:@canvas_fleet_types), so partition_runs folds
  # it INTO a `{:run, …}` and it paints IN-CANVAS via the `bpFleet` node-view +
  # push_block_renders' `bp:block-html` (D8), never through `edit_block` here. The
  # boundary widget (edit_block → task_block_preview, below) renders ONLY for the
  # `{:block, …}` boundaries the flag-ON canvas path emits, and after the flip those are
  # exclusively the nested-structure fields (composite / arrayOf / …), never a fleet
  # kind — so this fleet paint is now DORMANT in the paper pane. It is deliberately KEPT
  # (not deleted): the widget + these types stay as retained infra whose contract is
  # still proven directly, and legacy retirement is a wave-4/human step, out of scope.
  @fleet_preview_types @task_preview_types ++
                         ~w(notes cards pipeline status-legend asciicast)

  # ── Classic <-> Beta segmented toggle (Exp-P3.2, barkpark-g2ql) ─────────────
  # Two-button segmented control fired into `editor-set-mode`. The active mode
  # is `btn-primary`, the other `btn-ghost`. Rendered in the editor header for
  # a Beta-eligible document only (the caller gates on `@editor_blocks != []`).
  attr(:mode, :atom, default: :classic)
  attr(:beta_ok, :boolean, default: false)

  def editor_mode_toggle(assigns) do
    ~H"""
    <div class="editor-mode-toggle" role="group" aria-label={gettext("Editor mode")} data-test-id="editor-mode-toggle">
      <button
        type="button"
        class={"btn btn-sm " <> if(@mode == :classic, do: "btn-primary", else: "btn-ghost")}
        phx-click="editor-set-mode"
        phx-value-mode="classic"
        aria-pressed={to_string(@mode == :classic)}
        data-test-id="editor-mode-classic"
      ><%= gettext("Classic") %></button>
      <button
        type="button"
        class={"btn btn-sm " <> if(@mode == :beta, do: "btn-primary", else: "btn-ghost")}
        phx-click="editor-set-mode"
        phx-value-mode="beta"
        aria-pressed={to_string(@mode == :beta)}
        data-test-id="editor-mode-beta"
      ><%= gettext("Beta") %></button>
    </div>
    """
  end

  # ── Paper block editor (function component) ─────────────────────────────────
  #
  # Edit mode for a block-backed paper. Renders per-block edit controls; each
  # control fires a `paper-*` event that maps to ONE DocPatchOp. The container
  # is keyed on the slug + rev so a jump or an op refreshes it cleanly. This is
  # plain assign-driven HTML (no stream) — the read-only View pane is the
  # streamed surface; this editor reads from `paper_doc.content["blocks"]`.
  attr(:slug, :string, required: true)
  attr(:blocks, :list, required: true)
  attr(:packs, :any, default: nil)
  attr(:table_editor_target_ids, :any, default: nil)
  # spd-w18 — the document's REAL type. This editor is opened by every blocks-doc
  # type (paper today, session too), and the empty-body sentence below used to
  # tell a session's author "This paper has no body blocks yet". Default "paper"
  # keeps the Beta document-editor call site (which passes none) unchanged.
  attr(:doc_type, :string, default: "paper")
  attr(:paper_rev, :integer, default: 0)
  attr(:document_rev, :string, default: nil)
  attr(:dataset, :string, default: "production")
  attr(:api_token_raw, :string, default: "")
  attr(:scope_prefix, :string, default: "")
  attr(:picker_browse, :boolean, default: true)
  # EX2 — the expected fields STILL recommendable for THIS doc's current block
  # list (Content.available_expected_fields/3). Each entry carries name/type/
  # label; the slash menu reads it from `data-expected-fields` to render its
  # top EXPECTED group. Empty list ⇒ no group rendered (e.g. the paper pane,
  # which has no Expectation). Re-rendered on every block-list change because
  # the carrier <div> lives OUTSIDE any phx-update="ignore" node.
  attr(:expected_fields, :list, default: [])

  # Full expected-field descriptors (incl. bound-and-at-cap) for the Properties
  # panel. Empty list ⇒ no panel + body shows ALL blocks (the paper pane, which
  # has no Expectation, passes none — so it is byte-unchanged).
  attr(:descriptors, :list, default: [])

  # Phase-4 S2: may this surface host the continuous canvas? TRUE only for the
  # paper pane, whose canvas ops persist via `paper-ops` → `paper_doc`. The Beta
  # per-document editor (which persists via `editor_doc`/document_op) leaves this
  # at its FALSE default, so the canvas never mounts where its ops can't land —
  # the canvas flag stays gated to the one surface whose persist path is wired.
  attr(:canvas_eligible, :boolean, default: false)
  attr(:canvas_retained, :any, default: nil)
  attr(:canvas_resume_halt, :boolean, default: false)
  attr(:canvas_resume_state, :any, default: :none)

  # t9 — live task-block previews (block_id ⇒ preview entry from
  # TaskResolver.preview/2), display-only rows the flag-ON boundary widgets
  # paint via task_block_preview/1. The flag-OFF list render never reads it.
  attr(:task_previews, :map, default: %{})
  attr(:paper_links, :map, default: %{})
  # sup-w5 — the socket-owned save mirror (Shared.Paper computes both on every
  # write). `save_status` drives the footer echo; `paper_halt` (a server reason
  # string or nil) raises the shared halt banner near the top of the editor.
  # Both default calm so the Beta document-editor call site (which passes
  # neither) keeps the quiet, unhalted footer.
  attr(:save_status, :string, default: "")
  attr(:paper_halt, :string, default: nil)
  # A list of masters, possibly empty, enables inserting masters from the
  # canvas. Saving a new master also requires permission to publish.
  attr(:masters, :any, default: nil)
  attr(:masters_impl, :any, default: nil)
  attr(:publish_refused?, :boolean, default: false)
  # Linked master instances (task-59f078a2fd248698): the open paper's
  # `%{key => prerendered_html}` render map, resolved per read in the paper's
  # tenant, or nil (then an instance shows the neutral placeholder).
  attr(:master_render, :any, default: nil)

  def paper_block_editor(assigns) do
    if assigns.canvas_resume_halt do
      paper_block_editor_resume_halt(assigns)
    else
      assigns =
        assign(
          assigns,
          :table_editor_target_ids,
          assigns.table_editor_target_ids || table_editor_ids(assigns.blocks)
        )

      case Content.project_block_ids_safely(assigns.blocks) do
        {:ok, _projected} -> paper_block_editor_identity_safe(assigns)
        {:error, {:duplicate_id, _id}} -> paper_block_editor_identity_readonly(assigns)
      end
    end
  end

  defp paper_block_editor_resume_halt(assigns) do
    assigns = assign(assigns, :notice, BarkparkWeb.PaperCanvasLease.halt_notice())

    ~H"""
    <div
      id={"paper-canvas-resume-warning-#{@slug}"}
      class="bp-paper-halt"
      data-test-id="paper-canvas-resume-warning"
      role="alert"
    >
      <p>{@notice}</p>
      <p>
        <%= gettext("Download the preserved canvas draft fragments before reloading. This recovery file preserves the affected canvas data; it is not a complete document export.") %>
      </p>
      <button
        type="button"
        data-paper-canvas-export-draft
        data-paper-editor-target={"paper-editor-#{@slug}"}
      >
        <%= gettext("Download preserved canvas draft") %>
      </button>
      <details data-test-id="paper-canvas-recovery-controls">
        <summary><%= gettext("Recovery options") %></summary>
        <p><%= gettext("Reload only after reviewing the frozen draft; this permanently discards unsaved local edits.") %></p>
        <button type="button" data-test-id="paper-canvas-reload-server">
          <%= gettext("Discard local edits and reload the server version") %>
        </button>
      </details>
    </div>
    <div
      id={"paper-editor-#{@slug}"}
      class="bp-paper-editor"
      data-test-id="studio-paper-block-editor"
      data-paper-strings={BarkparkWeb.StudioLocale.component_strings(:paper_hooks)}
      data-paper-doc-key={"#{@dataset}:#{@doc_type}:#{@slug}"}
      data-paper-canvas-resume-halt="true"
      data-paper-canvas-resume-state={to_string(@canvas_resume_state)}
      inert
    >
    </div>
    """
  end

  defp paper_block_editor_identity_readonly(assigns) do
    assigns =
      assign(assigns, :paper_doc_key, "#{assigns.dataset}:#{assigns.doc_type}:#{assigns.slug}")

    ~H"""
    <div
      id={"paper-editor-#{@slug}"}
      class="bp-paper-editor"
      data-test-id="studio-paper-block-editor"
      data-paper-strings={BarkparkWeb.StudioLocale.component_strings(:paper_hooks)}
      data-paper-doc-key={@paper_doc_key}
      data-paper-rev={@doc_type == "paper" && @paper_rev}
      data-document-rev={@doc_type != "paper" && @document_rev}
    >
      <.paper_halt_banner reason={@paper_halt} />
      <p class="bp-paper-edit-readonly" data-test-id="paper-identity-readonly">
        <%= gettext("Duplicate authored identities must be repaired before editing; original content is preserved.") %>
      </p>
    </div>
    """
  end

  defp paper_block_editor_identity_safe(assigns) do
    assigns = assign(assigns, :tree_identity_safe, true)

    assigns =
      if assigns.canvas_eligible and assigns.doc_type == "paper",
        do: assign(assigns, :blocks, Barkpark.Content.ensure_block_ids(assigns.blocks)),
        else: assigns

    # Gate the bound/free split on having descriptors: only the Beta editor (with
    # an Expectation) shows the Properties panel. The paper pane passes
    # descriptors=[] ⇒ properties?=false ⇒ free == all blocks, panel self-hides.
    properties? = assigns.descriptors != []

    {bound, free} =
      if properties?, do: Projection.partition(assigns.blocks), else: {[], assigns.blocks}

    # Phase-4 S2: the continuous-canvas flag. DEFAULT TRUE (the D7/D9 cutover) —
    # only the explicit opt-out `BARKPARK_PAPER_CANVAS=0/false` is false, and when
    # false the body renders the EXISTING per-block list verbatim (the `else` arm
    # below).
    # When true, the free-block list is partitioned into maximal prose runs and
    # each run renders as ONE <bp-paper-canvas>; non-prose blocks stay on their
    # existing per-block widgets between runs. Computed once here so the template
    # branch is a single `if @canvas_on?`. ALSO gated on `canvas_eligible` (the
    # paper pane only) so a flag-on canvas never mounts in the Beta document
    # editor, where `paper-ops` (→ paper_doc) is the wrong persist path.
    canvas_on? = PaperCanvas.paper_canvas_enabled?() and assigns.canvas_eligible

    retained = PaperCanvas.retained_ids(assigns.canvas_retained, assigns.slug)

    segments =
      if canvas_on?, do: index_segments(PaperCanvas.partition_runs(free, retained)), else: []

    assigns =
      assigns
      |> assign(:paper_doc_key, "#{assigns.dataset}:#{assigns.doc_type}:#{assigns.slug}")
      |> assign(:bound_blocks, bound)
      |> assign(:free_blocks, free)
      |> assign(:last_index, length(free) - 1)
      |> assign(:doc_stats, beta_doc_stats(assigns.blocks))
      |> assign(:canvas_on?, canvas_on?)
      |> assign(:segments, segments)
      # pdd-t20c: the doc's constraint vocabulary, JSON-encoded for the canvas host
      # (only for docs that carry locked blocks — additive), + the ghost slots the
      # canvas branch interleaves between runs (the t13 featured-placeholder pattern
      # generalized). Both are [] / nil for a non-doctrine paper, so its render is
      # byte-untouched.
      |> assign(:paper_constraints, doc_constraints(free))
      |> assign(:render_items, if(canvas_on?, do: interleave_ghosts(segments, free), else: []))

    ~H"""
    <%!-- The whole block list is a drag-sortable surface. The
          BarkparkPaperSortable hook makes ONLY the per-block grip draggable
          (never the block body — the blocks hold contenteditable editors +
          form inputs, so dragging the body would fight text selection/focus).
          On drop it fires `paper-move-block-to` → the same `move-block` op the
          ▲/▼ buttons use. The buttons are the robust core and work without JS;
          drag is a progressive enhancement layered on top. --%>
    <div
      id={"paper-editor-#{@slug}"}
      class="bp-paper-editor"
      data-test-id="studio-paper-block-editor"
      data-paper-strings={BarkparkWeb.StudioLocale.component_strings(:paper_hooks)}
      phx-hook="BarkparkPaperSortable"
      data-paper-packs={if @canvas_on?, do: Jason.encode!(@packs || [])}
      data-paper-doc-key={@paper_doc_key}
      data-paper-rev={@doc_type == "paper" && @paper_rev}
      data-document-rev={@doc_type != "paper" && @document_rev}
    >
      <%!-- sup-w5 — server-truth write-halt mirror. `@paper_halt` is nil on a
            clean edit (nothing renders); a `{:error, {:halted, reason}}` write
            stashes the reason and this banner shows it VERBATIM (charter D5/D6),
            the same component the classic editor raises. --%>
      <.paper_halt_banner reason={@paper_halt} />

      <%!-- EX2 — expectation-aware slash menu carrier. A stable, LiveView-driven
            element (NOT inside any phx-update="ignore" wrapper) holding the
            JSON list of expected fields STILL recommendable for the current
            block list. It re-renders whenever @blocks/@expected_fields change,
            so the slash menu's EXPECTED group always reflects current usage
            (a field hides once it hits its cap). The slash menu in
            slash-menu.js reads `[data-expected-fields]` on open. --%>
      <div
        id="bp-expected-fields"
        data-expected-fields={Jason.encode!(@expected_fields)}
        data-test-id="bp-expected-fields"
        hidden
      ></div>

      <%!-- Paper masters carrier (task-3b6e562e916c8ce4). Same contract as the
            expected-fields carrier above: LiveView-driven, outside every
            phx-update="ignore" wrapper, read fresh by the canvas slash menu on
            each open, so a master saved a moment ago is offered at once. Lists
            only masters in THIS paper's workspace, project and dataset
            (`list_for_paper/1`). Absent unless the pane may write,
            and on the canvas path only (the BARKPARK_PAPER_CANVAS=0 opt-out
            stays byte-identical to legacy). --%>
      <div
        :if={is_list(@masters) and @canvas_on?}
        id="bp-paper-masters"
        data-paper-masters={Jason.encode!(@masters)}
        data-publish-refused={@publish_refused?}
        data-test-id="bp-paper-masters"
        hidden
      ></div>

      <%!-- Right-click block context-menu host. A zero-layout hidden carrier for
            the BarkparkPaperContextMenu hook (defined in root.html.heex). It is a
            SEPARATE hook because BarkparkPaperSortable already owns this editor
            container and LiveView allows one hook per element. On `contextmenu`
            over a [data-edit-block-id] block the hook opens a fixed singleton
            menu (appended to <body>) whose items push the SAME paper-move-block /
            paper-delete-block events as the hover toolbar; off a block the native
            browser menu is left alone. No layout impact at rest. --%>
      <div
        id="bp-paper-context-menu-host"
        phx-hook="BarkparkPaperContextMenu"
        data-test-id="bp-paper-context-menu-host"
        hidden
      ></div>

      <.properties_panel
        rows={Enum.map(@bound_blocks, fn b -> {b, descriptor_for(@descriptors, b)} end)}
        unbound={Enum.filter(@descriptors, fn d -> d.count == 0 end)}
        dataset={@dataset}
        api_token_raw={@api_token_raw}
        scope_prefix={@scope_prefix}
        picker_browse={@picker_browse}
        doc_type={@doc_type}
        paper_rev={@paper_rev}
        document_rev={@document_rev}
        root_slug={@slug}
        doc_key={@paper_doc_key}
        canvas_enabled={@canvas_on?}
        paper_links={@paper_links}
        tree_identity_safe={@tree_identity_safe}
        table_editor_target_ids={@table_editor_target_ids}
      />

      <%!-- spd-w18 — an honest empty state names WHICH document is empty and
            WHAT it is. It used to read "This paper has no body blocks yet" to
            someone editing a SESSION (sessions take this identical path), with
            no id to tell one empty document from another, painted in the same
            faint grey the owner read as inert chrome (contrast raised in
            root.html.heex). --%>
      <p :if={@free_blocks == []} class="bp-paper-editor-empty">
        {gettext("This %{type} (", type: @doc_type)}<code>{@slug}</code>{gettext(") has no body blocks yet. Add one below.")}
      </p>

      <%= if @canvas_on? do %>
        <%!-- Phase-4 S2 (flag ON) — the continuous-canvas render. The free-block
              list was partitioned into maximal contiguous PROSE runs upstream
              (@segments). Each {:run, blocks} becomes ONE <bp-paper-canvas> in a
              phx-update="ignore" wrapper KEYED BY THE PAPER'S SLUG + THE RUN'S
              ORDINAL (stable within a paper, unique across papers), so the
              canvas survives re-renders in place, a mid-edit re-partition only
              re-keys the affected run, and a paper→paper jump remounts fresh
              instead of morphdom reusing the old paper's wrapper. The run's
              blocks ride a data-canvas-blocks attribute the BarkparkPaperCanvas
              hook reads into `el.blocks`. Each {:block, b} (a non-prose run
              boundary) renders via the UNCHANGED per-block widget below
              (edit_block/1) — same toolbar, same fields, same ops. The
              data-expected-fields carrier above stays OUTSIDE every ignore
              wrapper (it re-renders on each block-list change). --%>
        <%= for item <- @render_items do %>
          <%= case item do %>
            <% {:seg, {:run, run_blocks, run_ordinal, locked_tail}} -> %>
              <.canvas_run
                slug={@slug}
                run_blocks={run_blocks}
                run_ordinal={run_ordinal}
                locked_tail={locked_tail}
                constraints={@paper_constraints}
                dataset={@dataset}
                api_token_raw={@api_token_raw}
                scope_prefix={@scope_prefix}
                picker_browse={@picker_browse}
                doc_key={@paper_doc_key}
                paper_rev={@doc_type == "paper" && @paper_rev}
                document_rev={@doc_type != "paper" && @document_rev}
              />
            <% {:seg, {:block, block, index}} -> %>
              <.edit_block
                block={block}
                index={index}
                last_index={@last_index}
                prev_locked={
                  index > 0 and
                    Map.get(Enum.at(@free_blocks, index - 1) || %{}, "locked") == true
                }
                dataset={@dataset}
                api_token_raw={@api_token_raw}
                scope_prefix={@scope_prefix}
                picker_browse={@picker_browse}
                task_previews={@task_previews}
                paper_links={@paper_links}
                doc_type={@doc_type}
                paper_rev={@paper_rev}
                document_rev={@document_rev}
                root_slug={@slug}
                doc_key={@paper_doc_key}
                canvas_enabled={@canvas_on?}
                tree_identity_safe={@tree_identity_safe}
                table_editor_target_ids={@table_editor_target_ids}
                canvas_retained={@canvas_retained}
                masters_impl={is_list(@masters) && @masters_impl}
                publish_refused?={@publish_refused?}
                master_render={@master_render}
              />
            <% {:ghosts, ghosts, anchor_id} -> %>
              <.ghost_slots_group ghosts={ghosts} anchor_id={anchor_id} />
          <% end %>
        <% end %>
      <% else %>
        <%!-- Flag OFF (default): the EXISTING per-block list render, verbatim and
              unmoved. This is the shipped path — byte-identical to before S2. --%>
        <div
          :for={{block, index} <- Enum.with_index(@free_blocks)}
          class="bp-paper-edit-block"
          data-edit-block-id={Map.get(block, "id")}
          data-block-type={Map.get(block, "type")}
          data-block-locked={Map.get(block, "locked") == true && "true"}
        >
          <div class="bp-paper-edit-toolbar">
            <%!-- pdd-t2: a locked block's grip is INERT — no draggable, no
                  data-drag-grip, a template hint instead of "Drag to reorder"
                  (same contract as edit_block/1 below). --%>
            <span
              class="bp-paper-drag-grip"
              data-drag-grip={Map.get(block, "locked") != true}
              draggable={Map.get(block, "locked") != true && "true"}
              title={
                if Map.get(block, "locked") == true,
                  do: gettext("Part of the document template"),
                  else: gettext("Drag to reorder")
              }
              aria-label={
                if Map.get(block, "locked") == true,
                  do: gettext("Part of the document template"),
                  else: gettext("Drag to reorder block")
              }
              tabindex={Map.get(block, "locked") == true && "0"}
              data-test-id="paper-drag-grip"
            >⋮⋮</span>
            <span class="bp-paper-edit-kind"><%= Map.get(block, "type") %></span>
            <span class="bp-paper-edit-actions">
              <%!-- Doctrine template lock (pdd-t2): a locked mandated block can't
                    be moved or deleted, so its ▲▼/× controls are HIDDEN and a calm
                    lock note stands in their place — chrome, never an error. The
                    server backstops it either way (patch.ex). The block BELOW a
                    locked block disables ▲ (moving it up would displace the
                    locked block — an affordance the server would reject). --%>
              <button
                :if={Map.get(block, "locked") != true}
                type="button"
                class="btn btn-ghost btn-sm"
                title={gettext("Move up")}
                aria-label={move_block_label(block, :up)}
                phx-click="paper-move-block"
                phx-value-id={Map.get(block, "id")}
                phx-value-dir="up"
                disabled={
                  index == 0 or
                    Map.get(Enum.at(@free_blocks, index - 1) || %{}, "locked") == true
                }
                data-test-id="paper-move-up"
              >▲</button>
              <button
                :if={Map.get(block, "locked") != true}
                type="button"
                class="btn btn-ghost btn-sm"
                title={gettext("Move down")}
                aria-label={move_block_label(block, :down)}
                phx-click="paper-move-block"
                phx-value-id={Map.get(block, "id")}
                phx-value-dir="down"
                disabled={index == @last_index}
                data-test-id="paper-move-down"
              >▼</button>
              <button
                :if={Map.get(block, "locked") != true}
                type="button"
                class="btn btn-destructive btn-sm"
                title={gettext("Delete block")}
                aria-label={delete_block_label(block)}
                phx-click="paper-delete-block"
                phx-value-id={Map.get(block, "id")}
                data-test-id="paper-delete-block"
              >×</button>
              <span
                :if={Map.get(block, "locked") == true}
                class="bp-paper-lock-note"
                title={gettext("Part of the document template")}
                data-test-id="paper-locked-note"
              >🔒 {gettext("Locked")}</span>
            </span>
          </div>
          <.paper_block_fields
            block={block}
            dataset={@dataset}
            api_token_raw={@api_token_raw}
            scope_prefix={@scope_prefix}
            picker_browse={@picker_browse}
            doc_type={@doc_type}
            paper_rev={@paper_rev}
            document_rev={@document_rev}
            root_slug={@slug}
            doc_key={@paper_doc_key}
            canvas_enabled={@canvas_on?}
            paper_links={@paper_links}
            tree_identity_safe={@tree_identity_safe}
            table_editor_target_ids={@table_editor_target_ids}
            canvas_retained={@canvas_retained}
            master_render={@master_render}
          />
        </div>
      <% end %>

      <%!-- Add-block dropdown. The `+ Add` <select> fires append-block (no
            anchor) of the chosen type via paper-add-block. Every portable-doc
            block type is creatable here (P3.1), grouped by optgroup so the
            list stays scannable: Text (rich-text), Basic fields (leaf field-*),
            Media & reference (picker field-*), Structured (v2 composite). Each
            choice resolves to default_block/2 and is applied through the SAME
            paper-add-block → paper_op pipeline. --%>
      <form
        class="bp-paper-add-block"
        phx-submit="paper-add-block"
        data-test-id="paper-add-block"
      >
        <label>
          <%= gettext("+ Add block") %>
          <.bp_select name="block-type" options={add_block_options()} />
        </label>
        <button type="submit" class="btn btn-primary btn-sm"><%= gettext("Add") %></button>
      </form>

      <%!-- Doc footer (gap #4): live word + block count and a save affordance,
            mirroring the original PortableDoc editor's status bar. Counts come
            from the server-side block list (beta_doc_stats/1), refreshed on each
            persisted block op. --%>
      <footer class="bp-paper-footer" data-test-id="bp-paper-footer">
        <span><%= ngettext("1 word", "%{count} words", @doc_stats.words) %></span>
        <span class="bp-paper-footer-sep">·</span>
        <span><%= ngettext("1 block", "%{count} blocks", @doc_stats.blocks) %></span>
        <span
          :if={@canvas_eligible and @doc_type == "paper"}
          class="bp-paper-history-controls"
          role="group"
          aria-label={gettext("Content change history")}
        >
          <button
            type="button"
            class="btn btn-ghost btn-sm"
            data-paper-history-action="undo"
            aria-label={gettext("Undo content change")}
            disabled
          ><%= gettext("Undo") %></button>
          <button
            type="button"
            class="btn btn-ghost btn-sm"
            data-paper-history-action="redo"
            aria-label={gettext("Redo content change")}
            disabled
          ><%= gettext("Redo") %></button>
          <span data-paper-history-status role="status" aria-live="polite"></span>
        </span>
        <%!-- sup-w5 — the save affordance now ECHOES the socket-owned
              @save_status instead of a hardcoded "✓ Auto-saved" that lied
              through "Save failed"/plugin halts. role=status + aria-live=polite
              so assistive tech announces each state change (accessibility parity
              with the classic editor's save-status region). The ✓ affix is kept
              ONLY for the calm "Auto-saved" token; every other state (incl. the
              empty pre-write open) shows the raw server text. --%>
        <span
          class="bp-paper-footer-save"
          role="status"
          aria-live="polite"
          data-test-id="bp-paper-footer-save"
        ><%= save_status_label(@save_status) %></span>
      </footer>
    </div>
    """
  end

  # sup-w5 — footer save label. The calm token keeps its premium ✓ affix; every
  # other server state ("Save failed", the empty pre-write open, …) is echoed
  # VERBATIM so the footer can never lie about a failed or vetoed write.
  # The known server tokens read in the Studio language; any other server text
  # is still echoed verbatim. The hooks recognise the translated calm token as
  # transient through the same `:paper_hooks` map (task-e8a5c972b7720591).
  defp save_status_label(status), do: BarkparkWeb.Studio.SaveStatus.label(status)

  # The `+ Add block` menu, grouped by optgroup so the (long) list of creatable
  # portable-doc block types stays scannable. Each value resolves to
  # `default_block/2` and is applied through the paper-add-block → paper_op
  # pipeline. `{group, [{value, label}, …]}` tuples render as `<optgroup>`s via
  # `StudioComponents.Controls.bp_select/1`.
  defp add_block_options do
    [
      {gettext("Text"),
       [
         {"paragraph", gettext("Paragraph")},
         {"heading", gettext("Heading")},
         {"list", gettext("List")},
         {"callout", gettext("Callout")},
         {"code", gettext("Code")},
         {"blockquote", gettext("Blockquote")},
         {"divider", gettext("Divider")},
         {"section", gettext("Section")},
         {"expandable", gettext("Expandable")},
         {"steps", gettext("Steps")},
         {"tabs", gettext("Tabs")}
       ]},
      {gettext("Article chrome"),
       [
         {"eyebrow", gettext("Eyebrow")},
         {"byline", gettext("Byline")},
         {"ingress", gettext("Ingress")},
         {"pullquote", gettext("Pullquote")}
       ]},
      {gettext("Visual"),
       [
         {"action", gettext("Action")},
         {"card", gettext("Card")},
         {"table", gettext("Table")},
         {"terminal", gettext("Terminal")},
         {"stage", gettext("Stage")},
         {"note", gettext("Note")},
         {"diagram", gettext("Diagram")},
         {"figure", gettext("Figure")},
         {"equation", gettext("Equation")},
         {"route", gettext("Route")},
         {"toc", gettext("Table of contents")},
         {"criteria-progress", gettext("Criteria progress")},
         {"gauge-list", gettext("Gauge list")},
         {"bar-chart", gettext("Bar chart")}
       ]},
      {gettext("Technical"),
       [
         {"diff", gettext("Diff")},
         {"filetree", gettext("File tree")},
         {"footnote", gettext("Footnotes")},
         {"code-tabs", gettext("Code tabs")},
         {"api-endpoint", gettext("API endpoint")}
       ]},
      {gettext("Interactive"),
       [
         {"form", gettext("Form")},
         {"questionnaire", gettext("Questionnaire")}
       ]},
      {gettext("Basic fields"),
       [
         {"field-string", gettext("String")},
         {"field-slug", gettext("Slug")},
         {"field-text", gettext("Long text")},
         {"field-boolean", gettext("Boolean")},
         {"field-select", gettext("Select")},
         {"field-datetime", gettext("Date & time")},
         {"field-color", gettext("Color")},
         {"field-number", gettext("Number")}
       ]},
      {gettext("Media & reference"),
       [
         {"field-image", gettext("Image")},
         {"field-reference", gettext("Reference")},
         {"paper-links", gettext("Paper links")},
         {"video", gettext("Video")}
       ]},
      {gettext("Structured"),
       [
         {"columns", gettext("Columns")},
         {"composite", gettext("Composite")},
         {"arrayOf", gettext("Array of")},
         {"codelist", gettext("Code list")},
         {"localizedText", gettext("Localized text")}
       ]}
    ]
  end

  # Phase-4 S2: stamp each `{:block, b}` segment with its index in the FREE-block
  # list (the same index the OFF-path :for would assign), so the move ▲/▼ buttons
  # disable at the real body boundaries. The running counter advances by
  # `length(run)` across a `{:run, …}` so the index of the NEXT non-prose block
  # stays aligned with its position among the free blocks (the move-block handler
  # resolves the index by id; this only drives `disabled`).
  #
  # Bug #1a: ALSO stamp each `{:run, …}` with its run ORDINAL (0, 1, 2 … over runs
  # in document order) via PaperCanvas.with_run_ordinals/1 — the SAME helper
  # push_canvas_echo uses — so the wrapper id and the echo are keyed identically.
  # The two counters are independent: the free-block index (for ▲/▼ disabled) and
  # the run ordinal (for the stable wrapper id). We compute the run ordinal first,
  # then thread the free-block index across the now-ordinal-tagged segments.
  defp index_segments(segments) do
    {out, _i} =
      segments
      |> PaperCanvas.with_run_ordinals()
      |> Enum.map_reduce(0, fn
        {:run, blocks, ordinal}, i -> {{:run, blocks, ordinal}, i + length(blocks)}
        {:block, block}, i -> {{:block, block, i}, i + 1}
      end)

    annotate_locked_tails(out)
  end

  # pdd-t2: stamp each `{:run, …}` with whether the segment DIRECTLY AFTER it is
  # a template-locked boundary block (the locked featured image right after the
  # title run is THE case — `image` is not canvas-eligible, so the locked title
  # rides alone in run 0 and the run's transaction veto cannot see the featured
  # block a run-growing edit would displace). The flag rides to the canvas as
  # `data-locked-tail`, where locks.js vetoes run GROWTH. Two runs are never
  # adjacent (runs are maximal), so only the run→block seam needs a look-ahead.
  defp annotate_locked_tails([{:run, blocks, ordinal} | rest]) do
    locked_tail =
      case rest do
        [{:block, block, _index} | _] -> Map.get(block, "locked") == true
        _ -> false
      end

    [{:run, blocks, ordinal, locked_tail} | annotate_locked_tails(rest)]
  end

  defp annotate_locked_tails([segment | rest]), do: [segment | annotate_locked_tails(rest)]
  defp annotate_locked_tails([]), do: []

  # ── pdd-t20c: the constraint vocabulary in the editor (ghost slots + the stamp) ──

  # The JSON constraint payload for the canvas host — ONLY for docs that already
  # carry locked blocks (a doctrine paper). A plain paper (no locked title) gets
  # nil, so the `data-canvas-constraints` attribute renders empty and the WC vetoes
  # nothing — byte-untouched (D3).
  defp doc_constraints(blocks) when is_list(blocks) do
    if doctrine_paper?(blocks), do: Jason.encode!(Template.client_declarations()), else: nil
  end

  defp doc_constraints(_), do: nil

  defp doctrine_paper?(blocks) do
    Enum.any?(blocks, fn b -> is_map(b) and Map.get(b, "locked") == true end)
  end

  # The GHOST SLOTS to offer: each OPTIONAL declaration whose kind is ABSENT from the
  # doc AND whose materialization is provably save-safe right now (inserting after
  # its anchor would not displace a locked block — so the affordance can NEVER
  # produce a save error, doctrine rule 5). Only for a doctrine paper. The pure twin
  # of canvas/constraints.js ghostSlots, gated by the same "carries locked" rule as
  # the stamp so a non-doctrine paper offers nothing.
  @doc false
  def ghost_slots(blocks) when is_list(blocks) do
    if doctrine_paper?(blocks) do
      present = MapSet.new(blocks, &block_role/1)

      Template.client_declarations()
      |> Enum.filter(fn d ->
        d["presence"] == "optional" and not MapSet.member?(present, d["kind"]) and
          materialize_safe?(blocks, get_in(d, ["position", "after"]))
      end)
      |> Enum.map(fn d ->
        %{
          kind: d["kind"],
          role: d["kind"],
          locked: d["locked"] == true,
          after: get_in(d, ["position", "after"])
        }
      end)
    else
      []
    end
  end

  def ghost_slots(_), do: []

  # Materializing a ghost inserts its block DIRECTLY AFTER the block carrying the
  # anchor role. That is save-safe iff the block currently occupying that next slot
  # is NOT locked (inserting there would otherwise displace a locked block and the
  # server rejects it — check_locked_placement). Absent anchor / absent next block
  # ⇒ safe (nothing to displace).
  defp materialize_safe?(blocks, nil), do: is_list(blocks)

  defp materialize_safe?(blocks, anchor_role) do
    case Enum.find_index(blocks, fn b -> block_role(b) == anchor_role end) do
      nil ->
        false

      idx ->
        case Enum.at(blocks, idx + 1) do
          nil -> true
          next -> Map.get(next, "locked") != true
        end
    end
  end

  defp block_role(b) when is_map(b), do: Map.get(b, "role")
  defp block_role(_), do: nil

  defp title_block_id(blocks) do
    case Enum.find(blocks, fn b -> block_role(b) == "title" end) do
      %{"id" => id} -> id
      _ -> nil
    end
  end

  defp run_contains_role?({:run, blocks, _ordinal, _locked_tail}, role),
    do: Enum.any?(blocks, fn b -> block_role(b) == role end)

  defp run_contains_role?({:block, block, _index}, role), do: block_role(block) == role
  defp run_contains_role?(_, _), do: false

  # Interleave the ghost slots into the segment stream: wrap every segment as
  # `{:seg, segment}`, and place the whole ghost group RIGHT AFTER the first segment
  # that carries the anchor (the "title" run). The group carries the anchor block id
  # so a click materializes the block after the title via the op path. A paper with
  # no ghosts renders the segments verbatim (byte-untouched).
  defp interleave_ghosts(segments, free) do
    case ghost_slots(free) do
      [] ->
        Enum.map(segments, &{:seg, &1})

      ghosts ->
        anchor_id = title_block_id(free)

        {items, _placed} =
          Enum.map_reduce(segments, false, fn seg, placed ->
            if not placed and run_contains_role?(seg, "title") do
              {[{:seg, seg}, {:ghosts, ghosts, anchor_id}], true}
            else
              {[{:seg, seg}], placed}
            end
          end)

        List.flatten(items)
    end
  end

  # Phase-4 S2 (flag ON): ONE <bp-paper-canvas> over a maximal prose run. The
  # phx-update="ignore" wrapper is KEYED BY THE PAPER'S SLUG + THE RUN'S ORDINAL
  # (Bug #1a: the ordinal is a STABLE run id that survives a leading-block change,
  # NOT the mutable first-block id; Bug #1c: the slug namespaces the id per paper —
  # a bare ordinal collides across papers, and morphdom's global keyed-node reuse
  # then TRANSPLANTS the old paper's ignore wrapper into the new paper's editor on
  # a patch-navigation, leaving the previous paper's canvas on screen) so LiveView
  # never re-diffs the canvas's internal DOM (caret/selection preserved), a
  # leading-block delete keeps the run at the same ordinal → no remount, and a
  # paper→paper jump changes every wrapper id → fresh mount → fresh seed. The
  # run's blocks ride `data-canvas-blocks` (Jason-encoded); the BarkparkPaperCanvas
  # hook reads it into `el.blocks` and forwards the canvas's bp-canvas-ops as a
  # `paper-ops` pushEvent. The <bp-paper-canvas> element + run-convert projector
  # already ship in the bundle (S0+S1) — this only mounts it. The matching echo in
  # push_canvas_echo keys each run by the SAME slug+ordinal so it routes to this
  # wrapper.
  attr(:slug, :string, required: true)
  attr(:run_blocks, :list, required: true)
  attr(:run_ordinal, :integer, required: true)
  # pdd-t2: true when the block DIRECTLY AFTER this run is template-locked (the
  # featured image boundary after the title run). Rides to the canvas WC as
  # data-locked-tail via the hook; locks.js then vetoes any run GROWTH (a new
  # node in this run would displace the locked follower — the server invariant
  # would reject the resulting insert anyway; the veto keeps it a calm no-op).
  attr(:locked_tail, :boolean, default: false)
  # The picker FETCH-SCOPE for any field-image / field-reference riding this run. The
  # canvas mounts those pickers (bp-media-picker / bp-reference-picker) as control-atom
  # node-views; each WC fetches its own data over HTTP scoped by a dataset (+ a bearer
  # token for media uploads). We carry the SAME scope the per-block picker render uses
  # (the `field-image` / `field-reference` clauses of `paper_block_fields/1` —
  # `dataset` + `data-token={@api_token_raw}`) on the canvas
  # HOST element via data-dataset / data-token, so a picker inside the run fetches /
  # uploads exactly as it does in the per-block path. A run with NO picker carries them
  # harmlessly (the canvas reads them only when mounting a picker node-view).
  attr(:dataset, :string, default: "production")
  attr(:api_token_raw, :string, default: "")
  attr(:scope_prefix, :string, default: "")
  attr(:picker_browse, :boolean, default: true)
  # pdd-t20c: the doc's constraint vocabulary (JSON-encoded
  # Template.paper_declarations()), stamped only for docs that carry locked blocks —
  # additive. Rides to the canvas WC as data-constraints via the hook; the WC's
  # filterTransaction then vetoes a cardinality/relative-order violation calmly.
  attr(:constraints, :string, default: nil)
  attr(:doc_key, :string, required: true)
  attr(:paper_rev, :any, default: nil)
  attr(:document_rev, :string, default: nil)
  attr(:container_id, :string, default: nil)
  attr(:container_kind, :string, default: nil)
  attr(:container_row_id, :string, default: nil)
  attr(:container_column_index, :integer, default: nil)

  def canvas_run(assigns) do
    assigns = assign(assigns, :run_id, PaperCanvas.run_id(assigns.slug, assigns.run_ordinal))

    ~H"""
    <div
      phx-update="ignore"
      id={"paper-canvas-" <> @run_id}
      phx-hook="BarkparkPaperCanvas"
      class="bp-paper-edit-canvas"
      data-canvas-blocks={Jason.encode!(@run_blocks)}
      data-canvas-dataset={@dataset}
      data-canvas-token={@api_token_raw}
      data-canvas-scope-prefix={@scope_prefix}
      data-canvas-picker-browse={@picker_browse && "true" || "false"}
      data-canvas-locked-tail={@locked_tail && "true"}
      data-canvas-constraints={@constraints}
      data-strings={BarkparkWeb.StudioLocale.component_strings(:paper_canvas)}
      data-canvas-media-strings={BarkparkWeb.StudioLocale.component_strings(:media)}
      data-canvas-reference-strings={BarkparkWeb.StudioLocale.component_strings(:reference)}
      data-paper-doc-key={@doc_key}
      data-paper-rev={@paper_rev}
      data-document-rev={@document_rev}
      data-paper-container-id={@container_id}
      data-paper-container-run={@container_id && @run_ordinal}
      data-paper-container-kind={if is_nil(@container_id), do: "document", else: @container_kind}
      data-paper-container-row-id={@container_row_id}
      data-paper-container-column-index={@container_column_index}
      data-test-id="paper-canvas-run"
    >
      <bp-paper-canvas></bp-paper-canvas>
    </div>
    """
  end

  # pdd-t20c: the GHOST SLOTS for a doctrine paper's absent optional blocks — the
  # t13 featured-placeholder pattern GENERALIZED. Each ghost is a calm, evergreen,
  # keyboard-reachable affordance sitting in its enforced place (after the title
  # run). A click MATERIALIZES the real block after the anchor via the SAME op path
  # the canvas uses (paper-materialize-slot → insert-after) — the ghost itself is
  # LiveView-rendered chrome that NEVER enters the PM doc or the save baseline (D5):
  # an untouched paper saves zero ops. Only save-safe ghosts are offered
  # (`ghost_slots/1` gates on non-displacement), so a click can never error (rule 5).
  attr(:ghosts, :list, required: true)
  attr(:anchor_id, :string, default: nil)

  def ghost_slots_group(assigns) do
    ~H"""
    <div class="bp-paper-ghost-slots" data-test-id="paper-ghost-slots">
      <button
        :for={g <- @ghosts}
        type="button"
        class={"bp-paper-ghost-slot bp-paper-ghost-#{g.kind}"}
        phx-click="paper-materialize-slot"
        phx-value-kind={g.kind}
        phx-value-after={@anchor_id}
        data-test-id={"paper-ghost-#{g.kind}"}
        aria-label={ghost_aria_label(g.kind)}
      >
        <span class="bp-paper-ghost-icon" aria-hidden="true"><%= ghost_glyph(g.kind) %></span>
        <span class="bp-paper-ghost-body">
          <span class="bp-paper-ghost-label"><%= ghost_label(g.kind) %></span>
          <span class="bp-paper-ghost-hint"><%= ghost_hint(g.kind) %></span>
        </span>
      </button>
    </div>
    """
  end

  # Calm copy for each ghost kind — the affordance is chrome, not an error.
  defp ghost_label("featured"), do: gettext("Add a featured image")
  defp ghost_label("ingress"), do: gettext("Ingress — the lead paragraph")
  defp ghost_label(kind), do: gettext("Add %{kind}", kind: kind)

  defp ghost_hint("featured"), do: gettext("Optional · sits above the article, after the title")
  defp ghost_hint("ingress"), do: gettext("Optional · the standfirst that opens the piece")
  defp ghost_hint(_), do: gettext("Optional")

  defp ghost_glyph("featured"), do: "🖼"
  defp ghost_glyph("ingress"), do: "¶"
  defp ghost_glyph(_), do: "＋"

  defp ghost_aria_label("featured"),
    do: gettext("Add the optional featured image, after the title")

  defp ghost_aria_label("ingress"),
    do: gettext("Add the optional ingress lead paragraph, after the title")

  defp ghost_aria_label(kind), do: gettext("Add the optional %{kind}", kind: kind)

  # The per-block edit row (toolbar + type-aware fields). Extracted verbatim from
  # paper_block_editor/1's block :for so BOTH the flag-OFF list render and the
  # flag-ON non-prose run-boundary render call the SAME markup — the OFF path is
  # byte-identical (a function component inlines the same ~H output). `index` /
  # `last_index` drive the move ▲/▼ disabled state exactly as before.
  attr(:block, :map, required: true)
  attr(:index, :integer, required: true)
  attr(:last_index, :integer, required: true)
  # pdd-t2: whether the block DIRECTLY ABOVE this one is template-locked. Moving
  # this block up would displace that locked block (the server invariant rejects
  # it), so the ▲ control disables — the affordance is never offered and then
  # denied with an error flash.
  attr(:prev_locked, :boolean, default: false)
  attr(:dataset, :string, default: "production")
  attr(:api_token_raw, :string, default: "")
  attr(:scope_prefix, :string, default: "")
  attr(:picker_browse, :boolean, default: true)
  # t9 — the id-keyed live-preview map (paper_block_editor passes it through);
  # only a task-type block reads its own entry. Default keeps every other call
  # site (and every non-task block) byte-identical.
  attr(:task_previews, :map, default: %{})
  attr(:doc_type, :string, default: "paper")
  attr(:paper_rev, :integer, default: 0)
  attr(:document_rev, :string, default: nil)
  attr(:root_slug, :string, default: "")
  attr(:doc_key, :string, default: nil)
  attr(:canvas_enabled, :boolean, default: false)
  attr(:paper_links, :map, default: %{})
  attr(:tree_identity_safe, :boolean, default: true)
  attr(:table_editor_target_ids, :any, default: nil)
  attr(:canvas_retained, :any, default: nil)
  attr(:masters_impl, :any, default: nil)
  attr(:publish_refused?, :boolean, default: false)
  attr(:master_render, :any, default: nil)

  def edit_block(assigns) do
    ~H"""
    <div
      class="bp-paper-edit-block"
      data-edit-block-id={Map.get(@block, "id")}
      data-block-type={Map.get(@block, "type")}
      data-block-locked={Map.get(@block, "locked") == true && "true"}
    >
      <div class="bp-paper-edit-toolbar">
        <%!-- pdd-t2: a locked block's grip is INERT — no draggable, no
              data-drag-grip (the sortable hook cancels any drag not started on
              a grip), a template hint instead of "Drag to reorder". Kept in the
              row so the toolbar keeps its shape. --%>
        <span
          class="bp-paper-drag-grip"
          data-drag-grip={Map.get(@block, "locked") != true}
          draggable={Map.get(@block, "locked") != true && "true"}
          title={
            if Map.get(@block, "locked") == true,
              do: gettext("Part of the document template"),
              else: gettext("Drag to reorder")
          }
          aria-label={
            if Map.get(@block, "locked") == true,
              do: gettext("Part of the document template"),
              else: gettext("Drag to reorder block")
          }
          tabindex={Map.get(@block, "locked") == true && "0"}
          data-test-id="paper-drag-grip"
        >⋮⋮</span>
        <span class="bp-paper-edit-kind"><%= Map.get(@block, "type") %></span>
        <span class="bp-paper-edit-actions">
          <%!-- Doctrine template lock (pdd-t2): a locked mandated block hides its
                ▲▼/× controls and shows a calm lock note instead — same contract as
                the flag-OFF list render above. --%>
          <button
            :if={Map.get(@block, "locked") != true}
            type="button"
            class="btn btn-ghost btn-sm"
            title={gettext("Move up")}
            aria-label={move_block_label(@block, :up)}
            phx-click="paper-move-block"
            phx-value-id={Map.get(@block, "id")}
            phx-value-dir="up"
            disabled={@index == 0 or @prev_locked}
            data-test-id="paper-move-up"
          >▲</button>
          <button
            :if={Map.get(@block, "locked") != true}
            type="button"
            class="btn btn-ghost btn-sm"
            title={gettext("Move down")}
            aria-label={move_block_label(@block, :down)}
            phx-click="paper-move-block"
            phx-value-id={Map.get(@block, "id")}
            phx-value-dir="down"
            disabled={@index == @last_index}
            data-test-id="paper-move-down"
          >▼</button>
          <%!-- Paper masters (task-3b6e562e916c8ce4): save this element,
                widget or section as a master. Offered only where the pane may
                write and masters are available (masters_impl) and the block is
                masterable — the same refusal set `save_master/4` enforces. --%>
          <button
            :if={@masters_impl && !@publish_refused? && @masters_impl.masterable?(@block)}
            type="button"
            class="btn btn-ghost btn-sm"
            title={gettext("Save as master")}
            aria-label={gettext("Save block as master")}
            phx-click="paper-save-master"
            phx-value-block_id={Map.get(@block, "id")}
            data-test-id="paper-save-master"
          >☆</button>
          <%!-- Linked master instance (task-59f078a2fd248698): Pin freezes it
                to the master's latest PUBLISHED revision, the one the public
                reader shows (task-881d4b6e857b1b65; Unpin follows latest again);
                Detach copies in the PUBLISHED version readers see, never the
                master's draft (task-01c812041613a8d3). Offered only
                where masters are available and the pane may write. --%>
          <button
            :if={@masters_impl && @masters_impl.linked?(@block)}
            type="button"
            class="btn btn-ghost btn-sm"
            title={if linked_pinned?(@block), do: gettext("Unpin: follow the master's latest"), else: gettext("Pin to the master's published version")}
            phx-click="paper-pin-master"
            phx-value-block_id={Map.get(@block, "id")}
            phx-value-pin={if linked_pinned?(@block), do: "false", else: "true"}
            phx-value-if_rev={@paper_rev}
            data-test-id="paper-pin-master"
          >{if linked_pinned?(@block), do: gettext("Unpin"), else: gettext("Pin")}</button>
          <button
            :if={@masters_impl && @masters_impl.linked?(@block)}
            type="button"
            class="btn btn-ghost btn-sm"
            title={gettext("Detach: copy the published version readers see in as plain blocks")}
            phx-click="paper-detach-master"
            phx-value-block_id={Map.get(@block, "id")}
            phx-value-if_rev={@paper_rev}
            data-test-id="paper-detach-master"
          ><%= gettext("Detach") %></button>
          <button
            :if={Map.get(@block, "locked") != true}
            type="button"
            class="btn btn-destructive btn-sm"
            title={gettext("Delete block")}
            aria-label={delete_block_label(@block)}
            phx-click="paper-delete-block"
            phx-value-id={Map.get(@block, "id")}
            data-test-id="paper-delete-block"
          >×</button>
          <span
            :if={Map.get(@block, "locked") == true}
            class="bp-paper-lock-note"
            title={gettext("Part of the document template")}
            data-test-id="paper-locked-note"
          >🔒 {gettext("Locked")}</span>
        </span>
      </div>
      <.task_block_preview
        :if={task_preview_block?(@block)}
        block={@block}
        preview={Map.get(@task_previews, Map.get(@block, "id"))}
      />
      <.paper_block_fields
        block={@block}
        dataset={@dataset}
        api_token_raw={@api_token_raw}
        scope_prefix={@scope_prefix}
        picker_browse={@picker_browse}
        doc_type={@doc_type}
        paper_rev={@paper_rev}
        document_rev={@document_rev}
        root_slug={@root_slug}
        doc_key={@doc_key}
        canvas_enabled={@canvas_enabled}
        paper_links={@paper_links}
        tree_identity_safe={@tree_identity_safe}
        table_editor_target_ids={@table_editor_target_ids}
        canvas_retained={@canvas_retained}
        master_render={@master_render}
      />
    </div>
    """
  end

  # ── t9 — live task-block preview (the boundary-widget consumer) ─────────────
  #
  # The canvas renders task blocks as boundary widgets (they are non-prose), so
  # the LIVE preview paints HERE, server-rendered from @paper_task_previews —
  # the display-only rows Shared.push_task_previews resolves under the session
  # scope. The HTML producer is `Render.render_block/2` — the SAME emitter the
  # /papers reader uses (doctrine rule 3: one producer, byte for byte); the
  # Studio shell is a `.bp-paper-surface` sink, so the canonical paper-surface
  # stylesheet styles it identically. D5 by construction: the preview merges
  # rows onto a COPY (TaskResolver.apply_preview/2) — @block itself (the save
  # baseline / the ops the buttons emit) is never touched.
  attr(:block, :map, required: true)
  # This block's preview entry (snapshot/task/error) or nil (still resolving /
  # un-addressable block).
  attr(:preview, :any, default: nil)

  def task_block_preview(assigns) do
    assigns = assign(assigns, :state, task_preview_state(assigns.block, assigns.preview))

    ~H"""
    <div class="bp-paper-task-preview" data-test-id="paper-task-preview" aria-live="polite">
      <%= case @state do %>
        <% {:ok, html} -> %>
          <%= raw(html) %>
        <% :empty -> %>
          <div class="bp-tasks bp-tasks--empty">{empty_note(@block)}</div>
        <% :error -> %>
          <div class="bp-tasks bp-tasks--empty">
            <%= gettext("Live task preview unavailable — the Tasks plugin may be off.") %>
          </div>
        <% :loading -> %>
          <div class="bp-tasks bp-tasks--empty"><%= gettext("Loading live tasks…") %></div>
      <% end %>
    </div>
    """
  end

  # pdd-t8: broadened from the task-only set to the FULL non-prose fleet — every
  # component block paints the reader's HTML in its boundary widget, not just the
  # query-carrying task blocks. A static block (cards / pipeline / form / …) has no
  # query + no preview entry, so task_preview_state renders it directly. t12a: this
  # gate only fires inside `edit_block/1`, which the flag-ON canvas path renders for
  # `{:block, …}` boundaries only — after the partition flip a fleet block is never
  # such a boundary in the paper pane (it rides a run + paints via `bpFleet`), so this
  # predicate is dormant there; retained infra, its painting proven directly.
  defp task_preview_block?(block),
    do: Map.get(block, "type") in @fleet_preview_types

  # nil/unknown entry on a query block ⇒ still resolving (or the block has no
  # id to key a preview) — an honest "loading" note, never a fake empty board.
  # An author-pinned literal (no query) renders from its own rows directly.
  # pdd-t8: :loading is gated to the QUERY-CARRYING TASK types — only those ever
  # get a preview entry (TaskResolver.preview skips everything else), so a stray
  # "query" key on a static fleet block must render directly, never spin forever.
  defp task_preview_state(block, preview) do
    cond do
      is_map(preview) and preview["error"] == true ->
        :error

      is_map(preview) ->
        block |> TaskResolver.apply_preview(preview) |> rendered_or_empty()

      Map.get(block, "type") in @task_preview_types and Map.has_key?(block, "query") ->
        :loading

      true ->
        rendered_or_empty(block)
    end
  end

  # pdd-t8: the empty note in the block's OWN vocabulary — a task block's
  # emptiness means "the query matched nothing"; a static component block's
  # (cards / pipeline / notes with no items yet) means "no content yet".
  # "No matching tasks." on an empty cards block would be a lie. The static copy
  # mirrors the canvas fleet hook's empty-paint fallback (root.html.heex).
  defp empty_note(block) do
    if Map.get(block, "type") in @task_preview_types,
      do: gettext("No matching tasks."),
      else: gettext("Nothing to show yet.")
  end

  # task_detail_html renders "" for an empty/matchless task — surface that as
  # an explicit empty note instead of a silent blank strip.
  defp rendered_or_empty(block) do
    case Render.render_block(block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article})) do
      html when html in ["", nil] -> :empty
      html -> if String.trim(html) == "", do: :empty, else: {:ok, html}
    end
  end

  # Live document stats for the Beta editor footer (gap #4): top-level block
  # count + total word count across all block text. Pure; recomputed on each
  # render so it tracks the persisted block list.
  defp beta_doc_stats(blocks) when is_list(blocks) do
    words =
      blocks
      |> Enum.map(&beta_node_text/1)
      |> Enum.map(fn t -> t |> String.split(~r/\s+/, trim: true) |> length() end)
      |> Enum.sum()

    %{blocks: length(blocks), words: words}
  end

  defp beta_doc_stats(_), do: %{blocks: 0, words: 0}

  # Recursively gather plain text from a block / inline node — a string, a list,
  # or a map carrying text/value/children/content/items/body. Steps contribute
  # their visible row bodies, but not row titles. Unknown → "".
  defp beta_node_text(s) when is_binary(s), do: s
  defp beta_node_text(list) when is_list(list), do: Enum.map_join(list, " ", &beta_node_text/1)

  defp beta_node_text(%{"type" => "steps", "steps" => steps}) when is_list(steps) do
    Enum.map_join(steps, " ", fn
      row when is_map(row) ->
        row
        |> Map.put("type", "expandable")
        |> Blocks.container_children()
        |> beta_node_text()

      _ ->
        ""
    end)
  end

  defp beta_node_text(%{"type" => "tabs", "tabs" => tabs}) when is_list(tabs) do
    Enum.map_join(tabs, " ", fn
      %{"blocks" => blocks} when is_list(blocks) -> beta_node_text(blocks)
      _ -> ""
    end)
  end

  defp beta_node_text(%{"type" => type} = block) when type in ["form", "questionnaire"] do
    block
    |> Map.get("questions", [])
    |> List.wrap()
    |> Enum.map_join(" ", &beta_form_question_text/1)
  end

  defp beta_node_text(%{"type" => "action", "label" => label}) when is_binary(label), do: label
  defp beta_node_text(%{"type" => "action"}), do: ""

  defp beta_node_text(%{"type" => "stage"} = block) do
    fields = Enum.map(~w(kind title detail), &Slots.stage_field_text(block, &1))

    provenance =
      Enum.map(~w(files source), fn field ->
        case Map.get(block, field) do
          value when is_binary(value) -> value
          value when is_integer(value) and field == "files" -> to_string(value)
          _ -> ""
        end
      end)

    Enum.join(fields ++ provenance, " ")
  end

  defp beta_node_text(%{"type" => "card"} = block) do
    non_action =
      ~w(media title body)
      |> Enum.map_join(" ", fn slot -> block |> Slots.slot_elements(slot) |> beta_node_text() end)

    action =
      block
      |> Slots.slot_elements("action")
      |> Enum.map_join(" ", fn
        %{"type" => "action", "label" => label} when is_binary(label) -> label
        _ -> ""
      end)

    non_action <> " " <> action
  end

  defp beta_node_text(%{"type" => "figure"} = block) do
    child_text =
      case Map.get(block, "child") do
        child when is_map(child) -> beta_node_text(child)
        _malformed -> ""
      end

    child_text <> " " <> beta_figure_caption_text(Map.get(block, "caption"))
  end

  defp beta_node_text(%{"type" => "section", "blocks" => blocks} = block)
       when is_list(blocks) do
    beta_form_visible_string(Map.get(block, "title")) <> " " <> beta_node_text(blocks)
  end

  defp beta_node_text(%{"type" => "columns", "columns" => columns}) when is_list(columns) do
    columns
    |> Enum.filter(&is_list/1)
    |> beta_node_text()
  end

  defp beta_node_text(%{} = m) do
    ["text", "value", "children", "content", "items", "body"]
    |> Enum.map_join(" ", fn k -> beta_node_text(Map.get(m, k)) end)
  end

  defp beta_node_text(_), do: ""

  defp beta_form_question_text(question) when is_map(question) do
    copy =
      ~w(prompt rationale recommendation)
      |> Enum.map_join(" ", fn field -> beta_form_visible_string(question[field]) end)

    options =
      if beta_form_visible_string(Map.get(question, "type", "text")) in ["single", "multi"] do
        question
        |> Map.get("options", [])
        |> List.wrap()
        |> Enum.map_join(" ", &beta_form_visible_string/1)
      else
        ""
      end

    copy <> " " <> options
  end

  defp beta_form_question_text(_question), do: ""

  defp beta_form_visible_string(value) when is_binary(value), do: value

  defp beta_form_visible_string(value) when is_atom(value) or is_number(value),
    do: to_string(value)

  defp beta_form_visible_string(_value), do: ""

  defp beta_figure_caption_text(nil), do: ""
  defp beta_figure_caption_text(value) when is_binary(value), do: value

  defp beta_figure_caption_text(value) when is_atom(value) or is_number(value),
    do: to_string(value)

  defp beta_figure_caption_text(_value), do: ""

  # ── Properties panel (Storage Model A) ──────────────────────────────────────
  # A collapsible section ABOVE the body editor. Each row is a BOUND field-block
  # rendered as: schema label + type/cap badge + unbind × + the EXISTING value
  # control (paper_block_fields/1, unchanged — so the JS bridge + LiveComponent
  # keep working). The Add-property <select> lists unbound expected fields. The
  # panel emits NO new ops beyond paper-add-property / paper-unbind-property.
  attr(:rows, :list, default: [])
  attr(:unbound, :list, default: [])
  attr(:dataset, :string, default: "production")
  attr(:api_token_raw, :string, default: "")
  attr(:scope_prefix, :string, default: "")
  attr(:picker_browse, :boolean, default: true)
  attr(:doc_type, :string, default: "paper")
  attr(:paper_rev, :integer, default: 0)
  attr(:document_rev, :string, default: nil)
  attr(:root_slug, :string, default: "")
  attr(:doc_key, :string, default: nil)
  attr(:canvas_enabled, :boolean, default: false)
  attr(:paper_links, :map, default: %{})
  attr(:tree_identity_safe, :boolean, default: true)
  attr(:table_editor_target_ids, :any, default: nil)

  def properties_panel(assigns) do
    ~H"""
    <details
      :if={@rows != [] or @unbound != []}
      class="bp-properties"
      open
      data-test-id="studio-properties-panel"
    >
      <summary class="bp-properties-summary"><%= gettext("Properties") %></summary>

      <div :for={{block, descriptor} <- @rows} class="bp-prop-row" data-prop-block-id={Map.get(block, "id")}>
        <div class="bp-prop-head">
          <span class="bp-prop-label">{prop_label(block, descriptor)}</span>
          <span :if={descriptor} class={"bp-prop-badge " <> if(prop_at_cap?(descriptor), do: "is-at-cap", else: "")}>
            {prop_badge(descriptor)}
          </span>
          <button
            type="button"
            class="btn btn-ghost btn-sm bp-prop-unbind"
            title={gettext("Unbind property")}
            aria-label={gettext("Unbind %{prop}", prop: prop_label(block, descriptor))}
            phx-click="paper-unbind-property"
            phx-value-id={Map.get(block, "id")}
            data-test-id="paper-unbind-property"
          >×</button>
        </div>
        <.paper_block_fields
          block={with_field_controls(block, descriptor)}
          dataset={@dataset}
          api_token_raw={@api_token_raw}
          scope_prefix={@scope_prefix}
          picker_browse={@picker_browse}
          doc_type={@doc_type}
          paper_rev={@paper_rev}
          document_rev={@document_rev}
          root_slug={@root_slug}
          doc_key={@doc_key}
          canvas_enabled={@canvas_enabled}
          paper_links={@paper_links}
          tree_identity_safe={@tree_identity_safe}
          table_editor_target_ids={@table_editor_target_ids}
        />
      </div>

      <form
        :if={@unbound != []}
        class="bp-prop-add"
        phx-submit="paper-add-property"
        data-test-id="paper-add-property"
      >
        <label>
          <%= gettext("+ Add property") %>
          <.bp_select
            name="fieldName"
            prompt={gettext("Choose a field…")}
            options={Enum.map(@unbound, &{&1.name, &1.label})}
          />
        </label>
        <button type="submit" class="btn btn-primary btn-sm"><%= gettext("Add") %></button>
      </form>
    </details>
    """
  end

  # The descriptor whose name matches a bound block's fieldName (nil when the
  # block binds a field not in the current layout — still rendered, bare label).
  defp descriptor_for(descriptors, block) do
    name = Map.get(block, "fieldName")
    Enum.find(descriptors, fn d -> d.name == name end)
  end

  defp table_editor_ids(blocks) do
    case Barkpark.Content.Papers.BlockOps.table_editor_target_ids(blocks) do
      {:ok, ids} -> ids
      {:error, _} -> MapSet.new()
    end
  end

  defp table_editor_projection(block, ids) do
    with true <- MapSet.member?(ids, block["id"]),
         {:ok, projection} <- Barkpark.PortableDoc.TableEditing.project(block) do
      {:ok, Map.merge(projection, %{id: block["id"], type: "table"})}
    else
      _ -> :readonly
    end
  end

  # The block kind in words, for the accessible names of its ▲ ▼ × controls
  # ("Move paragraph block up"): the glyphs alone read as "up-pointing
  # triangle" / "times" (task-e25d03d0a56be4b7).
  defp block_kind(block) do
    case Map.get(block, "type") do
      type when is_binary(type) and type != "" -> kind_word(type)
      _ -> nil
    end
  end

  # The block controls name the block they act on ("Move paragraph block up").
  # A block with no type reads "this block".
  defp move_block_label(block, :up) do
    case block_kind(block) do
      nil -> gettext("Move this block up")
      kind -> gettext("Move %{kind} block up", kind: kind)
    end
  end

  defp move_block_label(block, :down) do
    case block_kind(block) do
      nil -> gettext("Move this block down")
      kind -> gettext("Move %{kind} block down", kind: kind)
    end
  end

  defp delete_block_label(block) do
    case block_kind(block) do
      nil -> gettext("Delete this block")
      kind -> gettext("Delete %{kind} block", kind: kind)
    end
  end

  # A block type in words, for the controls' names. Known types translate;
  # any other reads as its type with dashes as spaces.
  defp kind_word("paragraph"), do: gettext("paragraph")
  defp kind_word("heading"), do: gettext("heading")
  defp kind_word("list"), do: gettext("list")
  defp kind_word("callout"), do: gettext("callout")
  defp kind_word("code"), do: gettext("code")
  defp kind_word("blockquote"), do: gettext("blockquote")
  defp kind_word("divider"), do: gettext("divider")
  defp kind_word("section"), do: gettext("section")
  defp kind_word("expandable"), do: gettext("expandable")
  defp kind_word("steps"), do: gettext("steps")
  defp kind_word("tabs"), do: gettext("tabs")
  defp kind_word("image"), do: gettext("image")
  defp kind_word("table"), do: gettext("table")
  defp kind_word("card"), do: gettext("card")
  defp kind_word("figure"), do: gettext("figure")
  defp kind_word("equation"), do: gettext("equation")
  defp kind_word("diagram"), do: gettext("diagram")
  defp kind_word("note"), do: gettext("note")
  defp kind_word("video"), do: gettext("video")
  defp kind_word("columns"), do: gettext("columns")
  defp kind_word("ingress"), do: gettext("ingress")
  defp kind_word("byline"), do: gettext("byline")
  defp kind_word("eyebrow"), do: gettext("eyebrow")
  defp kind_word("pullquote"), do: gettext("pullquote")
  defp kind_word(type), do: String.replace(type, "-", " ")

  defp prop_label(_block, %{label: label}) when is_binary(label) and label != "", do: label

  defp prop_label(block, _descriptor),
    do: Map.get(block, "label") || Map.get(block, "fieldName") || ""

  defp prop_badge(%{count: count, max: max}) when is_integer(max), do: "#{count}/#{max}"
  defp prop_badge(%{count: count}), do: "#{count}"

  defp prop_at_cap?(%{count: count, max: max}) when is_integer(max), do: count >= max
  defp prop_at_cap?(_), do: false

  attr(:block, :map, required: true)

  defp rich_body_editor(assigns) do
    ~H"""
    <div
      phx-update="ignore"
      id={"paper-ed-" <> Map.fetch!(@block, "id")}
      phx-hook="BarkparkPaperEditor"
      class="bp-paper-edit-wc"
      data-test-id="paper-block-editor-wc"
    >
      <bp-paper-editor data-block={Jason.encode!(@block)}></bp-paper-editor>
    </div>
    """
  end

  attr(:block, :map, required: true)

  defp card_body_editor(assigns) do
    ~H"""
    <div
      phx-update="ignore"
      id={"paper-ed-" <> Map.fetch!(@block, "id")}
      phx-hook="BarkparkPaperEditor"
      class="bp-paper-edit-wc bp-paper-card-body-editor"
      data-test-id="paper-card-body-editor"
    >
      <bp-paper-editor
        data-editor-mode="card-body"
        data-block={Jason.encode!(@block)}
      ></bp-paper-editor>
    </div>
    """
  end

  defp card_action_present?(%{"slots" => %{"action" => [%{"type" => "action"}]}}),
    do: true

  defp card_action_present?(_block), do: false

  defp card_image_direct?(%{"slots" => %{"media" => [media]}}) when is_map(media) do
    is_binary(media["src"]) and media["src"] != "" and
      (not Map.has_key?(media, "type") or media["type"] == "image")
  end

  defp card_image_direct?(_block), do: false

  defp card_image_dom_id(block_id),
    do: "card-image-" <> Base.url_encode64(block_id, padding: false)

  defp card_image_trigger_label(block) do
    case get_in(block, ["slots", "media"]) do
      [%{"alt" => alt}] when is_binary(alt) and alt != "" ->
        gettext("Replace card image: %{alt}", alt: alt)

      _ ->
        gettext("Replace card image")
    end
  end

  defp card_action_label_dom_id(block_id),
    do: "card-action-label-" <> Base.url_encode64(block_id, padding: false)

  defp card_title_dom_id(block_id),
    do: "card-title-" <> Base.url_encode64(block_id, padding: false)

  defp card_title_direct_state(%{"slots" => %{"title" => [%{} = title]}}) do
    with false <- is_struct(title),
         "heading" <- title["type"],
         true <- Map.has_key?(title, "text") and is_binary(title["text"]),
         true <- card_title_plain_content?(title),
         {:ok, level} <- card_title_direct_level(title) do
      {:ok, %{text: title["text"], level: level}}
    else
      _ -> :error
    end
  end

  defp card_title_direct_state(_block), do: :error

  defp card_title_content_readonly?(%{"slots" => %{"title" => [%{"type" => "heading"} = title]}}) do
    Map.has_key?(title, "content") and title["content"] not in [nil, []]
  end

  defp card_title_content_readonly?(_block), do: false

  defp card_title_plain_content?(title) do
    not Map.has_key?(title, "content") or title["content"] in [nil, []]
  end

  defp card_title_direct_level(title) do
    case Map.fetch(title, "level") do
      :error -> {:ok, 2}
      {:ok, nil} -> {:ok, 2}
      {:ok, level} when level in [1, 2, 3] -> {:ok, level}
      {:ok, "1"} -> {:ok, 1}
      {:ok, "2"} -> {:ok, 2}
      {:ok, "3"} -> {:ok, 3}
      _ -> :error
    end
  end

  attr(:block, :map, required: true)
  attr(:title, :map, required: true)

  defp card_title_editor(assigns) do
    assigns = assign(assigns, :dom_id, card_title_dom_id(assigns.block["id"]))

    ~H"""
    <form
      id={@dom_id <> "-form"}
      class="bp-paper-edit-form bp-paper-card-title-form"
      phx-submit="paper-edit-block"
      phx-change="paper-block-autosave"
      phx-debounce="500"
      data-test-id="paper-card-title-form"
    >
      <input type="hidden" name="block_id" value={@block["id"]} />
      <.dynamic_tag
        tag_name={"h#{@title.level}"}
        class="bp-paper-card-title-heading bp-paper-card-title-owner"
        data-paper-card-title-owner
        data-paper-card-title-empty={@title.text == "" && "true"}
      >
        <button
          type="button"
          class="bp-paper-card-title-paint"
          phx-click={JS.focus(to: "#" <> @dom_id)}
          aria-label={if @title.text == "", do: gettext("Edit card title"), else: gettext("Edit card title: %{title}", title: @title.text)}
          aria-controls={@dom_id}
          data-paper-card-title-paint
        ><%= @title.text %></button>
        <textarea
          id={@dom_id}
          name="card-title"
          rows="1"
          class="bp-paper-inline-text bp-paper-card-title-input"
          aria-label={gettext("Card title")}
          placeholder={gettext("Card title")}
          phx-hook="BarkparkPaperAutoSize"
        ><%= @title.text %></textarea>
      </.dynamic_tag>
    </form>
    """
  end

  attr(:block, :map, required: true)
  attr(:state, :map, required: true)

  defp card_action_label_editor(assigns) do
    assigns =
      assigns
      |> assign(:dom_id, card_action_label_dom_id(assigns.block["id"]))
      |> assign(
        :button_class,
        if(assigns.state.action_priority == "primary",
          do: "bp-button bp-button--primary",
          else: "bp-button"
        )
      )

    ~H"""
    <div class="bp-paper-card-action-label-owner" data-paper-card-action-label-owner>
      <button
        type="button"
        class={@button_class}
        data-paper-card-action-paint
        aria-label={gettext("Edit card action label: %{label}", label: @state.action_label)}
        aria-controls={@dom_id}
        phx-click={JS.focus(to: "#" <> @dom_id)}
      ><%= @state.action_label %></button>
      <form
        id={@dom_id <> "-form"}
        class={"bp-paper-edit-form bp-paper-card-action-label-form " <> @button_class}
        phx-submit="paper-edit-block"
        phx-change="paper-block-autosave"
        phx-debounce="500"
        data-test-id="paper-card-action-label-form"
      >
        <input type="hidden" name="block_id" value={@block["id"]} />
        <label class="sr-only" for={@dom_id}><%= gettext("Card action label") %></label>
        <textarea
          id={@dom_id}
          name="card-action-label"
          rows="1"
          class="bp-paper-inline-text bp-paper-card-action-label-input"
          aria-label={gettext("Card action label")}
          phx-hook="BarkparkPaperAutoSize"
        ><%= @state.action_label %></textarea>
      </form>
    </div>
    """
  end

  attr(:block, :map, required: true)
  attr(:grid, :boolean, default: false)

  defp section_title_editor(assigns) do
    title = Map.get(assigns.block, "title")

    assigns =
      assigns
      |> assign(:title, title || "")
      |> assign(:title_empty, title in [nil, ""])
      |> assign(:title_dom_id, section_title_dom_id(assigns.block["id"]))

    ~H"""
    <div
      class={[
        "bp-paper-section-title-editor",
        @grid && "bp-section__title",
        !@grid && "bp-paper-section-title-editor--stack"
      ]}
      style="font-weight:bold"
      data-paper-section-title-editor
      data-paper-section-title-empty={@title_empty && "true"}
    >
      <button
        :if={!@title_empty}
        type="button"
        class="bp-paper-section-title-paint"
        phx-click={JS.focus(to: "#" <> @title_dom_id)}
        aria-label={gettext("Edit section title: %{title}", title: @title)}
        aria-controls={@title_dom_id}
        data-paper-section-title-paint
      ><%= @title %></button>
      <form
        id={"section-form-" <> @block["id"]}
        name="section-config"
        class="bp-paper-edit-form bp-paper-section-title-form"
        phx-submit="paper-edit-block"
        phx-change="paper-block-autosave"
        phx-debounce="500"
        data-test-id="paper-section-config-editor"
      >
        <input type="hidden" name="block_id" value={@block["id"]} />
        <label class="sr-only" for={@title_dom_id}><%= gettext("Section title") %></label>
        <textarea
          id={@title_dom_id}
          name="title"
          rows="1"
          class="bp-paper-inline-text bp-paper-section-title-input"
          aria-label={gettext("Section title")}
          placeholder={gettext("Section title")}
          phx-hook="BarkparkPaperAutoSize"
          data-test-id="paper-field-title"
        ><%= @title %></textarea>
      </form>
    </div>
    """
  end

  defp section_title_dom_id(block_id) do
    "section-title-" <> Base.url_encode64(block_id, padding: false)
  end

  attr(:block, :map, required: true)
  attr(:paper_links, :map, default: %{})

  defp paper_links_preview(assigns) do
    presentation =
      assigns.block
      |> Map.put("_paper_links", assigns.paper_links)
      |> Compose.paper_links_presentation(:article)

    cards =
      Enum.map(presentation.cards, fn card ->
        # A preferred-copy card is always the editable card. A live-copy card
        # becomes one only when it paints copy of its own (eyebrow, meta,
        # reason); otherwise it stays the reader's link to the linked paper.
        admission =
          with true <- paper_link_card_has_own_copy?(card),
               {:ok, admitted} <-
                 Blocks.paper_link_reference_card_admission(assigns.block, card.index) do
            admitted
          else
            _ -> nil
          end

        card
        |> Map.put(:admission, admission)
        |> Map.put(
          :title_admission,
          paper_link_ref_field_admission(assigns.block, card.index, "title")
        )
        |> Map.put(
          :description_admission,
          paper_link_ref_field_admission(assigns.block, card.index, "description")
        )
        |> Map.put(
          :eyebrow_admission,
          paper_link_ref_field_admission(assigns.block, card.index, "eyebrow")
        )
        |> Map.put(
          :meta_admission,
          paper_link_ref_field_admission(assigns.block, card.index, "meta")
        )
        |> Map.put(
          :reason_admission,
          paper_link_ref_field_admission(assigns.block, card.index, "reason")
        )
      end)

    assigns =
      assigns
      |> assign(:presentation, presentation)
      |> assign(:cards, cards)

    ~H"""
    <div class="bp-paper-contextual-preview" data-test-id="paper-links-preview">
      <%= if @presentation.empty? do %>
        <.paper_links_header_editor block={@block} presentation={@presentation} empty />
      <% else %>
        <section
          data-paper-links
          data-layout={@presentation.layout}
          class={@presentation.section_class}
          aria-label={@presentation.title}
          style={@presentation.section_style}
        >
          <.paper_links_header_editor block={@block} presentation={@presentation} />
          <div class={@presentation.grid_class} style={@presentation.grid_style}>
            <.paper_link_card_editor :for={card <- @cards} block={@block} card={card} />
          </div>
        </section>
      <% end %>
    </div>
    """
  end

  attr(:block, :map, required: true)
  attr(:presentation, :map, required: true)
  attr(:empty, :boolean, default: false)

  defp paper_links_header_editor(assigns) do
    assigns =
      assigns
      |> assign(:title_dom_id, paper_links_dom_id("title", assigns.block["id"]))
      |> assign(:description_dom_id, paper_links_dom_id("description", assigns.block["id"]))

    ~H"""
    <header
      class="bp-paper-links-header-editor"
      style={@presentation.header_style}
      data-paper-links-header-empty={@empty && "true"}
    >
      <div
        class={["bp-paper-links-title-owner", @presentation.title_class]}
        style={paper_links_title_owner_style(@presentation.title_style)}
        data-paper-links-title-default={@presentation.title_default? && "true"}
      >
        <h2
          :if={!@empty}
          class="bp-paper-links-title-heading"
          style="margin:0;font:inherit;color:inherit;letter-spacing:inherit"
        >
          <button
            type="button"
            phx-click={JS.focus(to: "#" <> @title_dom_id)}
            aria-label={gettext("Edit related papers heading: %{title}", title: @presentation.title)}
            aria-controls={@title_dom_id}
            data-paper-links-title-paint
          ><%= @presentation.title %></button>
        </h2>
        <form
          id={"paper-links-title-form-" <> @block["id"]}
          class="bp-paper-edit-form bp-paper-links-title-form"
          phx-submit="paper-edit-block"
          phx-change="paper-block-autosave"
          phx-debounce="500"
          data-test-id="paper-links-title-editor"
        >
          <input type="hidden" name="block_id" value={@block["id"]} />
          <label class="sr-only" for={@title_dom_id}><%= gettext("Related papers heading") %></label>
          <textarea
            id={@title_dom_id}
            name="title"
            rows="1"
            class="bp-paper-inline-text bp-paper-links-title-input"
            aria-label={gettext("Related papers heading")}
            placeholder={@presentation.title}
            phx-hook="BarkparkPaperAutoSize"
            tabindex={@empty && "-1"}
          ><%= @presentation.title_source %></textarea>
        </form>
      </div>

      <div
        class={["bp-paper-links-description-owner", @presentation.description_class]}
        style={@presentation.description_style}
        data-paper-links-description-empty={is_nil(@presentation.description) && "true"}
      >
        <p
          :if={!@empty && @presentation.description}
          class="bp-paper-links-description-paragraph"
          style="margin:0;font:inherit;color:inherit"
        >
          <button
            type="button"
            phx-click={JS.focus(to: "#" <> @description_dom_id)}
            aria-label={gettext("Edit related papers description")}
            aria-controls={@description_dom_id}
            data-paper-links-description-paint
          ><%= @presentation.description %></button>
        </p>
        <form
          id={"paper-links-description-form-" <> @block["id"]}
          class="bp-paper-edit-form bp-paper-links-description-form"
          phx-submit="paper-edit-block"
          phx-change="paper-block-autosave"
          phx-debounce="500"
          data-test-id="paper-links-description-editor"
        >
          <input type="hidden" name="block_id" value={@block["id"]} />
          <label class="sr-only" for={@description_dom_id}><%= gettext("Related papers description") %></label>
          <textarea
            id={@description_dom_id}
            name="description"
            rows="1"
            class="bp-paper-inline-text bp-paper-links-description-input"
            aria-label={gettext("Related papers description")}
            placeholder={gettext("Add a description")}
            phx-hook="BarkparkPaperAutoSize"
            tabindex={@empty && "-1"}
          ><%= @presentation.description_source %></textarea>
        </form>
      </div>
    </header>
    """
  end

  # The reader paints this title as `<h2 style={title_style}>`, so the paper
  # surface's h2 rule supplies family, weight, tracking and balanced wrapping
  # (compose.ex paper_links_html/2). In Edit the paint button and the focused
  # textarea sit under `font: inherit`, so the owner carries that rule itself;
  # title_style comes last so a layout's own family and tracking still win, as
  # they do on the reader's h2.
  defp paper_links_title_owner_style(title_style) do
    "font-family:var(--paper-font-serif);font-weight:var(--bp-h2-weight);" <>
      "letter-spacing:var(--bp-h2-tracking);text-wrap:balance;" <> title_style
  end

  defp paper_links_dom_id(field, block_id) do
    "paper-links-#{field}-" <> Base.url_encode64(block_id, padding: false)
  end

  attr(:block, :map, required: true)
  attr(:card, :map, required: true)

  defp paper_link_card_editor(%{card: %{admission: nil}} = assigns) do
    ~H"""
    <%= raw(@card.html) %>
    """
  end

  defp paper_link_card_editor(assigns) do
    assigns =
      assigns
      |> assign(
        :title_dom_id,
        paper_link_ref_field_dom_id(
          "title",
          assigns.block["id"],
          assigns.card.index,
          assigns.card.title_admission
        )
      )
      |> assign(
        :description_dom_id,
        paper_link_ref_field_dom_id(
          "description",
          assigns.block["id"],
          assigns.card.index,
          assigns.card.description_admission
        )
      )
      |> assign(
        :eyebrow_dom_id,
        paper_link_ref_field_dom_id(
          "eyebrow",
          assigns.block["id"],
          assigns.card.index,
          Map.get(assigns.card, :eyebrow_admission)
        )
      )
      |> assign(
        :meta_dom_id,
        paper_link_ref_field_dom_id(
          "meta",
          assigns.block["id"],
          assigns.card.index,
          Map.get(assigns.card, :meta_admission)
        )
      )
      |> assign(
        :reason_dom_id,
        paper_link_ref_field_dom_id(
          "reason",
          assigns.block["id"],
          assigns.card.index,
          Map.get(assigns.card, :reason_admission)
        )
      )

    ~H"""
    <div
      class={["bp-paper-link-ref-card", @card.card_class]}
      data-paper-link-card
      data-paper-link-card-editable
      data-paper-link-ref-index={@card.index}
      data-chapter={@card.kind == :chapters && ""}
      data-timeline-stop={@card.kind == :timeline && ""}
      style={@card.card_style}
    >
      <a
        class="bp-paper-link-ref-open"
        data-paper-link-open
        href={@card.href}
        aria-label={gettext("Open paper: %{title}", title: @card.title)}
      ><span class="bp-paper-link-open-label"><%= gettext("Open paper") %></span></a>
      <.paper_link_ref_eyebrow
        :if={Map.get(@card, :eyebrow_text)}
        block={@block}
        card={@card}
        dom_id={@eyebrow_dom_id}
      />
      <%= if !Map.get(@card, :eyebrow_text), do: raw(@card.before_title_html) %>
      <.paper_link_ref_title block={@block} card={@card} dom_id={@title_dom_id} />
      <.paper_link_ref_description block={@block} card={@card} dom_id={@description_dom_id} />
      <%= if @card.kind == :default do %>
        <.paper_link_ref_reason
          :if={@card.reason_text}
          block={@block}
          card={@card}
          dom_id={@reason_dom_id}
        />
        <%= raw(@card.metadata_html) %>
      <% else %>
        <%= raw(@card.after_copy_html) %>
      <% end %>
      <div
        :if={@card.kind == :chapters && @card.meta_text && @card.meta_admission}
        class={["bp-paper-link-ref-footer", @card.footer_class]}
        style={@card.footer_style}
      >
        <%= @card.footer_label %> · <.paper_link_ref_meta
          block={@block}
          card={@card}
          dom_id={@meta_dom_id}
        /> &nbsp;→
      </div>
      <span
        :if={@card.footer_text && !(@card.kind == :chapters && @card.meta_text && @card.meta_admission)}
        class={@card.footer_class}
        style={@card.footer_style}
      >
        <%= @card.footer_text %> &nbsp;→
      </span>
    </div>
    """
  end

  attr(:block, :map, required: true)
  attr(:card, :map, required: true)
  attr(:dom_id, :string, default: nil)

  # A chapters card's authored meta inside the generated footer ("Live edition ·
  # 74 changes →"): only the meta takes the caret; the edition label and the arrow
  # stay generated text.
  defp paper_link_ref_meta(assigns) do
    ~H"""
    <span class="bp-paper-link-ref-meta-owner"><span class="bp-paper-link-ref-meta-paint-wrapper"><button
          type="button"
          phx-click={JS.focus(to: "#" <> @dom_id)}
          aria-label={gettext("Edit related paper meta: %{meta}", meta: @card.meta_text)}
          aria-controls={@dom_id}
          data-paper-link-ref-meta-paint
        ><%= @card.meta_text %></button></span><.paper_link_ref_form
        block={@block}
        card={@card}
        dom_id={@dom_id}
        field="meta"
        source={@card.meta_source}
        authored
        placeholder={@card.meta_text}
      /></span>
    """
  end

  attr(:block, :map, required: true)
  attr(:card, :map, required: true)
  attr(:dom_id, :string, default: nil)

  # A default-layout card's "Why it matters" reason: the generated label stays
  # text; the ref's own reason edits in place. A reason from the block-level
  # `reasons` map (not this ref's own) stays plain text.
  defp paper_link_ref_reason(assigns) do
    ~H"""
    <div class={["bp-paper-link-ref-reason-owner", @card.reason_class]} style={@card.reason_style}>
      <strong><%= gettext("Why it matters:") %></strong>
      <span class="bp-paper-link-ref-reason-paint-wrapper"><button
          :if={@card.reason_authored? && @card.reason_admission}
          type="button"
          phx-click={JS.focus(to: "#" <> @dom_id)}
          aria-label={gettext("Edit related paper reason")}
          aria-controls={@dom_id}
          data-paper-link-ref-reason-paint
        ><%= @card.reason_text %></button><span :if={!@card.reason_authored? || !@card.reason_admission}><%= @card.reason_text %></span></span>
      <.paper_link_ref_form
        :if={@card.reason_authored? && @card.reason_admission}
        block={@block}
        card={@card}
        dom_id={@dom_id}
        field="reason"
        source={@card.reason_source}
        authored
        placeholder={@card.reason_text}
      />
    </div>
    """
  end

  attr(:block, :map, required: true)
  attr(:card, :map, required: true)
  attr(:dom_id, :string, required: true)

  defp paper_link_ref_title(assigns) do
    ~H"""
    <div
      class={["bp-paper-link-ref-title-owner", @card.title_class]}
      data-paper-link-ref-title-empty={!@card.title_authored? && "true"}
      style={paper_link_ref_title_owner_style(@card)}
    >
      <strong class="bp-paper-link-ref-title-heading" style="font:inherit;color:inherit">
        <button
          :if={@card.title_authored? && @card.title_admission}
          type="button"
          phx-click={JS.focus(to: "#" <> @dom_id)}
          aria-label={gettext("Edit related paper title: %{title}", title: @card.title)}
          aria-controls={@dom_id}
          data-paper-link-ref-title-paint
        ><%= @card.title %></button>
        <span :if={!@card.title_authored? || !@card.title_admission}><%= @card.title %></span>
      </strong>
      <.paper_link_ref_form
        :if={@card.title_admission}
        block={@block}
        card={@card}
        dom_id={@dom_id}
        field="title"
        source={@card.title_source}
        authored={@card.title_authored?}
        placeholder={@card.title}
      />
    </div>
    """
  end

  attr(:block, :map, required: true)
  attr(:card, :map, required: true)
  attr(:dom_id, :string, default: nil)

  # The eyebrow over a chapters/timeline card: the reader's own <span> box (same
  # style string), its authored text a paint button over the canonical form, like
  # the title and description. A timeline's generated "Edition" default stays
  # plain text; the form still lets an author type the first eyebrow there.
  defp paper_link_ref_eyebrow(assigns) do
    ~H"""
    <div
      class={["bp-paper-link-ref-eyebrow-owner", @card.eyebrow_class]}
      data-paper-link-ref-eyebrow-default={is_nil(@card.eyebrow) && "true"}
      style={@card.eyebrow_style}
    >
      <span class="bp-paper-link-ref-eyebrow-paint-wrapper">
        <button
          :if={@card.eyebrow && @card.eyebrow_admission}
          type="button"
          phx-click={JS.focus(to: "#" <> @dom_id)}
          aria-label={gettext("Edit related paper eyebrow: %{eyebrow}", eyebrow: @card.eyebrow_text)}
          aria-controls={@dom_id}
          data-paper-link-ref-eyebrow-paint
        ><%= @card.eyebrow_text %></button>
        <span :if={!@card.eyebrow || !@card.eyebrow_admission}><%= @card.eyebrow_text %></span>
      </span>
      <.paper_link_ref_form
        :if={@card.eyebrow_admission}
        block={@block}
        card={@card}
        dom_id={@dom_id}
        field="eyebrow"
        source={@card.eyebrow_source}
        authored={not is_nil(@card.eyebrow)}
        placeholder={@card.eyebrow_text}
      />
    </div>
    """
  end

  attr(:block, :map, required: true)
  attr(:card, :map, required: true)
  attr(:dom_id, :string, required: true)

  defp paper_link_ref_description(assigns) do
    ~H"""
    <div
      class={["bp-paper-link-ref-description-owner", @card.description_class]}
      data-paper-link-ref-description-empty={is_nil(@card.description) && "true"}
      style={@card.description_style}
    >
      <span :if={@card.description} class="bp-paper-link-ref-description-paint-wrapper">
        <button
          :if={@card.description_authored? && @card.description_admission}
          type="button"
          phx-click={JS.focus(to: "#" <> @dom_id)}
          aria-label={gettext("Edit related paper description")}
          aria-controls={@dom_id}
          data-paper-link-ref-description-paint
        ><%= @card.description %></button>
        <span :if={!@card.description_authored? || !@card.description_admission}><%= @card.description %></span>
      </span>
      <.paper_link_ref_form
        :if={@card.description_admission}
        block={@block}
        card={@card}
        dom_id={@dom_id}
        field="description"
        source={@card.description_source}
        authored={@card.description_authored?}
        placeholder={@card.description || gettext("Add a description")}
      />
    </div>
    """
  end

  attr(:block, :map, required: true)
  attr(:card, :map, required: true)
  attr(:dom_id, :string, required: true)
  attr(:field, :string, required: true)
  attr(:source, :string, required: true)
  attr(:authored, :boolean, required: true)
  attr(:placeholder, :string, required: true)

  defp paper_link_ref_form(assigns) do
    ~H"""
    <form
      id={@dom_id <> "-form"}
      class={"bp-paper-edit-form bp-paper-link-ref-#{@field}-form"}
      phx-submit="paper-edit-block"
      phx-change="paper-block-autosave"
      phx-debounce="500"
      data-test-id={"paper-link-ref-#{@field}-editor"}
    >
      <input type="hidden" name="block_id" value={@block["id"]} />
      <input type="hidden" name="paper-link-ref-index" value={@card.index} />
      <input type="hidden" name="paper-link-ref-slug" value={@card.admission.slug} />
      <input type="hidden" name="paper-link-ref-field" value={@field} />
      <input type="hidden" name="paper-link-ref-guard" value={@card.admission.guard} />
      <label class="sr-only" for={@dom_id}><%= gettext("Related paper %{field}", field: @field) %></label>
      <textarea
        id={@dom_id}
        name="paper-link-ref-value"
        rows="1"
        class={"bp-paper-inline-text bp-paper-link-ref-#{@field}-input"}
        aria-label={gettext("Related paper %{field}", field: @field)}
        placeholder={@placeholder}
        phx-hook="BarkparkPaperAutoSize"
        tabindex={!@authored && "-1"}
      ><%= @source %></textarea>
    </form>
    """
  end

  defp paper_link_ref_dom_id(field, block_id, index, guard) do
    identity_digest =
      :crypto.hash(:sha256, guard)
      |> Base.url_encode64(padding: false)

    "paper-link-ref-#{field}-" <>
      Base.url_encode64(block_id, padding: false) <>
      "-" <> Integer.to_string(index) <> "-" <> identity_digest
  end

  defp paper_link_ref_field_admission(block, index, field) do
    case Blocks.paper_link_reference_copy_admission(block, index, field) do
      {:ok, admission} -> admission
      {:error, _reason} -> nil
    end
  end

  defp paper_link_ref_field_dom_id(field, block_id, index, %{guard: guard}),
    do: paper_link_ref_dom_id(field, block_id, index, guard)

  defp paper_link_ref_field_dom_id(_field, _block_id, _index, nil), do: nil

  defp paper_link_card_has_own_copy?(card) do
    Map.get(card, :prefer_authored_copy?) == true or not is_nil(card.eyebrow) or
      (card.kind == :chapters and not is_nil(card.meta)) or
      (card.kind == :default and Map.get(card, :reason_authored?) == true and
         not is_nil(Map.get(card, :reason_text)))
  end

  defp contextual_panel_focus(dom_id) do
    JS.remove_attribute("open", to: {:closest, ".bp-paper-contextual-controls"})
    |> JS.focus(to: "#" <> dom_id)
  end

  defp paper_link_ref_title_owner_style(%{kind: :default, title_style: style}),
    do: style <> ";font-weight:bold"

  defp paper_link_ref_title_owner_style(card), do: card.title_style

  defp paper_links_field_absent?(block, field) do
    case Map.get(block, field) do
      value when is_binary(value) -> String.trim(value) == ""
      value when is_integer(value) -> false
      _value -> true
    end
  end

  defp paper_link_ref_field_representable?(ref, field)
       when is_map(ref) and not is_struct(ref) do
    case Map.fetch(ref, field) do
      :error -> true
      {:ok, value} -> is_nil(value) or is_binary(value) or is_integer(value)
    end
  end

  defp paper_link_ref_field_representable?(ref, _field) when is_binary(ref), do: true
  defp paper_link_ref_field_representable?(_ref, _field), do: false

  # Per-block-type edit fields. Rich bodies use the canonical WC so its
  # PortableDoc conversion preserves marks and links while text changes.
  # Ordinary forms remain for scalar chrome such as callout tone/title/fold.
  attr(:block, :map, required: true)
  attr(:dataset, :string, default: "production")
  attr(:api_token_raw, :string, default: "")
  attr(:scope_prefix, :string, default: "")
  attr(:picker_browse, :boolean, default: true)
  attr(:doc_type, :string, default: "paper")
  attr(:paper_rev, :integer, default: 0)
  attr(:document_rev, :string, default: nil)
  attr(:root_slug, :string, default: "")
  attr(:doc_key, :string, default: nil)
  attr(:canvas_enabled, :boolean, default: false)
  attr(:paper_links, :map, default: %{})
  attr(:tree_identity_safe, :boolean, default: nil)
  attr(:table_editor_target_ids, :any, default: nil)
  attr(:canvas_retained, :any, default: nil)
  # Linked master instances (task-59f078a2fd248698): the open paper's
  # `%{key => html}` render map. Threaded through every nested
  # `paper_block_fields` call, so a `master-ref` inside a section or a column
  # previews its master too (task-59be65118320fa0e item 2); nil shows the
  # neutral "Linked master" placeholder.
  attr(:master_render, :any, default: nil)

  def paper_block_fields(assigns) do
    tree_identity_safe =
      case assigns.tree_identity_safe do
        value when is_boolean(value) -> value
        _ -> match?({:ok, _projected}, Content.project_block_ids_safely([assigns.block]))
      end

    assigns =
      assigns
      |> assign(:tree_identity_safe, tree_identity_safe)
      |> assign(:table_editor_target_ids, assigns.table_editor_target_ids || MapSet.new())
      |> assign(id: Map.get(assigns.block, "id"), type: Map.get(assigns.block, "type"))
      |> assign(
        :expandable_segments,
        if(Map.get(assigns.block, "type") == "expandable" and assigns.canvas_enabled,
          do:
            assigns.block
            |> Blocks.container_children()
            |> PaperCanvas.partition_runs()
            |> PaperCanvas.with_run_ordinals(),
          else: []
        )
      )

    ~H"""
    <%= case @type do %>
      <% "table" -> %>
        <%!-- Keep the ignored boundary stable even when a later authoritative
              echo becomes unsupported: the WC must retain a pending draft. --%>
        <div
          phx-update="ignore"
          id={"paper-ed-" <> @id}
          phx-hook="BarkparkPaperEditor"
          class="bp-paper-edit-wc"
          data-test-id="paper-table-contextual-editor"
        >
          <%= case table_editor_projection(@block, @table_editor_target_ids) do %>
            <% {:ok, projection} -> %>
              <bp-paper-editor data-editor-mode="table" data-block={Jason.encode!(projection)}></bp-paper-editor>
            <% :readonly -> %>
              <div data-test-id="paper-table-readonly">
                <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article, paper_links: @paper_links}))) %>
                <p class="bp-paper-edit-readonly">
                  <%= gettext("This Table's authored structure is not yet supported for lossless editing; original content is preserved.") %>
                </p>
              </div>
          <% end %>
        </div>
      <% t when t in ["diff", "filetree", "footnote", "code-tabs"] -> %>
        <.technical_block_editor block={@block} id={@id} />
      <%!-- Rich-text blocks are edited by the
            <bp-paper-editor> Web Component. The phx-update="ignore" wrapper
            keeps LiveView from re-diffing the WC's internal DOM (preserving
            the caret across server updates); its id is stable per block id so
            it survives re-renders. The WC reads its initial block from
            data-block and emits debounced `bp-op` events that the
            BarkparkPaperEditor hook forwards to the server's paper-op handler.
            Callout keeps a separate form for its scalar chrome, while its body
            joins ingress/pullquote on this same rich seam. --%>
      <% t when t in ["paragraph", "heading", "list"] -> %>
        <.rich_body_editor block={@block} />
      <% "callout" -> %>
        <form
          class="bp-paper-edit-form"
          phx-submit="paper-edit-block"
          phx-change="paper-block-autosave"
          phx-debounce="500"
        >
          <input type="hidden" name="block_id" value={@id} />
          <select name="tone" class="bp-paper-edit-tone">
            <option :for={t <- ~w(info success warning danger neutral)} value={t} selected={Map.get(@block, "tone") == t}>
              <%= tone_word(t) %>
            </option>
          </select>
          <label class="bp-paper-edit-check">
            <input type="checkbox" name="collapsible" checked={Map.get(@block, "collapsible") == true} /> <%= gettext("Foldable") %>
          </label>
          <label class="bp-paper-edit-check">
            <input type="checkbox" name="collapsed" checked={Map.get(@block, "collapsed") == true} /> <%= gettext("Start collapsed") %>
          </label>
          <input
            type="text"
            name="title"
            class="bp-paper-edit-text"
            placeholder={gettext("Title (optional)")}
            value={Map.get(@block, "title", "")}
          />
        </form>
        <.rich_body_editor block={@block} />
      <%!-- code (task-33af97d6c80cbe72): the body textarea PLUS the LINE-EMPHASIS
            range inspector, and a live preview above them.

            THE PREVIEW is the View<->Edit parity mechanism. A `<textarea>` has no
            per-line DOM, so the edit control itself can never paint the spans; the
            preview instead runs the block through `Render.render_block/2` — the
            SAME producer the /papers reader uses — and the Studio shell is a
            `.bp-paper-surface` sink (components.ex `bp-paper-shell bp-paper-surface`),
            so the `.bp-code-em--<tone>` rules in the ONE canonical stylesheet paint
            it with the reader's own bytes. Parity is by CONSTRUCTION (one producer,
            one stylesheet), not by a mirrored `.bp-paper-editor-body` rule — minting
            a twin rule would CREATE the cross-file drift surface view_edit_parity_test
            exists to catch.

            THE RANGE ROWS, not per-line gutter toggles: the stored model is a RANGE
            list ({from,to,tone}, 1-based inclusive), so a per-line toggle would have
            to split and re-merge the author's ranges on every click. The repeated-row
            fieldset is the idiom toc / criteria-progress / gauge-list already use, and
            it rides `put_editor_collection/7` unchanged. --%>
      <% "code" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-code-contextual-editor">
          <div class="bp-paper-contextual-preview" data-test-id="paper-code-preview">
            <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article}))) %>
          </div>
          <form
            id={"code-form-" <> @id}
            class="bp-paper-edit-form"
            phx-submit="paper-edit-block"
            phx-change="paper-block-autosave"
            phx-debounce="500"
          >
            <input type="hidden" name="block_id" value={@id} />
            <input
              type="text"
              name="lang"
              class="bp-paper-edit-text"
              placeholder="lang"
              value={Map.get(@block, "lang", "")}
            />
            <textarea
              name="value"
              class="bp-paper-edit-textarea bp-paper-edit-code"
              rows="5"
              data-test-id="paper-field-value"
            ><%= Map.get(@block, "value", "") %></textarea>
            <%!-- The emphasis rows live in THIS form, not a second one: the block
                  patch is a shallow merge, so a separate form would have to re-send
                  `value` or clobber it with "". --%>
            <details
              id={"code-emphasis-controls-" <> @id}
              class="bp-paper-contextual-controls"
              phx-mounted={JS.ignore_attributes("open")}
            >
              <summary class="bp-paper-contextual-toggle"><%= gettext("Emphasised lines") %></summary>
              <div class="bp-paper-contextual-panel" data-test-id="paper-code-emphasis-editor">
                <input
                  type="hidden"
                  name="emphasis-count"
                  value={length(Blocks.code_emphasis_ranges(@block))}
                />
                <fieldset
                  :for={{range, index} <- Enum.with_index(Blocks.code_emphasis_ranges(@block))}
                  class="bp-paper-edit-form"
                  data-test-id="paper-code-emphasis-row"
                  data-emphasis-index={index}
                >
                  <legend><%= gettext("Range %{n}", n: index + 1) %></legend>
                  <%= if is_map(range) do %>
                    <label class="bp-paper-edit-fieldlabel" for={"emphasis-#{index}-from-#{@id}"}><%= gettext("First line") %></label>
                    <input id={"emphasis-#{index}-from-#{@id}"} type="text" inputmode="numeric"
                           name={"emphasis-#{index}-from"} class="bp-paper-edit-text"
                           value={Blocks.form_value(Map.get(range, "from"))} />
                    <label class="bp-paper-edit-fieldlabel" for={"emphasis-#{index}-to-#{@id}"}><%= gettext("Last line") %></label>
                    <input id={"emphasis-#{index}-to-#{@id}"} type="text" inputmode="numeric"
                           name={"emphasis-#{index}-to"} class="bp-paper-edit-text"
                           value={Blocks.form_value(Map.get(range, "to"))} />
                    <label class="bp-paper-edit-fieldlabel" for={"emphasis-#{index}-tone-#{@id}"}><%= gettext("Tone") %></label>
                    <select id={"emphasis-#{index}-tone-#{@id}"} name={"emphasis-#{index}-tone"}
                            class="bp-paper-edit-tone">
                      <option :for={tone <- Blocks.code_emphasis_tones()} value={tone}
                              selected={Map.get(range, "tone") == tone}><%= tone %></option>
                    </select>
                  <% else %>
                    <p class="bp-paper-edit-readonly" data-test-id="paper-code-emphasis-legacy-row">
                      <%= gettext("Legacy range retained until explicitly removed.") %>
                    </p>
                  <% end %>
                  <div class="bp-paper-edit-actions">
                    <button type="submit" name="emphasis-action" value={"up:#{index}"}
                            class="btn btn-ghost btn-sm" disabled={index == 0}><%= gettext("Move up") %></button>
                    <button type="submit" name="emphasis-action" value={"down:#{index}"}
                            class="btn btn-ghost btn-sm"
                            disabled={index == length(Blocks.code_emphasis_ranges(@block)) - 1}><%= gettext("Move down") %></button>
                    <button type="submit" name="emphasis-action" value={"remove:#{index}"}
                            class="btn btn-destructive btn-sm"
                            data-test-id="paper-code-emphasis-remove"><%= gettext("Remove range") %></button>
                  </div>
                </fieldset>

                <button type="submit" name="emphasis-action" value="add" class="btn btn-ghost btn-sm"
                        data-test-id="paper-code-emphasis-add"><%= gettext("Add range") %></button>
              </div>
            </details>
          </form>
        </div>
      <%!-- diagram (barkpark-woxx): a Mermaid `source` textarea (mirrors the code
            block's value textarea, monospace) + an optional caption input. Both
            are flat strings on the block — build_block_patch reads them verbatim. --%>
      <% "diagram" -> %>
        <form
          class="bp-paper-edit-form"
          phx-submit="paper-edit-block"
          phx-change="paper-block-autosave"
          phx-debounce="500"
        >
          <input type="hidden" name="block_id" value={@id} />
          <textarea
            name="source"
            class="bp-paper-edit-textarea bp-paper-edit-code"
            rows="5"
            placeholder="graph TD&#10;  A --> B"
            data-test-id="paper-field-source"
          ><%= Map.get(@block, "source", "") %></textarea>
          <input
            type="text"
            name="caption"
            class="bp-paper-edit-text"
            placeholder={gettext("Caption (optional)")}
            value={Map.get(@block, "caption", "")}
            data-test-id="paper-field-caption"
          />
        </form>
      <% "action" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-action-contextual-editor">
          <%= case Blocks.action_form_state(@block) do %>
            <% {:ok, state} -> %>
              <div class="bp-paper-contextual-preview" data-test-id="paper-action-preview">
                <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article, paper_links: @paper_links}))) %>
              </div>
              <details
                id={"action-controls-" <> @id}
                class={[
                  "bp-paper-contextual-controls bp-paper-contextual-controls--action",
                  action_preview_empty?(state) && "bp-paper-contextual-controls--action-empty"
                ]}
                phx-mounted={JS.ignore_attributes("open")}
              >
                <summary class="bp-paper-contextual-toggle"><%= gettext("Configure action") %></summary>
                <div class="bp-paper-contextual-panel">
                  <form
                    id={"action-form-" <> @id}
                    class="bp-paper-edit-form"
                    phx-submit="paper-edit-block"
                    phx-change="paper-block-autosave"
                    phx-debounce="500"
                    data-test-id="paper-action-editor"
                  >
                    <input type="hidden" name="block_id" value={@id} />
                    <label class="bp-paper-edit-fieldlabel" for={"action-label-" <> @id}><%= gettext("Button label") %></label>
                    <input id={"action-label-" <> @id} type="text" name="action-label" class="bp-paper-edit-text" value={state.label} />
                    <label class="bp-paper-edit-fieldlabel" for={"action-href-" <> @id}><%= gettext("Destination") %></label>
                    <input id={"action-href-" <> @id} type="text" name="action-href" class="bp-paper-edit-text" value={state.href} />
                    <label class="bp-paper-edit-fieldlabel" for={"action-priority-" <> @id}><%= gettext("Priority") %></label>
                    <select id={"action-priority-" <> @id} name="action-priority" class="bp-paper-edit-select">
                      <option
                        :for={{value, label} <- card_priority_options(state.priority)}
                        value={value}
                        selected={value == state.priority}
                      ><%= label %></option>
                    </select>
                  </form>
                </div>
              </details>
            <% {:error, :malformed_action} -> %>
              <div class="bp-paper-contextual-preview" data-test-id="paper-action-preview">
                <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article, paper_links: @paper_links}))) %>
              </div>
              <p class="bp-paper-edit-readonly">
                <%= gettext("This Action's authored fields are malformed and cannot be edited here; original content is preserved.") %>
              </p>
          <% end %>
        </div>
      <% "notes" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-notes-contextual-editor">
          <div class="bp-paper-contextual-preview" data-test-id="paper-notes-preview">
            <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article, paper_links: @paper_links}))) %>
          </div>
          <%= case Blocks.notes_form_state(@block) do %>
            <% {:ok, state} -> %>
              <details id={"notes-controls-" <> @id} class="bp-paper-contextual-controls"
                phx-mounted={JS.ignore_attributes("open")}>
                <summary class="bp-paper-contextual-toggle"><%= gettext("Edit notes") %></summary>
                <div class="bp-paper-contextual-panel">
                  <form id={"notes-form-" <> @id} class="bp-paper-edit-form"
                    phx-submit="paper-edit-block" phx-change="paper-block-autosave"
                    phx-debounce="500" data-test-id="paper-notes-editor">
                    <input type="hidden" name="block_id" value={@id} />
                    <input type="hidden" name="notes-count" value={length(state.items)} />
                    <%= for {item, index} <- Enum.with_index(state.items) do %>
                      <%= for {field, label, value} <- [{"label", "Label", item.label}, {"lead", "Lead (optional)", item.lead}, {"body", "Body", item.body}] do %>
                        <label class="bp-paper-edit-fieldlabel" for={"notes-#{index}-#{field}-#{@id}"}><%= "Note #{index + 1} #{label}" %></label>
                        <textarea id={"notes-#{index}-#{field}-#{@id}"} name={"notes-#{index}-" <> field}
                          rows={if field == "body", do: 3, else: 1}
                          class="bp-paper-edit-text" phx-hook="BarkparkPaperAutoSize"><%= value %></textarea>
                      <% end %>
                    <% end %>
                  </form>
                </div>
              </details>
            <% {:error, _} -> %>
              <details id={"notes-controls-" <> @id} class="bp-paper-contextual-controls"
                phx-mounted={JS.ignore_attributes("open")}>
                <summary class="bp-paper-contextual-toggle"><%= gettext("Read-only notes") %></summary>
                <div class="bp-paper-contextual-panel">
                  <p class="bp-paper-edit-readonly"><%= gettext("These notes have content that cannot be edited safely here. Their original content is preserved.") %></p>
                </div>
              </details>
          <% end %>
        </div>
      <% "note" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-note-contextual-editor">
          <div class="bp-paper-contextual-preview" data-test-id="paper-note-preview">
            <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article, paper_links: @paper_links}))) %>
          </div>
          <%= case Blocks.note_form_state(@block) do %>
            <% {:ok, state} -> %>
              <details id={"note-controls-" <> @id} class="bp-paper-contextual-controls"
                phx-mounted={JS.ignore_attributes("open")}>
                <summary class="bp-paper-contextual-toggle"><%= gettext("Edit note") %></summary>
                <div class="bp-paper-contextual-panel">
                  <form id={"note-form-" <> @id} class="bp-paper-edit-form"
                    phx-submit="paper-edit-block" phx-change="paper-block-autosave"
                    phx-debounce="500" data-test-id="paper-note-editor">
                    <input type="hidden" name="block_id" value={@id} />
                    <%= for {field, label, value} <- [{"label", "Label", state.label}, {"lead", "Lead (optional)", state.lead}, {"body", "Body", state.body}] do %>
                      <label class="bp-paper-edit-fieldlabel" for={"note-#{field}-#{@id}"}><%= label %></label>
                      <textarea id={"note-#{field}-#{@id}"} name={"note-" <> field}
                        rows={if field == "body", do: 3, else: 1}
                        class="bp-paper-edit-text" phx-hook="BarkparkPaperAutoSize"><%= value %></textarea>
                    <% end %>
                  </form>
                </div>
              </details>
            <% {:error, _} -> %>
              <details id={"note-controls-" <> @id} class="bp-paper-contextual-controls"
                phx-mounted={JS.ignore_attributes("open")}>
                <summary class="bp-paper-contextual-toggle"><%= gettext("Read-only note") %></summary>
                <div class="bp-paper-contextual-panel">
                  <p class="bp-paper-edit-readonly"><%= gettext("This note has content that cannot be edited safely here. Its original content is preserved.") %></p>
                </div>
              </details>
          <% end %>
        </div>
      <% "stage" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-stage-contextual-editor">
          <%= case Blocks.stage_form_state(@block) do %>
            <% {:ok, state} -> %>
              <% parts = RenderComponents.stage_article_parts(@block) %>
              <form id={"stage-form-" <> @id} class="bp-paper-edit-form bp-paper-stage-form"
                phx-submit="paper-edit-block" phx-change="paper-block-autosave"
                phx-debounce="500" data-test-id="paper-stage-editor">
                <input type="hidden" name="block_id" value={@id} />
                <div class="bp-paper-contextual-preview" data-test-id="paper-stage-preview">
                  <div class={"bp-pnode" <> parts.source_class}>
                    <div :if={parts.kind != ""} class="bp-pnode__k"><%= parts.kind %></div>
                    <div class="bp-pnode__t">
                      <textarea id={"stage-title-" <> @id} name="stage-title" rows="1"
                        class="bp-paper-inline-text" aria-label={gettext("Stage title")} placeholder={gettext("Stage title")}
                        phx-hook="BarkparkPaperAutoSize"><%= state.title %></textarea>
                    </div>
                    <div class="bp-pnode__d">
                      <textarea id={"stage-detail-" <> @id} name="stage-detail" rows="1"
                        class="bp-paper-inline-text" aria-label={gettext("Stage detail")} placeholder={gettext("Add detail")}
                        phx-hook="BarkparkPaperAutoSize"><%= state.detail %></textarea>
                    </div>
                    <div :if={parts.files != ""} class="bp-pnode__f"><%= parts.files %></div>
                    <%= raw(parts.source_html) %>
                  </div>
                </div>
              <details id={"stage-controls-" <> @id}
                class="bp-paper-contextual-controls bp-paper-contextual-controls--stage"
                phx-mounted={JS.ignore_attributes("open")}>
                <summary class="bp-paper-contextual-toggle"><%= gettext("Configure stage") %></summary>
                <div class="bp-paper-contextual-panel">
                    <%= for {field, label, value} <- [{"kind", "Kind", state.kind}, {"files", "Files", state.files}] do %>
                      <label class="bp-paper-edit-fieldlabel" for={"stage-#{field}-#{@id}"}><%= label %></label>
                      <input id={"stage-#{field}-#{@id}"} type="text" name={"stage-" <> field}
                        class="bp-paper-edit-text" value={value} />
                    <% end %>
                    <label class="bp-paper-edit-fieldlabel" for={"stage-source-mode-" <> @id}><%= gettext("Source") %></label>
                    <select id={"stage-source-mode-" <> @id} name="stage-source-mode" class="bp-paper-edit-select">
                      <option :for={{mode, label} <- [{"none", gettext("None")}, {"origin", gettext("Origin stage")}, {"provenance", gettext("Source reference")}]}
                        value={mode} selected={mode == state.source_mode}><%= label %></option>
                    </select>
                    <label class="bp-paper-edit-fieldlabel" for={"stage-source-text-" <> @id}><%= gettext("Source reference") %></label>
                    <input id={"stage-source-text-" <> @id} type="text" name="stage-source-text"
                      class="bp-paper-edit-text" value={state.source_text} />
                </div>
              </details>
              </form>
            <% {:error, _} -> %>
              <div class="bp-paper-contextual-preview" data-test-id="paper-stage-preview">
                <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article, paper_links: @paper_links}))) %>
              </div>
              <p class="bp-paper-edit-readonly"><%= gettext("This Stage's authored fields need an unambiguous shape before editing; original content is preserved.") %></p>
          <% end %>
        </div>
      <% "terminal" -> %>
        <% terminal_state = terminal_editor_state(@block, @tree_identity_safe) %>
        <div
          id={"paper-terminal-boundary-" <> @id}
          class="bp-paper-contextual-editor"
          data-test-id="paper-terminal-contextual-editor"
          data-paper-terminal-boundary
          data-paper-terminal-id={@id}
          data-paper-terminal-document-key={@doc_key || "#{@dataset}:#{@doc_type}:#{@root_slug}"}
          data-paper-terminal-rev={@doc_type == "paper" && @paper_rev || @document_rev}
          data-paper-rev={@doc_type == "paper" && @paper_rev}
          data-document-rev={@doc_type != "paper" && @document_rev}
          data-paper-terminal-supported={match?({:ok, _state}, terminal_state) && "true" || "false"}
          phx-hook="BarkparkTerminalBoundary"
        >
          <%= case terminal_state do %>
            <% {:ok, state} -> %>
              <% parts = Compose.terminal_article_parts(@block) %>
              <div class="bp-term" data-paper-terminal-editor-frame>
                <%!-- The reader's bar and footer, with the authored title and
                     footer as in-place fields of the terminal form (wave 2 of
                     task-bbfdcf4c80b8300d). --%>
                <div class="bp-term__bar"><%= raw(parts.dots_html) %><span class="bp-term__title"><textarea
                      id={"terminal-title-" <> @id}
                      form={"terminal-form-" <> @id}
                      name="title"
                      rows="1"
                      class="bp-paper-inline-text bp-paper-inline-copy bp-paper-inline-copy--inline"
                      aria-label={gettext("Terminal title")}
                      placeholder={gettext("Terminal title")}
                      phx-debounce="500"
                      phx-hook="BarkparkPaperAutoSize"
                    ><%= state.title %></textarea></span><%= raw(parts.live_html) %></div>
                <div class="bp-term__body" data-test-id="paper-terminal-body">
                  <%= for segment <- terminal_segments(state.children, @canvas_enabled) do %>
                    <%= case segment do %>
                      <% {:run, run_blocks, ordinal} -> %>
                        <.canvas_run
                          slug={PaperCanvas.terminal_run_slug(@root_slug, @id)}
                          run_blocks={run_blocks}
                          run_ordinal={ordinal}
                          dataset={@dataset}
                          api_token_raw={@api_token_raw}
                          scope_prefix={@scope_prefix}
                          picker_browse={@picker_browse}
                          doc_key={@doc_key || "#{@dataset}:#{@doc_type}:#{@root_slug}"}
                          paper_rev={@doc_type == "paper" && @paper_rev}
                          document_rev={@doc_type != "paper" && @document_rev}
                          container_id={@id}
                          container_kind="terminal"
                        />
                      <% {:block, child} -> %>
                        <.paper_block_fields
                          block={child}
                          dataset={@dataset}
                          api_token_raw={@api_token_raw}
                          scope_prefix={@scope_prefix}
                          picker_browse={@picker_browse}
                          doc_type={@doc_type}
                          paper_rev={@paper_rev}
                          document_rev={@document_rev}
                          root_slug={@root_slug}
                          doc_key={@doc_key}
                          canvas_enabled={@canvas_enabled}
                          paper_links={@paper_links}
                          tree_identity_safe={@tree_identity_safe}
                          table_editor_target_ids={@table_editor_target_ids}
                          canvas_retained={@canvas_retained}
                          master_render={@master_render}
                        />
                    <% end %>
                  <% end %>
                </div>
                <div class="bp-term__foot" data-paper-inline-copy-empty={state.footer == "" && "true"}><textarea
                    id={"terminal-footer-" <> @id}
                    form={"terminal-form-" <> @id}
                    name="footer"
                    rows="1"
                    class="bp-paper-inline-text bp-paper-inline-copy"
                    aria-label={gettext("Terminal footer")}
                    placeholder={gettext("Terminal footer")}
                    phx-debounce="500"
                    phx-hook="BarkparkPaperAutoSize"
                  ><%= state.footer %></textarea></div>
              </div>
              <details
                id={"terminal-controls-" <> @id}
                class="bp-paper-contextual-controls bp-paper-contextual-controls--terminal"
                phx-mounted={JS.ignore_attributes("open")}
              >
                <summary class="bp-paper-contextual-toggle"><%= gettext("Configure terminal") %></summary>
                <div class="bp-paper-contextual-panel">
                  <form
                    id={"terminal-form-" <> @id}
                    class="bp-paper-edit-form"
                    phx-submit="paper-edit-block"
                    phx-change="paper-block-autosave"
                    phx-debounce="500"
                    data-test-id="paper-terminal-editor"
                  >
                    <input type="hidden" name="block_id" value={@id} />
                    <button
                      type="button"
                      class="btn btn-ghost btn-sm"
                      phx-click={contextual_panel_focus("terminal-title-" <> @id)}
                      aria-controls={"terminal-title-" <> @id}
                    ><%= gettext("Edit title") %></button>
                    <button
                      type="button"
                      class="btn btn-ghost btn-sm"
                      phx-click={contextual_panel_focus("terminal-footer-" <> @id)}
                      aria-controls={"terminal-footer-" <> @id}
                    ><%= if state.footer == "", do: gettext("Add footer"), else: gettext("Edit footer") %></button>
                    <label class="bp-paper-edit-check" for={"terminal-live-" <> @id}>
                      <input type="hidden" name="live" value="false" />
                      <input id={"terminal-live-" <> @id} type="checkbox" name="live" value="true" checked={state.live} />
                      <%= gettext("Live") %>
                    </label>
                  </form>
                  <form
                    id={"terminal-structure-form-" <> @id}
                    class="bp-paper-edit-form"
                    phx-submit="paper-edit-block"
                    data-test-id="paper-terminal-structure-editor"
                  >
                    <input type="hidden" name="block_id" value={@id} />
                    <input type="hidden" name="terminal-child-count" value={length(state.children)} />
                    <input
                      :for={{child, index} <- Enum.with_index(state.children)}
                      type="hidden"
                      name={"terminal-child-#{index}-id"}
                      value={child["id"]}
                    />
                    <input type="hidden" name="terminal-new-child-id" value={Blocks.new_block_id()} />
                    <button
                      :if={state.children == []}
                      type="submit"
                      name="terminal-action"
                      value="add"
                      class="btn btn-ghost btn-sm"
                    ><%= gettext("Add paragraph") %></button>
                  </form>
                </div>
              </details>
            <% {:error, _reason} -> %>
              <div data-test-id="paper-terminal-readonly">
                <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article, paper_links: @paper_links}))) %>
                <p class="bp-paper-edit-readonly">
                  <%= gettext("This Terminal's authored body needs a canonical shape and stable identities before editing; original content is preserved.") %>
                </p>
              </div>
          <% end %>
        </div>
      <% "card" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-card-contextual-editor">
          <%= case Blocks.card_form_state(@block) do %>
            <% {:ok, state} -> %>
              <% parts = RenderComponents.card_article_parts(@block) %>
              <% direct_image = @picker_browse && card_image_direct?(@block) %>
              <% direct_title = card_title_direct_state(@block) %>
              <% title_content_readonly = card_title_content_readonly?(@block) %>
              <div class="bp-paper-contextual-preview" data-test-id="paper-card-preview">
                <div class={parts.class}>
                  <%= if direct_image do %>
                    <div
                      id={card_image_dom_id(@id)}
                      class="bp-paper-card-image bp-paper-figure-image"
                      phx-hook="BarkparkFigureImageBridge"
                      data-image-owner="card"
                      data-block-id={@id}
                      data-image-src={state.media_src}
                      data-test-id="paper-card-image-preview"
                    >
                      <%= raw(String.replace(parts.media_html, ~s( data-bp-lightboxable="true"), "")) %>
                      <button
                        id={card_image_dom_id(@id) <> "-trigger"}
                        type="button"
                        class="bp-paper-figure-image-trigger"
                        data-paper-figure-image-trigger
                        aria-label={card_image_trigger_label(@block)}
                        aria-haspopup="dialog"
                        data-test-id="paper-card-image-edit-trigger"
                      ></button>
                      <details class="bp-paper-figure-image-controls" data-test-id="paper-card-image-picker">
                        <summary><%= gettext("Image options") %></summary>
                        <div
                          id={card_image_dom_id(@id) <> "-picker"}
                          class="bp-paper-figure-image-picker"
                          phx-update="ignore"
                        >
                          <bp-media-picker
                            data-strings={BarkparkWeb.StudioLocale.component_strings(:media)}
                            value={state.media_src}
                            dataset={@dataset}
                            scope-prefix={@scope_prefix}
                            data-token={@api_token_raw}
                            data-paper-figure-image-picker
                            data-test-id="paper-block-image-picker"
                          ></bp-media-picker>
                        </div>
                      </details>
                    </div>
                  <% else %>
                    <%= raw(parts.media_html) %>
                  <% end %>
                  <%= case direct_title do %>
                    <% {:ok, title} -> %>
                      <.card_title_editor block={@block} title={title} />
                    <% :error -> %>
                      <%= raw(parts.title_html) %>
                  <% end %>
                  <.card_body_editor block={@block} />
                  <%= if card_action_present?(@block) do %>
                    <.card_action_label_editor block={@block} state={state} />
                  <% else %>
                    <%= raw(parts.action_html) %>
                  <% end %>
                </div>
              </div>
              <details
                id={"card-controls-" <> @id}
                class="bp-paper-contextual-controls bp-paper-contextual-controls--card"
                phx-mounted={JS.ignore_attributes("open")}
              >
                <summary class="bp-paper-contextual-toggle"><%= gettext("Configure card") %></summary>
                <div class="bp-paper-contextual-panel">
                  <form
                    id={"card-form-" <> @id}
                    class="bp-paper-edit-form"
                    phx-submit="paper-edit-block"
                    phx-change="paper-block-autosave"
                    phx-debounce="500"
                    data-test-id="paper-card-editor"
                  >
                    <input type="hidden" name="block_id" value={@id} />
                    <label class="bp-paper-edit-fieldlabel" for={"card-tone-" <> @id}><%= gettext("Tone") %></label>
                    <select id={"card-tone-" <> @id} name="card-tone" class="bp-paper-edit-select">
                      <option
                        :for={{value, label} <- card_tone_options(state.tone)}
                        value={value}
                        selected={value == state.tone}
                      ><%= label %></option>
                    </select>
                    <%= case direct_title do %>
                      <% {:ok, _title} -> %>
                        <button
                          type="button"
                          class="btn btn-ghost btn-sm"
                          data-test-id="paper-card-title-focus"
                          aria-controls={card_title_dom_id(@id)}
                          phx-click={contextual_panel_focus(card_title_dom_id(@id))}
                        ><%= gettext("Edit title") %></button>
                      <% :error -> %>
                        <%= if title_content_readonly do %>
                          <p class="bp-paper-edit-readonly" data-test-id="paper-card-title-readonly">
                            <%= gettext("This Card title uses rich content and remains reader-only here.") %>
                          </p>
                        <% else %>
                          <label class="bp-paper-edit-fieldlabel" for={"card-title-" <> @id}><%= gettext("Title") %></label>
                          <input id={"card-title-" <> @id} type="text" name="card-title" class="bp-paper-edit-text" value={state.title} />
                        <% end %>
                    <% end %>
                    <%= if direct_image do %>
                      <button
                        type="button"
                        class="btn btn-ghost btn-sm"
                        data-test-id="paper-card-image-focus"
                        aria-controls={card_image_dom_id(@id) <> "-trigger"}
                        phx-click={contextual_panel_focus(card_image_dom_id(@id) <> "-trigger")}
                      >{gettext("Replace image")}</button>
                    <% else %>
                      <label class="bp-paper-edit-fieldlabel" for={"card-media-src-" <> @id}><%= gettext("Media source") %></label>
                      <input id={"card-media-src-" <> @id} type="text" name="card-media-src" class="bp-paper-edit-text" value={state.media_src} />
                    <% end %>
                    <label class="bp-paper-edit-fieldlabel" for={"card-media-alt-" <> @id}><%= gettext("Media description") %></label>
                    <input id={"card-media-alt-" <> @id} type="text" name="card-media-alt" class="bp-paper-edit-text" value={state.media_alt} />
                    <%= if card_action_present?(@block) do %>
                      <button
                        type="button"
                        class="btn btn-ghost btn-sm"
                        data-test-id="paper-card-action-label-focus"
                        aria-controls={card_action_label_dom_id(@id)}
                        phx-click={contextual_panel_focus(card_action_label_dom_id(@id))}
                      ><%= gettext("Edit action label") %></button>
                    <% else %>
                      <label class="bp-paper-edit-fieldlabel" for={"card-action-label-" <> @id}><%= gettext("Action label") %></label>
                      <input id={"card-action-label-" <> @id} type="text" name="card-action-label" class="bp-paper-edit-text" value={state.action_label} />
                    <% end %>
                    <label class="bp-paper-edit-fieldlabel" for={"card-action-href-" <> @id}><%= gettext("Action destination") %></label>
                    <input id={"card-action-href-" <> @id} type="text" name="card-action-href" class="bp-paper-edit-text" value={state.action_href} />
                    <label class="bp-paper-edit-fieldlabel" for={"card-action-priority-" <> @id}><%= gettext("Action priority") %></label>
                    <select id={"card-action-priority-" <> @id} name="card-action-priority" class="bp-paper-edit-select">
                      <option
                        :for={{value, label} <- card_priority_options(state.action_priority)}
                        value={value}
                        selected={value == state.action_priority}
                      ><%= label %></option>
                    </select>
                  </form>
                </div>
              </details>
            <% {:error, :malformed_card} -> %>
              <div class="bp-paper-contextual-preview" data-test-id="paper-card-preview">
                <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article, paper_links: @paper_links}))) %>
              </div>
              <p class="bp-paper-edit-readonly">
                <%= gettext("This Card's known slots are malformed and cannot be edited here; original content is preserved.") %>
              </p>
          <% end %>
        </div>
      <% "figure" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-figure-editor">
          <%= if editable_figure_child?(@block) do %>
            <figure
              class="bp-paper-figure-editor-frame"
              style={figure_editor_frame_style(@block)}
            >
              <div class="bp-paper-figure-editor-child" data-test-id="paper-figure-child">
                <%= if image_figure_child?(@block) do %>
                  <% child = Map.fetch!(@block, "child") %>
                  <div
                    id={"paper-figure-image-" <> child["id"]}
                    class="bp-paper-figure-image"
                    phx-hook={@picker_browse && "BarkparkFigureImageBridge"}
                    data-block-id={child["id"]}
                    data-image-src={image_block_src(child)}
                    data-test-id="paper-figure-image-preview"
                    data-figure-id={@id}
                    data-child-id={child["id"]}
                  >
                    <div class="bp-paper-figure-image-paint">
                      <%= raw(figure_image_editor_html(child, @paper_links, @picker_browse)) %>
                    </div>
                    <button
                      :if={@picker_browse}
                      type="button"
                      class="bp-paper-figure-image-trigger"
                      data-paper-figure-image-trigger
                      aria-label={figure_image_trigger_label(child)}
                      aria-haspopup="dialog"
                      data-test-id="paper-figure-image-edit-trigger"
                    ></button>
                    <details
                      :if={@picker_browse}
                      class="bp-paper-figure-image-controls"
                      data-test-id="paper-figure-image-picker"
                    >
                      <summary><%= gettext("Image options") %></summary>
                      <div
                        id={"paper-figure-image-picker-" <> child["id"]}
                        class="bp-paper-figure-image-picker"
                        phx-update="ignore"
                      >
                        <bp-media-picker
                          data-strings={BarkparkWeb.StudioLocale.component_strings(:media)}
                          value={image_block_src(child)}
                          dataset={@dataset}
                          scope-prefix={@scope_prefix}
                          data-token={@api_token_raw}
                          data-paper-figure-image-picker
                          data-test-id="paper-block-image-picker"
                        ></bp-media-picker>
                      </div>
                    </details>
                  </div>
                <% else %>
                  <%= case figure_child_segment(@block, @canvas_enabled) do %>
                    <% {:run, [child], run_ordinal} -> %>
                      <.canvas_run
                        slug={PaperCanvas.figure_run_slug(@root_slug, @id)}
                        run_blocks={[child]}
                        run_ordinal={run_ordinal}
                        dataset={@dataset}
                        api_token_raw={@api_token_raw}
                        scope_prefix={@scope_prefix}
                        picker_browse={@picker_browse}
                        doc_key={@doc_key || "#{@dataset}:#{@doc_type}:#{@root_slug}"}
                        paper_rev={@doc_type == "paper" && @paper_rev}
                        document_rev={@doc_type != "paper" && @document_rev}
                        container_id={@id}
                        container_kind="figure"
                      />
                    <% {:block, child} -> %>
                      <.paper_block_fields
                        block={child}
                        dataset={@dataset}
                        api_token_raw={@api_token_raw}
                        scope_prefix={@scope_prefix}
                        picker_browse={@picker_browse}
                        doc_type={@doc_type}
                        paper_rev={@paper_rev}
                        document_rev={@document_rev}
                        root_slug={@root_slug}
                        doc_key={@doc_key}
                        canvas_enabled={@canvas_enabled}
                        paper_links={@paper_links}
                        tree_identity_safe={@tree_identity_safe}
                        table_editor_target_ids={@table_editor_target_ids}
                        canvas_retained={@canvas_retained}
                        master_render={@master_render}
                      />
                  <% end %>
                <% end %>
              </div>
              <% caption = figure_caption_value(@block) %>
              <figcaption
                class="bp-figcaption"
                data-paper-figure-caption-empty={caption == "" && "true"}
              >
                <button
                  :if={caption == ""}
                  type="button"
                  class="bp-paper-figure-caption-add"
                  phx-click={JS.focus(to: "#figure-caption-" <> @id)}
                  data-paper-figure-caption-add
                ><%= gettext("Add caption") %></button>
                <button
                  :if={caption != ""}
                  id={"figure-caption-paint-" <> @id}
                  type="button"
                  class="bp-paper-figure-caption-paint"
                  phx-click={JS.focus(to: "#figure-caption-" <> @id)}
                  aria-label={gettext("Edit figure caption: %{caption}", caption: caption)}
                  aria-controls={"figure-caption-" <> @id}
                  data-paper-figure-caption-paint
                ><%= raw(Figures.figcaption_inner(caption)) %></button>
                <form
                  id={"figure-form-" <> @id}
                  class="bp-paper-edit-form bp-paper-figure-caption-form"
                  phx-submit="paper-edit-block"
                  phx-change="paper-block-autosave"
                  phx-debounce="500"
                  data-test-id="paper-figure-caption-editor"
                >
                  <input type="hidden" name="block_id" value={@id} />
                  <label class="sr-only" for={"figure-caption-" <> @id}>
                    <%= gettext("Caption") %>
                  </label>
                  <textarea
                    id={"figure-caption-" <> @id}
                    name="caption"
                    rows="1"
                    class="bp-paper-inline-text bp-paper-figure-caption-input"
                    aria-label={gettext("Figure caption")}
                    placeholder={gettext("Add caption…")}
                    phx-hook="BarkparkPaperAutoSize"
                  ><%= caption %></textarea>
                </form>
              </figcaption>
            </figure>
          <% else %>
            <div class="bp-paper-contextual-preview" data-test-id="paper-figure-preview">
              <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article, paper_links: @paper_links}))) %>
            </div>
            <p class="bp-paper-edit-readonly">
              <%= gettext("This Figure's singular child needs a stable identity before it can be edited; original content is preserved.") %>
            </p>
          <% end %>
        </div>
      <% "route" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-route-contextual-editor">
          <div class="bp-paper-contextual-preview" data-test-id="paper-route-preview"
               {TechnicalBlockEditor.painted_copy_attrs(@block, @id)}>
            <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article}))) %>
          </div>
          <details id={"route-controls-" <> @id} class="bp-paper-contextual-controls"
                   phx-mounted={JS.ignore_attributes("open")}>
            <summary class="bp-paper-contextual-toggle"><%= gettext("Configure route") %></summary>
            <div class="bp-paper-contextual-panel">
              <form
                id={"route-form-" <> @id}
                class="bp-paper-edit-form"
                phx-submit="paper-edit-block"
                phx-change="paper-block-autosave"
                phx-debounce="500"
                data-test-id="paper-route-editor"
              >
                <input type="hidden" name="block_id" value={@id} />
                <label class="bp-paper-edit-fieldlabel" for={"route-polyline-" <> @id}><%= gettext("Encoded polyline") %></label>
                <textarea id={"route-polyline-" <> @id} name="polyline"
                          class="bp-paper-edit-textarea bp-paper-edit-code" rows="4"><%= Blocks.form_value(Map.get(@block, "polyline")) %></textarea>
                <label class="bp-paper-edit-fieldlabel" for={"route-sport-" <> @id}><%= gettext("Sport") %></label>
                <input id={"route-sport-" <> @id} type="text" name="sport"
                       class="bp-paper-edit-text" value={Blocks.form_value(Map.get(@block, "sport"))} />
                <label class="bp-paper-edit-fieldlabel" for={"route-distance-" <> @id}><%= gettext("Distance") %></label>
                <input id={"route-distance-" <> @id} type="text" name="distance"
                       class="bp-paper-edit-text" value={Blocks.form_value(Map.get(@block, "distance"))} />
                <label class="bp-paper-edit-fieldlabel" for={"route-elevation-" <> @id}><%= gettext("Elevation") %></label>
                <input id={"route-elevation-" <> @id} type="text" name="elevation"
                       class="bp-paper-edit-text" value={Blocks.form_value(Map.get(@block, "elevation"))} />
                <label class="bp-paper-edit-fieldlabel" for={"route-duration-" <> @id}><%= gettext("Duration") %></label>
                <input id={"route-duration-" <> @id} type="text" name="duration"
                       class="bp-paper-edit-text" value={Blocks.form_value(Map.get(@block, "duration"))} />
                <label class="bp-paper-edit-fieldlabel" for={"route-caption-" <> @id}><%= gettext("Caption") %></label>
                <input id={"route-caption-" <> @id} type="text" name="caption"
                       class="bp-paper-edit-text" value={Blocks.form_value(Map.get(@block, "caption"))} />
              </form>
            </div>
          </details>
        </div>
      <% "api-endpoint" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-api-endpoint-contextual-editor">
          <div
            class="bp-paper-contextual-preview"
            data-test-id="paper-api-endpoint-preview"
            {TechnicalBlockEditor.painted_copy_attrs(@block, @id)}
          >
            <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article}))) %>
          </div>
          <details id={"api-endpoint-controls-" <> @id} class="bp-paper-contextual-controls bp-paper-contextual-controls--api-endpoint"
                   phx-mounted={JS.ignore_attributes("open")}>
            <summary class="bp-paper-contextual-toggle"><%= gettext("Configure API endpoint") %></summary>
            <div class="bp-paper-contextual-panel">
              <form
                id={"api-endpoint-form-" <> @id}
                class="bp-paper-edit-form"
                phx-submit="paper-edit-block"
                phx-change="paper-block-autosave"
                phx-debounce="500"
                data-test-id="paper-api-endpoint-editor"
              >
                <input type="hidden" name="block_id" value={@id} />
                <input type="hidden" name="param-count" value={length(Blocks.api_endpoint_params(@block))} />
                <label class="bp-paper-edit-fieldlabel" for={"api-endpoint-method-" <> @id}><%= gettext("Method") %></label>
                <input id={"api-endpoint-method-" <> @id} type="text" name="method"
                       class="bp-paper-edit-text" value={Blocks.form_value(Map.get(@block, "method"))}
                       list={"api-endpoint-methods-" <> @id} />
                <datalist id={"api-endpoint-methods-" <> @id}>
                  <option :for={method <- ~w(GET POST PUT PATCH DELETE HEAD OPTIONS)} value={method}></option>
                </datalist>
                <label class="bp-paper-edit-fieldlabel" for={"api-endpoint-path-" <> @id}><%= gettext("Path") %></label>
                <input id={"api-endpoint-path-" <> @id} type="text" name="path"
                       class="bp-paper-edit-text bp-paper-edit-code"
                       value={Blocks.form_value(Map.get(@block, "path"))} />

                <fieldset
                  :for={{param, index} <- Enum.with_index(Blocks.api_endpoint_params(@block))}
                  class="bp-paper-edit-form"
                  data-test-id="paper-api-endpoint-param-row"
                  data-param-index={index}
                >
                  <legend><%= gettext("Parameter %{n}", n: index + 1) %></legend>
                  <%= if is_map(param) do %>
                    <label class="bp-paper-edit-fieldlabel">
                      <%= gettext("Name") %>
                      <input type="text" name={"param-#{index}-name"} class="bp-paper-edit-text"
                             value={Blocks.api_endpoint_param_value(param, "name")} />
                    </label>
                    <label class="bp-paper-edit-fieldlabel">
                      <%= gettext("Location") %>
                      <input type="text" name={"param-#{index}-in"} class="bp-paper-edit-text"
                             value={Blocks.api_endpoint_param_value(param, "in")}
                             list={"api-endpoint-locations-" <> @id} />
                    </label>
                    <label class="bp-paper-edit-fieldlabel">
                      <%= gettext("Type") %>
                      <input type="text" name={"param-#{index}-type"} class="bp-paper-edit-text"
                             value={Blocks.api_endpoint_param_value(param, "type")} />
                    </label>
                    <label class="bp-paper-edit-check">
                      <input type="hidden" name={"param-#{index}-required"} value="false" />
                      <input type="checkbox" name={"param-#{index}-required"} value="true"
                             checked={Blocks.api_endpoint_param_required?(param)} />
                      <%= gettext("Required") %>
                    </label>
                  <% else %>
                    <p class="bp-paper-edit-readonly" data-test-id="paper-api-endpoint-legacy-param">
                      <%= gettext("Legacy parameter retained until explicitly removed.") %>
                    </p>
                  <% end %>
                  <div class="bp-paper-edit-actions">
                    <button type="submit" name="param-action" value={"up:#{index}"}
                            class="btn btn-ghost btn-sm" disabled={index == 0}><%= gettext("Move up") %></button>
                    <button type="submit" name="param-action" value={"down:#{index}"}
                            class="btn btn-ghost btn-sm"
                            disabled={index == length(Blocks.api_endpoint_params(@block)) - 1}><%= gettext("Move down") %></button>
                  </div>
                  <button type="submit" name="param-action" value={"remove:#{index}"}
                          class="btn btn-destructive btn-sm" data-test-id="paper-api-endpoint-param-remove">
                    <%= gettext("Remove parameter") %>
                  </button>
                </fieldset>

                <datalist id={"api-endpoint-locations-" <> @id}>
                  <option :for={location <- ~w(path query header cookie body)} value={location}></option>
                </datalist>
                <button type="submit" name="param-action" value="add" class="btn btn-ghost btn-sm"
                        data-test-id="paper-api-endpoint-param-add"><%= gettext("Add parameter") %></button>
              </form>
            </div>
          </details>
        </div>
      <% "toc" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-toc-contextual-editor">
          <div class="bp-paper-contextual-preview" data-test-id="paper-toc-preview">
            <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article}))) %>
          </div>
          <details id={"toc-controls-" <> @id} class="bp-paper-contextual-controls"
                   phx-mounted={JS.ignore_attributes("open")}>
            <summary class="bp-paper-contextual-toggle"><%= gettext("Configure table of contents") %></summary>
            <div class="bp-paper-contextual-panel">
              <form
                id={"toc-form-" <> @id}
                class="bp-paper-edit-form"
                phx-submit="paper-edit-block"
                phx-change="paper-block-autosave"
                phx-debounce="500"
                data-test-id="paper-toc-editor"
              >
                <input type="hidden" name="block_id" value={@id} />
                <input type="hidden" name="toc-count" value={length(Blocks.toc_items(@block))} />
                <label class="bp-paper-edit-fieldlabel" for={"toc-depth-" <> @id}><%= gettext("Visible depth") %></label>
                <input id={"toc-depth-" <> @id} type="text" inputmode="numeric" name="depth"
                       class="bp-paper-edit-text" value={Blocks.form_value(Map.get(@block, "depth"))} />
                <label class="bp-paper-edit-check" for={"toc-numbered-" <> @id}>
                  <input type="hidden" name="numbered" value="false" />
                  <input id={"toc-numbered-" <> @id} type="checkbox" name="numbered" value="true"
                         checked={Blocks.strict_boolean_field?(@block, "numbered")} />
                  <%= gettext("Number entries") %>
                </label>
                <label class="bp-paper-edit-check" for={"toc-sticky-" <> @id}>
                  <input type="hidden" name="sticky" value="false" />
                  <input id={"toc-sticky-" <> @id} type="checkbox" name="sticky" value="true"
                         checked={Blocks.strict_boolean_field?(@block, "sticky")} />
                  <%= gettext("Sticky in article view") %>
                </label>

                <fieldset
                  :for={{item, index} <- Enum.with_index(Blocks.toc_items(@block))}
                  class="bp-paper-edit-form"
                  data-test-id="paper-toc-row"
                  data-toc-index={index}
                >
                  <legend><%= gettext("Entry %{n}", n: index + 1) %></legend>
                  <%= if is_map(item) do %>
                    <label class="bp-paper-edit-fieldlabel" for={"toc-#{index}-text-#{@id}"}><%= gettext("Text") %></label>
                    <input id={"toc-#{index}-text-#{@id}"} type="text" name={"toc-#{index}-text"}
                           class="bp-paper-edit-text" value={Blocks.form_value(Map.get(item, "text"))} />
                    <label class="bp-paper-edit-fieldlabel" for={"toc-#{index}-level-#{@id}"}><%= gettext("Level") %></label>
                    <input id={"toc-#{index}-level-#{@id}"} type="text" inputmode="numeric"
                           name={"toc-#{index}-level"} class="bp-paper-edit-text"
                           value={Blocks.form_value(Map.get(item, "level"))} />
                    <label class="bp-paper-edit-fieldlabel" for={"toc-#{index}-anchor-#{@id}"}><%= gettext("Anchor") %></label>
                    <input id={"toc-#{index}-anchor-#{@id}"} type="text" name={"toc-#{index}-anchor"}
                           class="bp-paper-edit-text bp-paper-edit-code"
                           value={Blocks.form_value(Map.get(item, "anchor"))} />
                  <% else %>
                    <p class="bp-paper-edit-readonly" data-test-id="paper-toc-legacy-row">
                      <%= gettext("Legacy entry retained until explicitly removed.") %>
                    </p>
                  <% end %>
                  <div class="bp-paper-edit-actions">
                    <button type="submit" name="toc-action" value={"up:#{index}"}
                            class="btn btn-ghost btn-sm" disabled={index == 0}><%= gettext("Move up") %></button>
                    <button type="submit" name="toc-action" value={"down:#{index}"}
                            class="btn btn-ghost btn-sm"
                            disabled={index == length(Blocks.toc_items(@block)) - 1}><%= gettext("Move down") %></button>
                    <button type="submit" name="toc-action" value={"remove:#{index}"}
                            class="btn btn-destructive btn-sm"><%= gettext("Remove entry") %></button>
                  </div>
                </fieldset>

                <button type="submit" name="toc-action" value="add" class="btn btn-ghost btn-sm"
                        data-test-id="paper-toc-add"><%= gettext("Add entry") %></button>
              </form>
            </div>
          </details>
        </div>
      <% "criteria-progress" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-criteria-progress-contextual-editor">
          <div
            class="bp-paper-contextual-preview"
            data-test-id="paper-criteria-progress-preview"
            {TechnicalBlockEditor.painted_copy_attrs(@block, @id)}
          >
            <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article}))) %>
          </div>
          <details id={"criteria-progress-controls-" <> @id} class="bp-paper-contextual-controls"
                   phx-mounted={JS.ignore_attributes("open")}>
            <summary class="bp-paper-contextual-toggle"><%= gettext("Configure criteria progress") %></summary>
            <div class="bp-paper-contextual-panel">
              <form
                id={"criteria-progress-form-" <> @id}
                class="bp-paper-edit-form"
                phx-submit="paper-edit-block"
                phx-change="paper-block-autosave"
                phx-debounce="500"
                data-test-id="paper-criteria-progress-editor"
              >
                <input type="hidden" name="block_id" value={@id} />
                <input type="hidden" name="criterion-count"
                       value={length(Blocks.criteria_progress_rows(@block))} />
                <label class="bp-paper-edit-fieldlabel" for={"criteria-progress-detail-" <> @id}><%= gettext("Detail") %></label>
                <input id={"criteria-progress-detail-" <> @id} type="text" name="detail"
                       class="bp-paper-edit-text" value={Blocks.form_value(Map.get(@block, "detail"))}
                       list={"criteria-progress-detail-options-" <> @id} />
                <datalist id={"criteria-progress-detail-options-" <> @id}>
                  <option value="rows"></option>
                  <option value="total"></option>
                </datalist>

                <fieldset
                  :for={{row, index} <- Enum.with_index(Blocks.criteria_progress_rows(@block))}
                  class="bp-paper-edit-form"
                  data-test-id="paper-criteria-progress-row"
                  data-criterion-index={index}
                >
                  <legend><%= gettext("Criterion %{n}", n: index + 1) %></legend>
                  <%= if is_map(row) do %>
                    <label class="bp-paper-edit-fieldlabel" for={"criterion-#{index}-label-#{@id}"}><%= gettext("Label") %></label>
                    <input id={"criterion-#{index}-label-#{@id}"} type="text"
                           name={"criterion-#{index}-label"} class="bp-paper-edit-text"
                           value={Blocks.form_value(Map.get(row, "label"))} />
                    <label class="bp-paper-edit-fieldlabel" for={"criterion-#{index}-met-#{@id}"}><%= gettext("Met") %></label>
                    <input id={"criterion-#{index}-met-#{@id}"} type="text" inputmode="decimal"
                           name={"criterion-#{index}-met"} class="bp-paper-edit-text"
                           value={Blocks.form_value(Map.get(row, "met"))} />
                    <label class="bp-paper-edit-fieldlabel" for={"criterion-#{index}-total-#{@id}"}><%= gettext("Total") %></label>
                    <input id={"criterion-#{index}-total-#{@id}"} type="text" inputmode="decimal"
                           name={"criterion-#{index}-total"} class="bp-paper-edit-text"
                           value={Blocks.form_value(Map.get(row, "total"))} />
                  <% else %>
                    <p class="bp-paper-edit-readonly" data-test-id="paper-criteria-progress-legacy-row">
                      <%= gettext("Legacy row retained until explicitly removed.") %>
                    </p>
                  <% end %>
                  <div class="bp-paper-edit-actions">
                    <button type="submit" name="criterion-action" value={"up:#{index}"}
                            class="btn btn-ghost btn-sm" disabled={index == 0}><%= gettext("Move up") %></button>
                    <button type="submit" name="criterion-action" value={"down:#{index}"}
                            class="btn btn-ghost btn-sm"
                            disabled={index == length(Blocks.criteria_progress_rows(@block)) - 1}><%= gettext("Move down") %></button>
                    <button type="submit" name="criterion-action" value={"remove:#{index}"}
                            class="btn btn-destructive btn-sm"><%= gettext("Remove criterion") %></button>
                  </div>
                </fieldset>

                <button type="submit" name="criterion-action" value="add" class="btn btn-ghost btn-sm"
                        data-test-id="paper-criteria-progress-add"><%= gettext("Add criterion") %></button>
              </form>
            </div>
          </details>
        </div>
      <% "equation" -> %>
        <form
          id={"equation-form-" <> @id}
          class="bp-paper-edit-form"
          phx-submit="paper-edit-block"
          phx-change="paper-block-autosave"
          phx-debounce="500"
          data-test-id="paper-equation-editor"
        >
          <input type="hidden" name="block_id" value={@id} />
          <label class="bp-paper-edit-fieldlabel" for={"equation-tex-" <> @id}><%= gettext("TeX source") %></label>
          <textarea
            id={"equation-tex-" <> @id}
            name="tex"
            class="bp-paper-edit-textarea bp-paper-edit-code"
            rows="3"
            data-test-id="paper-field-equation-tex"
          ><%= Blocks.form_value(Map.get(@block, "tex")) %></textarea>
          <label class="bp-paper-edit-check">
            <input type="checkbox" name="display" value="true"
                   checked={Map.get(@block, "display") == true} />
            <%= gettext("Display equation") %>
          </label>
        </form>
      <%!-- Article-chrome blocks. Eyebrow + byline remain flat scalar inputs;
            ingress + pullquote use the same rich body WC as paragraphs. --%>
      <% "eyebrow" -> %>
        <form
          class="bp-paper-edit-form"
          phx-submit="paper-edit-block"
          phx-change="paper-block-autosave"
          phx-debounce="500"
        >
          <input type="hidden" name="block_id" value={@id} />
          <input
            type="text"
            name="text"
            class="bp-paper-edit-text"
            placeholder={gettext("Eyebrow (kicker) text")}
            value={Map.get(@block, "text", "")}
            data-test-id="paper-field-eyebrow"
          />
        </form>
      <% "byline" -> %>
        <form
          class="bp-paper-edit-form"
          phx-submit="paper-edit-block"
          phx-change="paper-block-autosave"
          phx-debounce="500"
        >
          <input type="hidden" name="block_id" value={@id} />
          <input
            type="text"
            name="text"
            class="bp-paper-edit-text"
            placeholder={gettext("By line — separate names with ·")}
            value={Enum.join(Map.get(@block, "items", []), " · ")}
            data-test-id="paper-field-byline"
          />
        </form>
      <% "ingress" -> %>
        <.rich_body_editor block={@block} />
      <% "pullquote" -> %>
        <.rich_body_editor block={@block} />
      <% "blockquote" -> %>
        <blockquote class="bp-blockquote bp-paper-contextual-preview bp-paper-quote-editor">
          <.rich_body_editor block={@block} />
          <form
            id={"blockquote-form-" <> @id}
            class="bp-paper-edit-form bp-paper-quote-cite-form"
            phx-submit="paper-edit-block"
            phx-change="paper-block-autosave"
            phx-debounce="500"
            data-test-id="paper-blockquote-editor"
          >
            <input type="hidden" name="block_id" value={@id} />
            <cite class="bp-blockquote__cite">
              <textarea
                id={"blockquote-cite-" <> @id}
                name="cite"
                rows="1"
                class="bp-paper-inline-text"
                aria-label={gettext("Quote attribution")}
                placeholder={gettext("Add author or source…")}
                phx-hook="BarkparkPaperAutoSize"
                data-test-id="paper-field-blockquote-cite"
              ><%= Blocks.form_value(Blocks.blockquote_cite_value(@block)) %></textarea>
            </cite>
          </form>
        </blockquote>
      <% "section" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-section-editor">
          <%= if editable_section?(@block, @tree_identity_safe) do %>
            <div
              data-paper-section-editor-frame
              style="display:flex;flex-direction:column"
              {section_frame_attributes(@block)}
            >
              <%= if grid = SectionLayout.grid(@block) do %>
                <hr class="bp-hr" />
                <.section_title_editor block={@block} grid />
                <div class="bp-section__grid" style={grid.style}>
                  <div
                    :for={child <- @block["blocks"]}
                    class="bp-section__cell"
                    style={SectionLayout.cell_style(child)}
                  >
                    <.paper_block_fields
                      block={child} dataset={@dataset} api_token_raw={@api_token_raw}
                      scope_prefix={@scope_prefix} picker_browse={@picker_browse}
                      doc_type={@doc_type} paper_rev={@paper_rev} document_rev={@document_rev}
                      root_slug={@root_slug} doc_key={@doc_key} canvas_enabled={@canvas_enabled}
                      paper_links={@paper_links}
                      tree_identity_safe={@tree_identity_safe}
                      table_editor_target_ids={@table_editor_target_ids}
                      canvas_retained={@canvas_retained}
                      master_render={@master_render}
                    />
                  </div>
                </div>
                <hr class="bp-hr" />
              <% else %>
                <%= if SectionLayout.stack_rules?(@block, :article) do %><hr class="bp-hr" style="border-top-width:1px" /><% end %>
                <.section_title_editor block={@block} />
                <%= for segment <- section_segments(@block, @canvas_enabled, @canvas_retained, @root_slug) do %>
                  <%= case segment do %>
                    <% {:run, run_blocks, ordinal} -> %>
                      <.canvas_run
                        slug={PaperCanvas.section_run_slug(@root_slug, @id)} run_blocks={run_blocks}
                        run_ordinal={ordinal} dataset={@dataset} api_token_raw={@api_token_raw}
                        scope_prefix={@scope_prefix} picker_browse={@picker_browse}
                        doc_key={@doc_key || "#{@dataset}:#{@doc_type}:#{@root_slug}"}
                        paper_rev={@doc_type == "paper" && @paper_rev}
                        document_rev={@doc_type != "paper" && @document_rev}
                        container_id={@id} container_kind="section"
                      />
                    <% {:block, child} -> %>
                      <.paper_block_fields
                        block={child} dataset={@dataset} api_token_raw={@api_token_raw}
                        scope_prefix={@scope_prefix} picker_browse={@picker_browse}
                        doc_type={@doc_type} paper_rev={@paper_rev} document_rev={@document_rev}
                        root_slug={@root_slug} doc_key={@doc_key} canvas_enabled={@canvas_enabled}
                        paper_links={@paper_links}
                        tree_identity_safe={@tree_identity_safe}
                        table_editor_target_ids={@table_editor_target_ids}
                        canvas_retained={@canvas_retained}
                        master_render={@master_render}
                      />
                  <% end %>
                <% end %>
                <%= if SectionLayout.stack_rules?(@block, :article) do %><hr class="bp-hr" style="border-top-width:1px" /><% end %>
              <% end %>
            </div>
            <details id={"section-controls-" <> @id} class="bp-paper-contextual-controls bp-paper-contextual-controls--section" phx-mounted={JS.ignore_attributes("open")}>
              <summary class="bp-paper-contextual-toggle"><%= gettext("Configure section") %></summary>
              <div class="bp-paper-contextual-panel">
                <div class="bp-paper-edit-form">
                  <span class="bp-paper-edit-fieldlabel"><%= gettext("Title") %></span>
                  <button
                    type="button"
                    class="btn btn-ghost btn-sm bp-paper-section-title-panel-trigger"
                    phx-click={JS.focus(to: "#" <> section_title_dom_id(@id))}
                    aria-controls={section_title_dom_id(@id)}
                    data-paper-section-title-panel-trigger
                  ><%= if Map.get(@block, "title") in [nil, ""], do: gettext("Add title"), else: gettext("Edit title") %></button>
                </div>
                <form id={"section-structure-form-" <> @id} class="bp-paper-edit-form" phx-submit="paper-edit-block" data-test-id="paper-section-structure-editor">
                  <input type="hidden" name="block_id" value={@id} />
                  <input type="hidden" name="section-child-count" value={length(@block["blocks"])} />
                  <input type="hidden" name="section-new-child-id" value={Blocks.new_block_id()} />
                  <p :if={SectionLayout.grid(@block)} class="bp-paper-edit-readonly" data-test-id="paper-section-grid-order-note"><%= gettext("Move changes source order; existing grid placement is retained.") %></p>
                  <fieldset :for={{child, index} <- Enum.with_index(@block["blocks"])} class="bp-paper-edit-form">
                    <legend><%= gettext("Child %{n} · %{type}", n: index + 1, type: child["type"]) %></legend>
                    <input type="hidden" name={"section-child-#{index}-id"} value={child["id"]} />
                    <button type="submit" name="section-action" value={"up:" <> child["id"]} disabled={index == 0} class="btn btn-ghost btn-sm"><%= gettext("Move up") %></button>
                    <button type="submit" name="section-action" value={"down:" <> child["id"]} disabled={index == length(@block["blocks"]) - 1} class="btn btn-ghost btn-sm"><%= gettext("Move down") %></button>
                    <button type="submit" name="section-action" value={"remove:" <> child["id"]} disabled={Blocks.structure_child_locked?(child)} class="btn btn-destructive btn-sm"><%= gettext("Remove child") %></button>
                    <span :if={Blocks.structure_child_locked?(child)} class="bp-paper-lock-note" data-test-id="paper-structure-locked-note"><%= gettext("Locked content cannot be removed.") %></span>
                  </fieldset>
                  <button type="submit" name="section-action" value="add" class="btn btn-ghost btn-sm"><%= gettext("Add paragraph") %></button>
                </form>
              </div>
            </details>
          <% else %>
            <div :if={section_renderable?(@block)} class="bp-paper-contextual-preview"><%= raw(Render.render_block(@block, %{style: :article, masters: @master_render})) %></div>
            <p class="bp-paper-edit-readonly"><%= gettext("This Section's child structure needs stable identities before editing; original content is preserved.") %></p>
          <% end %>
        </div>
      <% "columns" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-columns-editor">
          <%= if editable_columns?(@block, @tree_identity_safe) do %>
            <div class="bp-cols" data-paper-columns-editor-frame style={"--bp-cols:#{max(length(@block["columns"]), 1)}"}>
              <div :for={{column, column_index} <- Enum.with_index(@block["columns"])} class="bp-cols__c" data-column-index={column_index} data-paper-container-column-index={column_index}>
                <%= for segment <- column_segments(column, column_index, @block, @canvas_enabled, @canvas_retained, @root_slug) do %>
                  <%= case segment do %>
                    <% {:run, run_blocks, ordinal} -> %>
                      <.canvas_run
                        slug={PaperCanvas.columns_run_slug(@root_slug, @id, column_index)}
                        run_blocks={run_blocks} run_ordinal={ordinal} dataset={@dataset}
                        api_token_raw={@api_token_raw} scope_prefix={@scope_prefix}
                        picker_browse={@picker_browse}
                        doc_key={@doc_key || "#{@dataset}:#{@doc_type}:#{@root_slug}"}
                        paper_rev={@doc_type == "paper" && @paper_rev}
                        document_rev={@doc_type != "paper" && @document_rev}
                        container_id={@id} container_kind="columns"
                        container_column_index={column_index}
                      />
                    <% {:block, child} -> %>
                      <.paper_block_fields
                        block={child} dataset={@dataset} api_token_raw={@api_token_raw}
                        scope_prefix={@scope_prefix} picker_browse={@picker_browse}
                        doc_type={@doc_type} paper_rev={@paper_rev} document_rev={@document_rev}
                        root_slug={@root_slug} doc_key={@doc_key} canvas_enabled={@canvas_enabled}
                        paper_links={@paper_links}
                        tree_identity_safe={@tree_identity_safe}
                        table_editor_target_ids={@table_editor_target_ids}
                        canvas_retained={@canvas_retained}
                        master_render={@master_render}
                      />
                  <% end %>
                <% end %>
              </div>
            </div>
            <details
              id={"columns-controls-" <> @id}
              class={[
                "bp-paper-contextual-controls bp-paper-contextual-controls--columns",
                Enum.all?(@block["columns"], &(&1 == [])) && "bp-paper-contextual-controls--columns-empty"
              ]}
              phx-mounted={JS.ignore_attributes("open")}
            >
              <summary class="bp-paper-contextual-toggle"><%= gettext("Configure columns") %></summary>
              <div class="bp-paper-contextual-panel">
                <form id={"columns-structure-form-" <> @id} class="bp-paper-edit-form" phx-submit="paper-edit-block" data-test-id="paper-columns-structure-editor">
                  <input type="hidden" name="block_id" value={@id} />
                  <input type="hidden" name="column-count" value={length(@block["columns"])} />
                  <input type="hidden" name="column-new-child-id" value={Blocks.new_block_id()} />
                  <button type="submit" name="column-action" value="add-column" class="btn btn-ghost btn-sm"><%= gettext("Add column") %></button>
                  <fieldset :for={{column, column_index} <- Enum.with_index(@block["columns"])} class="bp-paper-edit-form" data-column-index={column_index}>
                    <legend><%= gettext("Column %{n}", n: column_index + 1) %></legend>
                    <input type="hidden" name={"column-#{column_index}-child-count"} value={length(column)} />
                    <% remove_reason = column_track_remove_reason(@block["columns"], column_index) %>
                    <% remove_reason_id = column_track_remove_reason_id(@id, column_index) %>
                    <button type="submit" name="column-action" value={"remove-column:#{column_index}"} disabled={not is_nil(remove_reason)} aria-describedby={remove_reason && remove_reason_id} class="btn btn-destructive btn-sm"><%= gettext("Remove column") %></button>
                    <span :if={remove_reason} id={remove_reason_id} class="bp-paper-lock-note" data-test-id="paper-column-remove-reason"><%= remove_reason %></span>
                    <div :for={{child, child_index} <- Enum.with_index(column)} class="bp-paper-edit-actions">
                      <span><%= gettext("Child %{n} · %{type}", n: child_index + 1, type: child["type"]) %></span>
                      <input type="hidden" name={"column-#{column_index}-child-#{child_index}-id"} value={child["id"]} />
                      <button type="submit" name="column-action" value={"up:#{column_index}:#{child["id"]}"} disabled={child_index == 0} class="btn btn-ghost btn-sm"><%= gettext("Move up") %></button>
                      <button type="submit" name="column-action" value={"down:#{column_index}:#{child["id"]}"} disabled={child_index == length(column) - 1} class="btn btn-ghost btn-sm"><%= gettext("Move down") %></button>
                      <button type="submit" name="column-action" value={"remove:#{column_index}:#{child["id"]}"} disabled={Blocks.structure_child_locked?(child)} class="btn btn-destructive btn-sm"><%= gettext("Remove child") %></button>
                      <span :if={Blocks.structure_child_locked?(child)} class="bp-paper-lock-note" data-test-id="paper-structure-locked-note"><%= gettext("Locked content cannot be removed.") %></span>
                    </div>
                    <button type="submit" name="column-action" value={"add:#{column_index}"} class="btn btn-ghost btn-sm"><%= gettext("Add paragraph") %></button>
                  </fieldset>
                </form>
              </div>
            </details>
          <% else %>
            <div class="bp-paper-contextual-preview"><%= raw(Render.render_block(@block, %{style: :article, masters: @master_render})) %></div>
            <p class="bp-paper-edit-readonly"><%= gettext("This Columns block has malformed column data; original content is preserved.") %></p>
          <% end %>
        </div>
      <% "paper-links" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-links-contextual-editor">
          <.paper_links_preview block={@block} paper_links={@paper_links} />
          <details id={"paper-links-controls-" <> @id} class="bp-paper-contextual-controls"
                   phx-mounted={JS.ignore_attributes("open")}>
            <summary class="bp-paper-contextual-toggle"><%= gettext("Configure related papers") %></summary>
            <div class="bp-paper-contextual-panel">
              <form
                id={"paper-links-form-" <> @id}
                class="bp-paper-edit-form"
                phx-submit="paper-edit-block"
                phx-change="paper-block-autosave"
                phx-debounce="500"
                data-test-id="paper-links-editor"
              >
                <input type="hidden" name="block_id" value={@id} />
                <input type="hidden" name="ref-count" value={length(Map.get(@block, "refs", []))} />
                <div class="bp-paper-edit-form">
                  <span class="bp-paper-edit-fieldlabel"><%= gettext("Heading") %></span>
                  <button
                    type="button"
                    class="btn btn-ghost btn-sm"
                    phx-click={JS.focus(to: "#" <> paper_links_dom_id("title", @id))}
                    aria-controls={paper_links_dom_id("title", @id)}
                    data-paper-links-title-panel-trigger
                  ><%= if paper_links_field_absent?(@block, "title"), do: gettext("Add heading"), else: gettext("Edit heading") %></button>
                </div>
                <div class="bp-paper-edit-form">
                  <span class="bp-paper-edit-fieldlabel"><%= gettext("Description") %></span>
                  <button
                    type="button"
                    class="btn btn-ghost btn-sm"
                    phx-click={JS.focus(to: "#" <> paper_links_dom_id("description", @id))}
                    aria-controls={paper_links_dom_id("description", @id)}
                    data-paper-links-description-panel-trigger
                  ><%= if paper_links_field_absent?(@block, "description"), do: gettext("Add description"), else: gettext("Edit description") %></button>
                </div>
                <label class="bp-paper-edit-fieldlabel">
                  <%= gettext("Layout") %>
                  <input type="text" name="layout" class="bp-paper-edit-text"
                         value={Blocks.contextual_optional_value(@block, "layout")} />
                </label>

                <fieldset
                  :for={{ref, index} <- Enum.with_index(Map.get(@block, "refs", []))}
                  class="bp-paper-edit-form"
                  data-test-id="paper-link-ref-row"
                  data-ref-index={index}
                >
                  <legend><%= gettext("Reference %{n}", n: index + 1) %></legend>
                  <% reference_copy_admission =
                    Blocks.paper_link_reference_copy_admission(@block, index) %>
                  <label class="bp-paper-edit-fieldlabel">
                    <%= gettext("Slug") %>
                    <input type="text" name={"ref-#{index}-slug"} class="bp-paper-edit-text"
                           value={Blocks.paper_link_ref_value(ref, "slug") || ""} />
                  </label>
                  <%= case reference_copy_admission do %>
                    <% {:ok, admission} -> %>
                      <%= case Blocks.paper_link_reference_copy_admission(@block, index, "title") do %>
                        <% {:ok, _field_admission} -> %>
                          <div class="bp-paper-edit-form">
                            <span class="bp-paper-edit-fieldlabel"><%= gettext("Authored title") %></span>
                            <button
                              type="button"
                              class="btn btn-ghost btn-sm"
                              phx-click={contextual_panel_focus(paper_link_ref_dom_id("title", @id, index, admission.guard))}
                              aria-controls={paper_link_ref_dom_id("title", @id, index, admission.guard)}
                              data-paper-link-ref-title-panel-trigger
                            ><%= if paper_links_field_absent?(ref, "title"), do: gettext("Add title"), else: gettext("Edit title") %></button>
                          </div>
                        <% {:error, _reason} -> %>
                          <p class="bp-paper-edit-readonly" data-paper-link-ref-title-readonly>
                            <%= gettext("Authored title has an unsupported shape and is preserved read-only.") %>
                          </p>
                      <% end %>
                      <%= case Blocks.paper_link_reference_copy_admission(@block, index, "description") do %>
                        <% {:ok, _field_admission} -> %>
                          <div class="bp-paper-edit-form">
                            <span class="bp-paper-edit-fieldlabel"><%= gettext("Authored description") %></span>
                            <button
                              type="button"
                              class="btn btn-ghost btn-sm"
                              phx-click={contextual_panel_focus(paper_link_ref_dom_id("description", @id, index, admission.guard))}
                              aria-controls={paper_link_ref_dom_id("description", @id, index, admission.guard)}
                              data-paper-link-ref-description-panel-trigger
                            ><%= if paper_links_field_absent?(ref, "description"), do: gettext("Add description"), else: gettext("Edit description") %></button>
                          </div>
                        <% {:error, _reason} -> %>
                          <p class="bp-paper-edit-readonly" data-paper-link-ref-description-readonly>
                            <%= gettext("Authored description has an unsupported shape and is preserved read-only.") %>
                          </p>
                      <% end %>
                    <% {:error, _reason} -> %>
                      <%= if paper_link_ref_field_representable?(ref, "title") do %>
                        <label class="bp-paper-edit-fieldlabel">
                          <%= gettext("Authored title") %>
                          <input type="text" name={"ref-#{index}-title"} class="bp-paper-edit-text"
                                 value={Blocks.paper_link_ref_value(ref, "title") || ""} />
                        </label>
                      <% else %>
                        <p class="bp-paper-edit-readonly" data-paper-link-ref-title-readonly>
                          <%= gettext("Authored title has an unsupported shape and is preserved read-only.") %>
                        </p>
                      <% end %>
                      <%= if paper_link_ref_field_representable?(ref, "description") do %>
                        <label class="bp-paper-edit-fieldlabel">
                          <%= gettext("Authored description") %>
                          <textarea name={"ref-#{index}-description"} class="bp-paper-edit-textarea" rows="2"><%= Blocks.paper_link_ref_value(ref, "description") || "" %></textarea>
                        </label>
                      <% else %>
                        <p class="bp-paper-edit-readonly" data-paper-link-ref-description-readonly>
                          <%= gettext("Authored description has an unsupported shape and is preserved read-only.") %>
                        </p>
                      <% end %>
                  <% end %>
                  <label class="bp-paper-edit-fieldlabel">
                    <%= gettext("Eyebrow") %>
                    <input type="text" name={"ref-#{index}-eyebrow"} class="bp-paper-edit-text"
                           value={Blocks.paper_link_ref_value(ref, "eyebrow") || ""} />
                  </label>
                  <label class="bp-paper-edit-fieldlabel">
                    <%= gettext("Meta") %>
                    <input type="text" name={"ref-#{index}-meta"} class="bp-paper-edit-text"
                           value={Blocks.paper_link_ref_value(ref, "meta") || ""} />
                  </label>
                  <label class="bp-paper-edit-fieldlabel">
                    <%= gettext("Reason") %>
                    <textarea name={"ref-#{index}-reason"} class="bp-paper-edit-textarea" rows="2"><%= Blocks.paper_link_ref_value(ref, "reason") || "" %></textarea>
                  </label>
                  <label class="bp-paper-edit-check">
                    <input type="checkbox" name={"ref-#{index}-prefer-authored-copy"} value="true"
                           checked={Blocks.paper_link_ref_value(ref, "prefer_authored_copy") == true} />
                    <%= gettext("Prefer authored copy") %>
                  </label>
                  <label class="bp-paper-edit-check">
                    <input type="hidden" name={"ref-#{index}-featured"} value="false" />
                    <input type="checkbox" name={"ref-#{index}-featured"} value="true"
                           checked={Blocks.paper_link_ref_value(ref, "featured") == true} />
                    <%= gettext("Featured reference") %>
                  </label>
                  <button type="submit" name="ref-action" value={"remove:#{index}"}
                          class="btn btn-destructive btn-sm" data-test-id="paper-link-remove-ref">
                    <%= gettext("Remove reference") %>
                  </button>
                </fieldset>

                <button type="submit" name="ref-action" value="add" class="btn btn-ghost btn-sm"
                        data-test-id="paper-link-add-ref"><%= gettext("Add reference") %></button>
              </form>
            </div>
          </details>
        </div>
      <% t when t in ["form", "questionnaire"] -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-form-contextual-editor">
          <div class="bp-paper-contextual-preview" data-test-id="paper-form-preview"
               {TechnicalBlockEditor.painted_copy_attrs(@block, @id)}>
            <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article, paper_links: @paper_links}))) %>
          </div>
          <%= if @tree_identity_safe and editable_form_questions?(@block) do %>
            <details
              id={"paper-form-controls-" <> @id}
              class="bp-paper-contextual-controls bp-paper-contextual-controls--form"
              phx-mounted={JS.ignore_attributes("open")}
            >
              <summary class="bp-paper-contextual-toggle"><%= gettext("Configure questions") %></summary>
              <div class="bp-paper-contextual-panel">
                <form
                  id={"form-editor-" <> @id}
                  class="bp-paper-edit-form"
                  phx-submit="paper-edit-block"
                  phx-change="paper-block-autosave"
                  phx-debounce="500"
                  data-test-id="paper-form-editor"
                >
                  <input type="hidden" name="block_id" value={@id} />
                  <label class="bp-paper-edit-fieldlabel">
                    <%= gettext("Presentation") %>
                    <select name="kind" class="bp-paper-edit-select">
                      <option
                        :for={kind <- form_kind_options(@block)}
                        value={kind}
                        selected={kind == form_kind(@block)}
                      ><%= form_kind_label(kind) %></option>
                    </select>
                  </label>
                  <input
                    type="hidden"
                    name="question-count"
                    value={length(editable_form_question_rows(@block))}
                  />
                  <input type="hidden" name="question-new-id" value={Blocks.new_block_id()} />

                  <fieldset
                    :for={{question, index} <- Enum.with_index(editable_form_question_rows(@block))}
                    class="bp-paper-edit-form"
                    data-test-id="paper-form-question"
                  >
                    <legend><%= gettext("Question %{n}", n: index + 1) %></legend>
                    <input
                      type="hidden"
                      name={"question-#{index}-original-id"}
                      value={question["id"]}
                    />
                    <label class="bp-paper-edit-fieldlabel">
                      <%= gettext("Answer name") %>
                      <input
                        type="text"
                        name={"question-#{index}-id"}
                        value={question["id"]}
                        class="bp-paper-edit-text"
                      />
                    </label>
                    <label class="bp-paper-edit-fieldlabel">
                      <%= gettext("Prompt") %>
                      <input
                        type="text"
                        name={"question-#{index}-prompt"}
                        value={form_question_text(question, "prompt")}
                        class="bp-paper-edit-text"
                      />
                    </label>
                    <label class="bp-paper-edit-fieldlabel">
                      <%= gettext("Answer type") %>
                      <select name={"question-#{index}-type"} class="bp-paper-edit-select">
                        <option
                          :for={type <- form_question_type_options(question)}
                          value={type}
                          selected={type == form_question_type(question)}
                        ><%= form_question_type_label(type) %></option>
                      </select>
                    </label>
                    <label class="bp-paper-edit-fieldlabel">
                      <%= gettext("Rationale") %>
                      <input
                        type="text"
                        name={"question-#{index}-rationale"}
                        value={form_question_text(question, "rationale")}
                        class="bp-paper-edit-text"
                      />
                    </label>
                    <label class="bp-paper-edit-fieldlabel">
                      <%= gettext("Recommendation") %>
                      <input
                        type="text"
                        name={"question-#{index}-recommendation"}
                        value={form_question_text(question, "recommendation")}
                        class="bp-paper-edit-text"
                      />
                    </label>

                    <%= if form_question_type(question) in ["single", "multi"] do %>
                      <input
                        type="hidden"
                        name={"question-#{index}-option-count"}
                        value={length(form_question_options(question))}
                      />
                      <fieldset
                        :for={{option, option_index} <- Enum.with_index(form_question_options(question))}
                        class="bp-paper-edit-form"
                        data-test-id="paper-form-option"
                      >
                        <legend><%= gettext("Option %{n}", n: option_index + 1) %></legend>
                        <label class="bp-paper-edit-fieldlabel">
                          <%= gettext("Label") %>
                          <input
                            type="text"
                            name={"question-#{index}-option-#{option_index}"}
                            value={option}
                            class="bp-paper-edit-text"
                          />
                        </label>
                        <div class="bp-paper-edit-actions">
                          <button
                            type="submit"
                            name="option-action"
                            value={"up:#{question["id"]}:#{option_index}"}
                            disabled={option_index == 0}
                            class="btn btn-ghost btn-sm"
                          ><%= gettext("Move up") %></button>
                          <button
                            type="submit"
                            name="option-action"
                            value={"down:#{question["id"]}:#{option_index}"}
                            disabled={option_index == length(form_question_options(question)) - 1}
                            class="btn btn-ghost btn-sm"
                          ><%= gettext("Move down") %></button>
                          <button
                            type="submit"
                            name="option-action"
                            value={"remove:#{question["id"]}:#{option_index}"}
                            class="btn btn-destructive btn-sm"
                          ><%= gettext("Remove option") %></button>
                        </div>
                      </fieldset>
                      <button
                        type="submit"
                        name="option-action"
                        value={"add:" <> question["id"]}
                        class="btn btn-ghost btn-sm"
                      ><%= gettext("Add option") %></button>
                    <% end %>

                    <%= if form_question_type(question) == "scale" do %>
                      <div class="bp-paper-edit-actions" data-test-id="paper-form-scale">
                        <label class="bp-paper-edit-fieldlabel">
                          <%= gettext("Minimum") %>
                          <input
                            type="text"
                            inputmode="numeric"
                            pattern="([+]|-)?[0-9]+"
                            name={"question-#{index}-scale-min"}
                            value={form_scale_bound(question, "min")}
                            class="bp-paper-edit-number"
                          />
                        </label>
                        <label class="bp-paper-edit-fieldlabel">
                          <%= gettext("Maximum") %>
                          <input
                            type="text"
                            inputmode="numeric"
                            pattern="([+]|-)?[0-9]+"
                            name={"question-#{index}-scale-max"}
                            value={form_scale_bound(question, "max")}
                            class="bp-paper-edit-number"
                          />
                        </label>
                      </div>
                    <% end %>

                    <div class="bp-paper-edit-actions">
                      <button
                        type="submit"
                        name="question-action"
                        value={"up:" <> question["id"]}
                        disabled={index == 0}
                        class="btn btn-ghost btn-sm"
                      ><%= gettext("Move up") %></button>
                      <button
                        type="submit"
                        name="question-action"
                        value={"down:" <> question["id"]}
                        disabled={index == length(editable_form_question_rows(@block)) - 1}
                        class="btn btn-ghost btn-sm"
                      ><%= gettext("Move down") %></button>
                      <button
                        type="submit"
                        name="question-action"
                        value={"remove:" <> question["id"]}
                        class="btn btn-destructive btn-sm"
                      ><%= gettext("Remove question") %></button>
                    </div>
                  </fieldset>
                  <button
                    type="submit"
                    name="question-action"
                    value="add"
                    class="btn btn-ghost btn-sm"
                  ><%= gettext("Add question") %></button>
                </form>
              </div>
            </details>
          <% else %>
            <p class="bp-paper-edit-readonly">
              <%= gettext("Question identities or active answer data need repair before editing; original content is preserved.") %>
            </p>
          <% end %>
        </div>
      <% "tabs" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-tabs-editor">
          <%= if editable_tabs?(@block) do %>
            <div class="bp-tabs bp-tabs--editor" data-test-id="paper-tabs-preview"
                 {TechnicalBlockEditor.painted_copy_attrs(@block, @id)}>
              <section
                :for={{row, index} <- Enum.with_index(editable_tab_rows(@block))}
                class="bp-tabs__section"
                data-tab-row-id={row["id"]}
                aria-label={tab_label(row, index)}
              >
                <p class="bp-tabs__label"><%= tab_label(row, index) %></p>
                <div class="bp-tabs__panel">
                  <%= for segment <- tab_body_segments(row, @canvas_enabled) do %>
                    <%= case segment do %>
                      <% {:run, run_blocks, ordinal} -> %>
                        <.canvas_run
                          slug={PaperCanvas.tabs_run_slug(@root_slug, @id, row["id"])}
                          run_blocks={run_blocks}
                          run_ordinal={ordinal}
                          dataset={@dataset}
                          api_token_raw={@api_token_raw}
                          scope_prefix={@scope_prefix}
                          picker_browse={@picker_browse}
                          doc_key={@doc_key || "#{@dataset}:#{@doc_type}:#{@root_slug}"}
                          paper_rev={@doc_type == "paper" && @paper_rev}
                          document_rev={@doc_type != "paper" && @document_rev}
                          container_id={@id}
                          container_kind="tabs"
                          container_row_id={row["id"]}
                        />
                      <% {:block, child} -> %>
                        <.paper_block_fields
                          block={child}
                          dataset={@dataset}
                          api_token_raw={@api_token_raw}
                          scope_prefix={@scope_prefix}
                          picker_browse={@picker_browse}
                          doc_type={@doc_type}
                          paper_rev={@paper_rev}
                          document_rev={@document_rev}
                          root_slug={@root_slug}
                          doc_key={@doc_key}
                          canvas_enabled={@canvas_enabled}
                          paper_links={@paper_links}
                          tree_identity_safe={@tree_identity_safe}
                          table_editor_target_ids={@table_editor_target_ids}
                          canvas_retained={@canvas_retained}
                          master_render={@master_render}
                        />
                    <% end %>
                  <% end %>
                </div>
              </section>
            </div>
            <details
              id={"paper-tabs-controls-" <> @id}
              class="bp-paper-contextual-controls bp-paper-contextual-controls--tabs"
              phx-mounted={JS.ignore_attributes("open")}
            >
              <summary class="bp-paper-contextual-toggle"><%= gettext("Configure tabs") %></summary>
              <div class="bp-paper-contextual-panel">
                <form
                  id={"tabs-form-" <> @id}
                  class="bp-paper-edit-form"
                  phx-submit="paper-edit-block"
                  phx-change="paper-block-autosave"
                  phx-debounce="500"
                >
                  <input type="hidden" name="block_id" value={@id} />
                  <input type="hidden" name="panel-count" value={length(editable_tab_rows(@block))} />
                  <input type="hidden" name="panel-new-row-id" value={Blocks.new_block_id()} />
                  <input type="hidden" name="panel-new-child-id" value={Blocks.new_block_id()} />
                  <fieldset :for={{row, index} <- Enum.with_index(editable_tab_rows(@block))}
                            class="bp-paper-edit-form">
                    <legend><%= gettext("Panel %{n}", n: index + 1) %></legend>
                    <input type="hidden" name={"panel-#{index}-id"} value={row["id"]} />
                    <label class="bp-paper-edit-fieldlabel">
                      <%= gettext("Label") %>
                      <input
                        type="text"
                        name={"panel-#{index}-label"}
                        value={row["label"] || ""}
                        class="bp-paper-edit-text"
                      />
                    </label>
                    <button
                      type="submit"
                      name="panel-action"
                      value={"up:" <> row["id"]}
                      disabled={index == 0}
                      class="btn btn-ghost btn-sm"
                    ><%= gettext("Move up") %></button>
                    <button
                      type="submit"
                      name="panel-action"
                      value={"down:" <> row["id"]}
                      disabled={index == length(editable_tab_rows(@block)) - 1}
                      class="btn btn-ghost btn-sm"
                    ><%= gettext("Move down") %></button>
                    <button
                      type="submit"
                      name="panel-action"
                      value={"remove:" <> row["id"]}
                      class="btn btn-destructive btn-sm"
                    ><%= gettext("Remove panel") %></button>
                    <button
                      :if={empty_tab_body?(row)}
                      type="submit"
                      name="panel-action"
                      value={"add-body:" <> row["id"]}
                      class="btn btn-ghost btn-sm"
                    ><%= gettext("Add paragraph") %></button>
                  </fieldset>
                  <button type="submit" name="panel-action" value="add" class="btn btn-ghost btn-sm">
                    <%= gettext("Add panel") %>
                  </button>
                </form>
              </div>
            </details>
          <% else %>
            <div class="bp-paper-contextual-preview" data-test-id="paper-tabs-preview">
              <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article, paper_links: @paper_links}))) %>
            </div>
            <p class="bp-paper-edit-readonly">
              <%= gettext("Panel identities or body data need repair before editing; original content is preserved.") %>
            </p>
          <% end %>
        </div>
      <% "steps" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-steps-editor">
          <%= if not editable_steps?(@block) do %>
            <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article, paper_links: @paper_links}))) %>
            <p class="bp-paper-edit-readonly"><%= gettext("Step identities need repair before editing; original content is preserved.") %></p>
          <% else %>
          <ol class="bp-steps">
            <li :for={{row, index} <- Enum.with_index(editable_step_rows(@block))} class="bp-steps__step" data-step-row-id={row["id"]}>
              <%!-- The step title edits where the reader paints it: a field of the
                   steps form (wave 2 of task-bbfdcf4c80b8300d). An untitled step
                   paints no title, as in the reader, until the field is focused. --%>
              <div
                class="bp-steps__title"
                data-paper-inline-copy-empty={step_title_text(row) == "" && "true"}
              ><textarea
                  id={step_title_dom_id(@id, row["id"])}
                  form={"steps-form-" <> @id}
                  name={"step-#{index}-title"}
                  rows="1"
                  class="bp-paper-inline-text bp-paper-inline-copy"
                  aria-label={gettext("Step %{n} title", n: index + 1)}
                  placeholder={gettext("Step title")}
                  phx-debounce="500"
                  phx-hook="BarkparkPaperAutoSize"
                ><%= step_title_text(row) %></textarea></div>
              <div class="bp-steps__body">
                <%= for segment <- step_body_segments(row, @canvas_enabled) do %>
                  <%= case segment do %>
                    <% {:run, run_blocks, ordinal} -> %>
                      <.canvas_run
                        slug={PaperCanvas.steps_run_slug(@root_slug, @id, row["id"])}
                        run_blocks={run_blocks} run_ordinal={ordinal}
                        dataset={@dataset} api_token_raw={@api_token_raw}
                        scope_prefix={@scope_prefix} picker_browse={@picker_browse}
                        doc_key={@doc_key || "#{@dataset}:#{@doc_type}:#{@root_slug}"}
                        paper_rev={@doc_type == "paper" && @paper_rev}
                        document_rev={@doc_type != "paper" && @document_rev}
                        container_id={@id} container_kind="steps" container_row_id={row["id"]}
                      />
                    <% {:block, child} -> %>
                      <.paper_block_fields
                        block={child} dataset={@dataset} api_token_raw={@api_token_raw}
                        scope_prefix={@scope_prefix} picker_browse={@picker_browse}
                        doc_type={@doc_type} paper_rev={@paper_rev} document_rev={@document_rev}
                        root_slug={@root_slug} doc_key={@doc_key}
                        canvas_enabled={@canvas_enabled} paper_links={@paper_links}
                        tree_identity_safe={@tree_identity_safe}
                        table_editor_target_ids={@table_editor_target_ids}
                        canvas_retained={@canvas_retained}
                        master_render={@master_render}
                      />
                  <% end %>
                <% end %>
              </div>
            </li>
          </ol>
          <details id={"paper-steps-controls-" <> @id} class="bp-paper-contextual-controls bp-paper-contextual-controls--steps"
                   phx-mounted={JS.ignore_attributes("open")}>
            <summary class="bp-paper-contextual-toggle"><%= gettext("Configure steps") %></summary>
            <div class="bp-paper-contextual-panel">
              <form id={"steps-form-" <> @id} class="bp-paper-edit-form"
                    phx-submit="paper-edit-block" phx-change="paper-block-autosave" phx-debounce="500">
                <input type="hidden" name="block_id" value={@id} />
                <input type="hidden" name="step-count" value={length(editable_step_rows(@block))} />
                <input type="hidden" name="step-new-row-id" value={Blocks.new_block_id()} />
                <input type="hidden" name="step-new-child-id" value={Blocks.new_block_id()} />
                <fieldset :for={{row, index} <- Enum.with_index(editable_step_rows(@block))}>
                  <legend><%= gettext("Step %{n}", n: index + 1) %></legend>
                  <input type="hidden" name={"step-#{index}-id"} value={row["id"]} />
                  <button type="button" class="btn btn-ghost btn-sm"
                          phx-click={contextual_panel_focus(step_title_dom_id(@id, row["id"]))}
                          aria-controls={step_title_dom_id(@id, row["id"])}
                  ><%= if step_title_text(row) == "", do: gettext("Add title"), else: gettext("Edit title") %></button>
                  <button type="submit" name="step-action" value={"up:" <> row["id"]}
                          disabled={index == 0} class="btn btn-ghost btn-sm"><%= gettext("Move up") %></button>
                  <button type="submit" name="step-action" value={"down:" <> row["id"]}
                          disabled={index == length(editable_step_rows(@block)) - 1}
                          class="btn btn-ghost btn-sm"><%= gettext("Move down") %></button>
                  <button type="submit" name="step-action" value={"remove:" <> row["id"]}
                          class="btn btn-destructive btn-sm"><%= gettext("Remove step") %></button>
                  <button :if={empty_step_body?(row)}
                          type="submit" name="step-action" value={"add-body:" <> row["id"]}
                          class="btn btn-ghost btn-sm"><%= gettext("Add paragraph") %></button>
                </fieldset>
                <button type="submit" name="step-action" value="add" class="btn btn-ghost btn-sm"><%= gettext("Add step") %></button>
              </form>
            </div>
          </details>
          <% end %>
        </div>
      <% "expandable" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-expandable-editor">
          <form
            id={"expandable-summary-form-" <> @id}
            class="bp-paper-edit-form"
            hidden
            phx-submit="paper-edit-block"
            phx-change="paper-block-autosave"
            phx-debounce="500"
          >
            <input type="hidden" name="block_id" value={@id} />
          </form>
          <details
            id={"paper-expandable-disclosure-" <> @id}
            class="bp-expandable bp-paper-contextual-preview"
            open={Map.get(@block, "open") == true}
            phx-mounted={JS.ignore_attributes("open")}
            data-test-id="paper-expandable-preview"
          >
            <summary>
              <textarea
                id={"expandable-summary-" <> @id}
                name="summary"
                form={"expandable-summary-form-" <> @id}
                rows="1"
                class="bp-paper-inline-text"
                aria-label={gettext("Expandable title")}
                placeholder={gettext("Add a section title…")}
                phx-hook="BarkparkPaperAutoSize"
              ><%= Map.get(@block, "summary", "") %></textarea>
            </summary>
            <div class="bp-expandable__body" data-test-id="paper-expandable-children">
              <%= if @canvas_enabled do %>
                <%= for segment <- @expandable_segments do %>
                  <%= case segment do %>
                    <% {:run, run_blocks, ordinal} -> %>
                      <.canvas_run
                        slug={PaperCanvas.expandable_run_slug(@root_slug, @id)}
                        run_blocks={run_blocks}
                        run_ordinal={ordinal}
                        dataset={@dataset}
                        api_token_raw={@api_token_raw}
                        scope_prefix={@scope_prefix}
                        picker_browse={@picker_browse}
                        doc_key={@doc_key || "#{@dataset}:#{@doc_type}:#{@root_slug}"}
                        paper_rev={@doc_type == "paper" && @paper_rev}
                        document_rev={@doc_type != "paper" && @document_rev}
                        container_id={@id}
                      />
                    <% {:block, child} -> %>
                      <div
                        data-nested-block-id={Map.get(child, "id")}
                        data-block-type={Map.get(child, "type")}
                      >
                        <span class="bp-paper-edit-kind"><%= Map.get(child, "type") %></span>
                        <.paper_block_fields
                          block={child}
                          dataset={@dataset}
                          api_token_raw={@api_token_raw}
                          scope_prefix={@scope_prefix}
                          picker_browse={@picker_browse}
                          doc_type={@doc_type}
                          paper_rev={@paper_rev}
                          document_rev={@document_rev}
                          root_slug={@root_slug}
                          doc_key={@doc_key}
                          canvas_enabled={@canvas_enabled}
                          paper_links={@paper_links}
                          tree_identity_safe={@tree_identity_safe}
                          table_editor_target_ids={@table_editor_target_ids}
                          canvas_retained={@canvas_retained}
                          master_render={@master_render}
                        />
                      </div>
                  <% end %>
                <% end %>
              <% else %>
                <div
                  :for={child <- Blocks.container_children(@block)}
                  data-nested-block-id={Map.get(child, "id")}
                  data-block-type={Map.get(child, "type")}
                >
                  <span class="bp-paper-edit-kind"><%= Map.get(child, "type") %></span>
                  <.paper_block_fields
                    block={child}
                    dataset={@dataset}
                    api_token_raw={@api_token_raw}
                    scope_prefix={@scope_prefix}
                    picker_browse={@picker_browse}
                    doc_type={@doc_type}
                    paper_rev={@paper_rev}
                    document_rev={@document_rev}
                    root_slug={@root_slug}
                    doc_key={@doc_key}
                    canvas_enabled={false}
                    paper_links={@paper_links}
                    tree_identity_safe={@tree_identity_safe}
                    table_editor_target_ids={@table_editor_target_ids}
                    canvas_retained={@canvas_retained}
                    master_render={@master_render}
                  />
                </div>
              <% end %>
            </div>
          </details>
          <details id={"paper-expandable-controls-" <> @id} class="bp-paper-contextual-controls"
                   phx-mounted={JS.ignore_attributes("open")}>
            <summary class="bp-paper-contextual-toggle"><%= gettext("Configure expandable") %></summary>
            <div class="bp-paper-contextual-panel">
              <form
                id={"expandable-form-" <> @id}
                class="bp-paper-edit-form"
                phx-submit="paper-edit-block"
                phx-change="paper-block-autosave"
                phx-debounce="500"
              >
                <input type="hidden" name="block_id" value={@id} />
                <label class="bp-paper-edit-fieldlabel">
                  <%= gettext("Summary") %>
                  <input type="text" name="summary" class="bp-paper-edit-text"
                         value={Map.get(@block, "summary", "")} />
                </label>
                <label class="bp-paper-edit-check">
                  <input type="hidden" name="open" value="false" />
                  <input type="checkbox" name="open" value="true" checked={Map.get(@block, "open") == true} />
                  <%= gettext("Open by default") %>
                </label>
              </form>
            </div>
          </details>
        </div>
      <% "gauge-list" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-gauge-list-contextual-editor">
          <div class="bp-paper-contextual-preview" data-test-id="paper-gauge-list-preview"
               {TechnicalBlockEditor.painted_copy_attrs(@block, @id)}>
            <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article}))) %>
          </div>
          <details id={"gauge-list-controls-" <> @id}
                   class="bp-paper-contextual-controls bp-paper-contextual-controls--gauge-list"
                   phx-mounted={JS.ignore_attributes("open")}>
            <summary class="bp-paper-contextual-toggle"><%= gettext("Configure gauge list") %></summary>
            <div class="bp-paper-contextual-panel">
              <form id={"gauge-list-form-" <> @id} class="bp-paper-edit-form"
                    phx-submit="paper-edit-block" phx-change="paper-block-autosave"
                    phx-debounce="500" data-test-id="paper-gauge-list-editor">
                <input type="hidden" name="block_id" value={@id} />
                <label class="bp-paper-edit-fieldlabel" for={"gauge-title-" <> @id}><%= gettext("Title") %></label>
                <input id={"gauge-title-" <> @id} type="text" name="title"
                       class="bp-paper-edit-text" value={Blocks.form_value(Map.get(@block, "title"))} />
                <label class="bp-paper-edit-fieldlabel" for={"gauge-mode-" <> @id}><%= gettext("Mode") %></label>
                <select id={"gauge-mode-" <> @id} name="mode" class="bp-paper-edit-text">
                  <option value="share" selected={Blocks.gauge_list_mode(@block) == "share"}><%= gettext("Shares") %></option>
                  <option value="count" selected={Blocks.gauge_list_mode(@block) == "count"}><%= gettext("Counts from snapshot") %></option>
                </select>
                <%= if Blocks.gauge_list_mode(@block) == "share" do %>
                  <label class="bp-paper-edit-fieldlabel" for={"gauge-max-" <> @id}><%= gettext("Maximum") %></label>
                  <input id={"gauge-max-" <> @id} type="text" inputmode="decimal" name="max"
                         class="bp-paper-edit-text" value={Blocks.form_value(Map.get(@block, "max"))}
                         placeholder={gettext("Automatic: sum of values")} />
                  <%= if is_nil(Map.get(@block, "rows")) or
                         (is_list(Map.get(@block, "rows")) and Enum.all?(@block["rows"], &is_map/1)) do %>
                  <input type="hidden" name="gauge-count" value={length(Blocks.gauge_list_rows(@block))} />
                  <fieldset :for={{row, index} <- Enum.with_index(Blocks.gauge_list_rows(@block))}
                            class="bp-paper-edit-form" data-test-id="paper-gauge-list-row">
                    <legend><%= gettext("Gauge %{n}", n: index + 1) %></legend>
                      <label class="bp-paper-edit-fieldlabel" for={"gauge-#{index}-label-#{@id}"}><%= gettext("Label") %></label>
                      <input id={"gauge-#{index}-label-#{@id}"} type="text" name={"gauge-#{index}-label"}
                             class="bp-paper-edit-text" value={Blocks.form_value(Map.get(row, "label"))} />
                      <label class="bp-paper-edit-fieldlabel" for={"gauge-#{index}-value-#{@id}"}><%= gettext("Value") %></label>
                      <input id={"gauge-#{index}-value-#{@id}"} type="text" inputmode="decimal"
                             name={"gauge-#{index}-value"} class="bp-paper-edit-text"
                             value={Blocks.form_value(Map.get(row, "value"))} />
                      <label class="bp-paper-edit-fieldlabel" for={"gauge-#{index}-note-#{@id}"}><%= gettext("Note") %></label>
                      <input id={"gauge-#{index}-note-#{@id}"} type="text" name={"gauge-#{index}-note"}
                             class="bp-paper-edit-text" value={Blocks.form_value(Map.get(row, "note"))} />
                    <div class="bp-paper-edit-actions">
                      <button type="submit" name="gauge-action" value={"up:#{index}"}
                              class="btn btn-ghost btn-sm" disabled={index == 0}><%= gettext("Move up") %></button>
                      <button type="submit" name="gauge-action" value={"down:#{index}"}
                              class="btn btn-ghost btn-sm"
                              disabled={index == length(Blocks.gauge_list_rows(@block)) - 1}><%= gettext("Move down") %></button>
                      <button type="submit" name="gauge-action" value={"remove:#{index}"}
                              class="btn btn-destructive btn-sm"><%= gettext("Remove gauge") %></button>
                    </div>
                  </fieldset>
                  <button type="submit" name="gauge-action" value="add" class="btn btn-ghost btn-sm"><%= gettext("Add gauge") %></button>
                  <% else %>
                    <p class="bp-paper-edit-readonly">
                      <%= gettext("Row data has a legacy shape; title, mode and maximum remain editable. Original rows are preserved.") %>
                    </p>
                  <% end %>
                <% else %>
                  <label class="bp-paper-edit-fieldlabel" for={"gauge-group-" <> @id}><%= gettext("Group by") %></label>
                  <input id={"gauge-group-" <> @id} type="text" name="groupBy"
                         class="bp-paper-edit-text" list={"gauge-groups-" <> @id}
                         value={Blocks.gauge_list_group_by(@block)} />
                  <datalist id={"gauge-groups-" <> @id}>
                    <option :for={group <- ["worker", "phase", "status", "priority", "epic"]} value={group}></option>
                  </datalist>
                  <p class="bp-paper-edit-readonly"><%= gettext("Snapshot data is preserved; grouping changes how it is displayed.") %></p>
                <% end %>
              </form>
            </div>
          </details>
        </div>
      <% "bar-chart" -> %>
        <div class="bp-paper-contextual-editor" data-test-id="paper-bar-chart-contextual-editor">
          <div class="bp-paper-contextual-preview" data-test-id="paper-bar-chart-preview"
               {TechnicalBlockEditor.painted_copy_attrs(@block, @id)}>
            <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article}))) %>
          </div>
          <details id={"paper-chart-controls-" <> @id} class="bp-paper-contextual-controls"
                   phx-mounted={JS.ignore_attributes("open")}>
            <summary class="bp-paper-contextual-toggle"><%= gettext("Configure bar chart") %></summary>
            <div class="bp-paper-contextual-panel">
              <form
                id={"bar-chart-form-" <> @id}
                class="bp-paper-edit-form"
                phx-submit="paper-edit-block"
                phx-change="paper-block-autosave"
                phx-debounce="500"
                data-test-id="paper-bar-chart-editor"
              >
          <input type="hidden" name="block_id" value={@id} />
          <input type="hidden" name="bar-count" value={length(Map.get(@block, "bars", []))} />
          <label class="bp-paper-edit-fieldlabel">
            <%= gettext("Maximum") %>
            <input type="number" name="max" class="bp-paper-edit-text" step="any"
                   value={Blocks.contextual_optional_value(@block, "max")} />
          </label>
          <label class="bp-paper-edit-check">
            <input type="hidden" name="values" value="false" />
            <input type="checkbox" name="values" value="true" checked={Blocks.strict_boolean_field?(@block, "values")} />
            <%= gettext("Show values") %>
          </label>
          <div :for={{bar, index} <- Enum.with_index(Map.get(@block, "bars", []))}
               class="bp-paper-edit-form" data-test-id="paper-bar-chart-row" data-bar-index={index}>
            <label class="bp-paper-edit-fieldlabel">
              <%= gettext("Label") %>
              <input type="text" name={"bar-#{index}-label"} class="bp-paper-edit-text"
                     value={Map.get(bar, "label", "")} />
            </label>
            <label class="bp-paper-edit-fieldlabel">
              <%= gettext("Value") %>
              <input type="number" name={"bar-#{index}-value"} class="bp-paper-edit-text" step="any"
                     value={Map.get(bar, "value", 0)} />
            </label>
            <button type="submit" name="bar-action" value={"remove:#{index}"}
                    class="btn btn-destructive btn-sm" data-test-id="paper-bar-chart-remove">
              <%= gettext("Remove bar") %>
            </button>
          </div>
                <button type="submit" name="bar-action" value="add" class="btn btn-ghost btn-sm"
                        data-test-id="paper-bar-chart-add"><%= gettext("Add bar") %></button>
              </form>
            </div>
          </details>
        </div>
      <% "divider" -> %>
        <p class="bp-paper-edit-readonly">{gettext("— divider —")}</p>

      <%!-- field-* LEAF blocks (P2.1). Each renders a labelled native control
            inside a stable phx-update="ignore" wrapper mounted with the
            BarkparkFieldBlockBridge hook. The hook reads data-field-type to
            coerce the value, builds a patch-block op carrying {value:…}, and
            pushes it through the same `paper-op` pipeline the rich-text WC uses.
            phx-update="ignore" keeps LiveView from re-stamping the control's
            value mid-edit (server owns the model; no echo). --%>
      <% t when t in ["field-string", "field-slug"] -> %>
        <div phx-update="ignore" id={"paper-fld-" <> @id} phx-hook="BarkparkFieldBlockBridge"
             data-block-id={@id} data-field-type={@type} data-field-name={Map.get(@block, "fieldName")} class="bp-paper-edit-field">
          <label class="bp-paper-edit-fieldlabel"><%= Map.get(@block, "label", "") %></label>
          <input type="text" class="bp-paper-edit-text" value={Map.get(@block, "value", "")}
                 data-test-id={"paper-field-" <> @type} />
        </div>

      <% "field-text" -> %>
        <div phx-update="ignore" id={"paper-fld-" <> @id} phx-hook="BarkparkFieldBlockBridge"
             data-block-id={@id} data-field-type={@type} data-field-name={Map.get(@block, "fieldName")} class="bp-paper-edit-field">
          <label class="bp-paper-edit-fieldlabel"><%= Map.get(@block, "label", "") %></label>
          <textarea class="bp-paper-edit-textarea" rows={Map.get(@block, "rows") || 3}
                    data-test-id="paper-field-field-text"><%= Map.get(@block, "value", "") %></textarea>
        </div>

      <% "field-boolean" -> %>
        <div phx-update="ignore" id={"paper-fld-" <> @id} phx-hook="BarkparkFieldBlockBridge"
             data-block-id={@id} data-field-type={@type} data-field-name={Map.get(@block, "fieldName")} class="bp-paper-edit-field">
          <label class="bp-paper-edit-fieldlabel"><%= Map.get(@block, "label", "") %></label>
          <input type="checkbox" checked={Map.get(@block, "value") == true}
                 data-test-id="paper-field-field-boolean" />
        </div>

      <% "field-select" -> %>
        <div phx-update="ignore" id={"paper-fld-" <> @id} phx-hook="BarkparkFieldBlockBridge"
             data-block-id={@id} data-field-type={@type} data-field-name={Map.get(@block, "fieldName")} class="bp-paper-edit-field">
          <label class="bp-paper-edit-fieldlabel"><%= Map.get(@block, "label", "") %></label>
          <select class="form-input" data-test-id="paper-field-field-select">
            <option :for={o <- Map.get(@block, "options", [])}
                    value={Map.get(o, "value")}
                    selected={Map.get(o, "value") == Map.get(@block, "value")}>
              <%= Map.get(o, "label", Map.get(o, "value", "")) %>
            </option>
          </select>
        </div>

      <% "field-datetime" -> %>
        <div phx-update="ignore" id={"paper-fld-" <> @id} phx-hook="BarkparkFieldBlockBridge"
             data-block-id={@id} data-field-type={@type} data-field-name={Map.get(@block, "fieldName")} class="bp-paper-edit-field">
          <label class="bp-paper-edit-fieldlabel"><%= Map.get(@block, "label", "") %></label>
          <input type="datetime-local" class="form-input" value={Map.get(@block, "value", "")}
                 data-test-id="paper-field-field-datetime" />
        </div>

      <% "field-color" -> %>
        <div phx-update="ignore" id={"paper-fld-" <> @id} phx-hook="BarkparkFieldBlockBridge"
             data-block-id={@id} data-field-type={@type} data-field-name={Map.get(@block, "fieldName")} class="bp-paper-edit-field">
          <label class="bp-paper-edit-fieldlabel"><%= Map.get(@block, "label", "") %></label>
          <input type="color" value={Map.get(@block, "value", "#000000")}
                 data-test-id="paper-field-field-color"
                 style="width:36px;height:36px;border:1px solid var(--input);border-radius:6px;cursor:pointer;background:transparent;" />
        </div>

      <% "field-number" -> %>
        <form
          id={"field-number-form-" <> @id}
          class="bp-paper-edit-form bp-paper-edit-field"
          phx-update="ignore"
          phx-change="paper-edit-block"
          phx-submit="paper-edit-block"
          data-test-id="paper-field-number-editor"
        >
          <input type="hidden" name="block_id" value={@id} />
          <label class="bp-paper-edit-fieldlabel" for={"field-number-label-" <> @id}><%= gettext("Label") %></label>
          <input id={"field-number-label-" <> @id} type="text" name="label"
                 class="bp-paper-edit-text" value={Blocks.form_value(Map.get(@block, "label"))} />
          <label class="bp-paper-edit-fieldlabel" for={"field-number-value-" <> @id}><%= gettext("Value") %></label>
          <input
            id={"field-number-value-" <> @id}
            type="number"
            name="value"
            class="bp-paper-edit-text"
            value={Blocks.form_value(Map.get(@block, "value"))}
            step="any"
            aria-describedby={"field-number-hint-" <> @id}
            data-test-id="paper-field-field-number"
          />
          <label class="bp-paper-edit-fieldlabel" for={"field-number-min-" <> @id}><%= gettext("Minimum") %></label>
          <input id={"field-number-min-" <> @id} type="number" name="min"
                 class="bp-paper-edit-text" step="any"
                 value={Blocks.form_value(Map.get(@block, "min"))} />
          <label class="bp-paper-edit-fieldlabel" for={"field-number-max-" <> @id}><%= gettext("Maximum") %></label>
          <input id={"field-number-max-" <> @id} type="number" name="max"
                 class="bp-paper-edit-text" step="any"
                 value={Blocks.form_value(Map.get(@block, "max"))} />
          <label class="bp-paper-edit-fieldlabel" for={"field-number-step-" <> @id}><%= gettext("Step") %></label>
          <input id={"field-number-step-" <> @id} type="number" name="step"
                 class="bp-paper-edit-text" min="0" step="any"
                 value={Blocks.form_value(Map.get(@block, "step"))} />
          <label class="bp-paper-edit-fieldlabel" for={"field-number-unit-" <> @id}><%= gettext("Unit") %></label>
          <input id={"field-number-unit-" <> @id} type="text" name="unit"
                 class="bp-paper-edit-text" value={Blocks.form_value(Map.get(@block, "unit"))} />
          <small id={"field-number-hint-" <> @id} class="bp-paper-edit-kind">
            <%= case Blocks.form_value(Map.get(@block, "unit")) do
              "" -> gettext("Enter a valid number.")
              unit -> gettext("Enter a valid number in %{unit}.", unit: unit)
            end %>
          </small>
          <button type="submit" class="btn btn-primary btn-sm"><%= gettext("Save number field") %></button>
        </form>

      <%!-- field-reference / field-image PICKER blocks (P2.2). The Edit control
            is an existing picker Web Component (bp-reference-picker /
            bp-media-picker) rather than a native control. Each WC owns its own
            search / select / clear UX and emits a bubbling `bp-change`
            CustomEvent({detail:{value}}) on selection — the SAME event the
            classic field_inputs.ex renderer relies on. BarkparkFieldBlockBridge
            (root.html.heex) listens for that `bp-change` (in addition to native
            input/change) and pushes a {op:"patch-block",id,patch:{value}} op
            through the same `paper-op` pipeline. The reference WC reads its
            refType + dataset from inline block attrs; the media WC reads the
            raw bearer token from data-token (empty disables upload, browse +
            select still work). value is a plain string in both cases. --%>
      <% "field-reference" -> %>
        <div phx-update="ignore" id={"paper-fld-" <> @id} phx-hook="BarkparkFieldBlockBridge"
             data-block-id={@id} data-field-type={@type} data-field-name={Map.get(@block, "fieldName")} class="bp-paper-edit-field">
          <label class="bp-paper-edit-fieldlabel"><%= Map.get(@block, "label", "") %></label>
          <%= if @picker_browse do %>
            <%!-- A bound block carries the stored value verbatim, and a reference
                  is stored as {"_ref": id}: an HTML attribute cannot hold a map
                  (the LiveView crashed on Beta, task-a6f50ddb9201e7b1), and the
                  picker wants the bare id, as Classic passes it. --%>
            <bp-reference-picker
              value={FieldInputs.reference_id(Map.get(@block, "value", ""))}
              ref-type={Map.get(@block, "refType", "")}
              dataset={Map.get(@block, "dataset", @dataset)}
              scope-prefix={@scope_prefix}
              data-strings={BarkparkWeb.StudioLocale.component_strings(:reference)}
              data-test-id="paper-field-field-reference"
            ></bp-reference-picker>
          <% else %>
            <output class="bp-paper-picker-current" data-test-id="paper-picker-current">
              {FieldInputs.reference_id(Map.get(@block, "value", ""))}
            </output>
          <% end %>
        </div>

      <% "field-image" -> %>
        <div phx-update="ignore" id={"paper-fld-" <> @id} phx-hook="BarkparkFieldBlockBridge"
             data-block-id={@id} data-field-type={@type} data-field-name={Map.get(@block, "fieldName")} class="bp-paper-edit-field">
          <label class="bp-paper-edit-fieldlabel"><%= Map.get(@block, "label", "") %></label>
          <%= if @picker_browse do %>
            <bp-media-picker
              data-strings={BarkparkWeb.StudioLocale.component_strings(:media)}
              value={FieldInputs.image_form_value(Map.get(@block, "value", ""))}
              dataset={Map.get(@block, "dataset", @dataset)}
              scope-prefix={@scope_prefix}
              data-token={@api_token_raw}
              hotspot={get_in(@block, [:__picker, :hotspot])}
              alt={get_in(@block, [:__picker, :alt])}
              data-test-id="paper-field-field-image"
            ></bp-media-picker>
          <% else %>
            <output class="bp-paper-picker-current" data-test-id="paper-picker-current">
              {FieldInputs.image_form_value(Map.get(@block, "value", ""))}
            </output>
          <% end %>
        </div>

      <% "video" -> %>
        <form
          id={"video-form-" <> @id}
          class="bp-paper-edit-form"
          phx-submit="paper-edit-block"
          phx-change="paper-block-autosave"
          phx-debounce="500"
          data-test-id="paper-video-editor"
        >
          <input type="hidden" name="block_id" value={@id} />
          <input type="hidden" name="caption-count" value={length(Blocks.video_captions(@block))} />
          <label class="bp-paper-edit-fieldlabel" for={"video-src-" <> @id}><%= gettext("Video source") %></label>
          <input
            id={"video-src-" <> @id}
            type="text"
            name="src"
            class="bp-paper-edit-text"
            value={Blocks.form_value(Map.get(@block, "src"))}
            placeholder={gettext("/media/video.mp4 or https://…")}
            data-test-id="paper-field-video-src"
          />
          <label class="bp-paper-edit-fieldlabel" for={"video-poster-" <> @id}><%= gettext("Poster image") %></label>
          <input
            id={"video-poster-" <> @id}
            type="text"
            name="poster"
            class="bp-paper-edit-text"
            value={Blocks.form_value(Map.get(@block, "poster"))}
            placeholder={gettext("Optional poster URL")}
            data-test-id="paper-field-video-poster"
          />
          <label class="bp-paper-edit-check">
            <input type="checkbox" name="loop" value="true" checked={Map.get(@block, "loop") == true} />
            <%= gettext("Loop playback") %>
          </label>

          <fieldset
            :for={{caption, index} <- Enum.with_index(Blocks.video_captions(@block))}
            class="bp-paper-edit-form"
            data-test-id="paper-video-caption-row"
            data-caption-index={index}
          >
            <legend><%= gettext("Caption track %{n}", n: index + 1) %></legend>
            <div :if={is_map(caption)} class="bp-paper-edit-form">
              <label class="bp-paper-edit-fieldlabel" for={"video-caption-lang-#{@id}-#{index}"}>
                <%= gettext("Language") %>
              </label>
              <input
                id={"video-caption-lang-#{@id}-#{index}"}
                type="text"
                name={"caption-#{index}-lang"}
                class="bp-paper-edit-text"
                value={Blocks.form_value(Blocks.video_caption_value(caption, "lang"))}
                placeholder="en"
              />
              <label class="bp-paper-edit-fieldlabel" for={"video-caption-src-#{@id}-#{index}"}>
                <%= gettext("Caption file") %>
              </label>
              <input
                id={"video-caption-src-#{@id}-#{index}"}
                type="text"
                name={"caption-#{index}-src"}
                class="bp-paper-edit-text"
                value={Blocks.form_value(Blocks.video_caption_value(caption, "src"))}
                placeholder="/captions/en.vtt"
              />
            </div>
            <p :if={!is_map(caption)} class="bp-paper-edit-readonly">
              <%= gettext("This legacy caption entry is retained until removed.") %>
            </p>
            <button
              type="submit"
              name="caption-action"
              value={"remove:#{index}"}
              class="btn btn-destructive btn-sm"
              data-test-id="paper-video-caption-remove"
            ><%= gettext("Remove caption track") %></button>
          </fieldset>

          <button
            type="submit"
            name="caption-action"
            value="add"
            class="btn btn-ghost btn-sm"
            data-test-id="paper-video-caption-add"
          ><%= gettext("Add caption track") %></button>
        </form>

      <%!-- IMAGE content blocks (t13, pd-doctrine rule 1). The seeded locked
            `role: "featured"` image (Content.Papers.Template) is a `type:"image"`
            block with NO src — a canvas run BOUNDARY, so it renders through THIS
            per-block path on both the flag-ON canvas and the classic editor.
            Bind the SAME bp-media-picker the field-image picker uses; the bridge
            (data-field-type="image") patches the block's `src`/`alt` from the
            WC's parsed meta (a plain URL — never the JSON asset-ref blob the
            field path stores in `value`). Empty src → the WC's dashed add-card
            (restyled evergreen for the featured block via root.html.heex) IS the
            affordance; a chosen asset patches src and the public /papers render
            picks it up (compose.ex `image` clause). --%>
      <% "image" -> %>
        <div phx-update="ignore" id={"paper-fld-" <> @id} phx-hook="BarkparkFieldBlockBridge"
             data-block-id={@id} data-field-type="image" data-block-role={image_block_role(@block)} class="bp-paper-edit-field">
          <label class="bp-paper-edit-fieldlabel">
            <%= if image_block_role(@block) == "featured", do: gettext("Featured image"), else: gettext("Image") %>
          </label>
          <%= if @picker_browse do %>
            <bp-media-picker
              data-strings={BarkparkWeb.StudioLocale.component_strings(:media)}
              value={image_block_src(@block)}
              dataset={@dataset}
              scope-prefix={@scope_prefix}
              data-token={@api_token_raw}
              data-test-id="paper-block-image-picker"
            ></bp-media-picker>
          <% else %>
            <output class="bp-paper-picker-current" data-test-id="paper-picker-current">
              {image_block_src(@block)}
            </output>
          <% end %>
        </div>

      <%!-- v2 COMPOSITE field blocks (P2.3). composite / arrayOf / codelist /
            localizedText render as a nested PaperFieldBlock LiveComponent —
            NOT inside phx-update="ignore". These controls emit server-bound
            phx-change / phx-click into their own form (targeting @myself);
            the component recomputes its value and sends a {:paper_op, …}
            message that handle_info routes through the canonical paper_op/2
            pipeline. The component is idempotent on update/2 + updates its own
            value local-first, so the server echo never clobbers an in-flight
            edit or steals input focus. --%>
      <% t when t in ["composite", "arrayOf", "codelist", "localizedText"] -> %>
        <.live_component
          module={BarkparkWeb.Studio.PaperFieldBlock}
          id={"paper-fb-" <> @id}
          block={@block}
          if_rev={if(@doc_type == "paper", do: @paper_rev, else: @document_rev)}
        />

      <% "master-ref" -> %>
        <%!-- Linked master instance (task-59f078a2fd248698): the master's
              current (or pinned) content, rendered by the reader's own
              producer from the per-read render map — never stored in this
              paper. Here, not in `edit_block`, so a nested instance gets it
              too (task-59be65118320fa0e item 2). --%>
        <div
          class="bp-paper-surface bp-paper-master-ref-preview"
          data-test-id="paper-master-ref-preview"
          data-master-ref-id={Map.get(@block, "id")}
        >
          {raw(Render.render_block(@block, %{style: :article, masters: @master_render}))}
        </div>
        <p class="bp-paper-edit-readonly" data-test-id="paper-master-ref-note">
          <%= if linked_pinned?(@block) do %>
            <%= gettext("Pinned to a published version of the master — readers see exactly this. Unpin to follow the master, or Detach to edit it here.") %>
          <% else %>
            <%= gettext("Linked master — it shows the master's content. Edit the master, or Detach to edit it here.") %>
          <% end %>
        </p>
      <% _ -> %>
        <%!-- Genuinely-unhandled types are read-only in the MVP (view/delete/reorder).
             `table` (editable-table) and `action` (editable-action, the CTA button) are
             now canvas-eligible and render inside the run, so they no longer reach this
             per-block fallback. Edit still paints what the reader paints (chat rows,
             recorded transcripts): leaving the words out made Edit drop authored text
             the reader shows (r2b click-to-edit census). --%>
        <div class="bp-paper-contextual-preview" data-test-id="paper-readonly-preview">
          <%= raw(Render.render_block(@block, BarkparkWeb.StudioLocale.pd_opts(%{style: :article}))) %>
        </div>
        <p class="bp-paper-edit-readonly">
          <%= gettext("%{type} blocks are not editable yet (view/delete/reorder only).", type: @type) %>
        </p>
    <% end %>
    """
  end

  # A linked master instance pinned to a revision (task-59f078a2fd248698).
  defp linked_pinned?(block), do: Barkpark.PortableDoc.MasterRef.version(block) != nil

  defp editable_step_rows(%{"steps" => rows}) when is_list(rows),
    do: Enum.filter(rows, &(is_map(&1) and is_binary(&1["id"]) and &1["id"] != ""))

  defp editable_step_rows(_block), do: []

  defp editable_steps?(%{"steps" => rows} = block) when is_list(rows) do
    editable = editable_step_rows(block)
    ids = Enum.map(editable, & &1["id"])

    length(editable) == length(rows) and length(Enum.uniq(ids)) == length(ids) and
      Enum.all?(editable, &(is_nil(&1["title"]) or is_binary(&1["title"])))
  end

  defp editable_steps?(block), do: Map.get(block, "steps") == nil

  defp editable_section?(%{"blocks" => blocks} = block, true) when is_list(blocks) do
    (is_nil(block["title"]) or is_binary(block["title"])) and valid_nested_blocks?(blocks)
  end

  defp editable_section?(_block, _tree_identity_safe), do: false

  defp terminal_editor_state(block, true) do
    with {:ok, %{children: children} = state} <- Blocks.terminal_form_state(block),
         true <- valid_nested_blocks?(children) do
      {:ok, state}
    else
      _ -> {:error, :unsafe_terminal}
    end
  end

  defp terminal_editor_state(_block, _tree_identity_safe), do: {:error, :unsafe_terminal}

  defp step_title_text(%{"title" => title}) when is_binary(title), do: title
  defp step_title_text(_row), do: ""

  defp step_title_dom_id(block_id, row_id) do
    "step-title-" <> Base.url_encode64("#{block_id}\u0000#{row_id}", padding: false)
  end

  defp terminal_segments(children, true),
    do: children |> PaperCanvas.partition_runs() |> PaperCanvas.with_run_ordinals()

  defp terminal_segments(children, false), do: Enum.map(children, &{:block, &1})

  defp section_frame_attributes(block) do
    case SectionLayout.frame_class(block) do
      nil -> %{}
      class -> %{class: class}
    end
  end

  defp editable_columns?(%{"columns" => columns}, true) when is_list(columns) do
    Enum.all?(columns, &(is_list(&1) and valid_nested_blocks?(&1)))
  end

  defp editable_columns?(_block, _tree_identity_safe), do: false

  defp column_track_remove_reason(columns, column_index) do
    case Blocks.column_track_removal(columns, column_index) do
      :ok ->
        nil

      {:error, {:minimum_column_count, 1}} ->
        gettext("At least one column is required.")

      {:error, {:column_not_rightmost, ^column_index}} ->
        gettext("Only the last column can be removed, so open drafts keep their column index.")

      {:error, {:locked_block, _id, "remove-column"}} ->
        gettext("Locked content must be removed before this column.")

      {:error, {:column_not_empty, ^column_index}} ->
        gettext("Remove this column's children first.")

      {:error, _reason} ->
        gettext("This column cannot be removed.")
    end
  end

  defp column_track_remove_reason_id(block_id, column_index) do
    encoded_id = Base.url_encode64(block_id, padding: false)
    "column-#{encoded_id}-#{column_index}-remove-reason"
  end

  defp section_renderable?(%{"blocks" => blocks} = block) when is_list(blocks),
    do: is_nil(block["title"]) or is_binary(block["title"])

  defp section_renderable?(_block), do: false

  defp valid_nested_blocks?(blocks) do
    ids = Enum.map(blocks, fn child -> if is_map(child), do: child["id"] end)

    Enum.all?(ids, &(is_binary(&1) and String.trim(&1) != "")) and
      length(ids) == length(Enum.uniq(ids))
  end

  defp section_segments(%{"id" => id, "blocks" => blocks}, true, retained, root_slug),
    do:
      blocks
      |> PaperCanvas.partition_runs(PaperCanvas.retained_ids(retained, root_slug, {:section, id}))
      |> PaperCanvas.with_run_ordinals()

  defp section_segments(%{"blocks" => blocks}, false, _retained, _root_slug),
    do: Enum.map(blocks, &{:block, &1})

  defp column_segments(blocks, index, %{"id" => id}, true, retained, root_slug),
    do:
      blocks
      |> PaperCanvas.partition_runs(
        PaperCanvas.retained_ids(retained, root_slug, {:columns, id, index})
      )
      |> PaperCanvas.with_run_ordinals()

  defp column_segments(blocks, _index, _block, false, _retained, _root_slug),
    do: Enum.map(blocks, &{:block, &1})

  defp empty_step_body?(%{"children" => children}) when is_list(children), do: children == []
  defp empty_step_body?(%{"children" => children}) when children not in [nil, false], do: false
  defp empty_step_body?(row), do: Map.get(row, "blocks") in [nil, []]

  defp step_body_segments(row, canvas_enabled) do
    children = Blocks.container_children(Map.put(row, "type", "expandable"))

    if canvas_enabled,
      do: children |> PaperCanvas.partition_runs() |> PaperCanvas.with_run_ordinals(),
      else: Enum.map(Enum.filter(children, &is_map/1), &{:block, &1})
  end

  defp editable_tab_rows(%{"tabs" => rows}) when is_list(rows),
    do: Enum.filter(rows, &(is_map(&1) and is_binary(&1["id"]) and String.trim(&1["id"]) != ""))

  defp editable_tab_rows(_block), do: []

  defp editable_tabs?(%{"tabs" => rows} = block) when is_list(rows) do
    editable = editable_tab_rows(block)
    ids = Enum.map(editable, & &1["id"])

    length(editable) == length(rows) and length(Enum.uniq(ids)) == length(ids) and
      Enum.all?(editable, fn row ->
        (is_nil(row["label"]) or is_binary(row["label"])) and
          (not Map.has_key?(row, "blocks") or is_nil(row["blocks"]) or
             (is_list(row["blocks"]) and Enum.all?(row["blocks"], &is_map/1)))
      end)
  end

  defp editable_tabs?(block), do: Map.get(block, "tabs") == nil

  defp tab_label(%{"label" => label}, index) when is_binary(label) do
    if String.trim(label) == "", do: gettext("Tab %{n}", n: index + 1), else: label
  end

  defp tab_label(_row, index), do: gettext("Tab %{n}", n: index + 1)

  defp empty_tab_body?(row), do: Map.get(row, "blocks") in [nil, []]

  defp tab_body_segments(row, canvas_enabled) do
    blocks = if is_list(row["blocks"]), do: row["blocks"], else: []

    if canvas_enabled,
      do: blocks |> PaperCanvas.partition_runs() |> PaperCanvas.with_run_ordinals(),
      else: Enum.map(Enum.filter(blocks, &is_map/1), &{:block, &1})
  end

  defp editable_form_question_rows(%{"questions" => questions}) when is_list(questions),
    do: Enum.filter(questions, &is_map/1)

  defp editable_form_question_rows(_block), do: []

  defp editable_form_questions?(block) do
    kind = Map.get(block, "kind")
    questions = Map.get(block, "questions")

    (is_nil(kind) or is_binary(kind)) and
      (is_nil(questions) or
         (is_list(questions) and editable_form_question_list?(questions)))
  end

  defp editable_form_question_list?(questions) do
    ids = Enum.map(questions, fn question -> if is_map(question), do: question["id"] end)

    Enum.all?(questions, &editable_form_question?/1) and
      length(ids) == length(Enum.uniq(ids))
  end

  defp editable_form_question?(%{"id" => id} = question)
       when is_binary(id) do
    String.trim(id) != "" and
      Enum.all?(~w(prompt type rationale recommendation), fn key ->
        not Map.has_key?(question, key) or is_nil(question[key]) or is_binary(question[key])
      end) and editable_form_question_active_data?(question)
  end

  defp editable_form_question?(_question), do: false

  defp editable_form_question_active_data?(question) do
    case form_question_type(question) do
      type when type in ["single", "multi"] ->
        options = Map.get(question, "options")
        is_nil(options) or (is_list(options) and Enum.all?(options, &is_binary/1))

      "scale" ->
        case Map.fetch(question, "scale") do
          :error ->
            true

          {:ok, scale} when is_map(scale) ->
            Enum.all?(~w(min max), &valid_form_scale_bound?(scale, &1))

          {:ok, _malformed} ->
            false
        end

      _ ->
        true
    end
  end

  defp valid_form_scale_bound?(scale, key) do
    case Map.get(scale, key) do
      nil -> true
      value when is_integer(value) -> true
      value when is_binary(value) -> Regex.match?(~r/^[+-]?\d+$/, value)
      _ -> false
    end
  end

  defp form_kind(%{"kind" => kind}) when is_binary(kind), do: kind
  defp form_kind(%{"kind" => nil}), do: "grill"
  defp form_kind(%{"type" => "questionnaire"}), do: "questionnaire"
  defp form_kind(_block), do: "grill"

  defp form_kind_options(block),
    do: Enum.uniq([form_kind(block), "grill", "questionnaire"])

  defp card_tone_options(current) do
    preserve_card_option(
      [
        {"", "Default"},
        {"info", "Info"},
        {"ok", "OK"},
        {"warn", "Warning"},
        {"danger", "Danger"}
      ],
      current
    )
  end

  defp card_priority_options(current) do
    preserve_card_option([{"primary", "Primary"}, {"secondary", "Secondary"}], current)
  end

  defp action_preview_empty?(state),
    do: String.trim(state.label) == "" and String.trim(state.href) == ""

  defp preserve_card_option(options, current) do
    if Enum.any?(options, fn {value, _label} -> value == current end) do
      options
    else
      [{current, current <> " (current)"} | options]
    end
  end

  defp form_kind_label("grill"), do: gettext("Form")
  defp form_kind_label("questionnaire"), do: gettext("Questionnaire")
  defp form_kind_label(kind), do: kind

  defp form_question_type(%{"type" => type}) when is_binary(type), do: type
  defp form_question_type(_question), do: "text"

  defp form_question_type_options(question),
    do: Enum.uniq([form_question_type(question) | ~w(text yesno single multi scale)])

  defp form_question_type_label("text"), do: gettext("Text")
  defp form_question_type_label("yesno"), do: gettext("Yes / no")
  defp form_question_type_label("single"), do: gettext("Single choice")
  defp form_question_type_label("multi"), do: gettext("Multiple choice")
  defp form_question_type_label("scale"), do: gettext("Scale")
  defp form_question_type_label(type), do: type

  defp form_question_text(question, key) do
    case Map.get(question, key) do
      value when is_binary(value) -> value
      _ -> ""
    end
  end

  defp form_question_options(question) do
    case Map.get(question, "options") do
      options when is_list(options) -> options
      _ -> []
    end
  end

  defp form_scale_bound(question, key) do
    case get_in(question, ["scale", key]) do
      value when is_integer(value) or is_binary(value) -> value
      _ -> if(key == "min", do: 1, else: 5)
    end
  end

  defp editable_figure_child?(%{"child" => %{"id" => id}}) when is_binary(id),
    do: String.trim(id) != ""

  defp editable_figure_child?(_block), do: false

  defp image_figure_child?(%{"child" => %{"id" => id, "type" => "image"}})
       when is_binary(id),
       do: String.trim(id) != ""

  defp image_figure_child?(_block), do: false

  defp figure_editor_frame_style(block) do
    overflow = if image_figure_child?(block), do: "visible", else: "auto"

    "margin:var(--bp-air-figure, 1.6rem) 0 0;" <>
      "margin-inline:var(--bp-evidence-pull, 0px);" <>
      "width:var(--bp-evidence-width, 100%);" <>
      "box-sizing:border-box;overflow-x:#{overflow}"
  end

  # Article images opt into the reader lightbox through this exact marker. In
  # Edit the image itself is already one keyboard/pointer picker trigger, so
  # retaining the marker would let the global lightbox enhancer introduce a
  # second interactive control inside it. Keep the canonical reader-produced
  # image bytes and geometry; suppress only the competing behavior marker.
  defp figure_image_editor_html(child, paper_links, picker_browse) do
    html = Render.render_block(child, %{style: :article, paper_links: paper_links})

    if picker_browse do
      String.replace(html, ~s( data-bp-lightboxable="true"), "")
    else
      html
    end
  end

  defp figure_image_trigger_label(child) do
    case Map.get(child, "alt") do
      "" -> gettext("Replace figure image")
      alt when is_binary(alt) -> gettext("Replace figure image: %{alt}", alt: alt)
      _ -> gettext("Replace figure image")
    end
  end

  defp figure_caption_value(block) do
    case Map.get(block, "caption") do
      caption when is_binary(caption) -> caption
      nil -> ""
      caption when is_number(caption) or is_atom(caption) -> to_string(caption)
      _ -> ""
    end
  end

  defp figure_child_segment(%{"child" => child}, true) do
    [child]
    |> PaperCanvas.partition_runs()
    |> PaperCanvas.with_run_ordinals()
    |> List.first()
  end

  defp figure_child_segment(%{"child" => child}, false), do: {:block, child}

  # Tolerant readers for the image block's `src` / `role` (t13). A raw-API
  # paper can carry a non-string in either key; the reader side degrades
  # (compose.ex stringish → skip), so the editor must too — a hostile map here
  # would raise Phoenix.HTML.Safe in the render and take the whole pane down.
  defp image_block_src(block) do
    case Map.get(block, "src") do
      src when is_binary(src) -> if(String.trim(src) == "", do: "", else: src)
      _ -> ""
    end
  end

  defp image_block_role(block) do
    case Map.get(block, "role") do
      role when is_binary(role) -> role
      _ -> nil
    end
  end

  # Apply the current schema to the render copy only. A free block keeps its own options.
  defp with_field_controls(%{"type" => "field-select"} = block, %{select_options: options}) do
    value = beta_form_visible_string(block["value"])
    choices = for o <- options, do: %{"value" => o.value, "label" => o.label}

    # Without a matching option the browser silently displays the first choice.
    choices =
      if Enum.any?(options, &(&1.value == value)) do
        choices
      else
        label = if value == "", do: gettext("Select…"), else: value
        [%{"value" => value, "label" => label} | choices]
      end

    Map.merge(block, %{"value" => value, "options" => choices})
  end

  defp with_field_controls(block, %{picker: %{} = flags}) when is_map(block),
    do: Map.put(block, :__picker, flags)

  defp with_field_controls(block, _descriptor), do: block

  # A callout tone's name in the Studio language; the stored value stays the
  # English word, and English reads it unchanged.
  defp tone_word("info"), do: pgettext("callout tone", "info")
  defp tone_word("success"), do: pgettext("callout tone", "success")
  defp tone_word("warning"), do: pgettext("callout tone", "warning")
  defp tone_word("danger"), do: pgettext("callout tone", "danger")
  defp tone_word("neutral"), do: pgettext("callout tone", "neutral")
  defp tone_word(other), do: other
end
