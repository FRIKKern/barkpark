// One owner per mounted run. Views contribute values, never work to execute
// later. A DOM position is useful only during the input event that supplied it.
import { AttrStep } from "@tiptap/pm/transform";
import { CODE_FORMS } from "./code-forms.js";
import { mapProvisionalIds } from "./canvas-document.js";
import { canonicalJSON, deepClone, joinRuns } from "./projection-json.js";
import { pendingUploadIndexes } from "./run-convert.js";
import { expandableBody } from "./run-project.js";
import { blockKind } from "./run-kinds.js";
import { mintId, walkBlockIds, walkNodeIds } from "./run-node-core.js";
import { codeNodeChanged } from "./run-scalar-codecs.js";

export const equal = (a, b) => a === b || canonicalJSON(a) === canonicalJSON(b);
export const childrenOf = block => block?.type === "section" ? block.blocks :
  block?.type === "expandable" ? expandableBody(block).children : undefined;
// A stored block as it reads once a save's own patches are on it, its children's too.
// What no operation touches stays as it is stored, a missing list and a child that is no block too.
const withPatches = (block, ops) => {
  if (!block || typeof block !== "object" || Array.isArray(block)) return block;
  const anew = ops.find(op => op.op === "replace-block" && op.id === block.id);
  if (anew) return anew.block;
  const own = Object.assign({}, block, ...ops.filter(op => op.op === "patch-block" && op.id === block.id).map(op => op.patch));
  const key = own.type === "section" ? "blocks" : own.type === "expandable" ? expandableBody(own).key : null;
  return Array.isArray(own[key]) ? { ...own, [key]: own[key].map(child => withPatches(child, ops)) } : own;
};
// Do two nodes say the same? What is empty or off reads as missing, for a patch may say so where a stored block does
// not. Code reads as in the diff. A stored child may lack the id it got on the page: which children there are, and in
// what order, is for the diff to say. Nobody sets a child's place in the grid here, and the stored one stays. How a
// block's words were stored is no word of the author's: one turned away and back shows the same without it.
const UNSAID = new Set(["bpId", "bpSourceIdMissing", "cells", "bpSectionCell", "bpHeadingSource", "bpParagraphSource"]);
const nothing = value => value == null || value === "" || value === false || Array.isArray(value) && !value.length;
const says = ({ content, attrs, ...node }) => ({ ...node, attrs: Object.fromEntries(Object.entries(attrs ?? {})
  .filter(([key, value]) => !nothing(value) && !UNSAID.has(key))) });
// A card says what its own fields say. The picture or the button taken out of one is stored as an empty one.
const card = ({ attrs: { bpBlock, media, action, ...attrs }, ...node }) => ({ ...node, attrs: { ...attrs,
  media: media?.src ? media : null, action: action?.label || action?.href ? action : null } });
const saysSame = (was, now) => {
  if (was.type === "bpCode" && now.type === "bpCode") return !codeNodeChanged(was, now);
  if (was.type === "bpCard" && now.type === "bpCard") [was, now] = [card(was), card(now)];
  const [old, held] = [joinRuns(was.content), joinRuns(now.content)];
  return equal(says(was), says(now)) && old.length === held.length && old.every((node, i) => saysSame(node, held[i]));
};
export const operationIds = ops => new Set(ops.map(op => op.id ?? op.block?.id).filter(id => id != null));

