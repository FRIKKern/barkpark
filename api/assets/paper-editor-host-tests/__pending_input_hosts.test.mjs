// Mounted consumer contracts. Hosts bind a canvas seed to a destination,
// including their own field key. Only synthetic transports and data are used.
import assert from "node:assert/strict";
import { after, test } from "node:test";
import { paragraph, replay, window } from "../paper-editor/src/canvas/source-flush-mounted-harness.mjs";

after(() => window.close());
const id = "synth-body-p-3";
const code = value => ({ id, type: "code", value });
const area = canvas => canvas.querySelector(".bp-canvas-code-area");
const event = (element, name) => element.dispatchEvent(new window.Event(name, { bubbles: true }));
function type(input, text) {
  input.value = text;
  event(input, "input");
}
function mount(t, blocks) {
  const canvas = document.createElement("bp-paper-canvas");
  canvas.blocks = blocks;
  canvas.acknowledgedSaves = true;
  document.body.append(canvas);
  t.after(() => canvas.remove());
  const sent = [];
  canvas.addEventListener("bp-canvas-ops", e => sent.push(e.detail));
  return { canvas, sent };
}

const destinations = {
  "LiveView Studio": (doc, field) => ["dataset:paper:" + doc, "document", field, "run"],
  "Reader edit": (doc, field) => ["dataset:paper:" + doc, "section", field, "run"],
  HTTP: (doc, field) => ["/scope/v1/data/doc/fixture/paper/" + doc + "/ops", field],
  Barkdown: (doc, field) => ["connection", "source", "/" + doc + "/" + field],
  Barkever: (doc, field) => ["replica", doc, field],
  "React Studio": (doc, field) => ["scope", "editor", "paper", doc, field],
  anonymous: () => Symbol("anonymous"),
};
for (const [host, destination] of Object.entries(destinations)) {
  for (const count of [1, 2]) {
    for (const changeField of [false, true]) {
      test(host + " switches " + (changeField ? "field" : "document") + " / " + count, t => {
        t.mock.timers.enable({ apis: ["setTimeout"] });
        const x = destination("X", "body");
        const y = changeField ? destination("X", "summary") : destination("Y", "body");
        assert.notDeepEqual(x, y);
        const { canvas, sent } = mount(t, [code("identical")]);
        const peer = count === 2 && mount(t, [code("other tab")]);
        const owner = new Map([[canvas.pendingInputScope().seed, x]]);
        const routed = [];
        canvas.addEventListener("bp-canvas-ops", () => routed.push(owner.get(canvas.pendingInputScope().seed)));
        const input = area(canvas);
        type(input, "saved under X");
        canvas.flushPendingChanges();
        const first = sent[0];
        type(input, "X recovery");
        const old = canvas.pendingInputScope();
        const captured = canvas.recoverySnapshot();
        assert.equal(captured.blocks[0].value, "X recovery");
        canvas.blocks = [code("identical")];
        owner.set(canvas.pendingInputScope().seed, y);
        event(input, "blur");
        t.mock.timers.tick(700);
        assert.equal(canvas.acknowledgeOps(first.seq, true), false);
        assert.equal(canvas.resolveConflictWithServerBlocksV2([code("late")], {
          discardIds: old.ids, token: old.token,
        }), false);
        assert.equal(canvas.hasPendingChanges(), false);
        assert.deepEqual(canvas.recoverySnapshot({ seed: old.seed }), captured);
        assert.equal(area(canvas).value, "identical");
        assert.deepEqual(routed, [x]);
        type(area(canvas), "Y only");
        canvas.flushPendingChanges();
        assert.deepEqual(routed, [x, y]);
        assert.equal(sent[1].ops[0].patch.value, "Y only");
        if (peer) {
          assert.equal(area(peer.canvas).value, "other tab");
          assert.deepEqual(peer.sent, []);
        }
      });
    }
  }
}

