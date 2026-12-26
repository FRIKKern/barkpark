// block-handle.js — the Notion-style block gutter for <bp-paper-canvas>.
//
// Hovering a top-level block reveals a small gutter to its left: a `+` that
// inserts an empty paragraph below and opens the slash menu, and a `⋮⋮` grip
// that (a) drags the block to a new position and (b) on a plain click opens a
// block menu (turn into…, duplicate, move up/down, delete). Every mutation is a
// normal ProseMirror transaction on the canvas editor, so the existing
// runToOps diff turns it into patch/insert/remove/move ops with no new wire
// shapes. The handle is purely additive: read-mode canvases never mount it.
import { Extension } from "@tiptap/core";
import { closeHistory } from "@tiptap/pm/history";
import { Selection, TextSelection, NodeSelection } from "@tiptap/pm/state";
import { t, te } from "../i18n.js";
import { DragScroll } from "./drag-scroll.js";

// Six-dot braille cell: reads as a drag grip without letter-spacing tricks.
const GRIP = "⠿";

// Top-level (depth 0) block index whose DOM box contains clientY, else -1.
export function topLevelIndexAtY(editor, clientY) {
  const { view, state } = editor;
  let index = 0;
  let found = -1;
  let nearest = { index: -1, distance: Infinity };
  state.doc.forEach((_node, offset) => {
    const dom = view.nodeDOM(offset);
    if (dom && dom.getBoundingClientRect) {
      const r = dom.getBoundingClientRect();
      if (clientY >= r.top && clientY <= r.bottom) found = index;
      const d = Math.min(Math.abs(clientY - r.top), Math.abs(clientY - r.bottom));
      if (d < nearest.distance) nearest = { index, distance: d };
    }
    index += 1;
  });
  return found !== -1 ? found : nearest.distance < 24 ? nearest.index : -1;
}

export function topLevelIndexAtSelection(editor) {
  const $from = editor.state.selection.$from;
  return $from.depth === 0 ? Math.min($from.index(0), editor.state.doc.childCount - 1) : $from.index(0);
}

function topLevelAt(state, index) {
  if (index < 0 || index >= state.doc.childCount) return null;
  const node = state.doc.child(index);
  let offset = 0;
  for (let i = 0; i < index; i++) offset += state.doc.child(i).nodeSize;
  return { node, from: offset, to: offset + node.nodeSize };
}

function focusInto(editor, tr, pos) {
  try {
    tr.setSelection(TextSelection.near(tr.doc.resolve(pos), 1));
  } catch (_e) {
    try { tr.setSelection(NodeSelection.create(tr.doc, pos)); } catch (_e2) { /* leave selection */ }
  }
  editor.view.dispatch(tr);
  editor.commands.focus();
}

// The caret, or what the person had selected, goes along with a block that is moved by `shift`. Of a selection that
// reaches outside the block only the end inside it is left, as a caret. False: it was not in the block.
function goAlong(tr, { selection }, block, shift) {
  if (selection instanceof NodeSelection && selection.from >= block.from && selection.to <= block.to) {
    tr.setSelection(NodeSelection.create(tr.doc, selection.from + shift));
    return true;
  }
  if (!(selection instanceof TextSelection)) return false;
  const ends = [selection.anchor, selection.head].filter((pos) => pos > block.from && pos < block.to);
  if (!ends.length) return false;
  tr.setSelection(TextSelection.create(tr.doc, ends[0] + shift, ends.at(-1) + shift));
  return true;
}

// Move top-level block `from` so it lands at top-level index `to` (index in the
// document AFTER removal, i.e. 0 puts it first, childCount-1 puts it last).
export function moveTopLevel(editor, from, to) {
  const { state } = editor;
  const count = state.doc.childCount;
  if (from < 0 || from >= count) return false;
  const target = Math.max(0, Math.min(to, count - 1));
  if (target === from) return false;
  const src = topLevelAt(state, from);
  let tr = state.tr.delete(src.from, src.to);
  let insertAt = 0;
  for (let i = 0; i < target; i++) insertAt += tr.doc.child(i).nodeSize;
  tr = tr.insert(insertAt, src.node);
  if (goAlong(tr, state, src, insertAt - src.from)) {
    editor.view.dispatch(tr);
    editor.commands.focus();
  } else focusInto(editor, tr, insertAt + 1);
  return true;
}

