// What the editor refuses is said in the page's language: every refusal, provoked in the real editor, in a page with the
// Norwegian map and in one with no map at all, where it reads the English it always did.
// Run: node src/canvas/__refusals_in_language_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, paste, press, run, select, tick, window, words } from "./__mounted_canvas.mjs";
import { readFileSync } from "node:fs";
import { loadStringsFrom } from "../i18n.js";
import "../index.js";

const MAP = readFileSync(new URL("../../../../priv/portable_doc/goldens/i18n/paper-canvas.nb-NO.json", import.meta.url), "utf8");
const NB = JSON.parse(MAP);
const FIELD = { "data-vocabulary": JSON.stringify({ styles: ["normal"], lists: ["bullet"], marks: ["strong"], annotations: [], of: [] }) };
const INSTEAD = "Nothing was pasted. Paste as plain text with %{keys}, or copy the cell text instead.";
const FIGURE = "A Figure keeps one content block.";
const image = { type: "image/png", name: "a.png" };

const cases = [];
// One refusal in both languages. `refuse` answers with the notice's element.
const both = (name, english, refuse) => {
  for (const norwegian of [false, true]) cases.push([`${norwegian ? "Norwegian" : "English"}: ${name}`, async () => {
    if (norwegian) window.document.body.setAttribute("data-strings", MAP); // a canvas reads it when it mounts
    try {
      const notice = await refuse();
      const wants = norwegian ? NB[english]?.replace("%{keys}", "Ctrl+Skift+V") : english.replace("%{keys}", "Ctrl+Shift+V");
      if (norwegian) assert.ok(wants && NB[english] !== english, "it stands in Norwegian");
      assert.equal(notice?.textContent, wants);
    } finally {
      window.document.body.removeAttribute("data-strings");
      loadStringsFrom(null);
    }
  }]);
};
const kept = async (canvas, act, selector) => {
  const before = canvas._editor.getJSON();
  act();
  await tick(5);
  assert.deepEqual(canvas._editor.getJSON(), before, "the page stands as it was");
  return canvas.querySelector(selector);
};
const pasted = (canvas, html, text, files = []) => kept(canvas, () => {
  const event = new window.Event("paste", { bubbles: true, cancelable: true });
  Object.defineProperty(event, "clipboardData", { value: { types: [], files, getData: (kind) => (kind === "text/html" ? html : kind === "text/plain" ? text : "") } });
  canvas._editor.view.dom.dispatchEvent(event);
  assert.equal(event.defaultPrevented, true);
}, "[data-bp-paste-notice]");

// ── the text boundary ────────────────────────────────────────────────────────
both("a line break in a callout", "Line breaks are not supported in this field yet. This edit was not applied.", async () => {
  const canvas = await mount({}, [{ id: "c-1", type: "callout", tone: "info", content: words("Made-up words") }]);
  const { view } = canvas._editor;
  const notice = await kept(canvas, () => view.dispatch(view.state.tr.insert(4, view.state.schema.nodes.hardBreak.create())), "[data-bp-text-boundary]");
  assert.equal(notice.getAttribute("role"), "status");
  return notice;
});
both("two paragraphs in a list item", "Multiple paragraphs per list item are not supported yet. Use one paragraph followed by nested lists. This edit was not applied.", async () => {
  const canvas = await mount({}, [{ id: "l-1", type: "list", ordered: false, items: [words("Alpha")] }]);
  select(canvas, 5);
  return kept(canvas, () => canvas._editor.commands.splitBlock(), "[data-bp-text-boundary]");
});
both("a second block in a one-block editor", "This field edits one block. Add the next block with + Add block below. This edit was not applied.", async () => {
  await mount(); // it has no map of its own: it reads the one a canvas on the page has loaded
  const single = window.document.createElement("bp-paper-editor");
  single.block = { id: "p-9", type: "paragraph", content: words("Body line") };
  window.document.body.append(single);
  try {
    single._editor.commands.setTextSelection(5);
    single._editor.commands.splitBlock();
    assert.equal(single._editor.state.doc.childCount, 1);
    return single.querySelector("[data-bp-text-boundary]").cloneNode(true);
  } finally { single.remove(); }
});

// ── a Figure, and a part that could not open ─────────────────────────────────
async function figure() {
  const box = window.document.createElement("div");
  box.dataset.paperContainerKind = "figure";
  const inside = window.document.createElement("bp-paper-canvas");
  inside.blocks = [paragraph("p-1", "Figure body")];
  box.append(inside);
  window.document.body.append(box);
  await tick(30);
  select(inside, 4);
  return inside;
}
both("Enter in a Figure", `${FIGURE} Enter cannot split or remove it.`, async () => {
  const canvas = await figure();
  return kept(canvas, () => press(canvas, "Enter", { code: "Enter", keyCode: 13 }), "[data-bp-figure-constraint]");
});
both("two blocks pasted into a Figure", `${FIGURE} Paste one paragraph at a time; lists and blocks stay on the clipboard.`, async () => {
  const canvas = await figure();
  return kept(canvas, () => paste(canvas, "<p>Tea</p><hr><p>Milk</p>", "Tea\n\nMilk"), "[data-bp-figure-constraint]");
});
both("a part that could not open", "This part of the paper could not open for editing. It is shown read-only; nothing in it was changed.", async () => {
  const canvas = await mount({}, [paragraph("p-1", "Made-up words")]);
  const logged = [];
  const { error } = console;
  console.error = (line) => logged.push(line);
  try { canvas._failMount("seed", new Error("made up")); } finally { console.error = error; }
  assert.deepEqual(logged, ["bp-paper-canvas: this run could not open for editing (seed)"], "the developer's line stays English");
  return canvas.querySelector('.bp-canvas-mount-failed [role="alert"]');
});