for (const action of ["Load", "Put back"]) {
  test("React Studio #1822 / " + action + " after 412 and deferred live read", async t => {
    t.mock.timers.enable({ apis: ["setTimeout"] });
    const initial = [paragraph("p", "before"), code("before")];
    const { canvas, sent } = mount(t, initial);
    const offers = new Map();
    const capture = key => offers.set(key, canvas.recoverySnapshot());
    const remote = [paragraph("p", "server"), code("server")];
    type(area(canvas), "paused");
    canvas.flushPendingChanges();
    const receipt = sent[0].seq;
    canvas.identifyOpsRequest(receipt, "refused");
    const response = await Promise.resolve({ status: 412 });
    if (response.status === 412) canvas.acknowledgeOps(receipt, false);
    capture("earlier");
    assert.equal(canvas.applyServerBlocksIfIdle(remote), false);
    const read = Promise.resolve(remote);
    canvas._editor.view.dispatch(canvas._editor.state.tr.insertText("new words ", 1));
    type(area(canvas), "new code");
    const loaded = await read;
    assert.equal(canvas.applyServerBlocksIfIdle(loaded), false);
    t.mock.timers.tick(600);
    assert.equal(sent.length, 1, "paper stays paused");
    capture("during read");
    canvas.resolveConflictWithServerBlocks(loaded);
    assert.equal(canvas.hasPendingChanges(), false);
    assert.equal(area(canvas).value, "server");
    if (action === "Put back") {
      const kept = offers.get("during read").blocks;
      canvas.blocks = kept;
      assert.equal(area(canvas).value, "new code");
      assert.equal(canvas._editor.state.doc.firstChild.textContent, "new words before");
    }
    assert.equal(offers.get("during read").blocks[1].value, "new code");
    assert.equal(offers.get("during read").blocks[0].content[0].value, "new words before");
    capture("later");
    offers.delete("later");
    assert.equal(offers.get("earlier").blocks[1].value, "paused");
    assert.equal(canvas.acknowledgeOps(receipt, true), false);
    type(area(canvas), "after choice");
    canvas.flushPendingChanges();
    const seq = sent.at(-1).seq;
    canvas.identifyOpsRequest(seq, "exact");
    const confirmed = canvas.recoverySnapshot().blocks;
    type(area(canvas), "successor");
    canvas.applyServerBlocks(confirmed, { mode: "own-stale", requestId: "exact" });
    canvas.acknowledgeOps(seq, true);
    assert.deepEqual(canvas.blocks, confirmed);
    assert.equal(area(canvas).value, "successor");
    assert.equal(canvas.hasPendingChanges(), true);
  });
}

test("an IME candidate is recoverable while a separable committed edit saves", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { canvas, sent } = mount(t, [code("body"), { type: "field-string", id: "field", value: "old" }]);
  const input = area(canvas);
  event(input, "compositionstart");
  type(input, "candidate");
  type(canvas.querySelector(".bp-canvas-field-control"), "committed");
  canvas.applyServerBlocks([code("remote")]);
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(sent[0].ops.map(op => op.id), ["field"]);
  assert.ok(canvas.recoverySnapshot().raw_input.some(v => v.id === id && v.candidate === "candidate"));
  canvas.acknowledgeOps(sent[0].seq, true);
  assert.equal(canvas.hasPendingChanges(), true);
  event(input, "compositionend");
  canvas.flushPendingChanges();
  assert.deepEqual(sent[1].ops.map(op => op.id), [id]);
  assert.equal(sent[1].ops[0].patch.value, "candidate");
});

test("invalid fleet JSON stays raw through apply and resets on an equal seed", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const blocks = [code("old"), { id: "cards", type: "cards", items: [] }];
  const { canvas, sent } = mount(t, blocks);
  const control = () => canvas.querySelector(".bp-fleet-edit-area");
  const clean = control().value;
  type(control(), "[{");
  type(area(canvas), "committed");
  canvas.applyServerBlocks([code("remote")]);
  canvas.flushPendingChanges();
  assert.deepEqual(sent[0].ops.map(op => op.id), [id]);
  canvas.acknowledgeOps(sent[0].seq, true);
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(control().value, "[{");
  const { seed } = canvas.pendingInputScope();
  canvas.blocks = blocks;
  assert.equal(canvas.recoverySnapshot({ seed }).raw_input[0].json, "[{");
  assert.equal(control().value, clean);
  assert.equal(canvas.hasPendingChanges(), false);
});

