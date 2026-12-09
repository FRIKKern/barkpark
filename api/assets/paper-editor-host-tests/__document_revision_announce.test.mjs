// task-904659f0c8145633: Publish moves a non-paper document to a new revision
// that no save reply carries. The server announces it with
// bp:document-revision; the exit coordinator must base the next save on it,
// or the edit is refused as stale and pauses for review.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";
import { JSDOM } from "./jsdom.mjs";

const KEY = "production:publication:pub-1";
const dom = new JSDOM(`
  <main data-paper-doc-key="${KEY}" data-document-rev="r-draft">
    <div class="bp-paper-editor">
      <div id="paper-ed-a" phx-hook="BarkparkPaperEditor"><bp-paper-editor></bp-paper-editor></div>
      <div id="paper-ed-b" phx-hook="BarkparkPaperEditor"><bp-paper-editor></bp-paper-editor></div>
    </div>
  </main>
`);
const { window } = dom;
let uuid = 0;
Object.defineProperty(window, "crypto", { configurable: true, value: {
  randomUUID: () => `00000000-0000-4000-8000-${String(++uuid).padStart(12, "0")}`,
} });
const context = vm.createContext({
  window,
  document: window.document,
  CustomEvent: window.CustomEvent,
  FormData: window.FormData,
  Date,
  setTimeout,
  clearTimeout,
  customElements: { whenDefined: () => Promise.resolve() },
});
vm.runInContext(
  readFileSync(new URL("../../priv/static/assets/bp-paper-editor-hooks.js", import.meta.url), "utf8"),
  context,
);

const Hooks = window.BarkparkPaperEditorHooks;
const calls = [];
const replies = [];
const mounts = [...window.document.querySelectorAll('[phx-hook="BarkparkPaperEditor"]')]
  .map((el) => {
    const handlers = new Map();
    const hook = {
      ...Hooks.BarkparkPaperEditor,
      el,
      handleEvent: (name, handler) => handlers.set(name, handler),
      pushEvent: (name, payload) => {
        if (name !== "paper-op") return Promise.resolve({});
        calls.push(payload);
        return new Promise((resolve) => replies.push(resolve));
      },
    };
    hook.mounted();
    return { el, handlers };
  });
const tick = () => new Promise((resolve) => setTimeout(resolve, 0));
const edit = (index, text) => mounts[index].el.querySelector("bp-paper-editor").dispatchEvent(
  new window.CustomEvent("bp-op", {
    bubbles: true,
    detail: { op: "patch-block", id: `block-${index}`, patch: { text } },
  }),
);
const announce = (rev) => mounts.forEach(({ handlers }) =>
  handlers.get("bp:document-revision")?.({ rev, document_key: KEY }));

for (const { handlers } of mounts) {
  assert.equal(typeof handlers.get("bp:document-revision"), "function",
    "every editor member listens for the announced revision");
}

// Control: before any announcement the save is based on the rendered revision.
edit(0, "one");
assert.equal(calls.length, 1);
assert.equal(calls[0].if_rev, "r-draft", "the first save uses data-document-rev");
replies.shift()({ saved: true, request_id: calls[0].request_id, rev: "r-draft-2" });
await tick();

// Publish: every member hears the same push; the next save is based on it.
announce("r-published");
edit(1, "two");
assert.equal(calls.length, 2);
assert.equal(calls[1].if_rev, "r-published",
  "the save after Publish is based on the announced revision, not the old reply");
replies.shift()({ saved: true, request_id: calls[1].request_id, rev: "r-after" });
await tick();
assert.equal(window.document.querySelector("[data-bp-paper-conflict]"), null);

// A repeat of an already-announced revision is ignored, not observed again.
announce("r-published");
edit(0, "three");
assert.equal(calls[2].if_rev, "r-after", "a repeated announcement cannot roll the base back");

console.log("ok document revision announcement: adopted, deduplicated, heard by every member");

// Mount the real Beta editors so the review buttons, pending debounce, and
// queued writes all go through the browser's save coordinator.
for (const name of [
  "customElements", "CustomEvent", "document", "DOMParser", "Element", "Event",
  "EventTarget", "HTMLElement", "KeyboardEvent", "MouseEvent", "MutationObserver",
  "Node", "NodeFilter", "Selection", "Text",
]) globalThis[name] = window[name];
globalThis.window = window;
Object.defineProperty(globalThis, "navigator", { configurable: true, value: window.navigator });
globalThis.getComputedStyle = window.getComputedStyle.bind(window);
window.BP_PAPER_EDITOR_NO_INJECT = true;
await import("../paper-editor/src/index.js");

