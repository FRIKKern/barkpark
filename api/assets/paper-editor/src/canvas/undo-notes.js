// undo-notes.js: what a change from somebody else brought, noted on its map for the undo (undo-own-steps.js) to read.
import { Mark, Slice } from "@tiptap/pm/model";
import { AddMarkStep, Mapping, RemoveMarkStep, ReplaceStep } from "@tiptap/pm/transform";
import { equal, isTheirs } from "./undo-versions.js";

export const HISTORY = "history$"; // prosemirror-history's plugin key, and the meta of its transactions

// StepMap ─► { words: [{ from, to }], settings: [{ pos, id, path, value }], forms: [{ from, to, mark, now }], took: [{ from, text }],
//   put: [{ from, to }], moved: the id of a line that went from here to another place, latest: [{ from, to, back }], real }
export const theirs = new WeakMap();
const isRecord = (value) => value && typeof value === "object" && !Array.isArray(value);
export const read = (attrs, path) => path.reduce((value, name) => value?.[name], attrs);
export function write(value, [name, ...rest], next) {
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
export const isSource = ({ path }) => /(Source|Rest)$/.test(path[0]);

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
export const holds = (text, part) => {
  const rest = signsOf(text)[Symbol.iterator]();
  return signsOf(part).every((sign) => {
    for (let next = rest.next(); !next.done; next = rest.next()) if (next.value === sign) return true;
    return false;
  });
};
// Whether a stretch of theirs is just the words `part` that a step would put in at `at`: they stand there already.
// Some of the words, or more, or the same ones beside it, are not enough: a no would take what I had written.
export const standThere = (doc, { from, to }, part, at) => {
  if ((at === from || at === to) && doc.textBetween(from, to, "\n", "\ufffc") === part) return true;
  // The same letters round it can make another stretch look like the new one: l in hello.
  return to - from === part.length && texts(doc, from, to).some((line) => {
    const all = doc.textBetween(line.from, line.to, "", "\ufffc");
    const rest = all.slice(0, from - line.from) + all.slice(to - line.from);
    const place = (at < to ? at : at - part.length) - line.from;
    return place >= 0 && place <= rest.length && rest.slice(0, place) + part + rest.slice(place) === all;
  });
};
export const linesOf = (text) => text.split("\n").filter((line) => line.trim());
const lettersOf = (list) => list.map((token) => (token?.length === 1 ? token : "\n")).join("");

export const historyOf = (state) => state.plugins.find((each) => each.key === HISTORY);
export const mirrors = (items) => items.flatMap((item, i) =>
  (item.mirrorOffset != null && i >= item.mirrorOffset ? [i, i - item.mirrorOffset] : []));

// Where a mark (a link, bold) differs on the same letters in two papers. `now`: what stands there of that kind.
function markChanges(before, at, after, start, size) {
  const out = [];
  for (let n = 0; n < size; n++) {
    const [was, is] = [before.nodeAt(at + n), after.nodeAt(start + n)].map((node) => (node?.isInline ? node.marks : Mark.none));
    if (!Mark.sameSet(was, is)) for (const mark of new Set([...was, ...is].map(({ type }) => type))) {
      const [had, now] = [was, is].map((marks) => marks.filter(({ type }) => type === mark));
      const last = out.findLast((each) => each.mark === mark);
      if (Mark.sameSet(had, now)) continue;
      if (last?.to === start + n && Mark.sameSet(last.now, now)) last.to++;
      else out.push({ from: start + n, to: start + n + 1, mark, now });
    }
  }
  return out;
}
// Where the text that begins at `$at` begins in the paper as last saved. Null: it had other letters there.
function savedAt(saved, $at) {
  const id = $at.node(1).attrs.bpId;
  let [node, pos] = [saved, 0];
  for (let depth = 0; depth < $at.depth; depth++) {
    const at = depth || id == null ? $at.index(depth) : node.content.content.findIndex(({ attrs }) => attrs.bpId === id);
    if (!node.maybeChild(at)) return null;
    for (let i = 0; i < at; i++) pos += node.child(i).nodeSize;
    node = node.child(at);
    pos += 1;
  }
  return node.content.size === $at.parent.content.size && node.textContent === $at.parent.textContent ? pos : null;
}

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
function kept(map, { from, to, ...rest }) {
  const out = [];
  let by = 0;
  map.forEach((start, end, _newStart, newEnd) => {
    if (from < Math.min(start, to)) out.push({ ...rest, from: from + by, to: Math.min(start, to) + by });
    from = Math.max(from, end);
    by = newEnd - end;
  });
  if (from < to) out.push({ ...rest, from: from + by, to: to + by });
  return out;
}

// How far a change moves a stretch it does not reach. Null: it reaches it.
export function moves({ ranges, inverted }, { from, to }) {
  if (!ranges.length) return 0;
  if (ranges.length > 3) return null;
  const start = ranges[0];
  const before = ranges[inverted ? 2 : 1];
  const after = ranges[inverted ? 1 : 2];
  return Math.max(from, to) < start ? 0 : Math.min(from, to) > start + before ? after - before : null;
}
export const move = (range, by) => (by ? { from: range.from + by, to: range.to + by } : range);

// Where the words (or the marks, `kind` forms) noted in a branch of the history stand now. Most changes only add to the branch,
// so the last answer is kept, and only what is new since is followed.
const placesOf = { words: new WeakMap(), forms: new WeakMap() }; // the last item of a branch ─► { length, words }
function notedIn(branch, kind) {
  const places = placesOf[kind];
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
      ...((!item.step && theirs.get(item.map)?.[kind]) || []),
    ], words || []);
  } else {
    const items = [];
    branch.items.forEach((item) => { items.push(item); });
    const maps = items.map((item) => item.map);
    const mirror = mirrors(items);
    words = items.flatMap((item, i) => (item.step ? [] : theirs.get(item.map)?.[kind] || []).flatMap(({ from, to, ...rest }) =>
      remains(new Mapping(maps, mirror, i + 1, maps.length), from, to).map((part) => ({ ...rest, ...part }))));
  }
  if (kind === "words") words = [...words].sort((a, b) => a.from - b.from).reduce((joined, range) => {
    const end = joined.at(-1);
    if (end && range.from <= end.to) joined[joined.length - 1] = { from: end.from, to: Math.max(end.to, range.to) };
    else joined.push(range);
    return joined;
  }, []);
  places.set(last, { length: size, words });
  return words;
}
function noted(state, kind) {
  const { done, undone } = historyOf(state)?.getState(state) || {};
  const all = [...notedIn(done, kind), ...notedIn(undone, kind)];
  if (kind === "words") return all;
  // A change of theirs is noted in both branches, and what is found here is noted anew: a mark counts once, or each save doubles it.
  const seen = new Map(); // where ─► the marks noted there
  return all.filter(({ from, to, mark, now = [] }) => {
    const there = seen.get(`${from}-${to}`) || [];
    if (there.some((each) => each.mark === mark && Mark.sameSet(each.now, now))) return false;
    seen.set(`${from}-${to}`, [...there, { mark, now }]);
    return true;
  });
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
  const earlier = tr.docChanged && host._editor ? noted(host._editor.state, "words") : [];
  const earlierMarks = tr.docChanged && host._editor ? noted(host._editor.state, "forms").filter(({ mark }) => mark) : [];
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
    const stood = []; // the marks they had set before, in what is put in anew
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
      for (const range of [...earlier, ...earlierMarks]) {
        const { from: _from, to: _to, ...rest } = range;
        const list = range.mark ? stood : words;
        const first = tr.mapping.slice(0, i).map(range.from, 1);
        const last = tr.mapping.slice(0, i).map(range.to, -1);
        const front = [Math.max(first, from), Math.min(last, from + head)];
        const back = [Math.max(first, to - tail), Math.min(last, to)];
        if (front[0] < front[1]) list.push({ ...rest, from: start + front[0] - from, to: start + front[1] - from });
        if (back[0] < back[1]) list.push({ ...rest, from: end - to + back[0], to: end - to + back[1] });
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
      forms.push(...markChanges(before, from, after, start, head), ...markChanges(before, to - tail, after, end - tail, tail));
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
    if (real || words.length || settings.length || stood.length) theirs.set(map, { words, settings, forms: [...forms, ...stood], took, put, moved, latest, real });
  });
  const lines = new Map(marked.flatMap(({ from, to, i }) =>
    texts(tr.doc, tr.mapping.slice(i).map(from, 1), tr.mapping.slice(i).map(to, -1))).map((line) => [line.from, line]));
  const back = tr.mapping.invert();
  const forms = [...lines.values()].flatMap(({ from, to }) => {
    if (!chosen && !theirBlock(tr.doc, from, to)) return [];
    const saved = chosen && savedAt(chosen, tr.doc.resolve(from)); // what I had marked and not saved hides what they did
    return [...markChanges(tr.before, back.map(from, 1), tr.doc, from, to - from),
      ...(saved ? markChanges(chosen, saved, tr.doc, from, to - from) : [])];
  });
  if (forms.length) {
    // Marks move nothing, and have no map of their own to note this on: an empty step carries it.
    tr.step(new ReplaceStep(0, 0, Slice.empty));
    theirs.set(tr.mapping.maps.at(-1), { words: [], settings: [], forms, real: true });
  }
  return tr;
}