export function duplicateTopLevel(editor, index) {
  const { state } = editor;
  const src = topLevelAt(state, index);
  if (!src) return false;
  // A duplicate must not carry the source block id or the diff would see two of the same block.
  const copy = src.node.type.create({ ...src.node.attrs, bpId: null }, src.node.content, src.node.marks);
  const tr = state.tr.insert(src.to, copy);
  focusInto(editor, tr, src.to + 1);
  return true;
}

export function deleteTopLevel(editor, index) {
  const { state } = editor;
  const src = topLevelAt(state, index);
  if (!src) return false;
  let tr = state.tr.delete(src.from, src.to);
  if (tr.doc.childCount === 0) tr = tr.insert(0, state.schema.nodes.paragraph.create());
  focusInto(editor, tr, Math.min(src.from + 1, tr.doc.content.size - 1));
  return true;
}

export function insertParagraphAfter(editor, index) {
  const { state } = editor;
  const src = topLevelAt(state, index);
  if (!src) return false;
  const tr = state.tr.insert(src.to, state.schema.nodes.paragraph.create());
  focusInto(editor, tr, src.to + 1);
  return true;
}

// The blocks the block menu offers "Turn into" for, and the others the keys turn with every word kept. Any other block has
// something a heading has no place for, such as a callout's title, a note's label or a card's picture.
const MENU_TURNS = ["paragraph", "heading", "bulletList", "orderedList"];
const KEY_TURNS = new Set([...MENU_TURNS, "taskList", "blockquote", "pullquote", "ingress", "eyebrow", "byline"]);

// The one rule for the turn-into keys and the palette's "Turn into" rows. With `index` it is about that whole top-level
// block, which turnTopLevelInto turns; without, about the lines the selection stands in, which Tiptap's own commands
// turn (also inside a section or a tab). A quote with a name under it stays: the name would go.
export function canTurn(editor, index = null) {
  const { state } = editor;
  const block = index == null ? null : topLevelAt(state, index);
  if (index != null && !(block && KEY_TURNS.has(block.node.type.name))) return false;
  const { from, to } = block || state.selection;
  let lines = 0;
  let kept = true;
  state.doc.nodesBetween(from, to, (node) => {
    if (!node.isTextblock) return true;
    lines += 1;
    if (!KEY_TURNS.has(node.type.name) || node.attrs.cite) kept = false;
    return false;
  });
  return kept && lines > 0;
}

// Tiptap's own turn-into keys ask first. True: the key is taken and nothing happens. False: it goes on to Tiptap, which
// also decides what counts as the key (AltGr+2 on Windows is a letter, not Mod-Alt-2).
export const TurnKeys = Extension.create({
  name: "bpTurnKeys",
  priority: 1000,
  addKeyboardShortcuts() {
    const keys = [0, 1, 2, 3, 4, 5, 6].map((digit) => `Mod-Alt-${digit}`).concat([7, 8, 9].map((digit) => `Mod-Shift-${digit}`));
    return Object.fromEntries(keys.map((key) => [key, () => !canTurn(this.editor)]));
  },
});

// Before a turn from the block menu, which can stand on another block than the caret: the caret stays where it is in this
// block, or goes to the end of its text. Nothing is left selected, so the next letter erases nothing.
function caretInBlock(editor, index) {
  const { state } = editor;
  const block = topLevelAt(state, index);
  if (!block) return;
  const { $head } = state.selection;
  const here = $head.parent.isTextblock && $head.pos > block.from && $head.pos < block.to;
  const caret = here ? TextSelection.create(state.doc, $head.pos) : Selection.findFrom(state.doc.resolve(block.to), -1, true);
  if (caret && !caret.eq(state.selection)) editor.view.dispatch(state.tr.setSelection(caret));
}

