// __turned_and_written_mounted.test.mjs — a block turned into a heading or plain text with the keys, saved, and then written
// on or cleared: the words are the same on the page, for a reader, after the page is left, and when it is opened again.
//
// In a section and a fold-out the turn once went out as a patch, which never changes the kind of the stored block. What was
// written afterwards went into a field nobody reads there, and disappeared for the author too when the page was left.
import assert from "node:assert/strict";
import { mount, paragraph, press, run, select, tick, window } from "./__mounted_canvas.mjs";
import { applyOps } from "./patch-fold.js";

const PLACES = {
  "the page": (blocks) => blocks,
  section: (blocks) => [{ id: "s", type: "section", title: "S", blocks }],
  "fold-out": (blocks) => [{ id: "s", type: "expandable", summary: "S", blocks }],
  tabs: (blocks) => [{ id: "s", type: "tabs", tabs: [{ id: "t", label: "S", blocks }] }],
  steps: (blocks) => [{ id: "s", type: "steps", steps: [{ id: "t", title: "S", blocks }] }],
};
const FORMS = { content: { content: [{ type: "text", value: "Words" }] }, "text only": { text: "Words" } };
const KEYS = { heading: ["2", "Digit2", 50], paragraph: ["0", "Digit0", 48] };

const words = (list) => list.map((each) => (typeof each === "string" ? each : Array.isArray(each.children) ? words(each.children) : each.value ?? "")).join("");
const shows = (block) => (block.content?.length ? words(block.content) : block.text ?? "");
const inside = ([first, ...rest]) => first.blocks ?? first.tabs?.[0].blocks ?? first.steps?.[0].blocks ?? [first, ...rest];
/** The block the author works in: the one beside it says so. */
const mine = (canvas) => {
  const found = [];
  canvas._editor.state.doc.descendants((node, pos) => {
    if (node.isTextblock && node.textContent !== "Beside") found.push({ text: node.textContent, from: pos + 1, to: pos + 1 + node.content.size });
  });
  assert.equal(found.length, 1, "there is one block to write in");
  return found[0];
};

const cases = [];
for (const [place, hold] of Object.entries(PLACES)) for (const [form, stands] of Object.entries(FORMS)) for (const type of ["ingress", "pullquote", "blockquote", "paragraph"]) {
  for (const [into, [key, code, keyCode]] of Object.entries(KEYS)) for (const then of ["written on", "cleared"]) {
    if (type === "paragraph" && (into === "paragraph" || form === "text only")) continue;
    cases.push([`${type} (${form}) turned into a ${into}, ${then} / ${place}`, async () => {
      let stored = hold([{ id: "b", type, ...structuredClone(stands) }, paragraph("p", "Beside")]);
      const canvas = await mount({}, stored);
      canvas.addEventListener("bp-canvas-ops", (event) => { stored = applyOps(stored, structuredClone(event.detail.ops)); });
      const save = async () => { canvas.flushPendingChanges(); await tick(5); canvas.applyServerBlocks(structuredClone(stored)); await tick(5); };
      assert.equal(mine(canvas).text, "Words");
      select(canvas, mine(canvas).to);
      press(canvas, key, { code, keyCode, ctrlKey: true, altKey: true });
      await save();
      const { from, to } = mine(canvas);
      if (then === "written on") { select(canvas, to); canvas._editor.commands.insertContent("NEW"); }
      else { select(canvas, from, to); canvas._editor.commands.deleteSelection(); }
      await save();
      const says = then === "written on" ? "WordsNEW" : "";
      const right = (when) => {
        assert.equal(mine(canvas).text, says, `on the page ${when}`);
        const [block] = inside(stored);
        assert.deepEqual([block.type, shows(block)], [into, says], `for a reader ${when}`);
      };
      right("after the save");
      canvas._editor.view.dom.dispatchEvent(new window.Event("blur"));
      await tick(5);
      await save();
      right("after the page is left");
      assert.equal(mine(await mount({}, stored)).text, says, "when it is opened again");
    }]);
  }
}
assert.equal(cases.length, 130);
await run(cases);
