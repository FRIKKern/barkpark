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
//   a link or bold of theirs ─► stands as it is; my letters stay when it would go with them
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
import {
  HISTORY, historyOf, holds, isSource, linesOf, mirrors, move, moves, read, standThere, theirs, write,
} from "./undo-notes.js";
import { equal, startVersions, versionsOf } from "./undo-versions.js";

export { fromOthers, insideSign } from "./undo-notes.js";
export { isTheirs, keepPlace, sawVersion, showsVersion, startVersions, takesVersion } from "./undo-versions.js";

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
          return maps.flatMap((_, n) => (n > i ? theirsOf(n) : []).map((range) =>
            ({ ...range, from: after(n + 1).map(range.from, 1), to: after(n + 1).map(range.to, -1) })));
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
    const adds = step instanceof AddMarkStep;
    const marks = step.from < step.to ? theirsIn(i, "forms").filter(({ mark }) => mark) : [];
    const kept = adds || step instanceof RemoveMarkStep // code takes every other mark away
      ? marks.filter(({ mark, now }) => mark === step.mark.type || (adds && now.length && step.mark.type.excludes(mark))) : [];
    if (step.from < step.to) for (const range of [...theirsIn(i, "words"), ...kept]) {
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
      // What comes back in the middle of what they marked is marked as they did it.
      if (step instanceof ReplaceStep && step.slice.content.firstChild?.isInline) for (const { from, to, mark, now } of marks) {
        if (from > step.from || to < step.to || to - from === step.to - step.from) continue;
        const [had, end] = [tr.steps.length, step.from + step.slice.size];
        tr.removeMark(step.from, end, mark);
        for (const each of now) tr.addMark(step.from, end, each);
        maps.push(...tr.mapping.maps.slice(had)); // moves nothing
        cut ||= tr.steps.length > had;
      }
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
  // A mark of theirs would be gone from the paper with my letters.
  const has = (doc, from, to, now) => from < to && now.every((mark) => doc.rangeHasMark(from, to, mark));
  if (items.some((item, at) => !item.step && theirs.get(maps[at])?.forms?.some(({ from, to, now }) => {
    const here = new Mapping(maps, mirror, at + 1, items.length);
    const [start, end] = [here.map(from, 1), here.map(to, -1)];
    return now?.length && has(state.doc, start, end, now) && !has(tr.doc, tr.mapping.map(start, 1), tr.mapping.map(end, -1), now);
  }))) return refuse();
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
// menu and gestures all dispatch the history's transaction. `say`: where the page tells why not.
export function undoOwnSteps(host, say = (message) => host._showHTMLPasteNotice(message)) {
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
    if (!own.tr) say(redo
      ? t("Can't redo this: it has been changed elsewhere since.")
      : t("Can't undo this: it has been changed elsewhere since."));
  } });
}
