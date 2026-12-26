// The words on sheets and embeds, the names of the other blocks read as one, the words on a block that is shown by its kind only, on a Section's − and +, and the names of
// the fields edited where the server painted them, are in the page's language. They are read off what is drawn, never
// from a list: a word the server's map lacks fails here.
// Run: node src/canvas/__chip_words_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, run, tick, window } from "./__mounted_canvas.mjs";
import { EN, MARKED, NB, inLanguage, keysIn, pastTheMap, wordsIn } from "./__words_drawn.mjs";
import { PAINTED, testIds } from "./__painted_fields.mjs";
import { SHOWN } from "./paste-shown.js";
import { carriedChipLabel } from "./fleet-model.js";
import { loadStringsFrom } from "../i18n.js";

const { document } = window;

// `look` at the blocks drawn on a page that sends `strings`.
async function drawn(blocks, strings, look) {
  if (strings) document.body.setAttribute("data-strings", JSON.stringify(strings));
  loadStringsFrom(document.body);
  let canvas;
  try {
    canvas = await mount({}, blocks);
    return await look(canvas);
  } finally {
    canvas?.remove();
    document.body.removeAttribute("data-strings");
    loadStringsFrom(null);
  }
}

function speaksNorwegian(marked, norwegian) {
  assert.ok(marked.length > 0, "something is read");
  assert.deepEqual(marked.filter(pastTheMap), [], "these never went through the server's map");
  for (const key of marked.flatMap(keysIn)) assert.ok(NB[key] && NB[key] !== key, `in English: ${key}`);
  assert.deepEqual(norwegian, marked.map((text) => inLanguage(text, NB)));
}
// The English is as it was, with the English map and with none; the Norwegian is all in the map.
async function inBoth(blocks, read, english) {
  assert.deepEqual(await drawn(blocks, null, read), english);
  assert.deepEqual(await drawn(blocks, EN, read), english);
  speaksNorwegian(await drawn(blocks, MARKED, read), await drawn(blocks, NB, read));
}

const cases = [];
const test = (name, check) => cases.push([name, check]);

// The author's own words are numbers, so whatever has a letter is the editor's.
const sheet = { id: "sheet", type: "sheet", ref: "77", snapshot: { rows: [["1", "2"]] } };
const embed = { id: "embed", type: "embed" };
const atom = (id) => (canvas) => canvas.querySelector(`[data-bp-fleet-id="${id}"]`);
const chip = (id) => (canvas) => wordsIn(atom(id)(canvas).querySelector(".bp-canvas-readonly-chip"));
const name = (id) => (canvas) => [atom(id)(canvas).getAttribute("aria-label")];
const LOCKED = " — locked, part of the document template";

test("a sheet: its chip and its name", async () => {
  await inBoth([sheet], chip("sheet"), ["Sheet · 77 · 1×2"]);
  await inBoth([sheet], name("sheet"), ["Sheet · 77 · 1×2"]);
  await inBoth([{ ...sheet, locked: true }], name("sheet"), [`Sheet · 77 · 1×2${LOCKED}`]);
});

test("an embed: its chip and its name", async () => {
  await inBoth([embed], chip("embed"), ["↪ (untitled)"]);
  await inBoth([embed], name("embed"), ["↪ (untitled)"]);
  await inBoth([{ ...embed, target: "7", locked: true }], name("embed"), [`↪ 7${LOCKED}`]);
});

test("the other blocks that are read as one: their names", async () => {
  const blocks = [
    { id: "image", type: "image", src: "/1.png", alt: "" }, { id: "list", type: "task-list", query: { label: "1" } },
    { id: "figure", type: "figure", child: { id: "f-p", type: "paragraph", content: [{ type: "text", value: "1" }] } },
    { id: "diff", type: "diff", diff: "+1" }, { id: "tree", type: "filetree", text: "1" }, { id: "math", type: "equation", tex: "1" },
    { id: "notes", type: "footnote", notes: ["1"] }, { id: "toc", type: "toc", items: [{ text: "1", level: 1 }] },
  ];
  const nameOf = (canvas, { id }) => canvas._editor.view.nodeDOM(canvas._topLevelPos(id)).getAttribute("aria-label");
  await inBoth(blocks, (canvas) => blocks.map((block) => nameOf(canvas, block)), ["Image", "Task list", "Figure", "Diff", "File tree", "Equation", "Footnotes", "Contents"]);
  const locked = { ...blocks[0], locked: true };
  await inBoth([locked], (canvas) => [nameOf(canvas, locked)], [`Image${LOCKED}`]);
});

