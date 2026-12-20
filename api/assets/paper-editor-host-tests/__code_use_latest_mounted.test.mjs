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
  return { first, second, choose: () => button.click(), settle, requests };
}

test("Use latest on A resyncs B without discarding B's code input", async t => {
  const { first, second, choose, settle, requests } = await review(t,
    [[code("a", "original")], [code("b", "before")]],
    [[code("a", "accepted")], [code("b", "remote")]]);
  const emitted = [];
  second.addEventListener("bp-canvas-ops", e => emitted.push(e.detail));
  type(second, "b", "other edit");
  choose();
  assert.deepEqual(liveTexts(first), ["accepted"]);
  assert.deepEqual(liveTexts(second), ["other edit"], "the survivor stays visible");
  assert.equal(second._pendingServerBlocks[0].value, "remote", "the divergent remote is held for review");
  settle();
  assert.deepEqual(emitted.map(e => e.ops), [[patch("b", "other edit")]]);
  assert.deepEqual(emitted[0].conflictBlocks, [code("b", "remote")]);
  assert.deepEqual(requests, [], "review before sending the divergent batch");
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
