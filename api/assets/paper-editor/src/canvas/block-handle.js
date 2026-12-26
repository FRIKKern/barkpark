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
import { tiptapToBlock } from "../convert.js";
import { t, te } from "../i18n.js";
import { isList, isListItem } from "../portable-text-boundary.js";
import { parseVocabulary, quoteTypeFor } from "./vocabulary.js";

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

// One top-level block after one step of a change. Null: the step took it out, or put something else in its place.
// `block`: { node, from, to }. `map`: the step's. `doc`: the document after it.
function afterStep({ node, from, to }, map, doc) {
  let swap = null; // the step replaced all of the block
  map.forEach((start, end, newStart, newEnd) => { if (start <= from && end >= to) swap = { start, end, newStart, newEnd }; });
  let at;
  if (swap) {
    // A picture or another block without words is swapped for itself when a setting of it, or its first id, is written.
    const now = swap.start === from && swap.end === to ? doc.nodeAt(swap.newStart) : null;
    const id = node.attrs.bpId;
    const same = now?.nodeSize === swap.newEnd - swap.newStart &&
      (id != null ? now.attrs.bpId === id : now.type === node.type && now.content.eq(node.content));
    if (!same) return null;
    at = swap.newStart;
  } else {
    at = map.map(from, 1);
    const $at = doc.resolve(at);
    if ($at.depth) { // a box was put round it, such as a list; or it was joined to the block above, and is gone
      if ($at.before(1) !== map.map(from, -1)) return null;
      at = $at.before(1);
    }
  }
  const now = doc.nodeAt(at);
  return now && { node: now, from: at, to: at + now.nodeSize };
}

