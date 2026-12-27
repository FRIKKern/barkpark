// Mounted acknowledgement, navigation protection, stable identity and draft recovery regressions.

import assert from "node:assert/strict";
import { JSDOM } from "./jsdom.mjs";
import { paperHookSource as hooksSource } from "./paper-hook-source.mjs";
import vm from "node:vm";
import { closeHistory, undoDepth } from "../paper-editor/node_modules/@tiptap/pm/dist/history/index.js";

const dom = new JSDOM("<!doctype html><html><head></head><body></body></html>", {
  pretendToBeVisual: true,
  url: "http://localhost/",
});
const { window } = dom;
for (const name of [
  "customElements", "CustomEvent", "document", "DOMParser", "Element", "Event",
  "EventTarget", "HTMLElement", "KeyboardEvent", "MutationObserver", "Node",
  "NodeFilter", "Selection", "Text",
]) {
  globalThis[name] = window[name];
}
globalThis.window = window;
Object.defineProperty(globalThis, "navigator", {
  configurable: true,
  value: window.navigator,
});
globalThis.getComputedStyle = window.getComputedStyle.bind(window);
globalThis.requestAnimationFrame = window.requestAnimationFrame.bind(window);
globalThis.cancelAnimationFrame = window.cancelAnimationFrame.bind(window);
globalThis.CSS ||= { escape: (value) => String(value) };
window.BP_PAPER_EDITOR_NO_INJECT = true;
// jsdom has no Range layout. ProseMirror 1.42 measures a text Range when
// focus() scrolls the caret into view, so give it empty rects.
window.Range.prototype.getClientRects ||= () => [];
window.Range.prototype.getBoundingClientRect ||= () => ({ top: 0, left: 0, right: 0, bottom: 0, width: 0, height: 0 });
const navigationEvents = new window.EventTarget();
const navigationTraversals = [];
const navigationResults = [];
let navigationIndex;
Object.defineProperty(window, "navigation", {
  configurable: true,
  value: {
    addEventListener: navigationEvents.addEventListener.bind(navigationEvents),
    removeEventListener: navigationEvents.removeEventListener.bind(navigationEvents),
    get currentEntry() {
      return Number.isFinite(navigationIndex) ? { index: navigationIndex } : null;
    },
    traverseTo: (key) => {
      navigationTraversals.push(key);
      return navigationResults.shift() || {
        committed: Promise.resolve(),
        finished: Promise.resolve(),
      };
    },
  },
});

const { BpPaperCanvas } = await import("../paper-editor/src/canvas/index.js");
const { DEBOUNCE_MS } = await import("../paper-editor/src/contract.js");
const { slashTypeToNode } = await import("../paper-editor/src/canvas/slash-insert.js");
assert.equal(customElements.get("bp-paper-canvas"), BpPaperCanvas);

const seededDom = new JSDOM("<!doctype html>", { url:"http://localhost/studio/papers/seed-41" });
seededDom.window.history.replaceState(
  {position:41, type:"patch", id:"main"},
  "",
  "/studio/papers/seed-41",
);
vm.runInContext(hooksSource, vm.createContext({
  window:seededDom.window,
  document:seededDom.window.document,
  customElements:seededDom.window.customElements,
  CustomEvent:seededDom.window.CustomEvent,
  FormData:seededDom.window.FormData,
  setTimeout,
  clearTimeout,
}));
seededDom.window.history.pushState(null, "", "/studio/papers/seed-42");
assert.equal(seededDom.window.history.state.__bpPaperHistoryPosition, 42,
  "an existing Phoenix position seeds the owned counter before fallback zero");
seededDom.window.close();

const context = vm.createContext({ window, document, customElements, CustomEvent,
  FormData: window.FormData, setTimeout, clearTimeout });
assert.equal(window.history.state, null, "the browser starts with Phoenix's join sentinel");
vm.runInContext(hooksSource, context);
assert.equal(window.history.state, null,
  "loading editor hooks must not consume Phoenix's null-state initialization sentinel");
window.history.replaceState(
  {position:41, type:"patch", id:"main", foreign:"kept"},
  "",
  "/studio/papers/owned-41",
);
assert.deepEqual(
  {position:window.history.state.position, type:window.history.state.type,
    id:window.history.state.id, foreign:window.history.state.foreign,
    owned:window.history.state.__bpPaperHistoryPosition},
  {position:41, type:"patch", id:"main", foreign:"kept", owned:41},
  "Phoenix's initial replace establishes the owned counter without losing fields",
);
const foreignHistoryState = new Map([["foreign", 42]]);
window.history.replaceState(foreignHistoryState, "", "/studio/papers/foreign-state");
assert.ok(window.history.state instanceof Map,
  "non-record foreign history state remains its original structured-clone type");
assert.equal(window.history.state.get("foreign"), 42);
assert.equal(window.history.state.__bpPaperHistoryPosition, undefined,
  "non-record foreign history state remains unowned");
window.history.replaceState(
  {position:41, type:"patch", id:"main", foreign:"kept"},
  "",
  "/studio/papers/owned-41",
);
const hooks = window.BarkparkPaperEditorHooks;
const paragraph = (id, value) => ({id, type: "paragraph", content: [{type: "text", value}]});
const tick = () => new Promise(resolve => setTimeout(resolve, 0));

async function blurRichEditor(canvas, label) {
  const editor = canvas._editor;
  const target = editor.view.dom;
  assert.equal(document.activeElement, target, `${label}: native focus before release`);
  assert.equal(editor.isFocused, true, `${label}: editor focus before release`);
  // Tiptap schedules DOM blur through requestAnimationFrame. A fixed 30ms sleep
  // can run before that callback. Await the actual event, then its next task:
  // the production canvas's ancestor blur listener queues settlement first.
  await new Promise((resolve, reject) => {
    const onBlur = () => setTimeout(() => { clearTimeout(timeout); resolve(); }, 0);
    const timeout = setTimeout(() => {
      target.removeEventListener("blur", onBlur);
      reject(new Error(`${label}: native blur was not delivered`));
    }, 2000);
    target.addEventListener("blur", onBlur, { once: true });
    editor.commands.blur();
  });
  assert.notEqual(document.activeElement, target, `${label}: native focus released`);
  assert.equal(editor.isFocused, false, `${label}: editor observed native blur`);
}


async function mount({ revision, blocks = [paragraph("original", "Original")] } = {}) {
  const main = document.createElement("main");
  main.className = "bp-paper-editor";
  if (revision != null) {
    main.dataset.paperDocKey = "paper-overlap-probe";
    main.dataset.paperRev = String(revision);
  }
  main.innerHTML = `<button id="paper-edit-toggle" data-editing="true">View</button>
    <a href="/studio/papers/b" data-phx-link="patch">Paper B</a>
    <button type="button" phx-click="paper-delete-block">Delete</button>
    <button type="button" phx-click="paper-move-block">Move</button>
    <button type="button" phx-click="paper-materialize-slot">Materialize</button>
    <button type="button" phx-click="paper-unbind-property">Unbind</button>
    <button type="button" phx-click="inner-array-op">Array</button>
    <form phx-submit="paper-add-block"><select name="block-type"><option>paragraph</option></select></form>
    <div id="paper-canvas-probe-run-0" phx-hook="BarkparkPaperCanvas"><bp-paper-canvas></bp-paper-canvas></div>`;
  const wrapper = main.querySelector("[phx-hook]");
  if (revision != null) {
    wrapper.dataset.paperDocKey = main.dataset.paperDocKey;
    wrapper.dataset.paperRev = String(revision);
  }
  wrapper.dataset.canvasBlocks = JSON.stringify(blocks);
  wrapper.dataset.canvasDataset = "production";
  document.body.appendChild(main);
  const canvas = wrapper.querySelector("bp-paper-canvas");
  const navigation = main.querySelector("a");
  const deleteButton = main.querySelector('[phx-click="paper-delete-block"]');
  const moveButton = main.querySelector('[phx-click="paper-move-block"]');
  const materializeButton = main.querySelector('[phx-click="paper-materialize-slot"]');
  const unbindButton = main.querySelector('[phx-click="paper-unbind-property"]');
  const arrayButton = main.querySelector('[phx-click="inner-array-op"]');
  const addForm = main.querySelector('[phx-submit="paper-add-block"]');
  let navigations = 0;
  const actions = [];
  navigation.addEventListener("click", event => { event.preventDefault(); navigations++; });
  for (const button of [deleteButton, moveButton, materializeButton, unbindButton, arrayButton]) {
    button.addEventListener("click", event => {
      event.preventDefault();
      actions.push(button.getAttribute("phx-click"));
    });
  }
  addForm.addEventListener("submit", event => {
    event.preventDefault();
    actions.push(addForm.getAttribute("phx-submit"));
  });
  const handlers = new Map();
  const requests = [];
  const hook = {...hooks.BarkparkPaperCanvas, el: wrapper,
    handleEvent: (name, fn) => handlers.set(name, fn),
    pushEvent: (name, payload) => {
      if (name === "paper-ops") {
        return new Promise((resolve, reject) => requests.push({payload, resolve, reject}));
      }
      // The caret (paper-selection) is presence, not a document action.
      if ((name.startsWith("paper-") && name !== "paper-selection") || name === "inner-array-op") {
        actions.push(name);
      }
      return Promise.resolve({saved:true, request_id:payload.request_id});
    },
  };
  hook.mounted();
  let toggles = 0;
  const toggle = {...hooks.BarkparkPaperEditToggle, el: main.querySelector("button"),
    pushEvent: () => { toggles++; return Promise.resolve({}); }};
  toggle.mounted();
  await new Promise(resolve => setTimeout(resolve, 350));
  assert.equal(requests.length, 0);
  return {canvas, requests, main, hook, navigation, deleteButton, moveButton,
    materializeButton, unbindButton, arrayButton, addForm, actions,
    click: () => toggle.el.dispatchEvent(new window.MouseEvent("click", {bubbles:true, cancelable:true})),
    toggles: () => toggles,
    navigations: () => navigations,
    echo: (blocks, { retained_leases, retained_lease_overflow, ...meta } = {}) => handlers.get("bp:canvas-update")({
      ...meta,
      runs: [{
        run_id: "probe-run-0",
        blocks,
        ...(retained_leases === undefined ? {} : { retained_leases }),
        ...(retained_lease_overflow === undefined ? {} : { retained_lease_overflow }),
      }],
    }),
    update: () => hook.updated(),
    close: () => { toggle.destroyed(); hook.destroyed(); main.remove(); },
  };
}
function insert(canvas, value) {
  canvas._editor.commands.insertContentAt(canvas._editor.state.doc.content.size, {
    type: "paragraph", attrs: {bpId: null, bpType: "paragraph"}, content: [{type:"text",text:value}],
  });
}
function append(canvas, text) {
  canvas._editor.view.dispatch(canvas._editor.state.tr.insertText(text,
    canvas._editor.state.doc.content.size - 1));
}
function textOf(canvas) { return canvas._editor.state.doc.textContent; }
function inserted(batch) { return batch.payload.ops.find(op => op.op === "insert-after" || op.op === "append-block").block; }
function resolveSaved(request, saved) {
  request.resolve({saved, request_id: request.payload.request_id});
}
function beforeUnloadPrevented() {
  const event = new window.Event("beforeunload", {cancelable:true});
  window.dispatchEvent(event);
  return event.defaultPrevented;
}
async function waitFor(predicate, message) {
  for (let attempt = 0; attempt < 100; attempt++) {
    if (predicate()) return;
    await new Promise(resolve => setTimeout(resolve, 0));
  }
  assert.fail(message);
}

