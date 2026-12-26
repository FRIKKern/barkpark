// The buttons in the Table's rails are in the page's language, both the label and the name, in a canvas and in the
// editor of one Table, where the host makes the change. The words are read off the buttons that are drawn, never from a
// list: a button whose words the server's map lacks fails here.
// Run: node src/canvas/__table_button_words_mounted.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { mount, run, tick, window, words } from "./__mounted_canvas.mjs";
import { loadStringsFrom } from "../i18n.js";
import "../index.js";

const { document } = window;
const map = (locale) => JSON.parse(readFileSync(new URL(`../../../../priv/portable_doc/goldens/i18n/paper-canvas.${locale}.json`, import.meta.url), "utf8"));
const [EN, NB] = [map("en"), map("nb-NO")];
// The server's map with every word in marks: what is drawn without them never went through it.
const MARKED = Object.fromEntries(Object.keys(EN).map((key) => [key, `‹${key}›`]));

const row = (...cells) => cells.map(words);
const shape = { kind: "array", cells: ["inline-array", "inline-array"] };
const table = (head = true) => ({
  id: "t-1", type: "table", head: head ? row("Fruit", "Price") : null, rows: [row("pear", "4"), row("plum", "7")],
  shape: { v: 1, head: head ? { state: "row", row: shape } : { state: "absent" }, rows: [shape, shape] },
});
const single = async (head) => {
  const editor = document.createElement("bp-paper-editor");
  editor.setAttribute("data-editor-mode", "table");
  editor.block = table(head);
  document.body.append(editor);
  await tick();
  return editor;
};
const FORMS = {
  "a canvas": { draw: () => mount({}, [table()]), english: [
    ["+ col", "Add column"], ["− col", "Remove column"], ["header col", "Toggle header column"],
    ["+ row", "Add row"], ["− row", "Remove row"], ["header", "Toggle header row"],
    ["merge", "Merge the selected cells (or with the cell to the right)"], ["merge ↓", "Merge with the cell below"],
    ["split", "Split the merged cell"],
  ] },
  "one Table with a header": { draw: () => single(true), english: contextual(["− header", "Remove header"]) },
  "one Table without a header": { draw: () => single(false), english: contextual(["+ header", "Add header"]) },
};
function contextual(header) {
  return [
    ["+ col", "Add column"],
    ["←", "Move column 1 left"], ["→", "Move column 1 right"], ["−", "Remove column 1"],
    ["←", "Move column 2 left"], ["→", "Move column 2 right"], ["−", "Remove column 2"],
    ["+ row", "Add row"], header,
    ["↑", "Move row 1 up"], ["↓", "Move row 1 down"], ["−", "Remove row 1"],
    ["↑", "Move row 2 up"], ["↓", "Move row 2 down"], ["−", "Remove row 2"],
  ];
}

const buttons = (host) => [...host.querySelectorAll(".bp-canvas-table__controls button")];
// [label, name] of every button, as drawn on a page that sends `strings`.
async function drawn(form, strings, look = (host) => buttons(host).map((each) => {
  assert.equal(each.title, each.getAttribute("aria-label"), "what is read out is what is shown on hover");
  return [each.textContent, each.title];
})) {
  if (strings) document.body.setAttribute("data-strings", JSON.stringify(strings));
  loadStringsFrom(document.body);
  let host;
  try {
    host = await FORMS[form].draw();
    return await look(host);
  } finally {
    host?.remove();
    document.body.removeAttribute("data-strings");
    loadStringsFrom(null);
  }
}
const hasWords = (text) => /\p{L}/u.test(text);
// The key a word was drawn from: its number is the slot. Null when it is not from the map.
const keyOf = (text) => {
  const key = /^‹([^‹›]*)›$/.exec(text)?.[1].replace(/\d+/g, "%{n}");
  return key != null && Object.hasOwn(EN, key) ? key : null;
};

const cases = [];
const test = (name, check) => cases.push([name, check]);

for (const [form, { english }] of Object.entries(FORMS)) {
  test(`${form}: every word on a button is in the server's map`, async () => {
    const all = (await drawn(form, MARKED)).flat();
    assert.ok(all.length >= 18, `only ${all.length} words were read, so the reading is broken`);
    assert.deepEqual(all.filter((text) => hasWords(text) && !keyOf(text)), []);
  });
  test(`${form}: in Norwegian every one of them is Norwegian, with its number`, async () => {
    const marked = (await drawn(form, MARKED)).flat();
    const norwegian = (await drawn(form, NB)).flat();
    assert.equal(norwegian.length, marked.length);
    norwegian.forEach((text, at) => {
      if (!hasWords(marked[at])) return assert.equal(text, marked[at], "a sign is a sign in every language");
      const key = keyOf(marked[at]);
      assert.ok(NB[key] && NB[key] !== key, `in Norwegian: ${marked[at]}`);
      assert.equal(text, NB[key].replace("%{n}", /\d+/.exec(marked[at])?.[0]));
    });
  });
  test(`${form}: the English is as it was, with the English map and with none`, async () => {
    assert.deepEqual(await drawn(form, null), english);
    assert.deepEqual(await drawn(form, EN), english);
  });
}

test("a sentence that names a button names it as it is drawn, in both languages", async () => {
  const labels = async (strings) => (await drawn("a canvas", strings)).map(([label]) => label);
  const [english, norwegian] = [await labels(EN), await labels(NB)];
  const naming = Object.keys(EN).filter((key) => /\bpress "[^"]+"/i.test(key));
  assert.ok(naming.length >= 3, `only ${naming.length} sentences name a button, so the reading is broken`);
  for (const key of naming) {
    const at = english.indexOf(/\bpress "([^"]+)"/i.exec(key)[1]);
    assert.notEqual(at, -1, `no button is called that: ${key}`);
    assert.equal(/«([^»]+)»/.exec(NB[key])?.[1], norwegian[at], NB[key]);
  }
});

test("a canvas in Norwegian: the buttons work, and the refusal names the button beside it", () => drawn("a canvas", NB, async (canvas) => {
  const press = (action) => canvas.querySelector(`[data-table-action="${action}"]`).click();
  const { doc } = canvas._editor.state;
  let head = null;
  doc.descendants((node, pos) => { if (head == null && node.type.name === "bpTableHeaderCell") head = pos + 1; });
  canvas._editor.view.focus();
  canvas._editor.commands.setTextSelection(head);
  press("removeRow");
  await tick(5);
  assert.ok(canvas._editor.state.doc.eq(doc), "the header row stands");
  const said = canvas.querySelector("[data-bp-paste-notice]")?.textContent;
  assert.equal(said, NB['This is the header row. To remove it, first press "header" to make it a normal row.']);
  assert.ok(said.includes(`«${canvas.querySelector('[data-table-action="toggleHeader"]').textContent}»`), said);
  press("addRow");
  await tick(5);
  assert.equal(canvas.querySelectorAll("tr").length, 4);
}));

test("one Table in Norwegian: the host is asked for the same change", () => drawn("one Table with a header", NB, async (editor) => {
  const ops = [];
  editor.addEventListener("bp-op", (event) => ops.push(event.detail));
  editor.querySelector('[data-table-action="left-column:1"]').click();
  await tick(5);
  assert.equal(ops.length, 1);
  assert.match(JSON.stringify(ops[0]), /left-column:1/);
}));

await run(cases);
