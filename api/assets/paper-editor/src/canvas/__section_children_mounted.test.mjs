// __section_children_mounted.test.mjs — every block that can be stored in a section can stand there while the author works.
//
// A section, a fold-out and a row of steps or tabs take the same children. When a stored child was not among them, the
// editor refused the author's next change of the title, and no later save on the page went out.
import assert from "node:assert/strict";
import { mount, paragraph, run, select, window } from "./__mounted_canvas.mjs";
import { applyOps } from "./__section_saves_server.mjs";
import { hasOverlappingOps } from "./run-diff-utils.js";
import { CANVAS_CONTAINER_NODE_NAMES } from "./run-kinds.js";

const cases = [];
const test = (name, check) => cases.push([name, check]);
const words = (value) => [{ type: "text", value }];
const HOLDERS = {
  section: (blocks) => ({ id: "s", type: "section", title: "Title", blocks }),
  "fold-out": (blocks) => ({ id: "s", type: "expandable", summary: "Title", blocks }),
  steps: (blocks) => ({ id: "s", type: "steps", steps: [{ id: "row", title: "Title", blocks }] }),
  tabs: (blocks) => ({ id: "s", type: "tabs", tabs: [{ id: "row", label: "Title", blocks }] }),
};
const CHILDREN = {
  nothing: null,
  "a checklist": { type: "list", task: true, items: [{ content: words("one"), checked: false }] },
  "a quote": { type: "blockquote", content: words("one") },
  "a note": { type: "note", label: "Note", text: "one" },
  "a table": { type: "table", head: [], rows: [["one", "two"]] },
  "a link button": { type: "action", label: "Read", href: "/one" },
  "a diff": { type: "diff", diff: "+one" },
  "a file tree": { type: "filetree", text: "one" },
  "a figure": { type: "figure", caption: "One", child: { type: "image", src: "/one.png" } },
  "a task list": { type: "task-list", title: "One", query: { label: "one" } },
};
const TITLE = '[data-test-id="paper-section-title"], .bp-expandable__summary, [data-test-id="paper-step-title"], [data-test-id="paper-tab-title"]';

test("every block of the editor but the containers can stand in a section, a fold-out and a row", async () => {
  const { nodes } = (await mount())._editor.schema;
  const containers = new Set(Object.values(CANVAS_CONTAINER_NODE_NAMES));
  const blocks = Object.values(nodes).filter((node) => node.isInGroup("block") && !containers.has(node.name));
  assert.ok(blocks.length > 20, `${blocks.length} blocks`);
  for (const holder of ["bpSection", "bpExpandable", "bpStep", "bpTab"]) {
    const missing = blocks.filter((node) => !nodes[holder].contentMatch.matchType(node)).map((node) => node.name);
    assert.deepEqual(missing, [], `${holder} lacks these; add them to SECTION_CHILD_TYPES in section-node.js`);
    for (const name of containers) assert.equal(nodes[holder].contentMatch.matchType(nodes[name]), null, `${name} stays out of ${holder}`);
  }
});

for (const [holder, hold] of Object.entries(HOLDERS)) for (const [name, child] of Object.entries(CHILDREN)) {
  test(`the title above ${name} is saved, undone and saved again, and the rest of the page with it / ${holder}`, async () => {
    const blocks = [paragraph("p", "Top"), hold(child ? [{ id: "k", ...child }] : [])];
    const canvas = await mount({}, blocks);
    let stored = structuredClone(blocks), errors = 0;
    canvas.addEventListener("bp-error", () => { errors += 1; });
    canvas.addEventListener("bp-canvas-ops", (event) => { stored = applyOps(stored, event.detail.ops); });
    const title = (value) => {
      const control = canvas.querySelector(TITLE);
      if (control.matches("input, textarea")) control.value = value; else control.textContent = value;
      control.dispatchEvent(new window.Event("input", { bubbles: true }));
    };
    const kept = () => assert.deepEqual(canvas._rt(stored), canvas._rt(canvas.recoverySnapshot().blocks), "what is stored is what is shown");
    title("Other");
    assert.equal(canvas.flushPendingChanges(), true);
    assert.match(JSON.stringify(stored), /Other/);
    kept();
    canvas.undo();
    canvas.flushPendingChanges();
    assert.doesNotMatch(JSON.stringify(stored), /Other/);
    title("Third");
    select(canvas, 1);
    canvas._editor.commands.insertContent("LATER ");
    assert.equal(canvas.flushPendingChanges(), true);
    assert.match(JSON.stringify(stored), /LATER .*Third/);
    if (child) assert.match(JSON.stringify(stored), /one/i, "the child is still there");
    kept();
    assert.equal(errors, 0);
    assert.equal(canvas.hasPendingChanges(), false);
  });
}

