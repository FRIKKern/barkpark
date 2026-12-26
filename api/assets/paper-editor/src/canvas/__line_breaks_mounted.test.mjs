// Mounted: an old newline and the writer's own line break (../line-break.js) stay what they are, whatever is done
// beside them. The two are told apart in the editor's document: bpNewline and hardBreak.
import assert from "node:assert/strict";
import { mount, paste, press, run, select, tick, type, window } from "./__mounted_canvas.mjs";
import { turnTopLevelInto } from "./block-handle.js";
import { docToBlocks } from "./run-convert.js";

const t = (value, marks) => ({ type: "text", value, ...(marks ? { marks } : {}) });
const BR = t("\n", [{ type: "br" }]);
const OLD = [t("one\ntwo")];
const OWN = [t("one"), BR, t("two")];
const p = (id, content) => ({ id, type: "paragraph", content });
const MADE = { old: "bpNewline", own: "hardBreak" };
const BOTH = Object.entries({ old: OLD, own: OWN });
const breaks = (canvas) => { const out = []; canvas._editor.state.doc.descendants((node) => { if (["bpNewline", "hardBreak"].includes(node.type.name)) out.push(node.type.name); }); return out; };
const saved = (canvas) => docToBlocks(canvas._editor.getJSON());
const words = (canvas) => canvas._editor.state.doc.textBetween(0, canvas._editor.state.doc.content.size, "|", (leaf) => (/Newline|Break/.test(leaf.type.name) ? "/" : "?"));
const marked = (canvas) => (JSON.stringify(saved(canvas)).match(/"type":"br"/g) ?? []).length;
const tests = [];
const test = (name, check) => tests.push([name, check]);
const copy = (canvas, from, to) => { select(canvas, from, to); const { view } = canvas._editor; const { dom, text } = view.serializeForClipboard(view.state.selection.content()); return { html: dom.innerHTML, text }; };

// The browser writes the letter in the page, and ProseMirror reads the block back from there.
async function typedInPage(canvas, find, put) {
  const walker = document.createTreeWalker(canvas._editor.view.dom, 4);
  let node = walker.nextNode();
  while (node && !node.data.includes(find)) node = walker.nextNode();
  assert.ok(node, `the page shows ${find}`);
  node.data = node.data.replace(find, put);
  canvas._editor.view.domObserver.flush();
  await tick(5);
}