const { test } = await import("node:test");
const paragraph = (id, value) => ({ id, type: "paragraph", content: [{ type: "text", value }] });

function mountBeta(t) {
  const key = "production:article:conflicts";
  const base = "e-first";
  const peerRev = "f-peer";
  const retryRev = "a-retry";
  let rev = base;
  let order = 9;
  const blocks = { p1: paragraph("p1", "One"), p2: paragraph("p2", "Two") };
  const editorRoot = window.document.createElement("main");
  editorRoot.dataset.paperDocKey = key;
  editorRoot.dataset.documentRev = rev;
  editorRoot.innerHTML = '<div class="bp-paper-editor"></div>';
  window.document.body.append(editorRoot);
  const requests = [];
  const editors = {};
  const hooks = {};
  const listeners = {};

  for (const id of Object.keys(blocks)) {
    const wrapper = window.document.createElement("div");
    wrapper.id = `paper-ed-${id}`;
    wrapper.setAttribute("phx-hook", "BarkparkPaperEditor");
    const editor = window.document.createElement("bp-paper-editor");
    editor.block = blocks[id];
    wrapper.append(editor);
    editorRoot.firstElementChild.append(wrapper);
    const handlers = new Map();
    const hook = {
      ...Hooks.BarkparkPaperEditor,
      el: wrapper,
      handleEvent: (name, handler) => handlers.set(name, handler),
      pushEvent: (name, payload) => {
        assert.equal(name, "paper-op");
        return new Promise((resolve) => requests.push({ payload, resolve }));
      },
    };
    hook.mounted();
    editors[id] = editor;
    hooks[id] = hook;
    listeners[id] = handlers;
  }

  function snapshot(snapshotRev, snapshotBlocks, snapshotOrder = order) {
    for (const block of Object.values(snapshotBlocks)) {
      for (const handlers of Object.values(listeners)) {
        handlers.get("bp:block-update")({
          block_id: block.id, block, rev: snapshotRev, snapshot_order: snapshotOrder,
          request_id: null,
        });
      }
    }
    for (const handlers of Object.values(listeners)) {
      handlers.get("bp:document-revision")({
        rev: snapshotRev, document_key: key, snapshot_order: snapshotOrder, block_snapshot: true,
      });
    }
  }

  async function settle(request, savedRev) {
    const { payload, resolve } = request;
    if (payload.if_rev === rev) {
      blocks[payload.id] = { ...blocks[payload.id], ...payload.patch };
      rev = savedRev;
      resolve({ saved: true, request_id: payload.request_id, rev, snapshot_order: ++order });
    } else {
      snapshot(rev, blocks);
      resolve({ saved: false, request_id: payload.request_id, conflict: true, current_rev: rev });
    }
    await tick();
  }

  t.after(() => {
    for (const hook of Object.values(hooks)) hook.destroyed();
    editorRoot.remove();
  });

  return {
    base, peerRev, retryRev, requests, blocks, settle, snapshot,
    changePeer(p1Changed = false) {
      if (p1Changed) blocks.p1 = paragraph("p1", "One B");
      blocks.p2 = paragraph("p2", "Two B");
      rev = peerRev;
      order += 1;
      return { ...blocks };
    },
    type(id, suffix) {
      const editor = editors[id]._editor;
      editor.view.dispatch(editor.state.tr.insertText(suffix, editor.state.doc.content.size - 1));
    },
    flush: (id) => editors[id].flushPendingChanges(),
    pending: (id) => editors[id].hasPendingChanges(),
    text: (id) => editors[id]._editor.getText(),
    banner: () => editorRoot.querySelector("[data-bp-paper-conflict]"),
    reconnect() {
      for (const hook of Object.values(hooks)) hook.disconnected?.();
      for (const hook of Object.values(hooks)) hook.reconnected?.();
    },
    unsaved: (id) => hooks[id]._exitCoordinator.firstUnsavedWithin(hooks[id].el) != null,
    choose(action) {
      const button = editorRoot.querySelector(`[data-bp-paper-conflict] [data-action="${action}"]`);
      assert.ok(button && !button.disabled, `the ${action} button is available`);
      button.click();
    },
  };
}