// Every kind of change in every kind of child goes out as it would on the page itself: whole, whether or not the
// title goes with it. The diff of a child was once a list of its own, and a table, a widget or a new heading was not on it.
const cell = (text) => (canvas) => { let found; canvas._editor.state.doc.descendants((node, pos) => { if (node.isTextblock && node.textContent === text) found ??= pos; }); assert.ok(found, text); return found; };
const type = (text) => (canvas) => { select(canvas, cell(text)(canvas) + 1); canvas._editor.commands.insertContent("NEW "); };
const into = (text, turn) => (canvas) => { select(canvas, cell(text)(canvas) + 1); turn(canvas._editor.commands); };
const put = (selector, value = "NEW") => (canvas) => {
  const control = canvas.querySelector(selector);
  assert.ok(control, selector);
  if (control.matches("input, textarea")) control.value = value; else control.textContent = value;
  control.dispatchEvent(new window.Event("input", { bubbles: true }));
};
const heading = (commands) => commands.setHeading({ level: 2 }), prose = (commands) => commands.setParagraph();
const card = { type: "card", slots: { title: [{ type: "heading", text: "Card" }], body: [paragraph("b", "one")] } };
const widget = (kind) => ({ type: kind }), datum = (kind, key) => put(`[data-bp-type="${kind}"] .bp-fleet-edit-area`, JSON.stringify({ [key]: "NEW" }));
const CHANGES = [
  ["words in a table", CHILDREN["a table"], type("two")],
  ["words in a note", CHILDREN["a note"], type("one")],
  ["words in a quote", CHILDREN["a quote"], type("one")],
  ["words in a checklist", CHILDREN["a checklist"], type("one")],
  ["words in a card", card, type("one")],
  ["the words of a link button", CHILDREN["a link button"], put('[data-test-id="paper-action-label"]')],
  ["the caption of a figure", CHILDREN["a figure"], put(".bp-canvas-figure-caption-input")],
  ["a diff", CHILDREN["a diff"], put('[data-bp-type="diff"] .bp-canvas-technical-area')],
  ["a file tree", CHILDREN["a file tree"], put('[data-bp-type="filetree"] .bp-canvas-technical-area')],
  ["the title of a task list", CHILDREN["a task list"], put(".bp-canvas-tasklist-title")],
  ["the query of a task widget", widget("tasks"), datum("tasks", "label")],
  ["the data of a number widget", widget("stat"), datum("stat", "label")],
  ["a paragraph turned into a heading", { type: "paragraph", content: words("one") }, into("one", heading)],
  ["a heading turned into a paragraph", { type: "heading", level: 2, content: words("one") }, into("one", prose)],
  ["a quote turned into a heading", { type: "pullquote", content: words("one") }, into("one", heading)],
  ["a note turned into a heading", CHILDREN["a note"], into("one", heading)],
  ["a callout turned into a paragraph", { type: "callout", tone: "info", content: words("one") }, into("one", prose)],
  ["a card turned into a paragraph", card, into("one", prose)],
];
for (const [holder, hold] of Object.entries({ "the page": (blocks) => blocks[0], ...HOLDERS })) for (const [name, child, change] of CHANGES) for (const titled of holder === "the page" ? [false] : [false, true]) {
  test(`${name}${titled ? " and the title above it" : ""}: whole / ${holder}`, async () => {
    const blocks = [paragraph("p", "Top"), hold([{ id: "k", ...child }, paragraph("q", "Side")])];
    const canvas = await mount({}, blocks);
    let stored = structuredClone(blocks), errors = 0;
    canvas.addEventListener("bp-error", () => { errors += 1; });
    canvas.addEventListener("bp-canvas-ops", (event) => { stored = applyOps(stored, event.detail.ops); });
    const before = JSON.stringify(canvas.recoverySnapshot().blocks);
    change(canvas);
    if (titled) put(TITLE, "Other")(canvas);
    assert.notEqual(JSON.stringify(canvas.recoverySnapshot().blocks), before, "it is a change");
    assert.equal(canvas.flushPendingChanges(), true);
    assert.equal(errors, 0);
    assert.equal(canvas.hasPendingChanges(), false);
    const reads = (value) => JSON.parse(JSON.stringify(value), (key, each) => (each == null || each === "" || each === false ? undefined : each));
    assert.deepEqual(reads(canvas._rt(stored)), reads(canvas._rt(canvas.recoverySnapshot().blocks)), "what is stored is what is shown");
    if (titled) assert.match(JSON.stringify(stored), /Other/);
  });
}
// The same over several saves, with undo and redo between them. A patch never changes what kind of block the stored one
// is, so a block that is turned, and one that is turned back, are both sent whole.
const FOUR = { "the page": (blocks) => blocks, ...Object.fromEntries(["section", "fold-out"].map((name) => [name, (blocks) => [HOLDERS[name](blocks)]])) };
const TURNED = {
  "a paragraph": { type: "paragraph", content: words("one") },
  "a heading": { type: "heading", level: 2, content: words("one") },
  "a pull quote": { type: "pullquote", content: words("one") },
  "a callout": { type: "callout", tone: "warning", title: "Mind", content: words("one") },
  "a note": { ...CHILDREN["a note"], lead: "First" },
  "a card": { ...card, tone: "info" },
};
const TURNS = { "a heading": (commands) => commands.setHeading({ level: 3 }), "a paragraph": prose, "a list": (commands) => commands.toggleBulletList() };
const UNDO = (canvas) => canvas.undo(), REDO = (canvas) => canvas.redo();
for (const [holder, hold] of Object.entries(FOUR)) for (const [name, block] of Object.entries(TURNED)) for (const [turned, turn] of Object.entries(TURNS)) {
  if (name === turned) continue;
  test(`${name} turned into ${turned}, saved, undone, saved, written in, saved, all undone and redone: whole each time / ${holder}`, async () => {
    const blocks = [paragraph("p", "Top"), ...hold([{ id: "k", ...structuredClone(block) }, paragraph("q", "Side")])];
    const canvas = await mount({}, blocks);
    let stored = structuredClone(blocks), errors = 0;
    canvas.addEventListener("bp-error", () => { errors += 1; });
    canvas.addEventListener("bp-canvas-ops", (event) => { stored = applyOps(stored, event.detail.ops); });
    const reads = (value) => JSON.parse(JSON.stringify(value), (key, each) => (each == null || each === "" || each === false ? undefined : each));
    const kind = () => (holder === "the page" ? stored : stored[1].blocks).find((each) => each.id === "k")?.type; // a list is a new block
    const step = (change, what) => {
      change(canvas);
      canvas.flushPendingChanges();
      assert.equal(errors, 0, `${what}: nothing is held back`);
      assert.equal(canvas.hasPendingChanges(), false, `${what}: nothing is unsaved`);
      assert.deepEqual(reads(canvas._rt(stored)), reads(canvas._rt(canvas.recoverySnapshot().blocks)), `${what}: what is stored is what is shown`);
    };
    step(into("one", turn), "turned");
    assert.notEqual(kind(), block.type);
    step(UNDO, "undone");
    assert.equal(kind(), block.type, "it is stored as what it was");
    step(REDO, "redone");
    assert.notEqual(kind(), block.type);
    step(UNDO, "undone again");
    step(type("one"), "written in");
    assert.match(JSON.stringify(stored), /NEW /);
    step(UNDO, "the words undone");
    step(REDO, "the words redone");
    assert.match(JSON.stringify(stored), /NEW /);
    assert.equal(kind(), block.type);
  });
}
for (const [holder, hold] of Object.entries(FOUR)) for (const [name, way] of Object.entries({
  "turned into a paragraph and back": (canvas) => { into("one", prose)(canvas); into("one", heading)(canvas); },
  "turned into a quote and back": (canvas) => { into("one", (commands) => commands.setNode("pullquote"))(canvas); into("one", heading)(canvas); },
})) test(`a heading ${name}, words in another block saved, then words in the heading: they are read there / ${holder}`, async () => {
  const blocks = [paragraph("p", "Top"), ...hold([{ id: "k", type: "heading", level: 2, mine: "kept", content: words("one") }, paragraph("q", "Side")])];
  const canvas = await mount({}, blocks);
  let stored = structuredClone(blocks);
  canvas.addEventListener("bp-canvas-ops", (event) => { stored = applyOps(stored, event.detail.ops); });
  way(canvas);
  type("Side")(canvas);
  assert.equal(canvas.flushPendingChanges(), true);
  type("one")(canvas);
  assert.equal(canvas.flushPendingChanges(), true);
  assert.equal(canvas.hasPendingChanges(), false);
  const again = await mount({}, stored);
  cell("NEW one")(again);
  assert.match(JSON.stringify(stored), /"mine":"kept"/);
});
// Written in after the turn is saved: a turn that went out as a patch left a paragraph on the server, and the words after it
// went into a field that is not read there.
for (const [holder, hold] of Object.entries(FOUR)) for (const name of ["a paragraph", "a pull quote", "a callout"]) for (const last of ["written on", "emptied"]) {
  test(`${name} turned into a heading with the keys, saved, ${last}, saved: that is what is read, on the page and when it is opened again / ${holder}`, async () => {
    const blocks = [paragraph("p", "Top"), ...hold([{ id: "k", ...structuredClone(TURNED[name]) }, paragraph("q", "Side")])];
    const canvas = await mount({}, blocks);
    let stored = structuredClone(blocks), errors = 0;
    canvas.addEventListener("bp-error", () => { errors += 1; });
    canvas.addEventListener("bp-canvas-ops", (event) => { stored = applyOps(stored, event.detail.ops); });
    const { view } = canvas._editor;
    const keys = new window.KeyboardEvent("keydown", { key: "2", code: "Digit2", keyCode: 50, ctrlKey: true, altKey: true, bubbles: true, cancelable: true });
    select(canvas, cell("one")(canvas) + 1);
    assert.equal(view.someProp("handleKeyDown", (press) => press(view, keys)), true);
    assert.equal(canvas.flushPendingChanges(), true);
    const from = cell("one")(canvas) + 1;
    if (last === "emptied") view.dispatch(view.state.tr.delete(from, from + 3));
    else { select(canvas, from + 3); canvas._editor.commands.insertContent(" LATER"); }
    assert.equal(canvas.flushPendingChanges(), true);
    assert.equal(errors, 0);
    assert.equal(canvas.hasPendingChanges(), false);
    canvas.applyServerBlocks(structuredClone(stored));
    view.dom.dispatchEvent(new window.FocusEvent("blur"));
    const block = (holder === "the page" ? stored : stored[1].blocks).find((each) => each.id === "k");
    const words = last === "emptied" ? "" : "one LATER";
    assert.equal(block.type, "heading");
    // The reader takes `content` first, and `text` where there is none.
    assert.equal(block.content?.length ? block.content.map((run) => run.value).join("") : block.text ?? "", words);
    for (const shown of [canvas, await mount({}, stored)]) {
      const read = [];
      shown._editor.state.doc.descendants((node) => { if (node.attrs.bpId === "k") read.push([node.type.name, node.attrs.level, node.textContent]); });
      assert.deepEqual(read, [["heading", 2, words]]);
    }
  });
}
test("a patch where the block was turned into another is not the change: held", async () => {
  for (const hold of Object.values(FOUR)) {
    const canvas = await mount({}, [paragraph("p", "Top"), ...hold([{ id: "k", ...TURNED["a callout"] }, paragraph("q", "Side")])]);
    const sent = [], diff = canvas._ro;
    canvas.addEventListener("bp-canvas-ops", (event) => { sent.push(event.detail.ops); });
    canvas._ro = (...args) => diff.apply(canvas, args)?.map((op) => (op.op === "replace-block" ? { op: "patch-block", id: op.id, patch: { content: op.block.content } } : op));
    into("one", heading)(canvas);
    assert.equal(canvas.flushPendingChanges(), false);
    assert.equal(sent.length, 0);
    assert.equal(canvas.hasPendingChanges(), true);
    canvas._ro = diff;
    assert.equal(canvas.flushPendingChanges(), true);
    assert.deepEqual(sent.flat().map(({ op, id, block }) => [op, id, block.type]), [["replace-block", "k", "heading"]]);
  }
});

