// task-fcbf22671c0c82df — the Studio field canvas hook (Hooks.BarkparkFieldCanvas,
// inline in root.html.heex) must send each batch at a known revision with a
// request id, and let the server's answer settle it. It sent {field, ops} only,
// so FieldBlocks.field_block_ops refused every batch from a browser session while
// the canvas counted it saved.
// Run: node ../paper-editor-host-tests/__field_canvas_hook.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { JSDOM } from "./jsdom.mjs";
import { window as real, paragraph, replay } from "../paper-editor/src/canvas/source-flush-mounted-harness.mjs";

const root = readFileSync(new URL("../../lib/barkpark_web/layouts/root.html.heex", import.meta.url), "utf8");
const start = root.indexOf("    Hooks.BarkparkFieldCanvas = {");
assert.ok(start > 0, "root.html.heex defines Hooks.BarkparkFieldCanvas");
const end = root.indexOf("\n    };\n", start) + "\n    };\n".length;
const source = root.slice(start, end);

function mount() {
  const dom = new JSDOM(`<div id="wrap" data-field="body" data-doc-key="doc-1" data-document-rev="rev-0"
    data-canvas-blocks='[]' data-canvas-vocabulary='{}' data-save-strings='{"Save paused":"Lagring satt på pause","Keep mine":"Behold mine","Not saved":"Ikke lagret"}'><bp-paper-canvas></bp-paper-canvas></div>`, { runScripts: "outside-only" });
  const { window } = dom;
  const wrap = window.document.getElementById("wrap");
  const wc = wrap.querySelector("bp-paper-canvas");
  const settled = [];
  wc.acknowledgeOps = (seq, saved) => settled.push(["ack", seq, saved]);
  wc.discardInflightOps = (seq, refusal) => settled.push(refusal === undefined ? ["discard", seq] : ["discard", seq, refusal]);
  wc.applyServerBlocks = () => {};
  const pushes = [];
  const handlers = {};
  window.customElements = { whenDefined: () => new Promise(() => {}) };
  window.eval("var Hooks = {};\n" + source + "\nwindow.__hook = Hooks.BarkparkFieldCanvas;");
  const hook = Object.assign(Object.create(window.__hook), {
    el: wrap,
    pushEvent: (event, payload, reply) => pushes.push({ event, payload, reply }),
    handleEvent: (event, fn) => (handlers[event] = fn),
  });
  hook.mounted();
  const emit = (ops, seq) => wc.dispatchEvent(new window.CustomEvent("bp-canvas-ops", { detail: { ops, seq }, bubbles: true }));
  const banner = () => wrap.querySelector("[data-field-save-state]");
  return { wc, hook, pushes, settled, handlers, emit, banner };
}

const OPS = [{ op: "append-block", block: { id: "p", type: "paragraph", content: [{ type: "text", value: "x" }] } }];
let passed = 0;
function test(name, run) { run(); console.log("PASS " + name); passed++; }

test("the canvas holds each batch until the server answers it", () => {
  const { wc } = mount();
  assert.equal(wc.acknowledgedSaves, true);
});

test("a batch carries the revision the field last saw and a request id; saved advances both", () => {
  const { pushes, settled, emit } = mount();
  emit(OPS, 1);
  assert.equal(pushes.length, 1);
  const { event, payload, reply } = pushes[0];
  assert.equal(event, "field-block-ops");
  assert.equal(payload.field, "body");
  assert.equal(payload.if_rev, "rev-0");
  assert.match(payload.request_id, /^field-body-/);
  reply({ saved: true, request_id: payload.request_id, rev: "rev-1" });
  assert.deepEqual(settled, [["ack", 1, true]]);
  emit(OPS, 2);
  assert.equal(pushes[1].payload.if_rev, "rev-1", "the next batch is sent at the saved revision");
  assert.notEqual(pushes[1].payload.request_id, payload.request_id);
});

