// Prepare a merged projection before installing it or settling any local input.
import { codesClash } from "./code-forms.js";
import { deepClone } from "./projection-json.js";
import { docToBlocks } from "./run-convert.js";
import { expandableBody } from "./run-project.js";
import { childrenOf, equal, operationIds } from "./pending-input.js";
import { takesVersion } from "./undo-own-steps.js";

const byId = blocks => new Map(blocks.map(block => [block.id, block]));

// A path changed only on one side comes from that side. An unkeyed array
// belongs to the version of its parent that the author edited. Never match
// such members by index. A keyed child follows its ID, even across a move.
function mergeValue(base, local, remote, conflict) {
  if (equal(base, local)) return remote;
  if (equal(base, remote) || equal(local, remote)) return local;
  const values = [base, local, remote];
  if (values.every(value => value && typeof value === "object" && !Array.isArray(value)) &&
      base.type === local.type && base.type === remote.type) {
    if (base.type === "code" && codesClash(base, local, remote)) {
      conflict();
      return local;
    }
    const result = {};
    for (const key of new Set(values.flatMap(Object.keys))) {
      const value = mergeValue(base[key], local[key], remote[key], conflict);
      if (value !== undefined) result[key] = value;
    }
    return result;
  }
  if (values.every(value => Array.isArray(value) && value.every(child => child?.id != null) &&
      byId(value).size === value.length)) {
    const previous = byId(base), edited = byId(local), latest = byId(remote);
    if (equal([...previous.keys()], [...edited.keys()]) &&
        local.every(child => latest.has(child.id) || equal(child, previous.get(child.id)))) {
      return remote.map(child => mergeValue(previous.get(child.id), edited.get(child.id), child, conflict));
    }
  }
  conflict();
  return local;
}

function placeAfterSurvivingSibling(target, order, block) {
  const at = order.findIndex(other => other.id === block.id);
  for (let i = at - 1; i >= 0; i--) {
    const anchor = target.findIndex(other => other.id === order[i].id);
    if (anchor >= 0) return target.splice(anchor + 1, 0, block);
  }
  target.unshift(block);
}

// A structural edit sends the entire container. Apply reviewed child choices
// to both sides of the local diff before merging so a replacement cannot
// carry the refused value, or mistake the accepted change for a new conflict.
function acceptChildren(block, server, discard) {
  const children = childrenOf(block);
  if (!children || !discard.size) return block;
  const remote = childrenOf(server) || [];
  const latest = byId(remote);
  const result = [];
  for (const child of children) {
    const next = latest.get(child.id);
    if (!discard.has(child.id)) result.push(acceptChildren(child, next, discard));
    else if (next) result.push(next);
  }
  for (const next of remote) {
    if (discard.has(next.id) && !result.some(child => child.id === next.id)) {
      placeAfterSurvivingSibling(result, remote, next);
    }
  }
  const key = block.type === "section" ? "blocks" : expandableBody(block).key;
  return { ...block, [key]: result };
}

// Plan both the visible run and its diff baseline. A missing or retyped
// target remains a patch against the authored block, never an insertion.
export function reconcileInput(host, remote, discard = new Set()) {
  const base = host._debounceBaselineBlocks || host._pendingInput.baseline;
  const doc = host._pendingInput.overlay(host._normalizedDoc(host._editor.getJSON()));
  const local = docToBlocks(doc);
  const ops = host._ro(base, host._pendingInput.withWrote(host._rt(local)), { preserveNewIds: true });
  // A partial converter result must never make a sibling look clean. This
  // is still preparation, so even genuine reverts are left alone until install.
  if (!ops || !host._pendingInput.coverage(ops, base, local, new Set(), false)) return null;
  const prior = byId(base), latest = byId(remote), edited = byId(local);
  if ([base, local, remote].some(list => list.some(block => !block?.id) || byId(list).size !== list.length)) return null;
  const baseline = remote.slice(), visible = remote.slice(), held = [];
  const survivors = operationIds(ops);
  for (const id of discard) survivors.delete(id);
  const roots = new Set();
  for (const id of survivors) {
    const root = host._pendingInput.entries.get(id)?.parent ||
      base.find(block => childrenOf(block)?.some(child => child.id === id))?.id;
    roots.add(root ?? id);
  }
  for (const id of roots) {
    const next = latest.get(id);
    const old = acceptChildren(prior.get(id), next, discard);
    let mine = acceptChildren(edited.get(id), next, discard);
    if (discard.has(id) && childrenOf(mine) && childrenOf(old)) {
      const key = mine.type === "section" ? "blocks" : expandableBody(mine).key;
      mine = { ...old, [key]: childrenOf(mine) };
    }
    const i = baseline.findIndex(block => block.id === id);
    if (!old) {
      if (next || !mine) return null;
      placeAfterSurvivingSibling(visible, local, mine);
      continue;
    }
    if (!mine) {
      if (next) visible.splice(visible.findIndex(block => block.id === id), 1);
      if (next && !equal(old, next)) {
        baseline[i] = old;
        held.push({ id, remote: next, unsaved: true });
      }
      continue;
    }
    let overlap = !next || old.type !== next.type;
    const merged = overlap ? mine : mergeValue(old, mine, next, () => { overlap = true; });
    if (!next) {
      placeAfterSurvivingSibling(baseline, base, old);
      placeAfterSurvivingSibling(visible, base, mine);
    } else {
      visible[visible.findIndex(block => block.id === id)] = merged;
      if (overlap) baseline[i] = old;
    }
    if (overlap) held.push({ id, remote: next || null, unsaved: true });
  }
  for (const op of ops) {
    if (op.op !== "move-block" || !survivors.has(op.id)) continue;
    const index = visible.findIndex(block => block.id === op.id);
    if (index < 0 || discard.has(op.after)) return null;
    const [moved] = visible.splice(index, 1);
    placeAfterSurvivingSibling(visible, local, moved);
  }
  return { baseline, visible, held, survivors, discard };
}

