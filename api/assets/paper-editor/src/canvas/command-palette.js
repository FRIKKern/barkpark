// canvas/command-palette.js — Phase-5 COMMAND PALETTE for <bp-paper-canvas>.
//
// The Obsidian Cmd-P analog: a fuzzy, keyboard-triggered launcher over editor
// COMMANDS (NOT a typed "/" trigger). The quick-switcher (Cmd-O, "navigate to a
// paper") already ships server-side; this is the Cmd-P half — "run an editor
// command". Canvas-only, flag-gated: <bp-paper-editor> (src/index.js) is byte-
// unchanged. Opened by the canvas on Mod-p (see canvas/index.js _onKeyDown /
// editorProps.handleKeyDown).
//
// TWO exports, split PURE vs DOM:
//   buildCommandRegistry(editor?) — PURE. The static command registry: an array of
//       { id, label, group, hint?, run(editor) }. Insert commands REUSE the canvas
//       slash primitives (slashTypeToNode + the same replace/insert logic, factored
//       into insertSlashTypeAtSelection); Format commands toggle the marks already
//       registered in the canvas StarterKit; Turn-into commands set the current
//       block via the TipTap node commands. NO DOM — unit-testable in plain Node.
//   CommandPalette — the popup. A THIN subclass of SlashMenu that reuses its entire
//       render/keyboard/positioning machinery (grouped, filtered, arrow-navigable
//       rows; Enter/Tab pick; Esc dismiss) and only re-parameterizes the eyebrow,
//       footer, filter (fuzzy over label+group), and positioning (centered modal).
//
// insertSlashTypeAtSelection is shared by the canvas slash pick (_chooseSlash) AND
// the palette's Insert commands, so an Insert command produces the EXACT same block
// the slash menu does (default_block parity, asserted in __smoke.mjs).

import { SlashMenu } from "../slash-menu.js";
import { t as tr, te } from "../i18n.js";
import { canTurn, topLevelIndexAtSelection, turnLinesToText, turnTopLevelInto } from "./block-handle.js";
import { sayNotAdded } from "./canvas-methods-paste-media.js";
import { closeHistory } from "@tiptap/pm/history";
import { TextSelection, NodeSelection } from "@tiptap/pm/state";
import {
  CANVAS_SLASH_TYPES,
  CANVAS_SERVER_INSERT_TYPES,
  slashTypeToNode,
  CANVAS_SLASH_TEXTABLE_NODES,
  slashTriggerAllowsParent,
  CANVAS_COMPOUND_INSERTS,
  compoundKindToNode,
} from "./slash-insert.js";
import {
  CANVAS_SECTION_PRESETS,
  sectionPresetNodes,
  sectionPresetCaretTarget,
} from "./section-presets.js";

// ── the shared "insert a canvas default node, replacing the caret block" seam ──
//
// FACTORED OUT of canvas/index.js _chooseSlash so the slash pick AND the palette's
// Insert commands share ONE code path → an Insert command is guaranteed to produce
// the SAME block the slash menu does. Pure-ish: it touches the live editor (PM
// transaction) but is keyed only on the editor's state/selection, no popup DOM.
//
// Behavior (identical to _chooseSlash before this refactor):
//   * type NOT in CANVAS_SLASH_TYPES → no-op (defensive; e.g. a picker field).
//   * The TOP-LEVEL-PROSE guard (slashTriggerAllowsParent): only when the caret sits
//     in a paragraph/heading that is a DIRECT child of the doc do we REPLACE that
//     whole block with the new node. Inside a callout body / list item / non-prose
//     parent the replace would corrupt the enclosing node — so we DEGRADE SAFELY by
//     inserting the node at the nearest valid spot (insertAfter the enclosing top-
//     level node) instead of replacing, and never split the run. This honors the
//     same guard the slash menu uses while keeping the palette command non-failing.
//   * On a top-level-prose caret: replaceWith(before, after, node) — same as the
//     slash pick. The new node carries bpId:null so runToOps mints a fresh id and
//     emits ONE insert-after (or append on an empty run).
//   * Caret placement: INTO the body for a textable node (prose/callout), or a
//     NodeSelection on the atom (divider/code/diagram/field).
//
// Returns true iff a node was inserted, false on the no-op (non-insertable type, or an insert the page refuses).
export function insertSlashTypeAtSelection(editor, type, fieldName, opts) {
  if (!editor || !CANVAS_SLASH_TYPES.has(type)) return false;

  const node = slashTypeToNode(type);
  // A slash "Heading N" row carries its level (H1–H6); the default heading is level 2.
  const level = Number(opts && opts.level);
  if (type === "heading" && node && node.attrs && Number.isInteger(level) && level >= 1 && level <= 6) {
    node.attrs.level = level;
  }
  // EXPECTED-style binding plumb-through (parity with _chooseSlash): thread the
  // field name onto the node so a bound-field insert round-trips. Harmless when
  // absent (the common palette case — palette Insert commands are unbound).
  if (fieldName && node && node.attrs) {
    node.attrs.fieldName = fieldName;
  }
  // A code block can start from text (the Mod-Alt-c chord turns a paragraph into code).
  if (type === "code" && node && node.attrs && typeof opts?.value === "string") {
    node.attrs.value = opts.value;
  }

  return insertNodesAtSelection(editor, [node], null, opts);
}