test("a late upload result stays with its original seed", async t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { canvas, sent } = mount(t, [paragraph(id, "old")]);
  let finish;
  canvas.mediaUploader = () => new Promise(resolve => { finish = resolve; });
  const file = new window.File(["fixture"], "fixture.png", { type: "image/png" });
  const paste = new window.Event("paste", { bubbles: true, cancelable: true });
  Object.defineProperty(paste, "clipboardData", { value: { types: ["Files"], getData: () => "", files: [file] } });
  canvas._editor.view.dom.dispatchEvent(paste);
  const { seed } = canvas.pendingInputScope();
  canvas.applyServerBlocks([paragraph(id, "remote")]);
  assert.equal(canvas.flushPendingChanges(), false);
  assert.equal(canvas.hasPendingChanges(), true);
  canvas.blocks = [paragraph(id, "next")];
  finish({ url: "/fixture.png" });
  await new Promise(resolve => setImmediate(resolve));
  t.mock.timers.tick(900);
  assert.ok(canvas.recoverySnapshot({ seed }).blocks.some(block => block.type === "image"));
  assert.deepEqual(canvas.recoverySnapshot().blocks, [paragraph(id, "next")]);
  assert.deepEqual(sent, []);
});

function insertParagraph(view) {
  const { tr, doc, schema } = view.state;
  view.dispatch(tr.insert(doc.content.size, schema.nodes.paragraph.create(null, schema.text("B"))));
}

function removeLast(view) {
  const { tr, doc } = view.state;
  view.dispatch(tr.delete(doc.content.size - doc.lastChild.nodeSize, doc.content.size));
}

for (const order of ["ack first", "timer first", "lock before ack", "lock after ack"]) {
  test("Barkdown waits for the delete behind a sent insert / " + order, t => {
    t.mock.timers.enable({ apis: ["setTimeout"] });
    const a = paragraph("a", "A");
    const { canvas, sent } = mount(t, [a]);
    const view = canvas._editor.view;
    const server = [a], saved = [];
    const confirm = batch => {
      for (const op of batch.ops) replay(server, op);
      assert.equal(canvas.acknowledgeOps(batch.seq, true), true);
      // Barkdown decides whether to show Saved before fetching the echo.
      if (batch === sent.at(-1) && !canvas.hasPendingChanges()) saved.push(batch.seq);
    };

    insertParagraph(view);
    assert.equal(canvas.flushPendingChanges(), true);
    const b = view.state.doc.lastChild.attrs.bpId;
    assert.ok(b && b !== a.id);
    assert.deepEqual(sent[0].ops, [{ op: "insert-after", afterId: a.id, block: paragraph(b, "B") }]);
    removeLast(view);
    if (order === "timer first") t.mock.timers.tick(300);
    if (order === "lock before ack") canvas.setAttribute("editable", "false");
    assert.equal(sent.length, 1);
    assert.equal(canvas.acknowledgeOps(sent[0].seq + 1, true), false, "no receipt before dispatch");
    confirm(sent[0]);
    assert.deepEqual(server, [a, paragraph(b, "B")]);
    assert.deepEqual(saved, [], "the insert receipt cannot announce Saved");
    assert.equal(canvas.hasPendingChanges(), true);
    assert.deepEqual(canvas.pendingInputScope().ids, [b]);
    assert.equal(canvas.applyServerBlocksIfIdle(structuredClone(server)), false);
    canvas.applyServerBlocks(structuredClone(server));
    assert.deepEqual(canvas.recoverySnapshot().blocks, [a]);

    if (order === "lock after ack") canvas.setAttribute("editable", "false");
    if (order.startsWith("lock")) {
      t.mock.timers.tick(600);
      assert.equal(sent.length, 1);
      assert.equal(canvas.hasPendingChanges(), true);
      canvas.setAttribute("editable", "true");
    } else t.mock.timers.tick(300);
    assert.equal(sent.length, 2);
    assert.deepEqual(sent[1].ops, [{ op: "remove-block", id: b }]);
    assert.equal(canvas.acknowledgeOps(sent[0].seq, true), false, "duplicate insert receipt");
    assert.equal(canvas.hasPendingChanges(), true);
    confirm(sent[1]);
    assert.deepEqual(server, [a]);
    assert.deepEqual(saved, [sent[1].seq]);
    assert.equal(canvas.hasPendingChanges(), false);
    assert.equal(canvas.applyServerBlocksIfIdle(structuredClone(server)), true);
    assert.deepEqual(canvas.recoverySnapshot().blocks, server);
    t.mock.timers.tick(600);
    assert.equal(canvas.flushPendingChanges(), false);
    assert.equal(sent.length, 2);
  });
}

test("an unsent insert and delete still cancel without a write", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { canvas, sent } = mount(t, [paragraph("a", "A")]);
  insertParagraph(canvas._editor.view);
  removeLast(canvas._editor.view);
  assert.equal(canvas.hasPendingChanges(), false);
  t.mock.timers.tick(600);
  assert.deepEqual(sent, []);
});

