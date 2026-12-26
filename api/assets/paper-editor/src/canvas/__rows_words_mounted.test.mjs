// The words in Steps, Tabs and the fleet text field are in the page's language: labels, placeholders and names. They
// are read off what is drawn, never from a list: a word the server's map lacks fails here.
// Run: node src/canvas/__rows_words_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, run, tick, window } from "./__mounted_canvas.mjs";
import { FLEET_CONFIG_EDITORS, FLEET_ITEM_EDITORS } from "./fleet-model.js";
import { EN, MARKED, NB, hasWords, inLanguage, keysIn, pastTheMap } from "./__words_drawn.mjs";
import { loadStringsFrom } from "../i18n.js";

const { document } = window;

// The author's own words are numbers, so whatever has a letter is the editor's.
const BLOCKS = {
  steps: { id: "s-1", type: "steps", steps: [{ id: "r-1", title: "1", blocks: [paragraph("p-1", "2")] }, { id: "r-2", title: "3", blocks: [paragraph("p-2", "4")] }] },
  tabs: { id: "t-1", type: "tabs", tabs: [{ id: "u-1", label: "1", blocks: [paragraph("p-3", "2")] }, { id: "u-2", label: "3", blocks: [paragraph("p-4", "4")] }] },
};
const STEP = (title) => [`Edit step title: ${title}`, "Step title", "step title", "Remove this step", "Remove this step"];
const TAB = ["Tab label", "tab title", "Remove this tab", "Remove this tab"];
const ENGLISH = { steps: [...STEP(1), ...STEP(3), "+ step"], tabs: [...TAB, ...TAB, "+ tab"] };
const FLEET = [...Object.keys(FLEET_ITEM_EDITORS), ...Object.keys(FLEET_CONFIG_EDITORS), "tasks", "task-list", "task-detail", "task-board", "roadmap"];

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
// Every word in the block that is not the author's, in the order it is drawn.
const wordsIn = (kind) => (canvas) => {
  const block = canvas.querySelector(`.bp-canvas-${kind}`);
  const root = block.closest(".bp-canvas-rows__wrap") ?? block;
  return [root, ...root.querySelectorAll("*")].flatMap((el) => [
    ...[...el.childNodes].filter((node) => node.nodeType === 3).map((node) => node.data),
    ...["placeholder", "title", "aria-label", "data-placeholder"].map((name) => el.getAttribute(name)),
  ]).filter(hasWords);
};
const read = (kind, strings) => drawn([BLOCKS[kind]], strings, wordsIn(kind));
const fields = (strings) => drawn(FLEET.map((type) => ({ id: `f-${type}`, type })), strings, (canvas) => FLEET.map((type) =>
  canvas.querySelector(`[data-test-id="paper-fleet-editor-${type}"] .bp-fleet-edit-area`).getAttribute("aria-label")));

const cases = [];
const test = (name, check) => cases.push([name, check]);

for (const kind of ["steps", "tabs"]) {
  test(`${kind}: every word is in the server's map`, async () => {
    const all = await read(kind, MARKED);
    assert.equal(all.length, ENGLISH[kind].length, `the reading is broken, or a word came or went: ${all.join(" | ")}`);
    assert.deepEqual(all.filter(pastTheMap), []);
  });
  test(`${kind}: in Norwegian every one of them is Norwegian`, async () => {
    const marked = await read(kind, MARKED);
    const norwegian = await read(kind, NB);
    assert.equal(norwegian.length, marked.length);
    for (const key of marked.flatMap(keysIn)) assert.ok(NB[key] && NB[key] !== key, `in English: ${key}`);
    assert.deepEqual(norwegian, marked.map((text) => inLanguage(text, NB)));
  });
  test(`${kind}: the English is as it was, with the English map and with none`, async () => {
    assert.deepEqual((await read(kind, null)).sort(), [...ENGLISH[kind]].sort());
    assert.deepEqual((await read(kind, EN)).sort(), [...ENGLISH[kind]].sort());
  });
  test(`${kind} in Norwegian: a new row speaks it too, and × removes a row`, () => drawn([BLOCKS[kind]], NB, async (canvas) => {
    const word = kind === "steps" ? "step" : "tab";
    const rows = () => [...canvas.querySelectorAll(`[data-test-id="paper-${word}-title"]`)];
    const remove = () => [...canvas.querySelectorAll(".bp-canvas-row__remove")];
    assert.equal(rows().length, 2);
    canvas.querySelector(`[data-test-id="paper-${word}-add"]`).click();
    await tick(5);
    assert.equal(rows().length, 3);
    assert.equal(rows()[2].placeholder, NB[kind === "steps" ? "Step title" : "Tab label"]);
    assert.equal(remove()[2].title, NB[`Remove this ${word}`]);
    remove()[0].click();
    await tick(5);
    assert.deepEqual(rows().map((input) => input.value), ["3", ""]);
  }));
}

test("a tab without a label has a name, and a labelled one keeps its label", async () => {
  const names = (canvas) => [...canvas.querySelectorAll(".bp-tabs__strip [role=tab]")].map((tab) => [tab.textContent, tab.getAttribute("aria-label")]);
  const tabs = { ...BLOCKS.tabs, tabs: BLOCKS.tabs.tabs.map((tab, at) => (at ? tab : { ...tab, label: "" })) };
  assert.deepEqual(await drawn([tabs], null, names), [["", "Tab 1"], ["3", null]]);
  assert.deepEqual(await drawn([tabs], NB, names), [["", "Fane 1"], ["3", null]]);
});

test("a step's name says its title, follows it, and does without", () => drawn([BLOCKS.steps], NB, async (canvas) => {
  const name = () => canvas.querySelector('.bp-steps__title[role="button"]').getAttribute("aria-label");
  const retitle = async (title) => {
    const input = canvas.querySelector('[data-test-id="paper-step-title"]');
    input.value = title;
    input.dispatchEvent(new window.Event("input", { bubbles: true }));
    input.dispatchEvent(new window.Event("blur"));
    await tick(5);
  };
  assert.equal(name(), "Rediger trinntittelen: 1");
  await retitle("9");
  assert.equal(name(), "Rediger trinntittelen: 9");
  await retitle("");
  assert.equal(name(), "Rediger trinntittelen");
}));

test("the fleet text field: the English is as it was, for every type", async () => {
  const english = FLEET.map((type) => `edit ${type} content`);
  assert.deepEqual(await fields(null), english);
  assert.deepEqual(await fields(EN), english);
});

test("the fleet text field: in Norwegian it is Norwegian, and names no stored type", async () => {
  const sentence = NB["edit %{type} content"];
  assert.ok(sentence && !sentence.includes("%{"), String(sentence));
  assert.deepEqual(await fields(NB), FLEET.map(() => sentence));
  assert.deepEqual(await fields({ "edit %{type} content": "‹%{type}›" }), FLEET.map((type) => `‹${type}›`), "every one of them goes through the map");
});

await run(cases);
