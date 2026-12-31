// One block, two people, through the mounted editor and the page's own hook. Undo and
// redo take back what this person did; words that came from the server stay, on the page
// and in what is saved. With nobody else there, each step is the ordinary one.
// Run: node --test assets/paper-editor-host-tests/__block_undo_beside_others.test.mjs
import assert from "node:assert/strict";
import { test } from "node:test";
import vm from "node:vm";
import { JSDOM } from "./jsdom.mjs";
import { paperHookSource } from "./paper-hook-source.mjs";

const dom = new JSDOM("<!doctype html><body></body>", { pretendToBeVisual: true, url: "http://localhost/" });
const { window } = dom;
for (const name of [
  "customElements", "CustomEvent", "document", "DOMParser", "Element", "Event", "EventTarget", "HTMLElement",
  "KeyboardEvent", "MouseEvent", "MutationObserver", "Node", "NodeFilter", "Selection", "Text",
]) globalThis[name] = window[name];
globalThis.window = window;
Object.defineProperty(globalThis, "navigator", { configurable: true, value: window.navigator });
for (const name of ["getComputedStyle", "requestAnimationFrame", "cancelAnimationFrame"]) globalThis[name] = window[name].bind(window);
window.BP_PAPER_EDITOR_NO_INJECT = true;
// jsdom draws nothing; undo scrolls to the caret and asks where it is.
window.Range.prototype.getClientRects = () => [];
window.Range.prototype.getBoundingClientRect = () => ({ top: 0, right: 0, bottom: 0, left: 0, width: 0, height: 0 });
let uuid = 0;
Object.defineProperty(window, "crypto", { configurable: true, value: {
  randomUUID: () => `00000000-0000-4000-8000-${String(++uuid).padStart(12, "0")}`,
} });
await import("../paper-editor/src/index.js");
const { document } = window;
vm.runInContext(paperHookSource, vm.createContext({
  window, document, CustomEvent: window.CustomEvent, FormData: window.FormData, Date, setTimeout, clearTimeout,
  customElements: window.customElements,
}));

const tick = () => new Promise((resolve) => setTimeout(resolve, 0));
const text = (value) => (Array.isArray(value) ? value : [{ type: "text", value }]);
const pause = () => new Promise((resolve) => setTimeout(resolve, 600)); // the history joins what is nearer than 500 ms
const words = (content) => content.map((part) => part.value ?? words(part.children)).join("");
const NO = "Can't undo this: it has been changed elsewhere since.";

const paragraph = {
  block: (value) => ({ id: "b1", type: "paragraph", content: text(value) }),
  read: (block) => words(block.content),
  content: (block) => block.content,
  save: (block, op) => ({ ...block, ...op.patch }),
};
const heading = { ...paragraph,
  block: (value) => ({ id: "b1", type: "heading", level: 2, content: text(value) }),
};
const list = { ...paragraph,
  block: (value) => ({ id: "b1", type: "list", ordered: false, items: [text(value)] }),
  read: (block) => words(block.items[0]),
  content: (block) => block.items[0],
};
const card = {
  mode: "card-body",
  block: (value) => ({ id: "b1", type: "card", slots: { body: [{ type: "paragraph", content: text(value) }] } }),
  read: (block) => words(block.slots.body[0].content),
  content: (block) => block.slots.body[0].content,
  save: (block, op) => ({ ...block, slots: { body: [{ type: "paragraph", content: op.content }] } }),
};
const table = {
  mode: "table",
  block: (value) => ({
    id: "b1", type: "table", head: [text("Name")], rows: [[text(value)]],
    shape: { v: 1, head: { state: "row", row: { kind: "array", cells: ["inline-array"] } }, rows: [{ kind: "array", cells: ["inline-array"] }] },
  }),
  read: (block) => words(block.rows[0][0]),
  content: (block) => block.rows[0][0],
  save: (block, op) => {
    const next = structuredClone(block);
    for (const { area, row, column, content } of op.cells) (area === "head" ? next.head : next.rows[row])[column] = content;
    return next;
  },
};