// A rejected file with only a generated filename is a visible error badge.
// It has no asset to send or recover. A live request, supplied alt or authored
// field still belongs to the user and must continue to guard replacement.
function uploadNotice(attrs) {
  return attrs?.uploadError && !attrs.uploading && !attrs.src && attrs.width == null &&
    attrs.uploadFileAlt != null && attrs.alt === attrs.uploadFileAlt &&
    !attrs.uploadAltEdited && !attrs.uploadSrcEdited;
}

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
    // Without its line breaks, which are no letters in the page.
    if (text !== node.textBetween(0, node.content.size, "", () => "")) unread = true;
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
    this.refused = new Map(); // forms of code blocks in a save the host refused: the next still has to say they are the author's, until one is accepted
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
    const batch = this.host._inflightOps;
    // The first change behind a sent generation starts from its after-state.
    // Reusing the old insert flag or original text would cancel a real delete
    // or edit as a local revert. Held input was never part of the batch.
    if (!entry || batch?.generations.get(id) === entry.generation) {
      const base = batch?.afterBlocks || this.host._debounceBaselineBlocks || this.baseline;
      entry = { id, kind: node.type.name, base: base.find(b => b.id === id), raw: {}, held: entry?.held ?? {} };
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
    // Which forms of a code block this author wrote in, undo included (code-forms.js).
    const wrote = new Map();
    transaction.steps.forEach((step, i) => {
      if (!(step instanceof AttrStep) || !CODE_FORMS.includes(step.attr)) return;
      const node = doc.nodeAt(transaction.mapping.slice(i + 1).map(step.pos));
      if (node?.type.name === "bpCode") wrote.set(node.attrs.bpId, [...(wrote.get(node.attrs.bpId) ?? []), step.attr]);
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
      if (node.type.name === "bpImage" && uploadNotice(node.attrs)) {
        this.entries.delete(id);
        return;
      }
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
    for (const [id, forms] of wrote) {
      const entry = this.entries.get(id);
      if (entry) entry.forms = [...new Set([...(entry.forms ?? []), ...forms])];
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
  overlay(doc, { forStamp = false } = {}) {
    const content = (doc.content || []).map((node, i) => {
      const live = this.host._editor.state.doc.maybeChild(i);
      const provisional = live && this.provisional.get(live);
      const id = node.attrs?.bpId ?? provisional?.id;
      const entry = this.entries.get(id);
      const attrs = entry?.kind === node.type ? entry.attrs : null;
      if (!attrs && !provisional) return node;
      return { ...node, attrs: { ...node.attrs, bpId: id, ...attrs } };
    });
    // Stamping maps every live node by index. Other projections must not
    // turn a failed paste into a new empty image during recovery or rebase.
    return { ...doc, content: forStamp ? content :
      content.filter(node => node.type !== "bpImage" || !uploadNotice(node.attrs)) };
  }

  // The forms of each code block that this author wrote in and that are not stored yet: { id: forms }.
  get wrote() {
    const all = new Map(this.refused);
    for (const [id, { forms }] of this.entries) if (forms) all.set(id, [...new Set([...(all.get(id) ?? []), ...forms])]);
    return all;
  }

  // The document to be diffed for a save, with those forms on it.
  withWrote(doc) {
    const known = this.wrote;
    const wrote = (node) => {
      const forms = node.type === "bpCode" && known.get(node.attrs?.bpId);
      if (forms) return { ...node, attrs: { ...node.attrs, bpCodeWrote: forms } };
      return ["bpSection", "bpExpandable"].includes(node.type) && node.content ? { ...node, content: node.content.map(wrote) } : node;
    };
    return known.size ? { ...doc, content: (doc.content || []).map(wrote) } : doc;
  }

  // A converter can legitimately drop a PM-only change. Before retiring it
  // verify that the projected value actually equals the authored value.
  // A section or fold-out is wholly sent when the stored one, with this save's
  // patches on it and on its children, is the one on the page. So a child's own
  // patch counts for the container too, and a patch of the title says nothing
  // about a child. Upload placeholders have their own gate.
  coverage(ops, base, after, deferred, settleReverts = true) {
    const covered = operationIds(ops);
    const whole = new Set(ops.filter(op => op.op !== "patch-block" && op.op !== "move-block").map(op => op.id ?? op.block?.id));
    const reverted = [];
    let sent;
    for (const entry of this.entries.values()) {
      const { id, parent } = entry;
      if (deferred.has(id) || (!entry.node && !entry.attrs && !entry.structural)) continue;
      const container = !parent && childrenOf(after.find(b => b.id === id)) && base.some(b => b.id === id);
      if (covered.has(id) && whole.has(id)) continue;
      if (parent && ops.some(op => op.block?.id === parent || op.id === parent &&
          (op.op === "remove-block" || Array.isArray(op.patch?.blocks) || Array.isArray(op.patch?.children)))) {
        covered.add(id);
        continue;
      }
      const lookup = blocks => parent
        ? childrenOf(blocks.find(b => b.id === parent))?.find(b => b.id === id)
        : blocks.find(b => b.id === id);
      const before = lookup(base), next = lookup(after);
      if (covered.has(id) && !container) {
        // A patch says nothing about the kind of a block, and so never makes one into another.
        if (before && next && blockKind(before) !== blockKind(next)) return false;
        continue;
      }
      if (before || next) {
        if (!before || !next) return false;
        // The stored block can carry aliases or unmodelled keys which
        // an unchanged editor projection legitimately omits. Use the
        // same codec to distinguish those from an omitted author edit.
        // What the author wrote in a code block is said there (withWrote). A change nobody
        // here made is left out, and must not keep the rest of the page from being saved.
        const now = this.withWrote(this.host._rt([next]));
        // All that the diff says of this block has to be in the save, a section's children with it.
        const changes = this.host._ro([before], now, { preserveNewIds: true });
        if (changes?.length) sent ??= new Set(ops.map(op => canonicalJSON(op)));
        if (!changes?.every(change => container && sent.has(canonicalJSON(change)))) return false;
        if ((parent || container || next.type === "code" || Object.keys(entry.raw).length) &&
            !saysSame(this.host._rt([container ? withPatches(before, ops) : before]), now)) return false;
      }
      if (!covered.has(id)) reverted.push(id);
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
      // Undo in a code block gives back the form that was written in, and leaves the others.
      if (entry.kind === "bpCode") for (const [key, value] of Object.entries(entry.attrs)) tr.setNodeAttribute(pos, key, value);
      // An empty section can be stored, but the editor takes no change in one. It gets a line to write on.
      else if (!node.childCount && !node.type.contentMatch.validEnd) {
        tr.replaceWith(pos, pos + node.nodeSize, node.type.createAndFill({ ...node.attrs, ...entry.attrs }, null, node.marks));
      } else tr.setNodeMarkup(pos, undefined, { ...node.attrs, ...entry.attrs });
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
    if (this.composing || this.failed || [...this.entries.values()].some(e => Object.keys(e.held).length)) return true;
    const doc = this.host._editor?.getJSON();
    for (const i of pendingUploadIndexes(doc, this.host._blocks)) {
      if (!uploadNotice(doc.content[i].attrs)) return true;
    }
    return false;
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
      delete entry.forms;
      this.prune(entry);
    }
  }

  generations(ids) {
    return new Map([...ids].map(id => [id, this.entries.get(id)?.generation]));
  }

  discardImagePicks(doc, discard) {
    if (!discard) return this.imagePicks.clear();
    for (const id of discard) this.imagePicks.delete(id);
    if (!this.imagePicks.size) return;
    // A parent choice also settles images whose attributes did not change.
    // Use the pre-install tree while provisional IDs are still available.
    const idOf = node => this.provisional.get(node)?.id ?? node.attrs.bpId;
    doc.descendants(node => {
      if (!discard.has(idOf(node))) return;
      node.descendants(child => { this.imagePicks.delete(idOf(child)); });
      return false;
    });
  }
}
