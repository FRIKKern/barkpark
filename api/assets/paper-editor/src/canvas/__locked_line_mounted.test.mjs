// When the server's version of a table or a card body can't be edited, <bp-paper-editor> stops editing and says so at the
// block: in the reader's language, once, and only until the block can be edited again. bp-error is as before.
// The words here are made up; that the server's map holds the real ones is paper_canvas_t_keys_test.exs's to hold.
// Run: node src/canvas/__locked_line_mounted.test.mjs
import assert from "node:assert/strict";
import { run, tick, window, words } from "./__mounted_canvas.mjs";
import { loadStringsFrom } from "../i18n.js";
import "../index.js";

const { document } = window;
const TABLE = "This table can't be edited here right now.";
const CARD = "The text in this card can't be edited here right now.";
const KEPT = " What you wrote is still here.";
const said = (english) => `På norsk: ${english}`;
const MAP = JSON.stringify(Object.fromEntries([TABLE, TABLE + KEPT, CARD, CARD + KEPT].map((word) => [word, said(word)])));

const link = (href, value) => [{ type: "link", href, children: words(value) }];
const table = (href = "/papers/tea", first = "Tea") => ({
  id: "t-1", type: "table", head: null, rows: [[words(first), link(href, "Milk")]],
  shape: { v: 2, head: { state: "absent" }, rows: [{ kind: "array", cells: ["inline-array", { kind: "inline-array", inline: { v: 1, anchors: ["link", "text"], opaque: ["link", "text"] } }] }] },
});
const card = (value = "Tea") => ({ id: "c-1", type: "card", slots: { body: [{ type: "paragraph", content: words(value) }] } });
const noTable = { id: "t-1", type: "table", rows: "made-up" };
const noCard = { id: "c-1", type: "card", slots: { body: "made-up" } };

const hosts = [];
function mount(mode, block, { strings, editable } = {}) {
  const host = document.createElement("div");
  if (strings) host.setAttribute("data-strings", strings);
  const editor = document.createElement("bp-paper-editor");
  editor.setAttribute("data-editor-mode", mode);
  if (editable != null) editor.setAttribute("editable", editable);
  editor.block = structuredClone(block);
  const heard = [];
  for (const name of ["bp-error", "bp-op", "bp-noop", "bp-local-change"]) {
    editor.addEventListener(name, (event) => heard.push(name === "bp-error" ? event.detail.code : name));
  }
  host.append(editor);
  document.body.append(host);
  hosts.push(host);
  assert.ok(editor._editor?.view?.dom?.isConnected, "the real editor is mounted");
  return { host, editor, heard };
}
// Types in the first cell, or in the card's body, as a transaction of the reader's.
const write = (editor, text) => {
  let at = null;
  editor._editor.state.doc.descendants((node, pos) => { if (at == null && node.isText) at = pos; });
  editor._editor.view.dispatch(editor._editor.state.tr.insertText(text, at));
};
const lines = (editor) => [...editor.querySelectorAll("[data-bp-block-locked]")];
const line = (editor) => {
  assert.ok(lines(editor).length <= 1, "never two lines");
  return lines(editor)[0]?.textContent ?? null;
};

