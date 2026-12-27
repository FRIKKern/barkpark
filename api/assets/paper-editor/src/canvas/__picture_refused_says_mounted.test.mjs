// __picture_refused_says_mounted.test.mjs — a picture the page refuses is told of, and is not uploaded.
//
// A picture pasted or dropped above a block of the document template would move that block, so the page refuses it. It was
// gone without a word, and its file was sent all the same. Now one sentence says why, and nothing is sent.
// Run: node src/canvas/__picture_refused_says_mounted.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { Plugin } from "@tiptap/pm/state";
import { mount, paragraph, run, select, tick, type, window, words } from "./__mounted_canvas.mjs";

const NB = readFileSync(new URL("../../../../priv/portable_doc/goldens/i18n/paper-canvas.nb-NO.json", import.meta.url), "utf8");
const LOCKED = ["The picture was not added. A block below is part of the document template and cannot move.", "The pictures were not added. A block below is part of the document template and cannot move."];
const NOT_HERE = ["The picture was not added. It cannot be placed here.", "The pictures were not added. They cannot be placed here."];
const LEFT_OUT = "Left out: an image. Add it separately: drag the image file in, or insert the block from the menu.";
const FIXED = { ...paragraph("f", "Fixed"), locked: true };
const NEXT = [{}, [paragraph("p", "Here"), FIXED, paragraph("q", "Below")]];
const TAIL = [{ "data-locked-tail": "true" }, [paragraph("p", "Here")]];
const KITE = '<img src="https://example.com/kite.png" alt="A kite">';

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const end = (canvas, text) => { let at = null; doc(canvas).descendants((node, pos) => { if (node.isTextblock && node.textContent === text) at = pos + 1 + node.content.size; }); assert.notEqual(at, null, text); return at; };
const images = (canvas) => { let count = 0; doc(canvas).descendants((node) => { if (node.type.name === "bpImage") count += 1; }); return count; };
const notices = (canvas) => [...canvas.querySelectorAll("[data-bp-paste-notice]")].map((notice) => notice.textContent);
const files = (count) => ["kite", "gull"].slice(0, count).map((name) => new window.File([new Uint8Array([137, 80, 78, 71])], `${name}.png`, { type: "image/png" }));

let previews = 0;
let made = 0;
URL.createObjectURL = () => { previews += 1; return `blob:made-up-${made += 1}`; };
URL.revokeObjectURL = () => { previews -= 1; }; // those that are left

function send(canvas, kind, count, html) {
  const event = new window.Event(kind, { bubbles: true, cancelable: true });
  Object.defineProperty(event, kind === "paste" ? "clipboardData" : "dataTransfer", { value: { types: ["Files"], files: files(count), getData: (type) => (type === "text/html" ? html : "") } });
  canvas._editor.view.dom.dispatchEvent(event);
}
const WAYS = {
  pasted: async (canvas, at, count = 1, html = "") => { select(canvas, at); send(canvas, "paste", count, html); await tick(); },
  dropped: async (canvas, at, count = 1, html = "") => { canvas._editor.view.posAtCoords = () => ({ pos: at, inside: at }); send(canvas, "drop", count, html); await tick(); },
};
async function page([attributes, blocks]) {
  const canvas = await mount(attributes, blocks);
  canvas.sent = [];
  canvas.mediaUploader = (file) => new Promise(() => canvas.sent.push(file));
  previews = 0;
  return canvas;
}
// Nothing came in, nothing was sent, and the page says this and no more.
function refused(canvas, before, said) {
  assert.deepEqual(doc(canvas).toJSON(), before.toJSON());
  assert.deepEqual(notices(canvas), [said]);
  assert.deepEqual([canvas.sent.length, previews], [0, 0], "files sent, previews left");
}

