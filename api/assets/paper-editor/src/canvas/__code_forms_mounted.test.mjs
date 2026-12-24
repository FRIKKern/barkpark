// A code block shows its code whichever of the four forms it is stored in, and none of it goes away unseen.
// Run: node src/canvas/__code_forms_mounted.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { mount, paragraph, paste, run, select, tick, window } from "./__mounted_canvas.mjs";
import { hasOverlappingOps, reconcileServerEcho, runToOps, runToTiptap } from "./run-convert.js";
import { realignAcrossCommits } from "./source-realign.js";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const { accepted_keys: KEYS, cases: SHAPES } = JSON.parse(readFileSync(new URL("../../../../test/support/fixtures/code-source-aliases.json", import.meta.url)));
const FIELD = { "data-vocabulary": JSON.stringify({ styles: ["normal"], lists: [], marks: [], annotations: [], of: ["code"] }) };
const OLD = "npm install\nnpm start";
const FORMS = {
  code: { code: OLD, language: "bash" }, text: { text: OLD }, content: { content: [{ type: "text", value: OLD }] },
  "blank value": { value: " ", code: OLD }, "code and list": { code: OLD, content: [OLD] }, "list in value": { value: [OLD] }, value: { value: OLD, emphasis: [{ from: 1, tone: "fixed" }] },
};
const code = (form) => ({ id: "k-1", type: "code", ...form });
const area = (canvas) => canvas.querySelector("textarea.bp-canvas-code-area");
const live = (canvas) => canvas.recoverySnapshot().blocks;
const stored = (canvas) => live(canvas).find((block) => block.id === "k-1");
const write = (el, value) => { el.value = value; el.dispatchEvent(new window.Event("input", { bubbles: true })); };
// The code goes back in the form it was shown from, in that form's shape, and nothing else is touched.
const keyOf = (body) => KEYS.find((key) => read({ [key]: body[key] })) ?? "value";
const written = (block, text) => ({ ...block, [keyOf(block)]: Array.isArray(block[keyOf(block)]) ? [{ type: "text", value: text }] : text });
// What a reader shows of a stored block.
const read = (block) => KEYS.map((key) => [block[key] ?? ""].flat().map((node) => node?.value ?? (typeof node === "object" ? "" : node)).join("")).find((text) => text.trim()) ?? "";
function each(value, visit) {
  if (value && typeof value === "object") {
    if (value.id && value.type) visit(value);
    Object.values(value).forEach((part) => each(part, visit));
  }
}
// What the server has after the saves: patch-block replaces keys, and never removes one.
function saved(blocks, ops) {
  const out = structuredClone(blocks);
  const at = (id) => out.findIndex((block) => block.id === id);
  for (const op of ops) {
    if (op.op === "patch-block") {
      let hit = 0;
      each(out, (block) => { if (block.id === op.id) hit = Object.assign(block, structuredClone(op.patch)); });
      assert.ok(hit, `no block ${op.id}`);
    }
    else if (op.op === "remove-block") out.splice(at(op.id), 1);
    else if (op.op === "insert-after") out.splice(at(op.afterId) + 1, 0, structuredClone(op.block));
    else if (op.op === "append-block") out.push(structuredClone(op.block));
    else if (op.op === "replace-block") out[at(op.id)] = structuredClone(op.block);
    else if (op.op === "move-block") { const [moved] = out.splice(at(op.id), 1); out.splice(op.after == null ? 0 : at(op.after) + 1, 0, moved); }
    else assert.fail(JSON.stringify(op));
  }
  return out;
}
async function open(blocks, attributes = {}) {
  const canvas = await mount(attributes, blocks);
  const ops = [];
  canvas.addEventListener("bp-canvas-ops", (event) => ops.push(...structuredClone(event.detail.ops)));
  return { canvas, ops, server: () => { canvas.flushPendingChanges(); return saved(blocks, ops); } };
}
const spot = (canvas, word) => {
  let at = null;
  canvas._editor.state.doc.descendants((node, pos) => { if (node.isText && node.text === word) at = pos + word.length; });
  return at;
};

