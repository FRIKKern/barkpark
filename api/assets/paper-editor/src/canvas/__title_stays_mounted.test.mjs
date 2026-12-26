// __title_stays_mounted.test.mjs — a title, a label, a picture or the name under a quote is not lost by typing, by Backspace
// or Delete, or by the host's toolbar.
//
// They stand beside the block's text. "# " typed first in a callout, Backspace first in it, Delete at the end of the line
// above and Heading in the toolbar each kept the text only, without a word.
// Run: node src/canvas/__title_stays_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, paragraph, press, run, select, type, words } from "./__mounted_canvas.mjs";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const doc = (canvas) => canvas._editor.state.doc;
const caret = (canvas) => canvas._editor.state.selection;
const ids = (canvas) => doc(canvas).content.content.map((node) => node.attrs.bpId);
const lines = (canvas) => { const out = []; doc(canvas).descendants((node) => { if (node.isTextblock) out.push(node.textContent); }); return out; };
/** Puts the caret first in block `id`, or last. */
function put(canvas, id, last = false) {
  let at = null;
  doc(canvas).descendants((node, pos) => { if (node.attrs.bpId === id) at = last ? pos + node.nodeSize - 1 : pos + 1; });
  assert.notEqual(at, null, `"${id}" is on the page`);
  select(canvas, at);
}
const erase = (canvas, held) => press(canvas, "Backspace", { code: "Backspace", keyCode: 8, ...held });
const remove = (canvas, held) => press(canvas, "Delete", { code: "Delete", keyCode: 46, ...held });
function untouched(canvas, act, name) {
  const before = canvas._editor.state;
  const answer = act();
  assert.ok(doc(canvas).eq(before.doc), `${name} changed the page: ${doc(canvas)}`);
  assert.ok(caret(canvas).eq(before.selection), `${name} moved the caret`);
  assert.equal(canvas.can("undo"), false, "there is nothing to undo");
  return answer;
}

const HELD = {
  "a callout": (text) => ({ type: "callout", tone: "info", title: "Boats", content: words(text) }),
  "a note": (text) => ({ type: "note", label: "Harbour", lead: "Lead", text }),
  "a card": (text) => ({ type: "card", slots: { title: [{ id: "ct", type: "heading", level: 3, text: "Boats" }], body: [paragraph("cb", text)] } }),
  "a card with only a picture": (text) => ({ type: "card", slots: { media: [{ id: "cm", type: "image", src: "/boat.png", alt: "" }], body: [paragraph("cb", text)] } }),
  "a quote with a name": (text) => ({ type: "blockquote", content: words(text), cite: "Ada Example" }),
  "a pullquote with a name": (text) => ({ type: "pullquote", content: words(text), cite: "Ada Example" }),
};
const PLACES = {
  "on the page": (blocks) => blocks,
  "in a section": (blocks) => [{ id: "s", type: "section", title: "S", blocks }],
  "in a tab": (blocks) => [{ id: "s", type: "tabs", tabs: [{ id: "t", label: "S", blocks }] }],
};
for (const [name, make] of Object.entries(HELD)) for (const text of ["Body text", ""]) for (const [where, hold] of Object.entries(PLACES)) {
  const what = `${name}${text ? "" : " with an empty body"} ${where}`;
  const page = () => mount({}, hold([paragraph("a", "Above"), { id: "k", ...make(text) }, paragraph("z", "Below")]));

  test(`typed marks are letters in ${what}`, async () => {
    for (const mark of ["# ", "### ", "- ", "1. ", "> ", "[] ", "``` "]) {
      const canvas = await page();
      put(canvas, "k");
      const find = () => { let found; doc(canvas).descendants((node) => { if (node.attrs.bpId === "k") found = node; }); return found; };
      const was = find();
      type(canvas, mark);
      const now = find();
      assert.deepEqual([now?.type.name, now?.attrs, now?.textContent], [was.type.name, was.attrs, mark + text], mark);
      canvas.remove();
    }
  });
  test(`Backspace first in ${what}, and Delete at the end of the line above`, async () => {
    const canvas = await page();
    for (const held of [{}, { ctrlKey: true }, { altKey: true }, { shiftKey: true }]) {
      put(canvas, "k");
      assert.equal(untouched(canvas, () => erase(canvas, held), "Backspace").prevented, true);
    }
    for (const held of [{}, { ctrlKey: true }]) {
      put(canvas, "a", true);
      assert.equal(untouched(canvas, () => remove(canvas, held), "Delete").prevented, true);
    }
    if (text) return;
    put(canvas, "k");
    untouched(canvas, () => remove(canvas), "Delete in it");
    put(canvas, "z");
    untouched(canvas, () => erase(canvas), "Backspace first in the line below");
  });
  test(`the toolbar says no in ${what}`, async () => {
    const canvas = await page();
    put(canvas, "k");
    for (const style of ["normal", "h1", "h2", "h6", "blockquote"]) {
      // A quote is a quote already.
      if (style === "blockquote" && name === "a quote with a name" && where === "on the page") continue;
      assert.equal(canvas.can("setBlockStyle", { style }), false, style);
      assert.equal(untouched(canvas, () => canvas.setBlockStyle(style), style), false);
    }
    for (const kind of ["bullet", "number"]) untouched(canvas, () => canvas.toggleList(kind), kind);
  });
}
test("first on the page, a title with an empty body stays", async () => {
  const canvas = await mount({}, [{ id: "k", ...HELD["a callout"]("") }, paragraph("z", "Below")]);
  put(canvas, "k");
  untouched(canvas, () => erase(canvas), "Backspace");
});
test("the empty line above or below goes, and one undo brings it back with the caret", async () => {
  for (const [id, blocks, left] of [
    ["k", [paragraph("a", ""), { id: "k", ...HELD["a callout"]("Body text") }, paragraph("z", "Below")], ["k", "z"]],
    ["a", [{ id: "k", ...HELD["a callout"]("") }, paragraph("a", ""), paragraph("z", "Below")], ["k", "z"]],
  ]) {
    const canvas = await mount({}, blocks);
    put(canvas, id);
    const { doc: was, selection } = canvas._editor.state;
    erase(canvas);
    assert.deepEqual(ids(canvas), left);
    assert.equal(caret(canvas).$head.parent.attrs.bpId, "k", "the caret is in the callout");
    assert.equal(caret(canvas).$head.parent.attrs.title, "Boats");
    canvas.undo();
    assert.deepEqual(doc(canvas).toJSON(), was.toJSON());
    assert.equal(caret(canvas).head, selection.head, "the caret after the undo");
    canvas.remove();
  }
});
test("a picture or a code block beside the line is selected first, and the second press takes it", async () => {
  for (const block of [{ type: "image", src: "/boat.png", alt: "Boat" }, { type: "code", value: "one()" }]) for (const [id, act] of [["z", erase], ["a", remove]]) {
    const canvas = await mount({}, [paragraph("a", "Above"), { id: "k", ...block }, paragraph("z", "Below")]);
    put(canvas, id, id === "a");
    act(canvas);
    assert.deepEqual(ids(canvas), ["a", "k", "z"]);
    assert.equal(caret(canvas).node?.attrs.bpId, "k");
    act(canvas);
    assert.deepEqual(ids(canvas), ["a", "z"]);
    canvas.undo();
    assert.deepEqual(ids(canvas), ["a", "k", "z"]);
    canvas.remove();
  }
});