test("a sheet that locks says so in Norwegian", () => drawn([sheet], NB, async (canvas) => {
  const { state, view } = canvas._editor;
  const pos = canvas._topLevelPos("sheet");
  const node = state.doc.nodeAt(pos);
  view.dispatch(state.tr.setNodeMarkup(pos, undefined, { ...node.attrs, bpBlock: { ...node.attrs.bpBlock, locked: true } }));
  await tick(5);
  assert.deepEqual(name("sheet")(canvas), ["Regneark · 77 · 1×2 — låst, del av dokumentmalen"]);
}));

test("a block the editor carries is named by its kind", async () => {
  const read = (type) => (canvas) => [canvas.querySelector(`[data-test-id="paper-opaque-${type}"] .bp-canvas-readonly-chip`).textContent];
  const blocks = [{ id: "r", type: "recipe" }, { id: "m", type: "master-ref" }];
  await inBoth(blocks, read("recipe"), ["↪ recipe"]);
  await inBoth(blocks, read("master-ref"), ["↪ master-ref"]);
});

test("so is a block in a callout that is only read", async () => {
  const body = ["table", "section", "diff"].map((type) => ({ id: `b-${type}`, type }));
  await inBoth([{ id: "c", type: "callout", slots: { body } }], (canvas) =>
    [...canvas.querySelectorAll("[data-bp-callout-body-block]")].map((el) => el.textContent), ["↪ table", "↪ section", "↪ diff"]);
});

test("every kind of block has its name in the server's map", () => {
  const say = (strings, type) => {
    loadStringsFrom({ closest: () => ({ getAttribute: () => JSON.stringify(strings) }) });
    try { return carriedChipLabel(type); } finally { loadStringsFrom(null); }
  };
  for (const type of Object.keys(SHOWN)) {
    assert.equal(say(EN, type), `↪ ${type}`);
    const marked = say(MARKED, type);
    assert.equal(pastTheMap(marked), false, `${type} never went through the server's map`);
    assert.equal(say(NB, type), inLanguage(marked, NB));
  }
});

test("a Section's − and + have a name", async () => {
  const blocks = [{ id: "s", type: "section", layout: { mode: "grid", tracks: 2 }, blocks: [paragraph("p", "1")] }];
  const read = (canvas) => ["dec", "inc"].map((way) => canvas.querySelector(`[data-test-id="paper-section-tracks-${way}"]`).getAttribute("aria-label"));
  await inBoth(blocks, read, ["Fewer columns", "More columns"]);
});

// The painted fields of a block, once the server's HTML stands in it.
function fieldsIn(canvas, { block, html }) {
  const hole = canvas.querySelector("[data-bp-fleet-body]");
  hole.dispatchEvent(new window.CustomEvent("bp-fleet-paint", { detail: { html, sourceBlock: canvas.blocks[0] }, cancelable: true }));
  return [...hole.querySelectorAll("[data-test-id^='paper-inline-']")];
}
// A field has a name only while it has the focus.
const namesIn = (one) => (canvas) => fieldsIn(canvas, one).map((el) => {
  el.focus();
  const said = el.getAttribute("aria-label");
  el.blur();
  assert.equal(el.hasAttribute("aria-label"), false);
  return said;
});

for (const one of PAINTED) {
  test(`the fields painted in ${one.block.type}`, async () => {
    await inBoth([one.block], namesIn(one), one.names);
    const ids = (canvas) => fieldsIn(canvas, one).map((el) => el.getAttribute("data-test-id"));
    assert.deepEqual(await drawn([one.block], NB, ids), testIds(one.names), "the test ids are the same in Norwegian");
  });
}

test("a painted block with nothing in it", () => {
  const [cards] = PAINTED;
  return inBoth([cards.block], (canvas) => {
    fieldsIn(canvas, { ...cards, html: " " });
    return wordsIn(canvas.querySelector("[data-bp-fleet-body]"));
  }, ["Nothing to show yet."]);
});

test("a field with a Norwegian name saves what is typed, and undo takes it back", () => {
  const [cards] = PAINTED;
  return drawn([cards.block], NB, async (canvas) => {
    const [title] = fieldsIn(canvas, cards);
    title.focus();
    assert.equal(title.getAttribute("aria-label"), "Korttittel");
    title.textContent = "12";
    title.dispatchEvent(new window.Event("input", { bubbles: true }));
    const stored = () => canvas._editor.state.doc.nodeAt(canvas._topLevelPos(cards.block.id)).attrs.bpBlock.items[0].title;
    assert.equal(stored(), "12");
    title.blur();
    canvas._editor.commands.undo();
    await tick(5);
    assert.equal(stored(), "1");
  });
});

await run(cases);