// insertCompoundAtSelection(editor, kind) → insert a COMPOUND starter (a pre-composed
// container+children subtree, e.g. the cards-grid section) at the selection, through
// the SAME replace/degrade/caret seam the single-node inserts use — so a compound pick
// honors the top-level-prose guard and lands exactly where a /section would. The whole
// subtree is ONE node (runToOps emits ONE insert-after carrying the section + its
// seeded children, minting every id). Returns true iff inserted (unknown kind → false).
export function insertCompoundAtSelection(editor, kind, opts) {
  if (!editor) return false;
  const node = compoundKindToNode(kind);
  if (!node) return false;
  return insertNodesAtSelection(editor, [node], null, opts);
}

// insertSectionPresetAtSelection(editor, kind) → insert a SECTION PRESET (an ORDERED
// SEQUENCE of top-level blocks — the /papers/section-presets recipes) at the
// selection, through the SAME replace/degrade seam the single-node and compound
// inserts use. Unlike those two, a preset lands N top-level nodes, so runToOps emits
// one insert-after PER block, minting every id.
//
// The caret then SELECTS the preset's declared placeholder (registry `caret`), so the
// author's next keystroke overtypes it. When that block has no ProseMirror text hole
// (a data-viz atom whose config is authored in the bpFleet JSON island), the block is
// NodeSelection-ed instead — still focused, still replaced by the next keystroke.
// Returns true iff inserted (unknown kind → false).
// The NODE names whose body is an inline text hole a preset placeholder can be
// SELECTED in: the canvas textable set (paragraph/heading/list/callout/note) plus the
// four ARTICLE-CHROME role nodes (role-nodes.js — eyebrow/byline are content:"text*",
// ingress/pullquote content:"inline*"). Everything else (bpOpaque/bpFleet/bpColumns/
// divider …) has no text hole and is NodeSelection-ed instead.
const PRESET_OVERTYPE_NODES = new Set([
  ...CANVAS_SLASH_TEXTABLE_NODES,
  "eyebrow",
  "byline",
  "ingress",
  "pullquote",
  "blockquote",
]);

export function insertSectionPresetAtSelection(editor, kind, opts) {
  if (!editor) return false;
  const nodes = sectionPresetNodes(kind);
  if (!nodes || nodes.length === 0) return false;
  return insertNodesAtSelection(editor, nodes, sectionPresetCaretTarget(kind), opts);
}