// ── as before ────────────────────────────────────────────────────────────────
test("an empty callout without a title goes, and so does a divider", async () => {
  for (const block of [{ type: "callout", tone: "info", content: [] }, { type: "divider" }]) {
    const canvas = await mount({}, [paragraph("a", "Above"), { id: "k", ...block }, paragraph("z", "Below")]);
    put(canvas, block.type === "divider" ? "z" : "k");
    erase(canvas);
    assert.deepEqual(ids(canvas), ["a", "z"]);
    canvas.remove();
  }
});
test("a plain line joins the callout above it, and plain lines join each other", async () => {
  for (const above of [HELD["a callout"]("Above"), paragraph("k", "Above"), { type: "heading", level: 2, content: words("Above") }]) {
    const canvas = await mount({}, [{ ...above, id: "k" }, paragraph("z", "Below")]);
    put(canvas, "z");
    erase(canvas);
    assert.deepEqual([ids(canvas), lines(canvas), doc(canvas).child(0).attrs.title ?? null], [["k"], ["AboveBelow"], above.title ?? null]);
    canvas.remove();
  }
});
test("a quote without a name still becomes text with Backspace", async () => {
  for (const kind of ["blockquote", "pullquote"]) {
    const canvas = await mount({}, [paragraph("a", "Above"), { id: "k", type: kind, content: words("Body text") }]);
    put(canvas, "k");
    erase(canvas);
    assert.deepEqual(lines(canvas), ["Above", "Body text"]);
    assert.equal(doc(canvas).child(1).type.name, "paragraph");
    canvas.remove();
  }
});
test("typed marks turn plain blocks, and Backspace takes the turn back, also below a title with an empty body", async () => {
  const canvas = await mount({}, [{ id: "k", ...HELD["a callout"]("") }, paragraph("z", "")]);
  put(canvas, "z");
  type(canvas, "# ");
  assert.equal(doc(canvas).child(1).type.name, "heading");
  erase(canvas);
  assert.deepEqual([doc(canvas).child(1).type.name, lines(canvas), doc(canvas).child(0).attrs.title], ["paragraph", ["", "# "], "Boats"]);
});
test("marks inside the line work in a callout", async () => {
  const canvas = await mount({}, [{ id: "k", ...HELD["a callout"]("") }]);
  put(canvas, "k");
  type(canvas, "**bold**");
  assert.equal(doc(canvas).child(0).textContent, "bold");
  assert.equal(doc(canvas).child(0).firstChild.marks[0].type.name, "bold");
});
test("several blocks that are selected and deleted go, titles and all", async () => {
  const canvas = await mount({}, [paragraph("a", "Above"), { id: "k", ...HELD["a callout"]("Body text") }, paragraph("z", "Below")]);
  put(canvas, "a");
  const from = caret(canvas).head + 2;
  put(canvas, "z");
  select(canvas, from, caret(canvas).head + 2);
  erase(canvas);
  assert.deepEqual(lines(canvas), ["Ablow"]);
});

await run(cases);
