// The words on the canvas's own controls are in the page's language: the fields on a picture, a diff, a file tree and a
// Stage, a Card's picture and button, a Terminal's "live", the link button over marked text, the chip of a block carried in
// a column or a terminal, and the slash menu's rows for masters and declared blocks. They are read off what is drawn, never
// from a list: a word the server's map lacks fails here.
// Run: node src/canvas/__control_words_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, run, tick, window } from "./__mounted_canvas.mjs";
import { EN, MARKED, NB, inLanguage, keysIn, pastTheMap, wordsIn } from "./__words_drawn.mjs";
import { SHOWN } from "./paste-shown.js";
import { FLEET_KIND_LABELS, heldChipLabel } from "./fleet-model.js";
import { parseVocabulary, slashItemsForVocabulary } from "./vocabulary.js";
import { FormatBubble } from "../format-bubble.js";
import { SlashMenu, readMasterItems } from "../slash-menu.js";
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
// The English is as it was, with the English map and with none; the Norwegian is all in the map; the test ids are the same.
async function inBoth(blocks, read, english) {
  assert.deepEqual(await drawn(blocks, null, read), english);
  assert.deepEqual(await drawn(blocks, EN, read), english);
  speaksNorwegian(await drawn(blocks, MARKED, read), await drawn(blocks, NB, read));
  const ids = (canvas) => [...canvas.querySelectorAll("[data-test-id]")].map((el) => el.getAttribute("data-test-id"));
  assert.deepEqual(await drawn(blocks, NB, ids), await drawn(blocks, EN, ids), "the test ids are the same in Norwegian");
}

const cases = [];
const test = (name, check) => cases.push([name, check]);

// The author's own words are numbers, so whatever has a letter is the editor's.
const inside = (selector) => (canvas) => wordsIn(canvas.querySelector(selector));
const nameOf = (selector) => (canvas) => [canvas.querySelector(selector).getAttribute("aria-label")];

test("the fields on a picture", () => inBoth([{ id: "i", type: "image", src: "/1.png", alt: "" }], inside(".bp-canvas-image-chrome"),
  ["alt text", "image alt text", "image url", "image url", "width px", "image width in pixels", "Select"]));

test("the fields of a diff", () => inBoth([{ id: "d", type: "diff", diff: "+1" }], inside(".bp-canvas-technical-editor"),
  ["Edit diff", "Unified diff", "Unified diff", "File", "path/to/file", "diff File", "Language", "language", "diff Language"]));

test("the fields of a file tree", () => inBoth([{ id: "f", type: "filetree", text: "1" }], inside(".bp-canvas-technical-editor"),
  ["Edit file tree", "File tree", "File tree", "Legend", "legend", "filetree Legend"]));

test("the button over a Card's picture", async () => {
  const card = (alt) => [{ id: "c", type: "card", slots: { media: [{ type: "image", src: "/1.png", alt }] } }];
  const button = nameOf('[data-test-id="paper-card-media-control"]');
  await inBoth(card(""), button, ["Replace Card image"]);
  await inBoth(card("7"), button, ["Replace Card image: 7"]);
});

test("the choice on a Card's button", () => inBoth([{ id: "c", type: "card" }], inside('[data-test-id="paper-card-action-priority"]'), ["Primary", "Secondary"]));

test("the hints on a Stage", () => inBoth([{ id: "s", type: "stage", title: "1" }], inside(".bp-canvas-stage__controls"),
  ["kind", "title", "detail", "files", "source"]));

test("the button that picks an image does not share its word with a field type", () =>
  drawn([{ id: "i", type: "image", src: "/1.png", alt: "" }], NB, (canvas) =>
    assert.equal(canvas.querySelector(".bp-canvas-image-pick").textContent, "Velg")));

test("the link button over marked text", () => inBoth([paragraph("p", "1")], () => {
  const bubble = new FormatBubble({ editor: null });
  bubble._build();
  try { return wordsIn(bubble._el.querySelector(".bp-paper-format__btn--link")); } finally { bubble.destroy(); }
}, ["Link", "Link", "link"]));

