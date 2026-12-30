import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";
import { JSDOM } from "./jsdom.mjs";
import { paperHookSource } from "./paper-hook-source.mjs";

const hooksSource = readFileSync(new URL("../../priv/static/assets/bp-paper-editor-hooks.js", import.meta.url), "utf8");
const dom = new JSDOM(`<!doctype html><body><main data-paper-doc-key="production:beta:fields" data-document-rev="opaque-1">
  <form id="form" phx-change="inner-change" phx-target="17" phx-hook="BarkparkFieldBridge" data-paper-field-flush>
    <input id="native" name="title" value="Before">
    <input name="request_id" value="real-field-value">
    <button id="add" type="button" phx-click="inner-array-op" phx-target="17" phx-value-action="add_row">Add</button>
    <div id="bridge" phx-hook="BarkparkFieldBridge">
      <input id="hidden" type="hidden" name="value" value="Before">
      <bp-rich-text-editor data-bridge-target="hidden"></bp-rich-text-editor>
    </div>
  </form>
</main></body>`, { url: "http://localhost/" });
const { window } = dom;
const context = vm.createContext({ window, document: window.document, CustomEvent: window.CustomEvent,
  Event: window.Event, FormData: window.FormData, setTimeout, clearTimeout });
vm.runInContext(hooksSource, context);
const hooks = window.BarkparkPaperEditorHooks;

const formEl = window.document.getElementById("form");
const bridgeEl = window.document.getElementById("bridge");
const picker = bridgeEl.querySelector("bp-rich-text-editor");
const hidden = window.document.getElementById("hidden");
const native = window.document.getElementById("native");
const pushes = [];
const replies = [];
let saveResultHandler;
const registeredEvents = [];
let removedHandler;
let documentRev = 1;
const finishSave = (push, saved) => saveResultHandler({
  request_id: push.payload.request_id,
  saved,
  ...(saved ? { rev: `opaque-${++documentRev}` } : {}),
});
const formBridge = {
  ...hooks.BarkparkFieldBridge,
  el: formEl,
  // The bridge registers its save-result handler; the exit coordinator it
  // joins also registers `bp:document-revision` (#21868). Record each by
  // name and route the one this test drives.
  handleEvent: (event, handler) => {
    registeredEvents.push(event);
    if (event === "bp:paper-field-save-result") {
      saveResultHandler = handler;
      return "save-result-ref";
    }
    return `${event}-ref`;
  },
  removeHandleEvent: (ref) => { removedHandler = ref; },
  pushEventTo: (target, event, payload) => {
    pushes.push({ target, event, payload });
    return new Promise((resolve, reject) => replies.push({ resolve, reject }));
  },
};
const pickerBridge = { ...hooks.BarkparkFieldBridge, el: bridgeEl };
formBridge.mounted();
pickerBridge.mounted();
assert.ok(
  registeredEvents.includes("bp:paper-field-save-result"),
  "the field bridge listens for its save result",
);
assert.equal(typeof saveResultHandler, "function");
let delegatedReaderClicks = 0;
formEl.closest("main").addEventListener("click", () => { delegatedReaderClicks += 1; });

const flush = (el) => {
  const pending = [];
  el.dispatchEvent(new window.CustomEvent("bp-flush-pending", {
    detail: { waitUntil: (promise) => pending.push(promise) },
  }));
  return pending;
};