// The SHARED node-landing seam: replace the enclosing top-level-prose block with
// `nodes`, or degrade to an insert-after when the caret sits somewhere a replace would
// corrupt. A block that holds text is replaced only when the caller says that text is
// its own (`opts.replaceText`: the slash pick's "/query" line). Anything else lands
// AFTER it, so an insert never destroys the author's text (task-089f8a89b1f274ce). Factored from insertSlashTypeAtSelection (byte-identical behavior for a
// single node) so the single-node, compound AND preset insert paths land nodes
// through ONE code path.
//
// `caretTarget` is null for the single-node paths (caret rules unchanged: into the
// body for a textable node, NodeSelection on an atom). A preset passes
// { block, placeholder }: the caret lands on that block, SELECTING `placeholder` when
// the node exposes an inline text hole.
function insertNodesAtSelection(editor, nodes, caretTarget, opts) {
  const { state, view } = editor;
  const $pos = state.selection.$from;
  const newNodes = nodes.map((n) => state.schema.nodeFromJSON(n));
  const newNode = newNodes[0];
  const node = nodes[0];

  let tr;
  let caretAnchor; // doc position the FIRST new node starts at (for caret placement)

  // `opts.value` is text the caller already moved into the new block (the Mod-Alt-c
  // chord turns a paragraph into code, task-2a659a853f02c2cc), so the block may go too.
  const replaceable = $pos.parent.content.size === 0 ||
    (opts && (opts.replaceText === true || typeof opts.value === "string"));
  if (slashTriggerAllowsParent($pos.depth, $pos.parent.type.name) && !replaceable) {
    // TOP-LEVEL PROSE WITH THE AUTHOR'S TEXT (a palette Insert): keep the block and
    // land the new nodes right after it.
    const insertAt = $pos.after($pos.depth);
    tr = state.tr.insert(insertAt, newNodes);
    caretAnchor = insertAt;
  } else if (slashTriggerAllowsParent($pos.depth, $pos.parent.type.name)) {
    // TOP-LEVEL PROSE: replace the whole enclosing block (identical to the slash
    // pick — start=$pos.before(depth), end=$pos.after(depth)).
    const start = $pos.before($pos.depth);
    const end = $pos.after($pos.depth);
    tr = state.tr.replaceWith(start, end, newNodes);
    caretAnchor = start;
  } else {
    // DEGRADE SAFELY: the caret is inside a callout body / list item / other non-
    // top-level-prose node. Do NOT replace (that would corrupt the container).
    // Insert the new node AFTER the nearest TOP-LEVEL node so it lands at a valid
    // top-level spot without splitting the run. depth>=1 always has a depth-1
    // ancestor; after(1) is the position just past that top-level node.
    tr = state.tr;
    // The slash pick's own "/query" text goes; the item it stood in stays, and so does the whole list. One undo gives it back.
    const { parent } = $pos;
    if (opts && opts.replaceText === true && $pos.depth > 1 && parent.content.size === parent.textContent.length && /^\/\S*$/.test(parent.textContent)) {
      tr = closeHistory(tr.delete($pos.start(), $pos.end()));
    }
    const insertAt = tr.mapping.map($pos.depth >= 1 ? $pos.after(1) : state.doc.content.size);
    tr = tr.insert(insertAt, newNodes);
    caretAnchor = insertAt;
  }

  // Caret placement — same rule as _chooseSlash. Best-effort; the insert already
  // landed even if selection placement throws.
  try {
    if (caretTarget) {
      // PRESET: land on the declared block, selecting its placeholder when that node
      // exposes an inline text hole (so the next keystroke overtypes it); otherwise
      // NodeSelection the block (a data-viz atom — no PM text hole).
      const idx = Math.min(
        Math.max(caretTarget.block | 0, 0),
        newNodes.length - 1,
      );
      let pos = caretAnchor;
      for (let i = 0; i < idx; i += 1) pos += newNodes[i].nodeSize;
      const target = newNodes[idx];
      const inlineSize = target.content ? target.content.size : 0;
      if (PRESET_OVERTYPE_NODES.has(target.type.name) && inlineSize > 0) {
        tr = tr.setSelection(
          TextSelection.create(tr.doc, pos + 1, pos + 1 + inlineSize),
        );
      } else {
        tr = tr.setSelection(NodeSelection.create(tr.doc, pos));
      }
    } else if (CANVAS_SLASH_TEXTABLE_NODES.has(node.type)) {
      const landed = newNodes[0];
      if (landed.isTextblock && landed.content.size > 0) {
        // A textblock that lands with default text (a heading's "New heading") selects
        // it, so the next keystroke overtypes it. A collapsed caret at its start made
        // typing PREPEND, storing "My titleNew heading".
        tr = tr.setSelection(
          TextSelection.create(tr.doc, caretAnchor + 1, caretAnchor + 1 + landed.content.size),
        );
      } else {
        tr = tr.setSelection(TextSelection.near(tr.doc.resolve(caretAnchor + 1)));
      }
    } else if (newNodes.length === 1 && newNode.type.name === "divider") {
      // A divider has nothing to type into, and typing over its NodeSelection
      // would replace it. Land the caret on the line below, as the --- shorthand
      // does: an empty paragraph already there, or a new one.
      const after = caretAnchor + newNode.nodeSize;
      const next = tr.doc.resolve(after).nodeAfter;
      if (!(next && next.type.name === "paragraph" && next.content.size === 0)) {
        tr = tr.insert(after, state.schema.nodes.paragraph.create());
      }
      tr = tr.setSelection(TextSelection.near(tr.doc.resolve(after + 1)));
    } else {
      tr = tr.setSelection(NodeSelection.create(tr.doc, caretAnchor));
    }
  } catch (_e) {
    // Selection placement is best-effort; the insert itself already landed.
  }
  // A boundary replacement lands either inside a nested block+ body (Section) or
  // on a structural atom (Table). Merging that transform with the trigger
  // paragraph's history can make undo attempt an invalid empty `doc`, especially
  // after the server stamps generated ids. Keep the transform as its own event:
  // undo restores the trigger paragraph first, then an earlier undo may remove it.
  // A PRESET is always its own history event — it lands N top-level nodes, so the
  // same invalid-empty-doc hazard applies regardless of which types it carries.
  if (
    caretTarget ||
    newNodes.some((n) => ["section", "table"].includes(n.attrs?.bpType))
  ) {
    tr = closeHistory(tr);
  }
  view.dispatch(tr);
  editor.commands.focus();
  if (!caretTarget && newNodes.length === 1) focusInsertedIsland(editor);
  return tookOrSaid(editor, state, tr, newNodes.length, newNodes.length > 1 || newNode.type.name !== "bpImage");
}

// True when the page took `change`, sent from `state`; it would put in `count` blocks (`other`: not a picture alone).
export function tookOrSaid(editor, state, change, count = 1, other = true) {
  if (editor.state.doc !== state.doc) return true;
  // The page refused it (a lock, a constraint, a field's vocabulary) and says so, once.
  const canvas = editor.view.dom.closest("bp-paper-canvas");
  if (canvas) sayNotAdded(canvas, state, change, count, other);
  return false;
}

