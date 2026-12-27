// undo-versions.js: which of the server's versions the page has shown, and whose each change in them is.
import { canonicalJSON } from "./projection-json.js";

// Whose a change is, the page reads from the server's revisions, never from the words. Each version
// is compared with the one before it. The answer to a save of this page, one revision on, was written
// on just the version before it, so all that differs there is this page's own: also a picture the
// server put in, or lines that went on to another canvas. What any other version changed is theirs
// until the page has shown it. So is all of an answer that skips a revision: the page can't know.
const versions = new WeakMap(); // canvas ─► { seen, rev, last, count, taken, others, changed: block id ─► [version], shown: [[block id, version]] }
const numbers = new WeakMap(); // a version's blocks ─► { version, next }: its number, and whether it can be all mine: it is the next revision

const whole = (rev) => (Number.isInteger(rev) ? rev : null); // another kind of revision has no next
// The canvas starts on these blocks, stored at the revision its host says.
export function startVersions(host) {
  const rev = whole(Number.parseInt(host.closest("[data-paper-rev]")?.dataset.paperRev, 10));
  versions.set(host, { seen: host._blocks || [], rev, count: 0, taken: 0, changed: new Map(), shown: [] });
}
export function versionsOf(host) {
  if (!versions.has(host)) startVersions(host);
  return versions.get(host);
}
// Blocks without an id are one: nothing tells which of them it was.
const blocksById = (blocks) => blocks.reduce((map, block) =>
  map.set(block.id ?? null, block.id == null ? [...(map.get(null) || []), block] : block), new Map());
// The blocks (their ids) that stand in another order in two versions, against any other that is in both.
function outOfOrder(one, other) {
  const place = new Map(other.map(({ id }, at) => [id, at]));
  const both = one.filter(({ id }) => id != null && place.has(id)).map(({ id }) => ({ id, at: place.get(id) }));
  const out = new Set();
  let far = -1;
  for (const { id, at } of both) if (at < far) out.add(id); else far = at;
  if (!out.size) return out;
  let near = Infinity;
  for (const { id, at } of both.reverse()) if (at > near) out.add(id); else near = at;
  return out;
}
// The most blocks that can keep their place from one order of ids to another. The rest are the ones moved.
export function keepPlace(before, after) {
  const place = new Map(after.map((id, at) => [id, at]));
  const ends = []; // the best last block for each length so far
  for (const id of before) if (place.has(id)) {
    let low = 0;
    for (let high = ends.length; low < high;) {
      const middle = (low + high) >> 1;
      if (place.get(ends[middle].id) < place.get(id)) low = middle + 1; else high = middle;
    }
    ends[low] = { id, last: ends[low - 1] };
  }
  const out = new Set();
  for (let end = ends.at(-1); end; end = end.last) out.add(end.id);
  return out;
}
// A version of the server's blocks reached the page; it may have to wait before it is shown. `wroteOn`: it answers
// a save of this page, written on that revision. When more has come since, what is new can be somebody else's.
export function sawVersion(host, blocks, revision, wroteOn) {
  const state = versionsOf(host);
  const rev = whole(revision);
  if (numbers.has(blocks) || (rev != null && state.rev != null && rev < state.rev)) return;
  const before = blocksById(state.seen);
  const now = blocksById(blocks);
  const turned = outOfOrder(state.seen, blocks);
  const ids = [...new Set([...before.keys(), ...now.keys()])].filter((id) => turned.has(id) ||
    JSON.stringify(before.get(id)) !== JSON.stringify(now.get(id)) && !equal(before.get(id), now.get(id)));
  const late = rev != null && whole(wroteOn) != null && rev !== wroteOn + 1;
  // The same revision again: when the line broke, a version can come before the answer that says it was mine.
  if (rev != null && rev === state.rev && !ids.length && state.last) {
    numbers.set(blocks, late ? { ...state.last, next: false } : state.last);
    return;
  }
  const version = ++state.count;
  const last = { version, next: !late && (rev == null || state.rev == null || rev === state.rev + 1) };
  numbers.set(blocks, last);
  // As this page has it stored, or sent it: nobody else's, though the answer was lost.
  const like = (list) => {
    const [byId, other] = [blocksById(list), turned.size ? outOfOrder(list, blocks) : turned];
    return { fits: (id) => equal(byId.get(id), now.get(id)) && !other.has(id), changed: (id) => !equal(byId.get(id), before.get(id)) };
  };
  const stored = like(host._blocks || []);
  const waiting = [...(host._inflightOps ? [host._inflightOps.afterBlocks] : []),
    ...(host._awaitingOwnEchoes || []).map((entry) => entry.blocks)].map(like);
  const isMine = (id) => stored.fits(id) || waiting.some((sent) => sent.fits(id) && (turned.has(id) || sent.changed(id)));
  for (const id of ids) if (!isMine(id)) state.changed.set(id, [...(state.changed.get(id) || []), version]);
  Object.assign(state, { seen: blocks, rev: rev ?? state.rev, last });
}
const forget = (state, gone) => { for (const [id, list] of state.changed) {
  const left = list.filter((version) => !gone(version, id));
  if (left.length) state.changed.set(id, left); else state.changed.delete(id);
} };
// The canvas gets a version to show. `answer`: it answers a save of this page that the server took.
// `stale`: a newer one came first, and this one is not shown.
export function takesVersion(host, blocks, answer, stale) {
  sawVersion(host, blocks);
  const state = versionsOf(host);
  const { version, next } = numbers.get(blocks) || {};
  if (version == null) return;
  if (answer && next) forget(state, (each) => each === version);
  if (stale) return;
  // After a broken line an older version can be shown once more. What came after it is then to be shown again too.
  for (const [id, later] of state.shown.filter((each) => each[1] > version)) {
    if (!state.changed.get(id)?.includes(later)) state.changed.set(id, [...(state.changed.get(id) || []), later]);
  }
  state.taken = version;
}
// The page now shows the version it got last, but for the blocks in `held`.
export function showsVersion(host, held = []) {
  const state = versionsOf(host);
  const waits = new Set(held.map(({ id }) => id));
  state.others ||= [...state.changed.values()].some((list) => list.some((version) => version <= state.taken));
  forget(state, (version, id) => {
    if (version > state.taken || waits.has(id)) return false;
    state.shown = [...state.shown.slice(-99), [id, version]];
    return true;
  });
}
// Whether somebody else changed this block in what the page is now to show.
export function isTheirs(host, id) {
  const { changed, taken } = versionsOf(host);
  return (changed.get(id ?? null) || []).some((version) => version <= taken);
}

export const equal = (a, b) => a === b || canonicalJSON(a) === canonicalJSON(b);
