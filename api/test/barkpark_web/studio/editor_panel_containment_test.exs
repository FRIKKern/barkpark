defmodule BarkparkWeb.Studio.EditorPanelContainmentTest do
  @moduledoc """
  studio-space-priority-desk spd-b10 — the `.editor-panel` containment tripwire.

  ## Why this file is a TRIPWIRE and not a regression guard (charter D41)

  spd-s1 made `.editor-panel` a query container (`container-type: inline-size`).
  The review feared a classic CSS trap (charter D33): `container-type` computes
  to `contain: layout style inline-size`, and LAYOUT containment makes an element
  a containing block for its `position: fixed` descendants — they would stop
  resolving against the viewport and start being clipped by the panel's
  `overflow: hidden` box.

  **That mechanism was MEASURED FALSE in Blink.** A browser A/B of the pre-s1
  rule against the merged rule, on a faithful reproduction of the real DOM chain,
  found a fixed modal byte-identical in both (rect x0 w1440 h900 in each; the
  backdrop still hit-testable 180px outside the panel; the card still centred on
  the VIEWPORT, not the panel). The harness provably *can* see the effect: two
  positive controls on the same element in the same run — `contain: layout` and
  `transform: translateZ(0)` — both promoted the modal to the panel box
  (x240 w1200). Sweeping `container-type` across inline-size / size / normal left
  the fixed modal at x0 w1440 in all three while an injected `@container` rule DID
  apply, proving the query container was live. Chrome deliberately does not treat
  `container-type`'s layout containment as establishing a containing block for
  fixed descendants.

  So the panic was unfounded — but the measurement named the REAL hazard, which
  is what this file pins:

    1. **Inventory tripwire.** The set of `position: fixed` surfaces that
       genuinely render *inside* an `.editor-panel` root is small and known.
       Everything else either portals to `document.body` or is a SIBLING of the
       panel inside `.pane-layout`. If a future slice adds another one, the
       verdict "containment is harmless here" silently stops being audited —
       so a new one fails this test until it is classified.

    2. **Containing-block trigger ban.** `contain:`, `transform:`, `filter:`,
       `will-change:`, `backdrop-filter:` and `perspective:` DO establish a
       containing block for fixed descendants in *every* engine — `transform`
       was one of the two positive controls above. This is not hypothetical:
       spd-s5 adds collapse/expand motion in this same wave, and a transform
       landed on `.editor-panel` instead of an inner wrapper would recreate the
       exact bug this task proved absent.

  ## Why the checks are TEXT-based

  ExUnit has no layout engine. CI can never *observe* a containing block; it can
  only observe the source facts that would create one. So this file reads the
  layout + component SOURCE and asserts over it. What would change the verdict is
  a real browser measurement (the one above), not a bigger ExUnit assertion.

  ## Why the sheet carve-out stays

  `.editor-panel.sheet-editor { container-type: normal; }` is retained even
  though D33's mechanism is measured-false in Blink: CSS Contain 2
  §layout-containment reads the other way, so WebKit/Gecko may yet do what D33
  assumed, and the Sheets right-click menu is the one surface that is
  server-rendered *inside* the panel with viewport coordinates. It is cheap
  cross-engine insurance. Do not "clean it up" — and do not "fix" it either.

  ## What the census reads (spd-b10f)

  A census that skips a source certifies safety it never checked, so the four
  places a `position: fixed` can enter the Studio are all read here:
  `root.html.heex`, inline `style=` in the studio `.ex`/`.heex` sources, shipped
  `priv/static/assets/*.js`, and `assets/paper-editor/src/styles.css` — the last
  of which spd-b10 named as its own gap in #4471 and this slice closed.

  This slice READS `root.html.heex`; it never edits it (file-disjoint from spd-s4).
  """
  use ExUnit.Case, async: true

  @moduletag :studio_containment

  @root Path.expand("../../../lib/barkpark_web/layouts/root.html.heex", __DIR__)

  # The editor SHELL stylesheet the root layout links. edit-on-the-link lifted it
  # out of that layout's inline <style> so the public paper reader can link the
  # same bytes; for this census it is still root-layout CSS, so `root_css/0`
  # reads the two together and the inventory below is unchanged.
  @root_shell_css Path.expand(
                    "../../../priv/static/assets/bp-paper-editor-shell.css",
                    __DIR__
                  )
  @root_media_picker_css Path.expand(
                           "../../../priv/static/assets/bp-media-picker.css",
                           __DIR__
                         )
  @lib Path.expand("../../../lib/barkpark_web", __DIR__)
  @static_js Path.expand("../../../priv/static/assets", __DIR__)

  # The paper editor's own stylesheet — spd-b10 shipped the census WITHOUT it and
  # said so (spd-b10f closes that gap). It is a fourth source of `position: fixed`
  # and the most dangerous one: the `<bp-paper-editor>` custom element mounts
  # INSIDE the `studio-paper-editor` `.editor-panel` root, so anything this sheet
  # positions that does not portal renders under a panel. Build, then sync, put it at
  # `priv/static/assets/bp-paper-editor.css` (index.js `ensureStyles/0` links it),
  # which the `*.js` glob below never sees — the SOURCE is the honest census input.
  @paper_editor_css Path.expand("../../../assets/paper-editor/src/styles.css", __DIR__)
  defp paper_editor_css, do: Barkpark.Test.PaperEditorCSS.authored_css!()

  # The BUILT sheet (spd-census-built-paper-editor-css). `assets/paper-editor`'s
  # `npm run build` bundles `src/styles.css` into `dist/bp-paper-editor.css`, and
  # `npm run sync:barkpark:write` copies it to `priv/static/assets/`. That copy is
  # COMMITTED — it, not the source above, is the byte stream `ensureStyles/0`
  # links into the page. It escaped every census this file runs: the source
  # census reads `src/styles.css`, and the artifact census globs
  # `priv/static/assets/*.js` only. So a hand-edit here, or a build that no
  # longer matches its source, could add a `position: fixed` surface under the
  # paper `.editor-panel` root with every guard green.
  #
  # One equality assertion closes both holes: built-only selector (hand-edit /
  # rebuilt-from-edited-source-without-committing-the-source) AND source-only
  # selector (stale build), because a set equality fails in either direction.
  @paper_editor_built_css Path.expand("../../../priv/static/assets/bp-paper-editor.css", __DIR__)

  # The SIX `.editor-panel` roots (charter D42 — D29 listed only five).
  # A seventh root means the inventory below has to be re-audited, so the set is
  # pinned rather than merely counted.
  #
  # Each root is pinned by {file, ANCHOR, description} — a distinguishing token
  # on the root's own source line — deliberately NOT by line number. Line
  # numbers were the first draft and they are a false tripwire: spd-s4 is a
  # file-disjoint sibling of this slice that nonetheless shifts every root in
  # `components.ex` by ~12 lines (it inserts a comment block above the pane
  # loop), which reddened this test on merge while nothing about the containment
  # audit had actually changed. An anchor moves only when the root itself is
  # rewritten — which IS the event worth failing on.
  @panel_roots [
    {"live/studio/studio_live/components.ex", ~s(data-test-id="studio-paper-editor"),
     "paper editor"},
    {"live/studio/studio_live/components.ex", "media-explorer-panel", "media explorer"},
    {"live/studio/studio_live/components.ex", ~s(data-test-id="studio-doc-beta-editor"),
     "beta doc editor"},
    {"components/studio_components/editor.ex", ~s(<div class="editor-panel"),
     "classic field editor"},
    {"live/studio/graph_view.ex", "graph-editor", "graph view"},
    {"live/studio/sheet_grid.ex", "sheet-editor", "sheet grid"}
  ]

  # Every selector in root.html.heex whose rule block declares `position: fixed`,
  # with its placement relative to the panel roots above.
  #
  #   :under_panel     — renders as a DESCENDANT of an `.editor-panel` root.
  #                      This is the set containment would affect. Audit additions.
  #   :body_portal     — JS moves the node to `document.body` before showing it.
  #   :layout_sibling  — server-rendered inside `.pane-layout` but AFTER
  #                      `</.studio_editor_shell>` (components.ex:913), so it is
  #                      a sibling of the panel, never a descendant.
  @fixed_css_inventory %{
    # bp-asset-explorer.js:184 / :241-247 build these INSIDE the custom element,
    # which mounts at components.ex:797 (media-explorer-panel) — under a panel.
    ".bp-ae-toast" => :under_panel,
    ".bp-ae-modal" => :under_panel,
    # sheet_grid.ex:3030, a sibling of the grid-wrap inside the sheet panel
    # (sheet_grid.ex:2478) — the one surface the carve-out insures.
    ".sheet-context-menu" => :under_panel,
    # paper_editor.ex renders this inside each block, hence inside the Paper
    # panel in Studio (and main on the public reader). At <=720px it becomes
    # a viewport-bottom strip; the editor reserves footer space for it. It is
    # deliberately NOT classified as a portal. Desktop stays an absolute rail.
    ".bp-paper-edit-toolbar" => :under_panel,
    ".bp-slash-menu" => :body_portal,
    # block-handle.js `_openMenu/0` appends `.bp-block-menu` to `document.body`
    # (task-be754bd628311c5f); the shell sheet styles it fixed.
    ".bp-block-menu" => :body_portal,
    ".bp-paper-format" => :body_portal,
    ".bp-paper-context-menu" => :body_portal,
    # canvas/link-preview.js appends the shared hover card to document.body.
    ".bp-link-preview" => :body_portal,
    # canvas/link-preview.js's pill (contract 1.14.0, a block-cards host): appended to
    # document.body by `_buildPill/0`, removed by `destroy/0`; never inside the panel.
    ".bp-link-pill" => :body_portal,
    ".bp-ab-overlay" => :body_portal,
    ".bp-bulk-action-bar" => :layout_sibling,
    ".image-picker-overlay" => :layout_sibling,
    ".image-picker" => :layout_sibling,
    ".history-modal" => :layout_sibling,
    ".delete-modal" => :layout_sibling,
    # spd-w5f — the schema-action confirm scrim. It used to carry `position:
    # fixed` in an inline `style=` (it was the third @inline_fixed_inventory
    # entry below); hoisting it to a root.html.heex rule moved it from that
    # census into this one, same placement either way. components.ex renders
    # ConfirmModal AFTER `</.studio_editor_shell>`, so it is a SIBLING of the
    # panel, never a descendant.
    ".bp-modal-overlay" => :layout_sibling,
    ".profile-modal" => :layout_sibling,
    # spd-w19 — `#bp-press-answer`, the press-answer live region. Rendered in
    # root.html.heex as a DIRECT SIBLING of `{@inner_content}`, i.e. outside the
    # LiveView root entirely (that placement is the point: inside the root
    # morphdom can patch the node mid-announce and the announcement is dropped).
    # It can therefore never sit under an `.editor-panel`, and it carries
    # `pointer-events: none` so it never eats a press either.
    ".bp-press-answer" => :layout_sibling
  }

  # Every selector in the paper-editor stylesheet whose rule block declares
  # `position: fixed`, with the same placement vocabulary as above. The default
  # placement for anything added here is :under_panel — the element mounts inside
  # the paper `.editor-panel` root — so a new surface earns :body_portal only when
  # its builder is shown to append to `document.body`.
  @paper_editor_fixed_inventory %{
    # wikilink-menu.js:117-120 names the node `.bp-wikilink-menu` and immediately
    # `document.body.appendChild(el)`s it — portalled out of the panel before it
    # is ever shown, so no containing block the panel grows can reach it.
    ".bp-wikilink-menu" => :body_portal,
    # block-handle.js `_openMenu/0` builds `.bp-block-menu` and
    # `document.body.appendChild(menu)`s it before placing it (task-be754bd628311c5f:
    # fixed and clamped to the viewport so a phone can reach it); `_closeMenu/0`
    # removes it. It is never shown inside the panel.
    ".bp-block-menu" => :body_portal,
    # canvas/inline-object.js `InlineObjectDialog._build/1` builds the inline
    # object field dialog and `document.body.append(el)`s it before it is shown
    # (task-85fee859cf3bfef6); `close/1` removes it. Never inside the panel.
    ".bp-inline-object-dialog" => :body_portal,
    # canvas/inline-object.js `InlineObjectBar._build/0` builds the selected
    # atom's Edit/Remove bar and `document.body.appendChild(el)`s it before it is
    # shown (task-8c509718bc320d1d); `destroy/0` removes it. Never inside the panel.
    ".bp-inline-object-bar" => :body_portal,
    # canvas/link-preview.js `_buildPill/0` (contract 1.14.0, a block-cards host) builds
    # Sanity's annotation pill and appends it to document.body; `destroy/0` removes it.
    ".bp-link-pill" => :body_portal,
    # The canvas owns this notice and appends it to itself. Its viewport/caret
    # coordinates rely on the same panel containing-block ban as the toolbar;
    # it is not a body portal. Scroll/resize dismiss it before its anchor moves.
    "[data-bp-paste-notice]" => :under_panel
  }

  # Server-rendered INLINE `position: fixed` (style="…"), by file, with the
  # occurrence count. A new inline fixed surface bumps a count and fails here.
  @inline_fixed_inventory %{
    # cell_menu_style/1 — viewport coords from clientX/clientY, re-clamped by the
    # JS hook. UNDER a panel root; the carve-out exists for exactly this.
    "live/studio/sheet_grid.ex" => 1,
    # The desk image field's "Edit hotspot and crop" layer (`.dk.dk-crop-layer`).
    # The rule is drawn with the field, but bp-desk-image.js appends the layer
    # itself to `document.body`, so no panel containing block can reach it.
    "live/studio/desk/image_parts.ex" => 1,
    # ConnectorsLive is its own full-page route (router.ex:1259) — it renders no
    # `.pane-layout` and no `.editor-panel`, so containment cannot reach it.
    "live/studio/connectors_live.ex" => 2,
    # The Cmd/Ctrl+K session palette overlay. ChatLive is its own full-page
    # route (router.ex "/chat" and "/chat/:session_id") and renders NEITHER
    # `.pane-layout` NOR `.editor-panel` — grep both in chat_live.ex for zero
    # hits — so, exactly like connectors_live.ex above, no panel containing
    # block can reach it and the D33 carve-out does not apply. The overlay is a
    # full-viewport scrim (inset: 0) that must cover the whole page, which is
    # why it is fixed rather than absolute.
    "live/studio/chat_live.ex" => 1,
    # The desk's Inspect layer (`.dk-inspect-layer`): fixed over the whole
    # window below 600 px, and where the browser has no anchor positioning
    # (`@supports not`). EditorHost draws it as the first child of the edit
    # pane's `.dk-edit-body`, a SIBLING of the Studio shell that holds the
    # `.editor-panel`, never under it, so no panel containing block reaches it.
    "live/studio/desk/style.ex" => 2,
    # The desk's delete and unpublish dialogs (`DocDialog.frame/1`): the dim
    # layer and the card, fixed over the whole window. EditorHost draws them
    # in the edit pane's `.dk-edit-body`, a SIBLING of the Studio shell that
    # holds the `.editor-panel`, never under it, as the Inspect layer above.
    "live/studio/desk/doc_dialog.ex" => 2,
    # The desk navbar's phone drawer (`NavDrawer`, `.nav-drawer`): a modal
    # `<dialog>` fixed to the window's left edge. It is drawn in the Studio
    # top bar (studio.html.heex), never under an `.editor-panel`, and a modal
    # dialog sits in the top layer, which no containing block reaches.
    "live/studio/desk/nav_drawer_style.ex" => 1,
    # The desk's toast stack (`Desk.Toasts`, `.dk-toasts`): fixed to the
    # window's bottom right. DeskLive draws it at the top of its own markup,
    # never under an `.editor-panel`, and it is a manual popover, so it sits
    # in the top layer, which no containing block reaches.
    "live/studio/desk/toasts.ex" => 1,
    # The explicit publish-review confirmation modal (`PublishReview.modal/1`):
    # full-viewport scrim (position: fixed; inset: 0) rendered as a top-level
    # overlay sibling outside `.editor-panel`, like ConfirmModal / DocDialog.
    "live/studio/publish_review.ex" => 1
  }

  # Shipped studio JS that emits `position: fixed` from script. Each MUST portal
  # to document.body — that is what makes its floating surface immune to any
  # containing block the panel might grow. bp-large-form.js: the "Not saved"
  # message for a form too large to send, `document.body.append(notice)`.
  @portaling_js ~w(
    bp-paper-editor.bundle.js
    bp-overflow-menu.js
    bp-media-picker.js
    bp-desk.js
    bp-paper-find-bar.js
    bp-paper-export.js
    bp-large-form.js
  )

  # A file that portals through its anchor's own document (`doc` is
  # `anchor.ownerDocument`, so its jsdom host tests can run it) names the
  # exact call. bp-desk.js: the desk's hover tip, `#bp-desk-tip`.
  @portal_calls %{"bp-desk.js" => "doc.body.appendChild(tip)"}

  # Properties that establish a containing block for `position: fixed`
  # descendants in EVERY engine (unlike container-type — see @moduledoc).
  @containing_block_triggers ~w(contain transform filter will-change backdrop-filter perspective)

  # ── The INVERSE census (spd-w5, charter D80) ─────────────────────────────
  #
  # Everything above this line inventories `position: fixed` PRESENT. That is
  # one direction only, and D80 is the bug it structurally cannot see: a
  # backdrop-shaped class that has LOST its positioning entirely. `.modal-backdrop`
  # was emitted by `studio_components/editor_fields.ex` with NO rule anywhere in
  # `api/` — it computed `position: static; display: block`, and since
  # `components.ex` renders it as a SIBLING of the editor shell inside
  # `.pane-layout` (`display: flex`) it became an in-flow flex ITEM of the pane
  # row. Measured live at viewport 1280: the row went from
  # [strip 44, list 260, editor-panel 976] to
  # [strip 44, list 230.4, editor-panel 560, modal-backdrop 445.6] — the panel
  # crushed onto its own 560px floor, `rowOverflow: 0`, no console error, two
  # clicks from a normal document. No gate in this repo could have caught it.
  #
  # So: every backdrop-shaped class a Studio component emits must resolve to a
  # NON-STATIC position — by a `root.html.heex` rule, or by an inline `style=`
  # on the emitting element itself. Which of the two is a classification, not a
  # free choice: an unclassified backdrop fails until someone looks at it.
  #
  #   :css_rule     — a `root.html.heex` rule declares its position.
  #   :inline_style — the emitting element carries `position:` in `style="…"`.
  #                   (That is also why `@inline_fixed_inventory` counts it.)
  @backdrop_class_inventory %{
    # editor_fields.ex secondary_picker_modal/1 — the D80 subject. Absolute, not
    # fixed, per D52: `.pane-layout`/`.studio-shell`/`body` are all unpositioned,
    # so it resolves against the initial containing block and stays out of
    # @fixed_css_inventory, which this slice does not own.
    "modal-backdrop" => :css_rule,
    # modals.ex image picker — `position: fixed; inset: 0`, :layout_sibling above.
    "image-picker-overlay" => :css_rule,
    # confirm_modal.ex — `.bp-modal-overlay` is a root.html.heex rule as of
    # spd-w5f (`position: fixed; inset: 0; z-index: 51`, scrim ink from
    # `--bp-scrim-hsl`). It USED to be the one :inline_style entry here, and
    # that is exactly why the inline reader's own control below is now a
    # synthetic source rather than this class: a control that reads a real file
    # dies with the file's next cleanup, and a dead control is a green with no
    # subject.
    "bp-modal-overlay" => :css_rule,
    # desk/doc_dialog.ex frame/1: the dim layer behind the desk's delete and
    # unpublish dialogs. Its position is on the element itself, because its
    # stylesheet is drawn with the dialog, not in root.html.heex.
    "dk-dialog-backdrop" => :inline_style
  }

  # What counts as "backdrop-shaped": a class token whose name says it exists to
  # cover something. Deliberately name-based — a scrim is named like a scrim, and
  # ExUnit has no layout engine to recognise one any other way (see @moduledoc).
  @backdrop_name_shapes ~w(backdrop overlay scrim)

  # The Studio root layout's CSS is three files since edit-on-the-link: the
  # remaining inline <style>, the editor shell stylesheet and the shared media
  # picker stylesheet it links. The census is over what the Studio page LOADS,
  # so it reads all three rather than losing fixed overlays when CSS is moved.
  defp root_css do
    [@root, @root_shell_css, @root_media_picker_css]
    |> Enum.map_join("\n", &Barkpark.RawFile.read!/1)
  end

  # Strip CSS comments so prose about `position: fixed` is never censused.
  defp decommented(css), do: Regex.replace(~r|/\*.*?\*/|s, css, "")

  # ── Every rule that can style an `.editor-panel` ELEMENT (spd-b17) ────────
  #
  # spd-b10 extracted ONE block with `Regex.run(~r/\n\s*\.editor-panel\s*\{…/)`
  # and banned the containing-block triggers inside it. Two shapes escaped that,
  # both mutation-proven on origin/main (8→16 tests, 0 failures with a real bug
  # in the file):
  #
  #   * `html[data-width-bucket="narrow"] .editor-panel { transform: … }` — the
  #     regex allows only whitespace before `.editor-panel`, so every prefixed
  #     selector was invisible. This desk is bucket-driven, so it is the single
  #     most likely shape for future motion work.
  #   * a SECOND bare `.editor-panel { … }` after the canonical one — `Regex.run`
  #     returns the first match only, so anything later was never inspected.
  #
  # So the ban now runs over EVERY rule whose selector list names `.editor-panel`
  # as its SUBJECT — bare, prefixed by any ancestor, in a comma list, and inside
  # `@media`/`@container` bodies — while the non-vacuity guard stays pinned to the
  # canonical spd-s1 container rule so its message keeps meaning what it says.
  @panel_class "editor-panel"

  # The sources whose CSS can style the panel, with how to reach the CSS in each.
  defp panel_css_sources, do: [{@root, :heex}, {@root_shell_css, :css}]

  # A .heex is not a stylesheet: its <script> bodies and EEx are full of braces
  # that would derail a brace scanner. Keep only the `<style>` bodies, blanking
  # everything else CHARACTER-wise but keeping every newline, so a reported line
  # number is the real line number in the real file.
  defp css_text(text, :css), do: text

  defp css_text(text, :heex) do
    # Line-based on purpose: the CSS below carries PROSE about the layout's
    # `<style>` blocks (four mentions inside comments), so a parity split on the
    # tag text scrambles which side of the sheet is CSS. The real tags sit alone
    # on their own line; a mention never does. Each line maps to exactly one
    # output line, so a reported line number is the real file's line number.
    text
    |> String.split("\n")
    |> Enum.map_reduce(false, fn line, inside ->
      trimmed = String.trim(line)

      cond do
        Regex.match?(~r/^<style[^>]*>$/, trimmed) -> {"", true}
        trimmed == "</style>" -> {"", false}
        inside -> {line, true}
        true -> {"", false}
      end
    end)
    |> elem(0)
    |> Enum.join("\n")
  end

  # `decommented/1` DELETES the newlines inside a block comment, which would
  # shift every line number this scanner reports (a plant at 1975 was named as
  # 1480). This one keeps the comment's newlines and drops only its text.
  defp decommented_keeping_lines(css) do
    Regex.replace(~r|/\*.*?\*/|s, css, fn match ->
      String.duplicate("\n", length(String.split(match, "\n")) - 1)
    end)
  end

  # Every style rule in a stylesheet as {selector, block, line}. Brace-matched,
  # so a rule nested in an `@media`/`@container` body is returned under its OWN
  # selector and the at-rule prelude itself is never mistaken for one.
  defp css_rules(css) do
    css
    |> decommented_keeping_lines()
    |> String.graphemes()
    |> Enum.reduce({"", 1, [], []}, fn ch, {buf, line, stack, rules} ->
      line = if ch == "\n", do: line + 1, else: line

      case ch do
        "{" ->
          {"", line, [{collapse_ws(buf), line} | stack], rules}

        "}" ->
          case stack do
            [{prelude, at_line} | rest] ->
              rules =
                if String.starts_with?(prelude, "@"),
                  do: rules,
                  else: [{prelude, buf, at_line} | rules]

              {"", line, rest, rules}

            [] ->
              {"", line, [], rules}
          end

        _ ->
          {buf <> ch, line, stack, rules}
      end
    end)
    |> elem(3)
    |> Enum.reverse()
  end

  # Collapse every functional pseudo-class ARGUMENT away — `:has(> .editor-panel)`
  # names the panel without the rule styling one, and `:not(.sheet-editor)` must
  # not eat the compound it hangs off.
  defp strip_functional_args(sel) do
    stripped = Regex.replace(~r/\([^()]*\)/, sel, "()")
    if stripped == sel, do: sel, else: strip_functional_args(stripped)
  end

  # A rule styles the panel when the SUBJECT (rightmost compound) of any selector
  # in its list carries the `.editor-panel` class token. `.editor-panel-main` is a
  # different class and must not match; `.editor-panel .editor-body` styles the
  # BODY, not the panel.
  defp targets_panel?(selector) do
    selector
    |> split_selector_list()
    |> Enum.any?(fn sel ->
      sel
      |> strip_functional_args()
      |> String.split(~r/[\s>+~]+/, trim: true)
      |> List.last()
      |> case do
        nil -> false
        subject -> Regex.match?(~r/\.#{@panel_class}(?![\w-])/, subject)
      end
    end)
  end

  defp panel_rules(css),
    do: Enum.filter(css_rules(css), fn {sel, _b, _l} -> targets_panel?(sel) end)

  # {path, selector, block, line} for every panel-subject rule the Studio loads.
  defp loaded_panel_rules do
    for {path, kind} <- panel_css_sources(),
        {sel, block, line} <- path |> Barkpark.RawFile.read!() |> css_text(kind) |> panel_rules(),
        do: {path, sel, block, line}
  end

  # Every selector whose rule block declares `position: fixed`. Walks the sheet
  # keeping a brace stack, so a declaration inside `@media`/`@container` is
  # attributed to its own selector and not to the at-rule.
  defp fixed_position_selectors(css) do
    css
    |> decommented()
    |> String.split("\n")
    |> Enum.reduce({[], []}, fn line, {stack, found} ->
      found =
        if Regex.match?(~r/position:\s*fixed/, line) do
          selector =
            case String.split(line, "{", parts: 2) do
              [sel, _] -> String.trim(sel)
              [_] -> List.first(stack, "<unattributed>")
            end

          [selector | found]
        else
          found
        end

      {push_pop_braces(line, stack), found}
    end)
    |> elem(1)
    |> MapSet.new()
  end

  # ── The MINIFIED-SAFE census (spd-census-built-paper-editor-css) ─────────
  #
  # `fixed_position_selectors/1` above is LINE-based: it decides the selector by
  # splitting the line that carries the declaration. That is exact on authored
  # CSS and useless on the built sheet, which esbuild emits as ONE line — every
  # declaration in the file would be attributed to the first selector in it.
  #
  # This walks characters instead, keeping the same brace stack, so it reads
  # authored and minified CSS identically. `built_and_source_agree_on_the_source`
  # (below) pins that equivalence rather than assuming it.
  #
  # It also normalises the two forms esbuild legitimately rewrites:
  #
  #   * whitespace — `position: fixed` (source) vs `position:fixed` (built), and
  #     a selector broken across lines vs joined;
  #   * comma lists — `.a,\n.b { … }` vs `.a,.b{…}`. The list is SPLIT, so the
  #     census is a set of individual selectors and a re-grouped rule is not a
  #     spurious diff.
  #
  # Quoted strings are tracked so a `content: "}"` cannot unbalance the stack.
  defp minified_safe_fixed_selectors(css) do
    css
    |> decommented()
    |> String.graphemes()
    |> Enum.reduce({[], "", nil, []}, &css_scan_step/2)
    |> then(fn {_stack, _buf, _quote, found} -> found end)
    |> Enum.flat_map(&split_selector_list/1)
    |> MapSet.new()
  end

  # Inside a string literal: copy through until the matching quote.
  defp css_scan_step(ch, {stack, buf, quote_ch, found}) when not is_nil(quote_ch) do
    {stack, buf <> ch, if(ch == quote_ch, do: nil, else: quote_ch), found}
  end

  defp css_scan_step(ch, {stack, buf, nil, found}) when ch in ["\"", "'"],
    do: {stack, buf <> ch, ch, found}

  defp css_scan_step("{", {stack, buf, nil, found}),
    do: {[collapse_ws(buf) | stack], "", nil, found}

  # A `}` also terminates the last declaration, which minifiers emit without a
  # trailing `;` — so the buffer is censused before the stack pops.
  defp css_scan_step("}", {stack, buf, nil, found}),
    do: {Enum.drop(stack, 1), "", nil, census_declaration(buf, stack, found)}

  defp css_scan_step(";", {stack, buf, nil, found}),
    do: {stack, "", nil, census_declaration(buf, stack, found)}

  defp css_scan_step(ch, {stack, buf, nil, found}), do: {stack, buf <> ch, nil, found}

  defp census_declaration(buf, stack, found) do
    if Regex.match?(~r/(^|[\s;])position\s*:\s*fixed$/i, collapse_ws(buf)) do
      [List.first(stack, "<unattributed>") | found]
    else
      found
    end
  end

  defp collapse_ws(str), do: str |> String.replace(~r/\s+/, " ") |> String.trim()

  defp split_selector_list(selector),
    do: selector |> String.split(",") |> Enum.map(&collapse_ws/1) |> Enum.reject(&(&1 == ""))

  defp push_pop_braces(line, stack) do
    line
    |> String.graphemes()
    |> Enum.reduce({stack, ""}, fn
      "{", {stack, buf} -> {[String.trim(buf) | stack], ""}
      "}", {stack, _buf} -> {Enum.drop(stack, 1), ""}
      ch, {stack, buf} -> {stack, buf <> ch}
    end)
    |> elem(0)
  end

  # Inline `position: fixed` occurrences in an Elixir/HEEx source, with Elixir
  # comments and HEEx comments removed so prose never counts.
  defp inline_fixed_count(path) do
    (@lib <> "/" <> path)
    |> Barkpark.RawFile.read!()
    |> then(&Regex.replace(~r/<%!--.*?--%>/s, &1, ""))
    |> then(&Regex.replace(~r/<!--.*?-->/s, &1, ""))
    |> String.split("\n")
    |> Enum.reject(&String.starts_with?(String.trim_leading(&1), "#"))
    |> Enum.join("\n")
    |> then(&Regex.scan(~r/position:\s*fixed/, &1))
    |> length()
  end

  # Every backdrop-shaped class token emitted from a `class=` attribute in the
  # Studio sources, as %{class => [relative source path]}. Handles both the
  # literal `class="…"` and the interpolated `class={…}` forms.
  defp emitted_backdrop_classes do
    for path <- studio_sources(), reduce: %{} do
      acc ->
        rel = Path.relative_to(path, @lib)

        path
        |> Barkpark.RawFile.read!()
        |> backdrop_tokens()
        |> Enum.reduce(acc, fn token, acc ->
          Map.update(acc, token, [rel], &Enum.uniq([rel | &1]))
        end)
    end
  end

  # The backdrop-shaped class tokens inside every `class=` attribute of a source.
  defp backdrop_tokens(src) do
    shape = Enum.join(@backdrop_name_shapes, "|")

    ~r/class=(?:"([^"]*)"|\{([^}]*)\})/s
    |> Regex.scan(src)
    |> Enum.flat_map(fn match -> Enum.drop(match, 1) end)
    |> Enum.flat_map(fn attr ->
      ~r/[a-z0-9_-]*(?:#{shape})[a-z0-9_-]*/
      |> Regex.scan(attr)
      |> Enum.map(&List.first/1)
    end)
    |> Enum.uniq()
  end

  # Every selector in a stylesheet that declares `position:`, mapped to the set
  # of values it declares. Same brace-stack walk as `fixed_position_selectors/1`,
  # so a declaration inside `@media`/`@container` is attributed to its own
  # selector — but it keeps the VALUE, which is the whole point of the inverse
  # census: `static` is the failure this reads for.
  defp declared_positions(css) do
    css
    |> decommented()
    |> String.split("\n")
    |> Enum.reduce({[], %{}}, fn line, {stack, found} ->
      found =
        case Regex.run(~r/(^|[\s;{])position:\s*([a-z-]+)/, line) do
          [_, _, value] ->
            selector =
              case String.split(line, "{", parts: 2) do
                [sel, _] -> String.trim(sel)
                [_] -> List.first(stack, "<unattributed>")
              end

            Map.update(found, selector, MapSet.new([value]), &MapSet.put(&1, value))

          nil ->
            found
        end

      {push_pop_braces(line, stack), found}
    end)
    |> elem(1)
  end

  # The `position` values a bare `.class` selector declares anywhere in a sheet
  # (a comma-list counts, `.a .class` deliberately does NOT — a descendant rule
  # positions something else).
  defp positions_for_class(css, class) do
    css
    |> declared_positions()
    |> Enum.flat_map(fn {selector, values} ->
      selector
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.any?(&(&1 == "." <> class))
      |> if(do: MapSet.to_list(values), else: [])
    end)
    |> MapSet.new()
  end

  # The `position` values declared in an inline `style="…"` on an element that
  # also carries `class="<class>"`, across the Studio sources.
  defp inline_positions_for_class(class) do
    studio_sources()
    |> Enum.map(&Barkpark.RawFile.read!/1)
    |> Enum.reduce(MapSet.new(), &MapSet.union(inline_positions_in(&1, class), &2))
  end

  # The reader itself, over ONE source string. Split out (spd-w5f) so the
  # non-vacuity control can feed it a synthetic element: until spd-w5f,
  # `.bp-modal-overlay` was the only :inline_style backdrop in the tree and the
  # control read it out of confirm_modal.ex — so hoisting that scrim to a CSS
  # rule, which is a fix, would have left the inline path with no subject at all
  # and the control passing on a file it no longer describes.
  defp inline_positions_in(src, class) do
    # The attributes of one element: from the class attr to the tag close.
    for [element] <- Regex.scan(~r/class="[^"]*\b#{Regex.escape(class)}\b[^"]*".*?>/s, src),
        [_, value] <- Regex.scan(~r/position:\s*([a-z-]+)/, element),
        into: MapSet.new(),
        do: value
  end

  defp studio_sources do
    for dir <- ~w(live/studio components), ext <- ~w(ex heex), reduce: [] do
      acc -> acc ++ Barkpark.RawPath.wildcard(@lib <> "/" <> dir <> "/**/*." <> ext)
    end
  end

  describe "the containing-block trigger ban (the REAL hazard)" do
    test "no rule targeting .editor-panel declares contain/transform/filter/will-change/backdrop-filter/perspective" do
      rules = loaded_panel_rules()

      # Non-vacuity, pinned to the CANONICAL rule so this message stays true even
      # when a second `.editor-panel { … }` rule exists (spd-b17): the ban below
      # is only worth anything if the extractor still reaches the spd-s1 rule.
      canonical =
        Enum.find(rules, fn {_path, _sel, block, _line} ->
          String.contains?(block, "container-type: inline-size")
        end)

      assert canonical,
             "no rule targeting `.editor-panel` carries `container-type: inline-size` — " <>
               "the spd-s1 container rule is gone, or this extractor stopped seeing it " <>
               "(#{length(rules)} panel-subject rule(s) found)"

      {_path, canonical_sel, canonical_block, _line} = canonical

      assert collapse_ws(canonical_sel) == ".editor-panel",
             "the spd-s1 container rule is no longer the bare `.editor-panel` rule " <>
               "(matched `#{canonical_sel}`)"

      assert canonical_block =~ "min-width: 560px",
             "the spd-s1 container rule is missing the D4 content floor"

      assert canonical_block =~ "position: relative",
             "the spd-s1 container rule is missing the positioning context"

      for {path, selector, block, line} <- rules,
          prop <- @containing_block_triggers do
        refute Regex.match?(~r/(^|[\s;])#{Regex.escape(prop)}\s*:/, block),
               """
               `#{selector}` declares `#{prop}:` — #{Path.relative_to_cwd(path)}:#{line}

               That rule's subject IS an `.editor-panel` element. Unlike
               `container-type` (measured harmless in Blink — see the moduledoc),
               `#{prop}` establishes a containing block for every
               `position: fixed` descendant in EVERY engine. The Sheets
               right-click menu (sheet_grid.ex cell_menu_style/1) and the asset
               explorer's toast + New-folder modal would then resolve against the
               panel box and clip inside its `overflow: hidden`.

               Put the animation/effect on an INNER wrapper instead.
               """
      end
    end

    test "the ban is real: the same matcher fires on a planted transform" do
      planted = "flex: 1; position: relative; transform: translateZ(0);"

      assert Enum.any?(@containing_block_triggers, fn prop ->
               Regex.match?(~r/(^|[\s;])#{Regex.escape(prop)}\s*:/, planted)
             end),
             "the trigger matcher cannot see a transform — the ban above is vacuous"
    end

    # POSITIVE CONTROLS for spd-b17. Both shapes below passed the spd-b10
    # extractor with a real containing-block trigger in the file. They are run on
    # an inline sheet rather than the live one so they keep proving the extractor
    # sees them after the layout stops carrying an example.
    @panel_rule_fixture """
    .editor-panel {
      flex: 1; position: relative; min-width: 560px;
      container-type: inline-size;
    }
    .editor-panel.sheet-editor { container-type: normal; }
    html[data-width-bucket="narrow"] .editor-panel { transform: translateX(0); }
    .editor-panel { will-change: transform; }
    @media (min-width: 900px) {
      html[data-editor-focus="beta"] .editor-panel { filter: none; }
    }
    .something, .editor-panel:not(.sheet-editor) { perspective: 1px; }

    /* NOT panel-subject: the panel is an ancestor, an argument, or a prefix. */
    .editor-panel .bp-paper-surface { transform: none; }
    .editor-panel > .editor-body { contain: layout; }
    .pane-layout:has(> .editor-panel) { transform: none; }
    .editor-with-preview .editor-panel-main { will-change: transform; }
    """

    test "the extractor sees a BUCKET-PREFIXED .editor-panel rule (spd-b17 hole 1)" do
      selectors = for {sel, _b, _l} <- panel_rules(@panel_rule_fixture), do: sel

      assert ~s(html[data-width-bucket="narrow"] .editor-panel) in selectors,
             "a bucket-prefixed panel rule is invisible to the extractor — " <>
               "the escape hole spd-b17 closed is back. Saw: #{inspect(selectors)}"
    end

    test "the extractor sees a LATER DUPLICATE bare .editor-panel rule (spd-b17 hole 2)" do
      bare =
        for {sel, block, _l} <- panel_rules(@panel_rule_fixture),
            collapse_ws(sel) == ".editor-panel",
            do: block

      assert length(bare) == 2,
             "the extractor stops at the first bare `.editor-panel` rule — " <>
               "a later duplicate escapes the ban (spd-b17 hole 2). Found #{length(bare)}"

      assert Enum.any?(bare, &String.contains?(&1, "will-change")),
             "the LATER of the two bare rules was not collected"
    end

    test "the extractor reaches rules inside @media / @container bodies" do
      selectors = for {sel, _b, _l} <- panel_rules(@panel_rule_fixture), do: sel

      assert ~s(html[data-editor-focus="beta"] .editor-panel) in selectors,
             "a panel rule nested in an @media body is invisible. Saw: #{inspect(selectors)}"

      assert Enum.any?(selectors, &(&1 =~ ~r/^\.something,/)),
             "a comma list whose SECOND selector is the panel is invisible"
    end

    test "the extractor does NOT claim rules whose subject is not the panel" do
      selectors = for {sel, _b, _l} <- panel_rules(@panel_rule_fixture), do: sel

      for not_panel <- [
            ".editor-panel .bp-paper-surface",
            ".editor-panel > .editor-body",
            ".pane-layout:has(> .editor-panel)",
            ".editor-with-preview .editor-panel-main"
          ] do
        refute not_panel in selectors,
               "`#{not_panel}` does not style an `.editor-panel` element, but the " <>
                 "extractor claims it — the ban would fire on innocent rules"
      end
    end

    test "the ban runs over every panel rule the Studio actually loads" do
      rules = loaded_panel_rules()

      assert length(rules) >= 3,
             "only #{length(rules)} panel-subject rule(s) found in the live sheets — " <>
               "the extractor has gone blind"

      assert Enum.any?(rules, fn {_p, sel, _b, _l} -> sel =~ "data-width-bucket" end),
             "the live sheet's bucket-prefixed `.editor-panel` rules are not being collected"
    end
  end

  describe "the fixed-position inventory under the panel roots" do
    test "the six .editor-panel roots are exactly the audited set" do
      rendered =
        for path <- studio_sources(),
            {line, idx} <- Enum.with_index(Barkpark.RawFile.read!(path) |> String.split("\n"), 1),
            Regex.match?(~r/class=(\{|")[^\n]*\beditor-panel\b(?!-)/, line),
            do: {Path.relative_to(path, @lib), idx, String.trim(line)}

      found_desc =
        Enum.map_join(Enum.sort(rendered), "\n  ", fn {f, l, t} -> "#{f}:#{l}  #{t}" end)

      assert length(rendered) == length(@panel_roots),
             """
             The number of `.editor-panel` roots moved: #{length(rendered)} rendered,
             #{length(@panel_roots)} audited.

             If a root was ADDED, re-audit its `position: fixed` descendants and
             extend @fixed_css_inventory before adding it to @panel_roots. Found:

               #{found_desc}
             """

      for {file, anchor, description} <- @panel_roots do
        matches =
          Enum.filter(rendered, fn {f, _l, text} ->
            f == file and String.contains?(text, anchor)
          end)

        assert length(matches) == 1,
               """
               The `#{description}` `.editor-panel` root is no longer identifiable.

               Expected exactly one line in #{file} carrying both `editor-panel`
               and the anchor `#{anchor}`; found #{length(matches)}.

               If the root was rewritten, re-audit its `position: fixed`
               descendants (that is what this file exists for) and then update
               the anchor. Found roots:

                 #{found_desc}
               """
      end
    end

    test "exactly five fixed-position selectors render under a panel root" do
      under_panel =
        @fixed_css_inventory
        |> Map.merge(@paper_editor_fixed_inventory)
        |> Enum.filter(fn {_sel, placement} -> placement == :under_panel end)
        |> Enum.map(&elem(&1, 0))
        |> MapSet.new()

      assert under_panel ==
               MapSet.new([
                 ".bp-ae-toast",
                 ".bp-ae-modal",
                 ".sheet-context-menu",
                 ".bp-paper-edit-toolbar",
                 "[data-bp-paste-notice]"
               ])
    end

    test "root.html.heex declares position:fixed for exactly the inventoried selectors" do
      found = fixed_position_selectors(root_css())
      known = MapSet.new(Map.keys(@fixed_css_inventory))

      assert MapSet.difference(found, known) == MapSet.new([]),
             """
             A NEW `position: fixed` selector appeared in root.html.heex:

               #{found |> MapSet.difference(known) |> MapSet.to_list() |> Enum.sort() |> Enum.join("\n  ")}

             Classify it in @fixed_css_inventory. If it renders UNDER an
             `.editor-panel` root, say so — that set is the one the containment
             audit reasons about, and it must stay small enough to hand-verify.
             """

      assert MapSet.difference(known, found) == MapSet.new([]),
             "inventoried selectors no longer declare position: fixed: " <>
               inspect(MapSet.to_list(MapSet.difference(known, found)))
    end

    test "the paper-editor stylesheet declares position:fixed for exactly the inventoried selectors" do
      found = fixed_position_selectors(paper_editor_css())
      known = MapSet.new(Map.keys(@paper_editor_fixed_inventory))

      assert MapSet.difference(found, known) == MapSet.new([]),
             """
             A NEW `position: fixed` selector appeared in
             assets/paper-editor/src/styles.css:

               #{found |> MapSet.difference(known) |> MapSet.to_list() |> Enum.sort() |> Enum.join("\n  ")}

             Classify it in @paper_editor_fixed_inventory. This sheet styles the
             `<bp-paper-editor>` custom element, which mounts INSIDE the
             `studio-paper-editor` `.editor-panel` root — so the answer is
             :under_panel unless you can point at the `document.body.appendChild`
             that portals it out. If it is :under_panel, it also belongs in the
             hand-verified three-set above.
             """

      assert MapSet.difference(known, found) == MapSet.new([]),
             "inventoried paper-editor selectors no longer declare position: fixed: " <>
               inspect(MapSet.to_list(MapSet.difference(known, found)))
    end

    test "the paper-editor census is non-vacuous: a planted selector fails it" do
      css = paper_editor_css()
      known = MapSet.new(Map.keys(@paper_editor_fixed_inventory))

      # Guard 1 — a path typo or an emptied sheet must not read as "all clear".
      # (read! already raises on a bad path; this catches a live-but-empty
      # extraction, which is the failure mode that looks green.)
      refute MapSet.size(fixed_position_selectors(css)) == 0,
             "the paper-editor census found zero `position: fixed` selectors in " <>
               "#{@paper_editor_css} — the census above is vacuous"

      # Guard 2 — the same extractor, on the same source plus one synthetic rule,
      # must SEE it. This is the assertion the census makes; if it cannot fire
      # here, it cannot fire on a real new surface either.
      planted = css <> "\n.bp-planted-census-probe {\n  position: fixed;\n  inset: 0;\n}\n"
      found = fixed_position_selectors(planted)

      assert MapSet.member?(found, ".bp-planted-census-probe"),
             "the extractor cannot see a planted `position: fixed` rule in the " <>
               "paper-editor stylesheet — its census certifies nothing"

      assert MapSet.difference(found, known) == MapSet.new([".bp-planted-census-probe"]),
             "the planted rule is the ONLY thing the census should flag as new; got: " <>
               inspect(found |> MapSet.difference(known) |> MapSet.to_list() |> Enum.sort())
    end

    test "the BUILT paper-editor stylesheet censuses to the same fixed set as its source" do
      source = minified_safe_fixed_selectors(paper_editor_css())
      built = minified_safe_fixed_selectors(Barkpark.RawFile.read!(@paper_editor_built_css))

      built_only = MapSet.difference(built, source)
      source_only = MapSet.difference(source, built)

      assert built_only == MapSet.new([]),
             """
             `priv/static/assets/bp-paper-editor.css` declares `position: fixed`
             for a selector its SOURCE does not:

               #{built_only |> MapSet.to_list() |> Enum.sort() |> Enum.join("\n  ")}

             The built sheet is what the page actually links (index.js
             `ensureStyles/0`), and the paper editor mounts INSIDE the
             `studio-paper-editor` `.editor-panel` root — so this is an
             unaudited fixed surface under a panel.

             Either the artifact was hand-edited (it is generated: `cd api/assets/paper-editor`,
             then `npm run build && npm run sync:barkpark:write`), or it was built from a
             `styles.css` that was never committed. Fix the SOURCE, rebuild, and
             classify the selector in @paper_editor_fixed_inventory.
             """

      assert source_only == MapSet.new([]),
             """
             The committed build is STALE: `assets/paper-editor/src/styles.css`
             declares `position: fixed` for selectors the built sheet is missing:

               #{source_only |> MapSet.to_list() |> Enum.sort() |> Enum.join("\n  ")}

             Every other guard in this file reads the source, so a stale artifact
             makes them certify a stylesheet nobody is served. Rebuild, sync and commit:
             `cd api/assets/paper-editor && npm run build && npm run sync:barkpark:write`.
             """

      # Belt and braces: the built set is the SAME set the source census
      # classifies, so the built sheet is inventoried, not merely self-consistent.
      assert built == MapSet.new(Map.keys(@paper_editor_fixed_inventory))
    end

    test "the built-sheet census is non-vacuous in both directions" do
      source_css = paper_editor_css()
      built_css = Barkpark.RawFile.read!(@paper_editor_built_css)

      # Guard 0 — the minified walker is not a second POLICY. On the authored
      # source it must agree exactly with the line-based census the rest of this
      # file uses; otherwise the equality above compares two different questions.
      assert minified_safe_fixed_selectors(source_css) == fixed_position_selectors(source_css),
             "the minified-safe walker disagrees with the line-based census on " <>
               "the authored source — the built/source equality is comparing " <>
               "two different policies"

      # Guard 1 — the walker actually parses the MINIFIED sheet. A one-line file
      # is exactly where a line-based reader silently returns garbage or nothing.
      refute MapSet.size(minified_safe_fixed_selectors(built_css)) == 0,
             "the built-sheet census found zero `position: fixed` selectors in " <>
               "#{@paper_editor_built_css} — it certifies nothing"

      assert length(String.split(built_css, "\n")) <= 2,
             "the built sheet is no longer minified; the walker still works, but " <>
               "the minification premise in the comments above is now wrong"

      source = minified_safe_fixed_selectors(source_css)
      built = minified_safe_fixed_selectors(built_css)

      # Guard 2 — a built-ONLY selector fails. This is the hand-edit / bad-build
      # direction, and it is the hole the task named. Stated as "the difference
      # grows by exactly the probe" so this control stays exact even while the
      # real artifact is broken (the test above owns that verdict, not this one).
      built_only = MapSet.difference(built, source)
      refute MapSet.member?(built_only, ".bp-planted-built-only")

      planted_built =
        minified_safe_fixed_selectors(
          built_css <> ".bp-planted-built-only{position:fixed;inset:0}"
        )

      assert MapSet.difference(planted_built, source) ==
               MapSet.put(built_only, ".bp-planted-built-only"),
             "a `position: fixed` selector planted in the BUILT sheet alone is " <>
               "not flagged — the equality assertion above is vacuous"

      # Guard 3 — a STALE build fails. Same assertion, other direction: the
      # source grows a selector the artifact was never rebuilt to carry.
      source_only = MapSet.difference(source, built)
      refute MapSet.member?(source_only, ".bp-planted-stale-probe")

      planted_source =
        minified_safe_fixed_selectors(
          source_css <> "\n.bp-planted-stale-probe {\n  position: fixed;\n}\n"
        )

      assert MapSet.difference(planted_source, built) ==
               MapSet.put(source_only, ".bp-planted-stale-probe"),
             "a selector present in the SOURCE but missing from the built sheet " <>
               "is not flagged — a stale build would pass"
    end

    test "the paper-editor stylesheet contributes no unaudited under-panel surface" do
      under_panel =
        @paper_editor_fixed_inventory
        |> Enum.filter(fn {_sel, placement} -> placement == :under_panel end)
        |> Enum.map(&elem(&1, 0))

      assert under_panel == ["[data-bp-paste-notice]"],
             """
             A paper-editor selector is classified :under_panel: #{inspect(under_panel)}

             That is a real finding, not a test bug — the paper editor mounts
             inside an `.editor-panel` root, so this surface is now subject to any
             containing block the panel grows. Add it to the hand-verified
             under-panel set (the "exactly five" test above) with a rationale,
             then update this expectation. Do not just delete the classification.
             """
    end

    test "server-rendered inline position:fixed appears only in the inventoried files" do
      found =
        for path <- studio_sources(),
            rel = Path.relative_to(path, @lib),
            inline_fixed_count(rel) > 0,
            into: %{},
            do: {rel, inline_fixed_count(rel)}

      assert found == @inline_fixed_inventory,
             """
             The inline `style="position: fixed"` census moved.

             Found:    #{inspect(found, pretty: true)}
             Expected: #{inspect(@inline_fixed_inventory, pretty: true)}

             A new one under an `.editor-panel` root (sheet_grid.ex is the only
             such file today) has to be checked against the carve-out; one
             outside a panel just needs the count updated with a rationale.
             """
    end

    test "every studio JS that emits position:fixed portals to document.body" do
      emitting =
        (@static_js <> "/*.js")
        |> Barkpark.RawPath.wildcard()
        |> Enum.filter(&Regex.match?(~r/position:\s?fixed/, Barkpark.RawFile.read!(&1)))
        |> Enum.map(&Path.basename/1)
        |> Enum.sort()

      assert emitting == Enum.sort(@portaling_js),
             """
             The set of studio JS files emitting `position: fixed` changed:
             #{inspect(emitting)}

             A script-built floating surface is only safe from ANY containing
             block if it is appended to document.body. Add the file here once
             you have confirmed it portals.
             """

      for name <- @portaling_js do
        src = Barkpark.RawFile.read!(Path.join(@static_js, name))

        call = @portal_calls[name]

        assert src =~ "document.body.appendChild" or src =~ "document.body.append(" or
                 (call != nil and src =~ call),
               "#{name} emits position: fixed but never portals to document.body"
      end
    end
  end

  describe "the inverse census: no backdrop may be in flow (charter D80)" do
    test "the backdrop-shaped classes emitted by Studio components are exactly the audited set" do
      emitted = emitted_backdrop_classes()
      known = MapSet.new(Map.keys(@backdrop_class_inventory))

      assert MapSet.difference(MapSet.new(Map.keys(emitted)), known) == MapSet.new([]),
             """
             A NEW backdrop-shaped class is emitted by a Studio component:

               #{emitted |> Map.drop(Map.keys(@backdrop_class_inventory)) |> inspect(pretty: true)}

             Classify it in @backdrop_class_inventory — :css_rule if
             root.html.heex positions it, :inline_style if the element carries
             its own `style="position: …"`. An unclassified backdrop is exactly
             the D80 bug: `.modal-backdrop` shipped with NO rule at all and
             became an in-flow flex item of the pane row.
             """

      assert MapSet.difference(known, MapSet.new(Map.keys(emitted))) == MapSet.new([]),
             "inventoried backdrop classes are no longer emitted anywhere: " <>
               inspect(MapSet.to_list(MapSet.difference(known, MapSet.new(Map.keys(emitted)))))
    end

    test "every backdrop-shaped class resolves to a NON-STATIC position" do
      css = root_css()

      for {class, source} <- @backdrop_class_inventory do
        positions =
          case source do
            :css_rule -> positions_for_class(css, class)
            :inline_style -> inline_positions_for_class(class)
          end

        where =
          case source do
            :css_rule -> "a `.#{class} { … }` rule in root.html.heex"
            :inline_style -> ~s(an inline `style="position: …"` on its own element)
          end

        refute MapSet.size(positions) == 0,
               """
               `.#{class}` is classified #{inspect(source)} but declares NO
               `position` in #{where}.

               That is the D80 defect verbatim: an unpositioned backdrop computes
               `position: static; display: block`, and its parent `.pane-layout`
               is a flex container — so the scrim becomes an in-flow COLUMN of
               the pane row and crushes `.editor-panel` onto its 560px floor.
               Give it `position: absolute; inset: 0;` (D52 — absolute, not
               fixed, unless you also inventory it in @fixed_css_inventory).
               """

        refute MapSet.member?(positions, "static"),
               """
               `.#{class}` declares `position: static` in #{where}
               (declared: #{inspect(MapSet.to_list(positions))}).

               A static backdrop is laid out IN FLOW. Inside `.pane-layout`
               that means it competes with `.editor-panel` for row width.
               """
      end
    end

    test "the inverse census is non-vacuous in BOTH directions" do
      css = root_css()

      # Direction 1 — the extractor SEES the real rule. If this cannot fire,
      # the "no static" assertion above certifies nothing.
      assert positions_for_class(css, "modal-backdrop") == MapSet.new(["absolute"]),
             "the extractor cannot read `.modal-backdrop`'s own position out of " <>
               "root.html.heex — the census above is vacuous"

      # Direction 2a — a backdrop whose rule VANISHES is caught. This is the
      # exact shape of the D80 regression: the class stays, the rule does not.
      without_rule =
        Regex.replace(~r/\n\s*\.modal-backdrop\s*\{.*?\n\s*\}/s, css, "\n")

      refute without_rule =~ ".modal-backdrop {",
             "the deliberate break did not actually remove the rule"

      assert positions_for_class(without_rule, "modal-backdrop") == MapSet.new([]),
             "the census reads a position for `.modal-backdrop` even with its " <>
               "rule deleted — it would never catch the D80 regression"

      # Direction 2b — a backdrop that is present but STATIC is caught too. The
      # rule existing is not the invariant; being out of flow is.
      made_static = css <> "\n.modal-backdrop { position: static; }\n"

      assert MapSet.member?(positions_for_class(made_static, "modal-backdrop"), "static"),
             "the census cannot see a `position: static` backdrop — the wrong " <>
               "direction is exactly what @fixed_css_inventory already missed"

      # And the inline path has its own non-vacuity. It is exercised against a
      # SYNTHETIC element, not against whichever file happens to be classified
      # :inline_style today: that classification is a thing this repo is
      # actively working OFF (spd-w5f hoisted the last one, `.bp-modal-overlay`,
      # into root.html.heex), and a control pinned to a real file goes silently
      # subject-less the moment the file is cleaned up. The reader still has to
      # work then — the next component to carry an inline `position:` must be
      # caught on the day it lands, not on the day someone re-writes this test.
      planted = ~s(<div class="bp-planted-inline-overlay" style="position: fixed; inset: 0;">)

      assert inline_positions_in(planted, "bp-planted-inline-overlay") ==
               MapSet.new(["fixed"]),
             "the inline reader cannot read `position: fixed` off an element's " <>
               "own style= attribute — every :inline_style classification is unaudited"

      assert inline_positions_in(planted, "bp-planted-absent-overlay") == MapSet.new([]),
             "the inline reader reports a position for a class the element does not carry"

      # And it really is reading the SOURCES in the non-synthetic path: every
      # class this census classifies :inline_style must be visible to it.
      for {class, :inline_style} <-
            Enum.filter(@backdrop_class_inventory, &(elem(&1, 1) == :inline_style)) do
        refute MapSet.size(inline_positions_for_class(class)) == 0,
               "`.#{class}` is classified :inline_style but the source reader finds no position"
      end
    end
  end

  describe "the cross-engine carve-out" do
    test ".editor-panel.sheet-editor keeps container-type: normal" do
      assert root_css() =~
               ~r/\.editor-panel\.sheet-editor\s*\{\s*container-type:\s*normal;?\s*\}/,
             """
             The Sheets containment carve-out is gone.

             D33's mechanism is measured-FALSE in Blink (see moduledoc), but the
             spec reads the other way and CI has no layout engine, so this rule
             is retained as cross-engine insurance for the ONE server-rendered
             `position: fixed` surface inside a panel. Removing it needs a real
             WebKit + Gecko measurement, not an argument.
             """
    end
  end
end