// A section or a fold-out in a section is carried as it is stored, and through the API it may be stored without a list.
const STORED = {
  "a fold-out without a list": { type: "expandable", summary: "More" },
  "a fold-out with null for its list": { type: "expandable", summary: "More", blocks: null },
  "a fold-out with null for its children": { type: "expandable", summary: "More", children: null },
  "a fold-out with an empty list": { type: "expandable", summary: "More", blocks: [] },
  "a fold-out with text for a block": { type: "expandable", summary: "More", blocks: ["one"] },
  "a fold-out with null for a block": { type: "expandable", summary: "More", children: [null, paragraph("z", "deep")] },
  "text for a block": "one",
  "a section without a list": { type: "section", title: "More" },
  "a section with null for its list": { type: "section", title: "More", blocks: null },
  "a section with text for a block": { type: "section", title: "More", blocks: ["one", 7, ["two"]] },
};
for (const [holder, hold] of Object.entries(FOUR).filter(([name]) => name !== "the page")) for (const [name, block] of Object.entries(STORED)) {
  test(`${name}, the title above it and words beside it: saved, and it stays as it is stored / ${holder}`, async () => {
    const stands = typeof block === "string" ? block : { id: "k", ...block };
    const blocks = [paragraph("p", "Top"), ...hold([structuredClone(stands), paragraph("q", "Side")])];
    const canvas = await mount({}, blocks);
    let stored = structuredClone(blocks), errors = 0;
    canvas.addEventListener("bp-error", () => { errors += 1; });
    canvas.addEventListener("bp-canvas-ops", (event) => { stored = applyOps(stored, event.detail.ops); });
    for (const [change, says] of [[put(TITLE, "Other"), /Other/], [type("Side"), /NEW Side/], [UNDO, null], [REDO, /NEW Side/], [(canvas) => { select(canvas, 1); canvas._editor.commands.insertContent("LATER "); }, /LATER Top/]]) {
      change(canvas);
      assert.equal(canvas.flushPendingChanges(), true);
      assert.equal(errors, 0, "nothing is held back");
      assert.equal(canvas.hasPendingChanges(), false);
      if (says) assert.match(JSON.stringify(stored), says);
    }
    assert.deepEqual(stored[1].blocks[0], stands);
  });
}

test("a block turned into another keeps its place in the grid of its section", async () => {
  const canvas = await mount({}, [{ id: "s", type: "section", title: "Title", layout: { mode: "grid", tracks: 3 }, blocks: [{ ...paragraph("k", "one"), span: 2, order: 1 }, paragraph("q", "two")] }]);
  const sent = [];
  canvas.addEventListener("bp-canvas-ops", (event) => { sent.push(...event.detail.ops); });
  into("one", heading)(canvas);
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(sent.map(({ op, id, block }) => [op, id, block.type, block.span, block.order]), [["replace-block", "k", "heading", 2, 1]]);
});
test("another's change is weighed also where a fold-out holds no list, or something that is no block", () => {
  const page = [{ id: "s", type: "section", blocks: [null, "one", { id: "k", type: "expandable", children: null }, paragraph("q", "Side")] }];
  const ops = [{ op: "patch-block", id: "q", patch: { content: words("NEW") } }];
  assert.equal(hasOverlappingOps(ops, page, page), false);
  assert.equal(hasOverlappingOps(ops, page, [{ ...page[0], blocks: [null, paragraph("q", "theirs")] }]), true);
});
await run(cases);
