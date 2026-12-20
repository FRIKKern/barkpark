// One owner per mounted run. Views contribute values, never work to execute
// later. A DOM position is useful only during the input event that supplied it.
import { mapProvisionalIds } from "./canvas-document.js";
import { canonicalJSON, deepClone } from "./projection-json.js";
import { docToBlocks, pendingUploadIndexes } from "./run-convert.js";
import { expandableBody } from "./run-project.js";
import { mintId, walkBlockIds, walkNodeIds } from "./run-node-core.js";

const equal = (a, b) => a === b || canonicalJSON(a) === canonicalJSON(b);
const childrenOf = block => block?.type === "section" ? block.blocks :
  block?.type === "expandable" ? expandableBody(block).children : undefined;
const byId = blocks => new Map(blocks.map(block => [block.id, block]));
export const operationIds = ops => new Set(ops.map(op => op.id ?? op.block?.id).filter(id => id != null));

// The browser can change a text node before delivering input or mutation
// records. Read the painted text leaves, excluding widgets and atom controls.
// Never drain PM's observer from a probe.
function unreadText(view) {
  if (!view?.dom) return false;
  let unread = false;
  view.state.doc.descendants((node, pos) => {
    if (unread || node.isAtom && !node.isText) return false;
    if (!node.isTextblock) return;
    const dom = view.domAtPos(pos + 1).node;
    if (!dom || dom.nodeType !== 1) return false;
    const walker = dom.ownerDocument.createTreeWalker(dom, 4);
    let text = "";
    for (let leaf = walker.nextNode(); leaf; leaf = walker.nextNode()) {
      let parent = leaf.parentElement;
      while (parent && parent !== dom &&
          parent.contentEditable !== "plaintext-only" && !parent.matches('[contenteditable="false"], .ProseMirror-widget, [data-bp-note-separator]')) {
        parent = parent.parentElement;
      }
      if (parent === dom) text += leaf.data;
    }
    if (text !== node.textContent) unread = true;
    return false;
  });
  return unread;
}

export class PendingInput {
  constructor(host) {
    this.host = host;
    this.parked = new Map();
    this.reset();
  }

  reset() {
    this.seed = Object.freeze({});
    this.entries = new Map();
    this.provisional = new Map();
    this.imagePicks = new Map();
    this.version = 0;
    this.tokens = new WeakMap();
    this.retained = null;
    this.handoff = null;
    this.unread = false;
    this.composing = null;
    this.compositionTargets = new WeakSet();
    this.failed = false;
    this.ambiguous = false;
  }

  park() {
    const host = this.host;
    if (host._editor && !host._editor.isDestroyed) {
      host._readDomTyping();
      if (host.hasPendingChanges() || this.retained) this.parked.set(this.seed, host.recoverySnapshot());
    }
    clearTimeout(host._debounceTimer);
    clearTimeout(host._compEndTimer);
    host._debounceTimer = host._compEndTimer = host._compStart = null;
    if (host._composeEndEmit) host._mount?.removeEventListener("compositionend", host._composeEndEmit, true);
    host._composeEndEmit = null;
    host._debounceBaselineBlocks = host._emitCache = host._inflightOps = null;
    host._dirtyWhileInflight = false;
    host._awaitingOwnEchoes = [];
    host._uploadResults.clear();
    host._clearPendingServerBlocks();
    this.reset();
  }

  get baseline() {
    // Unacknowledged hosts settle at handoff. Keep the public confirmed
    // baseline untouched until an echo or an authoritative apply arrives.
    return this.handoff?.confirmed === this.host._blocks ? this.handoff.after : this.host._blocks;
  }

  entry(id, node) {
    this.imagePicks.delete(id);
    let entry = this.entries.get(id);
    if (!entry) {
      const host = this.host;
      const base = host._inflightOps?.afterBlocks || host._debounceBaselineBlocks || this.baseline;
      entry = { id, kind: node.type.name, base: base.find(b => b.id === id), raw: {}, held: {} };
      this.entries.set(id, entry);
    }
    entry.generation = ++this.version;
    return entry;
  }

  hold(node, path, value) {
    const id = node.attrs.bpId ?? this.provisional.get(node)?.id;
    if (id == null) return;
    if (value == null && !Object.hasOwn(this.entries.get(id)?.held || {}, path)) return;
    const entry = this.entry(id, node);
    if (value == null) delete entry.held[path];
    else entry.held[path] = value;
    this.prune(entry);
  }

