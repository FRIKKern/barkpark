// __picture_in_list_mounted.test.mjs — a picture pasted or dropped in a list lands right after the item, not below the
// whole list, where it may be off the screen. The list goes on below it.
//
//   [x] Milk|           [x] Milk|
//   [ ] Bread     ─►    (the picture)
//                       [ ] Bread
//
// Run: node src/canvas/__picture_in_list_mounted.test.mjs
import assert from "node:assert/strict";
import { NodeSelection } from "@tiptap/pm/state";
import { mount, paragraph, press, run, select, tick, type, window, words } from "./__mounted_canvas.mjs";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const item = (value, ...children) => ({ content: words(value), ...(children.length ? { children } : {}) });
const KINDS = {
  checklist: (id, ...items) => ({ ...(id ? { id } : {}), type: "list", ordered: false, task: true, items: items.map((each, at) => ({ checked: at % 2 === 0, ...each })) }),
  bulleted: (id, ...items) => ({ ...(id ? { id } : {}), type: "list", ordered: false, items }),
  numbered: (id, ...items) => ({ ...(id ? { id } : {}), type: "list", ordered: true, items }),
};
const THREE = (list) => list("list", item("Milk"), { content: [{ type: "text", value: "Rye " }, { type: "strong", children: words("bread") }] }, item("Tea"));

// The live document in one line: `Above | ([x]Milk) | <bpImage> | ([ ]Tea) | Below`. A numbered list shows its first number.
function show(node) {
  const kids = [];
  node.forEach((child) => kids.push(show(child)));
  const name = node.type.name;
  if (node.isText) return node.text;
  if (name === "doc") return kids.join(" | ");
  if (name === "paragraph") return kids.join("");
  if (name === "taskItem") return `[${node.attrs.checked ? "x" : " "}]${kids.join(" ")}`;
  if (name === "listItem") return `-${kids.join(" ")}`;
  if (/List$/.test(name)) return `${name === "orderedList" ? node.attrs.start ?? 1 : ""}(${kids.join(", ")})`;
  return `<${name}${kids.length ? ` ${kids.join(" ")}` : ""}>`;
}
const doc = (canvas) => canvas._editor.state.doc;
const shown = (canvas) => show(doc(canvas));
const end = (canvas, text) => { let at = null; doc(canvas).descendants((node, pos) => { if (at == null && node.isTextblock && node.textContent === text) at = pos + 1 + node.content.size; }); assert.notEqual(at, null, text); return at; };
const caret = (canvas) => { const { $head } = canvas._editor.state.selection; return `${$head.parent.textContent}@${$head.parentOffset}`; };
const alts = (canvas) => { const out = []; doc(canvas).descendants((node) => { if (node.type.name === "bpImage") out.push(node.attrs.alt); }); return out; };

async function page(...blocks) {
  const canvas = await mount({}, [paragraph("above", "Above"), ...blocks, paragraph("below", "Below")]);
  canvas.sent = [];
  canvas.mediaUploader = (file) => new Promise((resolve, reject) => canvas.sent.push({ file, resolve, reject }));
  canvas._editor.view.focus();
  return canvas;
}
function send(canvas, kind, count) {
  const files = ["kite", "gull"].slice(0, count).map((name) => new window.File([new Uint8Array([137, 80, 78, 71])], `${name}.png`, { type: "image/png" }));
  const event = new window.Event(kind, { bubbles: true, cancelable: true });
  Object.defineProperty(event, kind === "paste" ? "clipboardData" : "dataTransfer", { value: { types: ["Files"], files, getData: () => "" } });
  canvas._editor.view.dom.dispatchEvent(event);
}
const WAYS = {
  pasted: async (canvas, at, count = 1) => { select(canvas, at); send(canvas, "paste", count); await tick(); },
  dropped: async (canvas, at, count = 1) => { canvas._editor.view.posAtCoords = () => ({ pos: at, inside: at }); send(canvas, "drop", count); await tick(); },
};
// The two parts keep their list kind and each item's tick.
function part(list, start, ...items) {
  const mark = (i) => list === KINDS.checklist ? ((start + i) % 2 ? "[ ]" : "[x]") : "-";
  return (list === KINDS.numbered ? "1" : "") + "(" + items.map((text, i) => mark(i) + text).join(", ") + ")";
}

