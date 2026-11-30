// desk-flicker-probe.test.mjs — run with:  node --test scripts/measurements/*.test.mjs
//
// The probe's `frame` check (task-5497f61fc1524407): a document pane that is
// still sliding open draws its frame wider each animation frame, so the
// header's buttons, the labels' x and, past a container-query step, the
// labels' y move with it. That is the slide, not the frame changing. The
// frames below are hand-written, not a measurement.
import { test } from "node:test";
import assert from "node:assert/strict";
import { judge } from "./desk-flicker-probe.mjs";

const pane = (w, extra = {}) => ({
  index: 3,
  kind: "doc",
  id: "(skeleton)",
  leaving: false,
  x: 1400 - w,
  w,
  title: "frame_comp doc 1",
  head: `div.pane-header-title@12:1x1:56,61,81/0,0,0,0/1 a.dk-close.icon-btn@${w - 37}:25x25:106,110,125/0,0,0,0/1`,
  bones: true,
  ro: false,
  editor: false,
  form: [
    { text: "Title", x: 20, y: w < 464 ? 272 : 278 },
    { text: "Contact", x: 35, y: w < 464 ? 400 : 406 }
  ],
  rows: [],
  ...extra
});

const before = { t: 0, panes: [] };
const editor = (w) => pane(w, { id: "desk-pane-3-doc:x-editor", editor: true, bones: false });
const frameFindings = (frames) => judge("click", frames, ["frame"]);

test("a frame that only slides open (width, x, a container-query step) is one look", () => {
  const frames = [before, { t: 1, panes: [pane(437)] }, { t: 2, panes: [pane(467)] }, { t: 3, panes: [editor(530)] }];
  assert.deepEqual(frameFindings(frames), []);
});

test("a frame whose labels change while it slides still fails", () => {
  const other = pane(467);
  other.form = [{ text: "Title", x: 20, y: 278 }];
  const frames = [before, { t: 1, panes: [pane(437)] }, { t: 2, panes: [other] }, { t: 3, panes: [editor(530)] }];
  assert.equal(frameFindings(frames).length, 1);
});

test("a frame whose header changes while it slides still fails", () => {
  const frames = [before, { t: 1, panes: [pane(437)] }, { t: 2, panes: [pane(467, { title: "Untitled" })] }, { t: 3, panes: [editor(530)] }];
  assert.equal(frameFindings(frames).length, 1);
});

test("a header button that changes class or colour while the pane slides still fails", () => {
  const head = (w, cls, ink) =>
    `div.pane-header-title@12:1x1:56,61,81/0,0,0,0/1 a.${cls}@${w - 37}:25x25:${ink}/0,0,0,0/1`;

  for (const [cls, ink] of [["dk-close.icon-btn.is-busy", "106,110,125"], ["dk-close.icon-btn", "220,38,38"]]) {
    const changed = pane(467, { head: head(467, cls, ink) });
    const frames = [before, { t: 1, panes: [pane(437)] }, { t: 2, panes: [changed] }, { t: 3, panes: [editor(530)] }];
    assert.equal(frameFindings(frames).length, 1, `${cls} ${ink}`);
  }
});

test("at one width, a label that moves still fails", () => {
  const moved = pane(706);
  moved.form = [{ text: "Title", x: 53, y: 284 }, { text: "Contact", x: 68, y: 420 }];
  const still = pane(706);
  still.form = [{ text: "Title", x: 53, y: 284 }, { text: "Contact", x: 68, y: 412 }];
  const frames = [before, { t: 1, panes: [still] }, { t: 2, panes: [moved] }, { t: 3, panes: [editor(706)] }];
  assert.equal(frameFindings(frames).length, 1);
});