// Answers where row `row` of `before` stands in `after`: { row, stays }, or null when that block is gone or can't be
// told from another. `changes`: the transactions between the two, or null when they are not known.
//
//   small steps                    ─► followed through each step, with or without an id, also when two have the same id
//   all replaced, or taken out     ─► the same node object, or else the same id, if only one block has it both
//   here and put in there             before and after (`stays`: false)
function follower(before, changes, after) {
  return (row) => {
    let block = topLevelAt({ doc: before }, row);
    let doc = before;
    let stays = !!(block && changes);
    for (const tr of stays ? changes : []) for (let i = 0; stays && i < tr.steps.length; i++) {
      const next = tr.docs[i + 1] || tr.doc;
      const now = afterStep(block, tr.mapping.maps[i], next);
      if (now) { block = now; doc = next; } else stays = false;
    }
    if (stays) return { row: after.resolve(block.from).index(0), stays };
    const id = block?.node.attrs.bpId;
    for (const same of block ? [(node) => node === block.node, (node) => id != null && node.attrs.bpId === id] : []) {
      const [was, is] = [doc, after].map((each) => each.content.content.flatMap((node, i) => (same(node) ? [i] : [])));
      if (was.length === 1 && is.length === 1) return { row: is[0], stays };
    }
    return null;
  };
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
// `caretStays`: the caret stays where it is, also in another block, and the caller gives the focus.
export function moveTopLevel(editor, from, to, { caretStays = false } = {}) {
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
  const along = goAlong(tr, state, src, insertAt - src.from);
  if (caretStays) editor.view.dispatch(tr);
  else if (along) {
    editor.view.dispatch(tr);
    editor.commands.focus();
  } else focusInto(editor, tr, insertAt + 1);
  return true;
}

export function duplicateTopLevel(editor, index, { caretStays = false } = {}) {
  const { state } = editor;
  const src = topLevelAt(state, index);
  if (!src) return false;
  // A duplicate must not carry the source block id or the diff would see two of the same block.
  const copy = src.node.type.create({ ...src.node.attrs, bpId: null }, src.node.content, src.node.marks);
  const tr = state.tr.insert(src.to, copy);
  if (caretStays) editor.view.dispatch(tr);
  else focusInto(editor, tr, src.to + 1);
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
const MENU_TURNS = ["paragraph", "heading", "bulletList", "orderedList", "taskList"];
export const QUOTES = new Set(["blockquote", "pullquote"]);
const KEY_TURNS = new Set([...MENU_TURNS, ...QUOTES, "ingress", "eyebrow", "byline"]);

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

// An item can store a block the page does not show, such as a picture under its words (convert.js). As text it would go.
function storesMore(list, item) {
  const { items } = tiptapToBlock({ type: "doc", content: [{ type: list.type.name, content: [item.toJSON()] }] }, null, "list");
  return (items[0]?.children?.length ?? 0) > item.childCount - 1;
}

// Every list item with a line between `from` and `to` becomes a block of `type` (a paragraph, or a heading with its level
// in `attrs`), in reading order, with all that is in the line. What stands under it, and is not between the two, goes on
// as a list. The first line of a list that is turned whole keeps the list's id; the others are new blocks. False: an
// item can't be kept whole, and `tr` is as it was.
function itemsToBlocks(tr, from, to, type, attrs = {}) {
  const lines = [];
  const lists = new Map(); // by its place: { id, first, left }, `left` being its lines that are not turned
  let whole = true;
  tr.doc.nodesBetween(from, to, (node, pos) => {
    if (!node.isTextblock) return true;
    const $line = tr.doc.resolve(pos + 1);
    if (!isListItem($line.node(-1))) return false;
    lines.push($line.pos);
    if (storesMore($line.node(-2), $line.node(-1))) whole = false;
    let depth = 1;
    while (!isList($line.node(depth))) depth += 1;
    const place = $line.before(depth);
    if (!lists.has(place)) {
      let left = 0;
      $line.node(depth).descendants((each) => { if (each.isTextblock) left += 1; });
      lists.set(place, { id: $line.node(depth).attrs.bpId, first: $line.pos, left });
    }
    lists.get(place).left -= 1;
    return false;
  });
  if (!whole) return false;
  const before = tr.steps.length;
  const now = (pos) => tr.doc.resolve(tr.mapping.slice(before).map(pos));
  for (const line of lines) {
    // Out of one list at a time, together with all that follows in its item: an item can't begin with a list.
    for (let $line = now(line); isListItem($line.node(-1)); $line = now(line)) {
      const depth = $line.depth - 1;
      tr.lift($line.blockRange(tr.doc.resolve($line.end(depth) - 1)), depth - 2);
    }
  }
  const kept = new Map([...lists.values()].filter(({ left }) => !left).map(({ first, id }) => [first, id]));
  for (const line of lines) {
    // Also for the new ones: an undo then takes away the id a save has given them.
    const $line = now(line);
    const bpId = kept.get(line) ?? null;
    tr.setNodeMarkup($line.before(), type, { ...$line.parent.attrs, ...attrs, bpId, bpType: bpId == null ? null : type.name });
  }
  return true;
}

// The lines the selection stands in, the same ones canTurn asks about.
export function selectedLines({ doc, selection }) {
  const lines = [];
  doc.nodesBetween(selection.from, selection.to, (node, pos, parent) => {
    if (!node.isTextblock) return true;
    lines.push({ node, pos, inList: isListItem(parent) });
    return false;
  });
  return lines;
}

// Whether a line is a `name` already. The line of a list item is a paragraph of the list's, not one of the page's.
export const isLineOf = ({ node, inList }, name, { level } = {}) =>
  !inList && node.type.name === name && (level === undefined || node.attrs.level === level);

// Whether turnLinesInto would turn every one of `lines`. One that can't be turned holds the others back.
export function canTurnLines({ doc, schema }, lines, name, attrs) {
  const type = schema.nodes[name];
  return !!type && lines.length > 0 && lines.every((line) => {
    if (isLineOf(line, name, attrs)) return true;
    const { node, pos, inList } = line;
    if (!KEY_TURNS.has(node.type.name) || node.attrs.cite || !type.validContent(node.content)) return false;
    const $line = doc.resolve(pos + 1);
    // Only a block of the page is made a quote, not one in a list or a section.
    if (QUOTES.has(name) && $line.depth !== 1) return false;
    let depth = $line.depth;
    if (inList) {
      if (storesMore($line.node(-2), $line.node(-1))) return false;
      depth = 1;
      while (!isList($line.node(depth))) depth += 1;
    }
    // A block of the document's template, such as its title, is not turned along with others.
    if ($line.node(depth).attrs.locked === true) return false;
    const index = $line.index(depth - 1);
    return $line.node(depth - 1).canReplaceWith(index, index + 1, type);
  });
}

// Every selected line that is not a `name` yet becomes one, in one change, or none does. A block keeps its id.
export function turnLinesInto(editor, name, attrs) {
  const { state } = editor;
  const lines = selectedLines(state);
  if (!canTurnLines(state, lines, name, attrs)) return false;
  const { from, to } = state.selection;
  const type = state.schema.nodes[name];
  const items = lines.some(({ inList }) => inList);
  return editor.chain().focus().command(({ tr }) => {
    closeHistory(tr); // an undo step of its own, as from the block menu
    if (items) itemsToBlocks(tr, from, to, type, attrs);
    for (const line of lines) {
      if (line.inList || isLineOf(line, name, attrs)) continue;
      const { bpId } = line.node.attrs;
      const at = tr.mapping.map(line.pos + 1) - 1;
      tr.setNodeMarkup(at, type, { ...line.node.attrs, ...attrs, bpType: bpId == null ? null : name });
    }
    return true;
  }).run();
}

// A checklist as a `name` list, with the checklists in it. The ticks go; the ids, and what an item stores that the page
// does not show, stay. A bulleted or a numbered list in it stays what it is, as when those two are turned.
function withoutTicks(node, name) {
  const { listItem, [name]: list } = node.type.schema.nodes;
  const plain = (each) => {
    if (!isList(each) && !isListItem(each)) return each;
    const inside = each.content.content.map(plain);
    if (each.type.name === "taskList") return list.create(each.attrs, inside);
    if (each.type.name !== "taskItem") return each.type.create(each.attrs, inside);
    const source = each.attrs.bpListSource;
    if (!source?.item || typeof source.item !== "object" || Array.isArray(source.item)) return listItem.create(each.attrs, inside);
    const { checked: _tick, ...item } = source.item;
    return listItem.create({ ...each.attrs, bpListSource: { ...source, item } }, inside);
  };
  return plain(node);
}

// A bulleted or a numbered list as a checklist with open items, all with what they store. The lists in it stay what they
// are, a checklist with its ticks too.
function withTicks(node) {
  const { taskList, taskItem } = node.type.schema.nodes;
  return taskList.create(node.attrs, node.content.content.map((item) => taskItem.create({ ...item.attrs, checked: false }, item.content)));
}

// Puts `list` where the same one stands as another kind, in an undo step of its own. The same letters stand in the same
// places, so the person's own selection still fits. False: that kind can't stand there, such as a checklist in a column.
function swapList(editor, from, list) {
  const { state } = editor;
  const $from = state.doc.resolve(from);
  if (!$from.parent.canReplaceWith($from.index(), $from.index() + 1, list.type)) return false;
  const tr = closeHistory(state.tr.replaceWith(from, from + state.doc.nodeAt(from).nodeSize, list));
  editor.view.dispatch(tr.setSelection(Selection.fromJSON(tr.doc, state.selection.toJSON())));
  return true;
}

// Whether a selected line stands in a list of the document's template. Such a list stays as it is, with the lists in it.
export function inLockedList({ doc, selection }) {
  return selectedLines({ doc, selection }).some(({ pos }) => {
    const $line = doc.resolve(pos + 1);
    for (let depth = $line.depth; depth > 0; depth -= 1) if (isList($line.node(depth)) && $line.node(depth).attrs.locked === true) return true;
    return false;
  });
}

const TOGGLED = { toggleBulletList: "bulletList", toggleOrderedList: "orderedList", toggleTaskList: "taskList" };

// The one way to a list: the palette's rows, the host's toolbar, and the keys Mod-Shift-4 to 8. Not in a locked list.
// `name`: Tiptap's own command, which runs where joinLines has nothing to join, or what the caller has instead.
export function toggleLinesList(editor, name, otherwise = () => editor.chain().focus()[name]().run()) {
  const { doc } = editor.state;
  if (inLockedList(editor.state)) return false;
  if (!canTurn(editor) || !joinLines(editor, TOGGLED[name])) return otherwise();
  editor.commands.focus();
  return editor.state.doc !== doc;
}

// Whether toggleLinesList would join the selected lines, and no lock or field rule would hold that back. Null: nothing to join.
export function canJoinLines(editor, name) {
  let can = false;
  const joins = canTurn(editor) && joinLines(editor, TOGGLED[name], (tr) => { can = editor.state.filterTransaction(tr); });
  return joins ? can : null;
}

// Text and a list that stand side by side: one list of the kind `name` with the list's id, each line of text an item in
// its place (an open one in a checklist), and the list's items at their depth. Tiptap's own command puts the list into the
// text's item. False: something else is selected, and Tiptap's goes on.
function joinLines(editor, name, dispatch = (tr) => editor.view.dispatch(tr)) {
  const { state } = editor;
  const { paragraph, taskList, taskItem, listItem, [name]: type } = state.schema.nodes;
  const itemType = type === taskList ? taskItem : listItem;
  const asType = (node) => {
    if (type === taskList) return withTicks(node);
    return node.type === taskList ? withoutTicks(node, name) : type.create(node.attrs, node.content);
  };
  const { parent, startIndex, endIndex, start } = state.selection.$from.blockRange(state.selection.$to);
  const blocks = parent.content.content.slice(startIndex, endIndex);
  const list = blocks.find(isList);
  // The text of an item and the lists under it are one line of a list, not lines side by side.
  if (!list || isListItem(parent) || blocks.every(isList) || !blocks.every((node) => isList(node) || (node.isTextblock && paragraph.validContent(node.content)))) return false;
  if (!parent.canReplaceWith(startIndex, endIndex, type)) return true;
  const tr = closeHistory(state.tr);
  // A list keeps its size as another kind, so the person's own selection still fits. The later steps take it along.
  let pos = start;
  for (const node of blocks) {
    if (isList(node) && node.type !== type) tr.replaceWith(pos, pos + node.nodeSize, asType(node));
    pos += node.nodeSize;
  }
  tr.setSelection(Selection.fromJSON(tr.doc, state.selection.toJSON()));
  for (const node of [...blocks].reverse()) {
    pos -= node.nodeSize;
    if (!isList(node)) {
      tr.setNodeMarkup(pos, paragraph, { ...node.attrs, bpId: null, bpType: null });
      tr.wrap(tr.doc.resolve(pos + 1).blockRange(), [{ type }, { type: itemType, attrs: type === taskList ? { checked: false } : null }]);
    }
    if (node !== blocks.at(-1)) tr.join(pos + tr.doc.nodeAt(pos).nodeSize);
  }
  dispatch(tr.setNodeMarkup(start, type, list.attrs));
  return true;
}

// Mod-Shift-9 in a bulleted or a numbered list: the innermost one that all of the selection stands in becomes a checklist
// where it is. Tiptap's own command takes the items out of it. False: Tiptap's goes on.
function turnListToTicks(editor) {
  const { $from, $to } = editor.state.selection;
  const lists = [];
  for (let depth = $from.sharedDepth($to.pos); depth > 0; depth -= 1) if (isList($from.node(depth))) lists.push(depth);
  if (!lists.length) return joinLines(editor, "taskList");
  if ($from.node(lists[0]).type.name === "taskList") return false;
  swapList(editor, $from.before(lists[0]), withTicks($from.node(lists[0])));
  return true;
}

// Why a turn into `kind` (as in TURN_INTO) that comes to nothing is refused, in the page's language. Null: it is that kind
// already. No `kind`: a typed mark. `index` as in canTurn; a quote is made of the whole block.
export function whyNotTurned(editor, kind, index = kind === "quote" ? topLevelIndexAtSelection(editor) : null) {
  const { state } = editor;
  const lines = selectedLines({ doc: state.doc, selection: index == null ? state.selection : topLevelAt(state, index) })
    .map((line) => ({ ...line, $at: state.doc.resolve(line.pos + 1) }));
  const list = { bullet: "bulletList", ordered: "orderedList", task: "taskList" }[kind];
  const level = /^h[1-6]$/.test(kind) ? Number(kind[1]) : undefined;
  const already = (line) => (list ? line.inList && line.$at.node(-2).type.name === list
    : kind === "quote" ? QUOTES.has(line.node.type.name) : isLineOf(line, level ? "heading" : kind, { level }));
  if (lines.length > 0 && lines.every(already)) return null;
  const inCell = lines.some(({ node }) => ["bpTableCell", "bpTableHeaderCell"].includes(node.type.name));
  const lost = !canTurn(editor) || (index != null && !canTurn(editor, index))
    || (!list && lines.some(({ inList, $at }) => inList && storesMore($at.node(-2), $at.node(-1))));
  if (lost && !inCell) return t("Can't change this: something in it would be lost, such as its title, name or picture.");
  // A block below that may not move holds back a list that would become several blocks.
  const tail = canvasOf(editor)?.getAttribute("data-locked-tail") === "true";
  const locked = ({ inList, $at }) => (inList && tail) || Array.from({ length: $at.depth }, (_, i) => $at.node(i + 1)).some(({ attrs }) => attrs.locked === true);
  if (lines.some(locked)) return t("Can't change this: the document template doesn't allow it.");
  return t("Can't change this: that kind of block can't be used here.");
}

const canvasOf = (editor) => editor.options.element?.closest?.("bp-paper-canvas");

// Says `why` when all that the key or the letter set off is over, if it is `still` so. One message at a time: where the
// boundary for text (portable-text-boundary.js) refused the turn, it has said why.
const waiting = new WeakSet();
export function sayNotTurned(editor, why, still) {
  if (waiting.has(editor)) return;
  waiting.add(editor);
  queueMicrotask(() => {
    waiting.delete(editor);
    const canvas = canvasOf(editor);
    if (!canvas?.isConnected || !still()) return;
    canvas._clearFigureConstraint();
    if (!canvas.querySelector("[data-bp-text-boundary]")) canvas._showHTMLPasteNotice(why);
  });
}

// A turn somebody asked for with a key, in the palette or in the block menu. If the page is as it was afterwards, they
// are told why.
export function askTurn(editor, kind, turn, index) {
  const { doc } = editor.state;
  const why = whyNotTurned(editor, kind, index);
  if (why) canvasOf(editor)?.querySelector("[data-bp-text-boundary]")?.remove(); // of an earlier edit
  const answer = turn();
  if (why) sayNotTurned(editor, why, () => editor.state.doc === doc);
  return answer;
}

// The palette's "Paragraph", Mod-Alt-0, and Mod-Shift-0 over several blocks: the lines the selection stands in become
// text. Tiptap's own command does it for one line that is not an item of a list. It takes the ids of several, and an item
// out of a list without asking whether the list is locked. False: a lock or the field held the change back.
export function turnLinesToText(editor) {
  const { doc } = editor.state;
  const lines = selectedLines(editor.state);
  if (isOneLine(lines)) editor.chain().focus().setParagraph().run();
  else turnLinesInto(editor, "paragraph");
  return editor.state.doc !== doc || lines.every((line) => isLineOf(line, "paragraph"));
}

// The palette's headings, Mod-Alt-1 to 6, and Mod-Shift-1 to 3 over several blocks: the lines the selection stands in, or
// text again when they are that heading already.
export function toggleLinesHeading(editor, level) {
  const lines = selectedLines(editor.state);
  if (isOneLine(lines)) return editor.chain().focus().toggleHeading({ level }).run();
  if (lines.every((line) => isLineOf(line, "heading", { level }))) return turnLinesInto(editor, "paragraph");
  return turnLinesInto(editor, "heading", { level });
}

const isOneLine = (lines) => lines.length === 1 && !lines[0].inList;

// Whether the selection stands in more than one block. A list is one, with the lists in it.
export function inSeveralBlocks(state) {
  const lines = selectedLines(state);
  if (lines.length < 2) return false;
  const $first = state.doc.resolve(lines[0].pos + 1);
  for (let depth = $first.sharedDepth(lines.at(-1).pos + 1); depth > 0; depth -= 1) if (isList($first.node(depth))) return false;
  return true;
}

// Tiptap's own turn-into keys ask first. True: the key is taken and nothing happens. False: it goes on to Tiptap, which
// also decides what counts as the key (AltGr+2 on Windows is a letter, not Mod-Alt-2).
export const TurnKeys = Extension.create({
  name: "bpTurnKeys",
  priority: 1000,
  addKeyboardShortcuts() {
    const keys = [0, 1, 2, 3, 4, 5, 6].map((digit) => `Mod-Alt-${digit}`).concat([7, 8, 9].map((digit) => `Mod-Shift-${digit}`));
    const ask = Object.fromEntries(keys.map((key) => [key, () => !canTurn(this.editor) || inLockedList(this.editor.state)]));
    // A turn that is refused takes the key too: Tiptap's own would leave some of the lines as they are.
    const headings = Object.fromEntries([1, 2, 3, 4, 5, 6].map((level) => [`Mod-Alt-${level}`, () => !canTurn(this.editor) || toggleLinesHeading(this.editor, level) || true]));
    // Taken when there is something to join, also when a lock holds it back. If not, Tiptap's own goes on.
    const join = (name) => {
      let taken = true;
      toggleLinesList(this.editor, name, () => { taken = false; });
      return taken;
    };
    const turns = {
      ...ask,
      ...headings,
      "Mod-Alt-0": () => !canTurn(this.editor) || turnLinesToText(this.editor) || true,
      "Mod-Shift-7": () => ask["Mod-Shift-7"]() || join("toggleOrderedList"),
      "Mod-Shift-8": () => ask["Mod-Shift-8"]() || join("toggleBulletList"),
      "Mod-Shift-9": () => ask["Mod-Shift-9"]() || turnListToTicks(this.editor),
    };
    const kinds = { 0: "paragraph", 7: "ordered", 8: "bullet", 9: "task" };
    return Object.fromEntries(Object.entries(turns).map(([key, turn]) => [key, () => askTurn(this.editor, kinds[key.at(-1)] ?? `h${key.at(-1)}`, turn)]));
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

// Before another item of the block menu: the caret stays where it is, in any block, and nothing is left selected.
function onlyCaret(editor) {
  const { doc, selection, tr } = editor.state;
  if (selection.empty) return;
  const { $head } = selection;
  const caret = $head.parent.inlineContent ? TextSelection.create(doc, $head.pos)
    : Selection.findFrom($head, 1, true) || Selection.findFrom($head, -1, true);
  if (caret) editor.view.dispatch(tr.setSelection(caret));
}

// "Turn into" for prose blocks. Non-prose targets are handled by the caller through the slash insert path.
export function turnTopLevelInto(editor, index, kind, { quoteType = quoteTypeFor(parseVocabulary(canvasOf(editor)?.getAttribute("data-vocabulary"))) } = {}) {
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
  // Tiptap's own commands leave items of a list as they are when there are several, or when lists stand in it.
  const listToBlocks = (name, attrs) => {
    const tr = closeHistory(state.tr);
    if (!itemsToBlocks(tr, src.from, src.to, state.schema.nodes[name], attrs)) return false;
    editor.view.dispatch(tr);
    return true;
  };
  const toHeading = (level) => (isList(src.node) ? listToBlocks("heading", { level }) : turn(chain.setHeading({ level })));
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
  // Tiptap's own command keeps a checklist that stands in the checklist, and takes it apart.
  const toList = (name, toggled) => {
    if (src.node.type.name === name) return true;
    if (src.node.type.name !== "taskList") return turn(toggled());
    return src.node.attrs.locked !== true && swapList(editor, src.from, withoutTicks(src.node, name));
  };
  // Tiptap's own command takes a list with lists in it apart.
  const toTicks = () => {
    if (!isList(src.node)) return turn(chain.toggleTaskList());
    return src.node.type.name === "taskList" || (src.node.attrs.locked !== true && swapList(editor, src.from, withTicks(src.node)));
  };
  switch (kind) {
    case "paragraph":
      if (isList(src.node)) return listToBlocks("paragraph");
      return QUOTES.has(src.node.type.name) ? swapTextblock("paragraph") : turn(chain.setParagraph());
    case "quote":
      // `quoteType`: the quote a field admits (vocabulary.js quoteTypeFor), as `> ` makes.
      return src.node.type.name === quoteType ? true : swapTextblock(quoteType);
    case "h1": return toHeading(1);
    case "h2": return toHeading(2);
    case "h3": return toHeading(3);
    case "h4": return toHeading(4);
    case "h5": return toHeading(5);
    case "h6": return toHeading(6);
    case "bullet": return toList("bulletList", () => chain.toggleBulletList());
    case "ordered": return toList("orderedList", () => chain.toggleOrderedList());
    case "task": return toTicks();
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

// What leaves the caret where it is. After the other items the caret goes somewhere, and the focus with it.
const GIVE_FOCUS_BACK = new Set(["duplicate", "up", "down", "save-master"]);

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
    // Rows of `_doc`. Every change of the document moves them along with their blocks (_follow).
    this._doc = editor?.state?.doc;
    this._index = -1; // the block the handle stands beside
    this._menuRow = -1; // the block the open menu is about
    this._followDrag = null; // the same for a drag, from the press on the grip until it is over
    this._frame = null;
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
    this._onTransaction = (change) => this._follow(change);
    if (typeof editor?.on === "function") editor.on("transaction", this._onTransaction);
    if (this._touch && editor && typeof editor.on === "function") {
      this._el.classList.add("bp-block-handle--touch");
      editor.on("selectionUpdate", this._onSelection);
      editor.on("focus", this._onSelection);
    }
  }

  _followCaret() {
    if (this._drag || this._menu || !this._editor || this._editor.isDestroyed) return;
    this._follow();
    const index = topLevelIndexAtSelection(this._editor);
    if (index === -1) { this.hide(); return; }
    this._index = index;
    this._reposition();
  }

  // The document changed. The block beside the handle, the menu's and the dragged one are found again where they stand
  // now. One that is gone is let go of: the handle hides, the menu closes, the drag ends. Without `change`: in case the
  // document was set back past the editor's own events (pending-resolution.js), before a row is used.
  _follow({ transaction, appendedTransactions = [] } = {}) {
    if (!this._editor || this._editor.isDestroyed) return;
    const before = this._doc;
    const after = this._editor.state.doc;
    if (after === before) return;
    this._doc = after;
    if (this._index < 0 && this._menuRow < 0 && !this._followDrag) return;
    const changes = transaction ? [transaction, ...appendedTransactions] : [];
    const known = changes[0]?.before === before && changes.at(-1).doc === after;
    const find = follower(before, known ? changes : null, after);
    if (this._index >= 0) {
      this._index = find(this._index)?.row ?? -1;
      if (this._index < 0) this.hide();
    }
    if (this._menuRow >= 0) {
      this._menuRow = find(this._menuRow)?.row ?? -1;
      if (this._menuRow < 0) this._leaveMenu();
    }
    this._followDrag?.(find, before.childCount);
    // What is on the screen follows before the next repaint, once for all the changes until then.
    if (this._frame == null && (this._index >= 0 || this._followDrag)) {
      this._frame = requestAnimationFrame(() => {
        this._frame = null;
        this._reposition();
        this._redrawDrop?.();
      });
    }
  }

  // The page can have become read-only, or be gone, since the handle was shown.
  _mayChange() { return !!this._editor && !this._editor.isDestroyed && this._editor.isEditable !== false; }

  destroy() {
    this._endDrag?.();
    if (this._frame != null) cancelAnimationFrame(this._frame);
    this._frame = null;
    if (typeof this._editor?.off === "function") this._editor.off("transaction", this._onTransaction);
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
    this._follow();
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
    this._follow();
    if (!this._mayChange()) return;
    const index = this._index;
    if (index < 0) return;
    insertParagraphAfter(this._editor, index);
    if (typeof this._openSlash === "function") this._openSlash();
  }

  // ── drag to move ───────────────────────────────────────────────────────────
  _startDrag(e) {
    this._follow();
    if (e.button !== 0 || this._index < 0) return;
    e.preventDefault();
    this._endDrag?.();
    const grip = e.currentTarget;
    const startY = e.clientY;
    let source = this._index;
    let y = startY;
    let moved = false;
    let target = null;
    const aim = () => {
      target = this._dropTargetAt(y);
      this._showDrop(target);
    };
    // The document changed: the drag is still about its block, and the line stands between the same two blocks. Only
    // when they have no box is the place nearest to the pointer taken instead.
    this._followDrag = (find, count) => {
      const was = source;
      source = find(was)?.row ?? -1;
      if (source < 0) end();
      else if (target) target = this._dropTargetAfter(target, was, find, count);
    };
    this._redrawDrop = () => {
      if (!moved) return;
      const line = target && this._dropLine(target);
      if (line == null) aim();
      else this._showDrop(target = { ...target, y: line });
    };
    // Another finger can be on the grip too: only the pointer that began the drag moves it and lets go of it.
    const onMove = (ev) => {
      if (ev.pointerId !== e.pointerId) return;
      if (!moved && Math.abs(ev.clientY - startY) < 4) return;
      moved = true;
      this._drag = { source };
      this._el.classList.add("bp-block-handle--dragging");
      y = ev.clientY;
      aim();
    };
    // The keyboard is wherever the focus is, so the window hears Escape first, and nobody else gets it.
    const onKey = (ev) => {
      if (ev.key !== "Escape" && ev.key !== "Esc") return;
      ev.preventDefault();
      ev.stopImmediatePropagation();
      end();
    };
    const onLost = (ev) => { if (ev.pointerId === e.pointerId) end(); };
    // The browser's own menu can take the release. On a touch screen a long press asks for it, and the finger is still down.
    const onContextMenu = () => { if (e.pointerType !== "touch") end(); };
    // Released, called off, cancelled by the browser, or the handle is removed: the drag leaves nothing behind.
    const end = () => {
      grip.removeEventListener("pointermove", onMove);
      grip.removeEventListener("pointerup", onUp);
      grip.removeEventListener("pointercancel", end);
      grip.removeEventListener("lostpointercapture", onLost);
      window.removeEventListener("keydown", onKey, true);
      window.removeEventListener("contextmenu", onContextMenu, true);
      window.removeEventListener("blur", end);
      if (grip.hasPointerCapture?.(e.pointerId)) grip.releasePointerCapture(e.pointerId);
      this._drop.style.display = "none";
      this._el.classList.remove("bp-block-handle--dragging");
      this._drag = null;
      this._endDrag = this._followDrag = this._redrawDrop = null;
    };
    const onUp = (ev) => {
      if (ev.pointerId !== e.pointerId) return;
      this._follow();
      if (!this._endDrag) return; // the block is gone
      end();
      if (!moved) { this._openMenu(); return; }
      if (target && target.index !== source && this._mayChange()) {
        // target.index is the boundary index in the ORIGINAL doc; after removal, boundaries above the source shift down by one.
        const to = target.index > source ? target.index - 1 : target.index;
        moveTopLevel(this._editor, source, to);
        this._reposition();
      }
    };
    this._endDrag = end;
    grip.setPointerCapture?.(e.pointerId);
    grip.addEventListener("pointermove", onMove);
    grip.addEventListener("pointerup", onUp);
    grip.addEventListener("pointercancel", end);
    grip.addEventListener("lostpointercapture", onLost);
    window.addEventListener("keydown", onKey, true);
    window.addEventListener("contextmenu", onContextMenu, true);
    window.addEventListener("blur", end);
  }

  // Boundary index (0..childCount) nearest to clientY: dropping at boundary i puts the block before child i.
  _dropTargetAt(clientY) {
    const { view, state } = this._editor;
    let best = { index: 0, y: -Infinity, distance: Infinity };
    let offset = 0;
    const count = state.doc.childCount;
    for (let i = 0; i < count; i++) {
      const dom = view.nodeDOM(offset);
      const r = dom && dom.getBoundingClientRect ? dom.getBoundingClientRect() : null;
      if (r) {
        const dTop = Math.abs(clientY - r.top);
        if (dTop < best.distance) best = { index: i, y: r.top, under: false, distance: dTop };
        const dBottom = Math.abs(clientY - r.bottom);
        if (dBottom < best.distance) best = { index: i + 1, y: r.bottom, under: true, distance: dBottom };
      }
      offset += state.doc.child(i).nodeSize;
    }
    return best;
  }

  // The drop place after a change: beside the same block as before, or else the nearest that is left. `source`: the row
  // the dragged block had; the place does not go with that one. `under`: the line is drawn under the block above it.
  _dropTargetAfter({ index, under }, source, find, count) {
    // First one of the two blocks at the line that did not move itself, then any.
    for (const still of [true, false]) for (let far = 0; far < (still ? 1 : count); far++) {
      const beside = [{ row: index - 1 - far, under: true }, { row: index + far, under: false }];
      for (const each of under ? beside : beside.reverse()) {
        const now = each.row === source ? null : find(each.row);
        if (now && (now.stays || !still)) return { index: now.row + (each.under ? 1 : 0), under: each.under };
      }
    }
    return null;
  }

  // Where the line of a drop place is on the screen, null when the block beside it has no box.
  _dropLine({ index, under }) {
    const { view, state } = this._editor;
    const block = topLevelAt(state, under ? index - 1 : index);
    const r = block && view.nodeDOM(block.from)?.getBoundingClientRect?.();
    return r && (r.width || r.height) ? (under ? r.bottom : r.top) : null;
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
    this._follow();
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
      this._follow(); // closes the menu when its block is gone
      const row = this._menuRow;
      this._menuRow = -1;
      const { action } = btn.dataset;
      const had = document.activeElement;
      const acts = row >= 0 && this._mayChange();
      if (acts) this._runAction(action, row);
      this._closeMenu();
      // The page gets the focus back and is not scrolled for it. Something that opened just now keeps the focus it took.
      const has = document.activeElement;
      const free = !has || has === document.body || has === had;
      if (acts && free && GIVE_FOCUS_BACK.has(action) && this._mayChange()) this._editor.view.focus();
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
    this._menuRow = index;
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
    this._menuRow = -1;
    if (this._menu) { this._menu.remove(); this._menu = null; }
  }

  // The menu's block is gone. The focus the menu had goes to the page, when the change that took the block is done; the
  // page is not scrolled for it.
  _leaveMenu() {
    const had = this._menu?.contains(document.activeElement);
    this._closeMenu();
    if (had) queueMicrotask(() => {
      const free = !document.activeElement || document.activeElement === document.body;
      if (free && this._mayChange()) this._editor.view.focus();
    });
  }

  _runAction(action, index) {
    if (action.startsWith("turn:")) {
      // Somebody else can have made it a block the menu does not offer this for.
      if (!MENU_TURNS.includes(topLevelAt(this._editor.state, index)?.node.type.name)) return;
      const editor = this._editor;
      const { doc, selection } = editor.state;
      const kind = action.slice("turn:".length);
      caretInBlock(editor, index);
      askTurn(editor, kind, () => turnTopLevelInto(editor, index, kind), index);
      if (editor.state.doc === doc && whyNotTurned(editor, kind, index)) {
        // Refused: the person's own selection is back, and the page is not scrolled to it.
        editor.view.dispatch(editor.state.tr.setSelection(selection));
        editor.view.focus();
      } else editor.commands.focus(); // the menu had it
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
    if (GIVE_FOCUS_BACK.has(action)) onlyCaret(this._editor);
    if (action === "save-master") {
      const node = index >= 0 && index < this._editor.state.doc.childCount
        ? this._editor.state.doc.child(index)
        : null;
      if (node) this._saveMaster(node);
    } else if (action === "duplicate") duplicateTopLevel(this._editor, index, { caretStays: true });
    else if (action === "up") moveTopLevel(this._editor, index, index - 1, { caretStays: true });
    else if (action === "down") moveTopLevel(this._editor, index, index + 1, { caretStays: true });
    else if (action === "delete") deleteTopLevel(this._editor, index);
    this._index = -1;
    this.hide();
  }
}