test("a conflict (another save first) is held unsaved, said so, and never resent on its own", () => {
  const { pushes, settled, emit, banner } = mount();
  emit(OPS, 1);
  pushes[0].reply({ saved: false, conflict: true, current_rev: "rev-9", request_id: pushes[0].payload.request_id });
  assert.equal(pushes.length, 1, "no blind retry over the other save");
  assert.deepEqual(settled, [], "the batch stays held: neither saved nor dropped");
  assert.equal(banner().dataset.fieldSaveState, "conflict");
  assert.equal(banner().getAttribute("role"), "alert");
  assert.match(banner().textContent, /Lagring satt på pause/);
  emit(OPS, 2);
  assert.equal(pushes[1].payload.if_rev, "rev-0", "a later edit still carries the OLD revision, so it cannot land over the other save");
});

test("\"Keep mine\" is the only resend: at the current revision, and a save clears the banner", () => {
  const { pushes, settled, emit, banner } = mount();
  emit(OPS, 1);
  pushes[0].reply({ saved: false, conflict: true, current_rev: "rev-9", request_id: pushes[0].payload.request_id });
  const keep = banner().querySelector('button[data-action="keep"]');
  assert.equal(keep.textContent, "Behold mine");
  keep.click();
  assert.equal(pushes.length, 2);
  assert.equal(pushes[1].payload.if_rev, "rev-9");
  assert.deepEqual(pushes[1].payload.ops, OPS);
  pushes[1].reply({ saved: true, request_id: pushes[1].payload.request_id, rev: "rev-10" });
  assert.deepEqual(settled, [["ack", 1, true]]);
  assert.equal(banner(), null);
});

test("a refusal is shown as not saved, and the batch is dropped so later edits still flow", () => {
  const { pushes, settled, emit, banner } = mount();
  emit(OPS, 1);
  pushes[0].reply({ saved: false, request_id: pushes[0].payload.request_id });
  assert.deepEqual(settled, [["discard", 1]]);
  assert.equal(banner().dataset.fieldSaveState, "refused");
  assert.match(banner().textContent, /Ikke lagret/);
  emit(OPS, 2);
  pushes[1].reply({ saved: true, request_id: pushes[1].payload.request_id, rev: "rev-1" });
  assert.equal(banner(), null, "the next save that lands clears it");
});

test("a refused reply's validation reason reaches discardInflightOps", () => {
  const { pushes, settled, emit, banner } = mount();
  emit(OPS, 1);
  const reason = "paragraph/content/1/tone: must be one of positive, caution";
  pushes[0].reply({ saved: false, request_id: pushes[0].payload.request_id, reason });
  // The refusal object is built in the hook's realm (jsdom), so compare its JSON.
  assert.equal(JSON.stringify(settled), JSON.stringify([["discard", 1, { reason }]]));
  assert.equal(banner().dataset.fieldSaveState, "refused", "the generic notice still shows");
});

test("an answer to another request settles nothing", () => {
  const { pushes, settled, emit } = mount();
  emit(OPS, 1);
  pushes[0].reply({ saved: true, request_id: "someone-else", rev: "rev-x" });
  assert.deepEqual(settled, []);
});

test("the server echo's revision becomes the next if_rev", () => {
  const { pushes, handlers, emit } = mount();
  handlers["bp:field-canvas-update"]({ field: "body", doc_key: "doc-1", blocks: [], rev: "rev-echo" });
  emit(OPS, 1);
  assert.equal(pushes[0].payload.if_rev, "rev-echo");
});

// The line goes and comes back. LiveView refuses a hook's push while it is down, and
// drops the answer to one on its way: the callback is never called. Once the page has
// joined again and drawn, LiveView calls the hook's `reconnected`. The canvas holds
// the batch, and all that is written after it, until that batch is answered.
const rejoin = (hook) => hook.reconnected?.();

// First with the REAL canvas, in the frame the server draws, and a page that posts only
// while the line is up. As LiveView does, a save's answer draws the page before the hook
// hears of it: the first draft of a published document gives the field a new id, so its
// frame is taken out and a new one is put in, with what is stored.
const RealHook = new Function("window", "document", "customElements", `var Hooks = {};\n${source}\nreturn Hooks.BarkparkFieldCanvas;`)(real, real.document, real.customElements);
const tick = (ms = 0) => new Promise((resolve) => setTimeout(resolve, ms));
const DELAY = 350; // the canvas sends what is written 300 ms after it
const texts = (blocks) => blocks.map((block) => (block.content || []).map((node) => node.value).join(""));