for (const [way, put] of Object.entries(WAYS)) {
  test(`${way}: right after the item, first, middle and last, one picture and two`, async () => {
    for (const [kind, list] of Object.entries(KINDS)) for (const text of ["Milk", "Rye bread", "Tea"]) {
      const items = ["Milk", "Rye bread", "Tea"];
      const cut = items.indexOf(text) + 1;
      const want = ["Above", part(list, 0, ...items.slice(0, cut)), "<bpImage>",
        cut < items.length && part(list, cut, ...items.slice(cut)), "Below"].filter(Boolean).join(" | ");
      for (const count of [1, 2]) {
        const canvas = await page(THREE(list));
        await put(canvas, end(canvas, text), count);
        assert.equal(shown(canvas), want.replace("<bpImage>", Array(count).fill("<bpImage>").join(" | ")), `${kind}, ${text}`);
        assert.deepEqual(alts(canvas), ["kite", "gull"].slice(0, count), "in the order they came");
        canvas.remove();
      }
      if (text === "Tea") assert.match(want, /Tea\) \| <bpImage> \| Below$/, "the last item: nothing is split");
    }
  });

  test(`${way}: on an indented item, and on an item with others below it`, async () => {
    for (const outer of Object.values(KINDS)) for (const inner of Object.values(KINDS)) {
      const blocks = [outer("list", item("Shop", inner(null, item("Milk"), item("Tea"))), item("Post"))];
      const canvas = await page(...blocks);
      await put(canvas, end(canvas, "Milk"));
      assert.equal(shown(canvas), ["Above", part(outer, 0, "Shop " + part(inner, 0, "Milk")), "<bpImage>",
        part(inner, 1, "Tea"), part(outer, 1, "Post"), "Below"].join(" | "));
      assert.match(shown(canvas), /Shop .*Milk\)\) \| <bpImage> \| .*Tea.*Post/);
      canvas.remove();
      const whole = await page(...blocks);
      await put(whole, end(whole, "Shop"));
      assert.match(shown(whole), /Shop .*Milk, .*Tea\)\) \| <bpImage> \| .*Post/, "an item keeps those below it");
      whole.remove();
    }
  });

  test(`${way}: every word, mark and tick is stored, and every block has an id of its own`, async () => {
    for (const [kind, list] of Object.entries(KINDS)) {
      const canvas = await page(THREE(list));
      const before = structuredClone(canvas.blocks[1]);
      await put(canvas, end(canvas, "Milk"), 2);
      for (const { resolve, file } of canvas.sent) resolve({ src: `/media/${file.name}` });
      await tick(10);
      canvas.flushPendingChanges();
      await tick(10);
      const { blocks } = canvas;
      assert.deepEqual(blocks.map((block) => block.type), ["paragraph", "list", "image", "image", "list", "paragraph"], kind);
      assert.deepEqual([blocks[2].src, blocks[3].src], ["/media/kite.png", "/media/gull.png"]);
      assert.deepEqual([...blocks[1].items, ...blocks[4].items], before.items);
      assert.equal(blocks[1].id, "list", "the items above keep the id");
      assert.equal(new Set(blocks.map((block) => block.id)).size, 6, blocks.map((block) => block.id).join(" "));
      canvas.remove();
    }
  });

  test(`${way}: the person writes on in the item, and one undo gives the list back as one`, async () => {
    for (const list of Object.values(KINDS)) {
      const canvas = await page(THREE(list));
      const at = end(canvas, "Milk") - 2;
      select(canvas, at);
      const before = doc(canvas);
      await put(canvas, at, 2);
      assert.match(shown(canvas), /Milk\) \| <bpImage> \| <bpImage> \| .*Tea/, "the list is in two");
      assert.equal(caret(canvas), "Milk@2");
      assert.ok(canvas._editor.view.dom.contains(document.activeElement), "the focus is in the page");
      canvas.undo();
      assert.deepEqual(doc(canvas).toJSON(), before.toJSON());
      assert.equal(caret(canvas), "Milk@2");
      await put(canvas, at);
      type(canvas, "xy");
      assert.equal(caret(canvas), "Mixylk@4");
      canvas.remove();
    }
  });

  test(`${way}: a list that may not be split stays whole, with the picture below it`, async () => {
    for (const list of Object.values(KINDS)) {
      const canvas = await page({ ...THREE(list), locked: true });
      const whole = shown(canvas);
      await put(canvas, end(canvas, "Milk"));
      assert.equal(shown(canvas), whole.replace(" | Below", " | <bpImage> | Below"));
      assert.equal(canvas.querySelector("[data-bp-text-boundary]"), null, "and nothing is refused aloud");
      canvas.remove();
    }
  });
}

test("dropped in another item than the caret's: the caret stays in its own", async () => {
  const canvas = await page(THREE(KINDS.checklist));
  select(canvas, end(canvas, "Tea"));
  await WAYS.dropped(canvas, end(canvas, "Milk"));
  assert.equal(caret(canvas), "Tea@3");
  type(canvas, "x");
  assert.equal(shown(canvas), "Above | ([x]Milk) | <bpImage> | ([ ]Rye bread, [x]Teax) | Below");
});

test("with a whole block selected the picture lands right after it, and the block stays", async () => {
  for (const block of [{ id: "b", type: "divider" }, { id: "b", type: "code", code: "x = 1" }, { id: "b", type: "image", src: "/media/sea.png", alt: "Sea" }]) {
    const canvas = await page(block);
    const before = shown(canvas);
    const { view, state } = canvas._editor;
    view.dispatch(state.tr.setSelection(NodeSelection.create(state.doc, state.doc.child(0).nodeSize)));
    send(canvas, "paste", 1);
    await tick();
    assert.equal(shown(canvas), before.replace(" | Below", " | <bpImage> | Below"), block.type);
    canvas.remove();
  }
});

