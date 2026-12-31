// Mounted canvas, sortable footer and View. Only the server is simulated.
import assert from "node:assert/strict";
import { after, test } from "node:test";
import vm from "node:vm";
import { window } from "../paper-editor/src/canvas/source-flush-mounted-harness.mjs";
import { paperHookSource } from "./paper-hook-source.mjs";

vm.runInNewContext(paperHookSource, {
  window, document, customElements, CustomEvent, FormData: window.FormData, setTimeout, clearTimeout,
});
after(() => window.close());
const tick = () => new Promise(resolve => setImmediate(resolve));
const message = "Your changes were not saved. The settings for editing papers are missing here. Copy your text before you leave.";
const guarded = () => !window.dispatchEvent(new Event("beforeunload", { cancelable: true }));

async function open(t) {
  const blocks = ["Oak", "Elm"].map((value, i) =>
    ({ id: "p" + i, type: "paragraph", content: [{ type: "text", value }] }));
  const main = document.createElement("main");
  main.innerHTML = `<button id="paper-edit-toggle" data-editing="true" phx-click="paper-toggle-edit">View</button>
    <a href="/other">Other paper</a>
    <div class="bp-paper-editor" data-paper-doc-key="demo:paper:tree" data-paper-rev="1">
      <div id="paper-canvas-tree-run-0" phx-hook="BarkparkPaperCanvas" phx-update="ignore"
        data-canvas-blocks='${JSON.stringify(blocks)}'><bp-paper-canvas></bp-paper-canvas></div>
      <footer><span data-test-id="bp-paper-footer-save" role="status"></span></footer>
    </div>`;
  document.body.appendChild(main);
  const q = s => main.querySelector(s);
  const canvas = q("bp-paper-canvas"), requests = [], errors = [], handlers = new Map();
  let exits = 0;
  main.addEventListener("bp-error", e => errors.push(e.detail.error));
  function mount(name, el) {
    const hook = {
      ...window.BarkparkPaperEditorHooks[name], el,
      handleEvent: (key, fn) => handlers.set(key, fn),
      pushEvent(event, data) {
        if (event === "paper-toggle-edit") exits++;
        if (event !== "paper-ops") return Promise.resolve({});
        return new Promise((resolve, reject) => requests.push({ data, resolve, reject }));
      },
    };
    hook.mounted();
    return hook;
  }
  const bar = mount("BarkparkPaperSortable", q(".bp-paper-editor"));
  const view = mount("BarkparkPaperEditToggle", q("button"));
  const hook = mount("BarkparkPaperCanvas", canvas.parentElement);
  t.after(() => {
    for (const h of [hook, view, bar]) h.destroyed();
    main.remove();
  });
  await new Promise(resolve => setTimeout(resolve, 350));
  const editor = canvas._editor;
  function type(i, text) {
    const { doc, tr } = editor.state;
    const end = (i ? doc.child(0).nodeSize : 0) + doc.child(i).nodeSize - 1;
    editor.view.dispatch(tr.insertText(text, end));
    editor.view.dom.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
    canvas.flushPendingChanges();
  }
  const status = () => q('[role="status"]').textContent;
  async function accept(rev) {
    const { data, resolve } = requests.at(-1);
    for (const op of data.ops) Object.assign(blocks.find(b => b.id === op.id), op.patch);
    const request_id = data.request_id;
    handlers.get("bp:canvas-update")({ rev, request_id, runs: [{ run_id: "tree-run-0", blocks }] });
    resolve({ saved: true, request_id, rev });
    await tick();
    assert.equal(status(), "✓ Auto-saved");
    assert.equal(guarded(), false);
  }
  type(0, " leaf");
  await accept(2);
  type(0, " kite");
  assert.equal(requests.length, 2);
  const { data, resolve, reject } = requests[1];
  assert.equal(data.if_rev, 2);
  assert.equal(data.ops[0].patch.content[0].value, "Oak leaf kite");
  async function refuse() {
    type(1, " snow");
    assert.equal(requests.length, 2);
    resolve({ saved: false, request_id: data.request_id, changed: false, history_step: null,
      rejected: "paper_schema_missing", reason: message });
    await tick();
  }
  function retained() {
    assert.deepEqual([...editor.view.dom.querySelectorAll("p")].map(p => {
      const range = document.createRange();
      range.selectNodeContents(p);
      return range.toString();
    }), ["Oak leaf kite", "Elm snow"]);
    assert.ok(editor.view.dom.isConnected && guarded());
    assert.equal(exits, 0);
    assert.equal(requests.length, 2, "no retry or later write");
    assert.equal(status(), message);
    assert.doesNotMatch(main.textContent, /retry|auto-saved/i);
  }
  return { requests, accept, data, resolve, reject, refuse, retained, errors, hook, view, bar, blocks, q };
}

test("A: missing settings keep sent and unsent words with a copy warning", async t => {
  const p = await open(t);
  await p.refuse();
  p.retained();
  assert.deepEqual(p.errors, [message]);
});

test("B: View, server paint, reconnect and navigation protect the draft", async t => {
  const p = await open(t);
  await p.refuse();
  p.view.el.click();
  await tick();
  p.retained();
  p.hook.el.dataset.canvasBlocks = JSON.stringify(p.blocks);
  p.hook.el.dataset.paperRev = "2";
  p.q("footer span").textContent = "Save failed";
  p.hook.updated();
  p.bar.updated();
  p.retained();
  p.hook.disconnected();
  p.q("footer span").textContent = "✓ Auto-saved";
  p.hook.reconnected();
  await tick();
  p.retained();
  const click = new window.MouseEvent("click", { bubbles: true, cancelable: true });
  assert.equal(p.q("a").dispatchEvent(click), false);
  await tick();
  p.retained();
});

for (const failure of ["bare", "no reply"]) {
  test("C: " + failure + " still retries the same request and saves", async t => {
    const p = await open(t);
    if (failure === "bare") p.resolve({ saved: false, request_id: p.data.request_id });
    else p.reject(new Error("connection lost"));
    await tick();
    assert.ok(guarded());
    p.view.el.click();
    await tick();
    assert.equal(p.requests.length, 3);
    assert.deepEqual(p.requests[2].data, p.data);
    await p.accept(3);
  });
}