async function open(blocks, { published = false } = {}) {
  const page = { blocks: structuredClone(blocks), rev: 0, draft: !published, up: true, posts: [], frames: 0 };
  const draw = () => {
    const wrap = real.document.createElement("div");
    Object.assign(wrap.dataset, {
      field: "body", docKey: page.draft ? "drafts.doc-1" : "doc-1", documentRev: `rev-${page.rev}`,
      canvasBlocks: JSON.stringify(page.blocks), saveStrings: "{}",
    });
    const canvas = real.document.createElement("bp-paper-canvas");
    wrap.append(canvas);
    real.document.body.append(wrap);
    const hook = Object.assign(Object.create(RealHook), {
      el: wrap,
      handleEvent() {},
      pushEvent(_event, payload, reply) { if (page.up) page.posts.push({ payload: structuredClone(payload), reply }); },
    });
    hook.mounted();
    page.frames += 1;
    Object.assign(page, { wrap, canvas, hook });
  };
  // The server takes the last post: `stored` false when the field was saved since its revision.
  page.store = () => {
    const { payload } = page.posts.at(-1);
    if (payload.if_rev !== `rev-${page.rev}`) return false;
    for (const op of payload.ops) replay(page.blocks, op);
    page.rev += 1;
    return true;
  };
  page.answer = () => {
    const { payload: { request_id }, reply } = page.posts.at(-1);
    if (!page.store()) return reply({ saved: false, conflict: true, current_rev: `rev-${page.rev}`, request_id });
    if (!page.draft) {
      page.draft = true;
      page.wrap.remove();
      page.hook.destroyed();
      draw();
    } else page.wrap.dataset.canvasBlocks = JSON.stringify(page.blocks);
    reply({ saved: true, rev: `rev-${page.rev}`, request_id });
  };
  // LiveView leaves an ignored frame as it is, but for its data attributes.
  page.line = (up) => {
    page.up = up;
    if (!up) return;
    page.wrap.dataset.canvasBlocks = JSON.stringify(page.blocks);
    rejoin(page.hook);
  };
  page.banner = () => page.wrap.querySelector("[data-field-save-state]");
  page.shown = () => texts(page.canvas.recoverySnapshot().blocks);
  const dispatch = (change) => {
    const { view } = page.canvas._editor;
    view.dispatch(change(view.state.tr, view.state));
  };
  page.write = (text) => dispatch((tr, { doc }) => tr.insertText(text, doc.content.size - 1));
  page.erase = (text) => dispatch((tr, { doc }) => tr.delete(doc.content.size - 1 - text.length, doc.content.size - 1));
  page.paragraph = (text) => dispatch((tr, { doc, schema }) => tr.insert(doc.content.size, schema.nodes.paragraph.create(null, schema.text(text))));
  draw();
  await tick(DELAY);
  return page;
}

async function live(name, run) {
  await run();
  real.document.body.replaceChildren();
  delete real.BarkparkDocMark;
  await tick();
  console.log("PASS " + name);
  passed++;
}

await live("a published document without a draft: all that was written while the line was down is stored, though the first answer draws the field anew", async () => {
  const page = await open([paragraph("p", "Saved.")], { published: true });
  page.line(false);
  page.write(" First.");
  await tick(DELAY);
  page.paragraph("Second.");
  await tick(DELAY);
  page.write(" Third."); // still within its delay when the line is back
  assert.equal(page.posts.length, 0);
  page.line(true);
  assert.equal(page.posts.length, 1);
  page.answer();
  await tick(DELAY);
  assert.equal(page.frames, 2, "the answer drew the field anew");
  assert.deepEqual(texts(page.blocks), ["Saved. First.", "Second. Third."], "what was written after the first batch was never sent, and the new frame does not show it");
  assert.deepEqual(page.shown(), texts(page.blocks));
});