const LOCKS = [
  { code: "table_source_unsupported", mode: "table", good: table(), bad: noTable, open: table(), says: TABLE },
  { code: "table_draft_incompatible", mode: "table", good: table(), bad: table("/papers/coffee"), open: table(), says: TABLE },
  { code: "card_body_source_unsupported", mode: "card-body", good: card(), bad: noCard, open: card(), says: CARD },
];
// For table_draft_incompatible the reader has to have changed the protected link's words.
const draft = (editor, code) => {
  if (code !== "table_draft_incompatible") return write(editor, "Made-up ");
  let at = null;
  editor._editor.state.doc.descendants((node, pos) => { if (node.marks.some((mark) => mark.type.name === "link")) at = pos; });
  editor._editor.view.dispatch(editor._editor.state.tr.insertText("Made-up ", at + 1));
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

for (const { code, mode, good, bad, open, says } of LOCKS) {
  for (const [language, strings, say] of [["Norwegian", MAP, said], ["no strings", undefined, (word) => word]]) {
    test(`${code}, ${language}: the reader sees why, and that the words are here`, () => {
      const { editor, heard } = mount(mode, good, { strings });
      draft(editor, code);
      assert.equal(line(editor), null, "no line while the block can be edited");
      const shown = editor._editor.getText();
      assert.match(shown, /ade-up/);
      editor.block = structuredClone(bad);
      assert.equal(editor._editor.isEditable, false);
      assert.equal(line(editor), say(says + KEPT));
      assert.equal(editor._editor.getText(), shown, "and the words are");
      assert.deepEqual(heard, ["bp-local-change", code], "one event, with its code, and nothing more");
      assert.doesNotMatch(line(editor), /_/);
    });
  }

  test(`${code}: said once, politely, beside the words and out of the focus`, async () => {
    const { host, editor } = mount(mode, good);
    const other = document.createElement("button");
    host.append(other);
    draft(editor, code);
    other.focus();
    editor.block = structuredClone(bad);
    const [shown] = lines(editor);
    assert.equal(shown.getAttribute("role"), "status");
    assert.equal(document.activeElement, other);
    assert.equal(shown.tabIndex, -1);
    assert.equal(shown.querySelector("a, button, input, [tabindex]"), null);
    assert.equal(editor._editor.view.dom.contains(shown), false, "outside what is edited");
    let changes = 0;
    const watch = new window.MutationObserver((records) => { changes += records.length; });
    watch.observe(editor, { childList: true });
    watch.observe(shown, { childList: true, characterData: true, subtree: true, attributes: true });
    editor.block = structuredClone(bad);
    editor.block = structuredClone(bad);
    await tick();
    watch.disconnect();
    assert.equal(lines(editor)[0], shown);
    assert.equal(changes, 0, "a second version that can't be edited says nothing new");
  });

  test(`${code}: the line is not part of the block`, () => {
    const { editor } = mount(mode, good);
    draft(editor, code);
    const before = JSON.stringify(editor._editor.getJSON());
    const undo = editor._editor.can().undo();
    editor.block = structuredClone(bad);
    assert.equal(JSON.stringify(editor._editor.getJSON()), before);
    assert.equal(editor._editor.can().undo(), undo);
    assert.doesNotMatch(editor._editor.getText() + editor._editor.getHTML(), /edited here/);
    assert.doesNotMatch(JSON.stringify(editor.block), /edited here/);
  });

  test(`${code}: it leaves when the block can be edited again, and comes back with the next lock`, () => {
    const { editor } = mount(mode, good);
    draft(editor, code);
    editor.block = structuredClone(bad);
    assert.ok(line(editor));
    editor.block = structuredClone(open);
    assert.equal(editor._editor.isEditable, true);
    assert.equal(line(editor), null);
    draft(editor, code);
    editor.block = structuredClone(bad);
    assert.equal(line(editor), says + KEPT);
  });

  test(`${code}: a move in the page keeps one line`, async () => {
    const { host, editor } = mount(mode, good);
    draft(editor, code);
    editor.block = structuredClone(bad);
    const [shown] = lines(editor);
    document.body.append(host);
    host.append(editor);
    await tick();
    assert.equal(line(editor), says + KEPT);
    assert.equal(lines(editor)[0], shown);
  });

  test(`${code}: read-only from the host has no line; when the host opens it, the line comes`, () => {
    const { editor } = mount(mode, good, { editable: "false" });
    editor.block = structuredClone(noTable.type === good.type ? noTable : noCard);
    assert.equal(line(editor), null);
    editor.setAttribute("editable", "true");
    assert.equal(editor._editor.isEditable, false);
    assert.equal(line(editor), says + KEPT);
    editor.setAttribute("editable", "false");
    assert.equal(line(editor), null);
  });
}

for (const [mode, good, bad, says] of [["table", table(), noTable, TABLE], ["card-body", card(), noCard, CARD]]) {
  test(`${mode}: "Use latest" with a version that can't be edited: the line no longer says the words are here`, () => {
    const { editor, heard } = mount(mode, good);
    write(editor, "Made-up ");
    editor.block = structuredClone(bad);
    assert.equal(line(editor), says + KEPT);
    editor.resolveConflictWithServerBlock(structuredClone(bad));
    assert.equal(editor._editor.getText().trim(), "");
    assert.equal(line(editor), says);
    assert.equal(heard.filter((name) => name.includes("unsupported")).length, 1, "still one event");
    editor.resolveConflictWithServerBlock(structuredClone(good));
    assert.equal(editor._editor.isEditable, true);
    assert.equal(line(editor), null);
  });
  test(`${mode}: out of the page and back, still locked: one line, below the block`, async () => {
    const { host, editor } = mount(mode, good);
    editor.block = structuredClone(bad);
    editor.remove();
    await tick();
    assert.equal(lines(editor).length, 0, "nothing is left behind");
    host.append(editor);
    assert.equal(line(editor), says);
    assert.equal(editor.lastElementChild, lines(editor)[0]);
  });
  test(`${mode}: a host that answers bp-error by opening the block leaves no line`, () => {
    const { editor } = mount(mode, good);
    editor.addEventListener("bp-error", () => { editor.resolveConflictWithServerBlock(structuredClone(good)); });
    editor.block = structuredClone(bad);
    assert.equal(line(editor), null);
  });
}

test("an ordinary block never has a line", () => {
  const { editor } = mount("block", { id: "p-1", type: "paragraph", content: words("Tea") });
  editor.block = { id: "p-1", type: "paragraph", content: words("Milk") };
  assert.equal(line(editor), null);
});

await run(cases);
