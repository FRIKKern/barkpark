// Run the Studio conflict coordinator and both canvas hooks. Only the transport
// is simulated. A refused save opens review while another edit is still private.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { after, test } from "node:test";
import vm from "node:vm";
import { window, liveTexts } from "../paper-editor/src/canvas/source-flush-mounted-harness.mjs";
import { DEBOUNCE_MS } from "../paper-editor/src/contract.js";

vm.runInNewContext(readFileSync(new URL("../../priv/static/assets/bp-paper-editor-hooks.js", import.meta.url), "utf8"),
  { window, document, customElements, CustomEvent, FormData: window.FormData, setTimeout, clearTimeout });
after(() => window.close());

const code = (id, value) => ({ type: "code", id, value });
const patch = (id, value) => ({ op: "patch-block", id, patch: { value } });
const area = (canvas, id) => canvas._editor.view.nodeDOM(canvas._topLevelPos(id)).querySelector("textarea");
function type(canvas, id, value) {
  const input = area(canvas, id);
  input.value = value;
  input.dispatchEvent(new window.Event("input", { bubbles: true }));
}

async function review(t, initial, latest) {
  const main = document.createElement("main");
  main.className = "bp-paper-editor";
  main.dataset.paperDocKey = "production:paper:code-test";
  main.dataset.paperRev = "1";
  document.body.appendChild(main);
  const requests = [];
  const runs = initial.map((blocks, index) => {
    const el = document.createElement("div");
    el.id = "paper-canvas-run-" + index;
    el.setAttribute("phx-hook", "BarkparkPaperCanvas");
    el.dataset.paperDocKey = main.dataset.paperDocKey;
    el.dataset.paperRev = "1";
    el.dataset.canvasDataset = "production";
    el.dataset.canvasBlocks = JSON.stringify(blocks);
    const canvas = document.createElement("bp-paper-canvas");
    el.appendChild(canvas);
    main.appendChild(el);
    const handlers = new Map();
    const hook = {
      ...window.BarkparkPaperEditorHooks.BarkparkPaperCanvas, el,
      handleEvent: (name, handler) => handlers.set(name, handler),
      pushEvent: (name, payload) => name === "paper-ops"
        ? new Promise(resolve => requests.push({ index, payload, resolve }))
        : Promise.resolve({}),
    };
    hook.mounted();
    return { canvas, hook, handlers };
  });
  t.after(() => {
    for (const { hook } of runs) hook.destroyed();
    main.remove();
  });
  await new Promise(resolve => setTimeout(resolve, 350));
  const [first, second] = runs.map(run => run.canvas);
  type(first, "a", "review");
  first.flushPendingChanges();
  assert.equal(requests.length, 1);
  const refused = requests.shift();
  assert.deepEqual(refused.payload.ops, [patch("a", "review")]);
  const snapshot = { rev: 2, runs: latest.map((blocks, index) => ({ run_id: "run-" + index, blocks })) };
  for (const run of runs) run.handlers.get("bp:canvas-update")(snapshot);
  refused.resolve({ saved: false, request_id: refused.payload.request_id, conflict: true, current_rev: 2 });
  await new Promise(resolve => setTimeout(resolve, 0));
  const button = main.querySelector('[data-bp-paper-conflict] [data-action="latest"]');
  assert.ok(button, "the refused patch offers Use latest");
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const settle = () => {
    t.mock.timers.tick(DEBOUNCE_MS);
    t.mock.timers.tick(DEBOUNCE_MS);
  };
  const acknowledge = async (request, rev) => {
    request.resolve({ saved: true, request_id: request.payload.request_id, rev });
    await new Promise(resolve => setImmediate(resolve));
  };
  return { first, second, choose: () => button.click(), settle, requests, acknowledge };
}

test("Use latest on A resyncs B without discarding B's code input", async t => {
  const { first, second, choose, settle, requests } = await review(t,
    [[code("a", "original")], [code("b", "before")]],
    [[code("a", "accepted")], [code("b", "remote")]]);
  type(second, "b", "other edit");
  choose();
  assert.deepEqual(liveTexts(first), ["accepted"]);
  assert.deepEqual(liveTexts(second), ["remote"], "the other run actually resynced");
  settle();
  assert.deepEqual(requests.map(r => [r.index, r.payload.ops]), [[1, [patch("b", "other edit")]]]);
});

test("an insertion that reuses B's control sends B's edit synchronously to B", async t => {
  const b = code("b", "original");
  const { first, choose, settle, requests, acknowledge } = await review(t,
    [[b, code("a", "original")]], [[code("new", "inserted"), b, code("a", "accepted")]]);
  const old = area(first, "b");
  type(first, "b", "keep");
  type(first, "a", "discard");
  choose();
  assert.equal(area(first, "new"), old, "ProseMirror took over the old textarea");
  assert.equal(old.value, "inserted");
  assert.deepEqual(requests.flatMap(r => r.payload.ops), [patch("b", "keep")]);
  assert.equal(requests[0].payload.if_rev, 2);
  assert.deepEqual(liveTexts(first), ["inserted", "keep", "accepted"]);
  await acknowledge(requests[0], 3);
  assert.deepEqual(first.blocks, [code("new", "inserted"), code("b", "keep"), code("a", "accepted")]);
  settle();
  assert.equal(requests.length, 1);
});

test("Use latest discards typing on A even when A already has the accepted attrs", async t => {
  const { first, choose, settle, requests } = await review(t,
    [[code("a", "original")]], [[code("a", "review"), code("new", "inserted")]]);
  type(first, "a", "discard");
  choose();
  settle();
  assert.deepEqual(requests.map(r => r.payload.ops), []);
  assert.equal(area(first, "a").value, "review");
  assert.deepEqual(liveTexts(first), ["review", "inserted"]);
});

test("two reused controls keep both edits in Studio's acknowledged save order", async t => {
  const b = code("b", "before b");
  const c = code("c", "before c");
  const { first, choose, requests, acknowledge, settle } = await review(t,
    [[b, c, code("a", "original")]], [[code("new", "inserted"), b, c, code("a", "accepted")]]);
  type(first, "b", "edit b");
  type(first, "c", "edit c");
  choose();
  assert.deepEqual(requests.flatMap(r => r.payload.ops), [patch("b", "edit b")]);
  assert.deepEqual(liveTexts(first), ["inserted", "edit b", "edit c", "accepted"]);
  await acknowledge(requests[0], 3);
  assert.deepEqual(requests[1].payload.ops, [patch("c", "edit c")]);
  assert.equal(requests[1].payload.if_rev, 3);
  await acknowledge(requests[1], 4);
  settle();
  assert.equal(requests.length, 2);
  assert.deepEqual(first.blocks.map(block => block.value), liveTexts(first));
});