// ── nothing is lost beside it ────────────────────────────────────────────────
for (const [form, body] of Object.entries(FORMS)) {
  const block = code(body);
  const side = paragraph("q-1", "Side");
  for (const [frame, holder] of Object.entries({
    tabs: { id: "s-1", type: "tabs", tabs: [{ label: "One", blocks: [side, block] }] },
    steps: { id: "s-1", type: "steps", steps: [{ id: "st-1", title: "One", blocks: [side, block] }] },
    section: { id: "s-1", type: "section", title: "One", blocks: [side, block] },
    expandable: { id: "s-1", type: "expandable", summary: "One", blocks: [side, block] },
    columns: { id: "s-1", type: "columns", columns: [[side, block], [paragraph("r-1", "Right")]] },
  })) test(`${form}: writing beside it in ${frame} leaves it as it is stored`, async () => {
    const { canvas, ops } = await open([holder]);
    select(canvas, spot(canvas, "Side"));
    canvas._editor.commands.insertContent("!");
    canvas.flushPendingChanges();
    const sent = JSON.stringify(ops);
    assert.ok(sent.includes("Side!"));
    const found = [];
    JSON.stringify(ops, (_key, value) => { if (value?.type === "code") found.push(value); return value; });
    assert.deepEqual(found, ops.some((op) => op.id === "s-1") ? [block] : [], "sent whole or not at all");
    canvas.remove();
  });
  test(`${form}: cut, saved, and pasted back, it is all there`, async () => {
    const { canvas, server } = await open([paragraph("p-1", "Top"), block, paragraph("p-2", "Last")]);
    const { view } = canvas._editor;
    let at = null;
    view.state.doc.descendants((node, pos) => { if (node.type.name === "bpCode") at = pos; });
    canvas._editor.commands.setNodeSelection(at);
    const { dom, text } = view.serializeForClipboard(view.state.selection.content());
    canvas._editor.commands.deleteSelection();
    assert.equal(server().some(({ type }) => type === "code"), false);
    select(canvas, 1);
    paste(canvas, dom.innerHTML, text);
    await tick(20);
    const [back] = server().filter(({ type }) => type === "code");
    assert.deepEqual({ ...back, id: "k-1" }, block);
    canvas.remove();
  });
  for (const attributes of [{}, FIELD]) test(`${form}: shown${attributes === FIELD ? " in a field" : ""}, untouched as stored, and what is written in it goes back in the form it came from`, async () => {
    const { canvas, ops, server } = await open([paragraph("p-1", "Top"), block], attributes);
    assert.equal(area(canvas).value, OLD);
    select(canvas, 4);
    canvas._editor.commands.insertContent("!");
    assert.deepEqual(server()[1], block);
    assert.deepEqual(stored(canvas), block, "so has a draft of the page");
    assert.equal(ops.length, 1);
    write(area(canvas), "npm test");
    const [, after] = server();
    assert.deepEqual(after, written(block, "npm test"));
    canvas.undo();
    assert.equal(area(canvas).value, OLD);
    assert.deepEqual(server()[1], block);
    canvas.redo();
    assert.deepEqual(server()[1], written(block, "npm test"));
    canvas.remove();
  });
  test(`${form}: another language leaves the code where it is`, async () => {
    const { canvas, server } = await open([block]);
    write(canvas.querySelector(".bp-canvas-code-lang"), "js");
    assert.deepEqual(server()[0], { ...block, lang: "js" });
    canvas.remove();
  });
}
const source = async (canvas, edit) => {
  canvas._enterSourceMode();
  await tick(5);
  const box = canvas._sourceEl;
  assert.equal(box.readOnly, false);
  const shown = box.value;
  if (edit) write(box, edit(shown));
  canvas._exitSourceMode();
  await tick(5);
  return shown;
};
for (const [form, body] of Object.entries(FORMS)) test(`${form}: source mode shows the code, and what is written there goes back in the form it came from`, async () => {
  const block = code(body);
  const { canvas, server } = await open([paragraph("p-1", "Top"), block]);
  assert.ok((await source(canvas, (text) => text.replace("Top", "Hey"))).includes(OLD));
  assert.deepEqual(server()[1], block);
  await source(canvas, (text) => text.replace(/```\w*\nnpm/, "```sh\nnpm"));
  assert.deepEqual(server()[1], { ...block, lang: "sh" });
  await source(canvas, (text) => text.replace("npm start", "npm test"));
  assert.deepEqual(server()[1], written({ ...block, lang: "sh" }, "npm install\nnpm test"));
  canvas.remove();
});
test("what is written has the shape of the form, and the other forms stay", async () => {
  for (const [body, text, after] of [
    [{ code: OLD, content: [{ type: "text", value: OLD }], text: "older()" }, "new", { code: "new", content: [{ type: "text", value: OLD }], text: "older()" }],
    [{ value: " ", text: "  " }, "new", { value: "new", text: "  " }],
    [{ value: 5, code: 5 }, "56", { value: "56", code: 5 }],
    [{ value: null }, "new", { value: "new" }],
    [{ code: "" }, "new", { code: "new" }],
    [{}, "new", { value: "new" }],
    [{ value: { a: 1 }, code: "a" }, "new", { value: { a: 1 }, code: "new" }],
    [{ content: [{ type: "text", value: OLD, text: "older()" }] }, "new", { content: [{ type: "text", value: "new" }] }],
    [{ content: ["a", { type: "strong", value: "b" }] }, "", { content: [] }],
  ]) {
    const { canvas, server } = await open([code(body)]);
    assert.equal(area(canvas).value.trim(), String(read(body)).trim());
    write(area(canvas), text);
    assert.deepEqual(server()[0], code(after));
    canvas.remove();
  }
});
test("an emptied box stays empty under the fingers, and shows what the readers show when it is left", async () => {
  const { canvas, server } = await open([paragraph("p-1", "Top"), code({ code: "one()", text: "two()" })]);
  const box = area(canvas);
  box.focus();
  write(box, "");
  assert.deepEqual([box.value, server()[1]], ["", code({ code: "", text: "two()" })]);
  canvas.applyServerBlocks(server());
  await tick(20);
  assert.equal(box.value, "");
  box.dispatchEvent(new window.KeyboardEvent("keydown", { key: "Backspace", bubbles: true, cancelable: true }));
  assert.equal(server().length, 2);
  assert.equal(server()[1].text, "two()", "the block holds code: Backspace does not make a line of it");
  write(box, "three()");
  assert.deepEqual(server()[1], code({ code: "three()", text: "two()" }));
  write(box, "");
  assert.equal(server()[1].code, "");
  box.blur();
  await tick(5);
  assert.equal(box.value, "two()");
  write(box, "two(2)");
  assert.deepEqual(server()[1], code({ code: "", text: "two(2)" }));
  canvas.undo();
  assert.deepEqual(server()[1], code({ code: "", text: "two()" }));
  canvas.undo();
  assert.deepEqual(server()[1], code({ code: "three()", text: "two()" }));
  canvas.remove();
  const alone = await open([code({ code: "" }), paragraph("p-1", "Last")]);
  area(alone.canvas).dispatchEvent(new window.KeyboardEvent("keydown", { key: "Backspace", bubbles: true, cancelable: true }));
  assert.equal(alone.server()[0].type, "paragraph", "an empty one still becomes a line");
  alone.canvas.remove();
});
test("source mode: a fence cut and put back over two saves has all it had, and an edit since goes with it", async () => {
  const block = code({ code: OLD, emphasis: [{ from: 1, tone: "fixed" }], language: "bash" });
  for (const edited of [false, true]) {
    const { canvas, server } = await open([paragraph("p-1", "Top"), block, paragraph("p-2", "End")]);
    canvas.flushKeepsSource = true;
    canvas._enterSourceMode();
    await tick(5);
    const box = canvas._sourceEl;
    if (edited) write(box, box.value.replace("npm start", "npm test"));
    canvas.flushPendingChanges();
    const all = box.value;
    write(box, all.replace(/```[^]*```\n\n/, ""));
    canvas.flushPendingChanges();
    write(box, all);
    canvas.flushPendingChanges();
    canvas._exitSourceMode();
    await tick(20);
    const back = server().find(({ type }) => type === "code");
    assert.deepEqual({ ...back, id: "k-1" }, edited ? { ...block, code: "npm install\nnpm test" } : block);
    canvas.remove();
  }
});
test("source mode: line ends from another system are no edit", async () => {
  for (const text of ["a\r\nb\r\n", "a\rb", "a\r\nb\nc\r"]) {
    const block = code({ code: text });
    const { canvas, server } = await open([paragraph("p-1", "Top"), block]);
    await source(canvas, (shown) => shown.replace("Top", "Hey"));
    assert.deepEqual(server()[1], block);
    canvas.remove();
  }
});

// ── undo, with somebody else in the page ─────────────────────────────────────
// Everything so far saved, and then `theirs` done to what the server has.
async function others(canvas, server, theirs) {
  const blocks = server();
  await tick(5);
  canvas._editor.view.dom.blur();
  canvas.applyServerBlocks(structuredClone(blocks));
  await tick(20);
  theirs(blocks);
  canvas.applyServerBlocks(structuredClone(blocks));
  await tick(20);
}
const LANG = ".bp-canvas-code-lang";
for (const liveRemote of [false, true]) {
  for (const [name, mine, theirs, undone, body = { value: "A" }] of [
    ["my code, their other form", (canvas) => write(area(canvas), "B"), { text: "theirs()" }, { value: "A", text: "theirs()" }],
    ["my code, their language", (canvas) => write(area(canvas), "B"), { lang: "js" }, { value: "A", lang: "js" }],
    ["my language, their other form", (canvas) => write(canvas.querySelector(LANG), "js"), { text: "theirs()" }, { value: "A", lang: "", text: "theirs()" }],
    // Their code takes the place of the block here, and there is nothing of mine left to undo in it.
    ["my language, their code", (canvas) => write(canvas.querySelector(LANG), "js"), { value: "Theirs" }, { value: "Theirs", lang: "js" }],
    ["my code, their code after it", (canvas) => write(area(canvas), "B"), { value: "Theirs" }, { value: "Theirs" }],
    ["a move, their other form", (canvas) => canvas.run("moveBlock", { from: 1, to: 0 }), { text: "theirs()" }, { value: "A", text: "theirs()" }],
    ["a move, their second code", (canvas) => canvas.run("moveBlock", { from: 1, to: 0 }), { code: "theirs()" }, { value: "A", code: "theirs()" }, { value: "A", code: "b()" }],
  // Live, their code in the section that holds the caret waits, and the host is told: nothing of it is here to undo.
  ]) for (const inside of (liveRemote && "value" in theirs) || name.startsWith("a move") ? [false] : [false, true]) test(`undo takes back ${name}: only mine (${liveRemote ? "live" : "not live"}${inside ? ", in a section" : ""})`, async () => {
    const block = code(body);
    const start = [paragraph("p-1", "Top"), inside ? { id: "s-1", type: "section", title: "S", blocks: [block] } : block];
    const its = (blocks) => (inside ? blocks[1].blocks[0] : blocks.find(({ type }) => type === "code"));
    const { canvas, ops } = await open(start);
    canvas.liveRemote = liveRemote;
    mine(canvas);
    let now;
    await others(canvas, () => { canvas.flushPendingChanges(); return saved(start, ops); }, (blocks) => { Object.assign(its(blocks), theirs); now = structuredClone(blocks); });
    const sent = ops.length;
    canvas.undo();
    canvas.flushPendingChanges();
    assert.deepEqual(its(saved(now, ops.slice(sent))), code(undone));
    canvas.remove();
  });
  for (const [form, body] of Object.entries(FORMS)) for (const [frame, hold] of Object.entries({
    tabs: (...blocks) => ({ type: "tabs", tabs: [{ id: "t-1", label: "One", blocks }] }), steps: (...blocks) => ({ type: "steps", steps: [{ id: "t-1", title: "One", blocks }] }),
    section: (...blocks) => ({ type: "section", title: "One", blocks }), expandable: (...blocks) => ({ type: "expandable", summary: "One", blocks }),
  })) test(`${form} in ${frame}: undo still works after a save by somebody else (${liveRemote ? "live" : "not live"})`, async () => {
    const start = [paragraph("p-1", "Top"), { id: "s-1", ...hold(paragraph("q-1", "Side"), code(body)) }];
    const { canvas, ops, server } = await open(start);
    canvas.liveRemote = liveRemote;
    write(area(canvas), "B");
    await others(canvas, server, (blocks) => { blocks[0] = paragraph("p-1", "Theirs"); });
    canvas.undo();
    assert.equal(area(canvas).value, OLD);
    let now;
    each(server(), (block) => { if (block.id === "k-1") now = block; });
    assert.equal(read(now), OLD);
    assert.ok(ops.length);
    await savesOn(canvas, server, "Side");
    canvas.remove();
  });
}
// Everything typed after `before` reaches the server.
async function savesOn(canvas, server, word) {
  await others(canvas, server, () => {});
  select(canvas, spot(canvas, word));
  canvas._editor.commands.insertContent("!");
  assert.ok(JSON.stringify(server()).includes(`${word}!`), "the page still saves");
}
test("a box emptied, saved, and given a line break or a space: that is saved, and so is what is written below", async () => {
  for (const typed of ["\n", " ", "\n\nnew()"]) for (const inside of [false, true]) {
    const block = code({ value: "one()", code: "two()" });
    const { canvas, server } = await open([paragraph("p-1", "Top"), inside ? { id: "s-1", type: "section", title: "S", blocks: [block] } : block]);
    const box = area(canvas);
    box.focus();
    write(box, "");
    canvas.applyServerBlocks(server());
    await tick(20);
    write(box, typed);
    let now;
    each(server(), (one) => { if (one.id === "k-1") now = one; });
    assert.deepEqual(now, code({ value: typed, code: "two()" }));
    box.blur();
    await savesOn(canvas, server, "Top");
    canvas.remove();
  }
});
test("the same code put under an earlier key by somebody else, and mine undone: the page still saves", async () => {
  for (const type of ["section", "expandable", null]) for (const liveRemote of [false, true]) {
    const block = code({ code: "A" });
    const { canvas, server } = await open([paragraph("p-1", "Top"), type ? { id: "s-1", type, title: "S", summary: "S", blocks: [block] } : block]);
    canvas.liveRemote = liveRemote;
    write(area(canvas), "B");
    await others(canvas, server, (blocks) => each(blocks, (one) => { if (one.id === "k-1") one.value = "B"; }));
    canvas.undo();
    server();
    await savesOn(canvas, server, "Top");
    canvas.remove();
  }
});
test("an earlier form filled by somebody else while the box is empty: what is typed next goes in that one", async () => {
  const { canvas, server } = await open([paragraph("p-1", "Top"), code({ code: "" })]);
  canvas.liveRemote = true;
  const box = area(canvas);
  box.focus();
  canvas.applyServerBlocks([paragraph("p-1", "Top"), code({ code: "", value: "theirs()" })]);
  await tick(20);
  assert.equal(box.value, "theirs()");
  write(box, "theirs(2)");
  assert.equal(read(server()[1]), "theirs(2)");
  canvas.remove();
});
test("two of three codes emptied and the third written in before one save: all three are saved so", () => {
  const { content } = runToTiptap([code({ value: "", code: "", text: "new()" })]);
  assert.deepEqual(runToOps([code({ value: "a()", code: "b()", text: "c()" })], { type: "doc", content }).map(({ patch }) => patch), [{ value: "", code: "", text: "new()" }]);
});
test("the first code in a block without any, saved and undone, is emptied where it is stored", async () => {
  for (const body of [{}, { value: null }, { lang: "js" }, { value: { a: 1 } }]) for (const type of [null, "section", "tabs"]) {
    const block = code(body);
    const start = type === "tabs" ? { id: "s-1", type, tabs: [{ id: "t-1", label: "One", blocks: [block] }] } : type ? { id: "s-1", type, title: "S", blocks: [block] } : block;
    const { canvas, server } = await open([paragraph("p-1", "Top"), start]);
    write(area(canvas), "token");
    canvas.applyServerBlocks(server());
    await tick(20);
    canvas.undo();
    assert.equal(area(canvas).value, "");
    assert.equal(JSON.stringify(server()).includes("token"), false, JSON.stringify(body));
    await savesOn(canvas, server, "Top");
    canvas.remove();
  }
});
test("their code in an earlier form while mine is unsaved: the host is told, and mine stays on the page", async () => {
  for (const mine of [{ code: "A" }, { value: "", code: "A" }, { text: "A" }]) for (const inside of [false, true]) for (const liveRemote of [false, true]) {
    const page = (body) => [paragraph("p-1", "Top"), inside ? { id: "s-1", type: "section", title: "S", blocks: [code(body)] } : code(body)];
    const { canvas } = await open(page(mine));
    canvas.liveRemote = liveRemote;
    write(area(canvas), "MINE");
    canvas._editor.view.dom.blur();
    canvas.applyServerBlocks(page({ ...mine, value: "theirs()" }));
    await tick(20);
    assert.equal(area(canvas).value, "MINE");
    assert.equal(canvas.hasPendingChanges(), true);
    canvas.remove();
  }
  assert.equal(hasOverlappingOps([{ op: "patch-block", id: "k-1", patch: { code: "MINE" } }], [code({ code: "A" })], [code({ code: "A", value: "theirs()" })]), true);
  assert.equal(hasOverlappingOps([{ op: "patch-block", id: "k-1", patch: { code: "MINE" } }], [code({ code: "A" })], [code({ code: "A", text: "theirs()" })]), false);
});
// Whatever the author did last to the code is, at any time, stored, shown as unsaved, or reported to the host. A save
// may be under way for a while, and be refused. Runs more with SESSIONS=600.
test("random work by two people: no word of the author's goes missing without being unsaved or reported", async () => {
  const BODIES = [{ value: "a0" }, { code: "a0" }, { text: "a0", emphasis: [{ from: 1, tone: "fixed" }] }, {}, { value: null }, { value: "", code: "a0" }, { value: "a0", code: "b0" }, { code: "a0", text: "b0" }, { value: "a0", code: "b0", text: "c0" }, { content: [{ type: "text", value: "a0" }], text: "b0" }];
  const HOLD = [(block) => block, (block) => ({ id: "s-1", type: "section", title: "S", blocks: [block] }), (block) => ({ id: "s-1", type: "expandable", summary: "S", blocks: [block] }), (block) => ({ id: "s-1", type: "tabs", tabs: [{ id: "t-1", label: "One", blocks: [paragraph("q-1", "Side"), block] }] })];
  const SESSIONS = Number(process.env.SESSIONS || 60);
  const mine = (blocks) => { let found; each(blocks, (block) => { if (block.id === "k-1") found = block; }); return found; };
  const isMine = (text) => /^m\d+$/.test(text);
  // 140 went wrong once: undone, refused, and then counted as saved.
  for (const session of [140, ...Array(SESSIONS).keys()]) {
    let seed = (session + 1) * 7919;
    const pick = (list) => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return list[Math.floor((seed / 0x7fffffff) * list.length)]; };
    let page = [paragraph("p-1", "Top"), pick(HOLD)(code(pick(BODIES)))];
    const canvas = document.createElement("bp-paper-canvas");
    canvas.blocks = structuredClone(page);
    canvas.acknowledgedSaves = pick([true, true, false]);
    canvas.liveRemote = pick([true, false]);
    const tabsLive = canvas.liveRemote && page[1].type === "tabs"; // there another's save is lost at undo, as before
    const log = [`live ${canvas.liveRemote}, answered ${canvas.acknowledgedSaves}`, JSON.stringify(page[1])];
    let sent = null; // the save under way
    let told = false;
    let round = 0;
    let given = false; // refused, and not sent again: the host knows, and what it has takes the page's place
    let last = null; // what the author's last act left in the block, while nobody else has written since
    canvas.addEventListener("bp-canvas-remote-held", () => { told = true; });
    canvas.addEventListener("bp-canvas-ops", ({ detail }) => {
      if (detail.conflictBlocks) told = true;
      given = false;
      if (canvas.acknowledgedSaves) sent = detail;
      else page = saved(page, detail.ops);
    });
    document.body.append(canvas);
    await tick(5);
    const answer = (accept) => {
      if (!sent) return;
      const { seq, ops } = sent;
      sent = null;
      if (accept && !canvas.rebaseSafe(seq, structuredClone(page))) told = true;
      else if (accept) { page = saved(page, ops); canvas.acknowledgeOps(seq, true); }
      else { given = true; canvas.discardInflightOps(seq); }
    };
    const shows = () => String(read(mine(live(canvas))));
    // The word in the box is stored, in whichever form it was written, and a word of mine is read only where the page shows it.
    const settled = (when) => {
      const block = mine(page);
      const said = `session ${session}: ${log.join(", ")}: ${when}, page ${JSON.stringify(mine(live(canvas)))}, stored ${JSON.stringify(block)}`;
      if (isMine(last)) assert.ok(KEYS.some((key) => read({ [key]: block[key] }) === last), said);
      const stands = read(block);
      if (isMine(stands) && stands !== last) assert.equal(stands, shows(), said);
      // Behind the shown one too: a word of mine that I have undone is not left where it was stored.
      if (!canvas._pendingServerBlocks) for (const key of KEYS) {
        const word = read({ [key]: block[key] });
        if (isMine(word) && word !== last) assert.equal(word, read({ [key]: mine(live(canvas))[key] }), `${key}, ${said}`);
      }
    };
    // Some turns come as one: a word written and saved, an undo whose save is refused.
    const turns = [];
    for (let step = 0; step < 16 && !told; step += 1) {
      if (!turns.length) turns.push(...pick([[], [], [], ["write", "flush", "answer"], ["empty", "flush", "answer", "leave"], ["undo", "flush", "refuse"], ["undo", "undo", "flush", "refuse"]]));
      const act = turns.shift() ?? pick(["write", "write", "empty", "lang", "beside", "undo", "undo", "undo", "redo", "flush", "flush", "flush", "answer", "answer", "refuse", "refuse", "echo", "leave", "enter", ...(tabsLive ? [] : ["theirs"])]);
      log.push(act);
      const before = shows();
      if (act === "write") write(area(canvas), `m${round += 1}`);
      else if (act === "empty") write(area(canvas), "");
      else if (act === "lang") write(canvas.querySelector(LANG), pick(["js", ""]));
      else if (act === "beside") { select(canvas, 1); canvas._editor.commands.insertContent("."); }
      else if (act === "undo") canvas.undo();
      else if (act === "redo") canvas.redo();
      else if (act === "flush") canvas.flushPendingChanges();
      else if (act === "answer") answer(true);
      else if (act === "refuse") answer(false);
      else if (act === "enter") area(canvas).focus();
      else if (act === "leave") area(canvas).blur();
      else {
        if (act === "theirs") mine(page)[pick(KEYS)] = `t${round += 1}`;
        canvas.applyServerBlocks(structuredClone(page));
      }
      await tick(2);
      if (["write", "empty"].includes(act)) last = area(canvas).value;
      if (["undo", "redo"].includes(act) && shows() !== before) last = shows();
      if (act === "theirs" || (act === "echo" && given)) last = null;
      if (given || last === null || told || sent || canvas.hasPendingChanges() || canvas._pendingServerBlocks) continue;
      settled("nothing unsaved, nothing told");
    }
    if (!told) {
      area(canvas).blur();
      canvas._editor.view.dom.blur();
      for (let i = 0; i < 3; i += 1) { canvas.resendPendingOps(); canvas.flushPendingChanges(); answer(true); }
      if (!told && last !== null && !canvas.hasPendingChanges()) settled("all sent");
      for (let i = 0; i < 4 && !told; i += 1) { canvas.resendPendingOps(); canvas.flushPendingChanges(); answer(true); canvas.applyServerBlocks(structuredClone(page)); await tick(2); }
      if (!told) {
        assert.equal(canvas.hasPendingChanges(), false, `session ${session}: ${log.join(", ")}: the page never gets its work saved`);
        if (last !== null) settled("at the end");
      }
    }
    canvas.remove();
  }
});
test("a refused save is not a stored one: the undone code is still sent, with what is done meanwhile", async () => {
  for (const meanwhile of ["nothing", "language", "beside"]) {
    const block = code({ code: "a()", text: "b()" });
    let page = [paragraph("p-1", "Top"), block];
    const canvas = document.createElement("bp-paper-canvas");
    canvas.blocks = structuredClone(page);
    canvas.acknowledgedSaves = true;
    let sent;
    canvas.addEventListener("bp-canvas-ops", ({ detail }) => { sent = detail; });
    document.body.append(canvas);
    await tick(5);
    const store = () => { page = saved(page, sent.ops); canvas.acknowledgeOps(sent.seq, true); };
    write(area(canvas), "");
    canvas.flushPendingChanges();
    store();
    area(canvas).blur();
    write(area(canvas), "b(2)");
    canvas.flushPendingChanges();
    store();
    canvas.undo();
    canvas.undo();
    canvas.flushPendingChanges();
    if (meanwhile === "language") write(canvas.querySelector(LANG), "js");
    canvas.discardInflightOps(sent.seq);
    if (meanwhile === "beside") { select(canvas, 1); canvas._editor.commands.insertContent("."); }
    canvas.resendPendingOps();
    canvas.flushPendingChanges();
    store();
    canvas.flushPendingChanges();
    assert.deepEqual(page[1], { ...block, ...(meanwhile === "language" && { lang: "js" }) }, meanwhile);
    assert.equal(canvas._pendingInput.refused.size, 0, "and once it is stored, that is over");
    canvas.remove();
  }
});
test("both codes emptied before one save are both saved so", async () => {
  const { canvas, server } = await open([paragraph("p-1", "Top"), code({ value: "one()", code: "two()", text: "" })]);
  write(area(canvas), "");
  area(canvas).dispatchEvent(new window.FocusEvent("focusout", { bubbles: true }));
  assert.equal(area(canvas).value, "two()");
  write(area(canvas), "");
  assert.deepEqual(server()[1], code({ value: "", code: "", text: "" }));
  canvas.remove();
});
test("a change the code block leaves out does not keep the page from saving", async () => {
  for (const inside of [false, true]) {
    const block = code({ code: "one()", text: "two()" });
    const { canvas, server } = await open([paragraph("p-1", "Top"), inside ? { id: "s-1", type: "section", title: "S", blocks: [block] } : block]);
    let at = null;
    canvas._editor.state.doc.descendants((node, pos) => { if (node.type.name === "bpCode") at = pos; });
    const { tr } = canvas._editor.state;
    canvas._editor.view.dispatch(tr.setNodeMarkup(at, undefined, { ...tr.doc.nodeAt(at).attrs, text: "nobody wrote this" }));
    canvas.flushPendingChanges();
    await savesOn(canvas, server, "Top");
    canvas.remove();
  }
  for (const odd of [{ value: null }, { value: { a: 1 } }, {}]) {
    const { canvas, server } = await open([paragraph("p-1", "Top"), { id: "s-1", type: "section", title: "S", blocks: [paragraph("q-1", "Side"), code(odd)] }]);
    write(area(canvas), "new");
    server();
    await savesOn(canvas, server, "Side");
    canvas.remove();
  }
});
test("a block with no code key at all is left as it is when somebody writes beside it", async () => {
  const block = code({ emphasis: [{ from: 1, tone: "fixed" }] });
  const bare = { id: "k-2", type: "code" };
  const { canvas, server } = await open([{ id: "s-1", type: "tabs", tabs: [{ id: "t-1", label: "One", blocks: [paragraph("q-1", "Side"), block, bare] }] }]);
  select(canvas, spot(canvas, "Side"));
  canvas._editor.commands.insertContent("!");
  assert.deepEqual(server()[0].tabs[0].blocks.slice(1), [block, bare]);
  canvas.remove();
});
test("cut and pasted elsewhere, then undone twice: what somebody else stored in the block in between stays", async () => {
  const start = [paragraph("p-1", "Top"), code({ value: "A" }), paragraph("p-2", "Last")];
  const { canvas, ops } = await open(start);
  const { view } = canvas._editor;
  canvas._editor.commands.setNodeSelection(view.state.doc.firstChild.nodeSize);
  const { dom, text } = view.serializeForClipboard(view.state.selection.content());
  canvas._editor.commands.deleteSelection();
  select(canvas, 1);
  paste(canvas, dom.innerHTML, text);
  let now;
  await others(canvas, () => { canvas.flushPendingChanges(); return saved(start, ops); }, (blocks) => { blocks.find(({ type }) => type === "code").text = "theirs()"; now = structuredClone(blocks); });
  const sent = ops.length;
  canvas.undo();
  canvas.undo();
  canvas.flushPendingChanges();
  assert.deepEqual(saved(now, ops.slice(sent)).find(({ type }) => type === "code"), code({ value: "A", text: "theirs()" }));
  canvas.remove();
});
test("two codes, the shown one emptied: undo brings it back after a save elsewhere, and after our own save comes twice", async () => {
  for (const frame of [(block) => [paragraph("p-1", "Top"), block], (block) => [paragraph("p-1", "Top"), { id: "s-1", type: "tabs", tabs: [{ id: "t-1", label: "One", blocks: [paragraph("q-1", "Side"), block] }] }]]) {
    const { canvas, server } = await open(frame(code({ value: "one()", text: "two()" })));
    write(area(canvas), "");
    await others(canvas, server, (blocks) => { blocks[0] = paragraph("p-1", "Theirs"); });
    await others(canvas, server, () => {});
    canvas.undo();
    let now;
    each(server(), (block) => { if (block.id === "k-1") now = block; });
    assert.deepEqual(now, code({ value: "one()", text: "two()" }));
    canvas.remove();
  }
});
test("a language tried and taken away again does not stop the page from saving", async () => {
  const { canvas, ops } = await open([paragraph("p-1", "Top")]);
  select(canvas, 1);
  paste(canvas, `<pre data-lang="">x</pre>`, "x");
  await tick(20);
  canvas.flushPendingChanges();
  const field = canvas.querySelector(LANG);
  write(field, "j");
  write(field, "");
  await tick(400);
  const sent = ops.length;
  select(canvas, spot(canvas, "Top"));
  canvas._editor.commands.insertContent("!");
  canvas.flushPendingChanges();
  assert.equal(JSON.stringify(ops.slice(sent)).includes("Top!"), true);
  canvas.remove();
});
test("a language that is no word is kept, and does not keep the page from opening", async () => {
  for (const lang of [5, { a: 1 }]) {
    const { canvas, server } = await open([paragraph("p-1", "Top"), code({ code: OLD, lang })]);
    assert.equal(area(canvas).value, OLD);
    write(area(canvas), "new");
    assert.deepEqual(server()[1], code({ code: "new", lang }));
    assert.deepEqual(stored(canvas), code({ code: "new", lang }), "so has a draft of the page");
    assert.deepEqual(realignAcrossCommits([code({ code: "a", lang })], [], [code({ value: "b" })]), [code({ code: "b", lang })]);
    canvas.remove();
  }
});
test("a pasted code block is a block of its own", async () => {
  for (const stamped of [false, true]) for (const carried of [{ code: "npm i", bpCodeRest: { id: "p-2" } }, { code: "npm i", bpCodeRest: { id: "k-1", type: "paragraph", locked: true, role: "title", code: "other()" } }, { text: { id: "p-2" }, code: "npm i", lang: 5, bpCodeRest: ["a"] }]) for (const where of ["Top", "Side"]) {
    const start = [paragraph("p-1", "Top"), paragraph("p-2", "Mine"), code({ value: "my()" }), { id: "s-1", type: "section", title: "S", blocks: [paragraph("q-1", "Side")] }];
    const { canvas, server } = await open(start);
    select(canvas, spot(canvas, where));
    const pre = document.createElement("pre");
    pre.setAttribute("data-bp-type", "code");
    if (stamped) {
      pre.setAttribute("data-pm-slice", "0 0 []");
      pre.setAttribute("data-bp-fragment", JSON.stringify([{ type: "bpCode", attrs: { bpId: null, bpType: "code", value: null, lang: null, ...carried } }]));
    } else pre.setAttribute("data-bp-code", JSON.stringify(carried));
    paste(canvas, pre.outerHTML, "npm i");
    await tick(20);
    const ids = [];
    const codes = [];
    each(server(), (block) => { ids.push(block.id); if (block.type === "code") codes.push(block); });
    assert.equal(new Set(ids).size, ids.length, JSON.stringify(ids));
    assert.equal(ids.length, 6);
    const [pasted] = codes.filter((block) => read(block) === "npm i");
    assert.deepEqual({ ...pasted, id: "" }, { id: "", type: "code", code: "npm i" });
    assert.ok(JSON.stringify(server()).includes("Mine"));
    canvas.remove();
  }
});
test("only the form that was written in is sent, and one an older copy of the block lacks is nobody's to remove", () => {
  const nodes = (body) => ({ type: "doc", content: runToTiptap([code(body)]).content });
  const sent = (was, is) => runToOps([code(was)], nodes(is)).map(({ patch }) => patch);
  assert.deepEqual(sent({ value: "a", code: "b", content: ["c"] }, { value: "a" }), []);
  assert.deepEqual(sent({ value: "theirs", code: "a" }, { code: "a" }), []);
  assert.deepEqual(sent({ value: "a", code: "theirs" }, { value: "b", code: "old" }), [{ value: "b" }]);
  assert.deepEqual(sent({ value: "a", code: "b" }, { value: "", code: "b" }), [{ value: "" }]);
  assert.deepEqual(sent({ value: "a", code: "b" }, { value: "", code: "" }), [{ value: "", code: "" }]);
  assert.deepEqual(sent({ value: "", code: "b" }, { value: " ", code: "b" }), [{ value: " " }]);
  const undone = (was, key) => { const doc = nodes({}); doc.content[0].attrs.bpCodeWrote = [key]; return runToOps([code(was)], doc).map(({ patch }) => patch); };
  assert.deepEqual(undone({ value: "a" }, "value"), [{ value: "" }]);
  assert.deepEqual(undone({ content: ["a"] }, "content"), [{ content: [] }]);
  assert.deepEqual(sent({ code: "a", lang: "js" }, { code: "b", lang: "js" }), [{ code: "b" }]);
  assert.deepEqual(sent({ code: "a", lang: "js" }, { code: "a" }), [{ lang: "" }]);
  const { content } = nodes({ value: "a", emphasis: [{ from: 1, tone: "fixed" }] });
  const known = (body) => reconcileServerEcho([code(body)], content).ownEcho;
  assert.equal(known({ value: "a", lang: "", emphasis: [{ from: 1, tone: "fixed" }] }), true);
  assert.equal(known({ value: "a" }), false);
  assert.equal(known({ value: "a", text: "b", emphasis: [{ from: 1, tone: "fixed" }] }), false);
});
test("a code block made here has its code in value", async () => {
  const { canvas, server } = await open([paragraph("p-1", "Top")]);
  canvas._editor.commands.insertContentAt(0, { type: "bpCode" });
  const made = server().find(({ type }) => type === "code");
  assert.deepEqual(made, { id: made.id, type: "code", value: "" });
  write(area(canvas), "new");
  assert.equal(server().find(({ type }) => type === "code").value, "new");
  canvas.remove();
});
test("source mode gives a fence what the block had last, and leaves a block written out whole alone", () => {
  const was = (tone) => code({ code: OLD, emphasis: [{ from: 1, tone }] });
  const typed = (body) => realignAcrossCommits([was("fixed")], [was("offending")], [{ id: "k-1", type: "code", ...body }])[0];
  assert.deepEqual(typed({ value: OLD }), was("offending"));
  const whole = { value: OLD, emphasis: [{ from: 2, tone: "comment" }] };
  assert.deepEqual(typed(whole), code(whole));
});
test("two codes: writing in the one leaves the other, in tabs, cut and paste and source mode too", async () => {
  const block = code({ value: "new()", code: OLD, text: "older()", content: [{ type: "text", value: OLD }] });
  const { canvas, server } = await open([paragraph("p-1", "Top"), block]);
  assert.equal(area(canvas).value, "new()");
  write(area(canvas), "newer()");
  assert.deepEqual(server()[1], { ...block, value: "newer()" });
  const shown = await source(canvas, (text) => text.replace("Top", "Hey"));
  for (const one of ["newer()", "npm start", "older()"]) assert.ok(shown.includes(one), one);
  assert.deepEqual(server()[1], { ...block, value: "newer()" });
  canvas.remove();
});
test("what somebody else stores in the block beside its shown code is taken in", async () => {
  for (const [mine, theirs] of [[{ value: OLD }, { value: OLD, code: "theirs()" }], [FORMS.value, { value: OLD, emphasis: [{ from: 2, tone: "offending" }] }]]) {
    const { canvas } = await open([paragraph("p-1", "Top"), code(mine)]);
    canvas._editor.view.dom.blur();
    canvas.applyServerBlocks([paragraph("p-1", "Top"), code(theirs)]);
    await tick(20);
    assert.deepEqual(stored(canvas), code(theirs));
    canvas.remove();
  }
});
test("code with a script in it, which the exact copy refuses, is cut and pasted with both its codes", async () => {
  for (const body of [{ value: "<script>go()</script>", code: "older()" }, { value: ["<script>go()</script>"], text: "older()", emphasis: [{ from: 1, tone: "fixed" }] }]) {
    const block = code(body);
    const { canvas, server } = await open([paragraph("p-1", "Top"), block]);
    const { view } = canvas._editor;
    canvas._editor.commands.setNodeSelection(view.state.doc.firstChild.nodeSize);
    const { dom, text } = view.serializeForClipboard(view.state.selection.content());
    canvas._editor.commands.deleteSelection();
    assert.equal(server().some(({ type }) => type === "code"), false);
    select(canvas, 1);
    paste(canvas, dom.innerHTML, text);
    await tick(20);
    const [back] = server().filter(({ type }) => type === "code");
    assert.deepEqual({ ...back, id: "k-1" }, block);
    canvas.remove();
  }
});
test("every shape in the readers' own list shows the same code here", async () => {
  for (const { name, block, source, content_present: present } of SHAPES) {
    const { canvas } = await open([{ ...block, id: "k-1" }]);
    if (present) assert.equal(area(canvas).value, source, name);
    else assert.equal(area(canvas).value.trim(), "", name);
    assert.deepEqual(stored(canvas), { ...block, id: "k-1" }, name);
    canvas.remove();
  }
});

await run(cases);
