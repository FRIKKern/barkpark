// What is typed in a table or a card body that was locked is sent, or known to be unsent. A card that opens again
// sends what a card that was never locked sends; a table draft that doesn't fit the server's version counts as pending
// until it is sent, dropped by "Use latest" or gone with the element.
// Run: node src/canvas/__unlocked_block_sends_mounted.test.mjs
import assert from "node:assert/strict";
import { run, tick, window, words } from "./__mounted_canvas.mjs";
import { DEBOUNCE_MS } from "../contract.js";
import "../index.js";

const { document } = window;
const settle = () => tick(DEBOUNCE_MS + 60);
const card = (value = "Tea") => ({ id: "c-1", type: "card", slots: { body: [{ type: "paragraph", content: words(value) }] } });
const noCard = { id: "c-1", type: "card", slots: { body: "made-up" } };
const table = (href = "/papers/tea", milk = "Milk") => ({
  id: "t-1", type: "table", head: null, rows: [[words("Tea"), [{ type: "link", href, children: words(milk) }]]],
  shape: { v: 2, head: { state: "absent" }, rows: [{ kind: "array", cells: ["inline-array", { kind: "inline-array", inline: { v: 1, anchors: ["link", "text"], opaque: ["link", "text"] } }] }] },
});
const other = table("/papers/coffee");
const noTable = { id: "t-1", type: "table", rows: "made-up" };

const hosts = [];
function mount(mode, block, editable) {
  const host = document.createElement("div");
  const editor = document.createElement("bp-paper-editor");
  editor.setAttribute("data-editor-mode", mode);
  if (editable != null) editor.setAttribute("editable", editable);
  editor.block = structuredClone(block);
  const heard = [];
  let tokens = 0;
  editor.addEventListener("bp-local-change", (event) => {
    event.detail.token = `t${++tokens}`;
    heard.push(["bp-local-change", event.detail.token]);
  });
  editor.addEventListener("bp-noop", (event) => heard.push(["bp-noop", event.detail.token]));
  editor.addEventListener("bp-op", (event) => heard.push(["bp-op", structuredClone(event.detail)]));
  host.append(editor);
  document.body.append(host);
  hosts.push(host);
  assert.ok(editor._editor?.view?.dom?.isConnected, "the real editor is mounted");
  return { host, editor, heard };
}
const put = (editor, block) => { editor.block = structuredClone(block); };
const shown = (editor) => editor._editor.state.doc.textContent;
const ops = (heard) => heard.filter(([name]) => name === "bp-op").map(([, op]) => op);
const texts = (heard) => ops(heard).map((op) => op.content.map((node) => node.value).join(""));
// Types after the last word of the block, where the caret then stands.
function write(editor, text) {
  let end = 1;
  editor._editor.state.doc.descendants((node, pos) => { if (node.isText) end = pos + node.nodeSize; });
  editor._editor.commands.setTextSelection(end);
  const { view } = editor._editor;
  view.dispatch(view.state.tr.insertText(text));
}

const cases = [];
const test = (name, check) => cases.push([name, async () => {
  try { await check(); } finally {
    for (const host of hosts.splice(0)) host.remove();
    await tick();
  }
}]);

const WAYS = {
  "mounted with a version it can't edit": () => {
    const it = mount("card-body", noCard);
    put(it.editor, card());
    return it;
  },
  "editable toggled while locked": () => {
    const it = mount("card-body", card());
    put(it.editor, noCard);
    it.editor.setAttribute("editable", "false");
    it.editor.setAttribute("editable", "true");
    put(it.editor, card());
    return it;
  },
  "opened by the host after the good version": () => {
    const it = mount("card-body", noCard, "false");
    put(it.editor, card());
    it.editor.setAttribute("editable", "true");
    return it;
  },
};
async function typed({ editor, heard }) {
  write(editor, " made-up");
  await settle();
  put(editor, card("Tea made-up"));
  write(editor, " more");
  assert.equal(editor.hasPendingChanges(), true);
  assert.equal(editor.flushPendingChanges(), true);
  await settle();
  return heard;
}
for (const [how, open] of Object.entries(WAYS)) {
  test(`card, ${how}: it sends what a card that was never locked sends`, async () => {
    const never = await typed(mount("card-body", card()));
    assert.deepEqual(texts(never), ["Tea made-up", "Tea made-up more"]);
    const it = open();
    assert.equal(it.editor._editor.isEditable, true);
    assert.deepEqual(it.heard, [], "opening sends nothing by itself");
    assert.deepEqual(await typed(it), never);
  });
  test(`card, ${how}: undo gives back the card's own words, never an empty card`, async () => {
    const { editor, heard } = open();
    write(editor, " made-up");
    await settle();
    while (editor._editor.can().undo()) editor._editor.commands.undo();
    await settle();
    assert.equal(shown(editor), "Tea");
    assert.ok(ops(heard).length > 0);
    assert.ok(texts(heard).every((text) => text.startsWith("Tea")), JSON.stringify(texts(heard)));
    while (editor._editor.can().redo()) editor._editor.commands.redo();
    assert.equal(shown(editor), "Tea made-up");
  });
}