// "Turn into" for prose blocks. Non-prose targets are handled by the caller through the slash insert path.
export function turnTopLevelInto(editor, index, kind, { quoteType = "blockquote" } = {}) {
  const { state } = editor;
  const src = topLevelAt(state, index);
  if (!src) return false;
  // Select the block's text from its first to its last inline position. A raw
  // src.from + 1 lands BETWEEN a list and its first item (no inline content
  // there), so "Turn into → Checklist / Numbered list" on a list did nothing; and
  // a list converts as a whole only when the selection spans all its items.
  const first = Selection.findFrom(state.doc.resolve(src.from), 1, true);
  const last = Selection.findFrom(state.doc.resolve(src.to), -1, true);
  const range = first && last && first.from >= src.from && last.to <= src.to
    ? { from: first.from, to: src.node.isTextblock ? first.from : last.to }
    : Math.min(src.from + 1, src.to - 1);
  const chain = editor.chain().setTextSelection(range);
  const LISTS = ["bulletList", "orderedList", "taskList"];
  // The last part of the same change, so a turn is one undo step of its own.
  const turn = (turned) => turned.command(({ tr }) => {
    // A list turned into another list kind is the SAME block: keep its id, so the
    // save is a same-id replace and references to the block survive.
    const id = src.node.attrs?.bpId;
    const after = id && LISTS.includes(src.node.type.name) ? topLevelAt(tr, index) : null;
    if (after && LISTS.includes(after.node.type.name) && after.node.attrs.bpId == null &&
        "bpId" in after.node.attrs) {
      tr.setNodeMarkup(after.from, undefined, { ...after.node.attrs, bpId: id });
    }
    // The selection above was only for the turn. The person's own is followed through every step of it.
    closeHistory(tr).setSelection(state.selection.map(tr.doc, tr.mapping));
    return true;
  }).run();
  // Paragraph <-> quote (owner ruling 2026-10-03 #62): both hold the same inline
  // content, so the block is swapped in place with its id kept — the save is a
  // same-id replace-block, never a remove + insert that would orphan references.
  const swapTextblock = (typeName) => {
    const type = state.schema.nodes[typeName];
    if (!type || !src.node.isTextblock) return false;
    let node;
    try {
      node = type.create({ bpId: src.node.attrs?.bpId ?? null, bpType: typeName }, src.node.content);
    } catch (_e) {
      return false;
    }
    const tr = closeHistory(state.tr.replaceWith(src.from, src.to, node));
    // The same letters stand in the same places, so the person's own selection still fits.
    editor.view.dispatch(tr.setSelection(Selection.fromJSON(tr.doc, state.selection.toJSON())));
    return true;
  };
  switch (kind) {
    case "paragraph":
      return src.node.type.name === "blockquote" || src.node.type.name === "pullquote" ? swapTextblock("paragraph") : turn(chain.setParagraph());
    case "quote":
      // `quoteType`: the quote a field admits (vocabulary.js quoteTypeFor), as `> ` makes.
      return src.node.type.name === quoteType ? true : swapTextblock(quoteType);
    case "h1": return turn(chain.setHeading({ level: 1 }));
    case "h2": return turn(chain.setHeading({ level: 2 }));
    case "h3": return turn(chain.setHeading({ level: 3 }));
    case "h4": return turn(chain.setHeading({ level: 4 }));
    case "h5": return turn(chain.setHeading({ level: 5 }));
    case "h6": return turn(chain.setHeading({ level: 6 }));
    case "bullet": return src.node.type.name === "bulletList" ? true : turn(chain.toggleBulletList());
    case "ordered": return src.node.type.name === "orderedList" ? true : turn(chain.toggleOrderedList());
    case "task": return src.node.type.name === "taskList" ? true : turn(chain.toggleTaskList());
    default: return false;
  }
}

export const TURN_INTO = [
  { kind: "paragraph", label: "Text", glyph: "¶" },
  { kind: "h1", label: "Heading 1", glyph: "H1" },
  { kind: "h2", label: "Heading 2", glyph: "H2" },
  { kind: "h3", label: "Heading 3", glyph: "H3" },
  { kind: "h4", label: "Heading 4", glyph: "H4" },
  { kind: "h5", label: "Heading 5", glyph: "H5" },
  { kind: "h6", label: "Heading 6", glyph: "H6" },
  { kind: "bullet", label: "Bulleted list", glyph: "•" },
  { kind: "ordered", label: "Numbered list", glyph: "1." },
  { kind: "task", label: "Checklist", glyph: "☑" },
  { kind: "quote", label: "Quote", glyph: "❝" },
];

// The tokens .bp-block-menu paints with (styles.css), carried onto the
// portalled menu from its host.
const MENU_TOKENS = [
  "--paper-chrome-bg", "--paper-chrome-border", "--paper-ink", "--paper-ink-soft",
  "--paper-rule", "--paper-edit-hover", "--bp-tone-danger-fg", "--paper-font-sans",
];

