// The editor of one block (<bp-paper-editor>) speaks the page's language: mounted alone it loads the words its host sends,
// and beside or inside a canvas it leaves the canvas's words standing, whichever mounts first.
// The words here are made up; that the server's map holds the real ones is paper_canvas_t_keys_test.exs's to hold.
// Run: node src/canvas/__block_editor_language_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, run, tick, window, words } from "./__mounted_canvas.mjs";
import { loadStringsFrom } from "../i18n.js";
import "../index.js";

const { document } = window;
const ONE_BLOCK = "This field edits one block. Add the next block with + Add block below. This edit was not applied.";
const LINE_BREAK = "Line breaks are not supported in this field yet. This edit was not applied.";
const TABLE = "That change would remove protected Table content. Keep this cell as one non-empty text run.";
const PICTURE = "This image has no stable ID yet. Try again after saving.";
const GONE = "Note preview unavailable (read-only).";
const LOADING = "Loading note preview (read-only)…";
const LEAD = "Note lead (optional)";
const LABEL = "Note label";
const MENU = "Insert block";
const GHOSTS = [ // what an empty block of each kind shows
  ["paragraph", "Start typing, or press / for blocks…"],
  ["ingress", "Write the introduction…"],
  ["pullquote", "Write the highlighted quote…"],
  ["blockquote", "Write the quote…"],
];
const HEADING = "Heading %{level}";
const said = (english) => `På norsk: ${english}`;
const mapOf = (say) => JSON.stringify(Object.fromEntries([ONE_BLOCK, LINE_BREAK, TABLE, PICTURE, GONE, LOADING, LEAD, LABEL, MENU, HEADING, ...GHOSTS.map(([, ghost]) => ghost)].map((word) => [word, say(word)])));
const MAP = mapOf(said);
const same = (english) => english;

const table = {
  id: "t-1", type: "table", head: null, rows: [[[{ type: "text", value: "Beta" }]]],
  shape: { v: 2, head: { state: "absent" }, rows: [{ kind: "array", cells: [{ kind: "inline-array", inline: { v: 1, anchors: ["text"], opaque: ["text"] } }] }] },
};
const hosts = [];
// One editor in a host of its own. `strings` is what the host sends; null is a host that sends nothing.
function single(strings, { block = paragraph("p-9", "Body line"), mode, parent = document.body } = {}) {
  const host = document.createElement("div");
  if (strings != null) host.setAttribute("data-strings", strings);
  const editor = document.createElement("bp-paper-editor");
  if (mode) editor.setAttribute("data-editor-mode", mode);
  editor.block = structuredClone(block);
  host.append(editor);
  parent.append(host);
  hosts.push(host);
  assert.ok(editor._editor?.view?.dom?.isConnected, "the real editor is mounted");
  return editor;
}
const refusesBlock = (editor) => {
  editor._editor.commands.setTextSelection(5);
  editor._editor.commands.splitBlock();
  assert.equal(editor._editor.state.doc.childCount, 1, "the second block was refused");
  return editor.querySelector("[data-bp-text-boundary]").textContent;
};
const callout = [{ id: "c-1", type: "callout", tone: "info", content: words("Made-up words") }];
const refusesBreak = (canvas) => {
  const { view } = canvas._editor;
  view.dispatch(view.state.tr.insert(4, view.state.schema.nodes.hardBreak.create()));
  return canvas.querySelector("[data-bp-text-boundary]").textContent;
};

const cases = [];
const test = (name, check) => cases.push([name, async () => {
  loadStringsFrom(null);
  try { await check(); } finally {
    for (const host of hosts.splice(0)) host.remove();
    await tick();
    loadStringsFrom(null);
  }
}]);

