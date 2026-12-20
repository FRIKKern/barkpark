// Node views own their timers and dirty flags. Read those values directly so a
// pending check never has to commit a control or maintain a second dirty state.
const pending = new WeakMap();

export function trackNodeInput(dom, isPending, discard) {
  pending.set(dom, { isPending, discard });
}

function* pendingNodes(canvas) {
  for (const node of canvas.querySelectorAll("[data-bp-type]")) {
    if (pending.get(node)?.isPending()) yield node;
  }
}

export function hasPendingNodeInput(canvas) {
  return !pendingNodes(canvas).next().done;
}

export function* pendingBlockInputs(canvas) {
  const { state, view } = canvas._editor;
  // A row or nested field belongs to the top-level block named by the op.
  // Use ProseMirror's current mapping, never an index in the incoming run.
  let pos = 0;
  for (let i = 0; i < state.doc.childCount; i++) {
    const block = state.doc.child(i);
    const dom = view.nodeDOM(pos);
    pos += block.nodeSize;
    if (!dom) continue;
    const id = block.attrs.bpId;
    if (pending.get(dom)?.isPending()) yield [id, pending.get(dom)];
    for (const node of pendingNodes(dom)) yield [id, pending.get(node)];
  }
}

// A composing control can refuse a flush. Keep its snapshot queued until release.
export function flushNodeInputs(canvas) {
  let stillPending = false;
  for (const node of pendingNodes(canvas)) {
    node.dispatchEvent(new CustomEvent("bp-flush-node"));
    if (pending.get(node).isPending()) stillPending = true;
  }
  return stillPending;
}