try {
  let mirroredInputs = 0;
  hidden.addEventListener("input", () => { mirroredInputs += 1; });
  picker.dispatchEvent(new window.CustomEvent("bp-change", { bubbles: true, detail: { value: "Final value" } }));
  assert.equal(hidden.value, "Final value", "bp-change mirrors the final picker value");
  assert.equal(mirroredInputs, 1, "the form sees the mirrored native input event");

  assert.equal(flush(bridgeEl).length, 0, "the nested picker does not send a duplicate save");
  const firstWait = flush(formEl);
  assert.equal(pushes.length, 1, "the form hook pushes immediately at the View boundary");
  assert.equal(pushes[0].target, "17", "numeric LiveComponent CID is preserved");
  assert.equal(pushes[0].event, "inner-flush");
  assert.equal(pushes[0].payload.values.title, "Before");
  assert.equal(pushes[0].payload.values.value, "Final value");
  assert.equal(pushes[0].payload.values.request_id, "real-field-value", "field names cannot collide with the envelope");
  assert.match(pushes[0].payload.request_id, /^[0-9a-f-]{36}$/i);
  assert.equal(pushes[0].payload.if_rev, "opaque-1");
  assert.equal(firstWait.length, 1, "flush contributes the correlated parent result");

  const firstRequest = pushes[0].payload.request_id;
  let firstSettled = false;
  Promise.all(firstWait).then(() => { firstSettled = true; });
  replies.shift().resolve([{ status: "fulfilled", value: { reply: {} } }]);
  await Promise.resolve();
  await Promise.resolve();
  assert.equal(firstSettled, false, "the empty component reply is not persistence");
  saveResultHandler({ request_id: "unrelated-save", saved: true });
  await Promise.resolve();
  assert.equal(firstSettled, false, "an unrelated successful save cannot release View");
  finishSave(pushes[0], false);
  assert.deepEqual(await Promise.all(firstWait), [false], "the matching failed persistence blocks View");

  const retryWait = flush(formEl);
  assert.equal(pushes.length, 2, "the next View retries the still-dirty form");
  assert.equal(pushes[1].payload.request_id, firstRequest, "a transport retry retains its correlation id");
  replies.shift().resolve([{ status: "fulfilled", value: { reply: {} } }]);
  assert.equal(pushes[1].payload.if_rev, "opaque-1");
  finishSave(pushes[1], true);
  assert.deepEqual(await Promise.all(retryWait), [true]);
  assert.equal(flush(formEl).length, 0, "a confirmed form is a no-op on repeat flush");

  native.value = "Native final";
  native.dispatchEvent(new window.Event("input", { bubbles: true }));
  const nativeWait = flush(formEl);
  assert.equal(pushes[2].payload.values.title, "Native final", "native controls share the barrier");
  replies.shift().reject(new Error("disconnected"));
  assert.deepEqual(await Promise.all(nativeWait), [false], "a rejected send settles and restores dirty state");
  const finalWait = flush(formEl);
  assert.equal(finalWait.length, 1, "a later View retries after transport failure");
  replies.shift().resolve([{ status: "fulfilled", value: { reply: {} } }]);
  finishSave(pushes[3], true);
  assert.deepEqual(await Promise.all(finalWait), [true]);

  const add = window.document.getElementById("add");
  native.value = "Before array operation";
  native.dispatchEvent(new window.Event("input", { bubbles: true }));
  const clickAllowed = add.dispatchEvent(new window.MouseEvent("click", { bubbles: true, cancelable: true }));
  assert.equal(clickAllowed, false, "the reader bridge owns structural clicks before LiveView delegation");
  assert.equal(delegatedReaderClicks, 0, "the ordinary delegated click cannot duplicate the correlated operation");
  assert.equal(pushes[4].event, "inner-flush", "Studio saves the current field before array structure changes");
  assert.equal(pushes.length, 5, "the array operation waits for the field acknowledgement");
  replies.shift().resolve([{ status: "fulfilled", value: { reply: {} } }]);
  finishSave(pushes[4], true);
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.equal(pushes[5].event, "inner-array-op");
  assert.equal(pushes[5].payload.action, "add_row");
  const structuralWait = flush(formEl);
  assert.equal(structuralWait.length, 1, "View waits for an in-flight structural write");
  replies.shift().resolve([{ status: "fulfilled", value: { reply: {} } }]);
  finishSave(pushes[5], false);
  assert.deepEqual(await Promise.all(structuralWait), [false]);

  // A refused structural write remains the FIFO head. A later View retries the
  // exact request identity rather than minting a duplicate array operation.
  native.value = "After structural edit";
  const structuralRetry = flush(formEl);
  assert.equal(pushes[6].event, "inner-array-op");
  assert.equal(pushes[6].payload.request_id, pushes[5].payload.request_id);
  replies.shift().resolve([{ status: "fulfilled", value: { reply: {} } }]);
  finishSave(pushes[6], true);
  assert.deepEqual(await Promise.all(structuralRetry), [true]);

  formBridge.destroyed();
  pickerBridge.destroyed();
  assert.equal(removedHandler, "save-result-ref", "destroy removes the server event handler");
  assert.equal(flush(formEl).length, 0, "destroy removes the flush listener");
  console.log("PASS generic field bridge: correlated persistence, retry, native input, teardown");
} finally {
  formBridge.destroyed();
  pickerBridge.destroyed();
  window.close();
}