// An atom whose node-view edits in its own control island lands NodeSelection-ed.
// Typing over a NodeSelection REPLACES the node, so the author's first keystroke
// deleted the block they had just picked and left the text in a plain paragraph.
// Hand the caret to the block's main control instead, as the ``` fence already did
// for code: the code body (not the language box), the diagram source, the action
// href, the sheet picker's search. Only blocks the canvas KEEPS are listed: an
// image, equation or video inserted here
// is re-rendered by the server as a boundary editor moments later, so a caret in
// its transient island would lose what the author types.
const ISLAND_PRIMARY_CONTROL =
  ".bp-canvas-code-area, .bp-canvas-diagram-area, .bp-canvas-action-href, " +
  '[data-test-id="paper-sheet-retarget"] .bp-ref-search-input';

function focusInsertedIsland(editor) {
  const focusControl = () => {
    if (!editor || editor.isDestroyed) return true;
    const { selection } = editor.state;
    if (!(selection instanceof NodeSelection)) return true;
    const dom = editor.view.nodeDOM(selection.from);
    if (!dom || !dom.querySelectorAll) return false;
    // Skip a control that is hidden. A
    // collapsed <details> editor (the diagram source) is opened: a fresh block's
    // source is exactly what the author is about to write.
    const shown = (el) => {
      for (let node = el; node && node !== dom.parentNode; node = node.parentElement) {
        if (node.hidden || getComputedStyle(node).display === "none") return false;
      }
      return true;
    };
    const control = [...dom.querySelectorAll(ISLAND_PRIMARY_CONTROL)].find(shown);
    if (!control) return false;
    for (let node = control.parentElement; node && node !== dom.parentNode; node = node.parentElement) {
      if (node.tagName === "DETAILS" && !node.open) node.open = true;
    }
    control.focus();
    return true;
  };
  focusControl();
  // TipTap's focus() re-focuses the editor view on the next animation frame when the
  // view was not focused yet; take the caret back after it.
  if (typeof requestAnimationFrame === "function") requestAnimationFrame(focusControl);
}

// ── the command registry ─────────────────────────────────────────────────────
//
// Static array of { id, label, group, hint?, run(editor) }, fuzzy-filtered by the
// typed query. The groups:
//   Insert    — one per CANVAS_SLASH_TYPES entry; run() inserts the default node
//               EXACTLY like the slash pick (via insertSlashTypeAtSelection).
//   Starters  — one per CANVAS_COMPOUND_INSERTS entry; run() inserts a pre-composed
//               container+children subtree (via insertCompoundAtSelection).
//   Presets   — one per CANVAS_SECTION_PRESETS entry; run() inserts an ORDERED
//               SEQUENCE of top-level blocks (via insertSectionPresetAtSelection).
//   Format    — toggle bold/italic/strike/code + clear formatting, on the selection.
//   Turn into — set the current block to paragraph / heading 1-6 / bullet / ordered.
//
// The per-type Insert metadata (label/hint) is read from the slash menu's own item
// list so the palette's Insert rows match the slash rows (no duplicate copy of the
// labels). buildInsertItemMeta below maps each insertable type to its { label, hint }.

// Human label + glyph per insertable type, in CANVAS_SLASH_TYPES order. Mirrors the
// slash menu's SLASH_ITEMS rows (label/hint) for the same types — kept here as a small
// explicit table so the registry is PURE (no DOM read) and stable across the canvas.
const INSERT_META = {
  paragraph: { label: "Paragraph", hint: "¶" },
  heading: { label: "Heading", hint: "H" },
  list: { label: "List", hint: "•" },
  checklist: { label: "Checklist", hint: "☑" },
  callout: { label: "Callout", hint: "!" },
  blockquote: { label: "Quote", hint: "❝" },
  note: { label: "Note", hint: "❡" },
  code: { label: "Code", hint: "</>" },
  divider: { label: "Divider", hint: "—" },
  diagram: { label: "Diagram", hint: "⬡" },
  action: { label: "Action", hint: "➤" },
  figure: { label: "Figure", hint: "▤" },
  image: { label: "Image", hint: "▣" },
  expandable: { label: "Toggle", hint: "▸" },
  steps: { label: "Steps", hint: "①" },
  tabs: { label: "Tabs", hint: "⌸" },
  equation: { label: "Equation", hint: "∑" },
  footnote: { label: "Footnotes", hint: "¹" },
  toc: { label: "Contents", hint: "☰" },
  video: { label: "Video", hint: "▶" },
  columns: { label: "Columns", hint: "▥" },
  section: { label: "Section", hint: "§" },
  terminal: { label: "Terminal", hint: "⌘" },
  table: { label: "Table", hint: "▦" },
  stage: { label: "Stage", hint: "◆" },
  card: { label: "Card", hint: "▢" },
  "field-string": { label: "String", hint: "T" },
  "field-slug": { label: "Slug", hint: "/" },
  "field-text": { label: "Long text", hint: "¶" },
  "field-boolean": { label: "Boolean", hint: "✓" },
  "field-select": { label: "Select", hint: "▾" },
  "field-datetime": { label: "Date & time", hint: "◷" },
  "field-color": { label: "Color", hint: "●" },
  "field-number": { label: "Number", hint: "#" },
  sheet: { label: "Sheet", hint: "▦" },
};