await live("two batches written while the line was down go in one post, at the first one's revision and in its document", async () => {
  real.BarkparkDocMark = () => "the document it was written in";
  const page = await open([paragraph("p", "Saved.")]);
  page.line(false);
  page.write(" First.");
  await tick(DELAY);
  real.BarkparkDocMark = () => "another";
  page.write(" Second.");
  await tick(DELAY);
  page.line(true);
  assert.equal(page.posts.length, 1);
  const { payload } = page.posts[0];
  assert.deepEqual(payload.ops, [{ op: "patch-block", id: "p", patch: { content: paragraph("p", "Saved. First. Second.").content } }]);
  assert.equal(payload.if_rev, "rev-0");
  assert.equal(payload._bp_doc, "the document it was written in");
  page.answer();
  assert.equal(page.canvas.hasPendingChanges(), false);
  assert.equal(page.banner(), null, "a batch nobody answered was not refused");
  page.line(false);
  page.line(true);
  assert.equal(page.posts.length, 1, "saved: the next rejoin sends nothing");
  page.write(" Third.");
  await tick(DELAY);
  assert.equal(page.posts.length, 2);
  assert.equal(page.posts[1].payload.if_rev, "rev-1");
  assert.equal(page.posts[1].payload._bp_doc, "another");
  page.answer();
  assert.deepEqual(texts(page.blocks), ["Saved. First. Second. Third."]);
});

await live("a character still being composed does not hold the rest, and follows in its own batch", async () => {
  const page = await open([paragraph("p", "Saved.")]);
  page.line(false);
  page.write(" First.");
  await tick(DELAY);
  const editor = page.canvas._editor;
  editor.commands.setTextSelection(editor.state.doc.content.size - 1);
  editor.view.dom.dispatchEvent(new real.CompositionEvent("compositionstart", { bubbles: true, data: "" }));
  editor.commands.insertContent("に");
  page.line(true);
  assert.equal(page.posts.length, 1);
  page.answer();
  assert.deepEqual(texts(page.blocks), ["Saved. First."]);
  editor.view.dom.dispatchEvent(new real.CompositionEvent("compositionend", { bubbles: true, data: "に" }));
  await tick(DELAY + 150);
  assert.equal(page.posts.length, 2);
  page.answer();
  assert.deepEqual(texts(page.blocks), ["Saved. First.に"]);
});

await live("the first batch was stored and only its answer was lost: a conflict that is said, nothing stored twice", async () => {
  const page = await open([paragraph("p", "Saved.")]);
  page.paragraph("Second.");
  await tick(DELAY);
  assert.equal(page.posts.length, 1);
  assert.equal(page.store(), true);
  page.line(false);
  page.paragraph("Third.");
  await tick(DELAY);
  page.line(true);
  assert.equal(page.posts.length, 2);
  assert.equal(page.posts[1].payload.if_rev, "rev-0");
  assert.match(JSON.stringify(page.posts[1].payload.ops), /Second\..*Third\./);
  page.answer();
  assert.equal(page.banner().dataset.fieldSaveState, "conflict");
  assert.deepEqual(texts(page.blocks), ["Saved.", "Second."]);
  assert.deepEqual(page.shown(), ["Saved.", "Second.", "Third."]);
  page.line(false);
  page.line(true);
  assert.equal(page.posts.length, 2, "only the person's choice sends it");
});

for (const stored of [false, true]) {
  await live(`written and taken back before the line was back, the first batch ${stored ? "stored: said" : "not stored: nothing to send or say"}`, async () => {
    const page = await open([paragraph("p", "Saved.")]);
    page.write(" First.");
    await tick(DELAY);
    assert.equal(page.posts.length, 1);
    if (stored) page.store();
    page.line(false);
    page.erase(" First.");
    await tick(DELAY);
    page.line(true);
    assert.equal(page.posts.length, 1);
    assert.equal(page.banner()?.dataset.fieldSaveState, stored ? "conflict" : undefined);
    assert.deepEqual(page.shown(), ["Saved."]);
  });
}

