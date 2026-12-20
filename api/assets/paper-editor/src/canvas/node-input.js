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

// "Use latest" rejects local input, even when the accepted document is equal
// to the PM document and no node-view update will run. Each dirty view cancels
// its own writes and restores the controls from PM before the server paint.
export function discardNodeInputs(canvas) {
  for (const node of pendingNodes(canvas)) pending.get(node).discard();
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