export class BlockHandle {
  // host: the <bp-paper-canvas> element (position: relative via CSS).
  // openSlash(): host callback that opens the slash menu at the caret.
  // canSaveMaster(node) / saveMaster(node): optional paper-masters seam — when
  // canSaveMaster answers true the menu offers "Save as master".
  // canEdit(node) / edit(pos): optional — when canEdit answers true the menu offers
  // "Edit" first (a declared object block's field editor).
  constructor({ host, editor, openSlash, canSaveMaster, saveMaster, canEdit, edit }) {
    this._host = host;
    this._editor = editor;
    this._openSlash = openSlash;
    this._canSaveMaster = typeof canSaveMaster === "function" ? canSaveMaster : () => false;
    this._saveMaster = typeof saveMaster === "function" ? saveMaster : () => false;
    this._canEdit = typeof canEdit === "function" ? canEdit : () => false;
    this._edit = typeof edit === "function" ? edit : () => false;
    this._index = -1;
    this._menu = null;
    this._drag = null;
    this._endDrag = null; // set from the press on the grip until its drag is over
    this._hideTimer = null;
    this._el = document.createElement("div");
    this._el.className = "bp-block-handle";
    this._el.style.display = "none";
    this._el.innerHTML = `<button type="button" class="bp-block-handle__btn bp-block-handle__add" title="${te("Add a block below (click)")}" aria-label="${te("Add a block below")}">+</button><button type="button" class="bp-block-handle__btn bp-block-handle__grip" title="${te("Drag to move · click for options")}" aria-label="${te("Block options")}">${GRIP}</button>`;
    this._drop = document.createElement("div");
    this._drop.className = "bp-block-drop";
    this._drop.style.display = "none";
    host.appendChild(this._el);
    host.appendChild(this._drop);

    this._onMove = (e) => this._track(e);
    this._onLeave = () => this._scheduleHide();
    this._onScroll = () => { this._reposition(); this._placeMenu(); };
    this._onResize = () => this._placeMenu();
    this._onDocDown = (e) => { if (this._menu && !this._menu.contains(e.target) && !this._el.contains(e.target)) this._closeMenu(); };
    host.addEventListener("mousemove", this._onMove);
    host.addEventListener("mouseleave", this._onLeave);
    window.addEventListener("scroll", this._onScroll, true);
    document.addEventListener("mousedown", this._onDocDown, true);
    this._el.addEventListener("mouseenter", () => this._cancelHide());
    this._el.addEventListener("mouseleave", () => this._scheduleHide());
    this._el.querySelector(".bp-block-handle__add").addEventListener("mousedown", (e) => e.preventDefault());
    this._el.querySelector(".bp-block-handle__add").addEventListener("click", () => this._add());
    const grip = this._el.querySelector(".bp-block-handle__grip");
    grip.addEventListener("pointerdown", (e) => this._startDrag(e));

    // A touch screen has no hover, so the handle never appeared there and a touch
    // author had no Duplicate / Move / Delete for a block (task-be754bd628311c5f).
    // There it follows the CARET: the block the author is in shows its handle.
    this._touch = typeof window !== "undefined" && typeof window.matchMedia === "function" &&
      window.matchMedia("(hover: none)").matches;
    this._onSelection = () => this._followCaret();
    if (this._touch && editor && typeof editor.on === "function") {
      this._el.classList.add("bp-block-handle--touch");
      editor.on("selectionUpdate", this._onSelection);
      editor.on("focus", this._onSelection);
    }
  }

  _followCaret() {
    if (this._drag || this._menu || !this._editor || this._editor.isDestroyed) return;
    const index = topLevelIndexAtSelection(this._editor);
    if (index === -1) { this.hide(); return; }
    this._index = index;
    this._reposition();
  }

  destroy() {
    this._endDrag?.();
    this._cancelHide();
    this._closeMenu();
    if (this._touch && this._editor && typeof this._editor.off === "function") {
      this._editor.off("selectionUpdate", this._onSelection);
      this._editor.off("focus", this._onSelection);
    }
    this._host.removeEventListener("mousemove", this._onMove);
    this._host.removeEventListener("mouseleave", this._onLeave);
    window.removeEventListener("scroll", this._onScroll, true);
    document.removeEventListener("mousedown", this._onDocDown, true);
    this._el.remove();
    this._drop.remove();
  }

