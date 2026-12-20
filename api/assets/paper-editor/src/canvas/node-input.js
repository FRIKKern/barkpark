// Node views own their timers and dirty flags. Read those values directly so a
// pending check never has to commit a control or maintain a second dirty state.
const pending = new WeakMap();

export function trackNodeInput(dom, isPending) {
  pending.set(dom, isPending);
}

function* pendingNodes(canvas) {
  for (const node of canvas.querySelectorAll("[data-bp-type]")) {
    if (pending.get(node)?.()) yield node;
  }
}

export function hasPendingNodeInput(canvas) {
  return !pendingNodes(canvas).next().done;
}

// A composing control can refuse a flush. Keep its snapshot queued until release.
export function flushNodeInputs(canvas) {
  let stillPending = false;
  for (const node of pendingNodes(canvas)) {
    node.dispatchEvent(new CustomEvent("bp-flush-node"));
    if (pending.get(node)()) stillPending = true;
  }
  return stillPending;
}