  prune(entry) {
    if (!entry.node && !entry.attrs && !entry.structural && !Object.keys(entry.held).length) {
      this.entries.delete(entry.id);
    }
  }

  commitComposition() {
    const composition = this.composing;
    if (!composition?.ended || !this.host._editable) return;
    const { id, draft } = composition;
    if (!draft) {
      this.composing = null;
      return;
    }
    const doc = this.host._editor.state.doc;
    let target;
    doc.descendants((node, pos) => {
      if (node === draft.node || (id != null && node.attrs.bpId === id && node.type === draft.node.type)) {
        target = { node, pos };
        return false;
      }
    });
    if (target && this.capture(target.node, target.pos, draft.patch, draft.raw)) this.composing = null;
  }

  capture(node, pos, patch, raw) {
    const host = this.host;
    const editor = host._editor;
    if (this.installing || !host._editable) return;
    if (this.composing?.active) {
      // Keep the candidate out of PM. A separate control can still commit.
      this.composing.draft = { node, patch, raw };
      return;
    }
    const id = node.attrs.bpId;
    const $pos = editor.state.doc.resolve(pos);
    // A nested control projects straight into its immutable parent, before
    // any move can change its path. Unstamped inserts also use PM history.
    if ($pos.depth || id == null || this.provisional.has(node)) {
      if (Object.keys(patch).some(key => !equal(patch[key], node.attrs[key]))) {
        const tr = editor.state.tr;
        for (const [key, value] of Object.entries(patch)) tr.setNodeAttribute(pos, key, value);
        editor.view.dispatch(tr);
        if (!editor.state.doc.eq(tr.doc)) return false;
      }
      return true;
    }
    const entry = this.entry(id, node);
    entry.attrs ||= {};
    for (const key of Object.keys(patch)) {
      if (equal(node.attrs[key], patch[key])) {
        delete entry.attrs[key];
        delete entry.raw[key];
      } else {
        entry.attrs[key] = patch[key];
        entry.raw[key] = raw[key];
      }
    }
    if (!Object.keys(entry.attrs).length) delete entry.attrs;
    this.prune(entry);
    host._scheduleEmit();
    return true;
  }

  // Preserve provisional identities across mapped transactions. Duplicate
  // inherited stamps are normalized on copies before selecting the keeper.
  record(transaction) {
    const host = this.host;
    if (!transaction.docChanged || host._programmaticApply || this.installing) return;
    const doc = host._editor.state.doc;
    this.ambiguous = false;
    const old = this.provisional;
    const mapped = mapProvisionalIds(old, transaction, doc);
    this.provisional = new Map();
    const before = new Map();
    transaction.before.forEach((node, pos) => {
      const id = old.get(node)?.id ?? node.attrs.bpId;
      if (id != null) before.set(id, { node, pos });
    });
    const taken = new Set();
    walkBlockIds(host._blocks, taken);
    for (const { id } of old.values()) taken.add(id);
    const seen = new Set();
    let normalized;
    doc.forEach((node, pos, index) => {
      let id = node.attrs.bpId;
      if (id == null || seen.has(id) || old.has(node)) {
        if (!normalized) {
          normalized = host._normalizedDoc(doc.toJSON());
          walkNodeIds(normalized.content, taken);
        }
        id = normalized.content[index].attrs?.bpId;
        if (id == null && (mapped.get(pos) === null || this.provisional.has(node))) {
          this.ambiguous = true;
          this.fail();
        }
        if (id == null) {
          id = old.get(node)?.id ?? mapped.get(pos) ?? mintId(taken);
          this.provisional.set(node, { pos, id });
        }
      }
      seen.add(id);
      const prev = before.get(id);
      before.delete(id);
      if (prev?.node === node) return;
      // Sections and expandables with stable child IDs use fine-grained
      // patches on the wire. Track those independently of the container title.
      if (["bpSection", "bpExpandable"].includes(node.type.name) && prev?.node.type === node.type &&
          node.childCount === prev.node.childCount && node.content.content.every((child, i) =>
            child.attrs.bpId != null && child.attrs.bpId === prev.node.child(i).attrs.bpId)) {
        node.forEach((child, _, i) => {
          const previous = prev.node.child(i);
          if (child === previous) return;
          const nested = this.entry(child.attrs.bpId, child);
          nested.parent = id;
          nested.original ??= previous;
          nested.node = child;
          if (nested.original.eq(child) && !host._inflightOps) delete nested.node;
          this.prune(nested);
        });
        if (node.sameMarkup(prev.node)) return;
      }
      const entry = this.entry(id, node);
      entry.original ??= prev?.node;
      entry.node = node;
      entry.kind = node.type.name;
      if (!prev) entry.structural = "insert";
      if (entry.original?.eq(node) && !entry.structural && !host._inflightOps) delete entry.node;
      this.prune(entry);
    });
    for (const [id, { node }] of before) {
      const entry = this.entry(id, node);
      if (entry.structural === "insert" && !entry.base) this.entries.delete(id);
      else {
        entry.structural = "remove";
        delete entry.attrs;
        delete entry.node;
      }
    }
    const oldOrder = [], newOrder = [];
    transaction.before.forEach(n => oldOrder.push(n.attrs.bpId));
    doc.forEach(n => newOrder.push(n.attrs.bpId));
    if (!equal(oldOrder, newOrder)) {
      // Only the diff knows which ID moves. Neighbours are anchors, never
      // substitute targets, even if PM reused their immutable nodes.
      const base = host._inflightOps?.afterBlocks || this.baseline;
      const normalized = this.overlay(host._normalizedDoc(doc.toJSON()));
      const moves = host._ro(base, normalized, { preserveNewIds: true }).filter(op => op.op === "move-block");
      for (const entry of this.entries.values()) {
        if (entry.structural !== "move") continue;
        delete entry.structural;
        this.prune(entry);
      }
      for (const { id } of moves) {
        const node = doc.maybeChild(newOrder.indexOf(id));
        if (node) this.entry(id, node).structural = "move";
      }
    }
    this.unread = false;
  }