test("a Terminal's live button, off and on", async () => {
  const terminal = (more) => [{ id: "t", type: "terminal", children: [paragraph("t-1", "1")], ...more }];
  const button = (canvas) => [canvas.querySelector(".bp-canvas-term__live-toggle").textContent];
  await inBoth(terminal({}), button, ["live"]);
  await inBoth(terminal({ live: true }), button, ["live ✓"]);
  await drawn(terminal({}), NB, async (canvas) => {
    canvas.querySelector(".bp-canvas-term__live-toggle").click();
    await tick(5);
    assert.deepEqual(button(canvas), ["direkte ✓"]);
    canvas._editor.commands.undo();
    await tick(5);
    assert.deepEqual(button(canvas), ["direkte"]);
  });
});

test("a block carried in a column or a terminal is named by its kind", async () => {
  const table = { id: "x", type: "table", rows: [["1"]] };
  const chips = (where) => (canvas) => [...canvas.querySelectorAll(`[data-test-id="paper-${where}-atom"]`)].map((el) => el.textContent);
  await inBoth([{ id: "k", type: "columns", columns: [[table], [{ id: "s", type: "sheet", ref: "1" }]] }], chips("column"), ["· table ·", "· sheet ·"]);
  await inBoth([{ id: "t", type: "terminal", children: [table] }], chips("terminal"), ["· table ·"]);
});

test("every kind has its name in the server's map", () => {
  const say = (strings, type) => {
    loadStringsFrom(strings && { closest: () => ({ getAttribute: () => JSON.stringify(strings) }) });
    try { return heldChipLabel(type); } finally { loadStringsFrom(null); }
  };
  for (const type of [...Object.keys(SHOWN), ...Object.keys(FLEET_KIND_LABELS), "recipe", "constructor"]) {
    for (const strings of [null, EN]) assert.equal(say(strings, type), `· ${type} ·`);
    const marked = say(MARKED, type);
    assert.equal(pastTheMap(marked), false, `${type} never went through the server's map`);
    assert.equal(say(NB, type), inLanguage(marked, NB));
  }
  assert.equal(say(NB, "table"), "· Tabell ·");
  assert.equal(say(NB, "arrayOf"), "· Felt ·");
  assert.equal(say(NB, "recipe"), "· Blokk ·");
});

// The slash menu's rows, as drawn, for the masters a page lists and the blocks a field declares.
const MASTERS = [{ id: "a", title: "1", tier: "element" }, { id: "b", title: "2", tier: "widget" }, { id: "c", title: "3", tier: "section" }, { id: "d", title: "4" }, { id: "e" }];
const DECLARED = parseVocabulary(JSON.stringify({ of: [{ name: "thing", title: "5", fields: [] }] }));
function rows(query = "") {
  const page = document.createElement("div"), carrier = document.createElement("div");
  carrier.setAttribute("data-paper-masters", JSON.stringify(MASTERS));
  page.append(carrier);
  const menu = new SlashMenu({ items: slashItemsForVocabulary([], DECLARED), readExtraItems: () => readMasterItems(page) });
  try {
    menu.open({ left: 0, top: 0, bottom: 0 }, query);
    return [...menu._el.querySelectorAll(".bp-slash-group, .bp-slash-label, .bp-slash-desc")].map((el) => el.textContent);
  } finally { menu.destroy(); }
}

test("the slash menu's masters and declared blocks", () => inBoth([paragraph("p", "1")], () => rows().filter((text) => /\p{L}/u.test(text)), [
  "Masters", "master element", "1 (linked)", "linked master element", "master widget", "2 (linked)", "linked master widget",
  "master section", "3 (linked)", "linked master section", "master", "4 (linked)", "linked master", "Master", "master", "Master (linked)", "linked master",
  "Blocks", "custom block",
]));

test("a linked master is found by its English and its Norwegian word", () => drawn([paragraph("p", "1")], NB, () => {
  const linked = ["Maler", "1 (koblet)", "koblet elementmal", "2 (koblet)", "koblet widgetmal", "3 (koblet)", "koblet seksjonsmal", "4 (koblet)", "koblet mal", "Mal (koblet)", "koblet mal"];
  for (const query of ["linked", "koblet"]) assert.deepEqual(rows(query), linked, query);
}));

await run(cases);