test("a later edit of the inserted block survives its receipt and can still be deleted", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { canvas, sent } = mount(t, [paragraph("a", "A")]);
  const view = canvas._editor.view;
  insertParagraph(view);
  assert.equal(canvas.flushPendingChanges(), true);
  const b = view.state.doc.lastChild.attrs.bpId;
  view.dispatch(view.state.tr.insertText("!", view.state.doc.content.size - 1));
  assert.equal(canvas.acknowledgeOps(sent[0].seq, true), true);
  assert.equal(canvas.hasPendingChanges(), true);
  assert.deepEqual(canvas.recoverySnapshot().blocks.at(-1), paragraph(b, "B!"));
  removeLast(view);
  assert.equal(canvas.hasPendingChanges(), true);
  t.mock.timers.tick(300);
  assert.deepEqual(sent[1].ops, [{ op: "remove-block", id: b }]);
  assert.equal(canvas.acknowledgeOps(sent[1].seq, true), true);
  assert.equal(canvas.hasPendingChanges(), false);
});

test("reinserting the same block behind a sent delete needs its own receipt", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const a = paragraph("a", "A"), b = paragraph("b", "B");
  const { canvas, sent } = mount(t, [a, b]);
  const server = [a, b];
  const view = canvas._editor.view;
  const original = view.state.doc.lastChild;
  removeLast(view);
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(sent[0].ops, [{ op: "remove-block", id: b.id }]);
  replay(server, sent[0].ops[0]);
  view.dispatch(view.state.tr.insert(view.state.doc.content.size, original));
  assert.equal(canvas.acknowledgeOps(sent[0].seq, true), true);
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas.applyServerBlocksIfIdle(server), false);
  t.mock.timers.tick(300);
  assert.equal(sent.length, 2);
  assert.deepEqual(sent[1].ops, [{ op: "insert-after", afterId: a.id, block: b }]);
  replay(server, sent[1].ops[0]);
  assert.equal(canvas.acknowledgeOps(sent[1].seq, true), true);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(server, [a, b]);
  assert.deepEqual(canvas.recoverySnapshot().blocks, server);
});

test("the first edit behind a save compares against the sent text after ack", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const a = paragraph("a", "A");
  const { canvas, sent } = mount(t, [a]);
  const view = canvas._editor.view;
  const replace = text => view.dispatch(view.state.tr.insertText(text, 1, 2));
  replace("B");
  assert.equal(canvas.flushPendingChanges(), true);
  replace("C");
  assert.equal(canvas.acknowledgeOps(sent[0].seq, true), true);
  replace("A");
  assert.equal(canvas.hasPendingChanges(), true, "the server has B, so typing A is a new change");
  assert.equal(canvas.applyServerBlocksIfIdle([paragraph("a", "B")]), false);
  t.mock.timers.tick(300);
  assert.equal(sent.length, 2);
  assert.deepEqual(sent[1].ops, [{ op: "patch-block", id: a.id, patch: { content: a.content } }]);
  assert.equal(canvas.acknowledgeOps(sent[1].seq, true), true);
  assert.equal(canvas.hasPendingChanges(), false);
});

for (const observedFirst of [true, false]) {
  test("Barkdown can show Saved before the echo / observer first: " + observedFirst, t => {
    t.mock.timers.enable({ apis: ["setTimeout"] });
    const { canvas, sent } = mount(t, [paragraph(id, "base")]);
    const view = canvas._editor.view;
    view.focus();
    const leaf = view.domAtPos(2).node;
    leaf.data = "first";
    // Native input can arrive after ProseMirror already read the mutation.
    if (observedFirst) view.domObserver.flush();
    event(view.dom, "input");
    if (!observedFirst) view.domObserver.flush();
    t.mock.timers.tick(300);
    assert.equal(sent.length, 1);
    assert.deepEqual(sent[0].ops, [{ op: "patch-block", id, patch: { content: paragraph(id, "first").content } }]);
    assert.equal(canvas.hasPendingChanges(), true);
    assert.equal(canvas.acknowledgeOps(sent[0].seq, true), true);
    // The host checks this synchronously, before fetching the saved blocks.
    assert.equal(canvas.hasPendingChanges(), false);
    assert.equal(canvas.flushPendingChanges(), false);
    assert.equal(sent.length, 1);
  });
}