for (const [language, strings, say] of [["Norwegian", MAP, said], ["English", mapOf(same), same], ["no strings", null, same]]) {
  test(`${language}, alone: the refused second block and the menu`, () => {
    const editor = single(strings);
    assert.equal(refusesBlock(editor), say(ONE_BLOCK));
    editor._openSlash("");
    assert.equal(editor._slash._el.getAttribute("aria-label"), say(MENU));
  });
  test(`${language}, alone: the ghost text of an empty block`, () => {
    const ghost = (block) => single(strings, { block }).querySelector("[data-placeholder]")?.getAttribute("data-placeholder");
    for (const [type, english] of GHOSTS) assert.equal(ghost({ id: `g-${type}`, type, content: [] }), say(english), type);
    for (const level of [1, 3]) assert.equal(ghost({ id: `g-h${level}`, type: "heading", level, content: [] }), say(`Heading ${level}`));
  });
  test(`${language}, alone: the refused Table edit, and the next accepted one clears it`, () => {
    const editor = single(strings, { block: table, mode: "table" });
    const status = editor.querySelector("[data-table-edit-status]");
    const before = editor._editor.getJSON();
    const edit = (content) => {
      const doc = structuredClone(before);
      doc.content[0].content[0].content[0].content = content;
      editor._editor.commands.setContent(doc, { emitUpdate: true });
    };
    edit([{ type: "text", text: "Be" }, { type: "text", text: "ta", marks: [{ type: "bold" }] }]);
    assert.deepEqual(editor._editor.getJSON(), before, "the edit was refused");
    assert.equal(status.textContent, say(TABLE));
    edit([{ type: "text", text: "Beta and more" }]);
    assert.equal(status.hidden, true);
    assert.equal(status.textContent, "");
  });
  const attributes = strings == null ? {} : { "data-strings": strings };
  test(`${language}, a canvas: a picture without an ID`, async () => {
    const canvas = await mount(attributes, [{ id: "i-1", type: "image", src: "https://example.com/a.png", alt: "A lamp" }]);
    canvas.mediaPicker = () => null;
    canvas._pendingInput.ambiguous = true; // the state in which no ID can be trusted
    assert.equal(await canvas._pickImageAt(0), false);
    assert.equal(canvas.querySelector("[data-bp-figure-constraint]").textContent, say(PICTURE));
  });
  test(`${language}, a canvas: the note preview`, async () => {
    // Two runs in the body: the canvas has no place for that, so the note is a preview.
    const note = { id: "n-1", type: "note", label: "Tip", slots: { body: [{ type: "paragraph", content: [...words("Made-up "), { type: "code", value: "words" }] }] } };
    const canvas = await mount(attributes, [note]);
    const preview = canvas.querySelector('[data-test-id="paper-opaque-note"]');
    assert.ok(preview, "the note is shown read-only");
    assert.equal(preview.textContent, say(LOADING));
    preview.querySelector("[data-bp-fleet-body]").dispatchEvent(new window.CustomEvent("bp-fleet-paint", { cancelable: true, detail: { html: "", sourceBlock: note } }));
    assert.equal(preview.textContent, say(GONE));
  });
  test(`${language}, a canvas: the names of the note's two fields`, async () => {
    const canvas = await mount(attributes, [{ id: "n-2", type: "note", label: "Tip", text: "Made-up words" }]);
    assert.equal(canvas.querySelector('input[data-test-id="paper-note-lead"]').getAttribute("aria-label"), say(LEAD));
    const label = canvas.querySelector('[data-test-id="paper-note-label"]');
    label.dispatchEvent(new window.FocusEvent("focus"));
    assert.equal(label.getAttribute("aria-label"), say(LABEL));
  });
}

for (const [host, strings] of [["sends nothing", null], ["sends a map that is not JSON", "{not json"], ["sends an empty map", "{}"]]) {
  test(`a Norwegian canvas, then an editor whose host ${host}`, async () => {
    const canvas = await mount({ "data-strings": MAP }, callout);
    const editor = single(strings);
    assert.equal(refusesBreak(canvas), said(LINE_BREAK), "the canvas is still Norwegian");
    assert.equal(refusesBlock(editor), said(ONE_BLOCK));
  });
  test(`an editor whose host ${host}, then a Norwegian canvas`, async () => {
    const editor = single(strings);
    const canvas = await mount({ "data-strings": MAP }, callout);
    assert.equal(refusesBreak(canvas), said(LINE_BREAK));
    assert.equal(refusesBlock(editor), said(ONE_BLOCK));
  });
}
test("an editor inside a Norwegian canvas", async () => {
  const canvas = await mount({ "data-strings": MAP }, callout);
  const editor = single(null, { parent: canvas });
  assert.equal(refusesBlock(editor), said(ONE_BLOCK));
  editor.closest("div").remove();
  assert.equal(refusesBreak(canvas), said(LINE_BREAK));
});
test("a Norwegian editor leaves, and an English one comes in the same page", () => {
  single(MAP).remove();
  assert.equal(refusesBlock(single(mapOf(same))), ONE_BLOCK);
});

await run(cases);