// Stable insertion order for the Insert group (CANVAS_SLASH_TYPES is a Set; pin the
// order so the registry is deterministic and matches the slash menu's reading order).
const INSERT_ORDER = [
  "paragraph",
  "heading",
  "list",
  "checklist",
  "callout",
  "blockquote",
  "note",
  "code",
  "divider",
  "diagram",
  "action",
  "figure",
  "image",
  "expandable",
  "steps",
  "tabs",
  "equation",
  "footnote",
  "toc",
  "video",
  "columns",
  "section",
  "terminal",
  "table",
  "stage",
  "card",
  "field-string",
  "field-slug",
  "field-text",
  "field-boolean",
  "field-select",
  "field-datetime",
  "field-color",
  "field-number",
  "sheet",
];

// The FORMAT toggle commands. id, label, the StarterKit toggle command name, and the
// `isActive` mark name. Underline is OMITTED here and added conditionally below ONLY
// when the live editor actually registers it (the canvas StarterKit ships bold /
// italic / strike / code marks; it does NOT register underline, and this feature adds
// no dependency — so an underline command is offered only if some host registered it).
const FORMAT_TOGGLES = [
  { id: "format-bold", label: "Bold", hint: "B", cmd: "toggleBold", mark: "bold" },
  { id: "format-italic", label: "Italic", hint: "I", cmd: "toggleItalic", mark: "italic" },
  { id: "format-strike", label: "Strikethrough", hint: "S", cmd: "toggleStrike", mark: "strike" },
  { id: "format-code", label: "Code", hint: "</>", cmd: "toggleCode", mark: "code" },
];

// True when the live editor's command registry exposes `name` (so we only offer a
// command the editor can actually run). When no editor is passed (pure registry
// build for tests) we ASSUME the canvas StarterKit set (bold/italic/strike/code +
// the node commands) is present — the static registry is the documented contract.
function editorHasCommand(editor, name) {
  if (!editor) return true; // pure build: trust the canvas StarterKit contract
  try {
    return typeof editor.commands[name] === "function";
  } catch (_e) {
    return false;
  }
}