test("an earlier receipt cannot settle unread typing behind the batch", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { canvas, sent } = mount(t, [paragraph(id, "base")]);
  const view = canvas._editor.view;
  view.focus();
  view.dispatch(view.state.tr.insertText("one ", 1));
  t.mock.timers.tick(300);
  assert.equal(sent.length, 1);
  const state = view.state;
  view.domAtPos(2).node.data = "two";
  event(view.dom, "input");
  assert.equal(canvas.acknowledgeOps(sent[0].seq, true), true);
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(view.state, state, "neither the receipt nor the probe reads the new mutation");
  assert.equal(canvas.flushPendingChanges(), true);
  assert.equal(sent.length, 2);
  assert.deepEqual(sent[1].ops, [{ op: "patch-block", id, patch: { content: paragraph(id, "two").content } }]);
  assert.equal(canvas.acknowledgeOps(sent[1].seq, true), true);
  t.mock.timers.tick(700);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.equal(sent.length, 2);
});

for (const kind of ["paragraph", "note"]) {
  test("same-task text mutation, pure probes, blur and remote apply / " + kind, t => {
    t.mock.timers.enable({ apis: ["setTimeout"] });
    const before = kind === "paragraph" ? paragraph(id, "base") : { id, type: kind, text: "base", label: "Label" };
    const { canvas, sent } = mount(t, [before]);
    const view = canvas._editor.view;
    const leaf = view.domAtPos(2).node;
    assert.equal(leaf.nodeType, window.Node.TEXT_NODE);
    const state = view.state;
    leaf.data = "same task";
    assert.equal(canvas.hasPendingChanges(), true);
    assert.equal(canvas.hasPendingChanges(), true);
    assert.ok(view.state === state);
    event(view.dom, "blur");
    canvas.applyServerBlocks([]);
    canvas.flushPendingChanges();
    t.mock.timers.tick(700);
    assert.equal(sent.length, 1);
    assert.equal(sent[0].ops[0].id, id);
    assert.deepEqual(sent[0].conflictBlocks, []);
    assert.match(JSON.stringify(sent[0].ops[0].patch), /same task/);
    assert.match(JSON.stringify(canvas.recoverySnapshot().blocks), /same task/);
  });
}

test("source exit behind a receipt keeps its own revision and blocks replacement", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { canvas, sent } = mount(t, [paragraph(id, "before")]);
  canvas._editor.view.dispatch(canvas._editor.state.tr.insertText("edit ", 1));
  canvas.toggleSourceMode();
  assert.equal(sent.length, 1);
  const source = canvas.querySelector(".bp-canvas-source");
  type(source, "edit before together");
  canvas.applyServerBlocks([paragraph(id, "remote")]);
  assert.equal(canvas.recoverySnapshot().raw_source, source.value);
  assert.equal(canvas.applyServerBlocksIfIdle([]), false);
  canvas.toggleSourceMode();
  assert.equal(sent.length, 1);
  assert.equal(canvas.hasPendingChanges(), true);
  canvas.acknowledgeOps(sent[0].seq, true);
  assert.equal(sent.length, 2);
  assert.equal(sent[1].ops[0].id, id);
  assert.equal(sent[1].ops[0].patch.content[0].value, "edit before together");
  assert.equal(canvas.flushPendingChanges(), false);
});

test("a composed edit held across a lock and an explicit seed reset cannot bleed into an equal run", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { canvas, sent } = mount(t, [code("initial")]);
  const old = area(canvas);
  const seed = canvas.pendingInputScope().seed;
  event(old, "compositionstart");
  type(old, "candidate");
  canvas.setAttribute("editable", "false");
  canvas.blocks = [code("initial")];
  canvas.setAttribute("editable", "true");
  event(old, "compositionend");
  event(old, "blur");
  t.mock.timers.tick(800);
  assert.equal(canvas.recoverySnapshot({ seed }).raw_input[0].candidate, "candidate");
  assert.equal(area(canvas).value, "initial");
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(sent, []);
});

for (const revert of [false, true]) test("flush behind refusal never retries / revert " + revert, t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { canvas, sent } = mount(t, [code("original")]);
  type(area(canvas), "refused");
  assert.equal(canvas.flushPendingChanges(), true);
  assert.equal(canvas.flushPendingChanges(), false);
  if (revert) {
    type(area(canvas), "later typing");
    assert.equal(canvas.flushPendingChanges(), false);
    type(area(canvas), "refused");
    assert.equal(canvas.flushPendingChanges(), false);
  }
  assert.equal(canvas.discardInflightOps(sent[0].seq), true);
  t.mock.timers.tick(600);
  assert.equal(sent.length, 1);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.equal(canvas.applyServerBlocksIfIdle([code("remote")]), false);
  assert.equal(canvas.recoverySnapshot().blocks[0].value, "refused");
  assert.equal(canvas.resendPendingOps(), true);
  assert.deepEqual(sent[1].ops, sent[0].ops);
});

