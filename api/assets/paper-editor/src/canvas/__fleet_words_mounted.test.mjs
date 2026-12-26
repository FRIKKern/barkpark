// The words of the blocks the server paints (Cards, Notes, Duel, the task blocks …) and of a Section's columns are in
// the page's language: chips, buttons, hints, labels and spoken names. They are read off what is drawn, never from a
// list: a word the server's map lacks fails here.
// Run: node src/canvas/__fleet_words_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, run, tick, window } from "./__mounted_canvas.mjs";
import { FLEET_KIND_LABELS } from "./fleet-model.js";
import { FLEET_ENGLISH, fleetBlock, fleetEnglish } from "./__fleet_words.mjs";
import { EN, MARKED, NB, inLanguage, keysIn, pastTheMap, wordsIn } from "./__words_drawn.mjs";
import { loadStringsFrom } from "../i18n.js";

const { document } = window;
const TYPES = Object.keys(FLEET_ENGLISH);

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
const atom = (canvas, id) => canvas.querySelector(`[data-bp-fleet-id="${id}"]`);
const fleet = (strings, locked) => drawn(TYPES.map((type) => fleetBlock(type, locked)), strings, (canvas) =>
  Object.fromEntries(TYPES.map((type) => [type, wordsIn(atom(canvas, `f-${type}`))])));
const section = (id, tracks) => ({ id, type: "section", layout: { mode: "grid", tracks }, blocks: [paragraph(`${id}-p`, "1")] });
const columns = (canvas) => [...canvas.querySelectorAll(".bp-canvas-section__tracks")].map((el) => el.textContent);

// "Kilde" is Norwegian in the English too.
const SAME = ["Kilde"];
function speaksNorwegian(marked, norwegian) {
  assert.deepEqual(marked.filter(pastTheMap), [], "these never went through the server's map");
  for (const key of marked.flatMap(keysIn)) assert.ok(NB[key] && (NB[key] !== key || SAME.includes(key)), `in English: ${key}`);
  assert.deepEqual(norwegian, marked.map((text) => inLanguage(text, NB)));
}

const cases = [];
const test = (name, check) => cases.push([name, check]);

test("every block that has a name is read here", () => {
  assert.deepEqual(Object.keys(FLEET_KIND_LABELS).filter((type) => !TYPES.includes(type)), []);
});

for (const locked of [false, true]) {
  const which = locked ? "a locked block" : "a block";
  test(`${which}: the English is as it was, with the English map and with none`, async () => {
    const english = Object.fromEntries(TYPES.map((type) => [type, fleetEnglish(type, locked)]));
    assert.deepEqual(await fleet(null, locked), english);
    assert.deepEqual(await fleet(EN, locked), english);
  });
  test(`${which}: every word is in the server's map, and Norwegian`, async () => {
    const marked = await fleet(MARKED, locked);
    const norwegian = await fleet(NB, locked);
    for (const type of TYPES) speaksNorwegian(marked[type], norwegian[type]);
  });
  test(`${which}: no stored type name is said in Norwegian`, async () => {
    for (const [type, said] of Object.entries(await fleet(NB, locked))) {
      assert.deepEqual(said.filter((text) => new RegExp(`(^|[^\\p{L}-])${type}($|[^\\p{L}-])`, "u").test(text)), [], type);
    }
  });
}

test("a block that locks says so in Norwegian", () => drawn([fleetBlock("task-board")], NB, async (canvas) => {
  const { state, view } = canvas._editor;
  const pos = canvas._topLevelPos("f-task-board");
  const node = state.doc.nodeAt(pos);
  view.dispatch(state.tr.setNodeMarkup(pos, undefined, { ...node.attrs, bpBlock: { ...node.attrs.bpBlock, locked: true } }));
  await tick(5);
  assert.equal(atom(canvas, "f-task-board").getAttribute("aria-label"), `${NB["Task board"]} — låst, del av dokumentmalen`);
}));

test("a row added to a Duel speaks Norwegian too", () => drawn([fleetBlock("duel")], NB, async (canvas) => {
  const field = (index) => canvas.querySelector(`input[data-bp-datum-index="${index}"][data-bp-datum-field="label"]`);
  const input = field(2);
  assert.equal(input.getAttribute("aria-label"), "Etikett i en ny rad");
  input.value = "3";
  input.dispatchEvent(new window.Event("input", { bubbles: true }));
  await tick(5);
  assert.equal(field(2).getAttribute("aria-label"), "Etikett i rad 3");
  assert.equal(field(3).getAttribute("aria-label"), "Etikett i en ny rad");
}));

test("a Section's columns: one and several, in English and in Norwegian", async () => {
  const blocks = [section("s-1", 1), section("s-2", 3)];
  assert.deepEqual(await drawn(blocks, null, columns), ["1 col", "3 col"]);
  assert.deepEqual(await drawn(blocks, EN, columns), ["1 col", "3 col"]);
  speaksNorwegian(await drawn(blocks, MARKED, columns), await drawn(blocks, NB, columns));
  assert.deepEqual(await drawn(blocks, NB, columns), ["1 kolonne", "3 kolonner"]);
  await drawn([section("s-3", 1)], NB, async (canvas) => {
    canvas.querySelector('[data-test-id="paper-section-tracks-inc"]').click();
    await tick(5);
    assert.deepEqual(columns(canvas), ["2 kolonner"]);
  });
});

await run(cases);