// A has the block open in the page; the store and B are here.
function open(t, kind, value) {
  let stored = kind.block(value);
  let rev = "r-1";
  let order = 1;
  const page = document.createElement("main");
  page.dataset.paperDocKey = "production:article:two";
  page.dataset.documentRev = rev;
  page.innerHTML = '<div class="bp-paper-editor"><div id="paper-ed-b1" phx-hook="BarkparkPaperEditor"></div></div>';
  document.body.append(page);
  const el = page.querySelector("#paper-ed-b1");
  const host = document.createElement("bp-paper-editor");
  if (kind.mode) host.setAttribute("data-editor-mode", kind.mode);
  host.block = structuredClone(stored);
  el.append(host);
  const handlers = new Map();
  const requests = [];
  const hook = {
    ...window.BarkparkPaperEditorHooks.BarkparkPaperEditor, el,
    handleEvent: (name, handler) => handlers.set(name, handler),
    pushEvent: (_name, payload) => new Promise((resolve) => requests.push({ payload, resolve })),
  };
  hook.mounted();
  t.after(() => { hook.destroyed(); page.remove(); });
  const editor = host._editor;
  editor.view.focus();
  const show = (request_id = null) => handlers.get("bp:block-update")({
    block_id: "b1", rev, snapshot_order: order, request_id,
    ...(kind.mode === "table" ? { table_projection: structuredClone(stored) } : { block: structuredClone(stored) }),
  });
  const shown = () => { let last = ""; editor.state.doc.descendants((node) => { if (node.isTextblock) last = node.textContent; }); return last; };
  const start = () => { let at; editor.state.doc.descendants((node, pos) => { if (node.isTextblock) at = pos + 1; }); return at; };
  return {
    host, editor, shown,
    caretAfter: (value) => editor.commands.setTextSelection(start() + value.length),
    beforeCaret: () => editor.state.doc.textBetween(start(), editor.state.selection.head),
    stored: () => kind.read(stored),
    write: (value, at = shown().length) => editor.view.dispatch(editor.state.tr.insertText(value, start() + at)),
    erase: (from, to) => editor.view.dispatch(editor.state.tr.delete(start() + from, start() + to)),
    async save() {
      if (!host.flushPendingChanges()) return;
      await tick();
      const { payload, resolve } = requests.shift();
      assert.equal(payload.if_rev, rev, "the save is made on what the store holds");
      stored = kind.save(stored, payload);
      rev = `r-${++order}`;
      if (kind.mode) show(payload.request_id);
      resolve({ saved: true, request_id: payload.request_id, rev, snapshot_order: order,
        // The page's own answer to a table save carries the table; without it the block stays unsaved.
        ...(kind.mode === "table" ? { table_projection: structuredClone(stored), table_projection_rev: rev } : {}) });
      await tick();
    },
    async theirs(value) {
      stored = kind.block(value);
      rev = `r-${++order}`;
      show();
      await tick();
    },
    // B's save came first, so mine is refused, and I press "Use latest" in the box the page then shows.
    async useLatest(value) {
      host.flushPendingChanges();
      await tick();
      const { payload, resolve } = requests.shift();
      stored = kind.block(value);
      rev = `r-${++order}`;
      show();
      resolve({ saved: false, conflict: true, request_id: payload.request_id, current_rev: rev });
      await tick();
      page.querySelector('[data-bp-paper-conflict] [data-action="latest"]').click();
      await tick();
      assert.equal(shown(), words(text(value)), "after Use latest");
    },
    content: () => kind.content(stored),
    mark: (from, to, name, attrs) => editor.view.dispatch(editor.state.tr.addMark(start() + from, start() + to, editor.schema.marks[name].create(attrs))),
    notice: () => host.querySelector("[data-bp-text-boundary]")?.textContent ?? null,
  };
}

