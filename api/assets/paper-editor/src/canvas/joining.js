// joining.js — Backspace first in a block and Delete last in one join it with the block beside it, and a join keeps the
// text of one of them only. A callout's title, a note's label, the name under a quote or a card's picture is not in the
// text, so a join that would lose it is not made.
import { NodeSelection, TextSelection } from "@tiptap/pm/state";
import { isMacPlatform } from "../slash-menu.js";

// How a block looks, not what it says.
const LOOKS = new Set(["tone", "textAlign", "align", "role"]);

const says = (value) => (typeof value === "string" ? value.trim() !== "" : !!value && typeof value === "object" && Object.values(value).some(says));

// Words or a picture in the block's own fields, whatever kind of block it is. The canvas's bookkeeping (`bp…`) is not that,
// except in a block without text of its own, which may be stored whole there.
export function holdsBesideText(node) {
  const bookkeeping = node.isAtom ? /^bp(Id|Type|SectionCell)$/ : /^bp/;
  return Object.entries(node.attrs).some(([name, value]) => !LOOKS.has(name) && !bookkeeping.test(name) && says(value));
}

// Which way a key joins, as ProseMirror binds them: -1 back, 1 forward, 0 not such a key. Held keys change nothing in
// that, but on a Mac there are four more.
export function joinWay(event) {
  const { code, ctrlKey, altKey, metaKey, shiftKey } = event;
  // With Caps Lock on, the letter is a capital without Shift.
  const key = shiftKey ? event.key : event.key?.replace(/^[A-Z]$/, (letter) => letter.toLowerCase());
  if (key === "Backspace") return ctrlKey && altKey && isMacPlatform() ? 1 : -1;
  if (key === "Delete") return 1;
  if (metaKey || !isMacPlatform()) return 0;
  if (ctrlKey && !altKey) return key === "h" ? -1 : key === "d" ? 1 : 0;
  return altKey && !ctrlKey && code === "KeyD" ? 1 : 0;
}

// Right after a typed mark was turned, Backspace takes the turn back.
export const takesTurnBack = (state) => state.plugins.some((plugin) => plugin.spec.isInputRules && plugin.getState(state));

// The block beside the caret's, out of a list if need be, but never out of a section, a tab or a table. `near`: they
// have the same parent.
function beside($cursor, way) {
  for (let depth = $cursor.depth - 1; depth >= 0; depth--) {
    const parent = $cursor.node(depth);
    const index = $cursor.index(depth) + way;
    if (index >= 0 && index < parent.childCount) return { block: parent.child(index), near: depth === $cursor.depth - 1 };
    if (parent.type.spec.isolating) break;
  }
  return null;
}

// True: the key is taken. Mostly nothing happens then and the caret stays, so a key held down eats nothing either.
export function keepsBesideText(editor, event) {
  const way = joinWay(event);
  if (!way) return false;
  const { state, view } = editor;
  const { $cursor } = state.selection;
  if (!$cursor || $cursor.parentOffset !== (way < 0 ? 0 : $cursor.parent.content.size)) return false;
  if (way < 0 && takesTurnBack(state)) return false;

  const here = $cursor.parent;
  const empty = here.content.size === 0;
  const holds = holdsBesideText(here);
  const found = beside($cursor, way);
  // An empty block goes itself, unless Backspace has an empty one above it to take.
  if (empty && holds && !(way < 0 && found?.near && found.block.isTextblock && !found.block.content.size && !holdsBesideText(found.block))) return true;
  if (!found) return holds && way < 0; // nothing to join, and not the browser's to decide
  if (empty && way > 0) return false;

  const { near } = found;
  if (found.block.isAtom) {
    if (empty || !near || !holdsBesideText(found.block)) return false;
    // It would be deleted at once. It is selected first, as a table is.
    const pos = way < 0 ? $cursor.before() - found.block.nodeSize : $cursor.after();
    view.dispatch(state.tr.setSelection(NodeSelection.create(state.doc, pos)).scrollIntoView());
    return true;
  }
  let line = found.block;
  while (line && !line.isTextblock && !line.isAtom && !line.type.spec.isolating) line = way < 0 ? line.lastChild : line.firstChild;
  if (!line?.isTextblock) return false;

  const [first, second] = way < 0 ? [line, here] : [here, line];
  // An empty first block goes and the second stays whole; else the second's text moves into the first.
  if (!near || line !== found.block || first.content.size) return holdsBesideText(second);
  if (!holdsBesideText(first)) return false;
  // An empty line below it still goes.
  if (empty) {
    const tr = state.tr.delete($cursor.before(), $cursor.after());
    view.dispatch(tr.setSelection(TextSelection.create(tr.doc, $cursor.before() - 1)).scrollIntoView());
  }
  return true;
}