  // Overlay on projection-owned copies only. A stamp is still written back
  // against the unstamped document by _stampMaterializedIds.
  overlay(doc) {
    const content = (doc.content || []).map((node, i) => {
      const live = this.host._editor.state.doc.maybeChild(i);
      const provisional = live && this.provisional.get(live);
      const id = node.attrs?.bpId ?? provisional?.id;
      const entry = this.entries.get(id);
      const attrs = entry?.kind === node.type ? entry.attrs : null;
      if (!attrs && !provisional) return node;
      return { ...node, attrs: { ...node.attrs, bpId: id, ...attrs } };
    });
    return { ...doc, content };
  }

  // A converter can legitimately drop a PM-only change. Before retiring it
  // verify that the projected value actually equals the authored value.
  // A section patch covers its children, but a child patch cannot settle a
  // separate change to the title. Upload placeholders have their own gate.
  coverage(ops, base, after, deferred, settleReverts = true) {
    const covered = operationIds(ops);
    const reverted = [];
    for (const entry of this.entries.values()) {
      const { id, parent } = entry;
      if (covered.has(id) || deferred.has(id) || (!entry.node && !entry.attrs && !entry.structural)) continue;
      if (parent && ops.some(op => op.block?.id === parent || op.id === parent &&
          (op.op === "remove-block" || Array.isArray(op.patch?.blocks) || Array.isArray(op.patch?.children)))) {
        covered.add(id);
        continue;
      }
      const lookup = blocks => parent
        ? childrenOf(blocks.find(b => b.id === parent))?.find(b => b.id === id)
        : blocks.find(b => b.id === id);
      const before = lookup(base), next = lookup(after);
      if (before || next) {
        if (!before || !next) return false;
        // The stored block can carry aliases or unmodelled keys which
        // an unchanged editor projection legitimately omits. Use the
        // same codec to distinguish those from an omitted author edit.
        const remaining = this.host._ro([before], this.host._rt([next]), { preserveNewIds: true });
        if (!remaining || remaining.length) return false;
        if ((parent || Object.keys(entry.raw).length) && !equal(this.host._rt([before]), this.host._rt([next]))) return false;
      }
      reverted.push(id);
    }
    if (settleReverts) this.settle(this.generations(reverted));
    return covered;
  }

  fail() {
    if (!this.failed) {
      this.failed = true;
      this.host.dispatchEvent(new CustomEvent("bp-error", {
        detail: { code: "pending_input_projection", error: "Canvas input could not be projected." },
        bubbles: true, composed: true,
      }));
    }
    return false;
  }