for (const [name, content] of BOTH) {
  const own = name === "own" ? 1 : 0;
  const kept = (canvas, count = 1) => {
    assert.deepEqual(breaks(canvas), Array(count).fill(MADE[name]));
    assert.equal(marked(canvas), own * count, "saved as what it is");
  };
  test(`${name}: it opens with nothing to save, and looks like a line break`, async () => {
    const canvas = await mount({}, [p("p-1", content)]);
    kept(canvas);
    assert.equal(canvas.querySelectorAll("p br:not(.ProseMirror-trailingBreak)").length, 1);
    assert.equal(canvas.flushPendingChanges(), false);
    assert.deepEqual(saved(canvas), [p("p-1", content)]);
  });
  test(`${name}: typing on either side of it, in the page and by key`, async () => {
    const canvas = await mount({}, [p("p-1", content)]);
    await typedInPage(canvas, "two", "two!");
    await typedInPage(canvas, "one", "on1e");
    select(canvas, 5);
    type(canvas, "x");
    assert.equal(words(canvas), "on1ex/two!");
    kept(canvas);
  });
  test(`${name}: one caret stop, and a comment over it keeps its place and its words`, async () => {
    const canvas = await mount({}, [p("p-1", content)]);
    assert.equal(canvas._editor.state.doc.firstChild.content.size, 7);
    canvas.setCommentRanges([{ id: "c", anchor: { blockId: "p-1", offset: 1 }, head: { blockId: "p-1", offset: 6 } }]);
    const [range] = canvas.commentRanges();
    assert.deepEqual([range.anchor.offset, range.head.offset, range.text], [1, 6, "ne\ntw"]);
  });
  test(`${name}: every kind of block it is turned into, and back by undo`, async () => {
    for (const kind of ["h1", "h3", "bullet", "ordered", "task", "quote"]) {
      const canvas = await mount({}, [p("p-1", content)]);
      turnTopLevelInto(canvas._editor, 0, kind);
      assert.notEqual(canvas._editor.state.doc.firstChild.type.name, "paragraph", kind);
      assert.equal(words(canvas).replaceAll("|", ""), "one/two", kind);
      kept(canvas);
      turnTopLevelInto(canvas._editor, 0, "paragraph");
      kept(canvas);
      canvas.undo();
      canvas.undo();
      kept(canvas);
      canvas.redo();
      kept(canvas);
      canvas.remove();
    }
  });
  test(`${name}: copied and pasted, cut and pasted, dragged`, async () => {
    const canvas = await mount({}, [p("p-1", content), p("p-2", [t("End")])]);
    const clip = copy(canvas, 1, 8);
    assert.equal(clip.text, "one\ntwo", "as plain text it is a newline");
    select(canvas, canvas._editor.state.doc.content.size - 1);
    paste(canvas, clip.html, clip.text);
    await tick(5);
    kept(canvas, 2);
    const cut = copy(canvas, 1, 8);
    canvas._editor.commands.deleteSelection();
    kept(canvas);
    paste(canvas, cut.html, cut.text);
    await tick(5);
    kept(canvas, 2);
    canvas.undo();
    kept(canvas, breaks(canvas).length); // how much one undo takes is the history's to say
    canvas.redo();
    kept(canvas, 2);
    const { view } = canvas._editor;
    select(canvas, 1, 8);
    view.dragging = { slice: view.state.selection.content(), move: true };
    view.posAtCoords = () => ({ pos: view.state.doc.content.size - 1, inside: view.state.doc.content.size - 1 });
    const drop = new window.Event("drop", { bubbles: true, cancelable: true });
    Object.assign(drop, { clientX: 1, clientY: 1, dataTransfer: { types: [], files: [], getData: () => "" } });
    view.dom.dispatchEvent(drop);
    await tick(5);
    kept(canvas, 2);
  });
  test(`${name}: only the words around it, as HTML without the exact copy`, async () => {
    const canvas = await mount({}, [p("p-1", content), p("p-2", [t("End")])]);
    const clip = copy(canvas, 2, 7);
    select(canvas, canvas._editor.state.doc.content.size - 1);
    paste(canvas, clip.html.replace(/ data-bp-fragment="[^"]*"/, ""), clip.text);
    await tick(5);
    kept(canvas, 2);
  });
  test(`${name}: split at it, joined again, and undone`, async () => {
    const canvas = await mount({}, [p("p-1", content)]);
    select(canvas, 5);
    press(canvas, "Enter", { keyCode: 13 });
    assert.equal(words(canvas), "one/|two");
    kept(canvas);
    press(canvas, "Backspace", { keyCode: 8 });
    kept(canvas);
    canvas.undo();
    kept(canvas);
  });
  test(`${name}: joined, pasted, dropped or turned into an eyebrow or a byline, no two words are glued`, async () => {
    for (const role of [{ id: "r", type: "eyebrow", text: "Top" }, { id: "r", type: "byline", items: ["Ada", "Lin"] }]) {
      const shown = role.text ?? role.items.join(" · ");
      const first = (canvas) => { const [{ text, items }] = saved(canvas); return text ?? items.join(" · "); };
      const two = async () => { const canvas = await mount({}, [role, p("p-1", content)]); return { canvas, end: canvas._editor.state.doc.firstChild.nodeSize - 1 }; };
      const joined = await two();
      select(joined.canvas, joined.end + 2);
      press(joined.canvas, "Backspace", { keyCode: 8 });
      assert.equal(first(joined.canvas), `${shown}one\ntwo`, `${role.type}, joined`);
      joined.canvas.undo();
      assert.equal(first(joined.canvas), shown);
      kept(joined.canvas);
      const pasted = await two();
      const clip = copy(pasted.canvas, pasted.end + 2, pasted.end + 9);
      select(pasted.canvas, pasted.end);
      paste(pasted.canvas, clip.html, clip.text);
      await tick(5);
      assert.equal(first(pasted.canvas), `${shown}one\ntwo`, `${role.type}, pasted`);
      const dropped = await two();
      const { view } = dropped.canvas._editor;
      select(dropped.canvas, dropped.end + 2, dropped.end + 9);
      view.dragging = { slice: view.state.selection.content(), move: true };
      view.posAtCoords = () => ({ pos: dropped.end, inside: 0 });
      const drop = new window.Event("drop", { bubbles: true, cancelable: true });
      Object.assign(drop, { clientX: 1, clientY: 1, dataTransfer: { types: [], files: [], getData: () => "" } });
      view.dom.dispatchEvent(drop);
      await tick(5);
      assert.equal(first(dropped.canvas), `${shown}one\ntwo`, `${role.type}, dropped`);
      const turned = await mount({}, [p("p-1", content)]);
      turned._editor.commands.setNode(role.type, { bpType: role.type });
      assert.equal(first(turned), "one\ntwo", `${role.type}, turned`);
      for (const canvas of [joined.canvas, pasted.canvas, dropped.canvas, turned]) canvas.remove();
    }
  });
  test(`${name}: in a quote, a callout and a table cell the paper can be edited`, async () => {
    for (const block of [{ id: "b", type: "blockquote", content }, { id: "b", type: "callout", tone: "info", content }, { id: "b", type: "table", rows: [[content]] }]) {
      const canvas = await mount({}, [block, p("p-2", [t("End")])]);
      await typedInPage(canvas, "End", "End!");
      await typedInPage(canvas, "two", "two!");
      assert.match(words(canvas), /one\/two!.*End!/s, block.type);
      assert.equal(canvas.querySelector("[data-bp-text-boundary]"), null);
      kept(canvas);
      canvas.remove();
    }
  });
}

test("Shift+Enter is saved as a plain newline, and when the paper is opened again it looks the same", async () => {
  const canvas = await mount({}, [p("p-1", [t("onetwo")])]);
  select(canvas, 4);
  press(canvas, "Enter", { keyCode: 13, shiftKey: true });
  assert.deepEqual(breaks(canvas), ["hardBreak"]);
  canvas.flushPendingChanges();
  const [stored] = saved(canvas);
  assert.equal(stored.content.map(({ value }) => value).join(""), "one\ntwo");
  assert.equal(marked(canvas), 0);
  const shown = canvas.querySelector("p").querySelectorAll("br:not(.ProseMirror-trailingBreak)").length;
  const again = await mount({}, [stored]);
  assert.deepEqual(breaks(again), ["bpNewline"]);
  assert.equal(again.querySelector("p").querySelectorAll("br:not(.ProseMirror-trailingBreak)").length, shown);
  assert.equal(again.flushPendingChanges(), false);
});
test("a link over an old newline is one link", async () => {
  const canvas = await mount({}, [p("p-1", [{ type: "link", href: "https://example.com/a", children: OLD }])]);
  select(canvas, 2);
  canvas._editor.chain().extendMarkRange("link").unsetLink().run();
  assert.deepEqual(saved(canvas), [p("p-1", OLD)]);
});

test("an eyebrow and a byline with an old newline open with nothing to save, and keep it when typed in", async () => {
  const blocks = [{ id: "e", type: "eyebrow", text: "one\ntwo" }, { id: "b", type: "byline", items: ["Ada\nBerg", "Lin"] }];
  const canvas = await mount({}, blocks);
  assert.equal(canvas.flushPendingChanges(), false);
  assert.deepEqual(saved(canvas), blocks);
  await typedInPage(canvas, "two", "two!");
  await typedInPage(canvas, "Berg", "Berg!");
  assert.deepEqual(saved(canvas), [{ ...blocks[0], text: "one\ntwo!" }, { ...blocks[1], items: ["Ada\nBerg!", "Lin"] }]);
});
test("a break made with Shift+Enter is not joined into an eyebrow without its place: the edit is refused in words", async () => {
  const canvas = await mount({}, [{ id: "e", type: "eyebrow", text: "Top" }, p("p-1", [t("onetwo")])]);
  select(canvas, 9);
  press(canvas, "Enter", { keyCode: 13, shiftKey: true });
  const before = words(canvas);
  assert.equal(before, "Top|one/two");
  select(canvas, 6);
  press(canvas, "Backspace", { keyCode: 8 });
  assert.equal(words(canvas), before);
  assert.ok(canvas.querySelector("[data-bp-text-boundary]"));
});
test("a copy that ends in an old newline keeps it, in the one-block editor and from there to the paper", async () => {
  await import("../index.js");
  const host = document.createElement("bp-paper-editor");
  host.block = p("p-1", [t("one\n")]);
  document.body.append(host);
  await tick(5);
  const clip = copy(host, 1, 5);
  assert.equal(clip.text, "one\n");
  select(host, 1);
  paste(host, clip.html, clip.text);
  await tick(5);
  assert.equal(host._editor.state.doc.textContent, "one\none\n");
  const canvas = await mount({}, [p("p-2", [t("End")])]);
  select(canvas, 1);
  paste(canvas, clip.html, clip.text);
  await tick(5);
  assert.equal(words(canvas), "one/End");
  host.remove();
});

await run(tests);