await live("the choice was already up when the line went: the rejoin does not send past it", async () => {
  const page = await open([paragraph("p", "Saved.")]);
  page.write(" Mine.");
  await tick(DELAY);
  page.blocks[0] = paragraph("p", "Theirs.");
  page.rev += 1;
  page.answer();
  assert.equal(page.banner().dataset.fieldSaveState, "conflict");
  page.line(false);
  page.write(" More.");
  await tick(DELAY);
  page.line(true);
  assert.equal(page.posts.length, 1);
  assert.equal(page.banner().dataset.fieldSaveState, "conflict");
  assert.deepEqual(texts(page.blocks), ["Theirs."]);
  assert.deepEqual(page.shown(), ["Saved. Mine. More."]);
});

// The hook alone, with a stand-in for the canvas: let go of a batch and asked to send, it
// sends all it holds as a batch of its own.
const ALL = [...OPS, { op: "append-block", block: { id: "q", type: "paragraph", content: [{ type: "text", value: "y" }] } }];
function holding() {
  const page = mount();
  let seq = 1;
  page.wc.resendPendingOps = () => { page.emit(ALL, ++seq); return true; };
  return page;
}

test("what was written while the line was down, and all that came after it, is sent when it is back", () => {
  const { hook, wc, pushes, settled, emit, banner } = holding();
  const { window } = wc.ownerDocument.defaultView;
  window.BarkparkDocMark = () => "the document it was written in";
  emit(OPS, 1);
  window.BarkparkDocMark = () => "another";
  rejoin(hook);
  assert.equal(pushes.length, 2, "the batch nobody answered was never sent again");
  const { event, payload, reply } = pushes[1];
  assert.equal(event, "field-block-ops");
  assert.equal(payload.field, "body");
  assert.deepEqual(payload.ops, ALL);
  assert.equal(payload.if_rev, "rev-0", "at the revision it was written on, so it cannot land over another save");
  assert.equal(payload._bp_doc, "the document it was written in");
  assert.notEqual(payload.request_id, pushes[0].payload.request_id);
  reply({ saved: true, request_id: payload.request_id, rev: "rev-1" });
  assert.deepEqual(settled, [["discard", 1], ["ack", 2, true]], "the first batch is let go, and the one with everything is settled");
  assert.equal(banner(), null);
  rejoin(hook);
  assert.equal(pushes.length, 2, "saved: the next rejoin sends nothing");
});

test("the line goes again before the answer: all of it is sent once more", () => {
  const { hook, pushes, settled, emit } = holding();
  emit(OPS, 1);
  rejoin(hook);
  rejoin(hook);
  assert.equal(pushes.length, 3);
  assert.deepEqual(pushes[2].payload.ops, ALL);
  assert.equal(pushes[2].payload.if_rev, "rev-0");
  assert.deepEqual(settled, [["discard", 1], ["discard", 2]]);
});

test("somebody else saved the field while the line was down: held and said, not written over", () => {
  const { hook, pushes, settled, emit, banner } = holding();
  emit(OPS, 1);
  rejoin(hook);
  assert.equal(pushes.length, 2);
  pushes[1].reply({ saved: false, conflict: true, current_rev: "rev-9", request_id: pushes[1].payload.request_id });
  assert.deepEqual(settled, [["discard", 1]], "what was sent last stays held: neither saved nor dropped");
  assert.equal(banner().dataset.fieldSaveState, "conflict");
  rejoin(hook);
  assert.equal(pushes.length, 2, "only \"Keep mine\" sends it over the other save");
});

test("a batch that was answered, or none: the rejoin sends nothing", () => {
  for (const answer of [{ saved: true, rev: "rev-1" }, { saved: false }, { saved: false, conflict: true, current_rev: "rev-9" }]) {
    const { hook, pushes, emit } = holding();
    rejoin(hook);
    assert.equal(pushes.length, 0);
    emit(OPS, 1);
    pushes[0].reply({ ...answer, request_id: pushes[0].payload.request_id });
    rejoin(hook);
    assert.equal(pushes.length, 1, JSON.stringify(answer));
  }
});

real.close(); // its animation frames would keep the run open
console.log(`\n${passed} passed`);