test("Use latest replaces only p2 and keeps the unsent edit to p1", async (t) => {
  const beta = mountBeta(t);
  beta.type("p2", " A");
  beta.flush("p2");
  beta.changePeer();
  await beta.settle(beta.requests[0]);
  beta.type("p1", " A");
  assert.equal(beta.pending("p1"), true);
  beta.choose("latest");
  assert.equal(beta.text("p2"), "Two B");
  assert.equal(beta.text("p1"), "One A");
  assert.equal(beta.pending("p1"), true);
  assert.equal(beta.flush("p1"), true);
  await beta.settle(beta.requests[1], "c-next");
  assert.equal(beta.blocks.p1.content[0].value, "One A");
  assert.equal(beta.banner(), null);
});

test("Keep mine on p2 leaves the queued p1 edit on its authored revision", async (t) => {
  const beta = mountBeta(t);
  beta.type("p2", " A");
  beta.flush("p2");
  beta.type("p1", " A");
  beta.flush("p1");
  assert.equal(beta.requests.length, 1, "p1 is queued behind p2");
  beta.changePeer(true);
  await beta.settle(beta.requests[0]);
  beta.choose("keep");
  assert.equal(beta.requests[1].payload.if_rev, beta.peerRev);
  await beta.settle(beta.requests[1], beta.retryRev);
  const p1 = beta.requests[2];
  assert.equal(p1.payload.id, "p1");
  assert.equal(p1.payload.if_rev, beta.base);
  await beta.settle(p1, "c-next");
  assert.ok(beta.banner());
  assert.equal(beta.blocks.p1.content[0].value, "One B");
  assert.equal(beta.text("p1"), "One A");
  beta.choose("latest");
  assert.equal(beta.text("p1"), "One B");
  assert.equal(beta.text("p2"), "Two A");
});

test("a successful Keep mine retires queued and repeated pre-retry snapshots", async (t) => {
  const beta = mountBeta(t);
  beta.type("p2", " A");
  beta.flush("p2");
  const peer = beta.changePeer(true);
  await beta.settle(beta.requests[0]);
  beta.choose("keep");
  await beta.settle(beta.requests[1], beta.retryRev);
  assert.equal(beta.text("p2"), "Two A", "the queued peer copy is superseded");
  beta.snapshot(beta.peerRev, peer, 10);
  assert.equal(beta.text("p2"), "Two A", "the repeated peer copy is superseded");
  assert.equal(beta.text("p1"), "One B", "the clean peer block shows the stored edit");
  beta.type("p2", " again");
  beta.flush("p2");
  assert.equal(beta.requests[2].payload.if_rev, beta.retryRev);
  await beta.settle(beta.requests[2], "c-next");
  assert.equal(beta.blocks.p2.content[0].value, "Two A again");
  assert.equal(beta.banner(), null);
});

test("a lower snapshot order from a new LiveView becomes the next save base", (t) => {
  const beta = mountBeta(t);
  beta.snapshot("r-before-reconnect", { p2: paragraph("p2", "Before") }, ["server-z", 40]);
  assert.equal(beta.text("p2"), "Before");
  beta.reconnect();
  beta.snapshot("r-after-reconnect", { p2: paragraph("p2", "After") }, ["server-a", 2]);
  beta.snapshot("r-out-of-order", { p2: paragraph("p2", "Older") }, ["server-a", 1]);
  beta.snapshot("r-old-session", { p2: paragraph("p2", "Before") }, ["server-z", 41]);
  assert.equal(beta.text("p2"), "After");
  beta.type("p2", " A");
  beta.flush("p2");
  assert.equal(beta.requests[0].payload.if_rev, "r-after-reconnect");
});

test("Use latest keeps the banner and draft when the block skips an older snapshot", async (t) => {
  const beta = mountBeta(t);
  beta.type("p1", " unsent");
  beta.snapshot("r-current", { p2: paragraph("p2", "Current") }, 20);
  beta.type("p2", " A");
  beta.flush("p2");
  beta.snapshot("r-older", { p2: paragraph("p2", "Older") }, 19);
  const { payload, resolve } = beta.requests[0];
  resolve({ saved: false, request_id: payload.request_id, conflict: true, current_rev: "r-older" });
  await tick();
  assert.ok(beta.banner());
  assert.equal(beta.unsaved("p2"), true);
  beta.choose("latest");
  assert.equal(beta.text("p2"), "Current A");
  assert.ok(beta.banner());
  assert.equal(beta.unsaved("p2"), true);
  beta.snapshot("r-latest", { p2: paragraph("p2", "Latest") }, 21);
  beta.choose("latest");
  assert.equal(beta.text("p2"), "Latest");
  assert.equal(beta.banner(), null);
  assert.equal(beta.unsaved("p2"), false);
});
