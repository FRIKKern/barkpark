// A paste is its own step to undo. A letter typed right after it is the next step: the first undo takes the letter,
// the second takes the paste. In every kind of text, and for every road a paste can take into the page.
// What was typed right BEFORE a paste is held by __paste_says_mounted.test.mjs.
// Run: node src/canvas/__paste_own_undo_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, paste, press, run, select, tick, type, window, words } from "./__mounted_canvas.mjs";

const cases = [];
const test = (name, check) => cases.push([name, check]);

const page = (canvas) => canvas._editor.getJSON();
const text = (canvas) => canvas._editor.state.doc.textContent;
const undo = (canvas) => press(canvas, "z", { code: "KeyZ", keyCode: 90, ctrlKey: true });
const redo = (canvas) => press(canvas, "Z", { code: "KeyZ", keyCode: 90, ctrlKey: true, shiftKey: true });

// The caret goes after "Start", so what is pasted and typed stands inside the text.
const PLACES = {
  paragraph: paragraph("b", "Start end"),
  heading: { id: "b", type: "heading", level: 2, text: "Start end" },
  "list item": { id: "b", type: "list", ordered: false, items: [{ content: words("Start end") }] },
  "table cell": { id: "b", type: "table", rows: [[words("Start end"), words("Other")]] },
};
function caretAfterStart(canvas) {
  let at = null;
  canvas._editor.state.doc.descendants((node, pos) => { if (node.isText && node.text.startsWith("Start")) at = pos + "Start".length; });
  assert.notEqual(at, null, "the words are in the page");
  select(canvas, at);
  assert.equal(canvas._editor.state.selection.$from.parent.textContent, "Start end", "the caret stands in them");
}

// What this editor itself puts on the clipboard for some words with a bold one among them.
async function ownCopy() {
  const from = await mount({}, [paragraph("c", "Some ", { type: "strong", children: words("lamp") }, " oil")]);
  select(from, 1, from._editor.state.doc.content.size - 1);
  const { dom, text: plain } = from._editor.view.serializeForClipboard(from._editor.state.selection.content());
  from.remove();
  assert.match(dom.innerHTML, /data-bp-fragment/, "it is stamped as the editor's own");
  return [dom.innerHTML, plain];
}
const KINDS = {
  "plain text": () => ["", " lamp oil"],
  "several plain lines": () => ["", "lamp\noil"],
  HTML: () => ["<b>lamp</b> and <i>oil</i>", "lamp and oil"],
  "the editor's own copy": ownCopy,
  Markdown: () => ["", "lamp [oil](https://example.com/oil)"],
};

/** Pastes, waits, types `letters`, and gives the page before, with the paste, and with the letters. */
async function pasteThenType(canvas, [html, plain], { wait = 0, letters = "x" } = {}) {
  const before = page(canvas);
  paste(canvas, html, plain);
  await tick(wait); // a key is always an event of its own, however fast it comes
  const pasted = page(canvas);
  assert.notDeepEqual(pasted, before, "the paste went in");
  type(canvas, letters);
  const typed = page(canvas);
  assert.notDeepEqual(typed, pasted, "the letter went in");
  return { before, pasted, typed };
}

for (const [place, block] of Object.entries(PLACES)) for (const [kind, clipboard] of Object.entries(KINDS)) {
  test(`${place}, ${kind}: undo takes the letter, then the paste, and redo brings them back one by one`, async () => {
    const copied = await clipboard();
    const canvas = await mount({}, [block]);
    caretAfterStart(canvas);
    const { before, pasted, typed } = await pasteThenType(canvas, copied);
    for (const [name, key, want] of [
      ["the first undo takes the letter alone", undo, pasted], ["the second takes the paste", undo, before],
      ["the first redo brings back the paste", redo, pasted], ["the second brings back the letter", redo, typed],
    ]) {
      assert.equal(key(canvas).prevented, true, `${name}: the editor took the key`);
      assert.deepEqual(page(canvas), want, name);
    }
  });
}