  project() {
    const host = this.host;
    const editor = host._editor;
    if (!editor || editor.isDestroyed || this.installing || this.projecting) return;
    const paths = [...this.entries.values()].filter(entry => entry.attrs);
    if (!paths.length) return;
    const tr = editor.state.tr;
    const applied = [];
    for (const entry of paths) {
      const pos = host._topLevelPos(entry.id);
      const node = pos == null ? null : tr.doc.nodeAt(pos);
      if (node?.attrs.bpId !== entry.id || node.type.name !== entry.kind) continue;
      tr.setNodeMarkup(pos, undefined, { ...node.attrs, ...entry.attrs });
      applied.push(entry);
    }
    if (!tr.docChanged) return this.fail();
    this.projecting = true;
    try {
      editor.view.dispatch(tr);
      if (!editor.state.doc.eq(tr.doc)) return this.fail();
      for (const entry of applied) delete entry.attrs;
      if (paths.length !== applied.length) return this.fail();
    } catch (_error) {
      return this.fail();
    } finally {
      this.projecting = false;
    }
  }

  get held() {
    return !!this.composing || this.failed ||
      [...this.entries.values()].some(e => Object.keys(e.held).length) ||
      (this.host._editor && pendingUploadIndexes(this.host._editor.getJSON(), this.host._blocks).size > 0);
  }

  get dirty() {
    return this.held || this.unread || !!this.host._editor && unreadText(this.host._editor.view) ||
      [...this.entries.values()].some(e => e.attrs || e.node || e.structural);
  }

  raw() {
    const values = [...this.entries.values()].filter(e => Object.keys(e.held).length || e.attrs || this.failed)
      .map(e => ({ id: e.id, ...e.raw, ...e.held }));
    if (this.composing) values.push({ id: this.composing.id, candidate: this.composing.candidate });
    return deepClone(values);
  }

  scope() {
    const batch = this.host._inflightOps;
    const generations = new Map([...this.entries].map(([id, e]) => [id, e.generation]));
    for (const id of operationIds(batch?.ops || [])) if (!generations.has(id)) generations.set(id, 0);
    for (const id of this.retained || []) if (!generations.has(id)) generations.set(id, 0);
    const token = Object.freeze({});
    this.tokens.set(token, { generations, batch, requestId: batch?.requestId, authority: this.host._blocks, queued: this.host._pendingServerBlocks });
    return { seed: this.seed, parkedSeeds: [...this.parked.keys()], ids: [...generations.keys()],
      token, seq: batch?.seq, requestId: batch?.requestId };
  }

  // Repeated flushes can see the same sent entries until the receipt arrives.
  // A matching after-state means any intervening edits truly reverted. Keep
  // the receipt unchanged and retire only those reverted successors.
  hasSuccessor(batch, blocks) {
    if (!equal(batch.afterBlocks, blocks)) return true;
    const reverted = [...this.entries].filter(([id, entry]) => entry.generation !== batch.generations.get(id));
    this.settle(new Map(reverted.map(([id, entry]) => [id, entry.generation])));
    return false;
  }

  settle(generations) {
    for (const [id, generation] of generations) {
      const entry = this.entries.get(id);
      if (!entry || entry.generation !== generation || entry.attrs) continue;
      delete entry.node;
      delete entry.structural;
      delete entry.original;
      this.prune(entry);
    }
  }

  generations(ids) {
    return new Map([...ids].map(id => [id, this.entries.get(id)?.generation]));
  }
}

// A path changed only on one side comes from that side. An unkeyed array
// belongs to the version of its parent that the author edited. Never match
// such members by index. A keyed child follows its ID, even across a move.
function mergeValue(base, local, remote, conflict) {
  if (equal(base, local)) return remote;
  if (equal(base, remote) || equal(local, remote)) return local;
  const values = [base, local, remote];
  if (values.every(value => value && typeof value === "object" && !Array.isArray(value)) &&
      base.type === local.type && base.type === remote.type) {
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
  const ops = host._ro(base, host._rt(local), { preserveNewIds: true });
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
    host._applyExternalContent(visible);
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
    pending.provisional.clear();
    if (plan.discard) {
      for (const id of plan.discard) pending.imagePicks.delete(id);
    } else pending.imagePicks.clear();
  }
  host._debounceBaselineBlocks = survivors.size ? host._blocks : null;
  host._emitCache = null;
  host._clearPendingServerBlocks();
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
