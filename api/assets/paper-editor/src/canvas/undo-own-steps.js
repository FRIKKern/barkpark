// undo-own-steps.js: an undo or redo takes away only what its own step put in.
//
// ProseMirror's history undoes a stretch: all that stands between the first and the last
// letter of a step, also what somebody else has written in there since. Here that stretch
// is cut at their words, and only the person's own pieces go:
//
//   he|X|llo              ─► two small removals; X is not touched
//   on</p>|<p>B</p>|<p>   ─► the empty half goes; the paragraph between stays
//   a box of mine, X in it ─► my letters go; the box stays with X
//   a setting they changed ─► keeps their value
//   a line they moved     ─► stands as it is; in the lines they did not move, my undo goes on
//   a line whose latest version I chose instead of mine ─► stands as it is
//   nothing can go alone  ─► nothing changes, the page says so, and the step leaves the history
//
// Whose words they are is read from the history itself. It keeps a position map for every
// change that is not the person's own; what such a map put in after a step is not that
// step's. fromOthers() notes on the map which part of a server change is new. Without such
// a note after the step (one person alone), the history's own transaction runs untouched.
//
// Nothing of theirs is ever moved or put in again, so older and newer steps keep pointing
// right, and the history makes the redo from the removals that really ran.
import { Slice } from "@tiptap/pm/model";
import {
  AddMarkStep, Mapping, RemoveMarkStep, ReplaceAroundStep, ReplaceStep, StepMap,
} from "@tiptap/pm/transform";
import { t } from "../i18n.js";
import { canonicalJSON } from "./projection-json.js";

const HISTORY = "history$"; // prosemirror-history's plugin key, and the meta of its transactions