const picture = (src, key = id) => ({ id: key, type: "image", src });
for (const race of ["reset", "discard", "new edit", "insert before", "unidentified"]) {
  test("late image picker / " + race, async t => {
    t.mock.timers.enable({ apis: ["setTimeout"] });
    const { canvas, sent } = mount(t, [picture("/before.png", race === "unidentified" ? null : id)]);
    const editor = canvas._editor;
    const insert = () => editor.view.dispatch(editor.state.tr.insert(0, editor.schema.nodes.bpImage.create()));
    if (race === "insert before") insert();
    if (race === "discard") type(canvas.querySelector(".bp-canvas-image-alt"), "mine");
    let finish;
    canvas.mediaPicker = () => new Promise(resolve => { finish = resolve; });
    const result = canvas._pickImageAt(0);
    const remote = [picture("/remote.png")];
    if (race === "reset") canvas.blocks = remote;
    if (race === "discard") assert.equal(canvas.resolveConflictWithServerBlocksV2(remote, {
      discardIds: [id], token: canvas.pendingInputScope().token,
    }), true);
    if (race === "new edit") type(canvas.querySelector(".bp-canvas-image-src"), "/new.png");
    if (race === "insert before") insert();
    finish?.({ src: "/late.png" });
    const applied = await result;
    canvas.flushPendingChanges();
    t.mock.timers.tick(900);
    const blocks = canvas.recoverySnapshot().blocks;
    if (race === "insert before") {
      assert.notEqual(blocks[0].src, "/late.png");
      assert.equal(blocks[1].src, "/late.png");
      assert.equal(sent[0].ops.find(op => op.block?.src === "/late.png")?.block.id, blocks[1].id);
      return;
    }
    assert.equal(applied, false);
    if (race === "unidentified") {
      assert.equal(finish, undefined);
      assert.match(canvas.querySelector('[role="status"]')?.textContent, /image/i);
    } else {
      assert.equal(blocks[0].src, race === "new edit" ? "/new.png" : "/remote.png");
    }
    assert.ok(!JSON.stringify(sent).includes("/late.png"));
  });
}

for (const kind of ["section", "expandable"]) {
  for (const choice of ["accept", "diverge", "deleted"]) {
    test("nested replacement / " + kind + " / " + choice, t => {
      t.mock.timers.enable({ apis: ["setTimeout"] });
      const key = kind === "section" ? "blocks" : "children";
      const group = (...children) => ({ type: kind, id: "parent", [key]: children });
      const b = { ...code("untouched"), id: "b" };
      const { canvas, sent } = mount(t, [group(code("original"), b)]);
      const editor = canvas._editor;
      type(area(canvas), "local");
      const latest = [choice === "deleted" ? group(b) : group(code("remote"), b)];
      if (choice !== "diverge") {
        assert.equal(canvas.flushPendingChanges(), true);
        assert.equal(sent[0].ops[0].id, id);
        canvas.acknowledgeOps(sent[0].seq, false);
      }
      const child = editor.schema.nodeFromJSON(canvas._rt([{ ...code("inserted"), id: "c" }]).content[0]);
      editor.view.dispatch(editor.state.tr.insert(editor.state.doc.firstChild.nodeSize - 1, child));
      if (choice === "diverge") {
        canvas.applyServerBlocks(latest);
        assert.equal(canvas.flushPendingChanges(), true);
        assert.deepEqual(sent[0].conflictBlocks, latest);
        return;
      }
      assert.equal(canvas.resolveConflictWithServerBlocksV2(latest, {
        discardIds: [id], token: canvas.pendingInputScope().token,
      }), true);
      assert.equal(sent.length, 2);
      const [op] = sent[1].ops;
      assert.equal(op.op, "replace-block");
      const values = choice === "deleted" ? ["untouched", "inserted"] : ["remote", "untouched", "inserted"];
      assert.deepEqual(op.block[key].map(c => c.value), values);
      assert.deepEqual(canvas.recoverySnapshot().blocks[0][key].map(c => c.value), values);
      assert.equal(sent[1].conflictBlocks, undefined);
    });
  }
}

