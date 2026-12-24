// __stored_text_words_mounted.test.mjs — an ingress, pullquote, blockquote or callout may hold its words under
// `text`. A reader sees them there, so the editor shows them too, and no save loses or hides them.
//
// Each type x each stored form x each place it can stand x each way to use the page. The words are read out of the
// folded save by the reader's rule (compose.ex paragraph_inline/1, slots.ex callout_head_inline/1), written here by itself.
import assert from "node:assert/strict";
import { mount, paragraph, press, run, select, tick, window } from "./__mounted_canvas.mjs";
import { applyOps } from "./patch-fold.js";

const TYPES = ["ingress", "pullquote", "blockquote", "callout"];
const runs = (value) => [{ type: "text", value }];
const SIGNS = "First line\nsecond *line* [x] <b> \"q\"";
const FORMS = {
  "text, no content": (w) => ({ text: w }),
  "text, content []": (w) => ({ content: [], text: w }),
  "text, content null": (w) => ({ content: null, text: w }),
  "text, content plain text": (w) => ({ content: "Unread", text: w }),
  "text with signs and a line break": (w) => ({ text: `${w} ${SIGNS}` }),
  "content, and another text": (w) => ({ content: runs(w), text: "Unread" }),
  "content alone": (w) => ({ content: runs(w) }),
};
const words = (type) => `The ${type} words`;
const beside = () => paragraph("beside", "Beside");
const PLACES = {
  "on the page": (list) => [...list, beside()],
  "in a section": (list) => [{ id: "s", type: "section", title: "S", blocks: [...list, beside()] }],
  "in a fold-out": (list) => [{ id: "s", type: "expandable", summary: "S", blocks: [...list, beside()] }],
  "in tabs": (list) => [{ id: "s", type: "tabs", tabs: [{ id: "t", label: "S", blocks: [...list, beside()] }] }],
  "in steps": (list) => [{ id: "s", type: "steps", steps: [{ id: "t", title: "S", blocks: [...list, beside()] }] }],
  "in columns": (list) => [{ id: "s", type: "columns", columns: [[...list, beside()], [paragraph("right", "Right")]] }],
};
// Columns carry these blocks whole behind a label: there is nowhere to write in them, and no words are shown.
const CARRIED = "in columns";
const WAYS = {
  "only opened": {},
  "a word beside": { beside: "X" },
  "a new line beside": { beside: "enter" },
  "a word in it": { own: "X" },
  "a word in it, saved, then all cleared": { own: "clear" },
  // Source mode shows an ingress and a pullquote as they are and does not edit them. A page with a quote or callout
  // whose words are under `text` opens there to read only (__source_wall_carriers_mounted.test.mjs).
  "a word beside, as source": { source: true, types: ["ingress", "pullquote"] },
};
const tried = (where, way) => (way.source ? where === "on the page" : !(where === CARRIED && way.own));

const flat = (list) => list.map((n) => (typeof n === "string" ? n : Array.isArray(n.children) ? flat(n.children) : n.value ?? "")).join("");
const readerShows = (block) => {
  if (Array.isArray(block.content) && block.content.length) return flat(block.content);
  return typeof block.text === "string" ? block.text : "";
};
const collect = (value, into = []) => {
  if (value && typeof value === "object") {
    if (typeof value.type === "string") into.push(value);
    for (const each of Object.values(value)) collect(each, into);
  }
  return into;
};
const only = (blocks, type) => {
  const found = collect(blocks).filter((block) => block.type === type);
  assert.equal(found.length, 1, `one ${type} is stored`);
  return found[0];
};

function place(canvas, match) {
  let at = null;
  canvas._editor.state.doc.descendants((node, pos) => {
    if (at === null && node.isTextblock && match(node)) at = { from: pos + 1, to: pos + 1 + node.content.size };
  });
  assert.ok(at, "there is a place to write");
  return at;
}

async function use(form, where, way) {
  const { own, beside: next, source, types = TYPES } = WAYS[way];
  let stored = PLACES[where](types.map((type) => ({ id: type, type, ...FORMS[form](words(type)) })));
  const canvas = await mount({}, stored);
  const saves = [];
  canvas.addEventListener("bp-canvas-ops", (event) => {
    saves.push(structuredClone(event.detail.ops));
    stored = applyOps(stored, structuredClone(event.detail.ops));
  });
  const save = async () => { canvas.flushPendingChanges(); await tick(5); };
  const nodes = Object.fromEntries(TYPES.map((type) => [type, []]));
  canvas._editor.state.doc.descendants((node) => { nodes[node.type.name]?.push(node.textBetween(0, node.content.size, "\n", "\n")); });
  if (source) {
    canvas.toggleSourceMode();
    await tick(5);
    const field = canvas._sourceEl;
    assert.ok(field && !field.readOnly, "the page opens as source and can be written in");
    field.value = field.value.replace("Beside", "BesideX");
    field.dispatchEvent(new window.Event("input", { bubbles: true }));
    canvas.toggleSourceMode();
    await tick(5);
    await save();
    canvas.remove();
    return { stored, saves, nodes };
  }
  if (next) {
    select(canvas, place(canvas, (node) => node.textContent === "Beside").to);
    if (next === "enter") press(canvas, "Enter", { code: "Enter", keyCode: 13 });
    canvas._editor.commands.insertContent("X");
  }
  if (own) for (const type of TYPES) {
    select(canvas, place(canvas, (node) => node.type.name === type).to);
    canvas._editor.commands.insertContent("X");
  }
  await save();
  if (own === "clear") {
    for (const type of TYPES) {
      const { from, to } = place(canvas, (node) => node.type.name === type);
      select(canvas, from, to);
      canvas._editor.commands.deleteSelection();
    }
    await save();
  }
  canvas.remove();
  return { stored, saves, nodes };
}

const cases = [];
for (const form of Object.keys(FORMS)) for (const where of Object.keys(PLACES)) for (const way of Object.keys(WAYS)) {
  if (!tried(where, WAYS[way])) continue;
  let used;
  for (const type of WAYS[way].types || TYPES) cases.push([`${type}, ${form}, ${where}: ${way}`, async () => {
    const { stored, saves, nodes } = await (used ||= use(form, where, way));
    const before = readerShows({ type, ...FORMS[form](words(type)) });
    if (where !== CARRIED) assert.deepEqual(nodes[type], [before], "Studio shows the words the reader shows");
    if (way === "only opened") assert.deepEqual(saves, [], "a page only opened is not written");
    else assert.ok(saves.length, "the edit was sent");
    const own = WAYS[way].own;
    assert.equal(readerShows(only(stored, type)), own === "clear" ? "" : own ? `${before}X` : before, "the reader shows all the words");
  }]);
}
await run(cases);
