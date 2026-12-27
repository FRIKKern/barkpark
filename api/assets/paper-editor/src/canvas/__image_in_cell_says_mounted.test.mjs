// __image_in_cell_says_mounted.test.mjs — a picture pasted or dropped in a table's cell says where it went.
//
// A cell holds a line of text, so the picture is put below the table, which may be off the screen: it looked as if the
// paste did nothing. The picture lands where it did, and the cell, the caret and the focus are left alone.
// Run: node src/canvas/__image_in_cell_says_mounted.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { mount, paragraph, run, select, tick, type, window, words } from "./__mounted_canvas.mjs";

const NB = readFileSync(new URL("../../../../priv/portable_doc/goldens/i18n/paper-canvas.nb-NO.json", import.meta.url), "utf8");
const ONE = "A cell holds only text, so the picture is below the table.";
const MORE = "A cell holds only text, so the pictures are below the table.";
const TABLE = { id: "t", type: "table", head: ["Ship", "Port"].map(words), rows: [["a1", "b1"], ["a2", "b2"]].map((row) => row.map(words)) };

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const kinds = (canvas) => doc(canvas).content.content.map((node) => node.type.name).join(" ");
const end = (canvas, text) => { let at = null; doc(canvas).descendants((node, pos) => { if (node.isTextblock && node.textContent === text) at = pos + 1 + node.content.size; }); assert.notEqual(at, null, text); return at; };
const image = (canvas) => { let found = null; doc(canvas).descendants((node) => { if (node.type.name === "bpImage") found ??= node; }); return found; };
const notices = (canvas) => [...canvas.querySelectorAll("[data-bp-paste-notice]")].map((notice) => notice.textContent);
const files = (count) => ["kite", "gull"].slice(0, count).map((name) => new window.File([new Uint8Array([137, 80, 78, 71])], `${name}.png`, { type: "image/png" }));

function send(canvas, kind, count) {
  const event = new window.Event(kind, { bubbles: true, cancelable: true });
  Object.defineProperty(event, kind === "paste" ? "clipboardData" : "dataTransfer", { value: { types: ["Files"], files: files(count), getData: () => "" } });
  canvas._editor.view.dom.dispatchEvent(event);
}
const WAYS = {
  pasted: async (canvas, at, count = 1) => { select(canvas, at); send(canvas, "paste", count); await tick(); },
  dropped: async (canvas, at, count = 1) => { canvas._editor.view.posAtCoords = () => ({ pos: at, inside: at }); send(canvas, "drop", count); await tick(); },
};
async function page() {
  const canvas = await mount({}, [paragraph("p", "Above"), TABLE, paragraph("q", "Below")]);
  canvas.sent = [];
  canvas.mediaUploader = (file) => new Promise((resolve, reject) => canvas.sent.push({ file, resolve, reject }));
  return canvas;
}

for (const [way, put] of Object.entries(WAYS)) {
  test(`${way} in a cell: one sentence, for one picture and for two`, async () => {
    for (const cell of ["Ship", "a1", "b2"]) for (const [count, want] of [[1, ONE], [2, MORE]]) {
      const canvas = await page();
      await put(canvas, end(canvas, cell), count);
      assert.deepEqual(notices(canvas), [want], cell);
      assert.equal(kinds(canvas), `paragraph bpTable ${"bpImage ".repeat(count)}paragraph`, "right below the table");
      await tick(60);
      assert.deepEqual(notices(canvas), [want], "it stays");
      canvas.remove();
    }
  });
  test(`${way} in a cell: the caret and the focus stay, writing goes on, and one undo takes only the pictures`, async () => {
    const canvas = await page();
    canvas._editor.view.focus();
    select(canvas, end(canvas, "a1"));
    type(canvas, "x");
    const typed = doc(canvas);
    const caret = end(canvas, "a1x");
    await put(canvas, caret, 2);
    assert.equal(canvas._editor.state.selection.head, caret);
    assert.ok(canvas._editor.view.dom.contains(document.activeElement), "the focus is in the page");
    canvas.undo();
    assert.deepEqual(doc(canvas).toJSON(), typed.toJSON());
    await put(canvas, caret);
    type(canvas, "y");
    assert.equal(end(canvas, "a1xy"), caret + 1);
    assert.deepEqual(notices(canvas), [], "it goes when the person writes on");
    assert.ok(image(canvas), "the picture does not");
  });
  test(`${way} in a cell: uploads as before, and a failure is said in the same notice`, async () => {
    let canvas = await page();
    await put(canvas, end(canvas, "a1"));
    canvas.sent[0].resolve({ src: "/media/kite.png" });
    await tick(10);
    assert.equal(image(canvas).attrs.src, "/media/kite.png");
    assert.deepEqual(notices(canvas), [ONE]);
    canvas.remove();
    canvas = await page();
    await put(canvas, end(canvas, "a1"));
    canvas.sent[0].reject(new Error("the network is down"));
    await tick(10);
    assert.equal(image(canvas).attrs.uploadError, "the network is down");
    assert.deepEqual(notices(canvas), [`${ONE} Upload failed: the network is down`]);
  });
}
test("dropped in a cell together with words: it says both where the picture is and that the words are not there", async () => {
  const canvas = await page();
  const at = end(canvas, "a1");
  canvas._editor.view.posAtCoords = () => ({ pos: at, inside: at });
  const event = new window.Event("drop", { bubbles: true, cancelable: true });
  Object.defineProperty(event, "dataTransfer", { value: { types: ["Files"], files: files(1), getData: (kind) => (kind === "text/html" ? "<p>Two boats</p>" : "") } });
  canvas._editor.view.dom.dispatchEvent(event);
  await tick(60);
  assert.ok(image(canvas));
  assert.deepEqual(notices(canvas), [`${ONE} Some of the text was left out.`]);
});
test("in Norwegian", async () => {
  document.body.setAttribute("data-strings", NB);
  try {
    for (const [count, english] of [[1, ONE], [2, MORE]]) {
      const canvas = await page();
      await WAYS.pasted(canvas, end(canvas, "a1"), count);
      assert.deepEqual(notices(canvas), [JSON.parse(NB)[english]]);
      assert.notEqual(notices(canvas)[0], english);
      canvas.remove();
    }
  } finally {
    document.body.removeAttribute("data-strings");
  }
});
test("nothing is said where the picture lands at the caret, or is dropped between blocks", async () => {
  for (const [way, where] of [["pasted", (canvas) => end(canvas, "Above")], ["dropped", (canvas) => end(canvas, "Below")], ["dropped", (canvas) => doc(canvas).child(0).nodeSize]]) {
    const canvas = await page();
    await WAYS[way](canvas, where(canvas));
    assert.ok(image(canvas));
    assert.deepEqual(notices(canvas), []);
    canvas.remove();
  }
});

await run(cases);