test("focused live prose deletion keeps the authored base for review", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const sibling = paragraph("other", "other");
  const { canvas, sent } = mount(t, [paragraph(id, "before"), sibling]);
  canvas.liveRemote = true;
  const editor = canvas._editor;
  editor.view.focus();
  assert.equal(editor.isFocused, true);
  editor.view.dispatch(editor.state.tr.insertText("draft ", 1));
  canvas.applyServerBlocks([sibling]);
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(sent[0].ops.map(op => [op.op, op.id]), [["patch-block", id]]);
  assert.deepEqual(sent[0].conflictBlocks, [sibling]);
  assert.equal(canvas.recoverySnapshot().blocks[0].content[0].value, "draft before");
  assert.equal(canvas.flushPendingChanges(), false);
  assert.equal(sent.length, 1);
});

test("revocation during code IME retains the commit until re-enabled", t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { canvas, sent } = mount(t, [code("before")]);
  const input = area(canvas);
  event(input, "compositionstart");
  type(input, "candidate");
  canvas.setAttribute("editable", "false");
  event(input, "compositionend");
  t.mock.timers.tick(900);
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas.flushPendingChanges(), false);
  assert.equal(sent.length, 0);
  const snapshot = canvas.recoverySnapshot();
  assert.equal(snapshot.raw_input?.[0]?.candidate ?? snapshot.blocks[0].value, "candidate");
  canvas.setAttribute("editable", "true");
  assert.deepEqual(sent.map(e => e.ops), [[{ op: "patch-block", id, patch: { value: "candidate" } }]]);
  assert.equal(canvas.acknowledgeOps(sent[0].seq, true), true);
  t.mock.timers.tick(900);
  assert.equal(sent.length, 1);
  assert.equal(canvas.hasPendingChanges(), false);
});

test("a provisional picker follows its first stamp and ignores a later picker on the same ID", async t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { canvas, sent } = mount(t, [paragraph("p", "sibling")]);
  const editor = canvas._editor;
  const picks = [];
  canvas.mediaPicker = () => new Promise(resolve => picks.push(resolve));
  editor.view.dispatch(editor.state.tr.insert(0, editor.schema.nodes.bpImage.create()));
  const pending = canvas._pickImageAt(0);
  assert.equal(canvas.flushPendingChanges(), true);
  const stamp = editor.state.doc.firstChild.attrs.bpId;
  assert.ok(stamp);
  assert.equal(canvas.acknowledgeOps(sent[0].seq, true), true);
  picks.shift()({ src: "/first.png" });
  assert.equal(await pending, true);
  const superseded = canvas._pickImageAt(0);
  const current = canvas._pickImageAt(0);
  picks.shift()({ src: "/stale.png" });
  assert.equal(await superseded, false);
  picks.shift()({ src: "/latest.png" });
  assert.equal(await current, true);
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(sent[1].ops.map(op => [op.id, op.patch.src]), [[stamp, "/latest.png"]]);
});

test("an image choice invalidates its picker even when accepted attributes are identical", async t => {
  const original = picture("/same.png");
  const { canvas, sent } = mount(t, [original]);
  type(canvas.querySelector(".bp-canvas-image-alt"), "local");
  canvas.flushPendingChanges();
  canvas.acknowledgeOps(sent[0].seq, false);
  const accepted = canvas.recoverySnapshot().blocks;
  let finish;
  canvas.mediaPicker = () => new Promise(resolve => { finish = resolve; });
  const pending = canvas._pickImageAt(0);
  assert.equal(canvas.resolveConflictWithServerBlocksV2(accepted, {
    discardIds: [id], token: canvas.pendingInputScope().token,
  }), true);
  finish({ src: "/stale.png" });
  assert.equal(await pending, false);
  assert.equal(canvas.flushPendingChanges(), false);
  assert.equal(sent.length, 1);
  assert.deepEqual(canvas.recoverySnapshot().blocks, accepted);
});

test("a discarded parent invalidates a child picker even when the image is unchanged", async t => {
  const section = { id: "parent", type: "section", title: "original", blocks: [picture("/same.png")] };
  const { canvas, sent } = mount(t, [section]);
  const title = canvas.querySelector('[data-test-id="paper-section-title"]');
  title.textContent = "mine";
  event(title, "input");
  assert.equal(canvas.flushPendingChanges(), true);
  canvas.acknowledgeOps(sent[0].seq, false);
  let finish;
  canvas.mediaPicker = () => new Promise(resolve => { finish = resolve; });
  const pending = canvas._pickImageAt(1);
  assert.equal(canvas.resolveConflictWithServerBlocksV2([section], {
    discardIds: ["parent"], token: canvas.pendingInputScope().token,
  }), true);
  finish({ src: "/stale.png" });
  assert.equal(await pending, false);
  assert.equal(canvas.flushPendingChanges(), false);
  assert.equal(sent.length, 1);
  assert.equal(canvas.recoverySnapshot().blocks[0].blocks[0].src, "/same.png");
});

