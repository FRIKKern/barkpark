// __turned_block_words_mounted.test.mjs — an ingress, pullquote or blockquote that stores an older `text` nobody sees
// (unseen-text.js) is turned into another kind. The older words go with the old kind; what the page then shows, and
// what is written or cleared after it, is what the reader shows, now and when the page is opened again.
import assert from "node:assert/strict";
import { turnTopLevelInto } from "./block-handle.js";
import { mount, paragraph, run, select, tick } from "./__mounted_canvas.mjs";
import { applyOps } from "./patch-fold.js";

const PLACES = {
  "on the page": (list) => list,
  "in tabs": (list) => [{ id: "s", type: "tabs", tabs: [{ id: "t", label: "S", blocks: list }] }],
  "in steps": (list) => [{ id: "s", type: "steps", steps: [{ id: "t", title: "S", blocks: list }] }],
};
// The block is swapped in place with its id, as the menu's own swap does; a list is the editor's own command.
const swap = (type, attrs = {}) => (canvas) => {
  const { state, view, schema } = canvas._editor;
  const { pos } = turned(canvas);
  view.dispatch(state.tr.setNodeMarkup(pos, schema.nodes[type], { bpId: "one", bpType: type, ...attrs }));
};
const command = (name) => (canvas) => canvas._editor.commands[name]();
const menu = (kind) => (canvas) => turnTopLevelInto(canvas._editor, 0, kind);
const TURNS = {
  "a heading": swap("heading", { level: 2 }),
  "text": swap("paragraph"),
  "a blockquote": swap("blockquote"),
  "a pullquote": swap("pullquote"),
  "a bulleted list": command("toggleBulletList"),
  "a numbered list": command("toggleOrderedList"),
  "a heading, from the menu": menu("h2"),
  "text, from the menu": menu("paragraph"),
  "a quote, from the menu": menu("quote"),
  "a bulleted list, from the menu": menu("bullet"),
  "a numbered list, from the menu": menu("ordered"),
};

const flat = (list) => list.map((n) => (typeof n === "string" ? n : Array.isArray(n.children) ? flat(n.children) : n.value ?? "")).join("");
const readerShows = (block) => {
  if (typeof block === "string") return block;
  if (Array.isArray(block)) return flat(block);
  if (block.type === "list") return block.items.map(readerShows).join("\n");
  if (Array.isArray(block.content) && block.content.length) return flat(block.content);
  return typeof block.text === "string" ? block.text : "";
};
// Every line but the one beside, in the order it is stored.
const lines = (blocks) => (blocks[0].tabs || blocks[0].steps || [{ blocks }])[0].blocks.map(readerShows).filter((line) => line !== "Beside").join("|");
function turned(canvas) {
  let found = null;
  canvas._editor.state.doc.descendants((node, pos) => { if (!found && node.isTextblock && node.textContent !== "Beside") found = { node, pos }; });
  return found;
}
const studio = (canvas) => {
  const out = [];
  canvas._editor.state.doc.descendants((node) => { if (node.isTextblock && node.textContent !== "Beside") out.push(node.textContent); });
  return out.join("|");
};

async function use(type, where, turn, then) {
  let stored = PLACES[where]([{ id: "one", type, content: [{ type: "text", value: "Shown" }], text: "Hidden" }, paragraph("beside", "Beside")]);
  const canvas = await mount({}, stored);
  canvas.addEventListener("bp-canvas-ops", (event) => { stored = applyOps(stored, structuredClone(event.detail.ops)); });
  const save = async () => { canvas.flushPendingChanges(); await tick(5); };
  const agree = async (want, when) => {
    assert.equal(studio(canvas), want, `Studio ${when}`);
    assert.equal(lines(stored), want, `the reader ${when}`);
    const again = await mount({}, stored);
    assert.equal(studio(again), want, `Studio, opened again ${when}`);
    again.remove();
  };
  select(canvas, turned(canvas).pos + 1);
  turn(canvas);
  await save();
  await agree("Shown", "after the turn");
  const { node, pos } = turned(canvas);
  if (then === "one word more") {
    select(canvas, pos + 1 + node.content.size);
    canvas._editor.commands.insertContent("X");
  } else {
    select(canvas, pos + 1, pos + 1 + node.content.size);
    canvas._editor.commands.deleteSelection();
    let beside = null;
    canvas._editor.state.doc.descendants((each, at) => { if (each.isTextblock && each.textContent === "Beside") beside = at + 1; });
    select(canvas, beside);
  }
  await save();
  await agree(then === "one word more" ? "ShownX" : "", `after ${then}`);
}

const cases = [];
for (const type of ["ingress", "pullquote", "blockquote"]) for (const where of Object.keys(PLACES)) for (const [into, turn] of Object.entries(TURNS)) {
  if (into === `a ${type}` || (into === "a quote, from the menu" && type === "blockquote")) continue;
  if (into.includes("menu") && where !== "on the page") continue;
  // The menu turns the lines of the page itself; the schema of a tab and a step refuses a turn into a blockquote.
  if (into === "a blockquote" && where !== "on the page") continue;
  for (const then of ["one word more", "all cleared"]) cases.push([`${type}, ${where}, turned into ${into}, saved, ${then}`, () => use(type, where, turn, then)]);
}
await run(cases);