  hide() { this._el.style.display = "none"; this._index = -1; }

  _cancelHide() { if (this._hideTimer) { clearTimeout(this._hideTimer); this._hideTimer = null; } }
  _scheduleHide() {
    this._cancelHide();
    this._hideTimer = setTimeout(() => { if (!this._menu && !this._drag) this.hide(); }, 250);
  }

  _track(e) {
    if (this._drag || this._menu) return;
    if (!this._editor || this._editor.isDestroyed) return;
    const index = topLevelIndexAtY(this._editor, e.clientY);
    if (index === -1) { this._scheduleHide(); return; }
    this._cancelHide();
    this._index = index;
    this._reposition();
  }

  _reposition() {
    if (this._index < 0 || !this._editor || this._editor.isDestroyed) return;
    const { view, state } = this._editor;
    const block = topLevelAt(state, this._index);
    if (!block) { this.hide(); return; }
    const dom = view.nodeDOM(block.from);
    if (!dom || !dom.getBoundingClientRect) { this.hide(); return; }
    const r = dom.getBoundingClientRect();
    const h = this._host.getBoundingClientRect();
    const line = Math.min(parseFloat(getComputedStyle(dom).lineHeight) || 24, r.height);
    // The gutter sits LEFT of the block's text, never over it: a handle clamped onto
    // the text start would take the click aimed at a block's first word. Where no
    // gutter exists (the block starts within 52px of the viewport edge — a phone),
    // there is no handle; the slash menu and the keyboard still add blocks.
    // On a touch screen with no gutter the handle sits at the block's top-right
    // corner instead, with 44px targets (CSS: .bp-block-handle--touch).
    if (r.left - 52 < 0) {
      if (!this._touch) { this.hide(); return; }
      this._el.style.display = "flex";
      this._el.style.top = `${r.top - h.top + this._host.scrollTop}px`;
      this._el.style.left = `${Math.max(0, r.right - h.left - 92)}px`;
      return;
    }
    this._el.style.display = "flex";
    this._el.style.top = `${r.top - h.top + this._host.scrollTop + Math.max(0, (line - 22) / 2)}px`;
    this._el.style.left = `${r.left - h.left - 52}px`;
  }

  _add() {
    const index = this._index;
    if (index < 0) return;
    insertParagraphAfter(this._editor, index);
    if (typeof this._openSlash === "function") this._openSlash();
  }

  // ── drag to move ───────────────────────────────────────────────────────────
  _startDrag(e) {
    if (e.button !== 0 || this._index < 0) return;
    e.preventDefault();
    this._endDrag?.();
    const grip = e.currentTarget;
    const startY = e.clientY;
    const source = this._index;
    let y = startY;
    let moved = false;
    let target = null;
    const aim = () => {
      target = this._dropTargetAt(y, scroll.edges);
      this._showDrop(target);
    };
    const scroll = new DragScroll({ host: this._host, content: this._editor.view.dom, startY, onScroll: aim });
    const onMove = (ev) => {
      if (!moved && Math.abs(ev.clientY - startY) < 4) return;
      moved = true;
      this._drag = { source };
      this._el.classList.add("bp-block-handle--dragging");
      y = ev.clientY;
      scroll.move(y);
      aim();
    };
    // Released, cancelled by the browser, or the handle is removed: the drag leaves nothing behind.
    const end = () => {
      scroll.stop();
      grip.removeEventListener("pointermove", onMove);
      grip.removeEventListener("pointerup", onUp);
      grip.removeEventListener("pointercancel", end);
      if (grip.hasPointerCapture?.(e.pointerId)) grip.releasePointerCapture(e.pointerId);
      this._drop.style.display = "none";
      this._el.classList.remove("bp-block-handle--dragging");
      this._drag = null;
      this._endDrag = null;
    };
    const onUp = () => {
      end();
      if (!moved) { this._openMenu(); return; }
      if (target && target.index !== source) {
        // target.index is the boundary index in the ORIGINAL doc; after removal, boundaries above the source shift down by one.
        const to = target.index > source ? target.index - 1 : target.index;
        moveTopLevel(this._editor, source, to);
        this._index = to;
        this._reposition();
      }
    };
    this._endDrag = end;
    grip.setPointerCapture?.(e.pointerId);
    grip.addEventListener("pointermove", onMove);
    grip.addEventListener("pointerup", onUp);
    grip.addEventListener("pointercancel", end);
  }

