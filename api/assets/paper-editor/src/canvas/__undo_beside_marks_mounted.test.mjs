// Undo and redo leave a link, bold and every other mark somebody else saved as it stands, on
// the page and in what is saved. My own mark can still be undone.
// Run: node src/canvas/__undo_beside_marks_mounted.test.mjs
import assert from "node:assert/strict";
import { mount, run, tick } from "./__mounted_canvas.mjs";
import { DEBOUNCE_MS } from "../contract.js";
import { theirs as notesOf } from "./undo-notes.js";

const NO = "Can't undo this: it has been changed elsewhere since.";
const saved = () => tick(DEBOUNCE_MS + 40);
const text = (value) => ({ type: "text", value });
const wrap = (type, attrs = {}) => (value) => ({ type, ...attrs, children: [text(value)] });
const link = (n) => wrap("link", { href: `https://example.com/${n}` });
const bold = wrap("strong");
const says = (...content) => ({ type: "paragraph", content });
const around = (middle) => says(text("se "), middle, text(" her"));

// What each mark is called in the editor and how the store writes it.
const PLAIN = {
  bold, italic: wrap("em"), strike: wrap("strikethrough"), underline: wrap("underline"), highlight: wrap("highlight"),
  subscript: wrap("sub"), superscript: wrap("sup"), code: (value) => ({ type: "code", value }),
};
const VALUED = { // the same words, three times another value
  link: (n) => link(n)("siden"),
  wikilink: (n) => wrap("wikilink", { target: `Side ${n}`, docId: `doc-${n}` })("siden"),
  blockref: (n) => ({ type: "blockref", target: `Side ${n}`, anchor: "a1" }),
  valueref: (n) => ({ type: "valueref", target: `t${n}`, field: "f", fallback: "siden" }),
  bpOpaqueMark: (n) => ({ ...text("siden"), marks: [{ type: `smallcaps${n}` }] }),
};

async function open(first) {
  const canvas = await mount({}, [{ id: "p1", ...first }, { id: "p2", type: "paragraph", content: [text("two")] }]);
  canvas.addEventListener("bp-canvas-ops", () => canvas.applyServerBlocks(structuredClone(canvas.blocks)));
  const editor = canvas._editor;
  const { schema } = editor;
  const find = (words) => {
    let from = null;
    editor.state.doc.descendants((node, pos) => {
      if (from == null && node.isTextblock && node.textContent.includes(words)) from = pos + 1 + node.textContent.indexOf(words);
    });
    assert.ok(from != null, `${words} is on the page`);
    return { from, to: from + words.length };
  };
  const next = (block) => { const blocks = structuredClone(canvas.blocks); blocks[0] = { ...structuredClone(block), id: "p1" }; return blocks; };
  // The marks the store's way of writing one gives in the editor.
  const marksOf = (inline) => {
    let marks = [];
    schema.nodeFromJSON(canvas._rt([{ id: "x", ...says(inline) }])).descendants((node) => { if (node.isText) marks = node.marks; });
    return marks;
  };
  return {
    canvas, editor, find,
    // As the link box and the buttons do it.
    mark(words, inline) {
      const { from, to } = find(words);
      const { tr } = editor.state;
      for (const mark of marksOf(inline)) tr.addMark(from, to, mark);
      editor.view.dispatch(tr);
    },
    unmark(words, name) { const { from, to } = find(words); editor.view.dispatch(editor.state.tr.removeMark(from, to, schema.marks[name])); },
    replace(words, by) { const { from, to } = find(words); editor.view.dispatch(editor.state.tr.insertText(by, from, to)); },
    theirs(block) { editor.view.dom.blur(); canvas.applyServerBlocks(next(block)); },
    latest(block) { canvas.resolveConflictWithServerBlocks(next(block)); },
    notice: () => canvas.querySelector("[data-bp-paste-notice]")?.textContent ?? null,
    now: () => ({ page: editor.state.doc.firstChild.toJSON().content, store: structuredClone(canvas.blocks[0]) }),
  };
}
// Undo, undo, redo, redo: after each, the page and the store are exactly what they saved.
async function stands(p, block) {
  await saved();
  const { page } = p.now();
  assert.deepEqual(p.now().store, { ...block, id: "p1" }, "theirs came in");
  const said = [];
  for (const step of ["undo", "undo", "redo", "redo"]) {
    p.canvas[step]();
    said.push(p.notice());
    await saved();
    assert.deepEqual(p.now(), { page, store: { ...block, id: "p1" } }, `after ${step}`);
  }
  assert.equal(said[0], NO, "the page says so");
}