// ── refused pastes ───────────────────────────────────────────────────────────
both("a plain paste of no text", "Nothing was pasted. The clipboard has no plain text. Copy text to paste, or paste an image file without Shift.", async () => {
  const canvas = await mount();
  Object.assign(canvas._editor.view.input, { shiftKey: true, lastKeyCode: 86 });
  return pasted(canvas, "", "", [image]);
});
both("a picture where none goes", "Nothing was pasted. Pictures cannot be placed in this field.", async () => pasted(await mount(FIELD), "", "", [image]));
both("a picture and its HTML where none goes", "Nothing was pasted. Pictures cannot be placed in this field.", async () => pasted(await mount(FIELD), '<img src="https://example.com/a.png" alt="A lamp">', "", [image]));
both("pictures and text", "Nothing was pasted. The clipboard contains both image files and formatted content or text. Paste text with %{keys}, or drag the image files into the editor separately.", async () => pasted(await mount(), "", "Tea", [image]));
both("pictures and text where no picture goes", "Nothing was pasted. The clipboard contains both image files and formatted content or text. Paste text with %{keys}.", async () => pasted(await mount(FIELD), "", "Tea", [image]));
both("nothing that can be shown", "Nothing was pasted. This clipboard content cannot be represented here. Copy text or an image file to paste.", async () => pasted(await mount(), "<span></span>", "Tea"));

// ── refused tables ───────────────────────────────────────────────────────────
for (const [reason, rows] of [
  ["This table contains content that cannot fit inside a table cell.", "<tr><td><ul><li>Tea</li></ul></td></tr>"],
  ["This table has a caption that cannot be kept inside the table.", "<caption>Drinks</caption><tr><td>Tea</td></tr>"],
  ["This table has an empty row that cannot be represented.", "<tr><td>Tea</td></tr><tr></tr>"],
  ["Open-ended row spans cannot be kept.", '<tr><td rowspan="0">Tea</td><td>Milk</td></tr><tr><td>Rye</td></tr>'],
  ["This table has an irregular span layout that cannot be kept.", '<tr><td rowspan="2">Tea</td><td>Milk</td></tr><tr><td>Rye</td><td>Oat</td></tr>'],
  ["This table has overlapping cells that cannot be kept.", '<tr><td>Tea</td><td rowspan="2">Milk</td><td>Rye</td></tr><tr><td colspan="2">Oat</td></tr>'],
  ["Merged header cells are not supported.", '<tr><th colspan="2">Tea</th></tr><tr><td>Milk</td><td>Rye</td></tr>'],
  ["Only a first header row or a first header column can be kept.", "<tr><td>Tea</td></tr><tr><th>Milk</th></tr>"],
  ["This table has a cell spanning beyond its last row.", '<tr><td rowspan="3">Tea</td></tr>'],
  ["This table contains unsupported cell structure.", "<tr><td><button>Tea</button></td></tr>"],
  ["This table contains nested paragraph structure that cannot be kept.", "<tr><td><b><p>Tea</p></b></td></tr>"],
  ["Only a consistent first header column can be kept.", '<tr><th scope="row">Tea</th><td>Milk</td></tr><tr><td>Rye</td><td>Oat</td></tr>'],
]) both(`a table: ${reason}`, `${reason} ${INSTEAD}`, async () => pasted(await mount(), `<table>${rows}</table>`, "Tea"));
both("a table in a table", `A table cannot be nested inside another table. ${INSTEAD}`, async () => {
  const canvas = await mount({}, [{ id: "t-1", type: "table", rows: [[words("Rye"), words("Oat")]] }]);
  select(canvas, 4);
  return pasted(canvas, "<table><tr><td>Tea</td></tr></table>", "Tea");
});

cases.push(["a host that sends an empty word is still refused", async () => {
  window.document.body.setAttribute("data-strings", JSON.stringify(Object.fromEntries(Object.keys(NB).map((key) => [key, ""]))));
  try {
    assert.ok(await pasted(await mount(), "<table><caption>Drinks</caption><tr><td>Tea</td></tr></table>", "Tea"));
    assert.ok(await pasted(await mount(FIELD), "", "", [image]));
  } finally {
    window.document.body.removeAttribute("data-strings");
    loadStringsFrom(null);
  }
}]);

await run(cases);