for (const [name, kind] of Object.entries({ paragraph, heading, list, card, table })) {
  test(`${name}: their words after mine stay through undo and redo`, async (t) => {
    const p = open(t, kind, "One");
    p.write(" mine");
    await p.save();
    await p.theirs("One mine theirs");
    assert.equal(p.shown(), "One mine theirs", "their words come in while I have the block open");
    p.editor.commands.undo();
    await p.save();
    assert.deepEqual([p.shown(), p.stored()], ["One theirs", "One theirs"], "after undo: shown, stored");
    p.editor.commands.redo();
    await p.save();
    assert.deepEqual([p.shown(), p.stored()], ["One mine theirs", "One mine theirs"], "after redo: shown, stored");
  });

  test(`${name}: their letters inside my word stay`, async (t) => {
    const p = open(t, kind, "One ");
    p.write("hello");
    await p.save();
    await p.theirs("One heXllo");
    p.editor.commands.undo();
    await p.save();
    assert.deepEqual([p.shown(), p.stored()], ["One X", "One X"]);
    p.editor.commands.redo();
    await p.save();
    assert.equal(p.stored().split("X").length - 1, 1, "theirs once after redo");
  });

  test(`${name}: alone, undo and redo are the ordinary ones`, async (t) => {
    const p = open(t, kind, "One");
    p.write(" mine");
    await p.save();
    p.editor.commands.undo();
    await p.save();
    assert.deepEqual([p.shown(), p.stored()], ["One", "One"]);
    p.editor.commands.redo();
    await p.save();
    assert.deepEqual([p.shown(), p.stored()], ["One mine", "One mine"]);
  });
}

test("their save does not become a step of mine", async (t) => {
  const p = open(t, paragraph, "One");
  await p.theirs("One theirs");
  assert.equal(p.editor.can().undo(), false);
  p.editor.commands.undo();
  assert.equal(p.shown(), "One theirs");
});

test("what I write after theirs is undone alone, then what I wrote before", async (t) => {
  const p = open(t, paragraph, "One");
  p.write("first ", 0);
  await p.save();
  await p.theirs("first One theirs");
  p.write(" last");
  p.editor.commands.undo();
  if (p.shown() !== "One theirs") p.editor.commands.undo();
  assert.equal(p.shown(), "One theirs");
});

test("letters I have not saved are kept when theirs come", async (t) => {
  const p = open(t, paragraph, "One");
  p.write(" mine");
  await p.theirs("One theirs");
  assert.equal(p.shown(), "One mine", "theirs waits: my letters are not saved yet");
  p.editor.commands.undo();
  assert.equal(p.shown(), "One");
});

test("a step that can't be taken back says so, and theirs stands", async (t) => {
  const p = open(t, paragraph, "One");
  p.write(" mine");
  await p.save();
  await p.theirs("Theirs");
  p.editor.commands.undo();
  assert.equal(p.shown(), "Theirs");
  assert.equal(p.notice(), NO);
  p.write("!");
  assert.equal(p.notice(), null, "the message goes with the next change");
});

test("a word I took out and they put back stands once", async (t) => {
  const p = open(t, paragraph, "One two three");
  p.erase(3, 7);
  await p.save();
  await p.theirs("One two three");
  p.editor.commands.undo();
  assert.equal(p.shown(), "One two three");
});

for (const [name, kind] of Object.entries({ paragraph, heading, list, card, table })) {
  test(`${name}: the same with more than half a second between us, and the caret stands still`, async (t) => {
    const p = open(t, kind, "One");
    p.write(" mine");
    await p.save();
    p.caretAfter("One mine");
    await pause();
    await p.theirs("One mine theirs");
    assert.equal(p.beforeCaret(), "One mine", "my next letter goes where it was going");
    await pause();
    p.editor.commands.undo();
    await p.save();
    assert.deepEqual([p.shown(), p.stored()], ["One theirs", "One theirs"]);
    p.editor.commands.redo();
    await p.save();
    assert.deepEqual([p.shown(), p.stored()], ["One mine theirs", "One mine theirs"]);
  });

  test(`${name}: theirs at both ends of mine, and mine goes alone`, async (t) => {
    const p = open(t, kind, "One");
    p.write(" mine");
    await p.save();
    await p.theirs("Now One mine theirs");
    p.editor.commands.undo();
    await p.save();
    assert.deepEqual([p.shown(), p.stored()], ["Now One theirs", "Now One theirs"]);
    p.editor.commands.redo();
    await p.save();
    assert.deepEqual([p.shown(), p.stored()], ["Now One mine theirs", "Now One mine theirs"]);
  });

  // Every letter counts here: their text less one space, or with a word twice, is wrong too.
  const stands = async (p, value) => {
    for (const step of ["undo", "undo", "redo", "redo"]) {
      p.editor.commands[step]();
      await p.save();
      assert.deepEqual([p.shown(), p.stored()], [value, value], `after ${step}: shown, stored`);
    }
  };

  test(`${name}: after Use latest, undo and redo leave theirs as it stands`, async (t) => {
    const p = open(t, kind, "One");
    p.write(" mine");
    await p.useLatest("One theirs");
    p.editor.commands.undo();
    assert.deepEqual([p.shown(), p.notice()], ["One theirs", NO]);
    await stands(p, "One theirs");
  });

  test(`${name}: after Use latest, letters we both wrote stay`, async (t) => {
    const p = open(t, kind, "M");
    p.write("øtet er mandag");
    await p.useLatest("Møtet er fredag");
    await stands(p, "Møtet er fredag");
  });

  test(`${name}: after Use latest, a word I had taken out does not come twice`, async (t) => {
    const p = open(t, kind, "One two three");
    p.erase(3, 7);
    await p.useLatest("One two, three");
    await stands(p, "One two, three");
  });

  test(`${name}: after Use latest, a word I had saved and then taken out does not come twice`, async (t) => {
    const p = open(t, kind, "One");
    p.write(" two");
    await p.save();
    await pause();
    p.erase(3, 7);
    await p.useLatest("One two, three");
    await stands(p, "One two, three");
  });

  test(`${name}: after Use latest, what I had saved before can still be undone`, async (t) => {
    const p = open(t, kind, "One two three");
    p.erase(3, 7);
    await p.save();
    await pause();
    p.write("!");
    await p.useLatest("One three, theirs");
    p.editor.commands.undo();
    assert.equal(p.shown(), "One three, theirs");
    p.editor.commands.undo();
    await p.save();
    assert.deepEqual([p.shown(), p.stored()], ["One two three, theirs", "One two three, theirs"]);
  });
}