  // Boundary index (0..childCount) nearest to clientY: dropping at boundary i puts the block before child i.
  // With `edges` ({ top, bottom } of what the reader sees), a boundary in sight comes first.
  // Top-level blocks stand one below the other, so the nearest is found by halving: this runs on
  // every frame of a scroll, and measuring all the blocks of a long paper there would stutter.
  _dropTargetAt(clientY, edges = null) {
    const { view, state } = this._editor;
    const count = state.doc.childCount;
    const y = edges ? Math.max(edges.top, Math.min(clientY, edges.bottom)) : clientY;
    const starts = [];
    state.doc.forEach((_node, offset) => starts.push(offset));
    const rects = new Map();
    // The box of block i, null when it has none (not drawn, display: none).
    const rect = (i) => {
      if (!rects.has(i)) {
        const r = view.nodeDOM(starts[i])?.getBoundingClientRect?.();
        rects.set(i, r && (r.width || r.height) ? r : null);
      }
      return rects.get(i);
    };
    const boxFrom = (i, step) => {
      while (i >= 0 && i < count && !rect(i)) i += step;
      return i;
    };
    // The first block that ends at or below y.
    let found = count;
    for (let low = 0, high = count; low < high;) {
      const middle = (low + high) >> 1;
      const i = boxFrom(middle, 1);
      if (i >= high) high = middle;
      else if (rect(i).bottom >= y) { found = i; high = middle; }
      else low = i + 1;
    }
    let best = null;
    for (const i of [boxFrom(found - 1, -1), found, boxFrom(found + 1, 1)]) {
      const r = i >= 0 && i < count ? rect(i) : null;
      if (!r) continue;
      for (const [index, at] of [[i, r.top], [i + 1, r.bottom]]) {
        const distance = Math.abs(y - at);
        // Blocks end at parts of a pixel, and `edges` may be rounded to whole ones.
        const inSight = !edges || (at > edges.top - 1 && at < edges.bottom + 1);
        if (!best || (inSight && !best.inSight) || (inSight === best.inSight && distance < best.distance)) best = { index, y: at, distance, inSight };
      }
    }
    return best;
  }

  _showDrop(target) {
    if (!target) { this._drop.style.display = "none"; return; }
    const h = this._host.getBoundingClientRect();
    const body = this._editor.view.dom.getBoundingClientRect();
    this._drop.style.display = "block";
    this._drop.style.top = `${target.y - h.top + this._host.scrollTop - 1}px`;
    this._drop.style.left = `${body.left - h.left}px`;
    this._drop.style.width = `${body.width}px`;
  }