function pastePicture(canvas, alt = null) {
  const file = new window.File(["fixture"], "green-square.png", { type: "image/png" });
  canvas._pasteImageFiles(canvas._editor.view, { clipboardData: { files: [file] } }, alt);
}

for (const stampFirst of [false, true]) {
  test("Barkdown row 13 / failed file paste releases quit / stamp first " + stampFirst, async t => {
    t.mock.timers.enable({ apis: ["setTimeout"] });
    const blocks = [paragraph(id, "Paste a picture"), picture("/saved.png", "saved")];
    const { canvas, sent } = mount(t, blocks);
    let reject;
    canvas.mediaUploader = () => new Promise((_, fail) => { reject = fail; });
    pastePicture(canvas);
    if (stampFirst) t.mock.timers.tick(400);
    assert.equal(canvas.hasPendingChanges(), true);
    reject(new Error("writes are off"));
    await new Promise(resolve => setImmediate(resolve));

    // The legacy client flushes once, probes until settled, then verifies the
    // recovery projection twice. Its quit path has no profile draft store.
    if (canvas.hasPendingChanges()) canvas.flushPendingChanges();
    t.mock.timers.tick(6000);
    assert.match(canvas.querySelector(".bp-canvas-image-badge--error").textContent, /writes are off/);
    assert.equal(canvas.hasPendingChanges(), false);
    assert.deepEqual(canvas.pendingInputScope().ids, []);
    assert.deepEqual(canvas.recoverySnapshot().blocks, blocks);
    assert.equal(canvas.flushPendingChanges(), false);
    assert.deepEqual(canvas.recoverySnapshot().blocks, blocks);
    assert.deepEqual(sent, []);

    // A new URL turns the same visible placeholder into a real insertion.
    type(canvas.querySelector(".bp-canvas-image-src"), "/retry.png");
    assert.equal(canvas.flushPendingChanges(), true);
    assert.equal(sent.length, 1);
    assert.equal(sent[0].ops[0].block.src, "/retry.png");
  });
}

for (const when of ["clipboard", "during", "after"]) {
  test("failed upload holds authored alt / " + when, async t => {
    t.mock.timers.enable({ apis: ["setTimeout"] });
    const { canvas, sent } = mount(t, [paragraph(id, "Paste a picture")]);
    let reject;
    canvas.mediaUploader = () => new Promise((_, fail) => { reject = fail; });
    pastePicture(canvas, when === "clipboard" ? "authored" : null);
    const edit = () => type(canvas.querySelector(".bp-canvas-image-alt"), "authored");
    if (when === "during") edit();
    reject(new Error("writes are off"));
    await new Promise(resolve => setImmediate(resolve));
    if (when === "after") edit();
    t.mock.timers.tick(900);
    assert.equal(canvas.flushPendingChanges(), false);
    assert.equal(canvas.hasPendingChanges(), true);
    assert.equal(canvas.recoverySnapshot().blocks[1].alt, "authored");
    assert.deepEqual(sent, []);
  });
}

test("a failed paste does not shift a sibling save or settle its receipt", async t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { canvas, sent } = mount(t, [paragraph(id, "paste here"), paragraph("q", "sibling")]);
  canvas.mediaUploader = async () => { throw new Error("writes are off"); };
  pastePicture(canvas);
  await new Promise(resolve => setImmediate(resolve));
  const editor = canvas._editor;
  const { doc, tr } = editor.state;
  editor.view.dispatch(tr.insertText("edited ", doc.content.size - doc.lastChild.nodeSize + 1));
  assert.equal(canvas.flushPendingChanges(), true);
  assert.deepEqual(sent[0].ops.map(op => [op.op, op.id]), [["patch-block", "q"]]);
  assert.equal(canvas.hasPendingChanges(), true);
  assert.equal(canvas.acknowledgeOps(sent[0].seq, true), true);
  assert.equal(canvas.hasPendingChanges(), false);
  assert.deepEqual(canvas.recoverySnapshot().blocks, [paragraph(id, "paste here"), paragraph("q", "edited sibling")]);
});