// One press of a row button keeps one `op_id`, whichever way it is sent again:
// a retry keeps the request id, Keep mine takes a new one. The server knows by
// it that the press is already in its list (`paper_field_block.ex`).
{
  const page = new JSDOM(`<!doctype html><body><main data-paper-doc-key="production:paper:rows" data-paper-rev="1">
    <div class="bp-paper-editor">
      <form id="rows" phx-change="inner-change" phx-target="17" phx-hook="BarkparkFieldBridge" data-paper-field-flush>
        <input name="[0]" value="A">
        <button type="button" phx-click="inner-array-op" phx-value-action="remove_row" phx-value-index="0">Remove</button>
      </form>
    </div>
  </main></body>`, { url: "http://localhost/" }).window;
  vm.runInContext(paperHookSource, vm.createContext({ window: page, document: page.document,
    CustomEvent: page.CustomEvent, Event: page.Event, FormData: page.FormData, setTimeout, clearTimeout, console }));
  const sent = [];
  let answer;
  const bridge = {
    ...page.BarkparkPaperEditorHooks.BarkparkFieldBridge,
    el: page.document.getElementById("rows"),
    handleEvent: (event, handler) => {
      if (event === "bp:paper-field-save-result") answer = handler;
      return event;
    },
    removeHandleEvent: () => {},
    pushEventTo: (_target, event, payload) => {
      sent.push({ event, ...payload });
      return Promise.resolve([{ status: "fulfilled", value: { reply: {} } }]);
    },
  };
  bridge.mounted();
  const settle = () => new Promise((resolve) => setTimeout(resolve, 5));
  const press = async () => {
    page.document.querySelector("#rows button").click();
    await settle();
  };
  const reply = async (result) => {
    answer({ request_id: sent.at(-1).request_id, ...result });
    await settle();
  };
  try {
    await press();
    assert.equal(sent.length, 1);
    await reply({ saved: false });
    bridge.el.dispatchEvent(new page.CustomEvent("bp-flush-pending", { detail: { waitUntil() {} } }));
    assert.equal(sent.length, 2, "a refused press is sent again");
    assert.equal(sent[1].request_id, sent[0].request_id);
    await reply({ saved: false, conflict: true, current_rev: 5 });
    page.document.querySelector('[data-bp-paper-conflict] [data-action="keep"]').click();
    await settle();
    assert.equal(sent.length, 3, "Keep mine sends it again");
    assert.equal(sent[2].if_rev, 5);
    assert.notEqual(sent[2].request_id, sent[0].request_id, "Keep mine takes a new request id");
    await reply({ saved: true, rev: 6 });
    await press();
    assert.equal(sent.length, 4, "a second press");
    assert.match(sent[0].op_id ?? "", /^[0-9a-f-]{36}$/i, "a press has an id of its own");
    assert.deepEqual(sent.map(({ op_id }) => op_id === sent[0].op_id), [true, true, true, false],
      "the same press keeps its id, a new press gets another");
    console.log("PASS row buttons: one press, one op_id");
  } finally {
    bridge.destroyed();
    page.close();
  }
}

// Enter in such a field: LiveView, the hooks and the drawn forms together.
await import("./__paper_field_enter.test.mjs");