  // ── block menu ─────────────────────────────────────────────────────────────
  _openMenu() {
    this._closeMenu();
    const index = this._index;
    if (index < 0) return;
    const menu = document.createElement("div");
    menu.className = "bp-block-menu";
    menu.setAttribute("role", "menu");
    menu.setAttribute("aria-label", t("Block options"));
    const node = this._editor.state.doc.child(index);
    const prose = MENU_TURNS.includes(node.type.name);
    // A role=menu owns menuitems, grouped (axe aria-required-children): each
    // visible heading names its role=group, and the heading itself is hidden
    // from the tree so it is not read twice.
    // Labels are English keys, shown in the viewer's language (escaped: a
    // translation is text, never markup).
    const item = (label, glyph, action, extra = "") => `<button type="button" role="menuitem" class="bp-block-menu__item ${extra}" data-action="${action}"><span class="bp-block-menu__glyph" aria-hidden="true">${glyph}</span>${te(label)}</button>`;
    const group = (title, items) => `<div role="group" aria-label="${te(title)}"><div class="bp-block-menu__group" aria-hidden="true">${te(title)}</div>${items.join("")}</div>`;
    menu.innerHTML = [
      prose ? group("Turn into", TURN_INTO.map((t) => item(t.label, t.glyph, "turn:" + t.kind))) : "",
      group("Block", [
        this._canEdit(node) ? item("Edit", "✎", "edit") : "",
        item("Duplicate", "⧉", "duplicate"),
        item("Move up", "↑", "up"),
        item("Move down", "↓", "down"),
        this._canSaveMaster(node) ? item("Save as master", "★", "save-master") : "",
        item("Delete", "✕", "delete", "bp-block-menu__item--danger"),
      ]),
    ].join("");
    menu.addEventListener("mousedown", (e) => e.preventDefault());
    menu.addEventListener("click", (e) => {
      const btn = e.target.closest("[data-action]");
      if (!btn) return;
      this._runAction(btn.dataset.action, index);
      this._closeMenu();
    });
    menu.addEventListener("keydown", (e) => { if (e.key === "Escape") { e.preventDefault(); this._closeMenu(); this._editor.commands.focus(); } });
    // A BODY PORTAL, like the slash and [[ menus: fixed positioning inside the
    // editor panel would resolve against any containing block the panel grows
    // (transform, filter, contain) and the canvas host clips with
    // overflow:auto. Out of the host it loses the surface-scoped --paper-*
    // tokens, so the ones it paints with are copied from the host as resolved
    // there: the menu keeps the canvas theme in both modes.
    for (const name of MENU_TOKENS) {
      const value = getComputedStyle(this._host).getPropertyValue(name);
      if (value) menu.style.setProperty(name, value.trim());
    }
    document.body.appendChild(menu);
    this._menu = menu;
    this._placeMenu();
    window.addEventListener("resize", this._onResize);
    const first = menu.querySelector("[data-action]");
    if (first) first.focus();
  }

  // The menu is placed in the VIEWPORT (task-be754bd628311c5f): on a phone it
  // opened under a handle near the right/bottom edge and ran off both, and the
  // host's overflow:auto canvas clipped it, so no item was reachable.
  // position:fixed escapes that clip; the menu is clamped inside the viewport
  // with a margin, flips above the handle when there is no room below, and is
  // capped to the viewport height (it scrolls inside). With room, it sits where
  // it always did: just under the handle, aligned with its left edge.
  _placeMenu() {
    const menu = this._menu;
    if (!menu) return;
    const margin = 8;
    const gap = 4;
    const vw = window.innerWidth || document.documentElement.clientWidth || 0;
    const vh = window.innerHeight || document.documentElement.clientHeight || 0;
    const r = this._el.getBoundingClientRect();
    menu.style.position = "fixed";
    menu.style.maxHeight = `${Math.max(0, vh - 2 * margin)}px`;
    menu.style.overflowY = "auto";
    const m = menu.getBoundingClientRect();
    const mw = m.width;
    const mh = Math.min(m.height, Math.max(0, vh - 2 * margin));
    const left = Math.max(margin, Math.min(r.left, vw - margin - mw));
    let top = r.bottom + gap;
    if (top + mh > vh - margin) {
      const above = r.top - gap - mh;
      top = above >= margin ? above : Math.max(margin, vh - margin - mh);
    }
    menu.style.left = `${left}px`;
    menu.style.top = `${top}px`;
  }

  _closeMenu() {
    window.removeEventListener("resize", this._onResize);
    if (this._menu) { this._menu.remove(); this._menu = null; }
  }

  _runAction(action, index) {
    if (action.startsWith("turn:")) {
      caretInBlock(this._editor, index);
      turnTopLevelInto(this._editor, index, action.slice(5));
      this._editor.commands.focus(); // the menu had it
      return;
    }
    if (action === "edit") {
      // Hide first: the editor that opens takes focus, and the handle must not linger.
      this._index = -1;
      this.hide();
      let pos = 0;
      for (let i = 0; i < index && i < this._editor.state.doc.childCount; i++) pos += this._editor.state.doc.child(i).nodeSize;
      if (index >= 0 && index < this._editor.state.doc.childCount) this._edit(pos);
      return;
    }
    if (action === "save-master") {
      const node = index >= 0 && index < this._editor.state.doc.childCount
        ? this._editor.state.doc.child(index)
        : null;
      if (node) this._saveMaster(node);
    } else if (action === "duplicate") duplicateTopLevel(this._editor, index);
    else if (action === "up") moveTopLevel(this._editor, index, index - 1);
    else if (action === "down") moveTopLevel(this._editor, index, index + 1);
    else if (action === "delete") deleteTopLevel(this._editor, index);
    this._index = -1;
    this.hide();
  }
}