const DIVIDER = { id: "b", type: "divider" };
const CODE = { id: "b", type: "code", code: "x = 1" };
const SEA = { id: "b", type: "image", src: "/media/sea.png", alt: "Sea" };
const pick = (canvas) => { const { view, state } = canvas._editor; view.dispatch(state.tr.setSelection(NodeSelection.create(state.doc, state.doc.child(0).nodeSize))); };
// What the canvas itself puts on the clipboard for one block.
async function copyOf(block) {
  const from = await page(block);
  pick(from);
  const { view, state } = from._editor;
  const { dom } = view.serializeForClipboard(state.selection.content());
  from.remove();
  assert.match(dom.innerHTML, /data-bp-fragment/);
  return dom.innerHTML;
}
// Pastes on the selected block, and gives the page before and after.
async function onSelected(block, { html = "", text = "", file = false, attributes = {}, shift = false }) {
  const canvas = await page(block);
  for (const [name, value] of Object.entries(attributes)) canvas.setAttribute(name, value);
  pick(canvas);
  const before = shown(canvas);
  const files = file ? [new window.File([new Uint8Array([137, 80, 78, 71])], "kite.png", { type: "image/png" })] : [];
  const event = new window.Event("paste", { bubbles: true, cancelable: true });
  Object.defineProperty(event, "clipboardData", { value: { types: [], files, getData: (kind) => (kind === "text/html" ? html : kind === "text/plain" ? text : "") } });
  const { view } = canvas._editor;
  if (shift) press(canvas, "V", { code: "KeyV", keyCode: 86, shiftKey: true, ctrlKey: true });
  view.dom.dispatchEvent(event);
  await tick();
  const result = { before, after: shown(canvas), alts: alts(canvas), sent: canvas.sent.length, first: doc(canvas).child(1).attrs.bpId };
  canvas.remove();
  return result;
}
const OWN = { id: "own", type: "image", src: "/media/hill.png", alt: "Hill" };

for (const block of [DIVIDER, CODE, SEA]) {
  const kept = block.type === "image" ? ["Sea"] : [];

  test(`a selected ${block.type}, our own copy and a picture file: the copy lands after it, and the block stays`, async () => {
    const { before, after, alts: there, sent, first } = await onSelected(block, { html: await copyOf(OWN), file: true });
    assert.equal(after, before.replace(" | Below", " | <bpImage> | Below"));
    assert.deepEqual([there, sent, first], [[...kept, "Hill"], 0, "b"]);
  });

  test(`a selected ${block.type}, our own copy that cannot be rebuilt and a picture file: the file lands after it, with no empty line`, async () => {
    const html = (await copyOf(OWN)).replace(/data-bp-fragment="[^"]*"/, 'data-bp-fragment="[{&quot;type&quot;:&quot;unknown&quot;}]"');
    const { before, after, sent, first } = await onSelected(block, { html, file: true });
    assert.equal(after, before.replace(" | Below", " | <bpImage> | Below"));
    assert.deepEqual([sent, first], [1, "b"]);
  });

  test(`a selected ${block.type}, our own copy alone, or a picture file alone: right after it`, async () => {
    for (const [clipboard, count] of [[{ html: await copyOf(OWN) }, 0], [{ file: true }, 1]]) {
      const { before, after, sent, first } = await onSelected(block, clipboard);
      assert.equal(after, before.replace(" | Below", " | <bpImage> | Below"));
      assert.deepEqual([sent, first], [count, "b"]);
    }
  });

  test(`a selected ${block.type} where the page takes no pictures, with a picture file: the block stays`, async () => {
    const attributes = { "data-vocabulary": JSON.stringify({ styles: ["normal"], lists: ["bullet"], marks: [], annotations: [], of: ["code"] }) };
    for (const clipboard of [{ text: "Words" }, { html: await copyOf(OWN) }, { html: await copyOf(OWN), text: "Words" }, {}]) {
      const { before, after, sent } = await onSelected(block, { ...clipboard, file: true, attributes });
      assert.deepEqual([after, sent], [before, 0], "refused, and nothing is changed");
    }
    const { before, after, sent } = await onSelected(block, { text: "Words", file: true, attributes, shift: true });
    assert.deepEqual([after, sent], [before.replace(" | Below", " | Words | Below"), 0], "as plain text: in a line of its own after the block");
  });
}

test("elsewhere as before: after the block the caret is in", async () => {
  const said = paragraph("said", "Words");
  for (const block of [said, { id: "b", type: "blockquote", content: words("Words") }, { id: "b", type: "callout", tone: "info", title: "T", content: words("Words") }, { id: "b", type: "section", title: "S", blocks: [said, KINDS.checklist("in", item("Milk"), item("Tea"))] }]) for (const text of block.type === "section" ? ["Words", "Milk"] : ["Words"]) {
    const canvas = await page(block);
    const before = shown(canvas);
    await WAYS.pasted(canvas, end(canvas, text));
    assert.equal(shown(canvas), before.replace(/ \| Below$/, " | <bpImage> | Below"), `${block.type}, ${text}`);
    canvas.remove();
  }
});

await run(cases);