export function installInput(host, remote, plan, choice = false) {
  const pending = host._pendingInput;
  const { baseline, visible, held, survivors } = plan;
  const editor = host._editor;
  const before = editor.state;
  const rollback = choice && new Map([...pending.entries].map(([id, entry]) => [id, { ...entry }]));
  const version = pending.version;
  try {
    if (choice && pending.project() === false) throw new Error("Canvas projection was refused");
    pending.installing = host._programmaticApply = true;
    const target = before.schema.nodeFromJSON(host._rt(visible));
    if (choice) takesVersion(host, remote, false);
    host._applyExternalContent(visible, choice && before.schema.nodeFromJSON(host._rt(host._debounceBaselineBlocks || pending.baseline)), held);
    if (!editor.state.doc.eq(target) && visible.length) throw new Error("Canvas replacement was refused");
  } catch (_error) {
    if (rollback) {
      pending.entries = rollback;
      pending.version = version;
    }
    pending.installing = false;
    editor.view.updateState(before);
    return false;
  } finally {
    pending.installing = host._programmaticApply = false;
  }
  if (choice && host._mode === "source") {
    host._sourceEl.value = host._sourceOriginalMd = "";
    host._sourceCommitBlocks = [];
    host._syncSourceText();
  }
  host._blocks = deepClone(baseline);
  if (choice) {
    clearTimeout(host._debounceTimer);
    host._debounceTimer = null;
    host._inflightOps = null;
    host._dirtyWhileInflight = false;
    host._awaitingOwnEchoes = [];
    pending.retained = null;
    pending.failed = pending.unread = false;
    pending.composing = null;
    pending.discardImagePicks(before.doc, plan.discard);
    pending.provisional.clear();
  }
  host._debounceBaselineBlocks = survivors.size ? host._blocks : null;
  host._emitCache = null;
  host._clearPendingServerBlocks();
  for (const id of pending.refused.keys()) if (!survivors.has(id)) pending.refused.delete(id);
  for (const [id, entry] of pending.entries) {
    if (!survivors.has(id)) pending.entries.delete(id);
    else {
      delete entry.attrs;
      entry.remote = held.find(item => item.id === id)?.remote;
      entry.base = baseline.find(item => item.id === id);
    }
  }
  if (held.length) {
    host._queueServerBlocks(remote);
    host._reportHeld(held);
  }
  if (choice && survivors.size) {
    host._scheduleEmit();
    host.flushPendingChanges();
  }
  return true;
}

export function resolveInput(host, blocks, options) {
  const pending = host._pendingInput;
  if (!host._editor || !Array.isArray(blocks) || pending.installing) return false;
  const wholeRun = options === null;
  let discard;
  if (!wholeRun) {
    const token = pending.tokens.get(options?.token);
    if (!token || token.authority !== host._blocks || token.queued !== host._pendingServerBlocks ||
        !Array.isArray(options.discardIds) || !options.discardIds.length ||
        token.batch !== host._inflightOps || token.requestId !== host._inflightOps?.requestId ||
        host._mode === "source" || pending.held || host._editor.view.composing) return false;
    discard = new Set(options.discardIds);
    for (const id of discard) {
      if (!token.generations.has(id) || token.generations.get(id) !== (pending.entries.get(id)?.generation ?? 0)) return false;
    }
    if (token.batch && (!token.batch.refused || ![...operationIds(token.batch.ops)].some(id => discard.has(id)))) return false;
  }
  try {
    host._readDomTyping();
    if (!wholeRun) {
      // A PM observer may just have delivered a newer selected edit.
      const { generations } = pending.tokens.get(options.token);
      for (const id of discard) if (generations.get(id) !== (pending.entries.get(id)?.generation ?? 0)) return false;
    }
    const plan = wholeRun ? { baseline: blocks, visible: blocks, held: [], survivors: new Set() }
      : reconcileInput(host, blocks, discard);
    if (!plan) return false;
    // Validate projection and serialization before touching the document.
    host._editor.schema.nodeFromJSON(host._rt(plan.visible));
    deepClone(plan.baseline);
    if (!installInput(host, blocks, plan, true)) return false;
    pending.tokens = new WeakMap();
    return true;
  } catch (_error) {
    return false;
  }
}