// buildCommandRegistry(editor?, opts?) → the full command list. `editor` is OPTIONAL:
// when absent (pure test build) the full canvas StarterKit command set is assumed;
// when present, each command is filtered to one the editor can actually run (so a host
// that omitted, say, the strike mark never shows a dead Strike row, and underline
// shows up only if registered).
//
// `opts.onToggleSource` is the canvas's toggleSourceMode method (the WC owns the rich/
// source swap, not the editor). When provided, a "View" group is appended with a
// "Toggle Markdown source" command whose run() flips the mode — the SAME method the
// Mod-Shift-m shortcut calls. Absent in the pure test build (no canvas), so the View
// group simply does not appear there; the registry stays well-formed either way.
export function buildCommandRegistry(editor, opts) {
  const cmds = [];

  // INSERT — one per canvas-insertable type; run() reuses the slash insert seam.
  for (const type of INSERT_ORDER) {
    if (opts?.allowInsert && !opts.declaredObjects?.has(type) && !opts.allowInsert(type)) continue;
    const meta = INSERT_META[type];
    if (!meta) continue;
    cmds.push({
      id: `insert-${type}`,
      label: tr("Insert %{block}", { block: tr(meta.label) }),
      group: "Insert",
      hint: meta.hint,
      keys: type === "code" ? "Mod-Alt-c" : undefined,
      // Insert the default node EXACTLY like the slash pick. Honors the same top-
      // level-prose guard (degrades safely inside a callout body / list item).
      // Terminal and Stage are built by the SERVER (CANVAS_SERVER_INSERT_TYPES): the
      // canvas passes `opts.onServerInsert`, which hands the pick to the host.
      // A type the field DECLARES as its own object block (a declared `callout`)
      // inserts the declared block through `opts.onObjectInsert`, never the
      // built-in node of that name (task-441e0c1cc08acc5e).
      run: opts && opts.declaredObjects && opts.declaredObjects.has(type) && typeof opts.onObjectInsert === "function"
        ? () => opts.onObjectInsert(type)
        : opts && typeof opts.onServerInsert === "function" &&
          (typeof opts.serverBuilds === "function" ? opts.serverBuilds(type) : CANVAS_SERVER_INSERT_TYPES.has(type))
          ? () => opts.onServerInsert(type)
          : (ed) => {
              const done = insertSlashTypeAtSelection(ed, type);
              if (done && type === "image" && opts && typeof opts.onImageInserted === "function") opts.onImageInserted();
              return done;
            },
    });
  }

  // INLINE — one per declared inline object kind (a field's blocks.inline,
  // task-85fee859cf3bfef6), inserted at the caret anywhere in prose, so a kind
  // is keyboard-insertable mid-sentence (the slash menu opens at a line start).
  if (opts && typeof opts.onInlineInsert === "function" && Array.isArray(opts.inlineObjects)) {
    for (const o of opts.inlineObjects) {
      cmds.push({
        id: `inline-${o.name}`,
        label: tr("Insert %{block}", { block: o.title }),
        group: "Inline",
        hint: "◦",
        run: () => opts.onInlineInsert(o.name),
      });
    }
  }

  // STARTERS — compound inserts: ONE pre-composed subtree per CANVAS_COMPOUND_INSERTS
  // entry (the grid-of-cards starter). A separate group ON PURPOSE: the Insert group
  // stays exactly one-command-per-CANVAS_SLASH_TYPES (the count-parity contract the
  // smoke pins), and a compound is not a typed single-node insert.
  for (const c of CANVAS_COMPOUND_INSERTS) {
    cmds.push({
      id: `compound-${c.kind}`,
      label: tr("Insert %{block}", { block: tr(c.label) }),
      group: "Starters",
      hint: c.hint,
      run: (ed) => insertCompoundAtSelection(ed, c.kind),
    });
  }

  // PRESETS — section presets: an ORDERED SEQUENCE of top-level blocks per
  // CANVAS_SECTION_PRESETS entry (masthead / annotated figure / live dashboard
  // section / runbook step, the /papers/section-presets recipes). A THIRD group on
  // purpose: Insert stays one-command-per-CANVAS_SLASH_TYPES and Starters stays
  // one-command-per-compound (both count-pinned in the smoke), and a preset is
  // neither a typed single-node insert nor a single pre-composed block.
  for (const p of CANVAS_SECTION_PRESETS) {
    if (opts?.allowInsert && !opts.allowInsert(p.kind)) continue;
    cmds.push({
      id: `preset-${p.kind}`,
      label: tr("Insert %{block}", { block: tr(p.label) }),
      group: "Presets",
      hint: p.hint,
      run: (ed) => insertSectionPresetAtSelection(ed, p.kind),
    });
  }

  // FORMAT — toggle marks on the current selection (only those the editor has).
  for (const f of FORMAT_TOGGLES) {
    if (!editorHasCommand(editor, f.cmd)) continue;
    cmds.push({
      id: f.id,
      label: tr("Format %{mark}", { mark: tr(f.label) }),
      group: "Format",
      hint: f.hint,
      run: (ed) => ed.chain().focus()[f.cmd]().run(),
    });
  }
  // Underline only if the live editor registered it (no dependency added here).
  if (editor && editorHasCommand(editor, "toggleUnderline")) {
    cmds.push({
      id: "format-underline",
      label: tr("Format %{mark}", { mark: tr("Underline") }),
      group: "Format",
      hint: "U",
      run: (ed) => ed.chain().focus().toggleUnderline().run(),
    });
  }
  if (editor && editorHasCommand(editor, "toggleHighlight")) {
    cmds.push({
      id: "format-highlight",
      label: tr("Format %{mark}", { mark: tr("Highlight") }),
      group: "Format",
      hint: "H",
      run: (ed) => ed.chain().focus().toggleHighlight().run(),
    });
  }
  // Clear formatting — unset every mark on the selection.
  if (editorHasCommand(editor, "unsetAllMarks")) {
    cmds.push({
      id: "format-clear",
      label: tr("Clear formatting"),
      group: "Format",
      hint: "⌫",
      run: (ed) => ed.chain().focus().unsetAllMarks().run(),
    });
  }

  // TURN INTO — set the current block via the TipTap node commands.
  const turnInto = [
    { id: "turn-paragraph", label: "Paragraph", hint: "¶", run: (ed) => turnLinesToText(ed), need: "setParagraph" },
    { id: "turn-h1", label: "Heading 1", hint: "H", run: (ed) => ed.chain().focus().toggleHeading({ level: 1 }).run(), need: "toggleHeading" },
    { id: "turn-h2", label: "Heading 2", hint: "H", run: (ed) => ed.chain().focus().toggleHeading({ level: 2 }).run(), need: "toggleHeading" },
    { id: "turn-h3", label: "Heading 3", hint: "H", run: (ed) => ed.chain().focus().toggleHeading({ level: 3 }).run(), need: "toggleHeading" },
    { id: "turn-h4", label: "Heading 4", hint: "H", run: (ed) => ed.chain().focus().toggleHeading({ level: 4 }).run(), need: "toggleHeading" },
    { id: "turn-h5", label: "Heading 5", hint: "H", run: (ed) => ed.chain().focus().toggleHeading({ level: 5 }).run(), need: "toggleHeading" },
    { id: "turn-h6", label: "Heading 6", hint: "H", run: (ed) => ed.chain().focus().toggleHeading({ level: 6 }).run(), need: "toggleHeading" },
    { id: "turn-bullet", label: "Bullet list", hint: "•", keys: "Mod-Shift-8", run: (ed) => ed.chain().focus().toggleBulletList().run(), need: "toggleBulletList" },
    { id: "turn-ordered", label: "Ordered list", hint: "1.", keys: "Mod-Shift-7", run: (ed) => ed.chain().focus().toggleOrderedList().run(), need: "toggleOrderedList" },
    // Paragraph -> quote keeps the block id (turnTopLevelInto's same-id swap).
    { id: "turn-quote", label: "Quote", hint: "❝", run: (ed) => turnTopLevelInto(ed, topLevelIndexAtSelection(ed), "quote"), need: "setParagraph" },
  ];
  for (const t of turnInto) {
    if (!editorHasCommand(editor, t.need)) continue;
    cmds.push({
      id: t.id,
      label: tr("Turn into %{block}", { block: tr(t.label) }),
      group: "Turn into",
      hint: t.hint,
      keys: t.keys,
      // The keys' own rule: a block that would lose something, such as a callout's title, is left alone.
      run: (ed) => canTurn(ed) && t.run(ed),
    });
  }

  // VIEW — the markdown source-mode toggle. Only when the canvas wired an
  // onToggleSource callback (it owns the rich⇄source swap, not the editor). run()
  // ignores the editor arg and calls the canvas toggle — the SAME method Mod-Shift-m
  // calls — so both triggers are identical. Omitted in the pure test build (no canvas).
  if (opts && typeof opts.onToggleSource === "function") {
    cmds.push({
      id: "view-toggle-source",
      label: tr("Toggle Markdown source"),
      group: "View",
      hint: "</>",
      run: () => opts.onToggleSource(),
    });
  }

  return cmds;
}