for (const [way, put] of Object.entries(WAYS)) {
  test(`${way} above a locked block: one sentence says why, and nothing is sent`, async () => {
    for (const where of [NEXT, TAIL]) for (const count of [1, 2]) {
      const canvas = await page(where);
      const before = doc(canvas);
      await put(canvas, end(canvas, "Here"), count);
      refused(canvas, before, LOCKED[count - 1]);
      await tick(60);
      assert.deepEqual(notices(canvas), [LOCKED[count - 1]], "it stays");
      canvas.remove();
    }
  });
  test(`${way} above a locked block: the selection, the focus and what can be undone and redone stay`, async () => {
    const canvas = await page(NEXT);
    canvas._editor.view.focus();
    select(canvas, end(canvas, "Here"));
    const first = doc(canvas).toJSON();
    type(canvas, "x");
    const typed = doc(canvas).toJSON();
    canvas.undo();
    const at = end(canvas, "Here");
    await put(canvas, at);
    assert.equal(notices(canvas).length, 1);
    assert.deepEqual([canvas._editor.state.selection.from, canvas._editor.state.selection.to], [at, at]);
    assert.ok(canvas._editor.view.dom.contains(document.activeElement), "the focus is in the page");
    canvas.redo();
    assert.deepEqual(doc(canvas).toJSON(), typed);
    await put(canvas, end(canvas, "Herex"));
    canvas.undo();
    assert.deepEqual(doc(canvas).toJSON(), first, "one undo takes the letter, as before");
  });
  test(`${way} in a list above a locked block: refused too`, async () => {
    const canvas = await page([{}, [{ id: "l", type: "list", items: ["One", "Two"].map(words) }, FIXED]]);
    const before = doc(canvas);
    await put(canvas, end(canvas, "One"));
    refused(canvas, before, LOCKED[0]);
  });
  test(`${way}, a picture from a web page: only this sentence, not that it was left out`, async () => {
    const canvas = await page(NEXT);
    const before = doc(canvas);
    await put(canvas, end(canvas, "Here"), 1, KITE);
    refused(canvas, before, LOCKED[0]);
  });
  test(`${way} where something other than a lock refuses it: it cannot be placed here`, async () => {
    for (const count of [1, 2]) {
      const canvas = await page([{}, [paragraph("p", "Here")]]);
      canvas._editor.registerPlugin(new Plugin({ filterTransaction: (tr) => { let held = false; tr.doc.descendants((node) => { held ||= node.type.name === "bpImage"; }); return !held; } }));
      const before = doc(canvas);
      await put(canvas, end(canvas, "Here"), count);
      refused(canvas, before, NOT_HERE[count - 1]);
      canvas.remove();
    }
  });
  test(`${way} below the locked block, or where none is: taken and sent, without a word`, async () => {
    for (const [where, text] of [[NEXT, "Below"], [[{}, [paragraph("p", "Here")]], "Here"]]) {
      const canvas = await page(where);
      await put(canvas, end(canvas, text), 2);
      assert.deepEqual([images(canvas), canvas.sent.length, previews], [2, 2, 2]);
      assert.deepEqual(notices(canvas), []);
      canvas.remove();
    }
  });
}
const pictures = (rule) => new Plugin({ filterTransaction: (tr) => { let good = true; tr.doc.descendants((node) => { if (node.type.name === "bpImage" && !rule(node)) good = false; }); return good; } });
for (const [way, put] of Object.entries(WAYS)) test(`${way} where the page has a rule for pictures: it is asked with the picture as it goes in, preview and all`, async () => {
  const canvas = await page([{}, [paragraph("p", "Here")]]);
  canvas._editor.registerPlugin(pictures((node) => node.attrs.alt && node.attrs.uploading && node.attrs.previewUrl));
  await put(canvas, end(canvas, "Here"));
  const alts = [];
  doc(canvas).descendants((node) => { if (node.type.name === "bpImage") alts.push(node.attrs.alt); });
  assert.deepEqual([alts, canvas.sent.length, previews, notices(canvas)], [["kite"], 1, 1, []]);
});
test("refused for what an upload has: it says so, nothing is sent, and every preview is freed", async () => {
  for (const rule of [(node) => !node.attrs.uploading, (node) => !node.attrs.previewUrl]) for (const count of [1, 2]) {
    const canvas = await page([{}, [paragraph("p", "Here")]]);
    canvas._editor.registerPlugin(pictures(rule));
    const before = doc(canvas);
    await WAYS.pasted(canvas, end(canvas, "Here"), count);
    refused(canvas, before, NOT_HERE[count - 1]);
    canvas.remove();
  }
});
test("dropped with words and another picture: what else was lost is said too", async () => {
  for (const [html, more] of [[`<p>Two boats ${KITE}</p>`, "Some of the text was left out."], [KITE + KITE, LEFT_OUT], [`<p>Two boats ${KITE}${KITE}</p>`, `Some of the text was left out. ${LEFT_OUT}`]]) {
    const canvas = await page(NEXT);
    const before = doc(canvas);
    await WAYS.dropped(canvas, end(canvas, "Here"), 1, html);
    refused(canvas, before, `${LOCKED[0]} ${more}`);
    canvas.remove();
  }
});
const NO_PICTURES = "Pictures cannot be placed in this field.";
const FIELD = [{ "data-vocabulary": JSON.stringify({ styles: ["normal"], lists: [], marks: [], objects: [] }) }, [paragraph("p", "Here")]];
test("dropped in a field that takes no pictures: it says so", async () => {
  const canvas = await page(FIELD);
  const before = doc(canvas);
  await WAYS.dropped(canvas, end(canvas, "Here"));
  refused(canvas, before, NO_PICTURES);
});
test("in Norwegian", async () => {
  const norwegian = JSON.parse(NB);
  for (const english of [...LOCKED, ...NOT_HERE, NO_PICTURES]) assert.ok(norwegian[english] && norwegian[english] !== english, english);
  document.body.setAttribute("data-strings", NB);
  try {
    for (const count of [1, 2]) {
      const canvas = await page(NEXT);
      const before = doc(canvas);
      await WAYS.pasted(canvas, end(canvas, "Here"), count);
      refused(canvas, before, norwegian[LOCKED[count - 1]]);
      canvas.remove();
    }
    const canvas = await page(FIELD);
    const before = doc(canvas);
    await WAYS.dropped(canvas, end(canvas, "Here"));
    refused(canvas, before, norwegian[NO_PICTURES]);
  } finally {
    document.body.removeAttribute("data-strings");
  }
});

await run(cases);
