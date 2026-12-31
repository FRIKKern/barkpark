// block-from-outside.js: puts what the server holds into a one-block editor, outside the undo
// list, and lets undo and redo leave it alone. The canvas has the same rules: canvas/undo-own-steps.js.
import { createDocument } from "@tiptap/core";
import { TextSelection } from "@tiptap/pm/state";
import { replaceTopNode } from "./canvas/canvas-document.js";
import { fromOthers, showsVersion, startVersions, takesVersion, undoOwnSteps } from "./canvas/undo-own-steps.js";
import { blockToTiptap, cardBodyProjection, tableProjection } from "./convert.js";
import { showTextBoundaryNotice } from "./portable-text-boundary.js";

// What the editor shows of a block.
export function contentOf(host, block) {
  if (host._editorMode === "card-body") return cardBodyProjection(block).doc;
  return host._editorMode === "table" ? tableProjection(block).doc : blockToTiptap(block);
}

export function keepOthersOnUndo(host) {
  undoOwnSteps(host, (message) => {
    host._clearTableEditRefusal(); // one message, not two
    showTextBoundaryNotice(host, message);
  });
}

export function installFromOutside(host, content) {
  const { state, view } = host._editor;
  const { doc, selection } = state;
  const next = createDocument(content, state.schema);
  if (doc.eq(next)) return; // the answer to a save of mine: it stands there already

  // Only what differs is put in, so my own steps and the caret in the rest still point right.
  const tr = state.tr;
  const most = Math.min(doc.childCount, next.childCount);
  let head = 0;
  while (head < most && doc.child(head).eq(next.child(head))) head++;
  let tail = 0;
  while (tail < most - head && doc.child(doc.childCount - 1 - tail).eq(next.child(next.childCount - 1 - tail))) tail++;
  let position = 0;
  for (let i = 0; i < head; i++) position += doc.child(i).nodeSize;
  for (let i = head; i < Math.max(doc.childCount, next.childCount) - tail; i++) {
    const was = i < doc.childCount - tail ? doc.child(i) : null;
    const now = i < next.childCount - tail ? next.child(i) : null;
    if (was && now) replaceTopNode(tr, was, now, position, true);
    else if (now) tr.insert(position, now);
    else tr.delete(position, position + was.nodeSize);
    if (now) position += now.nodeSize;
  }
  // Text they put at the caret lands after it: my next key goes where it was going.
  if (selection instanceof TextSelection) {
    const [anchor, end] = [selection.anchor, selection.head].map((at) => tr.doc.resolve(tr.mapping.map(at, -1)));
    tr.setSelection(TextSelection.between(anchor, end));
  }

  // All that differs from what stands here is theirs, also in a block without an id of its own.
  const ids = new Set([null]);
  for (const each of [doc, next]) each.forEach((node) => { ids.add(node.attrs.bpId ?? null); });
  startVersions(host);
  takesVersion(host, [...ids].map((id) => ({ id, content })));
  // After "Use latest" it is measured against what was stored before the choice, as in the canvas.
  const chosen = host._storedBeforeChoice && createDocument(contentOf(host, host._storedBeforeChoice), state.schema);
  fromOthers(tr, host, chosen);
  view.dispatch(tr.setMeta("addToHistory", false).setMeta("preventUpdate", true));
  showsVersion(host);
}