// StepMap ─► { words: [{ from, to }], settings: [{ pos, id, path, value }], forms: [{ from, to }], took: [{ from, text }],
//   put: [{ from, to }], moved: the id of a line that went from here to another place, latest: [{ from, to, back }], real }
const theirs = new WeakMap();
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
function versionsOf(host) {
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

const equal = (a, b) => a === b || canonicalJSON(a) === canonicalJSON(b);
const isRecord = (value) => value && typeof value === "object" && !Array.isArray(value);
const read = (attrs, path) => path.reduce((value, name) => value?.[name], attrs);
function write(value, [name, ...rest], next) {
  if (name === undefined) return next;
  if (!value || typeof value !== "object") return value;
  const copy = Array.isArray(value) ? value.slice() : { ...value };
  copy[name] = write(value[name], rest, next);
  return copy;
}
// The paths where two settings differ. Lists of another length are one value.
function changes(before, after, path = [], out = []) {
  if (equal(before, after)) return out;
  const both = (test) => test(before) && test(after);
  if (both(isRecord) || (both(Array.isArray) && before.length === after.length)) {
    for (const name of new Set([...Object.keys(before), ...Object.keys(after)])) {
      if (path.length || (name !== "bpId" && name !== "bpType")) {
        changes(before[name], after[name], [...path, Array.isArray(after) ? Number(name) : name], out);
      }
    }
  } else out.push({ path, value: after });
  return out;
}

// `…Source` and `…Rest` hold what the server last stored; the page does not show it.
const isSource = ({ path }) => /(Source|Rest)$/.test(path[0]);

// One entry for each position: a letter, an opening, a closing or a leaf.
function tokens(doc, from, to) {
  const out = [];
  doc.nodesBetween(from, to, (node, pos) => {
    if (node.isText) {
      for (let at = Math.max(from, pos); at < Math.min(to, pos + node.nodeSize); at++) out[at - from] = node.text[at - pos];
      return false;
    }
    const name = node.type.name;
    if (pos >= from) out[pos - from] = node.isLeaf ? `*${name}` : `<${name}`;
    if (!node.isLeaf && pos + node.nodeSize <= to) out[pos + node.nodeSize - 1 - from] = `>${name}`;
    return true;
  });
  return out;
}

// The whole text of the paragraphs (cells, points) a stretch touches.
function texts(doc, from, to) {
  const out = [];
  doc.nodesBetween(Math.max(0, from - 1), Math.min(doc.content.size, to + 1), (node, pos) => {
    if (!node.isTextblock) return true;
    const text = { from: pos + 1, to: pos + 1 + node.content.size };
    if (text.from < text.to && text.from <= to && from <= text.to) out.push(text);
    return false;
  });
  return out;
}

// Whether a place in a text stands inside one sign: a smiley of two halves, a family, a flag, a letter
// with its accent. What is theirs never begins or ends there: half a sign can't be shown or saved.
const signs = globalThis.Intl?.Segmenter ? new Intl.Segmenter() : null;
export function insideSign(text, at) {
  if (at <= 0 || at >= text.length) return false;
  const before = text.charCodeAt(at - 1);
  const next = text.charCodeAt(at);
  if (before < 0x300 && next < 0x300) return false;
  if (!signs) return before >= 0xd800 && before < 0xdc00 && next >= 0xdc00 && next < 0xe000;
  return signs.segment(text).containing(at).index !== at;
}
// Whether all of `part` stands in `text`, in its order; there can be more between. An e does not stand
// in an é: that is another sign.
const signsOf = (text) => (signs ? Array.from(signs.segment(text), ({ segment }) => segment) : [...text]);
const holds = (text, part) => {
  const rest = signsOf(text)[Symbol.iterator]();
  return signsOf(part).every((sign) => {
    for (let next = rest.next(); !next.done; next = rest.next()) if (next.value === sign) return true;
    return false;
  });
};
// Whether a stretch of theirs is just the words `part` that a step would put in at `at`: they stand there already.
// Some of the words, or more, or the same ones beside it, are not enough: a no would take what I had written.
const standThere = (doc, { from, to }, part, at) => {
  if ((at === from || at === to) && doc.textBetween(from, to, "\n", "\ufffc") === part) return true;
  // The same letters round it can make another stretch look like the new one: l in hello.
  return to - from === part.length && texts(doc, from, to).some((line) => {
    const all = doc.textBetween(line.from, line.to, "", "\ufffc");
    const rest = all.slice(0, from - line.from) + all.slice(to - line.from);
    const place = (at < to ? at : at - part.length) - line.from;
    return place >= 0 && place <= rest.length && rest.slice(0, place) + part + rest.slice(place) === all;
  });
};
const linesOf = (text) => text.split("\n").filter((line) => line.trim());
const lettersOf = (list) => list.map((token) => (token?.length === 1 ? token : "\n")).join("");

const historyOf = (state) => state.plugins.find((each) => each.key === HISTORY);
const mirrors = (items) => items.flatMap((item, i) =>
  (item.mirrorOffset != null && i >= item.mirrorOffset ? [i, i - item.mirrorOffset] : []));

// The parts of a stretch that are still there after `mapping`. What was put in where a part
// of it went is not a part of it.
function remains(mapping, from, to) {
  const first = mapping.mapResult(from, 1);
  const last = mapping.mapResult(to, -1);
  if (from >= to || first.pos >= last.pos) return [];
  // A single letter is there or not. Something put in just before it reads as "deleted after" too.
  if (to - from === 1) return last.pos - first.pos === 1 ? [{ from: first.pos, to: last.pos }] : [];
  if (!first.deletedAfter && !last.deletedBefore && last.pos - first.pos === to - from) return [{ from: first.pos, to: last.pos }];
  const middle = (from + to) >> 1;
  return [...remains(mapping, from, middle), ...remains(mapping, middle, to)];
}

// The same through one change, exactly.
function kept(map, { from, to }) {
  const out = [];
  let by = 0;
  map.forEach((start, end, _newStart, newEnd) => {
    if (from < Math.min(start, to)) out.push({ from: from + by, to: Math.min(start, to) + by });
    from = Math.max(from, end);
    by = newEnd - end;
  });
  if (from < to) out.push({ from: from + by, to: to + by });
  return out;
}

// How far a change moves a stretch it does not reach. Null: it reaches it.
function moves({ ranges, inverted }, { from, to }) {
  if (!ranges.length) return 0;
  if (ranges.length > 3) return null;
  const start = ranges[0];
  const before = ranges[inverted ? 2 : 1];
  const after = ranges[inverted ? 1 : 2];
  return Math.max(from, to) < start ? 0 : Math.min(from, to) > start + before ? after - before : null;
}
const move = (range, by) => (by ? { from: range.from + by, to: range.to + by } : range);

// Where the words noted in a branch of the history stand now. Most changes only add to the branch,
// so the last answer is kept, and only what is new since is followed.
const places = new WeakMap(); // the last item of a branch ─► { length, words }
function notedIn(branch) {
  const size = branch?.items.length;
  if (!size) return [];
  const last = branch.items.get(size - 1);
  if (places.get(last)?.length === size) return places.get(last).words;
  const added = [];
  let words = null;
  for (let at = size - 1; at >= 0 && !words; at--) {
    const item = branch.items.get(at);
    const known = at < size - 1 && places.get(item);
    if (known && known.length === at + 1) words = known.words;
    else if (item.mirrorOffset != null) break; // what went can have come back
    else added.unshift(item);
  }
  if (words || added.length === size) {
    words = added.reduce((now, item) => [
      ...now.flatMap((range) => kept(item.map, range)),
      ...((!item.step && theirs.get(item.map)?.words) || []),
    ], words || []);
  } else {
    const items = [];
    branch.items.forEach((item) => { items.push(item); });
    const maps = items.map((item) => item.map);
    const mirror = mirrors(items);
    words = items.flatMap((item, i) => (item.step ? [] : theirs.get(item.map)?.words || []).flatMap(({ from, to }) =>
      remains(new Mapping(maps, mirror, i + 1, maps.length), from, to)));
  }
  words = [...words].sort((a, b) => a.from - b.from).reduce((joined, range) => {
    const end = joined.at(-1);
    if (end && range.from <= end.to) joined[joined.length - 1] = { from: end.from, to: Math.max(end.to, range.to) };
    else joined.push(range);
    return joined;
  }, []);
  places.set(last, { length: size, words });
  return words;
}
function noted(state) {
  const { done, undone } = historyOf(state)?.getState(state) || {};
  return [...notedIn(done), ...notedIn(undone)];
}

// The text of a line, or of the box it is in, by its id.
const textOf = (doc, id) => doc.content.content.filter((node) => node.attrs.bpId === id)
  .map((node) => node.textBetween(0, node.content.size, "\n", "\ufffc")).join("\n");
// The lines of the paper, and what this one is made of: another list when a line was split, joined, moved or made another kind.
const boxesOf = (doc, id) => {
  const out = [];
  doc.forEach((line) => {
    out.push(line.attrs.bpId);
    if (line.attrs.bpId === id) { out.push(line.type.name); line.descendants((node) => { if (!node.isText) out.push(node.type.name); }); }
  });
  return out.join();
};
const times = (text, words) => text.split(words).length - 1;

// Note on its maps what a transaction from the server brings. Call it when the transaction is complete.
// `chosen`: the person took their version instead of the own words (Use latest); it is the paper as last saved. They had not seen
// those words, so a letter both wrote is theirs: a paragraph that differs is theirs as it stands. What the
// person had taken out there, and not saved, is back already: no undo puts it in once more (`latest`).
export function fromOthers(tr, host, chosen) {
  const earlier = tr.docChanged && host._editor ? noted(host._editor.state) : [];
  const theirBlock = (doc, from, to) => {
    let found = false;
    doc.nodesBetween(from, to, (node) => { found ||= isTheirs(host, node.attrs.bpId); return false; });
    return found;
  };
  let both = null; // the lines (their ids) that stand in the page both before and after
  const inBoth = (id) => {
    if (!both) {
      const [was, is] = [tr.before, tr.doc].map((doc) => { const ids = new Set(); doc.forEach((node) => { ids.add(node.attrs.bpId); }); return ids; });
      both = new Set([...is].filter((each) => each != null && was.has(each)));
    }
    return both.has(id);
  };
  // Whether I had something not saved in one of these lines when I chose. Only there is all of the line theirs.
  const unsaved = (doc, from, to) => {
    let found = false;
    if (chosen) doc.nodesBetween(from, to, ({ attrs: { bpId } }) => {
      const [saved, live] = [chosen, tr.before].map((each) => each.content.content.filter((node) => node.attrs.bpId === bpId));
      found ||= saved.length !== live.length || saved.some((node, n) => node.type !== live[n].type || !node.content.eq(live[n].content));
      return false;
    });
    return found;
  };
  const marked = []; // the texts whose marks the server's change has gone over
  tr.steps.forEach((step, i) => {
    if (step instanceof AddMarkStep || step instanceof RemoveMarkStep) marked.push({ from: step.from, to: step.to, i });
    const before = tr.docs[i];
    const after = tr.docs[i + 1] || tr.doc;
    const map = tr.mapping.maps[i];
    const words = [];
    const settings = [];
    const forms = []; // where anything came, went or changed kind
    const took = []; // the letters that went
    const put = []; // where something came, also mine in another box
    const latest = [];
    let moved = null;
    map.forEach((from, to, start, end) => {
      const old = tokens(before, from, to);
      const next = tokens(after, start, end);
      let head = 0;
      while (head < old.length && head < next.length && old[head] === next[head]) head++;
      let tail = 0;
      while (tail < old.length - head && tail < next.length - head && old.at(-1 - tail) === next.at(-1 - tail)) tail++;
      if (head || tail) {
        const [was, is] = [old, next].map(lettersOf);
        while (head && (insideSign(was, head) || insideSign(is, head))) head--;
        while (tail && (insideSign(was, was.length - tail) || insideSign(is, is.length - tail))) tail--;
      }
      // A section or a picture is put in anew when anything in it changes. What they wrote there
      // before is at the same distance from its start or its end, and is still theirs.
      for (const range of earlier) {
        const first = tr.mapping.slice(0, i).map(range.from, 1);
        const last = tr.mapping.slice(0, i).map(range.to, -1);
        const front = [Math.max(first, from), Math.min(last, from + head)];
        const back = [Math.max(first, to - tail), Math.min(last, to)];
        if (front[0] < front[1]) words.push({ from: start + front[0] - from, to: start + front[1] - from });
        if (back[0] < back[1]) words.push({ from: end - to + back[0], to: end - to + back[1] });
      }
      // A line they moved is taken out of one place and put in at another.
      const line = from === to ? after.resolve(start).nodeAfter : start === end ? before.resolve(from).nodeAfter : null;
      const elsewhere = line?.attrs.bpId != null && (from === to ? after : before).resolve(from).depth === 0 &&
        line.nodeSize === Math.max(to - from, end - start) && inBoth(line.attrs.bpId);
      if (elsewhere && start === end) moved = line.attrs.bpId;
      const mine = unsaved(before, from, to) || unsaved(after, start, end);
      if (!elsewhere && !mine && !theirBlock(before, from, to) && !theirBlock(after, start, end)) return;
      // The server fills up a table's short rows with empty cells: nobody wrote those.
      const wrote = (list) => list.slice(head, list.length - tail).some((token) => !/^.bpTable/.test(token));
      const byId = (doc, first, last) => {
        const found = new Map();
        if (first < last) doc.nodesBetween(first, last, (node, pos) => { if (node.attrs.bpId != null && pos >= first) found.set(node.attrs.bpId, node); });
        return found;
      };
      const known = byId(before, from, to);
      if (wrote(old) || wrote(next)) forms.push({ from: start + head, to: end - tail });
      const went = lettersOf(old.slice(head, old.length - tail));
      if (went.trim()) took.push({ from: from + head, text: went, moved });
      if (wrote(next)) put.push({ from: start + head, to: end - tail });
      if (mine && (wrote(old) || wrote(next))) for (const range of texts(after, start + head, end - tail)) {
        const { bpId } = after.resolve(range.from).node(1).attrs;
        const [saved, live] = [chosen, tr.before].map((doc) => textOf(doc, bpId));
        latest.push({ ...range, back: (words) => (words ? times(saved, words) > times(live, words) : boxesOf(chosen, bpId) !== boxesOf(tr.before, bpId)) });
      }
      if (mine && (wrote(old) || wrote(next))) words.push(...texts(after, start, end));
      else if (wrote(next)) {
        // Another kind of box round the same letters: the box is theirs, the letters are whose they were.
        const isBox = (token) => /^[<>]./.test(token);
        const part = next.slice(head, next.length - tail);
        const inBox = (list, at) => list.flatMap((token, n) => (isBox(token) ? [] : [{ token, at: at + n }]));
        const were = inBox(old.slice(head, old.length - tail), from + head);
        const are = inBox(part, start + head);
        const same = are.length > 0 && were.length === are.length && are.every(({ token }, n) => token === were[n].token);
        if (!same) words.push({ from: start + head, to: end - tail });
        else {
          part.forEach((token, n) => { if (isBox(token)) words.push({ from: start + head + n, to: start + head + n + 1 }); });
          const theirsWere = (pos) => earlier.some((range) => {
            const map = tr.mapping.slice(0, i);
            return map.map(range.from, 1) <= pos && pos < map.map(range.to, -1);
          });
          are.forEach(({ at }, n) => { if (theirsWere(were[n].at)) words.push({ from: at, to: at + 1 }); });
        }
      }
      if (start < end) after.nodesBetween(start, end, (node, pos) => {
        if (node.isText || pos < start) return;
        const id = node.attrs.bpId ?? null;
        const same = known.get(id) ?? (pos === start ? before.nodeAt(from) : null);
        if (same?.type !== node.type) return;
        for (const change of changes(same.attrs, node.attrs)) settings.push({ pos, id, ...change });
      });
    });
    const real = forms.length > 0 || !settings.every(isSource);
    if (real || words.length || settings.length) theirs.set(map, { words, settings, forms, took, put, moved, latest, real });
  });
  const forms = marked.flatMap(({ from, to, i }) => {
    const here = tr.mapping.slice(i).map(from, 1);
    const end = tr.mapping.slice(i).map(to, -1);
    if (!theirBlock(tr.doc, here, end)) return [];
    const was = tr.before.slice(tr.mapping.invert().map(here, 1), tr.mapping.invert().map(end, -1));
    return tr.doc.slice(here, end).eq(was) ? [] : [{ from: here, to: end }];
  });
  if (forms.length) {
    // Marks move nothing, and have no map of their own to note this on: an empty step carries it.
    tr.step(new ReplaceStep(0, 0, Slice.empty));
    theirs.set(tr.mapping.maps.at(-1), { words: [], settings: [], forms, real: true });
  }
  return tr;
}

const depth = (doc, pos) => doc.resolve(pos).depth;
const isFlat = (doc, { from, to }) => depth(doc, from) === depth(doc, to);
function without({ from, to }, holes) {
  const out = [];
  for (const hole of holes) {
    if (from < hole.from) out.push({ from, to: hole.from });
    from = Math.max(from, hole.to);
  }
  if (from < to) out.push({ from, to });
  return out;
}
// True when `size` positions from `pos` only close (-1) or only open (1) nodes.
function only(doc, pos, size, side) {
  if (pos < 0 || pos + size > doc.content.size) return false;
  for (let at = pos; at < pos + size; at++) if (depth(doc, at + 1) !== depth(doc, at) + side) return false;
  return true;
}

// Two halves of a split (`x</p>` and `<p>y`) with something of theirs between: read as
// `x` and `<p>y</p>` when the second half has nothing else in it, or as `<p>x</p>` and
// `y` when the first has not. `slid`: the same in the step's own map.
function slide(doc, pieces, map, rest) {
  const first = pieces[0];
  const last = pieces.at(-1);
  const size = depth(doc, first.from) - depth(doc, first.to);
  if (size <= 0 || depth(doc, last.to) - depth(doc, last.from) !== size) return null;
  if (!pieces.slice(1, -1).every((piece) => isFlat(doc, piece))) return null;
  let start, added;
  map.forEach((from, to, newFrom, newTo) => { start = from; added = from === to && from === newFrom ? newTo - newFrom : 0; });
  const offset = (from) => { // where, in what the step put in, the `size` tokens at `from` stand
    for (let at = 0; at + size <= added; at++) {
      if (rest.map(start + at, 1) === from && rest.map(start + at + size, -1) === from + size) return at;
    }
    return -1;
  };
  if (only(doc, first.to - size, size, -1) && only(doc, last.to, size, -1)) {
    const at = offset(first.to - size);
    if (at >= 0) return {
      pieces: [{ from: first.from, to: first.to - size }, ...pieces.slice(1, -1), { from: last.from, to: last.to + size }],
      map: new StepMap([...(at ? [start, 0, at] : []), start + size, 0, added - at]),
    };
  }
  if (only(doc, last.from, size, 1) && only(doc, first.from - size, size, 1)) {
    const at = offset(last.from);
    const keep = [];
    for (let i = 0; i < size; i++) {
      const goes = doc.nodeAt(first.from - size + i);
      const stays = doc.nodeAt(last.from + i);
      if (goes.type !== stays.type) return null;
      keep.push({ pos: last.from + i, attrs: goes.attrs });
    }
    if (at >= 0) return {
      pieces: [{ from: first.from - size, to: first.to }, ...pieces.slice(1, -1), { from: last.from + size, to: last.to }],
      map: new StepMap([start - size, 0, size + at, ...(added - at - size ? [start, 0, added - at - size] : [])]),
      keep, // the half that stays is the paragraph that was split
    };
  }
  return null;
}

// The letters and whole nodes in the pieces; what only half stands in them (a box round theirs) stays.
function letters(doc, pieces) {
  const out = [];
  for (const { from, to } of pieces) doc.nodesBetween(from, to, (node, pos) => {
    const end = pos + node.nodeSize;
    if (!node.isText && (pos < from || end > to)) return true;
    out.push({ from: Math.max(from, pos), to: Math.min(to, end) });
    return false;
  });
  return out.reduce((joined, range) => {
    if (joined.at(-1)?.to === range.from) joined.at(-1).to = range.to;
    else joined.push({ ...range });
    return joined;
  }, []);
}

// A step that sets something on a picture puts the picture in anew, in its own place.
const setsLeaf = (doc, step) => {
  const node = doc.nodeAt(step.from);
  const next = step instanceof ReplaceStep && step.slice.content.childCount === 1 ? step.slice.content.firstChild : null;
  return !!node && !!next && node.isLeaf && !node.isText && next.type === node.type && step.to === step.from + node.nodeSize;
};

function findId(doc, id) {
  let found = null;
  if (id != null) doc.descendants((node, pos) => {
    if (found == null && node.attrs.bpId === id) found = pos;
    return found == null;
  });
  return found;
}

// The ids of the whole blocks a step puts in. A block that is open at an end is a line split in two.
function wholeBlocks(slice) {
  const out = [];
  const walk = (content, openStart, openEnd) => content.forEach((node, _offset, i) => {
    const start = i === 0 ? openStart : 0;
    const end = i === content.childCount - 1 ? openEnd : 0;
    if (!start && !end && node.attrs.bpId != null) out.push(node.attrs.bpId);
    walk(node.content, Math.max(0, start - 1), Math.max(0, end - 1));
  });
  walk(slice.content, slice.openStart, slice.openEnd);
  return out;
}
function countIds(doc, ids) {
  const count = new Map();
  // An empty line that Enter made can still have the id of the line above.
  doc.descendants((node) => { if (ids.has(node.attrs.bpId) && (node.textContent || !node.isTextblock)) count.set(node.attrs.bpId, (count.get(node.attrs.bpId) || 0) + 1); });
  return count;
}

// The history's next undo or redo with their words left alone. Null: it is the history's own
// to do. `tr` is null when nothing of the step can be taken back; it then leaves the history.
// `others`: somebody else has changed something in this paper since it was opened here.
// `turnedAway`: the page takes no such change, so the step is one that can't be taken back.
function ownStep(state, isRedo, others, turnedAway) {
  const plugin = historyOf(state);
  const history = plugin?.getState(state);
  const branch = isRedo ? history?.undone : history?.done;
  if (!branch?.eventCount) return null;
  let begin = branch.items.length - 1;
  while (!branch.items.get(begin).selection) begin--;
  const items = [];
  branch.items.slice(begin).forEach((item) => { items.push(item); });

  const Item = items[0].constructor;
  const maps = items.map((item) => item.map);
  const mirror = mirrors(items);
  const after = (from) => new Mapping(maps, mirror, from, maps.length);
  const Branch = branch.constructor;
  const made = (popped, other) => new history.constructor(isRedo ? other : popped, isRedo ? popped : other, null, 0, -1);
  // What the step put in and could not take back stands from now on as theirs do: no older step takes it.
  const note = (words) => {
    const map = new StepMap([0, 0, 0]); // moves nothing; without a range it would be the one empty map all share
    theirs.set(map, { words, settings: [], real: true });
    return new Item(map);
  };
  const refuse = () => {
    const was = new Mapping(items.map((item) => item.map), mirror.filter((_, n) => mirror[n - n % 2] < items.length));
    const words = [];
    items.forEach((item, i) => {
      if (!item.step) return;
      const slice = item.step.slice?.content;
      const text = !!slice?.textBetween(0, slice.size); // a line put in anew: theirs can stand in it
      item.map.forEach((from, to, start, end) => {
        const range = { from: was.slice(i + 1).map(start, 1), to: was.slice(i + 1).map(end, -1) };
        if ((text || end - start > to - from) && range.from < range.to) words.push(range);
      });
    });
    const left = items.map((item) => new Item(item.map, undefined, undefined, item.mirrorOffset));
    return { tr: null, history: made(
      new Branch(branch.items.slice(0, begin).append([...left, note(words)]), branch.eventCount - 1),
      isRedo ? history.done : history.undone) };
  };
  if (turnedAway) return refuse();

  const tr = state.tr;
  let cut = false; // something was done otherwise than the history does it
  // Where theirs of the changes after step `i` stand now, those that touch what the step is about. What stands
  // outside it stays outside, so only its own stretch is followed.
  const theirsIn = (i, kind, beside = 0) => {
    const theirsOf = (at) => (at < items.length && !items[at].step && theirs.get(maps[at])?.[kind]) || [];
    const mapped = (map, range) => {
      const by = moves(map, range);
      return by == null ? { ...range, from: map.map(range.from, 1), to: map.map(range.to, -1) } : { ...range, ...move(range, by) };
    };
    let about = { from: items[i].step.from, to: items[i].step.to };
    let found = [];
    for (let at = i + 1; at < maps.length; at++) {
      const map = maps[at];
      if (map.ranges.length) {
        const back = mirror.some((each, n) => each === at && mirror[n ^ 1] > at); // what it takes away comes back
        if (back && map.ranges[map.inverted ? 2 : 1] && moves(map, about) == null) {
          return maps.flatMap((_, n) => (n > i ? theirsOf(n) : []).map(({ from, to, back }) =>
            ({ back, from: after(n + 1).map(from, 1), to: after(n + 1).map(to, -1) })));
        }
        about = mapped(map, about);
        found = found.map((range) => mapped(map, range));
      }
      // Where the step only puts something in, what came in just there stands between its two sides.
      const [low, high] = [Math.min(about.from, about.to) - beside, Math.max(about.from, about.to) + beside];
      for (const range of theirsOf(at)) if (range.from <= high && range.to >= low) found.push(range);
    }
    return found;
  };
  const boxes = []; // what stays of this step's own, because theirs stand in it
  let puts = false; // the step puts something back
  let putsBlocks = false; // whole blocks, with the text they had
  let removed = false; // they took away what the step had made
  let vanished = false; // something the step was about went without an undo of mine
  let reshaped = false; // theirs changed something in blocks the step takes away
  const back = new Set(); // the ids of the whole blocks it puts back
  const apply = (step, mirrorOf) => {
    if (tr.maybeStep(step).failed) return false;
    maps.push(tr.mapping.maps.at(-1));
    if (mirrorOf != null) mirror.push(maps.length - 1, mirrorOf);
    return true;
  };
  // The change that what step `i` was about went with, when it is gone. Null: it is there, or went with a step
  // of mine. True: which one can't be told. A change that is no step is theirs, the server's, or a step of mine
  // that could not be undone.
  const goneWith = (i) => {
    const rest = items[i].step.map(after(i + 1));
    const wide = items[i].step.from < items[i].step.to;
    if (rest && !(wide && rest.from === rest.to)) return null;
    for (let step = items[i].step, j = i + 1; j < items.length; j++) {
      step = step.map(maps[j]);
      if (!step || (wide && step.from === step.to)) return items[j].step ? null : maps[j];
    }
    return items.slice(i + 1).some((item) => !item.step) || null; // with several changes together
  };
  // They took out letters of mine that step `i` is about, and put them in again in the same place, or wrote
  // at several places among them at once, or made another box of the line. The step no longer knows those
  // letters: they would stay when the rest goes.
  const cameBack = (i) => {
    if (items[i].step.from === items[i].step.to) return false;
    const through = (map, range, side) => {
      const by = moves(map, range);
      return by == null ? { ...range, from: map.map(range.from, side), to: map.map(range.to, -side) } : { ...range, ...move(range, by) };
    };
    let about = { from: items[i].step.from, to: items[i].step.to };
    let foreign = []; // what they wrote in there themselves
    let taken = [];
    let gone = []; // those that stand in a line they moved
    for (let at = i + 1; at < items.length; at++) {
      const noted = items[at].step ? null : theirs.get(maps[at]);
      for (const { from, text, moved } of noted?.took || []) {
        const part = { from: Math.max(about.from, from), to: Math.min(about.to, from + text.length) };
        if (part.from < part.to) for (const mine of without(part, foreign)) {
          for (const line of text.slice(mine.from - from, mine.to - from).split("\n")) if (line.trim()) (moved == null ? taken : gone).push({ ...mine, text: line, moved });
        }
      }
      about = through(maps[at], about, -1);
      taken = taken.map((range) => through(maps[at], range, -1));
      foreign = foreign.map((range) => through(maps[at], range, 1)).filter(({ from, to }) => from < to);
      foreign.push(...(noted?.words || []).filter(({ from, to }) => from < about.to && to > about.from));
      foreign.sort((one, two) => one.from - two.from);
      for (const part of noted?.put || []) {
        const here = taken.filter(({ from, to }) => part.from < to && part.to > from);
        if (!here.length) continue;
        const [start, end] = [after(at + 1).map(part.from, 1), after(at + 1).map(part.to, -1)];
        const lines = start < end ? tr.doc.textBetween(start, end, "\n", "\n").split("\n") : [];
        if (lines.some((now) => now.trim() && here.some(({ text }) => holds(text, now) || holds(now, text)))) return true;
      }
    }
    return gone.some(({ text, moved }) => {
      const at = findId(tr.doc, moved);
      return at != null && linesOf(tr.doc.textBetween(at, at + tr.doc.nodeAt(at).nodeSize, "\n", "\n"))
        .some((now) => holds(text, now) || holds(now, text));
    });
  };
  // Step `i` puts words back that stand there already: they put them in again, or they came with the latest version.
  const standsAgain = (i, { from, to }) => {
    const slice = items[i].step.slice?.content;
    if (!slice?.size) return false;
    const words = slice.textBetween(0, slice.size, "\n", "\ufffc"), hasWords = !!words.trim();
    const parts = hasWords ? linesOf(words) : words.split("\n").filter(Boolean); // a space alone is something too
    if (!parts.length) parts.push(""); // only a line break, or another kind of line
    return (hasWords && theirsIn(i, "put", words.length).some((put) => put.from < put.to && standThere(tr.doc, put, words, from))) ||
      theirsIn(i, "latest").some((range) => range.from <= to + 4 && range.to >= from - 4 && parts.some(range.back));
  };
  // Another step of mine took out something step `i` had put in: a letter I typed and deleted again. It would
  // come back with the undo, and no longer be known as that step's.
  const tookOwn = (i) => {
    let { from, to } = items[i].step;
    for (let at = i + 1; at < items.length; at++) {
      let found = false;
      if (items[at].step) maps[at].forEach((start, end) => { found ||= Math.max(start, from) < Math.min(end, to); });
      if (found) return true;
      [from, to] = [maps[at].map(from, -1), maps[at].map(to, 1)];
    }
    return false;
  };
  if (!items.some((item) => !item.step && theirs.get(item.map)?.real)) {
    // The history's own to do. When two write, and it would find nothing of the step any more, the page says so.
    return others && items.every((item, i) => !item.step || goneWith(i)) ? refuse() : null;
  }
  for (let i = items.length - 1; i >= 0; i--) {
    const own = items[i].step;
    if (!own) continue;
    const rest = after(i + 1);
    const step = own.map(rest);
    const gone = goneWith(i);
    if (gone) vanished = true;
    if (gone && own.from < own.to) removed = true; // the line stands elsewhere now: never put back beside it
    if (theirs.get(gone)?.real) {
      cut = removed = true;
      // What the step was about stands in a line they moved: it would stay as it is.
      const { moved } = theirs.get(gone);
      if (tookOwn(i) || (moved != null && findId(tr.doc, moved) != null)) return refuse();
    }
    // A line I moved: when it can't be put back, it isn't taken away either.
    if (!step && gone && own.slice?.size) return refuse();
    if (!step) continue;
    if (standsAgain(i, step)) return refuse();
    const holes = [];
    if (step.from < step.to) for (const range of theirsIn(i, "words")) {
      const from = Math.max(range.from, step.from);
      const to = Math.min(range.to, step.to);
      if (from < to) holes.push({ from, to });
    }
    holes.sort((a, b) => a.from - b.from);
    if (step instanceof ReplaceStep && step.slice.size) {
      puts = true;
      for (const id of wholeBlocks(step.slice)) back.add(id);
      if (step.slice.content.firstChild.isBlock) putsBlocks = true;
    }
    if (step instanceof ReplaceStep && step.from < step.to && !(tr.doc.resolve(step.from).parent.isTextblock &&
        tr.doc.resolve(step.from).sameParent(tr.doc.resolve(step.to)))) {
      reshaped ||= theirsIn(i, "forms").some(({ from, to }) => to > step.from && from < step.to); // beside it is not in it
    }
    if (!holes.length || setsLeaf(tr.doc, step)) {
      if (!apply(step, i)) return refuse();
      continue;
    }
    cut = true;
    let pieces = without(step, holes);
    if (!pieces.length) removed = true;
    if (step.slice?.size && !pieces.length) return refuse(); // what it would put back has no place of its own
    // Several blocks go back where a block of theirs stands between mine: theirs would end up after them all.
    if (step.slice?.content.childCount > 1 && !step.slice.openStart && !step.slice.openEnd && pieces.length > 1 &&
        holes.some(({ from }) => !tr.doc.resolve(from).parent.isTextblock)) return refuse();
    if (step instanceof AddMarkStep || step instanceof RemoveMarkStep) {
      for (const { from, to } of pieces) if (!apply(new step.constructor(from, to, step.mark))) return refuse();
      continue;
    }
    if (step instanceof ReplaceAroundStep) {
      if (holes.some(({ from, to }) => from < step.gapFrom || to > step.gapTo) || !apply(step, i)) return refuse();
      continue;
    }
    if (!(step instanceof ReplaceStep)) return refuse();
    let keep = [];
    if (!pieces.every((piece) => isFlat(tr.doc, piece))) {
      const slid = !step.slice.size && slide(tr.doc, pieces, items[i].map, rest);
      if (slid) {
        ({ pieces } = slid);
        keep = slid.keep || [];
        maps[i] = slid.map;
      } else {
        const inside = letters(tr.doc, pieces);
        for (const piece of pieces) boxes.push(...without(piece, inside).map((range) => ({ ...range, at: maps.length })));
        pieces = inside;
      }
    }
    for (const { pos, attrs } of keep) {
      for (const [name, value] of Object.entries(attrs)) {
        if (!equal(tr.doc.nodeAt(pos).attrs[name], value)) { tr.setNodeAttribute(pos, name, value); maps.push(tr.mapping.maps.at(-1)); } // moves nothing
      }
    }
    if (step.slice.size && pieces[0]?.from !== step.from) pieces.unshift({ from: step.from, to: step.from });
    for (let n = pieces.length - 1; n >= 0; n--) {
      const first = n === 0 && step.slice.size > 0;
      if (pieces[n].from === pieces[n].to && !first) continue;
      if (!apply(new ReplaceStep(pieces[n].from, pieces[n].to, first ? step.slice : Slice.empty), first ? i : null)) return refuse();
    }
  }
  // Their words would stay in one box while the step puts the old one back beside it.
  if (boxes.length && puts) return refuse();
  // The block would come back as it was before they changed it, or though they took it away.
  if ((reshaped || removed) && putsBlocks) return refuse();
  // The block stands somewhere else, moved there by a step that could not be undone: never two of it.
  if (back.size) {
    const had = countIds(state.doc, back);
    for (const [id, count] of countIds(tr.doc, back)) if (count > Math.max(1, had.get(id) || 0)) return refuse();
  }

  // A setting they changed keeps their value.
  const done = tr.steps.length;
  const settings = new Map(); // only the last of each counts
  items.forEach((item, at) => {
    if (!item.step) for (const each of theirs.get(maps[at])?.settings || []) {
      const name = JSON.stringify([each.id ?? at, each.path]);
      settings.delete(name);
      settings.set(name, { ...each, after: at + 1 });
    }
  });
  for (const { pos, id, path, value, after: first } of settings.values()) {
    const at = new Mapping(maps, mirror, first, items.length).map(pos, 1);
    const now = state.doc.nodeAt(at);
    if (!now || (id != null && now.attrs.bpId !== id) || !equal(read(now.attrs, path), value)) continue;
    let to = tr.mapping.map(at, 1);
    const fits = (node) => node?.type === now.type;
    const there = tr.doc.nodeAt(to);
    if (!fits(there) || (there.attrs.bpId != null && there.attrs.bpId !== now.attrs.bpId)) to = findId(tr.doc, id);
    const node = to == null ? null : tr.doc.nodeAt(to);
    if (!fits(node)) {
      if (isSource({ path })) continue;
      return refuse(); // it would go with the box
    }
    if (equal(read(node.attrs, path), value)) continue;
    tr.setNodeAttribute(to, path[0], write(node.attrs[path[0]], path.slice(1), value));
    if (node.attrs.bpId == null && now.attrs.bpId != null) tr.setNodeAttribute(to, "bpId", now.attrs.bpId);
  }
  for (const map of tr.mapping.maps.slice(tr.mapping.maps.length - (tr.steps.length - done))) maps.push(map);
  if (tr.steps.length > done) cut = true;
  if (items.some((item, i) => item.step && cameBack(i))) return refuse(); // some of my words would stay, and nothing would say so
  if (!cut && !vanished) return null;
  if (tr.doc.eq(state.doc)) return refuse(); // the page says so each time my words stay
  if (!cut) return null;

  const partner = new Map();
  for (let n = 0; n < mirror.length; n += 2) partner.set(mirror[n], mirror[n + 1]);
  const left = maps.map((map, n) => new Item(map, undefined, undefined, partner.has(n) ? n - partner.get(n) : undefined));
  if (boxes.length) left.push(note(boxes.map(({ from, to, at }) => ({ from: after(at).map(from, 1), to: after(at).map(to, -1) }))));
  const added = (isRedo ? history.done : history.undone)
    .addTransform(tr, state.selection.getBookmark(), plugin.spec.config, false);
  tr.setSelection(items[0].selection.map(new Mapping(maps, mirror, 0, maps.length)).resolve(tr.doc));
  return { tr, history: made(new Branch(branch.items.slice(0, begin).append(left), branch.eventCount - 1), added) };
}

// Every undo and redo of a canvas passes here: its commands, its keys, the browser's own
// menu and gestures all dispatch the history's transaction.
export function undoOwnSteps(host) {
  const { view } = host._editor;
  startVersions(host);
  const dispatch = view.props.dispatchTransaction;
  view.setProps({ dispatchTransaction(tr) {
    const redo = tr.getMeta(HISTORY)?.redo;
    if (redo == null) return dispatch(tr);
    const { others } = versionsOf(host);
    let own = ownStep(view.state, redo, others);
    // The page drops a change that puts their picture into a list point of mine, say. The step would stay
    // the next one for ever, and none before it could be undone.
    const change = own ? own.tr : tr;
    if (others && change?.docChanged && !view.state.filterTransaction(change)) {
      host.querySelector("[data-bp-text-boundary]")?.remove(); // one message, not two
      own = ownStep(view.state, redo, others, true);
    }
    if (!own) return dispatch(tr);
    if (tr.scrolledIntoView) own.tr?.scrollIntoView();
    dispatch((own.tr || view.state.tr).setMeta(HISTORY, { redo, historyState: own.history }));
    if (!own.tr) host._showHTMLPasteNotice(redo
      ? t("Can't redo this: it has been changed elsewhere since.")
      : t("Can't undo this: it has been changed elsewhere since."));
  } });
}