const cases = [];
for (const [name, value] of Object.entries(VALUED)) {
  const words = name === "blockref" ? "^a1" : "siden";
  cases.push([`changed: ${name}`, async () => {
    const p = await open(around(value(0)));
    p.mark(words, value(1));
    await saved();
    assert.notDeepEqual(p.now().store.content, around(value(0)).content, "mine is saved");
    p.theirs(around(value(2)));
    await stands(p, around(value(2)));
  }], [`Use latest, changed: ${name}`, async () => {
    const p = await open(around(value(0)));
    p.mark(words, value(1));
    p.latest(around(value(2)));
    await stands(p, around(value(2)));
  }], [`removed: ${name}`, async () => {
    const plain = around(text(words));
    const p = await open(around(value(0)));
    p.mark(words, value(1));
    await saved();
    p.theirs(plain);
    await stands(p, plain);
  }]);
}
for (const [name, value] of Object.entries(PLAIN)) {
  const [plain, marked] = [around(text("siden")), around(value("siden"))];
  cases.push([`removed: ${name}`, async () => {
    const p = await open(plain);
    p.mark("siden", value("siden"));
    await saved();
    p.theirs(plain);
    await stands(p, plain);
  }], [`added: ${name}`, async () => {
    const p = await open(marked);
    p.unmark("siden", name);
    await saved();
    p.theirs(marked);
    await stands(p, marked);
  }], [`Use latest, whole: ${name}`, async () => {
    const p = await open(plain);
    p.mark("siden", value("siden"));
    const whole = says(value("se siden her"));
    p.latest(whole);
    await stands(p, whole);
  }], [`my own, saved or not: ${name}`, async () => {
    for (const wait of [saved, async () => {}]) {
      const p = await open(plain);
      const { page, store } = p.now();
      p.mark("siden", value("siden"));
      await wait();
      const mine = p.now().page;
      p.canvas.undo();
      await saved();
      assert.deepEqual(p.now(), { page, store });
      p.canvas.redo();
      await saved();
      assert.deepEqual(p.now().page, mine);
      assert.equal(p.notice(), null);
    }
  }]);
}
for (const theirs of [bold, link(2)]) {
  const name = theirs("").type;
  cases.push([`code comes back over their ${name}`, async () => {
    const p = await open(around(PLAIN.code("siden")));
    p.unmark("siden", "code");
    await saved();
    p.theirs(around(theirs("siden")));
    await stands(p, around(theirs("siden")));
  }], [`a word I replaced, and they marked all of it: ${name}`, async () => {
    const p = await open(says(text("se siden her")));
    p.replace("siden", "boka");
    await saved();
    p.theirs(says(theirs("se boka her")));
    for (const [step, words] of [["undo", "se siden her"], ["redo", "se boka her"], ["undo", "se siden her"]]) {
      p.canvas[step]();
      await saved();
      assert.deepEqual(p.now().store.content, [theirs(words)], step);
      assert.equal(p.editor.state.doc.firstChild.childCount, 1, `${step}: one run on the page`);
    }
  }], [`a word of mine they marked: ${name}`, async () => {
    const p = await open(says(text("se her")));
    p.replace("se ", "se siden ");
    await saved();
    p.theirs(around(theirs("siden")));
    await stands(p, around(theirs("siden")));
  }]);
}
const shapes = {
  heading: (inline) => ({ type: "heading", level: 2, content: [text("se "), inline, text(" her")] }),
  quote: (inline) => ({ type: "pullquote", content: [text("se "), inline, text(" her")] }),
  list: (inline) => ({ type: "list", ordered: false, items: [[text("a")], [text("se "), inline]] }),
  ordered: (inline) => ({ type: "list", ordered: true, items: [[text("a")], [text("se "), inline]] }),
  callout: (inline) => ({ type: "callout", tone: "info", title: "t", content: [text("se "), inline] }),
  table: (inline) => ({ type: "table", head: [[text("a")]], rows: [[[text("se "), inline]]] }),
  section: (inline) => ({ type: "section", title: "t", blocks: [{ id: "in", ...around(inline) }] }),
};
for (const [name, shape] of Object.entries(shapes)) cases.push([`block: ${name}`, async () => {
  const p = await open(shape(link(0)("siden")));
  p.mark("siden", link(1)("siden"));
  await saved();
  assert.match(JSON.stringify(p.now().store), /example.com\/1/, "mine is saved");
  p.theirs(shape(link(2)("siden")));
  await stands(p, shape(link(2)("siden")));
}]);
cases.push(["words and a link in one save", async () => {
  const p = await open(says(text("se hele siden her")));
  p.mark("hele siden her", link(1)("x"));
  await saved();
  const theirs = says(text("se "), link(1)("hele "), link(2)("siden"), link(1)(" her"), text(" og mer"));
  p.theirs(theirs);
  p.canvas.undo();
  await saved();
  assert.deepEqual(p.now().store.content, says(text("se hele "), link(2)("siden"), text(" her og mer")).content);
  p.canvas.redo();
  await saved();
  assert.deepEqual(p.now().store.content, theirs.content);
}], ["they save twice, the second time in the linked word", async () => {
  const p = await open(says(text("se "), link(0)("den siden"), text(" her")));
  p.mark("den siden", link(1)("x"));
  await saved();
  p.theirs(says(text("se "), link(2)("den siden"), text(" her")));
  p.theirs(says(text("se "), link(2)("den sXiYdeZn"), text(" her")));
  await stands(p, says(text("se "), link(2)("den sXiYdeZn"), text(" her")));
}], ["a whole block of mine, and they linked a word in it", async () => {
  const p = await open(says(text("one")));
  p.editor.commands.insertContentAt(0, { type: "paragraph", content: [{ type: "text", text: "se siden" }] });
  await saved();
  const blocks = structuredClone(p.canvas.blocks);
  blocks[0].content = [text("se "), link(2)("siden")];
  p.editor.view.dom.blur();
  p.canvas.applyServerBlocks(structuredClone(blocks));
  p.canvas.undo();
  assert.equal(p.notice(), NO);
  await saved();
  assert.deepEqual(p.canvas.blocks, blocks);
}], ["a section of mine, and they linked a word in it before they wrote beside it", async () => {
  const p = await open(says(text("one")));
  p.editor.view.dispatch(p.editor.state.tr.insert(0, p.editor.schema.nodeFromJSON(p.canvas._rt([{ type: "section", title: "t", blocks: [around(text("siden")), says(text("mer"))] }])).content));
  await saved();
  for (const words of ["mer", "mer her"]) {
    const blocks = structuredClone(p.canvas.blocks);
    blocks[0].blocks[0].content = around(link(2)("siden")).content;
    blocks[0].blocks[1].content = [text(words)];
    p.editor.view.dom.blur();
    p.canvas.applyServerBlocks(blocks);
  }
  const theirs = structuredClone(p.canvas.blocks);
  p.canvas.undo();
  assert.equal(p.notice(), NO);
  await saved();
  assert.deepEqual(p.canvas.blocks, theirs);
}], ["mine beside theirs", async () => {
  const p = await open(says(text("se siden her")));
  p.mark("se", bold("x"));
  await saved();
  p.theirs(says(bold("se"), text(" "), link(2)("siden"), text(" her")));
  p.canvas.undo();
  await saved();
  assert.deepEqual(p.now().store.content, says(text("se "), link(2)("siden"), text(" her")).content);
  p.canvas.redo();
  await saved();
  assert.deepEqual(p.now().store.content, says(bold("se"), text(" "), link(2)("siden"), text(" her")).content);
}], ["mine was there, and they marked the rest", async () => {
  const p = await open(says(text("se siden her")));
  p.mark("siden", bold("x"));
  await saved();
  p.theirs(says(bold("se siden her")));
  p.canvas.undo();
  await saved();
  assert.deepEqual(p.now().store.content, says(bold("se "), text("siden"), bold(" her")).content);
}], ["a word I took out, and they marked the rest", async () => {
  const p = await open(says(text("se siden her")));
  p.replace("siden ", "");
  await saved();
  p.theirs(says(bold("se her")));
  p.canvas.undo();
  await saved();
  assert.deepEqual(p.now().store.content, says(bold("se "), text("siden "), bold("her")).content);
}], ["my link over theirs, on purpose, goes and gives theirs back", async () => {
  const p = await open(around(link(0)("siden")));
  p.mark("siden", link(1)("x"));
  await saved();
  p.theirs(around(link(2)("siden")));
  p.mark("siden", link(3)("x"));
  await saved();
  p.canvas.undo();
  await saved();
  assert.deepEqual(p.now().store.content, around(link(2)("siden")).content);
  assert.equal(p.notice(), null);
  p.canvas.redo();
  await saved();
  assert.deepEqual(p.now().store.content, around(link(3)("siden")).content);
}]);