try {
  const cleanExit = await mount();
  assert.equal(beforeUnloadPrevented(), false, "a clean editor installs no active unload guard");
  cleanExit.navigation.click();
  assert.equal(cleanExit.navigations(), 1, "clean Studio patch navigation is not delayed");
  cleanExit.close();

  const navigation = await mount();
  append(navigation.canvas, " before navigation");
  await new Promise(resolve => setTimeout(resolve, DEBOUNCE_MS - 1));
  assert.equal(navigation.canvas.hasPendingChanges(), true,
    "the guard sees a local edit one millisecond before its debounce fires");
  assert.equal(beforeUnloadPrevented(), true, "dirty content activates beforeunload protection");
  navigation.navigation.click();
  assert.equal(navigation.navigations(), 0, "Studio A→B patch waits for persistence");
  assert.equal(navigation.requests.length, 1, "navigation synchronously flushes the debounce");
  resolveSaved(navigation.requests[0], true);
  await tick();
  assert.equal(navigation.navigations(), 1, "the original Studio patch replays once after acknowledgement");
  assert.equal(beforeUnloadPrevented(), false, "the unload guard clears after exact acknowledgement");
  navigation.close();

  const refusedNavigation = await mount();
  append(refusedNavigation.canvas, " must remain local");
  refusedNavigation.navigation.click();
  assert.equal(refusedNavigation.requests.length, 1);
  resolveSaved(refusedNavigation.requests[0], false);
  await tick();
  refusedNavigation.hook.reconnected();
  await tick();
  assert.equal(refusedNavigation.requests.length, 1,
    "reconnect never replays an application-level save refusal");
  assert.equal(refusedNavigation.navigations(), 0, "a failed save never replays navigation");
  assert.match(textOf(refusedNavigation.canvas), /must remain local/,
    "failed navigation preserves the exact mounted editor text");
  assert.equal(refusedNavigation.canvas.isConnected, true);
  assert.equal(beforeUnloadPrevented(), true, "failed persistence keeps unload protection active");
  refusedNavigation.close();

  // The server read the operations and said no: the same batch can never be
  // saved, so it must not hold back what the author writes next.
  const definiteNo = await mount({ revision: 7 });
  const footer = document.createElement("span");
  footer.dataset.testId = "bp-paper-footer-save";
  footer.setAttribute("role", "status");
  definiteNo.main.append(footer);
  const notSaved = "This edit was not saved. Your text is still here.";
  const refuse = request => request.resolve({ saved: false, request_id: request.payload.request_id,
    rejected: "type_mismatch", reason: notSaved });
  const sentText = request => JSON.stringify(request.payload.ops);
  append(definiteNo.canvas, " one");
  assert.equal(definiteNo.canvas.flushPendingChanges(), true);
  append(definiteNo.canvas, " two");
  await new Promise(resolve => setTimeout(resolve, DEBOUNCE_MS + 50));
  assert.equal(definiteNo.requests.length, 1, "later typing waits behind the save in flight");
  refuse(definiteNo.requests[0]);
  await tick();
  assert.equal(definiteNo.requests.length, 2, "later typing goes out when the refused batch is released");
  assert.notEqual(definiteNo.requests[1].payload.request_id, definiteNo.requests[0].payload.request_id);
  assert.equal(definiteNo.requests[1].payload.if_rev, 7, "a refusal does not move the revision");
  assert.match(sentText(definiteNo.requests[1]), /Original one two/, "as a fresh diff from the saved text");
  refuse(definiteNo.requests[1]);
  await new Promise(resolve => setTimeout(resolve, DEBOUNCE_MS + 50));
  assert.equal(definiteNo.requests.length, 2, "a second no is not answered with another try");
  assert.match(textOf(definiteNo.canvas), /Original one two/, "the words stay on the page");
  assert.equal(footer.textContent, notSaved, "the author is told the edit was not saved");
  assert.equal(beforeUnloadPrevented(), true, "unsaved words keep unload protection active");
  definiteNo.navigation.click();
  assert.equal(definiteNo.requests.length, 3, "leaving asks once more with a fresh diff");
  refuse(definiteNo.requests[2]);
  await tick();
  assert.equal(definiteNo.requests.length, 3);
  assert.equal(definiteNo.navigations(), 0, "and a no keeps the author on the page");
  append(definiteNo.canvas, " three");
  assert.equal(definiteNo.canvas.flushPendingChanges(), true);
  assert.match(sentText(definiteNo.requests[3]), /Original one two three/, "the next edit carries all of it");
  definiteNo.requests[3].resolve({ saved: true, request_id: definiteNo.requests[3].payload.request_id, rev: 8 });
  await tick();
  assert.equal(beforeUnloadPrevented(), false, "an accepted save settles every word");
  assert.equal(footer.textContent, "✓ Auto-saved");
  append(definiteNo.canvas, " four");
  assert.equal(definiteNo.canvas.flushPendingChanges(), true);
  refuse(definiteNo.requests[4]);
  await tick();
  assert.equal(footer.textContent, notSaved);
  definiteNo.canvas._editor.commands.undo();
  definiteNo.canvas.flushPendingChanges();
  assert.doesNotMatch(textOf(definiteNo.canvas), /four/);
  assert.equal(definiteNo.requests.length, 5, "taking the refused words back sends nothing");
  assert.equal(footer.textContent, "", "and the notice goes with them");
  assert.equal(beforeUnloadPrevented(), false);
  definiteNo.close();

  // Two runs of one paper. The server refuses the words written in the first and
  // takes the ones in the second. The footer it renders is about the save it just
  // answered, so the page must not leave "Auto-saved" there over unsaved words.
  for (const refusal of ["halted", "type_mismatch"]) {
    const paper = await mount({ revision: 7, blocks: [paragraph("first", "First")] });
    const saveText = document.createElement("span");
    saveText.dataset.testId = "bp-paper-footer-save";
    saveText.setAttribute("role", "status");
    const secondRun = document.createElement("div");
    secondRun.id = "paper-canvas-probe-run-1";
    secondRun.setAttribute("phx-hook", "BarkparkPaperCanvas");
    secondRun.dataset.canvasBlocks = JSON.stringify([paragraph("second", "Second")]);
    secondRun.dataset.canvasDataset = "production";
    secondRun.innerHTML = "<bp-paper-canvas></bp-paper-canvas>";
    paper.main.append(secondRun, saveText);
    const secondHook = {...hooks.BarkparkPaperCanvas, el: secondRun, handleEvent() {},
      pushEvent: paper.hook.pushEvent};
    secondHook.mounted();
    const editorRoot = {...hooks.BarkparkPaperSortable, el: paper.main};
    editorRoot.mounted();
    await new Promise(resolve => setTimeout(resolve, 350));
    const secondCanvas = secondRun.querySelector("bp-paper-canvas");

    let revision = 7;
    let answered = 0;
    let shown = [];
    const answerAll = async () => {
      while (answered < paper.requests.length) {
        const { payload, resolve } = paper.requests[answered++];
        const refused = payload.ops.some(op => op.id === "first");
        // LiveView patches the footer and calls updated() before the reply lands.
        saveText.textContent = refused ? "Save failed" : "✓ Auto-saved";
        editorRoot.updated();
        shown.push(saveText.textContent);
        resolve(refused
          ? { saved: false, request_id: payload.request_id, rejected: refusal, reason: "Refused." }
          : { saved: true, request_id: payload.request_id, rev: ++revision });
        await tick();
        shown.push(saveText.textContent);
      }
    };

    append(secondCanvas, " one");
    assert.equal(secondCanvas.flushPendingChanges(), true);
    await answerAll();
    assert.equal(saveText.textContent, "✓ Auto-saved", `${refusal}: control: every word is saved`);

    shown = [];
    append(paper.canvas, " refused");
    assert.equal(paper.canvas.flushPendingChanges(), true);
    await answerAll();
    append(secondCanvas, " two");
    assert.equal(secondCanvas.flushPendingChanges(), true);
    await answerAll();
    assert.match(textOf(paper.canvas), /First refused/, `${refusal}: the refused words stay on the page`);
    assert.equal(beforeUnloadPrevented(), true, `${refusal}: and are still unsaved`);
    // A halt releases the queue, so the second run is really saved after it.
    if (refusal === "halted") assert.equal(revision, 9);
    assert.deepEqual(shown.filter(text => text.includes("Auto-saved")), [],
      `${refusal}: the footer never says saved while the first run is not`);
    secondHook.destroyed();
    editorRoot.destroyed();
    paper.close();
  }

  // The notice about a refused edit stays until that edit is saved or taken back,
  // whatever else is saved meanwhile. `paint` plays LiveView: it patches the footer
  // for the save just answered and calls updated() before the reply lands.
  const twoRuns = async () => {
    const paper = await mount({ revision: 7, blocks: [paragraph("first", "First")] });
    const status = document.createElement("span");
    status.dataset.testId = "bp-paper-footer-save";
    status.setAttribute("role", "status");
    const run = document.createElement("div");
    run.id = "paper-canvas-probe-run-1";
    run.setAttribute("phx-hook", "BarkparkPaperCanvas");
    run.dataset.canvasBlocks = JSON.stringify([paragraph("second", "Second")]);
    run.dataset.canvasDataset = "production";
    run.innerHTML = "<bp-paper-canvas></bp-paper-canvas>";
    paper.main.append(run, status);
    const runHook = {...hooks.BarkparkPaperCanvas, el: run, handleEvent() {},
      pushEvent: paper.hook.pushEvent};
    runHook.mounted();
    const root = {...hooks.BarkparkPaperSortable, el: paper.main};
    root.mounted();
    await new Promise(resolve => setTimeout(resolve, 350));
    let revision = 7;
    const paint = text => { status.textContent = text; root.updated(); };
    const answer = async (text, reply) => {
      const { payload, resolve } = paper.requests.at(-1);
      paint(text);
      resolve({ request_id: payload.request_id, ...reply });
      await tick();
    };
    return {
      first: paper.canvas,
      second: run.querySelector("bp-paper-canvas"),
      requests: paper.requests,
      footer: () => status.textContent,
      patched: () => root.updated(),
      write: (canvas, text) => {
        const sent = paper.requests.length;
        append(canvas, text);
        assert.equal(canvas.flushPendingChanges(), true);
        assert.equal(paper.requests.length, sent + 1, `"${text}" is sent at once`);
      },
      takeBack: canvas => {
        canvas._editor.commands.undo();
        canvas.flushPendingChanges();
      },
      save: () => answer("✓ Auto-saved", { saved: true, rev: ++revision }),
      refuse: rejected => answer("Save failed", { saved: false, rejected,
        reason: rejected === "halted" ? "A paper cannot be emptied." : notSaved }),
      conflict: () => answer("Save failed", { saved: false, conflict: true, current_rev: revision + 1 }),
      drop: async () => {
        paper.requests.at(-1).reject(new Error("connection lost"));
        await tick();
      },
      reconnect: () => runHook.reconnected(),
      close: () => { runHook.destroyed(); root.destroyed(); paper.close(); },
    };
  };

  for (const [refusal, notice] of [["type_mismatch", notSaved], ["halted", "Save failed"]]) {
    const page = await twoRuns();
    page.write(page.second, " one");
    page.patched();
    assert.equal(page.footer(), "Saving…", `${refusal}: control: a save under way says so`);
    await page.save();
    assert.equal(page.footer(), "✓ Auto-saved", `${refusal}: control: every word is saved`);

    page.write(page.first, " refused");
    await page.refuse(refusal);
    assert.equal(page.footer(), notice, `${refusal}: control: the author is told`);
    page.write(page.second, " two");
    page.patched();
    assert.equal(page.footer(), notice, `${refusal}: the notice stays while another run is saving`);
    await page.save();
    assert.equal(page.footer(), notice, `${refusal}: and after that run is saved`);
    page.patched();
    assert.equal(page.footer(), notice, `${refusal}: and after the next patch`);
    assert.match(textOf(page.first), /First refused/, `${refusal}: the refused words stay on the page`);
    assert.equal(beforeUnloadPrevented(), true, `${refusal}: and keep unload protection active`);

    page.write(page.first, " mended");
    assert.match(JSON.stringify(page.requests.at(-1).payload.ops), /First refused mended/);
    await page.save();
    assert.equal(page.footer(), "✓ Auto-saved", `${refusal}: the notice goes when the words are saved`);
    assert.equal(beforeUnloadPrevented(), false);
    page.write(page.second, " three");
    page.patched();
    assert.equal(page.footer(), "Saving…", `${refusal}: and later saves read as before`);
    await page.save();
    assert.equal(page.footer(), "✓ Auto-saved");
    page.close();
  }

  // A pause is about every word on the page, so it shows over the notice about one
  // refused edit. The notice is back when the pause is over.
  for (const [refusal, notice] of [["type_mismatch", notSaved], ["halted", "Save failed"]]) {
    const page = await twoRuns();
    page.write(page.first, " refused");
    await page.refuse(refusal);
    assert.equal(page.footer(), notice, `${refusal}: control: the author is told`);

    page.write(page.second, " offline");
    const lost = page.requests.at(-1);
    await page.drop();
    assert.equal(page.footer(), "Save paused — retry required.", `${refusal}: a lost connection shows over the notice`);
    page.patched();
    assert.equal(page.footer(), "Save paused — retry required.", `${refusal}: and stays after a patch`);
    page.reconnect();
    assert.notEqual(page.requests.at(-1), lost, `${refusal}: control: the lost save is sent again`);
    assert.equal(page.requests.at(-1).payload.request_id, lost.payload.request_id);
    await page.save();
    assert.equal(page.footer(), notice, `${refusal}: the notice is back when the retry is saved`);
    assert.equal(beforeUnloadPrevented(), true, `${refusal}: the refused words are still unsaved`);

    const form = document.createElement("form");
    form.className = "bp-paper-edit-form";
    form.setAttribute("phx-change", "paper-block-autosave");
    form.innerHTML = '<input name="block_id" value="toc"><input name="title" required value="">';
    page.first.closest("main").append(form);
    const title = form.querySelector('[name="title"]');
    title.dispatchEvent(new window.Event("input", { bubbles: true }));
    assert.equal(page.footer(), "Unsaved changes — fix invalid fields.", `${refusal}: so does an invalid field`);
    title.value = "Contents";
    title.dispatchEvent(new window.Event("input", { bubbles: true }));
    assert.equal(page.footer(), notice, `${refusal}: and the notice is back when the field is right`);
    page.close();
  }

  const bothRefused = await twoRuns();
  bothRefused.write(bothRefused.first, " no");
  await bothRefused.refuse("type_mismatch");
  bothRefused.write(bothRefused.second, " neither");
  await bothRefused.refuse("type_mismatch");
  assert.equal(bothRefused.footer(), notSaved);
  bothRefused.takeBack(bothRefused.second);
  assert.equal(textOf(bothRefused.second), "Second");
  assert.equal(bothRefused.footer(), notSaved, "one refused edit is taken back, the other is still unsaved");
  assert.equal(beforeUnloadPrevented(), true);
  bothRefused.takeBack(bothRefused.first);
  assert.equal(textOf(bothRefused.first), "First");
  assert.equal(bothRefused.footer(), "", "the notice goes with the last of them");
  assert.equal(beforeUnloadPrevented(), false);
  assert.equal(bothRefused.requests.length, 2, "taking words back sends nothing");
  bothRefused.close();

  // The author takes everything back while the save is under way, and then the
  // server says no. Nothing is unsaved, so no notice may stay in the footer.
  const invalidField = "Unsaved changes — fix invalid fields.";
  const afterTakenBack = {};
  const overInvalidField = {};
  for (const refusal of ["type_mismatch", "halted"]) {
    const page = await twoRuns();
    page.write(page.first, " refused");
    page.takeBack(page.first);
    assert.equal(page.requests.length, 1, `${refusal}: control: the save is still under way`);
    await page.refuse(refusal);
    afterTakenBack[refusal] = page.footer();
    assert.equal(textOf(page.first), "First", `${refusal}: the page shows what the author left there`);
    assert.equal(page.requests.length, 1, `${refusal}: nothing is left to send`);
    assert.equal(beforeUnloadPrevented(), false, `${refusal}: nothing is unsaved`);
    page.close();

    const pageWithForm = await twoRuns();
    const form = document.createElement("form");
    form.className = "bp-paper-edit-form";
    form.setAttribute("phx-change", "paper-block-autosave");
    form.innerHTML = '<input name="block_id" value="toc"><input name="title" required value="">';
    pageWithForm.first.closest("main").append(form);
    form.querySelector('[name="title"]').dispatchEvent(new window.Event("input", { bubbles: true }));
    assert.equal(pageWithForm.footer(), invalidField, `${refusal}: control: the field is invalid`);
    pageWithForm.write(pageWithForm.first, " refused");
    pageWithForm.takeBack(pageWithForm.first);
    await pageWithForm.refuse(refusal);
    overInvalidField[refusal] = pageWithForm.footer();
    assert.equal(beforeUnloadPrevented(), true, `${refusal}: the invalid field is still unsaved`);
    pageWithForm.close();
  }
  assert.deepEqual(afterTakenBack, { type_mismatch: "", halted: "" },
    "a refused edit that is already taken back leaves the footer empty");
  assert.deepEqual(overInvalidField, { type_mismatch: invalidField, halted: invalidField },
    "and an invalid field shows again");

  // The other way round: the notice stays for words that are still refused, here
  // or in another run, and a conflict shows over it.
  for (const [refusal, notice] of [["type_mismatch", notSaved], ["halted", "Save failed"]]) {
    const page = await twoRuns();
    page.write(page.first, " refused");
    page.takeBack(page.first);
    await page.refuse(refusal);
    page.write(page.first, " again");
    await page.refuse(refusal);
    page.patched();
    assert.equal(page.footer(), notice, `${refusal}: words that are still refused keep their notice`);
    assert.match(textOf(page.first), /First again/, `${refusal}: and stay on the page`);
    assert.equal(beforeUnloadPrevented(), true, `${refusal}: and keep unload protection active`);

    page.write(page.second, " neither");
    page.takeBack(page.second);
    await page.refuse(refusal);
    assert.equal(textOf(page.second), "Second");
    assert.equal(page.footer(), notice, `${refusal}: taking back one refused edit keeps the notice of the other`);
    assert.equal(beforeUnloadPrevented(), true, `${refusal}: which is still unsaved`);

    page.write(page.second, " changed elsewhere");
    await page.conflict();
    page.patched();
    assert.equal(page.footer(), "Save paused — review required.", `${refusal}: a conflict shows over the notice`);
    assert.match(textOf(page.first), /First again/, `${refusal}: and no words are lost`);
    page.close();
  }

  const structural = await mount();
  append(structural.canvas, " before delete");
  structural.deleteButton.click();
  assert.deepEqual(structural.actions, [], "delete waits behind the content save");
  assert.equal(structural.requests.length, 1);
  resolveSaved(structural.requests[0], true);
  await tick();
  assert.deepEqual(structural.actions, ["paper-delete-block"],
    "delete replays once only after the acknowledged content write");
  append(structural.canvas, " before move");
  structural.moveButton.click();
  assert.deepEqual(structural.actions, ["paper-delete-block"], "move also waits for save");
  assert.equal(structural.requests.length, 2);
  resolveSaved(structural.requests[1], true);
  await tick();
  assert.deepEqual(structural.actions, ["paper-delete-block", "paper-move-block"]);

  for (const [control, expected] of [
    [structural.materializeButton, "paper-materialize-slot"],
    [structural.unbindButton, "paper-unbind-property"],
    [structural.arrayButton, "inner-array-op"],
  ]) {
    append(structural.canvas, ` before ${expected}`);
    control.click();
    assert.equal(structural.actions.includes(expected), false,
      `${expected} waits for pending content`);
    const request = structural.requests.at(-1);
    resolveSaved(request, true);
    await tick();
    assert.equal(structural.actions.at(-1), expected,
      `${expected} replays once after acknowledgement`);
  }

  for (const submitEvent of ["paper-add-block", "paper-add-property"]) {
    structural.addForm.setAttribute("phx-submit", submitEvent);
    append(structural.canvas, ` before ${submitEvent} Enter submit`);
    structural.addForm.dispatchEvent(new window.SubmitEvent("submit", {
      bubbles:true, cancelable:true,
    }));
    assert.equal(structural.actions.includes(submitEvent), false,
      `${submitEvent} Enter submit waits for pending content`);
    resolveSaved(structural.requests.at(-1), true);
    await tick();
    assert.equal(structural.actions.at(-1), submitEvent,
      `${submitEvent} submit replays once after acknowledgement`);
    assert.equal(structural.actions.filter(action => action === submitEvent).length, 1);
  }
  structural.close();

  // The owned counter starts from Phoenix's existing 41, then remains the
  // traversal authority even when a later foreign field also says position.
  window.history.replaceState(
    {position:41, type:"patch", id:"main", foreign:"base"},
    "",
    "/studio/papers/owned-41",
  );
  window.history.pushState(null, "", "/studio/papers/owned-42");
  assert.equal(window.history.state.__bpPaperHistoryPosition, 42,
    "a null push is marked at Phoenix position + 1");
  window.history.replaceState(
    {position:999, type:"patch", id:"main", foreign:"preserved"},
    "",
    "/studio/papers/owned-42",
  );
  assert.equal(window.history.state.__bpPaperHistoryPosition, 42);
  assert.equal(window.history.state.position, 999);
  assert.equal(window.history.state.foreign, "preserved");
  const ownedBack = await mount();
  append(ownedBack.canvas, " before owned mixed-position back");
  window.history.back();
  await waitFor(() => ownedBack.requests.length === 1,
    "owned position 42 should restore exactly one step before saving Back");
  assert.equal(window.location.pathname, "/studio/papers/owned-42");
  resolveSaved(ownedBack.requests[0], true);
  await waitFor(() => window.location.pathname === "/studio/papers/owned-41",
    "owned Back should replay exactly -1 after acknowledgement");
  ownedBack.close();
  const ownedForward = await mount();
  append(ownedForward.canvas, " before owned mixed-position forward");
  window.history.forward();
  await waitFor(() => ownedForward.requests.length === 1,
    "owned position 41 should restore exactly one step before saving Forward");
  assert.equal(window.location.pathname, "/studio/papers/owned-41");
  resolveSaved(ownedForward.requests[0], true);
  await waitFor(() => window.location.pathname === "/studio/papers/owned-42",
    "owned Forward should replay exactly +1 after acknowledgement");
  ownedForward.close();

  // The Navigation API fires before a traversal commits. Cancel it while dirty,
  // then traverse to the exact destination key only after the save barrier.
  const navigationBack = await mount();
  append(navigationBack.canvas, " before Navigation API back");
  const navigationBackEvent = new window.Event("navigate", { cancelable:true });
  Object.defineProperties(navigationBackEvent, {
    navigationType: { value:"traverse" },
    destination: { value:{ key:"navigation-back", index:40 } },
  });
  navigationIndex = 41;
  navigationEvents.dispatchEvent(navigationBackEvent);
  assert.equal(navigationBackEvent.defaultPrevented, true);
  assert.equal(navigationBack.requests.length, 1);
  assert.deepEqual(navigationTraversals, [], "Navigation Back waits before delivery");
  resolveSaved(navigationBack.requests[0], true);
  await waitFor(() => navigationTraversals.at(-1) === "navigation-back",
    "acknowledged Navigation Back should traverse to its exact key");
  navigationBack.close();

  const navigationForward = await mount();
  append(navigationForward.canvas, " preserve on Navigation API forward refusal");
  const navigationForwardEvent = new window.Event("navigate", { cancelable:true });
  Object.defineProperties(navigationForwardEvent, {
    navigationType: { value:"traverse" },
    destination: { value:{ key:"navigation-forward", index:42 } },
  });
  navigationEvents.dispatchEvent(navigationForwardEvent);
  assert.equal(navigationForwardEvent.defaultPrevented, true);
  assert.equal(navigationForward.requests.length, 1);
  resolveSaved(navigationForward.requests[0], false);
  await new Promise(resolve => setTimeout(resolve, 10));
  assert.equal(navigationTraversals.includes("navigation-forward"), false,
    "failed Navigation Forward remains cancelled");
  assert.match(textOf(navigationForward.canvas), /preserve on Navigation API forward refusal/);
  navigationForward.close();

  const rejectedTraversal = await mount();
  append(rejectedTraversal.canvas, " before rejected traversal");
  navigationResults.push({
    committed: Promise.resolve(),
    finished: Promise.reject(new Error("traversal refused")),
  });
  const rejectedTraversalEvent = new window.Event("navigate", { cancelable:true });
  Object.defineProperties(rejectedTraversalEvent, {
    navigationType: { value:"traverse" },
    destination: { value:{ key:"navigation-retry", index:40 } },
  });
  navigationEvents.dispatchEvent(rejectedTraversalEvent);
  resolveSaved(rejectedTraversal.requests[0], true);
  await waitFor(() => navigationTraversals.at(-1) === "navigation-retry",
    "the rejected traversal should still have attempted its exact key");
  await tick();
  append(rejectedTraversal.canvas, " then retry safely");
  const retryTraversalEvent = new window.Event("navigate", { cancelable:true });
  Object.defineProperties(retryTraversalEvent, {
    navigationType: { value:"traverse" },
    destination: { value:{ key:"navigation-retry", index:40 } },
  });
  navigationEvents.dispatchEvent(retryTraversalEvent);
  assert.equal(retryTraversalEvent.defaultPrevented, true,
    "a rejected traversal clears replay state before the same destination retries");
  assert.equal(rejectedTraversal.requests.length, 2,
    "the subsequent traversal crosses a fresh save barrier");
  resolveSaved(rejectedTraversal.requests[1], true);
  await waitFor(() => navigationTraversals.filter(key => key === "navigation-retry").length === 2,
    "a successful subsequent traversal should replay normally");
  rejectedTraversal.close();
  navigationIndex = undefined;

  window.history.replaceState({position:0, type:"patch", id:"main"}, "", "/studio/papers/native-a");
  const nativeBack = await mount();
  window.history.pushState({position:1, type:"patch", id:"main"}, "", "/studio/papers/native-b");
  window.dispatchEvent(new window.CustomEvent("phx:navigate", {
    detail:{patch:true, href:window.location.href},
  }));
  append(nativeBack.canvas, " before browser back");
  let deliveredBacks = 0;
  const onDeliveredBack = () => { deliveredBacks++; };
  window.addEventListener("popstate", onDeliveredBack);
  window.history.back();
  await waitFor(() => nativeBack.requests.length === 1,
    "native Back should restore the current entry and flush its pending edit");
  assert.equal(window.location.pathname, "/studio/papers/native-b");
  assert.equal(deliveredBacks, 0, "LiveView does not receive Back before save acknowledgement");
  window.history.back();
  await waitFor(() => window.location.pathname === "/studio/papers/native-b",
    "repeated Back during the save should also restore the mounted editor entry");
  assert.equal(nativeBack.requests.length, 1, "repeated Back shares the active save barrier");
  assert.equal(deliveredBacks, 0, "repeated Back is not delivered before acknowledgement");
  resolveSaved(nativeBack.requests[0], true);
  await waitFor(() => deliveredBacks === 1,
    "acknowledgement should replay the original browser Back");
  assert.equal(window.location.pathname, "/studio/papers/native-a");
  window.removeEventListener("popstate", onDeliveredBack);
  nativeBack.close();

  window.history.replaceState({backType:"patch", id:"main"}, "", "/studio/papers/initial-a");
  window.history.pushState({position:1, type:"patch", id:"main"}, "", "/studio/papers/initial-b");
  const initialEntryBack = await mount();
  append(initialEntryBack.canvas, " before initial-entry back");
  let deliveredInitialBacks = 0;
  const onDeliveredInitialBack = () => { deliveredInitialBacks++; };
  window.addEventListener("popstate", onDeliveredInitialBack);
  window.history.back();
  await waitFor(() => initialEntryBack.requests.length === 1,
    "Back to LiveView's position-less initial entry should still flush pending edits");
  assert.equal(window.location.pathname, "/studio/papers/initial-b");
  assert.equal(deliveredInitialBacks, 0);
  resolveSaved(initialEntryBack.requests[0], true);
  await waitFor(() => deliveredInitialBacks === 1,
    "the acknowledged Back should replay to LiveView's initial position zero");
  assert.equal(window.location.pathname, "/studio/papers/initial-a");
  window.removeEventListener("popstate", onDeliveredInitialBack);
  initialEntryBack.close();

  // Entries created after the editor hooks load are owned even when callers
  // supply null state. The marker preserves exact Back/Forward direction while
  // leaving Phoenix's public position field absent.
  window.history.replaceState(null, "", "/studio/papers/null-a");
  window.history.pushState(null, "", "/studio/papers/null-b");
  assert.equal(window.history.state.position, undefined);
  const nullStateBack = await mount();
  append(nullStateBack.canvas, " before null-state back");
  let deliveredNullBacks = 0;
  const onDeliveredNullBack = () => { deliveredNullBacks++; };
  window.addEventListener("popstate", onDeliveredNullBack);
  window.history.back();
  await waitFor(() => nullStateBack.requests.length === 1,
    "owned null-state Back should restore and flush before delivery");
  assert.equal(window.location.pathname, "/studio/papers/null-b");
  assert.equal(deliveredNullBacks, 0);
  resolveSaved(nullStateBack.requests[0], true);
  await waitFor(() => deliveredNullBacks === 1,
    "owned null-state Back should replay after acknowledgement");
  assert.equal(window.location.pathname, "/studio/papers/null-a");
  window.removeEventListener("popstate", onDeliveredNullBack);
  nullStateBack.close();

  const nullStateForward = await mount();
  append(nullStateForward.canvas, " preserve on null-state forward refusal");
  let deliveredNullForwards = 0;
  const onDeliveredNullForward = () => { deliveredNullForwards++; };
  window.addEventListener("popstate", onDeliveredNullForward);
  window.history.forward();
  await waitFor(() => nullStateForward.requests.length === 1,
    "owned null-state Forward should restore and flush before delivery");
  assert.equal(window.location.pathname, "/studio/papers/null-a");
  assert.equal(deliveredNullForwards, 0);
  resolveSaved(nullStateForward.requests[0], false);
  await new Promise(resolve => setTimeout(resolve, 10));
  assert.equal(window.location.pathname, "/studio/papers/null-a");
  assert.equal(deliveredNullForwards, 0, "failed null-state Forward remains cancelled");
  assert.match(textOf(nullStateForward.canvas), /preserve on null-state forward refusal/);
  window.removeEventListener("popstate", onDeliveredNullForward);
  nullStateForward.close();

  window.history.replaceState({position:0, type:"patch", id:"main"}, "", "/studio/papers/refused-a");
  window.history.pushState({position:1, type:"patch", id:"main"}, "", "/studio/papers/refused-b");
  const refusedBack = await mount();
  append(refusedBack.canvas, " preserve on refused browser back");
  let refusedBackDelivered = 0;
  const onRefusedBack = () => { refusedBackDelivered++; };
  window.addEventListener("popstate", onRefusedBack);
  window.history.back();
  await waitFor(() => refusedBack.requests.length === 1,
    "refused Back should still attempt an exact save");
  resolveSaved(refusedBack.requests[0], false);
  await new Promise(resolve => setTimeout(resolve, 10));
  assert.equal(window.location.pathname, "/studio/papers/refused-b");
  assert.equal(refusedBackDelivered, 0, "failed save cancels browser Back");
  assert.match(textOf(refusedBack.canvas), /preserve on refused browser back/);
  window.removeEventListener("popstate", onRefusedBack);
  refusedBack.close();

  window.history.replaceState({position:0, type:"patch", id:"main"}, "", "/studio/papers/forward-a");
  window.history.pushState({position:1, type:"patch", id:"main"}, "", "/studio/papers/forward-b");
  window.history.back();
  await waitFor(() => window.location.pathname === "/studio/papers/forward-a",
    "test setup should expose a Forward entry");
  const nativeForward = await mount();
  append(nativeForward.canvas, " before browser forward");
  let deliveredForwards = 0;
  const onDeliveredForward = () => { deliveredForwards++; };
  window.addEventListener("popstate", onDeliveredForward);
  window.history.forward();
  await waitFor(() => nativeForward.requests.length === 1,
    "native Forward should restore the current entry and flush its pending edit");
  assert.equal(window.location.pathname, "/studio/papers/forward-a");
  assert.equal(deliveredForwards, 0);
  resolveSaved(nativeForward.requests[0], true);
  await waitFor(() => deliveredForwards === 1,
    "acknowledgement should replay the original browser Forward");
  assert.equal(window.location.pathname, "/studio/papers/forward-b");
  window.removeEventListener("popstate", onDeliveredForward);
  nativeForward.close();

  window.history.replaceState({position:0, type:"patch", id:"main"}, "", "/studio/papers/multi-a");
  window.history.pushState({position:1, type:"patch", id:"main"}, "", "/studio/papers/multi-b");
  window.history.pushState({position:2, type:"patch", id:"main"}, "", "/studio/papers/multi-c");
  const multiBack = await mount();
  append(multiBack.canvas, " before multi-step back");
  let deliveredMultiBack = 0;
  const onDeliveredMultiBack = () => { deliveredMultiBack++; };
  window.addEventListener("popstate", onDeliveredMultiBack);
  window.history.go(-2);
  await waitFor(() => multiBack.requests.length === 1,
    "multi-step Back should restore by the full history delta before saving");
  assert.equal(window.location.pathname, "/studio/papers/multi-c");
  resolveSaved(multiBack.requests[0], true);
  await waitFor(() => deliveredMultiBack === 1,
    "multi-step Back should replay its full history delta after saving");
  assert.equal(window.location.pathname, "/studio/papers/multi-a");
  window.removeEventListener("popstate", onDeliveredMultiBack);
  multiBack.close();

  const test = await mount();
  insert(test.canvas, "Alpha");
  test.canvas.flushPendingChanges();
  assert.equal(test.requests.length, 1);
  const first = test.requests[0];
  const block = inserted(first);
  assert.ok(block.id, "a newly inserted node has a stable wire identity");
  append(test.canvas, " beta");
  test.canvas.flushPendingChanges();
  assert.equal(test.requests.length, 1, "newer local input waits behind the in-flight save");
  test.echo([paragraph("original", "Original"), block]);
  assert.match(textOf(test.canvas), /Alpha beta/, "a delayed own echo cannot overwrite newer input");
  resolveSaved(first, true);
  await tick();
  assert.equal(test.requests.length, 2, "acknowledgement sends the newer incremental edit");
  const second = test.requests[1];
  assert.equal(second.payload.ops.filter(op => op.op === "insert-after" || op.op === "append-block").length, 0,
    "the next batch cannot reinsert the same paragraph");
  assert.ok(second.payload.ops.some(op => op.id === block.id && op.patch?.content?.[0]?.value === "Alpha beta"));
  test.echo([paragraph("original", "Original"), paragraph(block.id, "Alpha beta")]);
  resolveSaved(second, true);
  await tick();
  assert.match(textOf(test.canvas), /Alpha beta/);
  test.close();

  const retry = await mount();
  insert(retry.canvas, "Before source");
  retry.canvas.flushPendingChanges();
  const failed = retry.requests[0];
  const initialPayload = JSON.stringify(failed.payload);
  resolveSaved(failed, false);
  await tick();
  for (const value of ["First source change", "Second source change"]) {
    retry.canvas.toggleSourceMode();
    const source = retry.canvas.querySelector(".bp-canvas-source");
    source.value = "Original\n\n" + value;
    source.dispatchEvent(new Event("input", {bubbles:true}));
    retry.canvas.toggleSourceMode();
  }
  assert.equal(retry.requests.length, 1, "source edits remain local until the failed head is retried");
  retry.click();
  assert.equal(retry.requests.length, 2);
  assert.equal(JSON.stringify(retry.requests[1].payload), initialPayload, "retry preserves the original batch identity");
  const firstInsert = inserted(failed);
  retry.echo([paragraph("original", "Original"), firstInsert]);
  resolveSaved(retry.requests[1], true);
  await tick();
  assert.equal(retry.requests.length, 3, "only the final source state follows the retried head");
  const final = retry.requests[2];
  assert.equal(final.payload.ops.filter(op => op.op === "insert-after" || op.op === "append-block").length, 0);
  assert.ok(final.payload.ops.some(op => op.id === firstInsert.id && op.patch?.content?.[0]?.value === "Second source change"));
  assert.equal(retry.toggles(), 0, "View waits for the final source state");
  retry.echo([paragraph("original", "Original"), paragraph(firstInsert.id, "Second source change")]);
  resolveSaved(final, true);
  await tick();
  assert.equal(retry.toggles(), 1);
  assert.match(textOf(retry.canvas), /Second source change/);
  retry.close();
  for (const choice of ["latest", "keep"]) {
    const survivor = paragraph("survivor", "Retained paragraph");
    const deleting = await mount({ revision: 1, blocks: [paragraph("original", "Original"), survivor] });
    deleting.canvas._editor.commands.focus("start");
    await new Promise(resolve => setTimeout(resolve, 30));
    const remote = [paragraph("original", "Other author changed this paragraph"), survivor];
    deleting.echo(remote, { rev: 2 });
    deleting.canvas._editor.view.dispatch(deleting.canvas._editor.state.tr.delete(
      0, deleting.canvas._editor.state.doc.firstChild.nodeSize));
    deleting.canvas.flushPendingChanges();
    await tick();
    assert.equal(deleting.requests.length, 0,
      "deleting an unseen remotely changed paragraph requires review before sending");
    assert.equal(textOf(deleting.canvas), "Retained paragraph", "the local deletion remains visible");
    deleting.main.querySelector(`[data-action="${choice}"]`).click();
    await tick();
    if (choice === "keep") {
      assert.equal(deleting.requests.length, 1);
      const request = deleting.requests[0];
      assert.deepEqual(request.payload.ops, [{ op: "remove-block", id: "original" }]);
      assert.equal(request.payload.if_rev, 2);
      deleting.echo([survivor], { rev: 3, request_id: request.payload.request_id });
      request.resolve({ saved: true, rev: 3, request_id: request.payload.request_id });
      await tick();
    } else {
      assert.equal(deleting.requests.length, 0, "Use latest never sends the discarded deletion");
      assert.deepEqual(deleting.canvas._blocks, remote);
    }
    assert.equal(deleting.canvas.hasPendingChanges(), false);
    assert.equal(beforeUnloadPrevented(), false);
    deleting.close();
  }
  for (const choice of ["latest", "latest-newer", "keep", "keep-ack-first", "keep-typing", "keep-typing-echo-first"]) {
    const continuedTyping = choice.startsWith("keep-typing");
    const overlap = await mount({ revision: 1 });
    overlap.canvas._editor.commands.focus("end");
    await new Promise(resolve => setTimeout(resolve, 30));
    const remote = [{ ...paragraph("original", "Other author text"), audit: { author: "other" } },
      paragraph("remote-sibling", "Remote sibling")];
    overlap.echo(remote, { rev: 2 });
    assert.equal(textOf(overlap.canvas), "Original", "remote text is deferred while focused");
    append(overlap.canvas, " local draft");
    overlap.canvas.flushPendingChanges();
    await tick();
    assert.equal(overlap.requests.length, 0,
      "overlapping text must request review before sending a silent overwrite");
    assert.ok(overlap.main.querySelector("[data-bp-paper-conflict]"));
    assert.equal(beforeUnloadPrevented(), true);
    overlap.click();
    await tick();
    assert.equal(overlap.toggles(), 0, "View retains an unresolved overlapping draft");
    if (choice === "latest-newer") {
      overlap.echo([{ ...remote[0], content: paragraph("original", "Newest remote text").content }, remote[1]], { rev: 4 });
    }
    if (continuedTyping) {
      append(overlap.canvas, " continued");
      overlap.canvas.flushPendingChanges();
    }
    overlap.main.querySelector(`[data-action="${choice.startsWith("latest") ? "latest" : "keep"}"]`).click();
    await tick();
    if (choice.startsWith("latest")) {
      assert.equal(overlap.requests.length, 0, "Use latest never writes the discarded draft");
      assert.equal(overlap.canvas._editor.state.doc.firstChild.textContent,
        choice === "latest-newer" ? "Newest remote text" : "Other author text");
    } else {
      assert.equal(overlap.requests.length, 1, "Keep mine explicitly authorizes one write");
      const request = overlap.requests[0];
      assert.equal(request.payload.if_rev, 2);
      assert.equal(request.payload.reviewRequired, undefined, "review state is never server payload");
      const accepted = [{ ...remote[0], content: paragraph("original", "Original local draft").content }, remote[1]];
      if (choice !== "keep-ack-first" && choice !== "keep-typing") {
        overlap.echo(accepted, { rev: 3, request_id: request.payload.request_id });
      }
      request.resolve({ saved: true, rev: 3, request_id: request.payload.request_id });
      await tick();
      if (choice === "keep-ack-first" || choice === "keep-typing") {
        overlap.echo(accepted, { rev: 3, request_id: request.payload.request_id });
        await tick();
      }
      if (continuedTyping) {
        assert.equal(overlap.main.querySelector("[data-bp-paper-conflict]"), null,
          "continued typing must not reopen a resolved overlap against stale remote text");
        assert.equal(overlap.requests.length, 2, "the continued draft saves after the chosen snapshot");
        const continued = overlap.requests[1];
        assert.equal(continued.payload.if_rev, 3);
        overlap.echo([{ ...accepted[0], content: paragraph("original", "Original local draft continued").content }, remote[1]],
          { rev: 4, request_id: continued.payload.request_id });
        continued.resolve({ saved: true, rev: 4, request_id: continued.payload.request_id });
        await tick();
      }
      await blurRichEditor(overlap.canvas, choice);
      assert.equal(overlap.canvas._editor.state.doc.firstChild.textContent,
        continuedTyping ? "Original local draft continued" : "Original local draft");
    }
    assert.equal(overlap.canvas._editor.state.doc.childCount, 2, `${choice}: the remote sibling survives`);
    assert.deepEqual(overlap.canvas._blocks[0].audit, { author: "other" });
    assert.equal(overlap.canvas.hasPendingChanges(), false, `${choice}: the canvas settles`);
    assert.equal(beforeUnloadPrevented(), false, `${choice}: unload protection releases only after resolution`);
    overlap.close();
  }

  // The server pins a slash-inserted boundary to its originating run for the
  // current editing session. A full-run acknowledgement must therefore be a
  // history-neutral echo: the ignored canvas remains the sole mounted owner and
  // native undo still removes only the insertion.
  for (const type of ["table", "section"]) {
    const handoff = await mount({ revision: 1 });
    handoff.canvas._editor.view.dispatch(
      handoff.canvas._editor.state.tr.insertText(" kept", 9),
    );
    handoff.canvas._editor.view.dispatch(closeHistory(handoff.canvas._editor.state.tr));
    handoff.canvas._editor.commands.insertContentAt(
      handoff.canvas._editor.state.doc.content.size,
      slashTypeToNode(type),
    );
    handoff.canvas.flushPendingChanges();
    assert.equal(handoff.requests.length, 1, `${type}: slash boundary saves once`);
    const request = handoff.requests[0];
    const boundary = inserted(request);
    handoff.canvas._editor.commands.setTextSelection(2);
    handoff.canvas._editor.commands.focus();
    const selectionBefore = handoff.canvas._editor.state.selection.from;
    const historyBefore = undoDepth(handoff.canvas._editor.state);

    const acknowledgedRun = [paragraph("original", "Original kept"), boundary];
    handoff.echo(acknowledgedRun, {
      rev: 2,
      request_id: request.payload.request_id,
    });
    request.resolve({ saved: true, rev: 2, request_id: request.payload.request_id });
    await tick();

    const pinnedNodes = handoff.canvas._editor.getJSON().content.filter(
      node => node.attrs?.bpId === boundary.id,
    );
    assert.equal(pinnedNodes.length, 1,
      `${type}: acknowledged boundary has exactly one node in its pinned canvas`);
    let pinnedDom = null;
    handoff.canvas._editor.state.doc.forEach((node, offset) => {
      if (node.attrs?.bpId === boundary.id) pinnedDom = handoff.canvas._editor.view.nodeDOM(offset);
    });
    assert.ok(pinnedDom && !pinnedDom.hidden,
      `${type}: the pinned originating owner remains visibly mounted`);
    assert.equal(handoff.canvas._editor.state.selection.from, selectionBefore,
      `${type}: a prose selection survives the ownership handoff`);
    assert.equal(undoDepth(handoff.canvas._editor.state), historyBefore,
      `${type}: a full-run acknowledgement neither consumes nor adds canvas history`);
    assert.equal(handoff.canvas._editor.commands.undo(), true,
      `${type}: native undo remains available after acknowledgement`);
    assert.equal(
      handoff.canvas._editor.getJSON().content.some(node => node.attrs?.bpId === boundary.id),
      false,
      `${type}: native undo removes the acknowledged insertion`,
    );
    assert.equal(handoff.canvas._editor.state.doc.firstChild.textContent, "Original kept",
      `${type}: undo preserves the unrelated earlier prose history step`);
    handoff.canvas.flushPendingChanges();
    assert.equal(handoff.requests.length, 2,
      `${type}: undo emits one follow-up persistence request`);
    assert.deepEqual(handoff.requests[1].payload.ops, [
      { op: "remove-block", id: boundary.id },
    ], `${type}: native undo persists as removal of the retained boundary only`);
    handoff.close();
  }

  // A LiveView reconnect creates a fresh server process while the browser keeps
  // the phx-update=ignore canvas mounted. Until the new process learns which
  // accepted boundary that canvas still owns, its first render must not add a
  // second contextual owner for the same stored block.
  const reconnectOwnership = await mount({ revision: 1 });
  reconnectOwnership.main.querySelector("[phx-hook]").dataset.paperContainerKind = "document";
  reconnectOwnership.canvas._editor.view.dispatch(
    closeHistory(reconnectOwnership.canvas._editor.state.tr),
  );
  reconnectOwnership.canvas._editor.commands.insertContentAt(
    reconnectOwnership.canvas._editor.state.doc.content.size,
    slashTypeToNode("table"),
  );
  reconnectOwnership.canvas.flushPendingChanges();
  const reconnectSave = reconnectOwnership.requests[0];
  const reconnectTable = inserted(reconnectSave);
  const reconnectLease = "signed-opaque-table-lease";
  document.body.prepend(reconnectOwnership.main);
  assert.deepEqual(
    JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
    {
      paper_editing_key: "paper-overlap-probe",
      paper_canvas_lease_key: "paper-overlap-probe",
      paper_canvas_lease_pending: true,
    },
    "a join during an unacknowledged boundary insertion freezes ownership without exposing its draft",
  );
  reconnectOwnership.echo([paragraph("original", "Original"), reconnectTable], {
    rev: 2,
    request_id: reconnectSave.payload.request_id,
  });
  reconnectSave.resolve({
    saved: true,
    rev: 2,
    request_id: reconnectSave.payload.request_id,
    retained_leases: [reconnectLease],
  });
  await tick();
  assert.deepEqual(
    JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
    {
      paper_editing_key: "paper-overlap-probe",
      paper_canvas_lease_key: "paper-overlap-probe",
      paper_canvas_leases: [reconnectLease],
    },
    "the successful reply installs its signed lease before the save queue settles even if its echo was lost",
  );
  reconnectOwnership.echo([paragraph("original", "Original"), reconnectTable], {
    rev: 2,
    request_id: reconnectSave.payload.request_id,
    retained_leases: [reconnectLease],
  });
  await tick();
  const retainedCanvas = reconnectOwnership.canvas;
  const retainedEditor = retainedCanvas._editor;

  const reconnectParams = JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams()));
  assert.deepEqual(reconnectParams, {
    paper_editing_key: "paper-overlap-probe",
    paper_canvas_lease_key: "paper-overlap-probe",
    paper_canvas_leases: [reconnectLease],
  }, "the next join carries only the opaque lease for the current acknowledged canvas owner");

  // Model the fresh server's first render: without the lease it would partition
  // the stored Table back to its contextual editor while the ignored canvas is
  // still alive. A resumed lease keeps that second owner out of the HTML.
  if (!reconnectParams.paper_canvas_leases?.includes(reconnectLease)) {
    const freshContextualOwner = document.createElement("div");
    freshContextualOwner.dataset.testId = "paper-table-contextual-editor";
    freshContextualOwner.dataset.blockId = reconnectTable.id;
    reconnectOwnership.main.appendChild(freshContextualOwner);
  }
  assert.equal(reconnectOwnership.main.outerHTML.includes(reconnectLease), false,
    "opaque reconnect leases never enter rendered attributes or persisted source data");
  retainedEditor.view.dispatch(closeHistory(retainedEditor.state.tr));
  retainedEditor.view.dispatch(retainedEditor.state.tr.insertText(" newer", 9));
  const retainedHistory = undoDepth(retainedEditor.state);
  reconnectOwnership.update();

  assert.equal(reconnectOwnership.canvas, retainedCanvas,
    "LiveView reconnect preserves the ignored canvas element");
  assert.equal(reconnectOwnership.canvas._editor, retainedEditor,
    "LiveView reconnect preserves the ignored canvas editor and its history");
  assert.equal(retainedEditor.state.doc.firstChild.textContent, "Original newer",
    "newer prose typed after the ownership acknowledgement survives reconnect update");
  assert.equal(undoDepth(retainedEditor.state), retainedHistory,
    "reconnect update preserves insertion and newer-prose history");
  const canvasOwners = retainedEditor.getJSON().content.filter(
    node => node.attrs?.bpId === reconnectTable.id,
  ).length;
  const contextualOwners = reconnectOwnership.main.querySelectorAll(
    `[data-test-id="paper-table-contextual-editor"][data-block-id="${reconnectTable.id}"]`,
  ).length;
  assert.equal(canvasOwners + contextualOwners, 1,
    "a fresh LiveView cannot add a contextual owner while the ignored canvas retains the acknowledged Table");
  assert.equal(retainedEditor.commands.undo(), true,
    "native undo remains available for typing after reconnect");
  assert.equal(retainedEditor.state.doc.firstChild.textContent, "Original",
    "the first native undo removes only the newer prose");
  assert.equal(retainedEditor.commands.undo(), true,
    "the acknowledged insertion remains in native history after reconnect");
  assert.equal(retainedEditor.getJSON().content.some(
    node => node.attrs?.bpId === reconnectTable.id,
  ), false, "the second native undo removes the retained Table insertion");
  reconnectOwnership.close();

  // A transport loss can settle the original push before or after LiveView's
  // reconnect callback. The preserved ignored canvas must replay the exact
  // queued boundary batch after the pending recovery render, without creating
  // a new request identity or unfreezing its live draft locally.
  for (const reconnectBeforeFailure of [false, true]) {
    const pendingReconnect = await mount({ revision: 3 });
    const pendingWrapper = pendingReconnect.main.querySelector("[phx-hook]");
    pendingWrapper.dataset.paperContainerKind = "document";
    document.body.prepend(pendingReconnect.main);
    pendingReconnect.canvas._editor.commands.insertContentAt(
      pendingReconnect.canvas._editor.state.doc.content.size,
      slashTypeToNode("section"),
    );
    pendingReconnect.canvas._editor.view.dispatch(
      pendingReconnect.canvas._editor.state.tr.insertText(" offline newer text", 9),
    );
    pendingReconnect.canvas.flushPendingChanges();
    const firstAttempt = pendingReconnect.requests[0];
    const exactPayload = JSON.stringify(firstAttempt.payload);
    const pendingSection = inserted(firstAttempt);
    pendingReconnect.main.inert = true;
    pendingReconnect.main.dataset.paperCanvasResumeHalt = "true";
    pendingReconnect.main.dataset.paperCanvasResumeState = "pending";
    const editorBeforeReconnect = pendingReconnect.canvas._editor;
    const historyBeforeReconnect = undoDepth(editorBeforeReconnect.state);

    if (reconnectBeforeFailure) pendingReconnect.hook.reconnected();
    firstAttempt.reject(new Error("transport disconnected"));
    await tick();
    if (!reconnectBeforeFailure) pendingReconnect.hook.reconnected();
    await waitFor(() => pendingReconnect.requests.length === 2,
      "a reconnect should replay the transport-paused canvas mutation");

    const retried = pendingReconnect.requests[1];
    assert.equal(JSON.stringify(retried.payload), exactPayload,
      "reconnect retries the exact request id, revision, context, and ops");
    assert.equal(pendingReconnect.main.inert, true,
      "the client retry never unfreezes the pending recovery root");
    assert.equal(pendingReconnect.canvas._editor, editorBeforeReconnect,
      "the pending reconnect keeps the live editor instance");
    assert.equal(undoDepth(editorBeforeReconnect.state), historyBeforeReconnect,
      "the pending reconnect keeps native insertion history");

    retried.resolve({
      saved: true,
      rev: 4,
      request_id: retried.payload.request_id,
      retained_leases: ["signed-reconnect-retry-lease"],
    });
    pendingReconnect.echo([paragraph("original", "Original offline newer text"), pendingSection], {
      rev: 4,
      request_id: retried.payload.request_id,
      retained_leases: ["signed-reconnect-retry-lease"],
    });
    await tick();
    assert.match(textOf(pendingReconnect.canvas), /offline newer text/,
      "newer text in the boundary batch remains mounted through retry acknowledgement");
    assert.deepEqual(
      JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
      {
        paper_editing_key: "paper-overlap-probe",
        paper_canvas_lease_key: "paper-overlap-probe",
        paper_canvas_leases: ["signed-reconnect-retry-lease"],
      },
      "retry acknowledgement replaces pending recovery with its signed owner lease",
    );
    assert.equal(pendingReconnect.main.inert, true,
      "only a subsequent authoritative LiveView render may unhalt recovery");
    pendingReconnect.close();
  }

  // Commit-before-disconnect (task-01c9d733c4251457). The server COMMITTED a
  // structural insertion, then the browser lost both the reply and the echo.
  // The author keeps typing offline; reconnect retries the exact request, the
  // server replays the original receipt, the offline typing follows as its own
  // batch on the replayed revision (never a second insertion), and View opens
  // without a refresh. Run with the replay's echo lost too, and delivered.
  for (const replayEcho of [false, true]) {
    const label = replayEcho ? "replay echo delivered" : "every echo lost";
    const lost = await mount({ revision: 5 });
    insert(lost.canvas, "Committed insertion");
    lost.canvas.flushPendingChanges();
    assert.equal(lost.requests.length, 1, `${label}: the insertion is one request`);
    const committed = lost.requests[0];
    const committedPayload = JSON.stringify(committed.payload);
    const committedBlock = inserted(committed);
    assert.equal(committed.payload.if_rev, 5, `${label}: the insertion is fenced on rev 5`);
    // The server has committed rev 6; the socket drops before reply or echo.
    committed.reject(new Error("socket closed after commit"));
    await tick();

    append(lost.canvas, " typed after disconnect");
    await new Promise(resolve => setTimeout(resolve, DEBOUNCE_MS + 50));
    assert.equal(lost.requests.length, 1,
      `${label}: offline typing waits behind the unacknowledged insertion`);
    assert.match(textOf(lost.canvas), /Committed insertion typed after disconnect/,
      `${label}: local editing continues after the disconnect`);

    lost.hook.reconnected();
    await waitFor(() => lost.requests.length === 2,
      `${label}: reconnect should retry the committed insertion`);
    const retry = lost.requests[1];
    assert.equal(JSON.stringify(retry.payload), committedPayload,
      `${label}: the retry carries the original request id, revision, and ops`);
    retry.resolve({saved:true, replayed:true, rev:6, request_id:retry.payload.request_id});
    if (replayEcho) {
      lost.echo([paragraph("original", "Original"), committedBlock], {
        rev: 6,
        request_id: retry.payload.request_id,
      });
    }
    await waitFor(() => lost.requests.length === 3,
      `${label}: the offline typing should send after the replayed receipt`);
    const continued = lost.requests[2];
    assert.notEqual(continued.payload.request_id, committed.payload.request_id,
      `${label}: the newer typing is a new request`);
    assert.equal(continued.payload.if_rev, 6,
      `${label}: the newer typing is fenced on the replayed revision`);
    assert.equal(
      continued.payload.ops.some(op => ["insert-after", "insert-before", "append-block"].includes(op.op)),
      false,
      `${label}: the committed insertion is never sent a second time`,
    );
    assert.ok(
      continued.payload.ops.some(op => op.op === "patch-block" && op.id === committedBlock.id),
      `${label}: the newer typing patches the committed block in place`,
    );
    continued.resolve({saved:true, rev:7, request_id:continued.payload.request_id});
    await tick();

    lost.click();
    await tick();
    assert.equal(lost.toggles(), 1, `${label}: View opens without a refresh`);
    assert.equal(lost.requests.length, 3, `${label}: View sends no further save`);
    assert.match(textOf(lost.canvas), /Committed insertion typed after disconnect/,
      `${label}: the mounted text survives the round trip`);
    assert.equal(beforeUnloadPrevented(), false, `${label}: nothing is left unsaved`);
    lost.close();
  }

  const studioFocus = await mount({ revision: 7 });
  const originalStudioMain = studioFocus.main;
  originalStudioMain.id = "paper-editor-studio-focus";
  const originalStudioShell = document.createElement("section");
  originalStudioShell.id = "studio-responsive-pane";
  originalStudioMain.parentElement.insertBefore(originalStudioShell, originalStudioMain);
  originalStudioShell.appendChild(originalStudioMain);
  const studioWrapper = originalStudioMain.querySelector("[phx-hook]");
  studioFocus.hook.disconnected();
  studioFocus.canvas._editor.view.dispatch(
    studioFocus.canvas._editor.state.tr.insertText(" focused draft", 9),
  );
  const studioEditor = studioFocus.canvas._editor;
  studioEditor.commands.setTextSelection("end");
  studioEditor.view.focus();
  assert.equal(studioEditor.view.hasFocus(), true,
    "offline Studio editing has rich focus before the reconnect join morph");
  const studioSelection = studioEditor.state.selection.from;
  const studioHistory = undoDepth(studioEditor.state);

  const replacementStudioMain = document.createElement("main");
  const replacementStudioRoot = document.createElement("div");
  replacementStudioRoot.id = originalStudioMain.id;
  replacementStudioRoot.className = "bp-paper-editor";
  replacementStudioRoot.dataset.paperDocKey = originalStudioMain.dataset.paperDocKey;
  replacementStudioRoot.dataset.paperCanvasResumeHalt = "true";
  replacementStudioRoot.dataset.paperCanvasResumeState = "pending";
  replacementStudioRoot.setAttribute("inert", "");
  const incomingStudioShell = document.createElement("section");
  incomingStudioShell.id = originalStudioShell.id;
  incomingStudioShell.appendChild(replacementStudioRoot.cloneNode(false));
  window.BarkparkPaperEditorBeforeElUpdated(originalStudioShell, incomingStudioShell);
  assert.equal(studioFocus.canvas._resumeFocusState, "armed",
    "the Studio ancestor join morph captures the canvas focused after disconnect");
  studioEditor.view.dom.blur();
  replacementStudioRoot.appendChild(studioWrapper);
  replacementStudioMain.appendChild(replacementStudioRoot);
  document.body.appendChild(replacementStudioMain);
  studioFocus.hook.reconnected();
  await tick();
  assert.equal(studioFocus.canvas._editor, studioEditor,
    "Studio reconnect keeps the ignored editor while replacing its outer root and main");
  assert.equal(studioEditor.view.hasFocus(), false,
    "the pending inert render cannot restore focus before retry acknowledgement");

  const resumedStudioMain = document.createElement("main");
  const resumedStudioRoot = replacementStudioRoot.cloneNode(false);
  delete resumedStudioRoot.dataset.paperCanvasResumeHalt;
  delete resumedStudioRoot.dataset.paperCanvasResumeState;
  resumedStudioRoot.removeAttribute("inert");
  resumedStudioMain.appendChild(resumedStudioRoot);
  window.BarkparkPaperEditorBeforeElUpdated(replacementStudioMain, resumedStudioMain);
  delete replacementStudioRoot.dataset.paperCanvasResumeHalt;
  delete replacementStudioRoot.dataset.paperCanvasResumeState;
  replacementStudioRoot.removeAttribute("inert");
  await tick();
  assert.equal(studioEditor.view.hasFocus(), true,
    "Studio restores focus after the acknowledged retry removes the halt");
  assert.equal(studioEditor.state.selection.from, studioSelection,
    "Studio reconnect restores the exact rich-editor selection");
  assert.equal(undoDepth(studioEditor.state), studioHistory,
    "Studio reconnect focus restoration does not alter native history");
  studioFocus.close();
  replacementStudioMain.remove();
  originalStudioShell.remove();

  const leaseControls = await mount({ revision: 8, blocks: [paragraph("private-draft", "Private draft")] });
  document.body.prepend(leaseControls.main);
  const boundedLeases = ["lease-0", "lease-0", ...Array.from(
    { length: 64 },
    (_unused, index) => `lease-${index}`,
  )];
  leaseControls.echo([paragraph("private-draft", "Private draft")], {
    rev: 8,
    retained_leases: boundedLeases,
  });
  await tick();
  const boundedParams = JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams()));
  assert.equal(boundedParams.paper_canvas_leases.length, 64,
    "reconnect lease count is strictly bounded");
  assert.equal(new Set(boundedParams.paper_canvas_leases).size, 64,
    "reconnect leases are deduplicated");
  assert.equal(boundedParams.paper_canvas_leases.some((lease) => lease.length > 2048), false,
    "oversized reconnect leases are omitted");
  assert.equal(JSON.stringify(boundedParams).includes("Private draft"), false,
    "reconnect params never contain canvas blocks or draft text");

  leaseControls.echo([paragraph("private-draft", "Private draft")], {
    rev: 8,
    retained_leases: Array.from({ length: 65 }, (_unused, index) => `overflow-${index}`),
  });
  await tick();
  assert.deepEqual(
    JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
    {
      paper_editing_key: "paper-overlap-probe",
      paper_canvas_lease_key: "paper-overlap-probe",
      paper_canvas_lease_overflow: true,
    },
    "a per-wrapper lease overflow halts reconnect without sending a dangerous partial owner set",
  );
  leaseControls.echo([paragraph("private-draft", "Private draft")], {
    rev: 8,
    retained_leases: boundedLeases,
  });
  await tick();
  leaseControls.echo([paragraph("private-draft", "Private draft")], {
    rev: 8,
    retained_leases: ["x".repeat(2049)],
  });
  await tick();
  assert.equal(window.BarkparkPaperEditorConnectParams().paper_canvas_lease_overflow, true,
    "an oversized opaque token halts reconnect instead of being silently omitted");
  leaseControls.echo([paragraph("private-draft", "Private draft")], {
    rev: 8,
    retained_leases: Array.from({ length: 40 }, (_unused, index) => `shared-a-${index}`),
  });
  await tick();

  const extraWrapper = document.createElement("div");
  extraWrapper.id = "paper-canvas-extra-run";
  extraWrapper.setAttribute("phx-hook", "BarkparkPaperCanvas");
  extraWrapper.dataset.canvasBlocks = JSON.stringify([paragraph("extra", "Extra")]);
  extraWrapper.innerHTML = "<bp-paper-canvas></bp-paper-canvas>";
  leaseControls.main.appendChild(extraWrapper);
  const extraHandlers = new Map();
  const extraHook = {
    ...hooks.BarkparkPaperCanvas,
    el: extraWrapper,
    handleEvent: (name, handler) => extraHandlers.set(name, handler),
    pushEvent: () => Promise.resolve({ saved: true }),
  };
  extraHook.mounted();
  extraHandlers.get("bp:canvas-update")({
    rev: 8,
    runs: [{
      run_id: "extra-run",
      blocks: [paragraph("extra", "Extra")],
      retained_leases: Array.from({ length: 30 }, (_unused, index) => `shared-b-${index}`),
    }],
  });
  await tick();
  assert.deepEqual(
    JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
    {
      paper_editing_key: "paper-overlap-probe",
      paper_canvas_lease_key: "paper-overlap-probe",
      paper_canvas_lease_overflow: true,
    },
    "aggregate leases across current-document wrappers are all-or-nothing when the document bound is exceeded",
  );
  extraHook.destroyed();
  extraWrapper.remove();
  leaseControls.echo([paragraph("private-draft", "Private draft")], {
    rev: 8,
    retained_leases: boundedLeases,
  });
  await tick();

  const wrongDocument = await mount({ revision: 4 });
  wrongDocument.main.dataset.paperDocKey = "production:paper:other";
  wrongDocument.echo([paragraph("original", "Original")], {
    rev: 4,
    retained_leases: ["wrong-document-lease"],
  });
  await tick();
  document.body.prepend(leaseControls.main);
  assert.equal(
    window.BarkparkPaperEditorConnectParams().paper_canvas_leases.includes("wrong-document-lease"),
    false,
    "a live wrapper belonging to another document cannot contribute a reconnect lease",
  );

  leaseControls.echo([paragraph("private-draft", "Private draft")], {
    rev: 8,
    retained_leases: [],
  });
  await tick();
  assert.deepEqual(
    JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
    { paper_editing_key: "paper-overlap-probe" },
    "an authoritative matching-run echo clears leases removed by the server",
  );
  wrongDocument.close();
  leaseControls.close();

  const replacementPending = await mount({ revision: 11 });
  replacementPending.main.querySelector("[phx-hook]").dataset.paperContainerKind = "document";
  document.body.prepend(replacementPending.main);
  replacementPending.main.querySelector("[phx-hook]").dispatchEvent(new window.CustomEvent(
    "bp-canvas-ops",
    {
      bubbles: true,
      detail: {
        seq: 1,
        ops: [{
          op: "replace-block",
          id: "original",
          block: {
            id: "replacement-section",
            type: "section",
            title: "New section",
            blocks: [paragraph("replacement-child", "")],
          },
        }],
      },
    },
  ));
  assert.deepEqual(
    JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
    {
      paper_editing_key: "paper-overlap-probe",
      paper_canvas_lease_key: "paper-overlap-probe",
      paper_canvas_lease_pending: true,
    },
    "slash replacement is lease-pending before its server acknowledgement",
  );
  replacementPending.requests[0].resolve({
    saved: true,
    rev: 12,
    request_id: replacementPending.requests[0].payload.request_id,
    retained_leases: [],
  });
  await tick();
  assert.deepEqual(
    JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
    { paper_editing_key: "paper-overlap-probe" },
    "an authoritative successful reply with no retained owner clears replacement pending state",
  );
  replacementPending.close();

  const overflowReply = await mount({ revision: 13 });
  overflowReply.main.querySelector("[phx-hook]").dataset.paperContainerKind = "document";
  document.body.prepend(overflowReply.main);
  overflowReply.canvas._editor.commands.insertContentAt(
    overflowReply.canvas._editor.state.doc.content.size,
    slashTypeToNode("table"),
  );
  overflowReply.canvas.flushPendingChanges();
  overflowReply.requests[0].resolve({
    saved: true,
    rev: 14,
    request_id: overflowReply.requests[0].payload.request_id,
    retained_leases: [],
    retained_lease_overflow: true,
  });
  await tick();
  assert.deepEqual(
    JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
    {
      paper_editing_key: "paper-overlap-probe",
      paper_canvas_lease_key: "paper-overlap-probe",
      paper_canvas_lease_overflow: true,
    },
    "a successful issuance-overflow reply cannot clear recovery with an empty lease list",
  );
  overflowReply.close();

  const replyBeforeLeaseEcho = await mount({ revision: 15 });
  replyBeforeLeaseEcho.main.querySelector("[phx-hook]").dataset.paperContainerKind = "document";
  document.body.prepend(replyBeforeLeaseEcho.main);
  replyBeforeLeaseEcho.canvas._editor.commands.insertContentAt(
    replyBeforeLeaseEcho.canvas._editor.state.doc.content.size,
    slashTypeToNode("table"),
  );
  replyBeforeLeaseEcho.canvas.flushPendingChanges();
  const replyBeforeLeaseSave = replyBeforeLeaseEcho.requests[0];
  const replyBeforeLeaseTable = inserted(replyBeforeLeaseSave);
  replyBeforeLeaseSave.resolve({
    saved: true,
    rev: 16,
    request_id: replyBeforeLeaseSave.payload.request_id,
  });
  await tick();
  assert.deepEqual(
    JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
    {
      paper_editing_key: "paper-overlap-probe",
      paper_canvas_lease_key: "paper-overlap-probe",
      paper_canvas_lease_overflow: true,
    },
    "a saved boundary reply missing lease authority fails closed after leaving the queue",
  );
  replyBeforeLeaseEcho.echo([paragraph("original", "Original"), replyBeforeLeaseTable], {
    rev: 16,
    request_id: replyBeforeLeaseSave.payload.request_id,
    retained_leases: ["reply-before-echo-lease"],
  });
  await tick();
  assert.deepEqual(
    JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
    {
      paper_editing_key: "paper-overlap-probe",
      paper_canvas_lease_key: "paper-overlap-probe",
      paper_canvas_leases: ["reply-before-echo-lease"],
    },
    "a later authoritative lease echo recovers a reply-first fail-closed owner",
  );
  replyBeforeLeaseEcho.close();

  const leaseEchoBeforeReply = await mount({ revision: 17 });
  leaseEchoBeforeReply.main.querySelector("[phx-hook]").dataset.paperContainerKind = "document";
  document.body.prepend(leaseEchoBeforeReply.main);
  leaseEchoBeforeReply.canvas._editor.commands.insertContentAt(
    leaseEchoBeforeReply.canvas._editor.state.doc.content.size,
    slashTypeToNode("section"),
  );
  leaseEchoBeforeReply.canvas.flushPendingChanges();
  const leaseEchoBeforeSave = leaseEchoBeforeReply.requests[0];
  const leaseEchoBeforeSection = inserted(leaseEchoBeforeSave);
  leaseEchoBeforeReply.echo([paragraph("original", "Original"), leaseEchoBeforeSection], {
    rev: 18,
    request_id: leaseEchoBeforeSave.payload.request_id,
    retained_leases: ["echo-before-reply-lease"],
  });
  leaseEchoBeforeSave.resolve({
    saved: true,
    rev: 18,
    request_id: leaseEchoBeforeSave.payload.request_id,
  });
  await tick();
  assert.deepEqual(
    JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
    {
      paper_editing_key: "paper-overlap-probe",
      paper_canvas_lease_key: "paper-overlap-probe",
      paper_canvas_leases: ["echo-before-reply-lease"],
    },
    "an authoritative echo arriving first prevents a later legacy reply from re-blocking reconnect",
  );
  leaseEchoBeforeReply.close();

  const recovery = await mount({ revision: 19 });
  const recoveryMain = recovery.main;
  const recoveryRoot = document.createElement("div");
  recoveryRoot.id = "paper-editor-recovery-probe";
  recoveryRoot.className = "bp-paper-editor";
  recoveryRoot.dataset.paperDocKey = recoveryMain.dataset.paperDocKey;
  recoveryRoot.dataset.paperCanvasResumeHalt = "true";
  recoveryRoot.dataset.paperCanvasResumeState = "blocked";
  recoveryRoot.setAttribute("inert", "");
  const recoveryWrapper = recoveryMain.querySelector("[phx-hook]");
  recoveryWrapper.dataset.paperContainerKind = "document";
  recoveryRoot.appendChild(recoveryWrapper);
  recoveryMain.className = "";
  delete recoveryMain.dataset.paperDocKey;
  delete recoveryMain.dataset.paperRev;
  recoveryMain.appendChild(recoveryRoot);

  const nestedWrapper = document.createElement("div");
  nestedWrapper.id = "paper-canvas-probe-nested-run";
  nestedWrapper.setAttribute("phx-hook", "BarkparkPaperCanvas");
  nestedWrapper.dataset.paperDocKey = recoveryRoot.dataset.paperDocKey;
  nestedWrapper.dataset.paperRev = recoveryRoot.dataset.paperRev;
  nestedWrapper.dataset.canvasBlocks = JSON.stringify([paragraph("nested", "Nested baseline")]);
  nestedWrapper.dataset.canvasDataset = "production";
  nestedWrapper.dataset.paperContainerId = "section-7";
  nestedWrapper.dataset.paperContainerKind = "section";
  nestedWrapper.dataset.paperContainerRun = "1";
  nestedWrapper.innerHTML = "<bp-paper-canvas></bp-paper-canvas>";
  recoveryRoot.appendChild(nestedWrapper);
  const nestedHandlers = new Map();
  const nestedHook = {
    ...hooks.BarkparkPaperCanvas,
    el: nestedWrapper,
    handleEvent: (name, handler) => nestedHandlers.set(name, handler),
    pushEvent: () => Promise.resolve({ saved: true }),
  };
  nestedHook.mounted();
  const nestedCanvas = nestedWrapper.querySelector("bp-paper-canvas");
  nestedCanvas.toggleSourceMode();
  const malformedRawSource = "# Newest source draft\n\n[[[ malformed **";
  nestedCanvas.querySelector("textarea").value = malformedRawSource;

  const wrongDocumentRoot = document.createElement("div");
  wrongDocumentRoot.className = "bp-paper-editor";
  wrongDocumentRoot.dataset.paperDocKey = "production:paper:wrong-document";
  wrongDocumentRoot.innerHTML = `<div id="paper-canvas-wrong-run" phx-hook="BarkparkPaperCanvas"
    data-canvas-blocks='[{"id":"wrong","type":"paragraph","content":[{"type":"text","value":"Wrong document secret"}]}]'>
    <bp-paper-canvas></bp-paper-canvas></div>`;
  recoveryRoot.appendChild(wrongDocumentRoot);
  const warning = document.createElement("div");
  warning.dataset.testId = "paper-canvas-resume-warning";
  warning.innerHTML = `<button type="button" data-paper-canvas-export-draft
    data-paper-editor-target="${recoveryRoot.id}">Download preserved canvas draft</button>
    <button type="button" data-test-id="paper-canvas-reload-server">
      Discard local edits and reload the server version
    </button>`;
  recoveryRoot.parentElement.insertBefore(warning, recoveryRoot);

  let downloadedText = null;
  let downloadedName = null;
  let downloadClicks = 0;
  let revokedHref = null;
  const OriginalBlob = window.Blob;
  const originalCreateObjectURL = window.URL.createObjectURL;
  const originalRevokeObjectURL = window.URL.revokeObjectURL;
  const originalAnchorClick = window.HTMLAnchorElement.prototype.click;
  window.Blob = class RecoveryBlob {
    constructor(parts, options) {
      downloadedText = parts.join("");
      this.type = options?.type;
    }
  };
  window.URL.createObjectURL = () => "blob:paper-canvas-recovery";
  window.URL.revokeObjectURL = (href) => { revokedHref = href; };
  window.HTMLAnchorElement.prototype.click = function clickRecoveryDownload() {
    downloadClicks += 1;
    downloadedName = this.download;
  };
  assert.equal(recovery.requests.length, 0,
    "recovery export starts without an existing persistence request");
  append(recovery.canvas, " newest pending prose");
  const recoveryEditor = recovery.canvas._editor;
  const recoveryInnerHTML = recoveryRoot.innerHTML;
  warning.querySelector("button").click();
  assert.equal(recovery.requests.length, 0,
    "downloading performs no persistence or network mutation");
  await tick();
  const wrongWarning = document.createElement("div");
  wrongWarning.dataset.testId = "paper-canvas-resume-warning";
  wrongWarning.innerHTML = `<button type="button" data-paper-canvas-export-draft
    data-paper-editor-target="${recoveryRoot.id}">Wrong recovery scope</button>
    <button type="button" data-test-id="paper-canvas-reload-server">Wrong reload scope</button>`;
  document.body.appendChild(wrongWarning);
  wrongWarning.querySelector("button").click();
  await tick();
  let wrongScopeReloads = 0;
  const wrongReloadButton = wrongWarning.querySelector(
    '[data-test-id="paper-canvas-reload-server"]',
  );
  assert.equal(window.BarkparkPaperEditorReloadCanvasRecovery({
    button: 0,
    defaultPrevented: false,
    target: wrongReloadButton,
    preventDefault() {},
  }, () => { wrongScopeReloads += 1; }), false,
  "a recovery warning outside the exact editor sibling scope cannot hard reload");
  assert.equal(wrongScopeReloads, 0);
  wrongWarning.remove();
  window.Blob = OriginalBlob;
  window.URL.createObjectURL = originalCreateObjectURL;
  window.URL.revokeObjectURL = originalRevokeObjectURL;
  window.HTMLAnchorElement.prototype.click = originalAnchorClick;

  const recoveryBundle = JSON.parse(downloadedText);
  assert.deepEqual(
    {
      format: recoveryBundle.format,
      version: recoveryBundle.version,
      scope: recoveryBundle.scope,
      document: recoveryBundle.document,
      fragmentCount: recoveryBundle.fragments.length,
    },
    {
      format: "barkpark-paper-canvas-recovery",
      version: 1,
      scope: "canvas-fragments",
      document: { key: "paper-overlap-probe" },
      fragmentCount: 2,
    },
    "the recovery download is explicitly a current-document canvas-fragment bundle",
  );
  assert.match(recoveryBundle.notice, /not a complete Paper document export/);
  assert.equal(downloadedName, "paper-overlap-probe-canvas-recovery.json");
  assert.equal(downloadClicks, 1,
    "a recovery button outside the exact warning/editor sibling scope cannot export another root");
  assert.equal(revokedHref, "blob:paper-canvas-recovery");
  assert.deepEqual(recoveryBundle.fragments[0], {
    wrapper_id: "paper-canvas-probe-run-0",
    run_id: "probe-run-0",
    context: { container_kind: "document", container_run_ids: ["original"] },
    source: {
      dataset: "production",
      confirmed_blocks_json: JSON.stringify([paragraph("original", "Original")]),
      paper_revision: "19",
    },
    draft: {
      mode: "rich",
      blocks: [paragraph("original", "Original newest pending prose")],
    },
  }, "the export projects newest debounced rich text without flushing or saving it");
  assert.deepEqual(recoveryBundle.fragments[1].context, {
    container_id: "section-7",
    container_kind: "section",
    container_run: "1",
    container_run_ids: ["nested"],
  }, "a nested run keeps its exact server container context");
  assert.equal(recoveryBundle.fragments[1].draft.mode, "markdown");
  assert.equal(recoveryBundle.fragments[1].draft.raw_source, malformedRawSource,
    "raw source text is preserved even when its intermediate syntax is malformed");
  assert.equal(downloadedText.includes("Wrong document secret"), false,
    "a nested wrapper belonging to another document is excluded");
  assert.equal(downloadedText.includes("signed-opaque"), false,
    "recovery files contain no reconnect leases or credentials");
  assert.equal(recoveryRoot.hasAttribute("inert"), true,
    "downloading leaves the blocked editor inert");
  assert.equal(recoveryRoot.innerHTML, recoveryInnerHTML,
    "downloading does not mutate the frozen editor DOM");
  assert.equal(recovery.canvas._editor, recoveryEditor,
    "downloading does not replace or reconcile the live editor");
  const replacementMain = document.createElement("main");
  replacementMain.dataset.testId = "studio-paper-shell-reconnected";
  replacementMain.append(warning, recoveryRoot);
  document.body.appendChild(replacementMain);
  recovery.hook.reconnected();
  await tick();
  assert.equal(recoveryWrapper.closest("main"), replacementMain,
    "the ignored canvas can survive a Studio shell replacement");
  const reloadButton = warning.querySelector('[data-test-id="paper-canvas-reload-server"]');
  const reloadEvent = () => ({
    button: 0,
    defaultPrevented: false,
    target: reloadButton,
    preventDefault() { this.defaultPrevented = true; },
  });
  assert.equal(beforeUnloadPrevented(), true,
    "the frozen unsaved draft is protected before explicit discard");
  assert.throws(
    () => window.BarkparkPaperEditorReloadCanvasRecovery(
      reloadEvent(),
      () => { throw new Error("reload refused"); },
    ),
    /reload refused/,
    "a failed hard reload reports its failure",
  );
  assert.equal(beforeUnloadPrevented(), true,
    "a failed hard reload restores this document's unload guard");
  let hardReloads = 0;
  let hardReloadWasBlocked = null;
  const acceptedReload = reloadEvent();
  assert.equal(
    window.BarkparkPaperEditorReloadCanvasRecovery(
      acceptedReload,
      () => {
        hardReloads += 1;
        hardReloadWasBlocked = beforeUnloadPrevented();
      },
    ),
    true,
    "the exact adjacent recovery warning can explicitly request a hard reload",
  );
  assert.equal(acceptedReload.defaultPrevented, true);
  assert.equal(hardReloads, 1);
  assert.equal(hardReloadWasBlocked, false,
    "explicit discard bypasses only this document's unload guard during hard reload");
  assert.equal(beforeUnloadPrevented(), true,
    "the explicit bypass is consumed once and the next ordinary unload remains guarded");
  assert.equal(recoveryRoot.innerHTML, recoveryInnerHTML,
    "explicit reload performs no eager frozen-DOM mutation");
  assert.equal(recovery.canvas._editor, recoveryEditor,
    "explicit reload leaves the live editor intact until navigation starts");
  assert.equal(recovery.requests.length, 0,
    "explicit reload never clears or submits the local queue");
  warning.remove();
  nestedHook.destroyed();
  recovery.close();
  replacementMain.remove();

  const queuedBoundaries = await mount({ revision: 20 });
  queuedBoundaries.main.querySelector("[phx-hook]").dataset.paperContainerKind = "document";
  document.body.prepend(queuedBoundaries.main);
  queuedBoundaries.canvas._editor.commands.insertContentAt(
    queuedBoundaries.canvas._editor.state.doc.content.size,
    slashTypeToNode("table"),
  );
  queuedBoundaries.canvas.flushPendingChanges();
  const firstBoundarySave = queuedBoundaries.requests[0];
  const firstQueuedBoundary = inserted(firstBoundarySave);
  queuedBoundaries.canvas._editor.commands.insertContentAt(
    queuedBoundaries.canvas._editor.state.doc.content.size,
    slashTypeToNode("section"),
  );
  queuedBoundaries.canvas.flushPendingChanges();
  assert.equal(queuedBoundaries.requests.length, 1,
    "the second boundary batch waits behind the active request");
  queuedBoundaries.echo([paragraph("original", "Original"), firstQueuedBoundary], {
    rev: 21,
    request_id: firstBoundarySave.payload.request_id,
    retained_leases: ["first-boundary-lease"],
  });
  firstBoundarySave.resolve({
    saved: true,
    rev: 21,
    request_id: firstBoundarySave.payload.request_id,
    retained_leases: ["first-boundary-lease"],
  });
  await tick();
  assert.equal(queuedBoundaries.requests.length, 2,
    "the queued boundary begins saving after the first acknowledgement");
  assert.deepEqual(
    JSON.parse(JSON.stringify(window.BarkparkPaperEditorConnectParams())),
    {
      paper_editing_key: "paper-overlap-probe",
      paper_canvas_lease_key: "paper-overlap-probe",
      paper_canvas_leases: ["first-boundary-lease"],
      paper_canvas_lease_pending: true,
    },
    "the first reply and echo cannot clear reconnect pending while a later boundary batch is unacknowledged",
  );
  const secondBoundarySave = queuedBoundaries.requests[1];
  secondBoundarySave.resolve({
    saved: true,
    rev: 22,
    request_id: secondBoundarySave.payload.request_id,
    retained_leases: ["first-boundary-lease", "second-boundary-lease"],
  });
  await tick();
  assert.equal(window.BarkparkPaperEditorConnectParams().paper_canvas_lease_pending, undefined,
    "pending clears only after every queued boundary receives an authoritative lease reply");
  queuedBoundaries.close();

  const slashSection = await mount({ revision: 5 });
  slashSection.canvas._editor.commands.insertContentAt(
    slashSection.canvas._editor.state.doc.content.size,
    {
      type: "paragraph",
      attrs: { bpId: null, bpType: "paragraph" },
      content: [{ type: "text", text: "draft" }],
    },
  );
  slashSection.canvas._editor.commands.setTextSelection(
    slashSection.canvas._editor.state.doc.content.size - 1,
  );
  const { insertSlashTypeAtSelection } = await import("../paper-editor/src/canvas/command-palette.js");
  // The block stands in for a slash line, so the pick replaces it.
  const SLASH_PICK = { replaceText: true };
  assert.equal(insertSlashTypeAtSelection(slashSection.canvas._editor, "section", undefined, SLASH_PICK), true);
  slashSection.canvas.flushPendingChanges();
  const slashSectionSave = slashSection.requests[0];
  const slashSectionBlock = inserted(slashSectionSave);
  assert.deepEqual(slashSectionBlock.blocks[0].content, [
    { type: "text", value: "" },
  ], "the faithful slash-section request carries the server-stored empty text leaf");
  slashSection.echo([paragraph("original", "Original"), slashSectionBlock], {
    rev: 6,
    request_id: slashSectionSave.payload.request_id,
  });
  slashSectionSave.resolve({
    saved: true,
    rev: 6,
    request_id: slashSectionSave.payload.request_id,
  });
  await tick();
  assert.equal(slashSection.canvas._editor.commands.undo(), true,
    "a real slash-section replacement remains undoable after its full-run acknowledgement");
  assert.equal(
    slashSection.canvas._editor.getJSON().content.some(
      node => node.attrs?.bpId === slashSectionBlock.id,
    ),
    false,
    "slash-section undo removes the acknowledged inserted section",
  );
  assert.equal(slashSection.canvas._editor.state.doc.lastChild.textContent, "draft",
    "slash-section undo restores the trigger paragraph as a separate history event");
  slashSection.canvas.flushPendingChanges();
  assert.deepEqual(slashSection.requests[1].payload.ops.map(op => op.op), [
    "remove-block",
    "insert-after",
  ], "slash-section undo persists the replacement reversal");
  assert.equal(slashSection.requests[1].payload.ops[0].id, slashSectionBlock.id);
  assert.deepEqual(slashSection.requests[1].payload.ops[1].block.content, [
    { type: "text", value: "draft" },
  ]);
  slashSection.close();

  const tableRedo = await mount({
    revision: 10,
    blocks: [paragraph("original", "Original"), paragraph("target", "draft")],
  });
  tableRedo.canvas._editor.commands.setTextSelection(
    tableRedo.canvas._editor.state.doc.content.size - 1,
  );
  assert.equal(insertSlashTypeAtSelection(tableRedo.canvas._editor, "table", undefined, SLASH_PICK), true);
  tableRedo.canvas.flushPendingChanges();
  const tableInsertSave = tableRedo.requests[0];
  const insertedTable = inserted(tableInsertSave);
  tableRedo.echo([paragraph("original", "Original"), insertedTable], {
    rev: 11,
    request_id: tableInsertSave.payload.request_id,
  });
  tableInsertSave.resolve({
    saved: true,
    rev: 11,
    request_id: tableInsertSave.payload.request_id,
  });
  await tick();

  assert.equal(tableRedo.canvas._editor.commands.undo(), true,
    "the acknowledged slash-table insertion can be undone");
  tableRedo.canvas.flushPendingChanges();
  const tableUndoSave = tableRedo.requests[1];
  const restoredParagraph = inserted(tableUndoSave);
  tableRedo.echo([paragraph("original", "Original"), restoredParagraph], {
    rev: 12,
    request_id: tableUndoSave.payload.request_id,
  });
  tableUndoSave.resolve({
    saved: true,
    rev: 12,
    request_id: tableUndoSave.payload.request_id,
  });
  await tick();
  assert.equal(tableRedo.canvas._inflightOps, null,
    "the undo acknowledgement releases the canvas before redo");

  assert.equal(tableRedo.canvas._editor.commands.redo(), true,
    "the table insertion remains redoable after its undo acknowledgement");
  let bodyCellPosition = null;
  tableRedo.canvas._editor.state.doc.descendants((node, pos) => {
    if (bodyCellPosition == null && node.type.name === "bpTableCell") {
      bodyCellPosition = pos + 1;
    }
  });
  assert.ok(bodyCellPosition != null, "redo restores an editable body cell");
  tableRedo.canvas._editor.commands.setTextSelection(bodyCellPosition);
  tableRedo.canvas._editor.commands.insertContent("Studio mobile");
  assert.match(tableRedo.canvas._editor.state.doc.textContent, /Studio mobile/,
    "the immediate cell edit lands in the redone PM table before Studio reparenting");
  assert.equal(tableRedo.canvas.hasPendingChanges(), true,
    "redo plus immediate cell typing arms the canvas debounce");
  const movedStudioColumn = document.createElement("section");
  tableRedo.main.parentNode.appendChild(movedStudioColumn);
  movedStudioColumn.appendChild(tableRedo.main.querySelector("[phx-hook]"));
  assert.equal(tableRedo.canvas.hasPendingChanges(), true,
    "a connected-to-connected Studio column move preserves the redone table debounce");
  await new Promise(resolve => setTimeout(resolve, DEBOUNCE_MS * 4));
  assert.equal(tableRedo.requests.length, 3,
    "redo plus immediate cell typing survives Studio reparenting and debounces one save");
  const redoneTable = inserted(tableRedo.requests[2]);
  assert.equal(redoneTable.id, insertedTable.id,
    "redo preserves the acknowledged table identity");
  assert.equal(redoneTable.rows[0][0][0].value, "Studio mobile",
    "the immediate cell draft rides the redone table persistence batch");
  movedStudioColumn.remove();
  tableRedo.close();

  const responsiveProse = await mount({ revision: 13 });
  append(responsiveProse.canvas, " responsive draft");
  const responsiveEditor = responsiveProse.canvas._editor;
  assert.equal(responsiveProse.canvas.hasPendingChanges(), true,
    "ordinary prose arms the debounce before a responsive Studio move");
  const responsiveColumn = document.createElement("section");
  responsiveProse.main.parentNode.appendChild(responsiveColumn);
  responsiveColumn.appendChild(responsiveProse.main.querySelector("[phx-hook]"));
  assert.equal(responsiveProse.canvas._editor, responsiveEditor,
    "responsive reparenting preserves the mounted editor and its history");
  assert.equal(responsiveProse.canvas.hasPendingChanges(), true,
    "responsive reparenting preserves an ordinary prose debounce");
  await new Promise(resolve => setTimeout(resolve, DEBOUNCE_MS * 4));
  assert.equal(responsiveProse.requests.length, 1,
    "ordinary prose survives Studio reparenting and reaches persistence");
  assert.equal(
    responsiveProse.requests[0].payload.ops[0].patch.content[0].value,
    "Original responsive draft",
  );
  responsiveColumn.remove();
  responsiveProse.close();

  const removedCanvas = document.createElement("bp-paper-canvas");
  removedCanvas.blocks = [paragraph("removed", "Removed")];
  document.body.appendChild(removedCanvas);
  assert.ok(removedCanvas._editor, "a genuinely connected canvas mounts its editor");
  removedCanvas.remove();
  await tick();
  assert.equal(removedCanvas._editor, null,
    "a genuine removal still destroys the editor after the reparent grace microtask");

  const newerBoundaryDraft = await mount({ revision: 20 });
  newerBoundaryDraft.canvas._editor.commands.insertContentAt(
    newerBoundaryDraft.canvas._editor.state.doc.content.size,
    slashTypeToNode("table"),
  );
  newerBoundaryDraft.canvas.flushPendingChanges();
  const firstTableSave = newerBoundaryDraft.requests[0];
  const draftedTable = inserted(firstTableSave);
  const addRow = newerBoundaryDraft.canvas.querySelector('button[title="Add row"]');
  assert.ok(addRow, "the newly inserted table exposes its native structure control");
  addRow.click();
  newerBoundaryDraft.canvas.flushPendingChanges();
  newerBoundaryDraft.echo([paragraph("original", "Original"), draftedTable], {
    rev: 21,
    request_id: firstTableSave.payload.request_id,
  });
  firstTableSave.resolve({ saved: true, rev: 21, request_id: firstTableSave.payload.request_id });
  await tick();
  assert.equal(newerBoundaryDraft.requests.length, 2,
    "a newer table draft remains in its originating canvas long enough to save");
  const currentTableNode = () => newerBoundaryDraft.canvas._editor.getJSON().content.find(
    node => node.attrs?.bpId === draftedTable.id,
  );
  assert.equal(currentTableNode()?.content?.length, 3,
    "an older full-run acknowledgement cannot discard the newer table row");
  const secondTableSave = newerBoundaryDraft.requests[1];
  assert.deepEqual(secondTableSave.payload.ops.map(op => op.id), [draftedTable.id]);
  const latestTable = { ...draftedTable, ...secondTableSave.payload.ops[0].patch };
  newerBoundaryDraft.echo([paragraph("original", "Original"), latestTable], {
    rev: 22,
    request_id: secondTableSave.payload.request_id,
  });
  secondTableSave.resolve({ saved: true, rev: 22, request_id: secondTableSave.payload.request_id });
  await tick();
  assert.equal(currentTableNode()?.content?.length, 3,
    "the newest table acknowledgement preserves the edited pinned boundary");
  assert.equal(newerBoundaryDraft.canvas.hasPendingChanges(), false,
    "the newer boundary draft settles after its exact full-run acknowledgement");
  newerBoundaryDraft.close();

  // The answer to a save is lost, and somebody else writes in my words before I send it again. The new
  // answer carries their letters too: an undo takes my words and leaves theirs.
  const lostAnswer = await mount({ revision: 7 });
  append(lostAnswer.canvas, " MINE");
  lostAnswer.canvas.flushPendingChanges();
  const { request_id: lostRequest } = lostAnswer.requests[0].payload;
  lostAnswer.hook.disconnected();
  lostAnswer.requests[0].resolve(null);
  await tick();
  lostAnswer.hook.reconnected();
  lostAnswer.echo([paragraph("original", "Original MINE")], { rev: 8 });
  lostAnswer.echo([paragraph("original", "Original MIxxNE")], { rev: 9 });
  await tick();
  const again = lostAnswer.requests.at(-1);
  assert.equal(again.payload.request_id, lostRequest, "the same save is sent once more");
  assert.equal(lostAnswer.requests.length, 2);
  lostAnswer.echo([paragraph("original", "Original MIxxNE")], { rev: 9, request_id: lostRequest });
  again.resolve({ saved: true, rev: 8, request_id: lostRequest });
  await tick();
  lostAnswer.canvas._editor.view.dom.blur();
  await tick();
  assert.equal(textOf(lostAnswer.canvas), "Original MIxxNE");
  lostAnswer.canvas.undo();
  assert.equal(textOf(lostAnswer.canvas), "Originalxx", "their two letters stay");
  lostAnswer.canvas.flushPendingChanges();
  lostAnswer.close();

  const standalone = document.createElement("bp-paper-canvas");
  standalone.blocks = [paragraph("standalone", "Legacy host")];
  document.body.appendChild(standalone);
  await new Promise(resolve => setTimeout(resolve, 350));
  const standaloneBatches = [];
  standalone.addEventListener("bp-canvas-ops", event => standaloneBatches.push(event.detail.ops));
  append(standalone, " first");
  standalone.flushPendingChanges();
  append(standalone, " second");
  standalone.flushPendingChanges();
  assert.equal(standaloneBatches.length, 2,
    "standalone hosts that have not opted into acknowledgements continue emitting edits");
  standalone.remove();
  console.log("mounted canvas acknowledgement, stable-id, and source retry regressions passed");
} finally {
  window.close();
}