// ── fuzzy filter ─────────────────────────────────────────────────────────────
//
// Subsequence fuzzy match over `label + " " + group` (Obsidian-style): every char
// of the query must appear, in order, somewhere in the haystack (gaps allowed).
// Case-insensitive. An empty query passes everything. PURE — exported for tests.
export function fuzzyMatch(query, hay) {
  const q = (query || "").trim().toLowerCase();
  if (!q) return true;
  const h = (hay || "").toLowerCase();
  let qi = 0;
  for (let hi = 0; hi < h.length && qi < q.length; hi++) {
    if (h[hi] === q[qi]) qi++;
  }
  return qi === q.length;
}

// Filter a registry by the fuzzy query over each command's `label` + `group`.
// PURE — exported so the smoke can assert "cal" → Insert Callout, "bold" → Format
// Bold, etc. Preserves registry order (so grouped rendering stays group-contiguous).
export function fuzzyFilterCommands(commands, query) {
  const q = (query || "").trim();
  if (!q) return commands.slice();
  // The group is matched in English and as shown (the label is built shown).
  return commands.filter((c) =>
    fuzzyMatch(q, `${c.label || ""} ${c.group || ""} ${c.group ? tr(c.group) : ""}`),
  );
}

// ── the popup ────────────────────────────────────────────────────────────────
//
// A THIN subclass of SlashMenu: reuses ALL of its render/keyboard/positioning/
// outside-click machinery and only re-parameterizes the eyebrow ("Run command"),
// the footer chips ("run" not "insert"), the filter (fuzzy over label+group via the
// SlashMenu `filter` seam), and the positioning (centered modal, _position override).
// The static command registry is the item list; readExtraItems is a no-op so the
// palette is NEVER EXPECTED-augmented (that is the slash menu's behavior only).
//
// SlashMenu's `choose()` calls onChoose(item) with the active row; the canvas wires
// onChoose to run the command's run(editor), then close + refocus. The rows render
// via the shared `.bp-slash-*` DOM/CSS (no styling drift); the `bp-cmd-palette`
// modifier class only hangs the centered position off the same DOM.
export class CommandPalette extends SlashMenu {
  constructor({ commands, onChoose, onDismiss }) {
    super({
      items: commands || [],
      onChoose,
      onDismiss,
      eyebrow: "Run command",
      extraClass: "bp-cmd-palette",
      emptyText: "No commands match",
      footHtml:
        `<kbd>↵</kbd> ${te("run")} <span class="bp-slash-foot-sep">·</span> ` +
        `<kbd>↑</kbd><kbd>↓</kbd> ${te("navigate")} ` +
        `<span class="bp-slash-foot-sep">·</span> <kbd>esc</kbd> ${te("dismiss")}`,
      // Fuzzy over the WHOLE registry by label+group (no doc text consumed).
      filter: (allItems, query) => fuzzyFilterCommands(allItems, query),
      // The palette's items are the static registry — never EXPECTED-augmented.
      readExtraItems: () => [],
    });
  }