// I have one step undone and one left to undo. They link a word, and go on writing in the same box, `times` times:
// for each time, how many marks were noted as theirs, and how long it took. Stops when it runs away.
const goesOn = {
  section: (n) => ({ type: "section", title: "t", blocks: [{ id: "a", ...around(n ? link(2)("siden") : text("siden")) }, { id: "b", ...says(text(`mer${"x".repeat(n)}`)) }] }),
  list: (n) => ({ type: "list", ordered: false, items: [[text("se "), n ? link(2)("siden") : text("siden")], ...Array.from({ length: n + 1 }, (_, i) => [text(`p${i}`)])] }),
};
async function keepsWriting(shape, times) {
  const p = await open(shape(0));
  p.replace("two", "two three");
  await tick(560); // a new step for the undo
  p.replace("three", "four");
  await saved();
  p.canvas.undo();
  await saved();
  const [notes, took] = [[], []];
  p.editor.on("transaction", ({ transaction }) => {
    notes.push(Math.max(0, ...transaction.mapping.maps.map((map) => notesOf.get(map)?.forms.filter(({ mark }) => mark).length ?? 0)));
  });
  for (let n = 1; n <= times && (notes.at(-1) ?? 0) < 500; n++) {
    const start = performance.now();
    p.theirs(shape(n));
    took.push(performance.now() - start);
  }
  return { p, notes, took };
}
for (const [name, shape] of Object.entries(goesOn)) cases.push([`they link, and save 25 times more: ${name}`, async () => {
  const { p, notes } = await keepsWriting(shape, 26);
  assert.ok(Math.max(...notes) > 0, "their link is noted");
  assert.ok(Math.max(...notes) <= 4, `the same link is noted once, not again for each save: ${notes.join(" ")}`);
  p.canvas.undo();
  p.canvas.redo();
  await saved();
  assert.deepEqual(p.now().store, { ...shape(26), id: "p1" }, "theirs stands");
}], [`they link, and save 100 times: the last is as quick as the first: ${name}`, async () => {
  const { took } = await keepsWriting(shape, 100);
  const middle = (list) => [...list].sort((a, b) => a - b)[list.length >> 1];
  const [early, late] = [middle(took.slice(10, 30)), middle(took.slice(-20))];
  const said = `${took.length} saves, ms: ${took.map((ms) => ms.toFixed(1)).join(" ")}`;
  if (process.env.TIMES) console.log(`      ${name}: ${said}`);
  assert.equal(took.length, 100, said);
  assert.ok(took.at(-1) <= 50, said);
  assert.ok(late <= 2 * early + 5, said);
}]);
// They link three times while I have words not saved: in another block, in the same line, or in the same box.
// `live`: the page takes their change while I write; otherwise it waits. My words stay on the page, and are saved.
const linked = (n) => (n ? link(n)("siden") : text("siden"));
for (const live of [true, false]) for (const [name, first] of Object.entries({
  "another block": (n) => around(linked(n)),
  "the same line": (n) => says(text("se "), linked(n), text(" two")),
  "the same section": (n) => ({ type: "section", title: "t", blocks: [{ id: "a", ...around(linked(n)) }, { id: "b", ...says(text("two")) }] }),
  "the same list": (n) => ({ type: "list", ordered: false, items: [[text("se "), linked(n)], [text("two")]] }),
})) cases.push([`they link while I have words not saved in ${name}, ${live ? "live" : "waiting"}`, async () => {
  const canvas = await mount({}, [{ id: "p1", ...first(0) }, ...(name === "another block" ? [{ id: "p2", ...says(text("two")) }] : [])]);
  canvas.liveRemote = live;
  let server = structuredClone(canvas.blocks);
  canvas.addEventListener("bp-canvas-ops", ({ detail: { ops } }) => {
    for (const { op, id, patch } of ops) {
      assert.equal(op, "patch-block");
      const save = (block) => ({ ...block, ...(block.blocks && { blocks: block.blocks.map(save) }), ...(block.id === id && structuredClone(patch)) });
      server = server.map(save);
    }
    canvas.applyServerBlocks(structuredClone(server));
  });
  const { view } = canvas._editor;
  let at = null;
  view.state.doc.descendants((node, pos) => { if (node.isText && node.text.includes("two")) at = pos + node.text.indexOf("two") + 3; });
  view.dispatch(view.state.tr.insertText(" mine", at));
  for (const n of [1, 2, 3]) {
    server[0] = { ...structuredClone(first(n)), id: "p1" };
    canvas.applyServerBlocks(structuredClone(server));
    assert.ok(view.state.doc.textContent.includes("two mine"), "my words are on the page");
  }
  await saved();
  await saved();
  assert.ok(view.state.doc.textContent.includes("two mine"), "my words are on the page after the save");
  assert.ok(JSON.stringify(server).includes("two mine"), "my words are saved");
  assert.equal(canvas.hasPendingChanges(), false);
  if (name === "another block" || name === "the same section") assert.match(JSON.stringify(server), /example.com\/3/, "and so is their link");
}]);

await run(cases);