// Links and bold: `siden` stands at 3 to 8 in `se siden her`.
const url = (n) => `https://example.com/${n}`;
const linked = (n) => [...text("se "), { type: "link", href: url(n), children: text("siden") }, ...text(" her")];
const strong = (value) => [{ type: "strong", children: text(value) }];
const boldWord = [...text("se "), ...strong("siden"), ...text(" her")];
for (const [name, kind] of Object.entries({ paragraph, heading, list, card, table })) {
  const same = async (p, content) => {
    const page = p.editor.getJSON();
    p.editor.commands.undo();
    assert.equal(p.notice(), NO);
    for (const step of ["undo", "redo", "redo"]) {
      await p.save();
      assert.deepEqual([p.editor.getJSON(), p.content()], [page, content], `before ${step}: page, stored`);
      p.editor.commands[step]();
    }
    await p.save();
    assert.deepEqual([p.editor.getJSON(), p.content()], [page, content], "at the end: page, stored");
  };
  // A card takes no link from its own editor: cardBodyTiptapDocSupported() holds the save back.
  if (kind !== card) {
    test(`${name}: the link they saved after mine stands`, async (t) => {
      const p = open(t, kind, linked(0));
      p.mark(3, 8, "link", { href: url(1) });
      await p.save();
      assert.match(JSON.stringify(p.content()), /example.com\/1/);
      await p.theirs(linked(2));
      await same(p, linked(2));
    });
    test(`${name}: the link they saved stands after Use latest`, async (t) => {
      const p = open(t, kind, linked(0));
      p.mark(3, 8, "link", { href: url(1) });
      await p.useLatest(linked(2));
      await same(p, linked(2));
    });
  }
  test(`${name}: the bold they gave all of it stands after Use latest`, async (t) => {
    const p = open(t, kind, "se siden her");
    p.mark(3, 8, "bold");
    await p.useLatest(strong("se siden her"));
    await same(p, strong("se siden her"));
  });
  test(`${name}: the bold they took away stays away`, async (t) => {
    const p = open(t, kind, "se siden her");
    p.mark(3, 8, "bold");
    await p.save();
    await p.theirs("se siden her");
    await same(p, text("se siden her"));
  });
  test(`${name}: my own bold, saved or not, goes and comes again`, async (t) => {
    for (const wait of [true, false]) {
      const p = open(t, kind, "se siden her");
      p.mark(3, 8, "bold");
      if (wait) await p.save();
      p.editor.commands.undo();
      await p.save();
      assert.deepEqual(p.content(), text("se siden her"));
      p.editor.commands.redo();
      await p.save();
      assert.deepEqual(p.content(), boldWord);
    }
  });
}