  // Replace the command list (the canvas rebuilds it against the live editor on each
  // open so command availability — e.g. underline — reflects the current editor).
  setCommands(commands) {
    this._baseItems = commands || [];
  }

  // Override open() to clear the query each time (the palette is keyboard-triggered,
  // not driven by re-opens with a growing doc-text query) and focus its input so the
  // user can type the fuzzy filter immediately. Then delegate to SlashMenu.open with
  // an empty query (positioning + render + filter all run there).
  open(rect, _query = "") {
    super.open(rect, "");
    // Focus the input after the popup is shown so the cursor lands in it (the user
    // types the filter; arrow/enter/esc are handled by the input keydown below).
    if (this._input) {
      this._input.value = "";
      try {
        this._input.focus();
      } catch (_e) {
        // focus is best-effort (e.g. a detached test env).
      }
    }
  }

  // Render the query <input> under the eyebrow (the SlashMenu hook). The input is a
  // PERSISTENT element held on `this._input` and RE-APPENDED each render (SlashMenu's
  // _render clears innerHTML), so its value + caret + focus survive a row re-render
  // when the user types. Its `input` event re-filters live; its keydown owns the
  // navigation keys (the palette has stolen focus from the editor, so ProseMirror's
  // handleKeyDown does NOT see these — the canvas _onKeyDown branch is a fallback for
  // the JS-dispatched / editor-focused path only).
  _renderQueryInput(parentEl) {
    if (!this._input) {
      const input = document.createElement("input");
      input.className = "bp-cmd-input";
      input.type = "text";
      input.setAttribute("placeholder", tr("Type a command…"));
      input.setAttribute("aria-label", tr("Command palette filter"));
      input.autocomplete = "off";
      input.spellcheck = false;
      // Live fuzzy re-filter. Update the query, re-filter, re-render the rows. We
      // do NOT re-run the full open() (that would reset the input). Re-render keeps
      // the input (re-appended) so focus/caret survive.
      input.addEventListener("input", () => {
        const caret = input.selectionStart;
        this._query = input.value;
        this._applyFilter();
        this._active = 0;
        // _render clears the popup innerHTML (detaching + blurring the input) and
        // re-appends this SAME input node via _renderQueryInput. Restore its focus +
        // caret + value so continuous typing is seamless.
        this._render();
        this._syncActive();
        if (this._input) {
          try {
            this._input.focus();
            if (caret != null) this._input.setSelectionRange(caret, caret);
          } catch (_e) {
            // focus/caret restore is best-effort.
          }
        }
      });
      // Navigation keys while focus is in the input.
      input.addEventListener("keydown", (e) => {
        // Mod-p again toggles the palette CLOSED (and swallows the browser's
        // Ctrl-P / Cmd-P print so it never fires while the palette owns focus).
        if (
          (e.metaKey || e.ctrlKey) &&
          !e.shiftKey &&
          !e.altKey &&
          (e.key === "p" || e.key === "P")
        ) {
          e.preventDefault();
          this._onDismiss();
          return;
        }
        switch (e.key) {
          case "ArrowDown":
            e.preventDefault();
            this.move(1);
            break;
          case "ArrowUp":
            e.preventDefault();
            this.move(-1);
            break;
          case "Enter":
          case "Tab":
            e.preventDefault();
            this.choose();
            break;
          case "Escape":
          case "Esc":
            e.preventDefault();
            this._onDismiss();
            break;
          default:
            break;
        }
      });
      this._input = input;
    }
    parentEl.appendChild(this._input);
    // Focus lives in this input while the palette is open, so it (not the editor
    // SlashMenu recorded on open) points at the active row.
    if (this._open && this._owner !== this._input) {
      if (this._owner) {
        this._owner.removeAttribute("aria-activedescendant");
        this._owner.removeAttribute("aria-controls");
      }
      this._owner = this._input;
      this._owner.setAttribute("aria-controls", this._el.id);
    }
  }

  // Drop the persistent input on destroy (the base destroy removes the popup root).
  destroy() {
    super.destroy();
    this._input = null;
  }

  // Centered-ish modal positioning (Obsidian Cmd-P is a centered modal), overriding
  // SlashMenu's caret-anchored _position. The incoming rect is IGNORED — the palette
  // floats centered horizontally and pinned to the upper third vertically. Reuses the
  // shared popup chrome; only the placement differs.
  _position(_rect) {
    if (!this._el) return;
    this._el.style.display = "block";
    this._el.style.position = "fixed";

    const menuRect = this._el.getBoundingClientRect();
    const margin = 8;
    let left = Math.round((window.innerWidth - menuRect.width) / 2);
    if (left < margin) left = margin;
    // Pin near the upper third — the Obsidian-modal resting spot.
    let top = Math.round(window.innerHeight * 0.18);
    if (top + menuRect.height > window.innerHeight - margin) {
      top = Math.max(margin, window.innerHeight - menuRect.height - margin);
    }
    this._el.style.top = `${top}px`;
    this._el.style.left = `${left}px`;
  }
}