// The code in a code block stands in a text field of the browser's own, with its own undo, which jsdom does not have.
test("code block: a paste in it is left to the browser", async () => {
  const canvas = await mount({}, [{ id: "b", type: "code", value: "Start end", lang: "js" }]);
  const before = page(canvas);
  const event = new window.Event("paste", { bubbles: true, cancelable: true });
  Object.defineProperty(event, "clipboardData", { value: { types: ["text/plain"], files: [], getData: (kind) => (kind === "text/plain" ? "lamp" : "") } });
  canvas.querySelector("textarea.bp-canvas-code-area").dispatchEvent(event);
  await tick(20);
  assert.deepEqual([event.defaultPrevented, page(canvas), canvas.can("undo")], [false, before, false]);
});

for (const wait of [20, 50, 100, 200, 300]) test(`a letter ${wait} ms after the paste`, async () => {
  const canvas = await mount({}, [PLACES.paragraph]);
  caretAfterStart(canvas);
  await pasteThenType(canvas, ["", " lamp oil"], { wait });
  undo(canvas);
  assert.equal(text(canvas), "Start lamp oil end");
});

test("letters typed one after another after a paste are one step", async () => {
  const canvas = await mount({}, [PLACES.paragraph]);
  caretAfterStart(canvas);
  await pasteThenType(canvas, ["", " lamp oil"], { letters: " can" });
  assert.equal(text(canvas), "Start lamp oil can end");
  undo(canvas);
  assert.equal(text(canvas), "Start lamp oil end");
  undo(canvas);
  assert.equal(text(canvas), "Start end");
});

test("pasted over selected words: undo takes the letter, then brings the words back, selected", async () => {
  const canvas = await mount({}, [PLACES.paragraph]);
  select(canvas, 1, 6);
  await pasteThenType(canvas, ["", "Lamp"]);
  assert.equal(text(canvas), "Lampx end");
  undo(canvas);
  assert.equal(text(canvas), "Lamp end");
  undo(canvas);
  const { from, to } = canvas._editor.state.selection;
  assert.deepEqual([text(canvas), from, to], ["Start end", 1, 6]);
});

test("paste as plain text: undo takes the letter, then the paste", async () => {
  const canvas = await mount({}, [PLACES.paragraph]);
  caretAfterStart(canvas);
  Object.assign(canvas._editor.view.input, { shiftKey: true, lastKeyCode: 86 }); // Ctrl+Shift+V
  await pasteThenType(canvas, ["<b>other</b>", " **lamp**"]);
  undo(canvas);
  assert.equal(text(canvas), "Start **lamp** end");
  undo(canvas);
  assert.equal(text(canvas), "Start end");
});

test("text composed with an input method right after a paste is the next step", async () => {
  const canvas = await mount({}, [PLACES.paragraph]);
  caretAfterStart(canvas);
  paste(canvas, "", " lamp oil");
  await tick();
  const { view } = canvas._editor;
  for (const letter of ["n", "i"]) view.dispatch(view.state.tr.insertText(letter).setMeta("composition", 7));
  assert.equal(text(canvas), "Start lamp oilni end");
  undo(canvas);
  assert.equal(text(canvas), "Start lamp oil end");
  undo(canvas);
  assert.equal(text(canvas), "Start end");
});

test("a paste that puts in nothing leaves nothing to undo, and is not sent", async () => {
  const canvas = await mount({}, [PLACES.paragraph]);
  caretAfterStart(canvas);
  const sent = [];
  canvas.addEventListener("bp-canvas-ops", (event) => sent.push(event.detail.ops));
  paste(canvas, "<script>1</script>", "");
  await tick(20);
  assert.deepEqual([text(canvas), canvas.can("undo"), canvas.flushPendingChanges(), sent], ["Start end", false, false, []]);
});

test("a paste is sent once, and its end sends nothing more", async () => {
  const canvas = await mount({}, [PLACES.paragraph]);
  caretAfterStart(canvas);
  const sent = [];
  canvas.addEventListener("bp-canvas-ops", (event) => sent.push(event.detail.ops));
  paste(canvas, "", " lamp oil");
  assert.equal(canvas.flushPendingChanges(), true);
  await tick(400); // the editor's own pause before it sends has passed
  assert.deepEqual([sent.length, sent[0].length, canvas.flushPendingChanges()], [1, 1, false]);
});

await run(cases);