test("card: opening takes no focus, and the caret follows the typing", () => {
  const { host, editor } = mount("card-body", noCard);
  const button = document.createElement("button");
  host.append(button);
  button.focus();
  put(editor, card());
  assert.equal(document.activeElement, button);
  write(editor, "!");
  assert.equal(shown(editor), "Tea!");
  assert.equal(editor._editor.state.selection.from, 5);
});

test("card: one that opens later has its format toolbar", () => {
  const { editor } = mount("card-body", noCard);
  put(editor, card());
  editor._editor.view.focus();
  assert.equal(editor._editor.view.hasFocus(), true, "the editor has the focus");
  editor._editor.commands.setTextSelection({ from: 1, to: 4 });
  assert.equal(editor._bubble?.isOpen(), true);
  editor._editor.commands.setTextSelection(1);
  assert.equal(editor._bubble.isOpen(), false);
});

test("card: read-only from the host stays closed and sends nothing", async () => {
  const { editor, heard } = mount("card-body", noCard, "false");
  for (const block of [card(), noCard, card()]) put(editor, block);
  assert.equal(editor._editor.isEditable, false);
  assert.equal(editor.flushPendingChanges(), false);
  await settle();
  assert.deepEqual(heard, []);
});

test("card: words on their way when the lock comes are sent once", async () => {
  const { editor, heard } = mount("card-body", card());
  write(editor, " made-up");
  put(editor, noCard);
  put(editor, card());
  await settle();
  await settle();
  assert.deepEqual(texts(heard), ["Tea made-up"]);
});

const keep = async () => {
  const it = mount("table", table());
  write(it.editor, " made-up");
  put(it.editor, other);
  await settle();
  assert.equal(it.editor._editor.isEditable, false);
  assert.equal(shown(it.editor), "TeaMilk made-up");
  assert.deepEqual(it.heard, [["bp-local-change", "t1"]], "neither sent nor called settled");
  assert.equal(it.editor.hasPendingChanges(), true);
  return it;
};
test("table: kept words count as pending through more versions that don't fit", async () => {
  const { editor, heard } = await keep();
  put(editor, table("/papers/water"));
  put(editor, noTable);
  await settle();
  assert.equal(shown(editor), "TeaMilk made-up");
  assert.equal(editor.flushPendingChanges(), false);
  assert.equal(editor.hasPendingChanges(), true);
  assert.equal(heard.length, 1);
});
test("table: \"Use latest\" ends it", async () => {
  const { editor, heard } = await keep();
  assert.equal(editor.resolveConflictWithServerBlock(structuredClone(other)), true);
  assert.equal(shown(editor), "TeaMilk");
  assert.equal(editor.hasPendingChanges(), false);
  await settle();
  assert.equal(editor.hasPendingChanges(), false);
  assert.equal(heard.length, 1);
});
test("table: a move keeps it; out of the page ends it", async () => {
  const { host, editor } = await keep();
  document.body.append(host);
  await tick();
  assert.equal(editor.hasPendingChanges(), true);
  editor.remove();
  await tick();
  assert.equal(editor.hasPendingChanges(), false);
  host.append(editor);
  assert.equal(editor.hasPendingChanges(), false);
});
test("table: a later version that fits sends the words once, with the caret where it was", async () => {
  const { editor, heard } = await keep();
  const { from } = editor._editor.state.selection;
  put(editor, table());
  assert.equal(editor._editor.isEditable, true);
  assert.equal(editor.hasPendingChanges(), true);
  await settle();
  await settle();
  assert.equal(shown(editor), "TeaMilk made-up");
  assert.equal(editor._editor.state.selection.from, from);
  assert.equal(ops(heard).length, 1);
  assert.deepEqual(ops(heard)[0].cells.map((cell) => cell.content[0].children[0].value), ["Milk made-up"]);
  assert.equal(editor.hasPendingChanges(), false);
});
test("table: a later version with the same words settles them, once", async () => {
  const { editor, heard } = await keep();
  put(editor, table("/papers/tea", "Milk made-up"));
  await settle();
  assert.deepEqual(heard.slice(1), [["bp-noop", "t1"]]);
  assert.equal(editor.hasPendingChanges(), false);
});
test("table: a version that fits is not answered while the host says read-only", async () => {
  const { editor, heard } = await keep();
  editor.setAttribute("editable", "false");
  put(editor, table());
  await settle();
  assert.equal(ops(heard).length, 0);
  assert.equal(editor.hasPendingChanges(), true);
  editor.setAttribute("editable", "true");
  await settle();
  assert.equal(ops(heard).length, 1);
  assert.equal(editor.hasPendingChanges(), false);
});

await run(cases);
